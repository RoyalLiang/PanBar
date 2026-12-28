import Foundation

/// Existing manually entered holdings with a nil portfolioID belong to the default account.
struct Portfolio: Identifiable, Codable, Equatable, Sendable {
    static let defaultID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    var id = UUID()
    var name: String
    var baseCurrency: Currency
    var included = true
}

extension Holding {
    var account: UUID { portfolioID ?? Portfolio.defaultID }
}

struct DailyValue: Codable, Identifiable, Equatable, Sendable {
    var id: String { (account?.uuidString ?? "all") + currency.rawValue + day }
    let account: UUID?
    let day: String
    let currency: Currency
    let value: Decimal
    let pnl: Decimal

    init?(_ snapshot: PortfolioSnapshot, zone: TimeZone = .current) {
        guard snapshot.hasCompleteValuation, !snapshot.hasEstimate, !snapshot.positions.isEmpty else { return nil }
        account = snapshot.portfolioID
        day = MarketClock.dateString(snapshot.asOf, tz: zone)
        currency = snapshot.baseCurrency
        value = snapshot.totalAssets
        pnl = snapshot.allTimePnL
    }
}

/// Manual holdings can be used as opening balances. Realized P&L belongs
/// to the transaction, so a full exit does not erase it.
struct Trade: Identifiable, Equatable, Codable, Sendable {
    enum Kind: String, CaseIterable, Codable, Sendable { case buy, sell, dividend, split }
    var id = UUID()
    var date: Date
    let account: UUID
    let holdingID: UUID
    let symbol: SymbolID
    let kind: Kind
    let quantity: Decimal
    let price: Decimal
    let fee: Decimal
    var realized: Decimal = 0
    var quantityBefore: Decimal?
    var recordedAt: Date?
    var splitPreviousClose: Decimal?

    enum Validation: Error { case invalid, insufficientShares, outOfOrder }

    /// Apply in posting order, using average cost. A split uses a ratio,
    /// a dividend uses the total gross cash amount in the native currency.
    mutating func apply(to holding: inout Holding) throws {
        guard holding.id == holdingID, holding.symbol == symbol, holding.account == account,
              fee >= 0, quantity > 0, price >= 0, symbol.isValid else { throw Validation.invalid }
        realized = 0
        switch kind {
        case .buy:
            guard price > 0 else { throw Validation.invalid }
            let cost = holding.costPrice * holding.quantity + price * quantity + fee
            holding.quantity += quantity
            holding.costPrice = cost / holding.quantity
        case .sell:
            guard price > 0 else { throw Validation.invalid }
            guard quantity <= holding.quantity else { throw Validation.insufficientShares }
            realized = (price - holding.costPrice) * quantity - fee
            holding.quantity -= quantity
        case .dividend:
            guard price > 0, price >= fee, holding.quantity > 0 else { throw Validation.invalid }
            realized = price - fee
        case .split:
            guard fee == 0, holding.quantity > 0 else { throw Validation.invalid }
            holding.costPrice /= quantity
            holding.quantity *= quantity
        }
    }
}
