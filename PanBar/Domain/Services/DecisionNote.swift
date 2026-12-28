import Foundation

/// Private notes never participate in the journal used for device exchange.
struct DecisionNote: Codable, Equatable, Sendable, Identifiable {
    var id = UUID()
    let scope: UUID?
    let created: Date
    let evidence: String?
    let sourceID: String?
    let format: Int
    var market: Market
    var text = ""
    var followUp: Date
    var provisional = false
    var outcome = ""
    var completed: Date?

    init(scope: UUID?, market: Market, now: Date, evidence: String? = nil, sourceID: String? = nil) {
        self.scope = scope
        self.market = market
        self.created = now
        self.evidence = evidence
        self.sourceID = sourceID
        self.format = 1
        self.followUp = now
        schedule(after: 5, from: now)
    }

    mutating func schedule(after count: Int, from date: Date, calendar: TradingCalendar = ExchangeSchedule()) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = market.timeZone
        var remaining = min(60, max(1, count))
        var unknown = false
        for offset in 1...150 {
            guard let future = cal.date(byAdding: .day, value: offset, to: date) else { continue }
            let day = calendar.day(market, at: future)
            unknown = unknown || !day.verified
            guard day.trades else { continue }
            remaining -= 1
            if remaining == 0 {
                followUp = day.close(on: future).addingTimeInterval(60)
                provisional = unknown
                break
            }
        }
    }

    func due(at now: Date) -> Bool { completed == nil && now >= followUp }

    var valid: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        text.count <= 4000 && outcome.count <= 4000 && followUp > created &&
        (completed == nil || !outcome.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    func preservesOrigin(of earlier: Self) -> Bool {
        id == earlier.id && scope == earlier.scope && created == earlier.created && evidence == earlier.evidence &&
        sourceID == earlier.sourceID && format == earlier.format && market == earlier.market &&
        followUp == earlier.followUp && provisional == earlier.provisional
    }

    static func snapshot(scope: UUID?, selection: ReviewSelection, period: PeriodReview, now: Date) -> Self {
        let current = period.current
        let value = current.gain.map { $0.formatted(.percent.precision(.fractionLength(2))) } ?? "—"
        let loss = current.curve.maxDrawdown.formatted(.percent.precision(.fractionLength(2)))
        let reference = current.curve.points.last?.benchmark?.formatted(.percent.precision(.fractionLength(2))) ?? "—"
        let range = period.coverage?.range ?? current.range
        let sample = String(format: L("report.coverage"), current.rows.count, period.coverage?.expected.count ?? selection.length)
        var evidence = [selection.market.displayName, range, sample, L("performance.return") + " " + value,
                        L("performance.drawdown") + " " + loss, selection.benchmark + " " + reference]
        if let coverage = period.coverage, !coverage.complete(current.rows) { evidence.append(L("report.partial")) }
        return Self(scope: scope, market: selection.market, now: now, evidence: evidence.joined(separator: " · "),
                    sourceID: [selection.market.rawValue, selection.benchmark, range].joined(separator: "/"))
    }
}
