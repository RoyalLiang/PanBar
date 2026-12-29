import Foundation

/// Cash flows are in the security's native currency. The day starts at the
/// market's prior close, independent of the Mac's local date.
struct DayContribution: Equatable, Sendable, Identifiable {
    let id: SymbolID
    let day: String
    var opening: Decimal = 0
    var ending: Decimal = 0
    var buys: Decimal = 0
    var sales: Decimal = 0
    var dividends: Decimal = 0
    var fees: Decimal = 0
    var profit: Decimal { ending - opening + sales - buys + dividends - fees }
    var capital: Decimal { opening + buys }
    var converted: Decimal?
    var convertedCapital: Decimal?
    var source: ProviderID?
    var quotedAt: Date?
    var estimated = false
}

struct DayAttribution: Equatable, Sendable {
    enum Gap: String, Sendable, Codable {
        case quote, history, split, fx
        var message: String {
            switch self {
            case .quote: return L("day.noQuote")
            case .history: return L("day.noHistory")
            case .split: return L("day.noSplit")
            case .fx: return L("day.noFX")
            }
        }
    }

    var rows: [DayContribution] = []
    var gaps: [SymbolID: Gap] = [:]
    // Keep indicative marks out of rows, total and capital used by history,
    // notifications and analysis. Only the presentation layer opts in.
    private var indicative: [DayContribution] = []
    var hasEstimates: Bool { !indicative.isEmpty }
    var display: Self {
        guard hasEstimates else { return self }
        var result = self
        for row in indicative where gaps[row.id] == .quote {
            result.gaps[row.id] = row.converted == nil ? .fx : nil
            result.rows.append(row)
        }
        result.rows.sort(by: Self.byImpact)
        return result
    }

    private static func byImpact(_ lhs: DayContribution, _ rhs: DayContribution) -> Bool {
        let a = lhs.converted?.magnitude ?? 0, b = rhs.converted?.magnitude ?? 0
        return a == b ? lhs.id.storageKey < rhs.id.storageKey : a > b
    }

    var days: Set<String> { Set(rows.map(\.day)) }
    var total: Decimal? {
        guard !rows.isEmpty, gaps.isEmpty else { return nil }
        return rows.compactMap(\.converted).reduce(0,+)
    }
    var capital: Decimal? {
        guard total != nil else { return nil }
        return rows.compactMap(\.convertedCapital).reduce(0,+)
    }

    static func calculate(input: PortfolioInputs, snapshot: PortfolioSnapshot,
                          converter: CurrencyConverter, clock: MarketClock) -> Self {
        var result = Self()
        let now = snapshot.asOf
        let markets = Set(input.holdings.map(\.symbol.market) + input.trades.map(\.symbol.market) +
                          input.adjustments.map(\.symbol.market))
        let days = Dictionary(uniqueKeysWithValues: markets.map { ($0, clock.sessionDay($0, at: now)) })
        let trades = input.trades.filter {
            MarketClock.dateString($0.date, tz: $0.symbol.market.timeZone) == days[$0.symbol.market]
        }
        let held = Dictionary(grouping: input.holdings, by: \.symbol)
        let posted = Dictionary(grouping: trades, by: \.symbol)
        for adjustment in input.adjustments where
            MarketClock.dateString(adjustment.date, tz: adjustment.symbol.market.timeZone) >= (days[adjustment.symbol.market] ?? "") {
            result.gaps[adjustment.symbol] = .history
        }
        for t in input.trades where MarketClock.dateString(t.date, tz: t.symbol.market.timeZone) > (days[t.symbol.market] ?? "") {
            result.gaps[t.symbol] = .history
        }
        for symbol in Set(held.keys).union(posted.keys) {
            guard result.gaps[symbol] == nil, let day = days[symbol.market] else { continue }
            let estimated = snapshot.estimated(symbol)
            guard let quote = snapshot.allQuotes[symbol],
                  MarketClock.dateString(quote.timestamp, tz: symbol.market.timeZone) == day,
                  !estimated || clock.canEstimateSession(with: quote, at: now) else {
                result.gaps[symbol] = .quote
                continue
            }
            let lots = held[symbol] ?? []
            let entries = posted[symbol] ?? []
            let current = Dictionary(uniqueKeysWithValues: lots.map { ($0.id, $0.quantity) })
            let grouped = Dictionary(grouping: entries, by: \.holdingID)
            var row = DayContribution(id: symbol, day: day)
            row.estimated = estimated
            row.source = quote.source
            row.quotedAt = quote.timestamp
            let splitReferences = Set(entries.filter { $0.kind == .split }.compactMap(\.splitPreviousClose))
            if entries.contains(where: { $0.kind == .split }) &&
                (splitReferences.count != 1 || (splitReferences.first ?? 0) <= 0) {
                result.gaps[symbol] = .split
                continue
            }
            for id in Set(current.keys).union(grouped.keys) {
                var qty = current[id] ?? 0
                row.ending += qty * quote.price
                for entry in (grouped[id] ?? []).reversed() {
                    row.fees += entry.fee
                    switch entry.kind {
                    case .buy: qty -= entry.quantity; row.buys += entry.quantity * entry.price
                    case .sell: qty += entry.quantity; row.sales += entry.quantity * entry.price
                    case .dividend: row.dividends += entry.price
                    case .split: qty /= entry.quantity
                    }
                    if qty < 0 || (entry.quantityBefore.map { $0 != qty } ?? false) {
                        result.gaps[symbol] = .history
                    }
                }
                row.opening += qty * (splitReferences.first ?? quote.prevClose)
            }
            guard result.gaps[symbol] == nil else { continue }
            let currency = symbol.market.defaultCurrency
            if !converter.isStale(from: currency, to: input.baseCurrency, at: now) {
                row.converted = converter.convert(row.profit, from: currency, to: input.baseCurrency)
                row.convertedCapital = converter.convert(row.capital, from: currency, to: input.baseCurrency)
            }
            if estimated {
                result.gaps[symbol] = .quote
                result.indicative.append(row)
            } else {
                if row.converted == nil { result.gaps[symbol] = .fx }
                result.rows.append(row)
            }
        }
        result.rows.sort(by: Self.byImpact)
        return result
    }
}

struct PositionAdjustment: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let account: UUID
    let symbol: SymbolID
    let date: Date
    let removed: Bool
}

extension MarketClock {
    func sessionDay(_ market: Market, at date: Date) -> String {
        let session = status(market, at: date) == .closed ? referenceClose(market, at: date) : date
        return Self.dateString(session, tz: market.timeZone)
    }
}
