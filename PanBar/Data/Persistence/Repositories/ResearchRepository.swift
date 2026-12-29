import Foundation
import GRDB

extension PortfolioRepository {
    func researchKeys(automaticOnly: Bool) async throws -> [String] {
        try await dbPool.read { db in
            let sql = "SELECT id FROM localResearch" + (automaticOnly ? " WHERE enabled=1" : "") + " ORDER BY id"
            return try String.fetchAll(db, sql: sql)
        }
    }

    func research(_ key: String) async throws -> ResearchBook? {
        try await dbPool.read { db in
            guard
                let data = try Data.fetchOne(
                    db, sql: "SELECT payload FROM localResearch WHERE id=?", arguments: [key])
            else { return nil }
            let book = try JSONDecoder().decode(ResearchBook.self, from: data)
            guard book.id == key, book.symbol.isValid else { throw StoreError.invalidRecord }
            return book
        }
    }

    /// A stale background request must never restore a deleted plan, re-enable
    /// downloads or replace newer manually imported observations.
    func saveResearch(_ book: ResearchBook, removing: Bool = false) async throws -> ResearchBook {
        try await dbPool.write { db in
            try Self.writeResearch(book, removing: removing, in: db)
        }
    }

    func automationPreview(scope: UUID?, symbols: [SymbolID]) async throws -> [ResearchBook] {
        try await dbPool.read { db in
            var result = [ResearchBook]()
            for symbol in symbols {
                try Task.checkCancellation()
                let empty = ResearchBook(scope: scope, symbol: symbol)
                guard
                    let payload = try Data.fetchOne(
                        db, sql: "SELECT payload FROM localResearch WHERE id=?", arguments: [empty.id])
                else {
                    result.append(empty)
                    continue
                }
                let book = try JSONDecoder().decode(ResearchBook.self, from: payload)
                guard book.id == empty.id, book.stamp != nil else { throw StoreError.invalidRecord }
                result.append(book)
            }
            return result
        }
    }

    /// One transaction across the entire preview. A concurrent import, delete,
    /// runner update or account change rolls back all preceding writes.
    func saveAutomation(_ changes: [ResearchBook], scope: UUID?) async throws {
        try await dbPool.write { db in
            let account = try SettingRecord.fetchOne(db, key: Self.selection)?.value
            let current = account.flatMap(UUID.init(uuidString:))
            guard current == scope else { throw StoreError.changed }
            var seen = Set<SymbolID>()
            for book in changes {
                guard book.scope == scope, seen.insert(book.symbol).inserted else { throw StoreError.invalidRecord }
                _ = try Self.writeResearch(book, removing: false, in: db)
            }
            try Task.checkCancellation()
        }
    }

    private static func writeResearch(_ book: ResearchBook, removing: Bool, in db: GRDB.Database) throws
        -> ResearchBook
    {
        try Task.checkCancellation()
        guard book.symbol.isValid else { throw StoreError.invalidRecord }
        let existing = try String.fetchOne(
            db, sql: "SELECT stamp FROM localResearch WHERE id=?", arguments: [book.id])
        guard existing == book.stamp?.uuidString else { throw StoreError.changed }
        if removing {
            try db.execute(sql: "DELETE FROM localResearch WHERE id=?", arguments: [book.id])
            return ResearchBook(scope: book.scope, symbol: book.symbol)
        }
        if let scope = book.scope {
            guard try Self.accounts(in: db, base: .cny).contains(where: { $0.id == scope }) else {
                throw StoreError.changed
            }
        }
        var fresh = book
        let stamp = UUID()
        fresh.stamp = stamp
        try db.execute(
            sql: """
                INSERT INTO localResearch(id, stamp, enabled, payload) VALUES (?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET stamp=excluded.stamp, enabled=excluded.enabled, payload=excluded.payload
                """, arguments: [fresh.id, stamp.uuidString, fresh.automatic, try JSONEncoder().encode(fresh)])
        return fresh
    }

    func researchReview(_ input: ResearchBook, calendar: ResearchCalendar, now: Date) async throws -> ResearchBook {
        let closes = try await recentSessions(
            scope: input.scope, markets: [input.symbol.market], through: now, limit: 40)
        var book = input
        book.rebuild(calendar: calendar, sessions: closes)
        return book
    }
}

struct ResearchRunner: Sendable {
    let repository: PortfolioRepository
    let clock: MarketClock

