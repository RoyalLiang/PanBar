import Foundation

enum AssetClass: String, Codable, Sendable, CaseIterable, Identifiable {
    case stock, etf, fund, bond, other, cash
    var id: Self { self }
    var title: String {
        switch self {
        case .stock: return L("assets.stock")
        case .etf: return "ETF"
        case .fund: return L("assets.fund")
        case .bond: return L("assets.bond")
        case .other: return L("assets.other")
        case .cash: return L("cash.balance")
        }
    }

    static var securities: [Self] { allCases.filter { $0 != .cash } }
    static func live(_ snap: PortfolioSnapshot) -> [Self: Decimal]? {
        guard snap.hasCompleteValuation, !snap.hasEstimate, !snap.positions.isEmpty else { return nil }
        var values: [Self: Decimal] = [:]
        for position in snap.positions {
            guard let value = position.baseMarketValue else { return nil }
            values[position.holding.assetClass ?? .other, default: 0] += value
        }
        return values
    }
}

/// User-entered rate for a specific settlement or closing balance, quoted
/// as reporting currency per unit of the ledger currency on that day.
struct HistoricRate: Codable, Equatable, Sendable {
    let base: Currency
    let value: Decimal
    var valid: Bool { !value.isNaN && value >= Decimal(string: "0.00000001")! && value <= 100_000 }
}

extension CashLine {
    var allocation: [AssetClass: Decimal] {
        guard let equity, action == .balance else { return [:] }
        var values = classes ?? [:]
        let residual = equity - amount - values.values.reduce(0,+)
        if residual > 0 { values[.other, default: 0] += residual }
        values[.cash] = amount
        return values
    }

    func rate(unit: Currency, base: Currency) -> Decimal? {
        if base == unit { return 1 }
        guard let fx, fx.base == base, fx.valid else { return nil }
        return fx.value
    }
}

struct AssetReport: Sendable {
    enum Issue: String, Sendable {
        case balances, gap, dates, exchange, fx
        var title: String {
            switch self {
            case .balances: return L("assets.balances")
            case .gap: return L("assets.gap")
            case .dates: return L("assets.dates")
            case .exchange: return L("assets.pair")
            case .fx: return L("assets.fxMissing")
            }
        }
    }
    let account: UUID
    let base: Currency
    let ledgers: [CashLedger]
    private(set) var issue: Issue?
    private(set) var detail = ""
    private(set) var end: String?
    private(set) var start: String?
    private(set) var total: Decimal?
    private(set) var allocation: [AssetClass:Decimal] = [:]
    private(set) var gain: Decimal?
    private(set) var moneyWeighted: Double?
    private(set) var net: Decimal?

    init(account: UUID, base: Currency, ledgers input: [CashLedger]) {
        self.account = account
        self.base = base
        ledgers = input.filter { $0.account == account && !$0.lines.isEmpty }
        let reports = ledgers.map(CashReport.init)
        guard !reports.isEmpty, let lastDay = reports.first?.last?.day,
              Set(ledgers.map(\.currency)).count == reports.count else { issue = .balances; return }
        var totals: [AssetClass: Decimal] = [:]
        for report in reports {
            detail = report.currency.rawValue
            guard let last = report.last else { issue = .balances; return }
            guard last.day == lastDay else { issue = .dates; return }
            if let gap = report.gap { issue = .gap; detail += " · " + gap.day; return }
            guard let rate = last.rate(unit: report.currency, base: base) else {
                issue = .fx; detail += " · " + last.day; return
            }
            for (key, value) in last.allocation { totals[key, default: 0] += value * rate }
        }
        allocation = totals
        end = lastDay
        let ending = totals.values.reduce(0,+)
        total = ending
        guard let firstDay = reports.first?.first?.day, firstDay < lastDay else {
            issue = .balances; detail = ""; return
        }
        var initial: Decimal = 0
        var external: [String:Decimal] = [:]
        var transfers: [String: [(Currency,CashLine)]] = [:]
        for (ledger, report) in zip(ledgers, reports) {
            let unit = ledger.currency
            detail = unit.rawValue
            guard let first = report.first, first.day == firstDay, let equity = first.equity else {
                issue = .dates; return
            }
            guard let rate = first.rate(unit: unit, base: base) else {
                issue = .fx; detail += " · " + first.day; return
            }
            initial += equity * rate
            for row in ledger.lines where row.day > firstDay && row.day <= lastDay {
                if row.isExchange {
                    transfers[row.id, default: []].append((unit, row))
                } else if row.external != 0 {
                    guard let fx = row.rate(unit: unit, base: base) else {
                        issue = .fx; detail += " · " + row.day + " · " + row.id; return
                    }
                    external[row.day, default: 0] += fx * row.external
                }
            }
        }
        for (id, pair) in transfers {
            guard pair.count == 2, pair[0].0 != pair[1].0, pair[0].1.day == pair[1].1.day,
                  pair[0].1.action != pair[1].1.action else { issue = .exchange; detail = id; return }
        }
        start = firstDay
        detail = ""
        let flows = external.values.reduce(0,+)
        net = flows
        gain = ending - initial - flows
        moneyWeighted = CashReport.moneyReturn(initial: initial, terminal: ending,
                                                start: firstDay, end: lastDay, flows: external)
    }
}
