import Foundation
import GRDB

extension CashLedger: JournalEntry { static let kind = "cashLedger" }

extension PortfolioRepository {
    static func cashLedger(account: UUID, currency: Currency, in db: GRDB.Database) throws -> CashLedger {
        let empty = CashLedger(account: account, currency: currency)
        guard let raw = try Data.fetchOne(db, sql: "SELECT payload FROM journal WHERE kind = ? AND key = ?",
                                          arguments: [CashLedger.kind, empty.id]) else { return empty }
        let ledger = try JSONDecoder().decode(CashLedger.self, from: raw)
        guard ledger.id == empty.id, ledger.valid else { throw StoreError.invalidRecord }
        return ledger
    }

    func cashLedger(account: UUID, currency: Currency) async throws -> CashLedger {
        try await dbPool.read { db in try Self.cashLedger(account: account, currency: currency, in: db) }
    }

    func assetReport(account: UUID, base: Currency) async throws -> AssetReport {
        try await dbPool.read { db in
            let ledgers = try Currency.allCases.map { try Self.cashLedger(account: account, currency: $0, in: db) }
            return AssetReport(account: account, base: base, ledgers: ledgers)
        }
    }

    func saveLedger(_ ledger: CashLedger, replacing old: CashLedger) async throws {
        guard ledger.id == old.id, ledger.valid else { throw StoreError.invalidRecord }
        try await dbPool.write { db in
            guard try Self.accounts(in: db, base: ledger.currency).contains(where: { $0.id == ledger.account }),
                  try Self.cashLedger(account: old.account, currency: old.currency, in: db) == old else {
                throw StoreError.changed
            }
            if ledger.lines.isEmpty {
                try db.execute(sql: "DELETE FROM journal WHERE kind=? AND key=?", arguments: [CashLedger.kind, old.id])
            } else {
                try Journal.save(ledger, in: db)
            }
        }
    }
}