    func run(
        _ key: String, now: Date, online: Bool, provider: any ResearchFeed = MarketResearchFeed(),
        ranker: any ReviewRanker = DeviceReviewRanker(), allowNotification: Bool = true
    )
        async throws -> Bool
    {
        try Task.checkCancellation()
        guard let old = try await repository.research(key), old.automatic else { return false }
        var next = old
        let calendar = ResearchCalendar(market: old.symbol.market, now: now, clock: clock)
        guard let day = calendar.last else { return false }
        if online && !calendar.uncertain.contains(day) {
            next = try await old.refreshing(old.selectedSources, now: now, calendar: calendar, feed: provider)
        }
        try Task.checkCancellation()
        next = try await repository.researchReview(next, calendar: calendar, now: now)
        next = try await next.rankedCards(now: now, using: ranker)
        try Task.checkCancellation()
        let alert = allowNotification && next.claimNotification()
        if next != old { _ = try await repository.saveResearch(next) }
        return alert
    }
}
struct ResearchSummary: Identifiable, Sendable {
    let id: SymbolID
    let weight: Double?
    let primary: ResearchSignal?
    let incomplete: Bool
    let day: String
    let cadence: ReviewFrequency
    let important: Bool
    let method: String
    let modelFallback: Bool
    let failedSources: [String]
    let retry: Date?
    var needsAttention: Bool { incomplete || modelFallback }
    var title: String {
        let share = weight.map(ResearchSignal.pct) ?? "—"
        return "\(id.description)   \(day)   ·   \(L("lab.weight")) \(share)"
    }

    init(book: ResearchBook, snapshot: PortfolioSnapshot) {
        id = book.symbol
        let frequency = book.plan.frequency ?? .both
        cadence = frequency
        let card = frequency == .weekly ? book.cards.first { $0.cadence == .weekly } : book.latest
        day = card?.day ?? "—"
        important = card?.signals.contains { $0.priority >= 86 } == true
        let fallback = book.onDevice && card?.rankingAttempt != nil && card?.highlights.isEmpty == true
        modelFallback = fallback
        if let model = card?.modelID.flatMap(LocalModel.init(rawValue:)), card?.highlights.isEmpty == false {
            method = model.title
        } else if fallback {
            method = L("agent.fallback")
        } else if book.onDevice && card?.verified == true && card?.signals.isEmpty == false {
            method = L("agent.waiting")
        } else { method = L("agent.rules") }
        let issues = book.selectedSources.filter { source in
            let status = book.status(source.kind)
            return status.issue != nil && status.tried == source
        }
        failedSources = issues.map(\.title)
        var retries = issues.compactMap { book.nextAttempt($0, day: book.latest?.day ?? "") }
        if fallback, let date = card?.rankingAttempt { retries.append(date.addingTimeInterval(21_600)) }
        retry = retries.min()
        weight =
            AssetScenario(
                snapshot: snapshot, symbol: book.symbol, currency: snapshot.baseCurrency,
                pricePercent: 0, fxPercent: 0)?.weight
        if let card, let index = card.highlights.first ?? card.rulePicks.first, card.signals.indices.contains(index) {
            primary = card.signals[index]
        } else {
            primary = nil
        }
        incomplete = card?.complete != true || card?.verified != true || !issues.isEmpty
    }
}

extension PortfolioRepository {
    func researchBoard(snapshot: PortfolioSnapshot) async throws -> [ResearchSummary] {
        let prefix = (snapshot.portfolioID?.uuidString ?? "all") + "."
        let keys = try await researchKeys(automaticOnly: true)
        var items = [ResearchSummary]()
        for key in keys where key.hasPrefix(prefix) {
            try Task.checkCancellation()
            guard let plan = try await research(key), plan.automatic, plan.scope == snapshot.portfolioID else {
                continue
            }
            items.append(ResearchSummary(book: plan, snapshot: snapshot))
        }
        return items.sorted {
            let left = $0.weight ?? -1
            let right = $1.weight ?? -1
            return left == right ? $0.id.description < $1.id.description : left > right
        }
    }
}

extension PortfolioRepository {
    func watchReports(scope: UUID?, now: Date, clock: MarketClock) async throws -> [WatchReport] {
        let prefix = (scope?.uuidString ?? "all") + "."
        let keys = try await researchKeys(automaticOnly: true)
        var output = [WatchReport]()
        var calendars = [Market: ResearchCalendar]()
        for key in keys where key.hasPrefix(prefix) {
            try Task.checkCancellation()
            guard let book = try await research(key), book.scope == scope, book.automatic else { continue }
            let market = book.symbol.market
            let grid = calendars[market] ?? ResearchCalendar(market: market, now: now, clock: clock)
            calendars[market] = grid
            output.append(WatchReport(book: book, calendar: grid))
        }
        return output.sorted {
            $0.important == $1.important ? $0.symbol.description < $1.symbol.description : $0.important
        }
    }
}
