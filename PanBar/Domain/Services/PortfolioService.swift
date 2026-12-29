import Foundation

struct PortfolioInputs: Sendable {
    var holdings: [Holding]
    var watchlist: [WatchItem]
    var alertSymbols: Set<SymbolID>
    var baseCurrency: Currency
    var portfolio: Portfolio? = nil
    var trades: [Trade] = []
    var adjustments: [PositionAdjustment] = []

    func currentSession(at now: Date, clock: MarketClock) -> Self {
        var result = self
        let markets = Set(trades.map(\.symbol.market))
        let starts = Dictionary(uniqueKeysWithValues: markets.map { ($0, clock.sessionDay($0, at: now)) })
        result.trades = trades.filter { MarketClock.dateString($0.date, tz: $0.symbol.market.timeZone) >= (starts[$0.symbol.market] ?? "") }
        return result
    }

    var symbols: Set<SymbolID> {
        Set(holdings.map(\.symbol)).union(watchlist.map(\.symbol)).union(alertSymbols).union(trades.map(\.symbol))
    }
}

protocol PortfolioReading: Sendable {
    func loadPortfolio() throws -> PortfolioInputs
    func savedQuotes() -> [SymbolID: Quote]
}

actor PortfolioService {
    private let store: PortfolioReading
    private let provider: QuoteProvider
    private let fx: FXService
    private let clock: MarketClock

    init(store: PortfolioReading, provider: QuoteProvider, fx: FXService, clock: MarketClock = MarketClock()) {
        self.clock = clock
        self.store = store
        self.provider = provider
        self.fx = fx
    }

    func localSnapshot(cached: [SymbolID: Quote], openMarkets: Set<Market>) async throws -> PortfolioSnapshot {
        let input = try store.loadPortfolio().currentSession(at: Date(), clock: clock)
        var prices = cached
        if !input.symbols.isSubset(of: cached.keys) {
            prices.merge(store.savedQuotes()) { current, disk in current.timestamp >= disk.timestamp ? current : disk }
        }
        return Self.assemble(input, updates: [:], cached: prices, converter: await fx.currentConverter(),
                             openMarkets: openMarkets, clock: clock)
    }

    func computeSnapshot(cached: [SymbolID: Quote], fetch: Bool = true,
                         openMarkets: Set<Market>? = nil, retainingFresh: Set<SymbolID> = [],
                         reuseCloses: Bool = false) async throws -> PortfolioSnapshot {
        let input = try store.loadPortfolio().currentSession(at: Date(), clock: clock)
        var updates: [SymbolID: Quote] = [:]
        var retained = fetch ? Set<SymbolID>() : retainingFresh
        if fetch, reuseCloses, let openMarkets, !openMarkets.isEmpty {
            let now = Date()
            let closes = Dictionary(uniqueKeysWithValues: Set(input.symbols.map(\.market)).subtracting(openMarkets).map {
                ($0, clock.referenceClose($0, at: now))
            })
            retained = retainingFresh.intersection(input.symbols).filter { id in
                guard let close = closes[id.market], let quote = cached[id], quote.timestamp >= close else { return false }
                return quote.isTimely(at: now, sessionClose: close)
            }
        }
        let wanted = input.symbols.subtracting(retained)
        if fetch && !wanted.isEmpty {
            updates = (try? await provider.fetch(Array(wanted))) ?? [:]
        }
        try Task.checkCancellation()
        var snapshot = Self.assemble(input, updates: updates, cached: cached, converter: await fx.currentConverter(),
                                     openMarkets: openMarkets, clock: clock, retainingFresh: retained)
        if fetch { snapshot.retainedCloses = retained }
        return snapshot
    }

    static func assemble(_ input: PortfolioInputs, updates: [SymbolID: Quote], cached: [SymbolID: Quote],
                         converter: CurrencyConverter, now: Date = Date(),
                         openMarkets: Set<Market>? = nil, clock: MarketClock = MarketClock(),
                         retainingFresh: Set<SymbolID> = []) -> PortfolioSnapshot {
        let requested = input.symbols
        let open = openMarkets ?? Set(Market.allCases.filter { clock.status($0, at: now) == .open })
        let closes = Dictionary(uniqueKeysWithValues: Set(requested.map(\.market)).subtracting(open).map {
            ($0, clock.referenceClose($0, at: now))
        })
        let valid = updates.filter { requested.contains($0.key) && $0.key == $0.value.symbol && $0.value.isValid }
        let merged = cached.filter { requested.contains($0.key) }.merging(valid) { old, new in
            let close = closes[new.symbol.market]
            let oldTimely = old.isTimely(at: now, sessionClose: close)
            let newTimely = new.isTimely(at: now, sessionClose: close)
            if oldTimely != newTimely { return oldTimely ? old : new }
            // Before the next opening, feeds may already use tomorrow's date.
            // Keep the previous session's usable mark even if it was stamped late.
            if !oldTimely, let close, old.symbol == new.symbol, old.isValid,
               old.timestamp <= now, new.timestamp > old.timestamp {
                let zone = new.symbol.market.timeZone
                let session = MarketClock.dateString(close, tz: zone)
                if MarketClock.dateString(old.timestamp, tz: zone) == session,
                   MarketClock.dateString(new.timestamp, tz: zone) != session,
                   clock.canEstimateSession(with: old, at: now) { return old }
            }
            return old.isValid && old.timestamp <= now && old.timestamp > new.timestamp ? old : new
        }
        var result = computeSnapshotSync(holdings: input.holdings, quotes: merged, converter: converter,
                                         baseCurrency: input.baseCurrency, now: now)
        result.freshSymbols = Set(valid.compactMap { key, quote in
            result.allQuotes[key] == quote ? key : nil
        })
        result.freshSymbols.formUnion(retainingFresh.intersection(result.allQuotes.keys))
        result.cachedSymbols = Set(result.allQuotes.keys).subtracting(result.freshSymbols)
        result.delayedSymbols = Set(result.allQuotes.compactMap { key, quote in
            quote.isTimely(at: now, sessionClose: closes[key.market]) ? nil : key
        })
        result.missingSymbols = requested.subtracting(result.allQuotes.keys)
        result.watchlist = input.watchlist
        result.portfolioID = input.portfolio?.id
        result.portfolioName = input.portfolio?.name
        result.attribution = DayAttribution.calculate(input: input, snapshot: result, converter: converter, clock: clock)
        return result
    }

    static func computeSnapshotSync(
        holdings: [Holding],
        quotes: [SymbolID: Quote],
        converter: CurrencyConverter,
        baseCurrency: Currency,
        now: Date = Date()
    ) -> PortfolioSnapshot {
        var positions: [HoldingPosition] = []
        var totalAssets: Decimal = 0
        var totalCost: Decimal = 0
        var todayPnL: Decimal = 0
        var allTimePnL: Decimal = 0

        var missingCurrencies = Set<Currency>()
        var staleFX = false
        let valid = quotes.filter { $0.key == $0.value.symbol && $0.value.isValid }
        for h in holdings {
            let q = valid[h.symbol]
            guard let price = q?.price else {
                // Keep the row visible. Do not invent a market value from cost.
                positions.append(HoldingPosition(holding: h, quote: nil, marketValue: 0,
                    pnl: 0, pnlPct: 0, todayPnL: 0, baseMarketValue: nil, baseTodayPnL: nil, basePnL: nil))
                continue
            }
            let prevClose = q?.prevClose ?? price
            let marketValue = price * h.quantity
            let costValue = h.costPrice * h.quantity
            let pnl = marketValue - costValue
            let pnlPct: Double = {
                guard costValue > 0 else { return 0 }
                return (pnl / costValue as NSDecimalNumber).doubleValue
            }()
            let dayPnL = (price - prevClose) * h.quantity

            let baseMarketValue = converter.convert(marketValue, from: h.currency, to: baseCurrency)
            let baseTodayPnL = converter.convert(dayPnL, from: h.currency, to: baseCurrency)
            let basePnL = converter.convert(pnl, from: h.currency, to: baseCurrency)
            let baseCost = converter.convert(costValue, from: h.currency, to: baseCurrency)

            if baseMarketValue == nil { missingCurrencies.insert(h.currency) }
            if converter.isStale(from: h.currency, to: baseCurrency, at: now) { staleFX = true }

            positions.append(HoldingPosition(
                holding: h,
                quote: q,
                marketValue: marketValue,
                pnl: pnl,
                pnlPct: pnlPct,
                todayPnL: dayPnL,
                baseMarketValue: baseMarketValue,
                baseTodayPnL: baseTodayPnL,
                basePnL: basePnL
            ))

            if let bv = baseMarketValue { totalAssets += bv }
            if let bc = baseCost { totalCost += bc }
            if let bt = baseTodayPnL { todayPnL += bt }
            if let bp = basePnL { allTimePnL += bp }
        }

        let todayPnLPct: Double = {
            let base = totalAssets - todayPnL
            guard base > 0 else { return 0 }
            return (todayPnL / base as NSDecimalNumber).doubleValue
        }()
        let allTimePnLPct: Double = {
            guard totalCost > 0 else { return 0 }
            return (allTimePnL / totalCost as NSDecimalNumber).doubleValue
        }()

        return PortfolioSnapshot(
            baseCurrency: baseCurrency,
            totalAssets: totalAssets,
            totalCost: totalCost,
            todayPnL: todayPnL,
            todayPnLPct: todayPnLPct,
            allTimePnL: allTimePnL,
            allTimePnLPct: allTimePnLPct,
            positions: positions,
            allQuotes: valid,
            asOf: now,
            freshSymbols: Set(valid.keys),
            missingSymbols: Set(holdings.map(\.symbol)).subtracting(valid.keys),
            missingCurrencies: missingCurrencies, staleFX: staleFX
        )
    }

}
