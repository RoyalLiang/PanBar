import Foundation
import GRDB

extension SessionReturn: JournalEntry { static let kind = "sessionReturn" }

extension PortfolioRepository {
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

    func recordSessions(_ sessions: [SessionReturn]) async throws {
        try await dbPool.write { db in
            for var session in sessions {
                guard session.valid else { throw StoreError.invalidRecord }
                if let data = try Data.fetchOne(db, sql: "SELECT payload FROM journal WHERE kind=? AND key=?",
                                                arguments: [SessionReturn.kind, session.id]) {
                    let old = try JSONDecoder().decode(SessionReturn.self, from: data)
                    session.benchmarks.merge(old.benchmarks) { current, _ in current }
                }
                try Journal.save(session, in: db)
            }
        }
    }
}
