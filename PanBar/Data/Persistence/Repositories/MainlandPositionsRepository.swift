import Foundation
import GRDB

extension PortfolioRepository {
    /// Recheck the destination and every matched lot inside the same transaction.
    /// A partial export may omit stocks. Absence never implies a sale.
    @discardableResult
    func applyPositions(_ review: MainlandPositions.Review) throws -> [Holding] {
        try dbPool.write { db in
            let current = try SettingRecord.fetchOne(db, key: Self.selection)?.value
            let base = try SettingRecord.fetchOne(db, key: SettingsRepository.Keys.baseCurrency)?.value
            let unit = Currency(rawValue: base ?? Locale.current.currency?.identifier ?? "CNY") ?? .cny
            let account = review.account
            guard account.id.uuidString == current, account.baseCurrency == .cny,
                  try Self.accounts(in: db, base: unit).contains(account) else { throw StoreError.changed }
            let holdings = try HoldingRecord.fetchAll(db).map { record -> Holding in
                guard let item = record.toDomain() else { throw StoreError.invalidRecord }
                return item
            }.filter { $0.account == account.id }
            let bySymbol = Dictionary(grouping: holdings, by: \.symbol)
            let now = Date()
            var applied = [Holding]()
            for edit in review.changes {
                guard (bySymbol[edit.id] ?? []) == (edit.before.map { [$0] } ?? []) else { throw StoreError.changed }
                if !edit.changed, let previous = edit.before {
                    applied.append(previous)
                    continue
                }
                let row = edit.row
                var item = edit.before ?? Holding(portfolioID: account.id, symbol: row.symbol, name: row.name,
                                                  quantity: Decimal(row.shares), costPrice: row.cost, assetClass: .stock)
                item.quantity = Decimal(row.shares)
                item.costPrice = row.cost
                if item.quantity != edit.before?.quantity {
                    // No execution time, proceeds or fees can be inferred from a snapshot.
                    try Journal.save(PositionAdjustment(id: item.id, account: item.account, symbol: item.symbol,
                                                        date: now, removed: false), in: db)
                }
                if edit.before == nil { try HoldingRecord.from(item).insert(db) }
                else { try HoldingRecord.from(item).update(db) }
                applied.append(item)
            }
            // Re-read new records once so the next update compares against the
            // database's persisted timestamp precision, not an in-memory Date.
            if review.changes.contains(where: { $0.before == nil }) {
                let ids = Set(applied.map(\.id))
                return try HoldingRecord.fetchAll(db).compactMap { record in
                    guard let item = record.toDomain(), ids.contains(item.id) else { return nil }
                    return item
                }
            }
            return applied
        }
    }
}
