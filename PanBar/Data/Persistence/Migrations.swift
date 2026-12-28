import Foundation
import GRDB

enum Migrations {
    static func register(_ dbPool: DatabasePool) throws {
        try migrations().migrate(dbPool)
    }

    static func migrations() -> DatabaseMigrator {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1") { db in
            try db.create(table: "holding") { t in
                t.column("id", .text).primaryKey()
                t.column("code", .text).notNull()
                t.column("market", .text).notNull()
                t.column("name", .text).notNull().defaults(to: "")
                t.column("quantity", .text).notNull()      // Decimal 序列化为字符串保证精度
                t.column("costPrice", .text).notNull()
                t.column("currency", .text).notNull()
                t.column("note", .text)
                t.column("createdAt", .datetime).notNull()
            }

            try db.create(table: "watchItem") { t in
                t.column("id", .text).primaryKey()
                t.column("code", .text).notNull()
                t.column("market", .text).notNull()
                t.column("name", .text).notNull().defaults(to: "")
                t.column("order", .integer).notNull().defaults(to: 0)
                t.column("createdAt", .datetime).notNull()
            }

            try db.create(table: "appSetting") { t in
                t.column("key", .text).primaryKey()
                t.column("value", .text).notNull()
            }

            try db.create(table: "fxCache") { t in
                t.column("pair", .text).primaryKey()
                t.column("rate", .text).notNull()
                t.column("asOf", .datetime).notNull()
            }
        }

        migrator.registerMigration("v2_alerts") { db in
            try db.create(table: "alert") { t in
                t.column("id", .text).primaryKey()
                t.column("code", .text).notNull()
                t.column("market", .text).notNull()
                t.column("name", .text).notNull().defaults(to: "")
                t.column("condition", .text).notNull()
                t.column("threshold", .text).notNull()
                t.column("isActive", .boolean).notNull().defaults(to: true)
                t.column("lastTriggeredAt", .datetime)
                t.column("cooldownSeconds", .integer).notNull().defaults(to: 300)
                t.column("createdAt", .datetime).notNull()
            }
        }

        migrator.registerMigration("v3_in_ticker") { db in
            try db.alter(table: "holding") { t in
                t.add(column: "inTicker", .boolean).notNull().defaults(to: true)
            }
            try db.alter(table: "watchItem") { t in
                t.add(column: "inTicker", .boolean).notNull().defaults(to: true)
            }
        }

        migrator.registerMigration("v4_alert_advanced") { db in
            try db.alter(table: "alert") { t in
                t.add(column: "secondaryCondition", .text)
                t.add(column: "secondaryThreshold", .text)
                t.add(column: "conditionLogic", .text).notNull().defaults(to: "and")
                t.add(column: "maxTriggersPerDay", .integer)            // null = 无限
                t.add(column: "triggerCountToday", .integer).notNull().defaults(to: 0)
                t.add(column: "lastTriggerDay", .text)                  // "YYYY-MM-DD"
                t.add(column: "tradingHoursOnly", .boolean).notNull().defaults(to: false)
                t.add(column: "weekdaysOnly", .boolean).notNull().defaults(to: false)
            }
        }

        // 行情磁盘缓存:首次打开 popover 时用,避免空列表等网络
        migrator.registerMigration("v5_quote_cache") { db in
            try db.create(table: "quoteCache") { t in
                t.column("symbolKey", .text).primaryKey()    // SymbolID.storageKey
                t.column("code", .text).notNull()
                t.column("market", .text).notNull()
                t.column("name", .text).notNull().defaults(to: "")
                t.column("price", .text).notNull()           // Decimal
                t.column("prevClose", .text).notNull()
                t.column("currency", .text).notNull()
                t.column("isClosed", .boolean).notNull().defaults(to: false)
                t.column("asOf", .datetime).notNull()
            }
        }

        // 持仓加 sortOrder 列(自选已经有 order),用户可拖拽改顺序
        migrator.registerMigration("v6_holding_sort_order") { db in
            try db.alter(table: "holding") { t in
                t.add(column: "sortOrder", .integer).notNull().defaults(to: 0)
            }
            // 初始化:按 createdAt 升序给 sortOrder 0,1,2...,这样老用户拖前的默认顺序
            // 跟之前看到的一致,不会一更新就乱
            let ids = try String.fetchAll(db, sql: "SELECT id FROM holding ORDER BY createdAt ASC")
            for (i, id) in ids.enumerated() {
                try db.execute(sql: "UPDATE holding SET sortOrder = ? WHERE id = ?", arguments: [i, id])
            }
        }

        migrator.registerMigration("v7_portfolios") { db in
            // nil is the existing default account. Leave legacy IDs and cost basis intact.
            try db.alter(table: "holding") { t in t.add(column: "portfolioID", .text) }
            try db.alter(table: "alert") { t in t.add(column: "crossingOnly", .boolean) }
            try db.create(table: "journal") { t in
                t.column("kind", .text).notNull()
                t.column("key", .text).notNull()
                t.column("payload", .blob).notNull()
                t.primaryKey(["kind", "key"])
            }
        }

        migrator.registerMigration("v8_journal_dates") { db in
            try db.alter(table: "journal") { t in t.add(column: "effectiveAt", .double) }
            try db.create(index: "journalEffectiveAt", on: "journal", columns: ["kind", "effectiveAt"])
            // Older payloads use JSONEncoder's reference-date seconds.
            try db.execute(sql: """
                UPDATE journal SET effectiveAt = json_extract(CAST(payload AS TEXT), '$.date') + 978307200
                WHERE kind IN ('trade', 'alertEvent')
                """)
        }

        migrator.registerMigration("v9_holding_industry") { db in
            try db.alter(table: "holding") { t in t.add(column: "industry", .text) }
        }

        migrator.registerMigration("v10_private_review_notes") { db in
            try db.create(table: "reviewNote") { t in
                t.column("id", .text).primaryKey()
                t.column("scope", .text).notNull().indexed()
                t.column("payload", .blob).notNull()
            }
        }

        migrator.registerMigration("v11_asset_classes") { db in
            try db.alter(table: "holding") { t in t.add(column: "assetClass", .text) }
        }

        migrator.registerMigration("v12_research") { db in
            try db.create(table: "localResearch") { t in
                t.column("id", .text).primaryKey()
                t.column("stamp", .text).notNull()
                t.column("enabled", .boolean).notNull().indexed()
                t.column("payload", .blob).notNull()
            }
        }

        return migrator
    }
}
