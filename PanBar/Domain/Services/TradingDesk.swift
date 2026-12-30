import Foundation

/// Prices for conditional simulation must come from a current, open-market
/// refresh. Neither cached marks nor session P&L estimates qualify.
struct TradingMarket: Sendable {
    let now: Date
    let demo: Bool
    let quotes: [String: Quote]
    private init(now: Date, demo: Bool, quotes: [String: Quote]) {
        self.now = now
        self.demo = demo
        self.quotes = quotes
    }

    init(snapshot: PortfolioSnapshot, now: Date, clock: MarketClock, online: Bool) {
        let day = clock.exchangeDay(.a, at: now)
        var quotes: [String: Quote] = [:]
        if online, day.verified, clock.status(.a, at: now) == .open, now < day.close(on: now) {
            for (id, q) in snapshot.downloadedQuotes where id.market == .a && id == q.symbol {
                guard !snapshot.estimated(id), q.timestamp <= now, q.isRecent(at: now),
                      clock.status(.a, at: q.timestamp) == .open, (q.volume ?? 0) > 0,
                      q.price < 1_000_000, q.price > 0 else { continue }
                quotes[id.code] = q
            }
        }
        self.init(now: now, demo: false, quotes: quotes)
    }

    static func sample(step: Int) -> Self {
        let path = sampleCents
        let i = max(0, min(step, path.count - 1))
        let date = QuoteClock.compact("20260605103000", market: .a)!.addingTimeInterval(Double(i * 5))
        func mark(_ code: String, _ price: Decimal) -> Quote {
            Quote(symbol: SymbolID(code: code, market: .a), name: "", price: price, prevClose: 10,
                  open: nil, high: nil, low: nil, volume: 1000, currency: .cny, timestamp: date, isClosed: false)
        }
        let price = Decimal(path[i]) / 100
        return Self(now: date, demo: true, quotes: ["600000": mark("600000", price), "000001": mark("000001", 12)])
    }

    private static let sampleCents = [1000, 990, 950, 948, 1020, 1080, 1090]
    static let lastStep = sampleCents.count - 1
}

/// Local synthesis only. A model can select existing evidence, never supply a
/// symbol, quantity, account, price, executable instruction or trigger.
struct TradingSignal: Sendable, Equatable {
    enum Origin: Sendable { case sample, rules, local, remote }
    let origin: Origin
    let code: String
    let day: String
    let revision: Int
    let setup: CandleSetup
    let explanation: String
    var side: BrokerSimulation.Side { setup.side == .entry ? .buy : .sell }

    init(book: ResearchBook, calendar: ResearchCalendar, ledger: AgentLedger, now: Date) throws {
        guard book.symbol.market == .a, let card = book.latest,
              let assessment = CloseAssessment(book, calendar: calendar),
              let point = card.signals.compactMap({ signal -> CandleSetup? in
                  if case .setup(let p) = signal { return p }
                  return nil
              }).first, !assessment.divided else { throw TradingDesk.Failure.evidence }
        let grant = ledger.grant
        let active = grant?.scope == book.scope && grant?.symbols.contains(book.symbol) == true
            && grant?.options.daily == true && !ledger.disabled
        let tolerance = active ? (grant?.options.tolerance ?? 8) : 8
        guard point.side != .entry || !assessment.caution(tolerance) else { throw TradingDesk.Failure.risk }
        let report = active ? ledger.reports.first {
            $0.symbol == book.symbol && $0.cycle == .daily && $0.remote && $0.generated <= now
                && $0.id == AgentWork.closeKey(book.symbol, card) && $0.day == card.day
                && $0.revision == card.revision && $0.setup == point
        } : nil
        let selected = report?.sections.filter { card.signals.contains($0.signal) } ?? []
        let ranked = card.highlights.compactMap { card.signals[safe: $0] }
        if let first = selected.first {
            origin = .remote
            explanation = first.note
        } else if let first = ranked.first, card.modelID != nil {
            origin = .local
            explanation = first.explanation
        } else {
            origin = .rules
            explanation = point.side == .entry ? L("auto.invalidateEntry") : L("auto.invalidateExit")
        }
        code = book.symbol.code
        day = card.day
        revision = card.revision
        setup = point
    }

    init(sample: CandleSetup) {
        origin = .sample
        code = "600000"
        day = "2026-06-04"
        revision = 1
        setup = sample
        explanation = L("plan.demoEvidence")
    }

    static var sample: Self {
        let rows = (0...20).map { i -> PriceBar in
            let p = i == 20 ? 10 : 9 + Double(i) * 0.03
            return PriceBar(day: String(i), open: p, high: p + 0.02, low: p - 0.02,
                            close: p, volume: i == 20 ? 180 : 100)
        }
        return Self(sample: CandleSetup(rows: rows, weekly: false, comparableVolume: true)!)
    }
}

