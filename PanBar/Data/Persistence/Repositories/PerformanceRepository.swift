import Foundation
import GRDB

extension SessionReturn: JournalEntry { static let kind = "sessionReturn" }

extension CloseCheck: JournalEntry { static let kind = "closeCheck" }

extension PortfolioRepository {
    func closeChecks(scope: UUID?, market: Market, days: [ExchangeDay]) async throws -> [CloseCheck] {
        guard let first = days.last, let last = days.first else { return [] }
        let prefix = SessionReturn.prefix(scope: scope, market: market)
        return try await dbPool.read { db in
            let data = try Data.fetchAll(db, sql: """
                SELECT payload FROM journal WHERE kind = ? AND key BETWEEN ? AND ?
                """, arguments: [CloseCheck.kind, prefix + first.id, prefix + last.id])
            return try data.map { try JSONDecoder().decode(CloseCheck.self, from: $0) }
        }
    }

    func correctClose(_ correction: CloseCorrection) async throws {
        try await dbPool.write { db in
            let row = correction.replacement
            let data = try Data.fetchOne(db, sql: "SELECT payload FROM journal WHERE kind = ? AND key = ?",
                                         arguments: [SessionReturn.kind, row.id])
            let current = try data.map { try JSONDecoder().decode(SessionReturn.self, from: $0) }
            guard current == correction.expected else { throw StoreError.changed }
            if let id = row.portfolioID {
                guard try Self.accounts(in: db, base: .cny).contains(where: { $0.id == id })
                else { throw StoreError.changed }
            }
            try Journal.save(row, in: db)
        }
    }

    /// The journal primary key (kind, key) orders ISO days within one scope.
    /// A range per market bounds both the SQLite scan and the JSON decoding.
    func recentSessions(scope: UUID?, markets: [Market], through date: Date, limit: Int) async throws -> [SessionReturn] {
        guard limit > 0 else { return [] }
        return try await dbPool.read { db in
            let decoder = JSONDecoder()
            var result: [SessionReturn] = []
            for market in Set(markets) {
                let start = SessionReturn.prefix(scope: scope, market: market)
                let end = start + MarketClock.dateString(date, tz: market.timeZone)
                let rows = try Data.fetchAll(db, sql: """
                    SELECT payload FROM journal
                    WHERE kind = ? AND key >= ? AND key <= ?
                    ORDER BY key DESC LIMIT ?
                    """, arguments: [SessionReturn.kind, start, end, limit])
                for data in rows {
                    let row = try decoder.decode(SessionReturn.self, from: data)
                    guard row.portfolioID == scope, row.market == market, row.valid else {
                        throw StoreError.invalidRecord
                    }
                    result.append(row)
                }
            }
            return result
        }
    }

    func recordSessions(_ sessions: [SessionReturn], checks: [CloseCheck] = []) async throws {
        try await dbPool.write { db in
            for check in checks { try Journal.save(check, in: db) }
            for var session in sessions {
                guard session.valid else { throw StoreError.invalidRecord }
                if let data = try Data.fetchOne(db, sql: "SELECT payload FROM journal WHERE kind=? AND key=?",
                                                arguments: [SessionReturn.kind, session.id]) {
                    let old = try JSONDecoder().decode(SessionReturn.self, from: data)
                    if old.isManual {
                        var manual = old
                        manual.benchmarks.merge(session.benchmarks) { confirmed, _ in confirmed }
                        session = manual
                    } else {
                        session.benchmarks.merge(old.benchmarks) { current, _ in current }
                    }
                }
                try Journal.save(session, in: db)
            }
        }
    }
}
