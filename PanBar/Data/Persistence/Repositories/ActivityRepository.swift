import Foundation
import GRDB

extension MarketActivity: JournalEntry { static let kind = "activity" }

extension PortfolioRepository {
    func saveActivity(_ rows: [MarketActivity]) async throws {
        guard !rows.isEmpty else { return }
        try await dbPool.write { db in
            for row in rows { try Journal.save(row, in: db) }
            try db.execute(sql: """
                DELETE FROM journal WHERE kind = 'activity' AND rowid IN (
                    SELECT rowid FROM journal WHERE kind = 'activity'
                    ORDER BY effectiveAt DESC, rowid DESC LIMIT -1 OFFSET 400
                )
                """)
        }
    }

    func activities(for scope: UUID?) async throws -> [MarketActivity] {
        try await dbPool.read { db in
            try Journal.list(MarketActivity.self, in: db)
                .filter { $0.portfolioID == scope }.sorted { $0.date > $1.date }
        }
    }
}