struct TradingDesk: Sendable {
    typealias Order = BrokerSimulation.Order
    enum Failure: LocalizedError {
        case quote, evidence, risk, limits, exposure, cash, trigger, expired, active
        var errorDescription: String? {
            switch self {
            case .quote: return L("plan.quoteError")
            case .evidence: return L("plan.evidenceError")
            case .risk: return L("plan.riskError")
            case .limits: return L("plan.limitError")
            case .exposure: return L("plan.weightError")
            case .cash: return L("plan.cashError")
            case .trigger: return L("plan.triggerError")
            case .expired: return L("plan.expired")
            case .active: return L("plan.busy")
            }
        }
    }

    struct Limits: Equatable, Sendable {
        var single: Decimal = 50000
        var turnover: Decimal = 200000
        var reserve: Decimal = 0
        var weight: Int = 100
        var valid: Bool {
            single > 0 && single <= turnover && turnover <= 1_000_000_000 && reserve >= 0
                && reserve <= 1_000_000_000 && (1...100).contains(weight)
        }
    }

    struct Rule: Equatable, Sendable {
        let order: Order
        let lower: Decimal?
        let upper: Decimal?
        let automatic: Bool
        func hit(_ price: Decimal) -> Bool {
            lower.map { price <= $0 } == true || upper.map { price >= $0 } == true
        }
    }

    struct Draft: Equatable, Sendable {
        let order: Order
        let signal: TradingSignal?
        let rule: Rule?
        let mark: Quote?
    }

    struct Event: Identifiable, Sendable {
        let id = UUID()
        let time: Date
        let text: String
    }

    private(set) var book: BrokerSimulation
    private(set) var limits = Limits()
    private(set) var draft: Draft?
    private(set) var rule: Rule?
    private(set) var working: Order?
    private(set) var events: [Event] = []
    private var lastTick: Date?
    var demo: Bool { book.source == "demo" }
    var armed: Bool { rule != nil || working != nil }
    var committed: Decimal {
        book.orders.reduce(0) { $0 + $1.price * Decimal($1.cancelled ? $1.filled : $1.shares) }
    }
    init(book: BrokerSimulation) { self.book = book }

    private func mark(_ code: String, _ market: TradingMarket) throws -> Quote {
        guard market.demo == demo, let quote = market.quotes[code],
              let stamp = QuoteClock.compact(book.capturedAt, market: .a), stamp <= market.now,
              MarketClock.dateString(stamp, tz: Market.a.timeZone) ==
                MarketClock.dateString(market.now, tz: Market.a.timeZone) else { throw Failure.quote }
        return quote
    }

    private mutating func log(_ message: String, at date: Date) {
        events.insert(Event(time: date, text: message), at: 0)
        if events.count > 100 { events.removeLast() }
    }

    mutating func configure(_ value: Limits, at date: Date) throws {
        guard value.valid else { throw Failure.limits }
        guard !book.orders.contains(where: \.active), !armed else { throw Failure.active }
        draft = nil
        limits = value
        log(L("plan.applied"), at: date)
    }

    // Assume every open buy fills and no sale frees cash or reduces exposure.
    func validate(_ order: Order, market: TradingMarket) throws {
        guard limits.valid, order.amount <= limits.single, committed + order.amount <= limits.turnover
        else { throw Failure.limits }
        guard order.side == .buy else { return }
        guard book.cash - order.amount >= limits.reserve else { throw Failure.cash }
        try checkWeight(order, market: market, reserved: false)
    }

    // Once a buy is reserved, its remaining shares and cash are already
    // reflected in open orders and available cash. Never count them twice.
    private func checkWeight(_ order: Order, market: TradingMarket, reserved: Bool) throws {
        guard order.side == .buy, limits.weight < 100 else { return }
        var shares = book.positions.mapValues(\.total)
        for held in book.orders where held.active && held.side == .buy {
            shares[held.code, default: 0] += held.remaining
        }
        if !reserved { shares[order.code, default: 0] += order.shares }
        var equity = book.cash - (reserved ? 0 : order.amount)
        var exposure = Decimal.zero
        for (code, count) in shares where count > 0 {
            let value = try mark(code, market).price * Decimal(count)
            equity += value
            if code == order.code { exposure = value }
        }
        guard equity > 0, exposure * 100 <= equity * Decimal(limits.weight) else { throw Failure.exposure }
    }

    mutating func clearDraft() { draft = nil }

    mutating func preview(_ order: Order, market: TradingMarket) throws {
        draft = nil
        try validate(order, market: market)
        draft = Draft(order: order, signal: nil, rule: nil, mark: nil)
    }

