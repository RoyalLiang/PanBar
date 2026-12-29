import Foundation

struct HoldingPosition: Identifiable, Equatable, Sendable {
    var id: UUID { holding.id }
    let holding: Holding
    let quote: Quote?
    /// Current market value in the holding's native currency.
    let marketValue: Decimal
    /// P&L (current - cost) in native currency.
    let pnl: Decimal
    /// P&L percent (e.g. 0.12 = +12%).
    let pnlPct: Double
    /// Today's P&L (price change today * qty) in native currency.
    let todayPnL: Decimal
    /// Market value converted to base currency (nil if FX unavailable).
    let baseMarketValue: Decimal?
    let baseTodayPnL: Decimal?
    let basePnL: Decimal?
}

struct PortfolioSnapshot: Equatable, Sendable {
    let baseCurrency: Currency
    let totalAssets: Decimal      // sum of baseMarketValue
    let totalCost: Decimal        // sum of cost in base currency
    let todayPnL: Decimal
    let todayPnLPct: Double
    let allTimePnL: Decimal
    let allTimePnLPct: Double
    let positions: [HoldingPosition]
    /// 全部本轮拉到的行情(持仓 + 自选合并),供菜单栏 ticker 和 Watchlist 行使用。
    let allQuotes: [SymbolID: Quote]
    let asOf: Date
    var freshSymbols: Set<SymbolID> = []
    // A previously confirmed close is still a valid mark, but it cannot trigger
    // another alert or advance the last successful download time.
    var retainedCloses: Set<SymbolID> = []
    var downloadedQuotes: [SymbolID: Quote] {
        freshQuotes.filter { !retainedCloses.contains($0.key) }
    }
    var cachedSymbols: Set<SymbolID> = []
    var delayedSymbols: Set<SymbolID> = []
    func estimated(_ symbol: SymbolID) -> Bool {
        cachedSymbols.contains(symbol) || delayedSymbols.contains(symbol)
    }
    var missingSymbols: Set<SymbolID> = []
    var missingCurrencies: Set<Currency> = []
    var staleFX = false
    var watchlist: [WatchItem] = []
    var portfolioID: UUID?
    var portfolioName: String?
    var attribution = DayAttribution()

    var hasCompleteValuation: Bool {
        missingCurrencies.isEmpty && positions.allSatisfy { $0.quote != nil }
    }

    var hasEstimate: Bool {
        staleFX || positions.contains { estimated($0.holding.symbol) }
    }

    var isPartial: Bool {
        !missingSymbols.isEmpty || !cachedSymbols.isEmpty || !delayedSymbols.isEmpty || !missingCurrencies.isEmpty || staleFX
    }

    var freshQuotes: [SymbolID: Quote] {
        allQuotes.filter { freshSymbols.contains($0.key) }
    }


    static let empty = PortfolioSnapshot(
        baseCurrency: .cny,
        totalAssets: 0,
        totalCost: 0,
        todayPnL: 0,
        todayPnLPct: 0,
        allTimePnL: 0,
        allTimePnLPct: 0,
        positions: [],
        allQuotes: [:],
        asOf: Date()
    )
}
