import Foundation

/// Reasons are kept outside the return series. A failed poll cannot replace a valid close.
struct CloseCheck: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let day: String
    let reasons: [DayAttribution.Gap]
    let observed: Date

    static func observations(_ snapshot: PortfolioSnapshot, clock: MarketClock) -> [Self] {
        let report = snapshot.attribution
        let markets = Set(report.rows.map(\.id.market)).union(report.gaps.keys.map(\.market))
        return markets.compactMap { market in
            guard clock.status(market, at: snapshot.asOf) == .closed else { return nil }
            let date = clock.sessionDay(market, at: snapshot.asOf)
            let key = SessionReturn.prefix(scope: snapshot.portfolioID, market: market) + date
            let reasons = Set(report.gaps.filter { $0.key.market == market }.values)
            return Self(id: key, day: date, reasons: reasons.sorted { $0.rawValue < $1.rawValue },
                        observed: snapshot.asOf)
        }
    }
}

struct SessionRevision: Codable, Equatable, Sendable {
    let changedAt: Date
    let priorProfit: Decimal?
    let priorCapital: Decimal?
    let priorBenchmarks: [String: Double]?

    var valid: Bool {
        guard let priorProfit, let priorCapital, let priorBenchmarks else {
            return priorProfit == nil && priorCapital == nil && priorBenchmarks == nil
        }
        return priorCapital > 0 && priorProfit >= -priorCapital &&
            priorBenchmarks.values.allSatisfy { $0.isFinite && $0 >= -1 }
    }
}

struct CloseHistory {
    struct Row: Identifiable {
        let day: ExchangeDay
        let record: SessionReturn?
        let check: CloseCheck?
        let benchmark: String
        var id: String { day.id }
        var missingBenchmark: Bool { record != nil && record?.benchmarks[benchmark] == nil }
        var missingClose: Bool { day.trades && record == nil }
        var needsReview: Bool { !day.verified || missingClose || missingBenchmark || (!day.trades && record != nil) }
        var status: String {
            if record != nil {
                if !day.trades { return L("history.conflict") }
                if missingBenchmark { return L("history.noIndex") }
                if record?.isManual == true { return L("history.manual") }
                return L("history.observed")
            }
            switch day.kind {
            case .holiday: return L("history.holiday")
            case .weekend: return L("history.weekend")
            default: return check?.reasons.first?.message ?? L("history.absent")
            }
        }
    }

    let rows: [Row]
    var expected: Int { rows.filter(\.day.trades).count }
    var missing: Int { rows.filter(\.missingClose).count }
    var missingIndices: Int { rows.filter(\.missingBenchmark).count }

    init(days: [ExchangeDay], scope: UUID?, selection: ReviewSelection, sessions: [SessionReturn], checks: [CloseCheck]) {
        let prefix = SessionReturn.prefix(scope: scope, market: selection.market)
        let records = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { _, newer in newer })
        let diagnostics = Dictionary(checks.map { ($0.id, $0) }, uniquingKeysWith: { _, newer in newer })
        rows = days.filter { $0.market == selection.market }.map {
            Row(day: $0, record: records[prefix + $0.id], check: diagnostics[prefix + $0.id], benchmark: selection.benchmark)
        }
    }
}

enum CorrectionFailure: LocalizedError {
    case invalid, notClosed, unchanged
    var errorDescription: String? {
        switch self {
        case .invalid: return L("history.invalid")
        case .notClosed: return L("history.notClosed")
        case .unchanged: return L("history.unchanged")
        }
    }
}

/// A user-supplied statement is a native-currency observation, never a trade or cash adjustment.
struct CloseCorrection: Sendable {
    let expected: SessionReturn?
    let replacement: SessionReturn

    init(scope: UUID?, selection: ReviewSelection, date: Date, now: Date, clock: MarketClock,
         profit: String, capital: String, benchmarkPercent: String, expected: SessionReturn?) throws {
        let market = selection.market
        let session = clock.exchangeDay(market, at: date)
        guard session.trades, session.close(on: date).addingTimeInterval(60) <= now else {
            throw CorrectionFailure.notClosed
        }
        guard let pnl = MarketNumber.parse(profit), let base = MarketNumber.parse(capital), base > 0,
              IndexCatalog.all.contains(where: { $0.market == market && $0.id == selection.benchmark })
        else { throw CorrectionFailure.invalid }
        var indices = expected?.benchmarks ?? [:]
        if !benchmarkPercent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let percent = MarketNumber.parse(benchmarkPercent), percent >= -100 else {
                throw CorrectionFailure.invalid
            }
            indices[selection.benchmark] = NSDecimalNumber(decimal: percent / 100).doubleValue
        }
        var row = SessionReturn(portfolioID: scope, market: market, day: session.id, profit: pnl,
                                capital: base, benchmarks: indices)
        guard row.valid, expected == nil || row.id == expected?.id else { throw CorrectionFailure.invalid }
        if let expected, expected.profit == pnl, expected.capital == base, expected.benchmarks == indices {
            throw CorrectionFailure.unchanged
        }
        row.revisions = (expected?.revisions ?? []) + [SessionRevision(changedAt: now,
            priorProfit: expected?.profit, priorCapital: expected?.capital, priorBenchmarks: expected?.benchmarks)]
        self.expected = expected
        replacement = row
    }
}
