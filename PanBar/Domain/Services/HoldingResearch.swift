import Foundation

struct TradePrint: Codable, Sendable, Equatable {
    enum Side: String, Codable, Sendable { case buy, sell, unknown }
    let seconds: Int
    let price: Decimal
    let shares: Int
    let side: Side
    var amount: Decimal { price * Decimal(shares) }
    static func seconds(_ raw: String) -> Int? {
        let fields = raw.components(separatedBy: ":")
        guard fields.count == 3,
            fields.allSatisfy({ $0.utf8.count == 2 && $0.utf8.allSatisfy { (48...57).contains($0) } }),
            let h = Int(fields[0]), h < 24, let m = Int(fields[1]), m < 60, let s = Int(fields[2]), s < 60
        else { return nil }
        return h * 3600 + m * 60 + s
    }
    var time: String { String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60) }
}

struct TradeSample: Codable, Sendable, Equatable {
    let day: String
    let trades: [TradePrint]
    struct Flow: Equatable, Sendable {
        var buy: Decimal = 0, sell: Decimal = 0, unknown: Decimal = 0
        var count = 0
        var net: Decimal { buy - sell }
        var total: Decimal { buy + sell + unknown }
        var coverage: Double? { total > 0 ? NSDecimalNumber(decimal: (buy + sell) / total).doubleValue : nil }
        /// Include uncertainty before reporting even a within-sample direction.
        var sign: Int? { abs(net) > unknown ? (net > 0 ? 1 : -1) : nil }
    }
    func flow(minimum: Decimal) -> Flow {
        var f = Flow()
        for trade in trades where trade.amount >= minimum {
            f.count += 1
            switch trade.side {
            case .buy: f.buy += trade.amount
            case .sell: f.sell += trade.amount
            case .unknown: f.unknown += trade.amount
            }
        }
        return f
    }
}

