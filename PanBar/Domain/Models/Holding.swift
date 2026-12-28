import Foundation

struct Holding: Equatable, Codable, Sendable, Identifiable {
    let id: UUID
    var portfolioID: UUID? = nil
    var symbol: SymbolID
    var name: String
    var quantity: Decimal
    var costPrice: Decimal
    var currency: Currency
    var note: String?
    var industry: String? = nil
    var assetClass: AssetClass? = nil
    var inTicker: Bool
    var sortOrder: Int
    var createdAt: Date

    init(
        id: UUID = UUID(),
        portfolioID: UUID? = nil,
        symbol: SymbolID,
        name: String,
        quantity: Decimal,
        costPrice: Decimal,
        currency: Currency? = nil,
        note: String? = nil,
        industry: String? = nil,
        assetClass: AssetClass? = nil,
        inTicker: Bool = true,
        sortOrder: Int = 0,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.portfolioID = portfolioID
        self.symbol = symbol
        self.name = name
        self.quantity = quantity
        self.costPrice = costPrice
        self.currency = currency ?? symbol.market.defaultCurrency
        self.note = note
        self.industry = industry
        self.assetClass = assetClass
        self.inTicker = inTicker
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }
}
