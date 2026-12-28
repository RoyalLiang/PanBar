import Foundation
import GRDB

extension SessionReturn: JournalEntry { static let kind = "sessionReturn" }

extension PortfolioRepository {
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