struct AnalystReport: Codable, Equatable, Sendable {
    enum Rating: String, Codable, Sendable { case positive, neutral, negative }
    let day: String
    let source: String
    let rating: Rating
    let target: Double?
    var title: String?
    var infoCode: String?
    var link: URL? {
        guard let infoCode, infoCode.range(of: #"^AP[0-9]{10,30}$"#, options: .regularExpression) != nil else { return nil }
        return URL(string: "https://data.eastmoney.com/report/info/\(infoCode).html")
    }
}

struct ResearchConsensus: Sendable {
    var latest: [AnalystReport] = []
    var upgrades = 0, downgrades = 0
    var positive: Int { latest.filter { $0.rating == .positive }.count }
    var negative: Int { latest.filter { $0.rating == .negative }.count }
    var targets: [Double] { latest.compactMap(\.target).sorted() }
    var median: Double? {
        let t = targets
        guard !t.isEmpty else { return nil }
        return (t[(t.count - 1) / 2] + t[t.count / 2]) / 2
    }
    init(_ reports: [AnalystReport], through: String) {
        guard let last = StatementDay.ordinal(through) else { return }
        let recent = reports.filter {
            guard let n = StatementDay.ordinal($0.day) else { return false }
            return n <= last && last - n < 90
        }
        for group in Dictionary(grouping: recent, by: { $0.source.lowercased() }).values {
            let sorted = group.sorted { $0.day > $1.day }
            guard let first = sorted.first else { continue }
            latest.append(first)
            if sorted.count > 1 {
                let rank: [AnalystReport.Rating: Int] = [.positive: 1, .neutral: 0, .negative: -1]
                let delta = rank[first.rating]! - rank[sorted[1].rating]!
                if delta > 0 { upgrades += 1 }
                if delta < 0 { downgrades += 1 }
            }
        }
        latest.sort { ($0.day, $0.source) > ($1.day, $1.source) }
    }
}

/// Keep the denominator and quote date common across legs. A foreign holding
/// revalues as (1 + price shock) * (1 + FX shock), not their simple sum.
struct AssetScenario: Sendable {
    let total: Decimal
    let selected: Decimal
    let foreign: Decimal
    let priceImpact: Decimal
    let fxImpact: Decimal
    var combined: Decimal { priceImpact + fxImpact }
    var ratio: Double { NSDecimalNumber(decimal: combined / total).doubleValue }
    var weight: Double { NSDecimalNumber(decimal: selected / total).doubleValue }
    init?(snapshot: PortfolioSnapshot, symbol: SymbolID, currency: Currency, pricePercent: Int, fxPercent: Int) {
        guard snapshot.hasCompleteValuation, !snapshot.hasEstimate, snapshot.totalAssets > 0,
            snapshot.positions.allSatisfy({ $0.baseMarketValue != nil }),
            (-100...100).contains(pricePercent), (-100...100).contains(fxPercent)
        else { return nil }
        let holding = snapshot.positions.filter { $0.holding.symbol == symbol }
        guard !holding.isEmpty else { return nil }
        total = snapshot.totalAssets
        selected = holding.compactMap(\.baseMarketValue).reduce(0, +)
        let exposure = snapshot.positions.filter { $0.holding.currency == currency }.compactMap(\.baseMarketValue)
            .reduce(0, +)
        foreign = currency == snapshot.baseCurrency ? 0 : exposure
        priceImpact = selected * Decimal(pricePercent) / 100
        let overlap = holding.filter { $0.holding.currency == currency }.compactMap(\.baseMarketValue).reduce(0, +)
        fxImpact =
            currency == snapshot.baseCurrency
            ? 0 : (exposure + overlap * Decimal(pricePercent) / 100) * Decimal(fxPercent) / 100
    }
}

struct StatementScenario {
    let total: Decimal
    let exposure: Decimal
    let fxExposure: Decimal
    let impact: Decimal
    var weight: Double { NSDecimalNumber(decimal: exposure / total).doubleValue }
    init?(report: AssetReport, kind: AssetClass, currency: Currency, pricePercent: Int, fxPercent: Int) {
        guard let total = report.total, total > 0, report.allocation.values.allSatisfy({ $0 >= 0 }),
            (-100...100).contains(pricePercent), (-100...100).contains(fxPercent)
        else { return nil }
        var foreign: Decimal = 0
        var change: Decimal = 0
        for ledger in report.ledgers {
            guard let end = CashReport(ledger).last, let fx = end.rate(unit: ledger.currency, base: report.base)
            else { return nil }
            let hit = currency != report.base && ledger.currency == currency
            for (asset, value) in end.allocation {
                let native = value * fx
                let priceMove = asset == kind && kind != .cash ? native * Decimal(pricePercent) / 100 : 0
                if hit { foreign += native }
                change += priceMove + (hit ? (native + priceMove) * Decimal(fxPercent) / 100 : 0)
            }
        }
        self.total = total
        exposure = report.allocation[kind] ?? 0
        fxExposure = foreign
        impact = change
    }
}
/// Quotes belong to the statement date and currency. Only the resulting
/// class total is posted to the ledger, never a second position or cash flow.
enum StatementPricing {
    static func value(kind: AssetClass, units: String, quote: String, accrued: String) -> Decimal? {
        guard [.fund, .bond].contains(kind), let amount = MarketNumber.parse(units),
            let price = MarketNumber.parse(quote), amount > 0, amount <= 1e14, price > 0, price <= 1e9
        else { return nil }
        var result: Decimal
        if kind == .bond {
            guard let interest = MarketNumber.parse(accrued), interest >= 0, interest <= 1e9 else { return nil }
            result = amount * (price + interest) / 100
        } else {
            result = amount * price
        }
        var rounded = Decimal()
        NSDecimalRound(&rounded, &result, 6, .plain)
        return rounded > 0 && rounded < 1e15 ? rounded : nil
    }
}
