import Foundation
import GRDB

struct AlertRecord: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "alert"

    var id: String
    var code: String
    var market: String
    var name: String
    var condition: String
    var threshold: String
    var isActive: Bool
    var lastTriggeredAt: Date?
    var cooldownSeconds: Int
    var createdAt: Date
    // v4
    var secondaryCondition: String?
    var secondaryThreshold: String?
    var conditionLogic: String
    var maxTriggersPerDay: Int?
    var crossingOnly: Bool?
    var triggerCountToday: Int
    var lastTriggerDay: String?
    var tradingHoursOnly: Bool
    var weekdaysOnly: Bool

    func toDomain() -> Alert? {
        guard let market = Market(rawValue: market),
              let cond = AlertCondition(rawValue: condition),
              let th = Decimal(string: threshold),
              let id = UUID(uuidString: id) else { return nil }
        let secCond = secondaryCondition.flatMap { AlertCondition(rawValue: $0) }
        let secTh = secondaryThreshold.flatMap { Decimal(string: $0) }
        let logic = ConditionLogic(rawValue: conditionLogic) ?? .and
        var alert = Alert(
            id: id,
            symbol: SymbolID(code: code, market: market),
            name: name,
            condition: cond,
            threshold: th,
            secondaryCondition: secCond,
            secondaryThreshold: secTh,
            conditionLogic: logic,
            isActive: isActive,
            lastTriggeredAt: lastTriggeredAt,
            cooldownSeconds: cooldownSeconds,
            maxTriggersPerDay: maxTriggersPerDay,
            triggerCountToday: triggerCountToday,
            lastTriggerDay: lastTriggerDay,
            tradingHoursOnly: tradingHoursOnly,
            weekdaysOnly: weekdaysOnly,
            createdAt: createdAt
        )
        alert.crossingOnly = crossingOnly
        return alert
    }

    static func from(_ a: Alert) -> AlertRecord {
        AlertRecord(
            id: a.id.uuidString,
            code: a.symbol.code,
            market: a.symbol.market.rawValue,
            name: a.name,
            condition: a.condition.rawValue,
            threshold: "\(a.threshold)",
            isActive: a.isActive,
            lastTriggeredAt: a.lastTriggeredAt,
            cooldownSeconds: a.cooldownSeconds,
            createdAt: a.createdAt,
            secondaryCondition: a.secondaryCondition?.rawValue,
            secondaryThreshold: a.secondaryThreshold.map { "\($0)" },
            conditionLogic: a.conditionLogic.rawValue,
            maxTriggersPerDay: a.maxTriggersPerDay,
            crossingOnly: a.crossingOnly,
            triggerCountToday: a.triggerCountToday,
            lastTriggerDay: a.lastTriggerDay,
            tradingHoursOnly: a.tradingHoursOnly,
            weekdaysOnly: a.weekdaysOnly
        )
    }
}

struct AlertsRepository: AlertStore {
    let dbPool: DatabasePool

    func all() throws -> [Alert] {
        try dbPool.read { db in
            try AlertRecord.order(Column("createdAt").asc).fetchAll(db)
        }.compactMap { $0.toDomain() }
    }

    func active() throws -> [Alert] {
        try all().filter { $0.isActive }
    }

    func upsert(_ alert: Alert) throws {
        try dbPool.write { db in
            try AlertRecord.from(alert).save(db)
        }
    }

    /// The rule editor may have been open while a notification arrived.
    func saveRule(_ rule: Alert, editing: Bool) throws {
        try dbPool.write { db in
            var record = AlertRecord.from(rule)
            guard editing else {
                try record.insert(db)
                return
            }
            guard let current = try AlertRecord.fetchOne(db, key: record.id) else { throw StoreError.changed }
            record.lastTriggeredAt = current.lastTriggeredAt
            record.lastTriggerDay = current.lastTriggerDay
            record.triggerCountToday = current.triggerCountToday
            record.isActive = current.isActive
            try record.update(db)
        }
    }

    func setActive(_ active: Bool, id: UUID) throws {
        try dbPool.write { db in
            try db.execute(sql: "UPDATE alert SET isActive = ? WHERE id = ?", arguments: [active, id.uuidString])
            guard db.changesCount == 1 else { throw StoreError.changed }
        }
    }

    func delete(id: UUID) throws {
        _ = try dbPool.write { db in
            try AlertRecord.deleteOne(db, key: id.uuidString)
        }
    }

    func deleteAll() throws {
        _ = try dbPool.write { db in
            try AlertRecord.deleteAll(db)
        }
    }

    /// 标记触发:更新 lastTriggeredAt + 累加当天计数。
    func record(_ alert: Alert, quote: Quote, at date: Date, evidence: AlertEvidence? = nil) throws {
        let todayKey = alert.dayKey(at: date)
        let id = alert.id
        try dbPool.write { db in
            // 跨天先重置 count
            try db.execute(
                sql: """
                UPDATE alert
                SET triggerCountToday = CASE WHEN lastTriggerDay = ? THEN triggerCountToday + 1 ELSE 1 END,
                    lastTriggerDay = ?,
                    lastTriggeredAt = ?
                WHERE id = ? AND isActive = 1
                """,
                arguments: [todayKey, todayKey, date, id.uuidString]
            )
            guard db.changesCount == 1 else { throw StoreError.invalidRecord }
            try Journal.save(AlertEvent(alertID: id, date: date, symbol: quote.symbol,
                                        price: quote.price, changePct: quote.changePct, evidence: evidence), in: db)
        }
    }

    func observeAll() -> AsyncStream<[Alert]> {
        AsyncStream { continuation in
            let observation = ValueObservation.tracking { db -> [Alert] in
                try AlertRecord.order(Column("createdAt").asc).fetchAll(db).compactMap { $0.toDomain() }
            }
            let cancellable = observation.start(in: dbPool, onError: { _ in }) { items in
                continuation.yield(items)
            }
            continuation.onTermination = { @Sendable _ in
                cancellable.cancel()
            }
        }
    }
}
