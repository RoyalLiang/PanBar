import Foundation

protocol AlertStore {
    func active() throws -> [Alert]
    func record(_ alert: Alert, quote: Quote, at date: Date, evidence: AlertEvidence?) throws
}

@MainActor protocol AlertNotifying {
    func send(identifier: String, title: String, body: String, sound: Bool)
}

struct AlertEvidence: Codable, Sendable {
    let reason: String
    let portfolioID: UUID?
    let quoteDate: Date
    let provider: ProviderID?
}

enum RuleStatus: Equatable, Sendable {
    case waitingQuote, outsideSession, incomplete, watching, cooldown, waitingCrossing, capped, fired

    var label: String {
        switch self {
        case .waitingQuote: return L("rule.waiting")
        case .outsideSession: return L("rule.outside")
        case .incomplete: return L("rule.incomplete")
        case .watching: return L("rule.watching")
        case .cooldown: return L("rule.cooldown")
        case .waitingCrossing: return L("rule.crossing")
        case .capped: return L("rule.capped")
        case .fired: return L("rule.fired")
        }
    }
}

struct AlertEvent: Identifiable, Codable, Sendable {
    var id = UUID()
    let alertID: UUID
    let date: Date
    let symbol: SymbolID
    let price: Decimal
    let changePct: Double
    var evidence: AlertEvidence? = nil
}

@MainActor
final class AlertEngine {
    private let alertsRepo: AlertStore
    private let notifier: AlertNotifying
    private let clock: MarketClock
    private(set) var statuses: [UUID: RuleStatus] = [:]
    private var previous: [UUID: (rule: Alert, matched: Bool, scope: UUID?)] = [:]

    init(alertsRepo: AlertStore, notifier: AlertNotifying, clock: MarketClock = MarketClock()) {
        self.alertsRepo = alertsRepo
        self.notifier = notifier
        self.clock = clock
    }

    func reset(id: UUID? = nil) {
        if let id { previous[id] = nil; statuses[id] = nil } else { previous.removeAll(); statuses.removeAll() }
    }

    @discardableResult
    func evaluate(quotes: [SymbolID: Quote], snapshot: PortfolioSnapshot? = nil, now: Date = Date()) throws -> [Alert] {
        let alerts = try alertsRepo.active()
        guard !alerts.isEmpty else { reset(); return [] }
        let positions = AlertPosition.aggregate(snapshot)
        let ids = Set(alerts.map(\.id))
        previous = previous.filter { ids.contains($0.key) }
        var triggered: [Alert] = []
        statuses.removeAll(keepingCapacity: true)
        for alert in alerts where alert.isActive {
            statuses[alert.id] = .waitingQuote
            guard let quote = quotes[alert.symbol], quote.symbol == alert.symbol, quote.isRecent(at: now) else { continue }
            statuses[alert.id] = .outsideSession
            let market = alert.symbol.market
            if alert.tradingHoursOnly && clock.status(market, at: now) != .open { continue }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = market.timeZone
            if alert.weekdaysOnly && calendar.isDateInWeekend(now) { continue }

            statuses[alert.id] = .incomplete
            let position = positions[alert.symbol]
            let scoped = alert.condition.needsPosition || alert.secondaryCondition?.needsPosition == true
            let scope = scoped ? snapshot?.portfolioID : nil
            if scoped, let snapshot, snapshot.allQuotes[alert.symbol] != quote { continue }
            // An unknown branch neither arms nor disarms a crossing.
            guard let matches = decision(alert: alert, quote: quote, position: position) else { continue }
            let prior = previous[alert.id]
            previous[alert.id] = (alert, matches, scope)
            guard matches else { statuses[alert.id] = .watching; continue }
            guard !alert.inCooldown(at: now) else { statuses[alert.id] = .cooldown; continue }
            if alert.crossingOnly == true {
                statuses[alert.id] = .waitingCrossing
                guard let prior, prior.scope == scope, !prior.matched, prior.rule.symbol == alert.symbol,
                      prior.rule.condition == alert.condition, prior.rule.threshold == alert.threshold,
                      prior.rule.secondaryCondition == alert.secondaryCondition,
                      prior.rule.secondaryThreshold == alert.secondaryThreshold,
                      prior.rule.conditionLogic == alert.conditionLogic else { continue }
            }
            if let cap = alert.maxTriggersPerDay, alert.lastTriggerDay == alert.dayKey(at: now),
               alert.triggerCountToday >= cap { statuses[alert.id] = .capped; continue }

            // Never fire a notification if its cooldown and history cannot be committed.
            let reason = alertBody(alert: alert, quote: quote, position: position)
            let evidence = AlertEvidence(reason: reason, portfolioID: scope,
                                         quoteDate: quote.timestamp, provider: quote.source)
            do { try alertsRepo.record(alert, quote: quote, at: now, evidence: evidence) }
            catch { previous[alert.id] = prior; throw error }
            statuses[alert.id] = .fired
            triggered.append(alert)
            notifier.send(identifier: "alert.\(alert.id.uuidString)",
                          title: alert.name.isEmpty ? alert.symbol.code : alert.name,
                          body: reason, sound: true)
        }
        return triggered
    }

