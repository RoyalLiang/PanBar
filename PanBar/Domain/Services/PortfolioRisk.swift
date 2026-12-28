import Foundation

enum RiskMetric: String, CaseIterable, Sendable, Codable, Identifiable {
    case security, industry, drawdown
    var id: Self { self }
    var title: String {
        switch self {
        case .security: return L("risk.security")
        case .industry: return L("risk.industry")
        case .drawdown: return L("risk.drawdown")
        }
    }
}

struct RiskPolicy: Codable, Equatable, Sendable {
    var security = 25
    var industry = 45
    var drawdown = 10
    var enabled: Set<RiskMetric> = []
    var market: Market = .a
    var length = 20
    var cooldownMinutes = 60

    func threshold(_ metric: RiskMetric) -> Int {
        switch metric {
        case .security: return security
        case .industry: return industry
        case .drawdown: return drawdown
        }
    }

    var valid: Bool {
        RiskMetric.allCases.allSatisfy { (1...100).contains(threshold($0)) } &&
            [5, 20, 60, 90].contains(length) && (0...1440).contains(cooldownMinutes)
    }
}

struct RiskReading: Equatable, Sendable {
    enum Missing: Sendable {
        case prices, empty, industry, closes, calendar
        var message: String {
            switch self {
            case .prices: return L("risk.prices")
            case .empty: return L("risk.empty")
            case .industry: return L("risk.labels")
            case .closes: return L("risk.closes")
            case .calendar: return L("risk.calendar")
            }
        }
    }
    let ratio: Double?
    let label: String
    let missing: Missing?
    init(_ missing: Missing) { self.missing = missing; ratio = nil; label = "" }
    init(_ ratio: Double, label: String) { self.ratio = ratio; self.label = label; missing = nil }

    static func measure(_ metric: RiskMetric, snapshot: PortfolioSnapshot, policy: RiskPolicy,
                        sessions: [SessionReturn], clock: MarketClock) -> Self {
        guard snapshot.hasCompleteValuation, !snapshot.hasEstimate else { return Self(.prices) }
        if metric == .drawdown {
            let days = clock.completedDays(policy.market, through: snapshot.asOf, count: 2 * policy.length + 31)
            let expected = days.lazy.filter(\.trades).prefix(policy.length).map(\.id)
            guard expected.count == policy.length, let start = expected.last else { return Self(.closes) }
            guard days.prefix(while: { $0.id >= start }).allSatisfy(\.verified) else { return Self(.calendar) }
            let window = PeriodReview(sessions, scope: snapshot.portfolioID,
                                      selection: ReviewSelection(market: policy.market, length: policy.length),
                                      asOf: snapshot.asOf).current
            guard window.rows.reversed().map(\.day) == Array(expected),
                  window.curve.points.count == policy.length, let point = window.curve.points.last else {
                return Self(.closes)
            }
            return Self(point.drawdown, label: window.range)
        }

        guard snapshot.totalAssets > 0, !snapshot.positions.isEmpty else { return Self(.empty) }
        if metric == .industry, snapshot.positions.contains(where: {
            ($0.holding.industry ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) { return Self(.industry) }
        var amounts: [String: Decimal] = [:]
        for position in snapshot.positions {
            guard let amount = position.baseMarketValue else { return Self(.prices) }
            let holding = position.holding
            let label = metric == .security ? holding.symbol.description :
                (holding.industry ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            amounts[label, default: 0] += amount
        }
        guard let top = amounts.max(by: {
            $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value
        }) else { return Self(.empty) }
        return Self(NSDecimalNumber(decimal: top.value / snapshot.totalAssets).doubleValue, label: top.key)
    }
}

struct RiskEvent: Codable, Identifiable, Sendable, Equatable {
    enum Kind: String, Codable, Sendable {
        case breach, suppressed, recovery
        var title: String {
            switch self {
            case .breach: return L("risk.breach")
            case .suppressed: return L("risk.suppressed")
            case .recovery: return L("risk.recovery")
            }
        }
    }
    var id = UUID()
    let date: Date
    let kind: Kind
    let metric: RiskMetric
    let market: Market?
    let threshold: Int
    let ratio: Double
    let detail: String
    let notify: Bool

    var explanation: String {
        let observed = ratio.formatted(.percent.precision(.fractionLength(2)))
        let prefix = market.map { $0.displayName + " · " } ?? ""
        return prefix + detail + " · " + observed + (kind == .recovery ? " < " : " ≥ ") + "\(threshold)%"
    }
}

struct RiskBook: Codable, Sendable, Identifiable, Equatable {
    struct State: Codable, Equatable, Sendable {
        var above = false
        var notified = false
        var lastNotification: Date?
    }
    let scope: UUID?
    var id: String { scope?.uuidString ?? "all" }
    private(set) var policy = RiskPolicy()
    private(set) var states: [RiskMetric: State] = [:]
    private(set) var events: [RiskEvent] = []

    init(scope: UUID?) { self.scope = scope }
    var valid: Bool {
        policy.valid && events.count <= 100 && events.allSatisfy { $0.ratio.isFinite &&
            (0...1).contains($0.ratio) && (1...100).contains($0.threshold) } &&
            Set(events.map(\.id)).count == events.count
    }

    mutating func configure(_ new: RiskPolicy) {
        for metric in RiskMetric.allCases where !new.enabled.contains(metric)
            || new.threshold(metric) != policy.threshold(metric)
            || (metric == .drawdown && (new.market != policy.market || new.length != policy.length)) {
            states[metric] = nil
        }
        policy = new
    }

    /// Unknown observations cannot rearm a rule. A new breach in cooldown is
    /// recorded immediately and delivered once if it persists past cooldown.
    mutating func evaluate(_ snapshot: PortfolioSnapshot, sessions: [SessionReturn],
                           clock: MarketClock) -> RiskEvaluation {
        var result = RiskEvaluation(scope: scope)
        guard snapshot.portfolioID == scope, policy.valid else { return result }
        for metric in RiskMetric.allCases where policy.enabled.contains(metric) {
            let reading = RiskReading.measure(metric, snapshot: snapshot, policy: policy, sessions: sessions, clock: clock)
            result.readings[metric] = reading
            guard let value = reading.ratio, value.isFinite else { continue }
            let now = snapshot.asOf
            let threshold = policy.threshold(metric)
            var state = states[metric] ?? State()
            let kind: RiskEvent.Kind
            let notify: Bool
            if value + 1e-12 >= Double(threshold) / 100 {
                if state.notified { continue }
                let cooling = state.lastNotification.map {
                    now.timeIntervalSince($0) < Double(policy.cooldownMinutes * 60)
                } ?? false
                if state.above && cooling { continue }
                kind = cooling ? .suppressed : .breach
                notify = !cooling
                state.above = true
                state.notified = notify
                if notify { state.lastNotification = now }
            } else {
                guard state.above else { continue }
                kind = .recovery
                notify = state.notified
                state.above = false
                state.notified = false
            }
            states[metric] = state
            let event = RiskEvent(date: now, kind: kind, metric: metric,
                                  market: metric == .drawdown ? policy.market : nil,
                                  threshold: threshold, ratio: value, detail: reading.label, notify: notify)
            events.insert(event, at: 0)
            result.changes.append(event)
        }
        if events.count > 100 { events.removeLast(events.count - 100) }
        return result
    }
}

struct RiskEvaluation: Sendable, Equatable {
    let scope: UUID?
    var readings: [RiskMetric: RiskReading] = [:]
    var changes: [RiskEvent] = []
}
