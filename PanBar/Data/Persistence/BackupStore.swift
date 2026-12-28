import Foundation
import GRDB

enum BackupCodec {
    static func encode(_ bundle: BackupBundle) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(bundle)
    }

    static func decode(_ data: Data) throws -> BackupBundle {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(BackupBundle.self, from: data)
    }
}

struct BackupBundle: Codable {
    let schemaVersion: Int
    let exportedAt: Date
    let appVersion: String
    var holdings: [Holding]
    var watchlist: [WatchItem]
    var alerts: [Alert]
    var settings: [String: String]
    var portfolios: [Portfolio]?
    var trades: [Trade]?
    var daily: [DailyValue]?
    var events: [AlertEvent]?
    var adjustments: [PositionAdjustment]? = nil
    var sessions: [SessionReturn]? = nil
    var riskBooks: [RiskBook]? = nil

    var cashLedgers: [CashLedger]? = nil
    var cashCount: Int { (cashLedgers ?? []).reduce(0) { $0 + $1.lines.count } }

    static let currentSchemaVersion = 4
    static let legacyKey = "finnhub_api_key"

    func validate() throws {
        guard (1...Self.currentSchemaVersion).contains(schemaVersion) else {
            throw BackupError.unsupportedSchema(schemaVersion)
        }
        func unique<T: Identifiable>(_ rows: [T]) -> Bool { Set(rows.map(\.id)).count == rows.count }
        let ids = Set((portfolios ?? []).map(\.id)).union([Portfolio.defaultID])
        guard schemaVersion == 1 || (portfolios != nil && trades != nil && daily != nil && events != nil),
              schemaVersion < 3 ? cashLedgers == nil : cashLedgers != nil,
              unique(cashLedgers ?? []), (cashLedgers ?? []).allSatisfy({ $0.valid && ids.contains($0.account) }),
              unique(riskBooks ?? []), (riskBooks ?? []).allSatisfy({ $0.valid && ids.contains($0.scope ?? Portfolio.defaultID) }),
              unique(sessions ?? []), (sessions ?? []).allSatisfy({ $0.valid && ids.contains($0.portfolioID ?? Portfolio.defaultID) }),
              unique(holdings), unique(watchlist), unique(alerts), unique(portfolios ?? []),
              unique(trades ?? []), unique(daily ?? []), unique(events ?? []), unique(adjustments ?? []),
              (adjustments ?? []).allSatisfy({ ids.contains($0.account) && $0.symbol.isValid }),
              (portfolios ?? []).allSatisfy({ !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              holdings.allSatisfy({ $0.assetClass != .cash && ids.contains($0.account) && $0.symbol.isValid && $0.quantity > 0 &&
                  $0.costPrice > 0 && $0.currency == $0.symbol.market.defaultCurrency }),
              watchlist.allSatisfy({ $0.symbol.isValid }),
              alerts.allSatisfy({ $0.symbol.isValid && $0.cooldownSeconds >= 0 && ($0.maxTriggersPerDay ?? 1) > 0 &&
                  ($0.secondaryThreshold == nil) == ($0.secondaryCondition == nil) }),
              (trades ?? []).allSatisfy({ ids.contains($0.account) && $0.symbol.isValid &&
                  $0.quantity > 0 && $0.fee >= 0 && ($0.kind == .split ? $0.fee == 0 : $0.price > 0) &&
                  ($0.kind != .dividend || $0.price >= $0.fee) }),
              (events ?? []).allSatisfy({ $0.symbol.isValid && $0.price > 0 && $0.changePct.isFinite }),
              (daily ?? []).allSatisfy({ ids.contains($0.account ?? Portfolio.defaultID) && $0.value >= 0 &&
                  StatementDay.ordinal($0.day) != nil })
        else { throw StoreError.invalidRecord }
    }
}

enum BackupError: LocalizedError {
    case unsupportedSchema(Int)
    var errorDescription: String? {
        switch self {
        case .unsupportedSchema(let version): return String(format: L("backup.version"), version)
        }
    }
}

struct BackupStore {
    let dbPool: DatabasePool

    func export(version: String) throws -> BackupBundle {
        try dbPool.read { db in
            func required<T>(_ value: T?) throws -> T {
                guard let value else { throw StoreError.invalidRecord }
                return value
            }
            let settings = try SettingRecord.fetchAll(db).filter { $0.key != BackupBundle.legacyKey }
            let result = BackupBundle(schemaVersion: BackupBundle.currentSchemaVersion,
                exportedAt: Date(), appVersion: version,
                holdings: try HoldingRecord.fetchAll(db).map { try required($0.toDomain()) },
                watchlist: try WatchRecord.fetchAll(db).map { try required($0.toDomain()) },
                alerts: try AlertRecord.fetchAll(db).map { try required($0.toDomain()) },
                settings: Dictionary(uniqueKeysWithValues: settings.map { ($0.key, $0.value) }),
                portfolios: try Journal.list(Portfolio.self, in: db),
                trades: try Journal.list(Trade.self, in: db),
                daily: try Journal.list(DailyValue.self, in: db),
                events: try Journal.list(AlertEvent.self, in: db),
                adjustments: try Journal.list(PositionAdjustment.self, in: db),
                sessions: try Journal.list(SessionReturn.self, in: db),
                riskBooks: try Journal.list(RiskBook.self, in: db),
                cashLedgers: try Journal.list(CashLedger.self, in: db))
            try result.validate()
            return result
        }
    }

    /// Holdings and their executions form one merge unit. A closed lot still owns
    /// its identity through its executions, even when no holding row remains.
    private func conflicts(_ incoming: BackupBundle, in db: GRDB.Database) throws -> Set<UUID> {
        let local = try HoldingRecord.fetchAll(db).compactMap { $0.toDomain() }
        let history = try Journal.list(Trade.self, in: db)
        let left = Dictionary(uniqueKeysWithValues: local.map { ($0.id, $0) })
        let right = Dictionary(uniqueKeysWithValues: incoming.holdings.map { ($0.id, $0) })
        let posted = Dictionary(grouping: history, by: \.holdingID)
        let additions = Dictionary(grouping: incoming.trades ?? [], by: \.holdingID)
        let shared = Set(left.keys).union(posted.keys).intersection(Set(right.keys).union(additions.keys))
        let tombstones = try Journal.list(PositionAdjustment.self, in: db).filter(\.removed).map(\.id)
        let incomingDeletes = (incoming.adjustments ?? []).filter(\.removed).map(\.id)
        var blocked = Set(tombstones).intersection(right.keys).union(Set(incomingDeletes).intersection(left.keys))
        for id in shared {
            let a = left[id], b = right[id]
            if a?.account != b?.account || a?.symbol != b?.symbol || a?.quantity != b?.quantity ||
                a?.costPrice != b?.costPrice || posted[id]?.map(\.id) != additions[id]?.map(\.id) {
                blocked.insert(id)
            }
        }
        let byTrade = Dictionary(uniqueKeysWithValues: history.map { ($0.id, $0) })
        for entry in incoming.trades ?? [] {
            guard var old = byTrade[entry.id] else { continue }
            // ISO-8601 backups may lose fractional seconds.
            let timeChanged = floor(old.date.timeIntervalSince1970) != floor(entry.date.timeIntervalSince1970)
            old.date = entry.date
            old.recordedAt = entry.recordedAt
            if timeChanged || old != entry { blocked.formUnion([old.holdingID, entry.holdingID]) }
        }
        return blocked
    }

    func mergeConflicts(_ bundle: BackupBundle) throws -> [SymbolID] {
        try bundle.validate()
        return try dbPool.read { db in
            let ids = try conflicts(bundle, in: db)
            let held = bundle.holdings.filter { ids.contains($0.id) }.map(\.symbol)
            let adjusted = (bundle.adjustments ?? []).filter { ids.contains($0.id) }.map(\.symbol)
            let traded = (bundle.trades ?? []).filter { ids.contains($0.holdingID) }.map(\.symbol)
            return Set(held + traded + adjusted).sorted { $0.storageKey < $1.storageKey }
        }
    }

    /// Recheck inside the write transaction, including changes after preview.
    func restore(_ bundle: BackupBundle, merge: Bool) throws {
        try bundle.validate()
        try dbPool.write { db in
            if !merge {
                try HoldingRecord.deleteAll(db)
                try WatchRecord.deleteAll(db)
                try AlertRecord.deleteAll(db)
                try db.execute(sql: "DELETE FROM journal")
                try db.execute(sql: "DELETE FROM quoteCache")
                try db.execute(sql: "DELETE FROM localResearch")
                try db.execute(sql: "DELETE FROM appSetting WHERE key != ?", arguments: [BackupBundle.legacyKey])
                for (key, value) in bundle.settings where key != BackupBundle.legacyKey {
                    try SettingRecord(key: key, value: value).insert(db)
                }
            }
            func add<T: JournalEntry>(_ entries: [T]) throws {
                let existing = merge ? Set(try Journal.list(T.self, in: db).map(\.id)) : []
                for row in entries where !existing.contains(row.id) { try Journal.save(row, in: db) }
            }
            try add(bundle.portfolios ?? [])
            let blocked = merge ? try conflicts(bundle, in: db) : []
            try add((bundle.adjustments ?? []).filter { !blocked.contains($0.id) })
            try add((bundle.trades ?? []).filter { !blocked.contains($0.holdingID) })
            if blocked.isEmpty {
                try add(bundle.daily ?? [])
                try add(bundle.sessions ?? [])
                try add(bundle.riskBooks ?? [])
            }
            // Cash rows are independent broker records. Never silently discard a
            // reference conflict or commit part of a file after a failed merge.
            for ledger in bundle.cashLedgers ?? [] {
                let current = try PortfolioRepository.cashLedger(account: ledger.account, currency: ledger.currency, in: db)
                try Journal.save(current.adding(ledger.lines), in: db)
            }
            try add(bundle.events ?? [])
            for h in bundle.holdings where !blocked.contains(h.id) {
                if merge, try HoldingRecord.exists(db, key: h.id.uuidString) { continue }
                try HoldingRecord.from(h).insert(db)
            }
            for w in bundle.watchlist {
                if merge, try WatchRecord.exists(db, key: w.id.uuidString) { continue }
                try WatchRecord.from(w).insert(db)
            }
            for a in bundle.alerts {
                if merge, try AlertRecord.exists(db, key: a.id.uuidString) { continue }
                try AlertRecord.from(a).insert(db)
            }
        }
    }
}
