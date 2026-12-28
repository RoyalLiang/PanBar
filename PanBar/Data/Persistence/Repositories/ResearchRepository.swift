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
            try Task.checkCancellation()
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

    func run(_ key: String, now: Date, online: Bool, provider: any HistoricalBarProvider = YahooHistory())
        async throws -> Bool
    {
        try Task.checkCancellation()
        guard let old = try await repository.research(key), old.automatic else { return false }
        var next = old
        let calendar = ResearchCalendar(market: old.symbol.market, now: now, clock: clock)
        guard let day = calendar.last else { return false }
        let elapsed = now.timeIntervalSince(old.attempted ?? .distantPast)
        if old.online && online && !calendar.uncertain.contains(day)
            && (elapsed >= 21600 || (old.rows.last?.day != day && elapsed >= 1800))
        {
            try Task.checkCancellation()
            next.attempted = now
            do {
                let bars = try await provider.history(old.symbol, calendar: calendar)
                guard bars.last?.day == day else { throw ResearchError.noHistory }
                next.rows = bars
                next.yahoo = true
                next.failed = false
            } catch { next.failed = true }
        }
        try Task.checkCancellation()
        next = try await repository.researchReview(next, calendar: calendar, now: now)
        if next.onDevice, let card = next.latest, !card.signals.isEmpty, card.highlights.isEmpty,
            next.ranked != card.id + String(card.revision)
        {
            next.ranked = card.id + String(card.revision)
            let input = InsightRequest(
                research: ResearchEvidence(card, symbol: next.symbol),
                chinese: Locale.preferredLanguages.first?.hasPrefix("zh") == true)
            if let result = try? await LocalModel.system.explain(input) {
                next.cards[0].highlights = result.compactMap { finding in input.facts.firstIndex(of: finding.fact) }
            }
        }
        try Task.checkCancellation()
        let alert = next.claimNotification()
        if next != old { _ = try await repository.saveResearch(next) }
        return alert
    }
}
