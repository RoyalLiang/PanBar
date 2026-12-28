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

    static let currentSchemaVersion = 2
    static let legacyKey = "finnhub_api_key"

    func validate() throws {
        guard (1...Self.currentSchemaVersion).contains(schemaVersion) else {
            throw BackupError.unsupportedSchema(schemaVersion)
        }
        func unique<T: Identifiable>(_ rows: [T]) -> Bool { Set(rows.map(\.id)).count == rows.count }
        let ids = Set((portfolios ?? []).map(\.id)).union([Portfolio.defaultID])
        guard schemaVersion == 1 || (portfolios != nil && trades != nil && daily != nil && events != nil),
              unique(holdings), unique(watchlist), unique(alerts), unique(portfolios ?? []),
              unique(trades ?? []), unique(daily ?? []), unique(events ?? []),
              (portfolios ?? []).allSatisfy({ !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              holdings.allSatisfy({ ids.contains($0.account) && $0.symbol.isValid && $0.quantity > 0 &&
                  $0.costPrice > 0 && $0.currency == $0.symbol.market.defaultCurrency }),
              watchlist.allSatisfy({ $0.symbol.isValid }),
              alerts.allSatisfy({ $0.symbol.isValid && $0.cooldownSeconds >= 0 && ($0.maxTriggersPerDay ?? 1) > 0 &&
                  ($0.secondaryThreshold == nil) == ($0.secondaryCondition == nil) }),
              (trades ?? []).allSatisfy({ ids.contains($0.account) && $0.symbol.isValid &&
                  $0.quantity > 0 && $0.fee >= 0 && ($0.kind == .split ? $0.fee == 0 : $0.price > 0) &&
                  ($0.kind != .dividend || $0.price >= $0.fee) }),
              (events ?? []).allSatisfy({ $0.symbol.isValid && $0.price > 0 && $0.changePct.isFinite }),
              (daily ?? []).allSatisfy({ ids.contains($0.account ?? Portfolio.defaultID) && $0.value >= 0 &&
                  $0.day.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil })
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
                events: try Journal.list(AlertEvent.self, in: db))
            try result.validate()
            return result
        }
    }

    /// Merge only new identities. Preserve local preferences and any locally edited row.
    func restore(_ bundle: BackupBundle, merge: Bool) throws {
        try bundle.validate()
        try dbPool.write { db in
            if !merge {
                try HoldingRecord.deleteAll(db)
                try WatchRecord.deleteAll(db)
                try AlertRecord.deleteAll(db)
                try db.execute(sql: "DELETE FROM journal")
                try db.execute(sql: "DELETE FROM quoteCache")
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
            try add(bundle.trades ?? [])
            try add(bundle.daily ?? [])
            try add(bundle.events ?? [])
            for h in bundle.holdings {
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