    func deliverRisk(_ changes: [RiskEvent], portfolio: String) {
        for event in changes where event.notify {
            notifier.send(identifier: "risk." + event.id.uuidString,
                          title: portfolio + " · " + event.metric.title + " · " + event.kind.title,
                          body: event.explanation, sound: event.kind == .breach)
        }
    }

    func matchesAllConditions(alert: Alert, quote: Quote, position: AlertPosition? = nil) -> Bool {
        decision(alert: alert, quote: quote, position: position) == true
    }

    func decision(alert: Alert, quote: Quote, position: AlertPosition?) -> Bool? {
        func branch(_ condition: AlertCondition, _ threshold: Decimal) -> Bool? {
            if condition.needsPosition && position == nil { return nil }
            if condition == .weightAbove && position?.weight == nil { return nil }
            return match(cond: condition, threshold: threshold, quote: quote, position: position)
        }
        let first = branch(alert.condition, alert.threshold)
        guard let condition = alert.secondaryCondition, let value = alert.secondaryThreshold else { return first }
        let second = branch(condition, value)
        let decisive = alert.conditionLogic == .or
        if first == decisive || second == decisive { return decisive }
        return first == nil || second == nil ? nil : !decisive
    }

    func match(cond: AlertCondition, threshold: Decimal, quote: Quote, position: AlertPosition? = nil) -> Bool {
        switch cond {
        case .priceAbove: return quote.price >= threshold
        case .priceBelow: return quote.price <= threshold
        case .changePctAbove: return quote.change >= threshold * quote.prevClose
        case .changePctBelow: return quote.change <= threshold * quote.prevClose
        case .returnAbove: return position.map { $0.pnl >= threshold * $0.cost } ?? false
        case .returnBelow: return position.map { $0.pnl <= threshold * $0.cost } ?? false
        case .pnlAbove: return position.map { $0.pnl >= threshold } ?? false
        case .pnlBelow: return position.map { $0.pnl <= threshold } ?? false
        case .weightAbove: return position?.weight.map { $0 >= threshold } ?? false
        }
    }

    private func alertBody(alert: Alert, quote: Quote, position: AlertPosition?) -> String {
        let currency = quote.currency
        let price = currency.format(quote.price)
        let pct = String(format: "%+.2f%%", quote.changePct * 100)
        func describe(_ condition: AlertCondition, _ threshold: Decimal) -> String {
            let label = L("alert.body." + condition.rawValue)
            let percent = String(format: "%+.2f%%", NSDecimalNumber(decimal: threshold).doubleValue * 100)
            let actual: String
            switch condition {
            case .returnAbove, .returnBelow:
                guard let position else { return L("alert.noPosition") }
                actual = String(format: "%+.2f%%", NSDecimalNumber(decimal: position.pnl / position.cost).doubleValue * 100)
            case .pnlAbove, .pnlBelow:
                guard let position else { return L("alert.noPosition") }
                actual = currency.format(position.pnl)
            case .weightAbove:
                guard let weight = position?.weight else { return L("alert.noWeight") }
                actual = String(format: "%.2f%%", NSDecimalNumber(decimal: weight).doubleValue * 100)
            default: actual = condition.isPercent ? pct : price
            }
            return String(format: label, actual, condition.isPercent ? percent : currency.format(threshold))
        }
        var message = describe(alert.condition, alert.threshold)
        if let second = alert.secondaryCondition, let value = alert.secondaryThreshold {
            message += (alert.conditionLogic == .and ? " & " : " | ") + describe(second, value)
        }
        return message
    }
}

/// Aggregate every lot in the selected view. Native P&L needs no FX rate.
/// A weight requires a complete, unestimated denominator in the base currency.
struct AlertPosition {
    var cost: Decimal = 0
    var pnl: Decimal = 0
    var weight: Decimal?

    static func aggregate(_ snapshot: PortfolioSnapshot?) -> [SymbolID: Self] {
        guard let snapshot else { return [:] }
        let allowWeight = snapshot.hasCompleteValuation && !snapshot.hasEstimate && snapshot.totalAssets > 0
        var result: [SymbolID: Self] = [:]
        for row in snapshot.positions where snapshot.freshSymbols.contains(row.holding.symbol) {
            let key = row.holding.symbol
            var current = result[key] ?? Self()
            current.cost += row.holding.costPrice * row.holding.quantity
            current.pnl += row.pnl
            if allowWeight, let value = row.baseMarketValue {
                current.weight = (current.weight ?? 0) + value
            }
            result[key] = current
        }
        return result.filter { $0.value.cost > 0 }.mapValues { item in
            var position = item
            position.weight = item.weight.map { $0 / snapshot.totalAssets }
            return position
        }
    }
}