    mutating func propose(_ signal: TradingSignal, budget: Decimal, market: TradingMarket) throws {
        draft = nil
        guard (signal.origin == .sample) == demo, budget > 0, budget <= limits.single else { throw Failure.limits }
        let q = try mark(signal.code, market)
        let ceiling = signal.side == .buy ? min(budget, book.cash - limits.reserve) : budget
        guard ceiling > 0, q.price >= 0.01 else { throw Failure.cash }
        var shares = min(1_000_000, NSDecimalNumber(decimal: ceiling / q.price).intValue / 100 * 100)
        if signal.side == .sell {
            let canSell = book.positions[signal.code]?.sellable ?? 0
            if q.price * Decimal(canSell) <= ceiling && canSell <= 1_000_000 { shares = canSell }
            else { shares = min(shares, canSell / 100 * 100) }
        }
        guard shares > 0 else { throw Failure.cash }
        let order = try book.preview(signal.side, code: signal.code, quantity: String(shares),
                                     limit: NSDecimalNumber(decimal: q.price).stringValue)
        try validate(order, market: market)
        draft = Draft(order: order, signal: signal, rule: nil, mark: q)
        log(L("plan.generated") + " · " + signal.code, at: market.now)
    }

    mutating func confirm(_ expected: Draft, market: TradingMarket) throws {
        guard draft == expected else { throw Failure.expired }
        draft = nil
        if let prior = expected.mark {
            let q = try mark(expected.order.code, market)
            guard q.timestamp >= prior.timestamp, q.price == prior.price,
                  market.now.timeIntervalSince(prior.timestamp) <= 30 else { throw Failure.expired }
        }
        try validate(expected.order, market: market)
        try book.confirm(expected.order)
        log(L("paper.confirm") + " · " + expected.order.code, at: market.now)
    }

    mutating func fill(_ order: Order, shares: Int, market: TradingMarket) throws {
        guard working?.id != order.id else { throw Failure.active }
        try checkWeight(order, market: market, reserved: true)
        try book.fill(order, shares: shares)
        draft = nil
        log(L("plan.filled") + " · \(order.code) × \(shares)", at: market.now)
    }

    mutating func cancel(_ order: Order, at date: Date) throws {
        try book.cancel(order)
        if working?.id == order.id { working = nil }
        draft = nil
        log(L("paper.cancel") + " · " + order.code, at: date)
    }

    mutating func arm(_ candidate: Rule, market: TradingMarket) throws {
        guard !armed else { throw Failure.active }
        let o = candidate.order
        let q = try mark(o.code, market)
        let check = try book.preview(o.side, code: o.code, quantity: String(o.shares),
                                     limit: NSDecimalNumber(decimal: o.price).stringValue)
        guard check == o, candidate.lower != nil || candidate.upper != nil,
              candidate.lower.map({ $0 > 0 && $0 < q.price }) ?? true,
              candidate.upper.map({ $0 > q.price && $0 < 1_000_000 }) ?? true else { throw Failure.trigger }
        try validate(o, market: market)
        draft = nil
        rule = candidate
        lastTick = q.timestamp
        log((candidate.automatic ? L("plan.auto") : L("plan.notify")) + " · " + o.code, at: market.now)
    }

    mutating func stop(at date: Date, reason: String) {
        if let working, let active = book.orders.first(where: { $0.id == working.id && $0.active }) {
            try? book.cancel(active)
        }
        working = nil
        rule = nil
        draft = nil
        lastTick = nil
        log(reason, at: date)
    }

    /// One-shot OCO. Triggering and matching require separate increasing ticks.
    /// An error disarms the rule, including a missing or stale price.
    mutating func observe(_ market: TradingMarket) {
        guard let original = rule?.order ?? working else { return }
        do {
            let q = try mark(original.code, market)
            guard let prior = lastTick, q.timestamp >= prior, q.timestamp.timeIntervalSince(prior) <= 30
            else { throw Failure.expired }
            guard q.timestamp > prior else { return }
            lastTick = q.timestamp
            if let working {
                guard working.side == .buy ? q.price <= working.price : q.price >= working.price else { return }
                try checkWeight(working, market: market, reserved: true)
                try book.fill(working, shares: working.remaining)
                self.working = nil
                draft = nil
                log(L("plan.matched") + " · " + original.code, at: market.now)
            } else if let rule, rule.hit(q.price) {
                self.rule = nil
                let o = try book.preview(original.side, code: original.code, quantity: String(original.shares),
                                         limit: NSDecimalNumber(decimal: original.price).stringValue)
                try validate(o, market: market)
                draft = nil
                if rule.automatic {
                    try book.confirm(o)
                    working = o
                } else {
                    draft = Draft(order: o, signal: nil, rule: rule, mark: q)
                }
                log((rule.automatic ? L("plan.working") : L("plan.triggered")) + " · " + o.code, at: market.now)
            }
        } catch {
            stop(at: market.now, reason: error.localizedDescription)
        }
    }
}
