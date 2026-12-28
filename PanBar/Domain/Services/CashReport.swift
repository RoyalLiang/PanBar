import Foundation

/// End-of-day statement balances are checkpoints, never cash movements.
/// Each currency is reconciled independently in statement dates.
struct CashReport: Sendable {
    struct Gap: Sendable {
        let day: String
        let difference: Decimal
    }

    let account: UUID
    let currency: Currency
    let first: CashLine?
    let last: CashLine?
    let checks: Int
    let outside: Int
    let gap: Gap?
    let latestCash: Decimal?
    let netExternal: Decimal
    let feesAndTaxes: Decimal
    let gain: Decimal?
    let moneyWeighted: Double?
    let timeWeighted: Double?

    var range: String? {
        guard let first, let last, first.day < last.day else { return nil }
        return first.day + " – " + last.day
    }

    init(_ ledger: CashLedger) {
        account = ledger.account
        currency = ledger.currency
        let rows = ledger.ordered
        let anchors = rows.filter { $0.action == .balance }
        first = anchors.first
        last = anchors.last
        checks = max(0, anchors.count - 1)
        let start = anchors.first?.day ?? ""
        let end = anchors.last?.day ?? ""
        var expected: Decimal?
        var firstGap: Gap?
        var external: [String: Decimal] = [:]
        var fees: Decimal = 0
        var excluded = 0
        for row in rows {
            if row.action == .balance {
                if let expected, expected != row.amount, firstGap == nil {
                    firstGap = Gap(day: row.day, difference: row.amount - expected)
                }
                expected = row.amount
                continue
            }
            if let cash = expected { expected = cash + row.delta }
            guard row.day > start, row.day <= end else { excluded += 1; continue }
            if row.external != 0 { external[row.day, default: 0] += row.external }
            if row.action == .fee || row.action == .tax { fees += row.amount }
        }
        gap = firstGap
        outside = excluded
        latestCash = expected
        netExternal = external.values.reduce(0, +)
        feesAndTaxes = fees
        guard anchors.count > 1, firstGap == nil, let initial = anchors.first?.equity,
              let terminal = anchors.last?.equity else {
            gain = nil
            moneyWeighted = nil
            timeWeighted = nil
            return
        }
        gain = terminal - initial - netExternal
        moneyWeighted = Self.moneyReturn(initial: initial, terminal: terminal,
                                        start: start, end: end, flows: external)
        timeWeighted = Self.chained(anchors: anchors, flows: external)
    }

    /// Exact under the end-of-day flow convention only if every net flow
    /// date also carries an equity observation. Never interpolate a NAV.
    private static func chained(anchors: [CashLine], flows: [String: Decimal]) -> Double? {
        let observed = Set(anchors.map(\.day))
        guard flows.allSatisfy({ $0.value == 0 || observed.contains($0.key) }) else { return nil }
        var wealth = 1.0
        for (a, b) in zip(anchors, anchors.dropFirst()) {
            guard let base = a.equity, base > 0, let ending = b.equity else { return nil }
            let net = ending - (flows[b.day] ?? 0)
            guard net >= 0 else { return nil }
            wealth *= NSDecimalNumber(decimal: net / base).doubleValue
            guard wealth.isFinite else { return nil }
        }
        return wealth - 1
    }

    /// Money-weighted return over the actual period, without annualizing.
    /// Aggregate same-day flows before testing sign changes. Only solve a
    /// conventional series, which has exactly one positive gross factor.
    private static func moneyReturn(initial: Decimal, terminal: Decimal, start: String, end: String,
                                    flows: [String: Decimal]) -> Double? {
        guard initial > 0, let first = StatementDay.ordinal(start),
              let last = StatementDay.ordinal(end), last > first else { return nil }
        if flows.values.allSatisfy({ $0 == 0 }) {
            return NSDecimalNumber(decimal: (terminal - initial) / initial).doubleValue
        }
        var values = flows.mapValues { -$0 }
        values[start] = -initial
        values[end, default: 0] += terminal
        var positive = false
        var terms: [(amount: Double, weight: Double)] = []
        for date in values.keys.sorted() {
            guard let raw = values[date], raw != 0, let day = StatementDay.ordinal(date) else { continue }
            if raw > 0 { positive = true } else if positive { return nil }
            terms.append((NSDecimalNumber(decimal: raw).doubleValue, Double(last - day) / Double(last - first)))
        }
        guard positive else { return nil }
        if terminal - initial == flows.values.reduce(0, +) { return 0 }
        func value(_ rate: Double) -> Double {
            terms.reduce(0) { $0 + $1.amount * exp(rate * $1.weight) }
        }
        var low = -30.0, high = 30.0
        guard value(low) >= 0, value(high) <= 0 else { return nil }
        for _ in 0..<80 {
            let mid = (low + high) / 2
            if value(mid) > 0 { low = mid } else { high = mid }
        }
        return expm1((low + high) / 2)
    }
}
