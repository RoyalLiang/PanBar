import Foundation
import GRDB

enum StoreError: LocalizedError {
    case invalidRecord, changed, linkedTrades
    var errorDescription: String? {
        switch self {
        case .invalidRecord: return L("store.invalid")
        case .changed: return L("store.changed")
        case .linkedTrades: return L("store.linkedTrades")
        }
    }
}

protocol JournalEntry: Codable, Identifiable {
    static var kind: String { get }
}

extension Portfolio: JournalEntry { static let kind = "portfolio" }
extension PositionAdjustment: JournalEntry { static let kind = "adjustment" }
extension Trade: JournalEntry { static let kind = "trade" }
extension DailyValue: JournalEntry { static let kind = "daily" }
extension AlertEvent: JournalEntry { static let kind = "alertEvent" }

/// Local append-only events and replaceable daily values have separate key spaces.
/// Codable keeps the decimal representation independent of SQLite REAL.
enum Journal {
    static func list<T: JournalEntry>(_ type: T.Type, in db: GRDB.Database) throws -> [T] {
        let blobs = try Data.fetchAll(db, sql: "SELECT payload FROM journal WHERE kind = ? ORDER BY rowid",
                                      arguments: [T.kind])
        let decoder = JSONDecoder()
        return try blobs.map { try decoder.decode(T.self, from: $0) }
    }

    static func recent<T: JournalEntry>(_ type: T.Type, in db: GRDB.Database, since: Date) throws -> [T] {
        let blobs = try Data.fetchAll(db, sql: """
            SELECT payload FROM journal WHERE kind = ? AND effectiveAt >= ? ORDER BY effectiveAt, rowid
            """, arguments: [T.kind, since.timeIntervalSince1970])
        let decoder = JSONDecoder()
        return try blobs.map { try decoder.decode(T.self, from: $0) }
    }

    static func save<T: JournalEntry>(_ item: T, in db: GRDB.Database) throws {
        let data = try JSONEncoder().encode(item)
        let transactionDate = (item as? Trade)?.date ?? (item as? PositionAdjustment)?.date
        let date = transactionDate ?? (item as? AlertEvent)?.date ?? (item as? MarketActivity)?.date
        try db.execute(sql: """
            INSERT INTO journal(kind, key, payload, effectiveAt) VALUES (?, ?, ?, ?)
            ON CONFLICT(kind, key) DO UPDATE SET payload = excluded.payload, effectiveAt = excluded.effectiveAt
            """, arguments: [T.kind, String(describing: item.id), data, date?.timeIntervalSince1970])
    }
}

struct PortfolioRepository: PortfolioReading {
    let dbPool: DatabasePool
    static let selection = "portfolio_selection"

    func list<T: JournalEntry>(_ type: T.Type) throws -> [T] {
        try dbPool.read { try Journal.list(type, in: $0) }
    }

    func latestAlerts() async throws -> [AlertEvent] {
        try await dbPool.read { db in
            let data = try Data.fetchAll(db, sql: """
                SELECT payload FROM journal WHERE kind = ? ORDER BY rowid DESC LIMIT 200
                """, arguments: [AlertEvent.kind])
            let decoder = JSONDecoder()
            return try data.map { try decoder.decode(AlertEvent.self, from: $0) }
        }
    }

    static func accounts(in db: GRDB.Database, base: Currency) throws -> [Portfolio] {
        var all = try Journal.list(Portfolio.self, in: db)
        if !all.contains(where: { $0.id == Portfolio.defaultID }) {
            all.insert(Portfolio(id: Portfolio.defaultID, name: L("portfolio.default"), baseCurrency: base), at: 0)
        }
        return all
    }

    func accounts() throws -> [Portfolio] {
        let base = SettingsRepository(dbPool: dbPool).baseCurrency
        return try dbPool.read { try Self.accounts(in: $0, base: base) }
    }

