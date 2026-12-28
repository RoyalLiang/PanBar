import Foundation
import GRDB

extension RiskBook: JournalEntry { static let kind = "riskBook" }

extension PortfolioRepository {
    private static func riskBook(scope: UUID?, in db: GRDB.Database) throws -> RiskBook {
        let empty = RiskBook(scope: scope)
        guard let raw = try Data.fetchOne(db, sql: "SELECT payload FROM journal WHERE kind = ? AND key = ?",
                                          arguments: [RiskBook.kind, empty.id]) else { return empty }
        let saved = try JSONDecoder().decode(RiskBook.self, from: raw)
        guard saved.scope == scope, saved.valid else { throw StoreError.invalidRecord }
        return saved
    }

    func riskBook(scope: UUID?) throws -> RiskBook {
        try dbPool.read { try Self.riskBook(scope: scope, in: $0) }
    }

    /// An editor can stay open through multiple ticks. Apply its policy to the
    /// most recent state, retaining new events and unaffected latches.
    func configureRisk(_ policy: RiskPolicy, scope: UUID?, replacing old: RiskPolicy) throws -> RiskBook {
        guard policy.valid else { throw StoreError.invalidRecord }
        return try dbPool.write { db in
            if let scope {
                guard try Self.accounts(in: db, base: .cny).contains(where: { $0.id == scope })
                else { throw StoreError.changed }
            }
            var latest = try Self.riskBook(scope: scope, in: db)
            guard latest.policy == old else { throw StoreError.changed }
            latest.configure(policy)
            try Journal.save(latest, in: db)
            return latest
        }
    }

    func persistRisk(_ next: RiskBook, replacing old: RiskBook) throws {
        guard next.scope == old.scope, next.policy == old.policy, next.valid else { throw StoreError.invalidRecord }
        try dbPool.write { db in
            guard try Self.riskBook(scope: old.scope, in: db) == old else { throw StoreError.changed }
            try Journal.save(next, in: db)
        }
    }
}