    func save(_ account: Portfolio) throws {
        guard !account.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw StoreError.invalidRecord
        }
        try dbPool.write { try Journal.save(account, in: $0) }
    }

    func select(_ id: UUID?) throws {
        try SettingsRepository(dbPool: dbPool).set(Self.selection, id?.uuidString ?? "")
    }

    /// One consistent read even if an import or a trade is being committed.
    func savedQuotes() -> [SymbolID: Quote] { QuoteCacheRepository(dbPool: dbPool).loadAll() }

    func loadPortfolio() throws -> PortfolioInputs {
        try dbPool.read { db in
            let base = try SettingRecord.fetchOne(db, key: SettingsRepository.Keys.baseCurrency)?.value
            let currency = Currency(rawValue: base ?? Locale.current.currency?.identifier ?? "CNY") ?? .cny
            let selected = try SettingRecord.fetchOne(db, key: Self.selection)?.value
            let accounts = try Self.accounts(in: db, base: currency)
            let current = accounts.first { $0.id.uuidString == selected }
            let included = Set(accounts.filter(\.included).map(\.id))
            let all = try HoldingRecord.order(Column("sortOrder"), Column("createdAt")).fetchAll(db).map {
                guard let item = $0.toDomain() else { throw StoreError.invalidRecord }
                return item
            }
            let holdings = all.filter { h in current.map { h.account == $0.id } ?? included.contains(h.account) }
            let watch = try WatchRecord.order(Column("order"), Column("createdAt")).fetchAll(db).map {
                guard let item = $0.toDomain() else { throw StoreError.invalidRecord }
                return item
            }
            let active = try AlertRecord.filter(Column("isActive") == true).fetchAll(db)
            let symbols = Set(active.compactMap { $0.toDomain()?.symbol })
            // Include the previous close even across long exchange holidays.
            let cutoff = Date().addingTimeInterval(-32 * 86400)
            func contains(_ id: UUID) -> Bool { current.map { $0.id == id } ?? included.contains(id) }
            let trades = try Journal.recent(Trade.self, in: db, since: cutoff).filter { contains($0.account) }
            let adjustments = try Journal.recent(PositionAdjustment.self, in: db, since: cutoff).filter { contains($0.account) }
            return PortfolioInputs(holdings: holdings, watchlist: watch, alertSymbols: symbols,
                                   baseCurrency: current?.baseCurrency ?? currency, portfolio: current, trades: trades, adjustments: adjustments)
        }
    }

    func post(_ entry: Trade, against expected: Holding) throws {
        try dbPool.write { db in
            var trade = entry
            let duplicate = try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM journal WHERE kind = ? AND key = ?)",
                                              arguments: [Trade.kind, trade.id.uuidString])
            guard duplicate == false else { throw StoreError.changed }
            guard try Self.accounts(in: db, base: .cny).contains(where: { $0.id == expected.account })
            else { throw StoreError.invalidRecord }
            let key = expected.id.uuidString
            let stored = try HoldingRecord.fetchOne(db, key: key)?.toDomain()
            guard stored == expected || (stored == nil && expected.quantity == 0 && trade.kind == .buy)
            else { throw StoreError.changed }
            let last = try Double.fetchOne(db, sql: """
                SELECT MAX(effectiveAt) FROM journal WHERE kind = 'trade'
                  AND json_extract(CAST(payload AS TEXT), '$.holdingID') = ?
                """, arguments: [expected.id.uuidString])
            guard trade.date <= Date(), trade.date.timeIntervalSince1970 >= (last ?? -.infinity) else {
                throw Trade.Validation.outOfOrder
            }
            trade.recordedAt = Date()
            trade.quantityBefore = expected.quantity
            var holding = expected
            try trade.apply(to: &holding)
            if holding.quantity > 0 {
                try HoldingRecord.from(holding).save(db)
            } else {
                try HoldingRecord.deleteOne(db, key: key)
            }
            try Journal.save(trade, in: db)
        }
    }

    func record(_ daily: DailyValue) async throws {
        try await dbPool.write { try Journal.save(daily, in: $0) }
    }
}

extension PortfolioRepository {
    func append(holdings: [Holding] = [], watchlist: [WatchItem] = []) throws {
        try dbPool.write { db in
            let ids = Set(try Self.accounts(in: db, base: .cny).map(\.id))
            for holding in holdings {
                guard ids.contains(holding.account) else { throw StoreError.invalidRecord }
                try HoldingRecord.from(holding).insert(db)
            }
            for item in watchlist { try WatchRecord.from(item).insert(db) }
        }
    }
}
