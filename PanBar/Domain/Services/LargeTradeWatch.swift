import Foundation

/// Threshold in CNY 10,000 units. Both directions require their own opt-in.
struct LargeTradePolicy: Equatable, Codable, Sendable {
    var buys = false
    var sells = false
    var minimum = 100
    var cooldown = 5
    static let intervals = [1, 3, 5, 10, 15, 30]
    var enabled: Bool { buys || sells }
    var valid: Bool { (1...10000).contains(minimum) && Self.intervals.contains(cooldown) }
    func accepts(_ side: TradePrint.Side) -> Bool {
        (side == .buy && buys) || (side == .sell && sells)
    }
}

struct LargeTradeEvent: Identifiable, Equatable, Sendable {
    let symbol: SymbolID
    let side: TradePrint.Side
    let stamp: Date
    let time: String
    let amount: Decimal
    var kind: String { side == .buy ? "largeBuy" : "largeSell" }
    var id: String { "\(symbol.storageKey).\(kind).\(Int(stamp.timeIntervalSince1970))" }
    var title: String { side == .buy ? L("block.buy") : L("block.sell") }
    var detail: String { symbol.code + " · " + Currency.cny.format(amount) + " · " + time + " UTC+8" }
}

/// Consume only freshly validated prints, never prices or book levels. The
/// last timestamp per scope/symbol/direction is sufficient for overlapping pages.
struct LargeTradeLedger: Codable, Sendable {
    private var delivered = [String: Date]()
    mutating func observe(
        _ sample: IntradayTape, policy: LargeTradePolicy, scope: UUID?, now: Date, clock: MarketClock
    ) -> [LargeTradeEvent] {
        guard policy.valid, policy.enabled, sample.source == .sina, sample.symbol.mainlandStock,
            clock.status(.a, at: now) == .open, (-5...30).contains(now.timeIntervalSince(sample.latest))
        else { return [] }
        let day = MarketClock.dateString(now, tz: Market.a.timeZone)
        let floor = Decimal(policy.minimum) * 10000
        var selected = [TradePrint.Side: LargeTradeEvent]()
        for row in sample.rows where policy.accepts(row.label) && row.price > 0 && row.quantity > 0 {
            let amount = row.price * Decimal(row.quantity)
            guard amount >= floor, TradePrint.seconds(row.time) != nil,
                let stamp = QuoteClock.compact((day + row.time).filter(\.isNumber), market: .a),
                stamp <= sample.latest, (-5...30).contains(now.timeIntervalSince(stamp)),
                clock.status(.a, at: stamp) == .open
            else { continue }
            if let prior = selected[row.label],
                prior.stamp > stamp || (prior.stamp == stamp && prior.amount >= amount)
            {
                continue
            }
            selected[row.label] = LargeTradeEvent(
                symbol: sample.symbol, side: row.label, stamp: stamp, time: row.time, amount: amount)
        }
        var alerts = [LargeTradeEvent]()
        for item in selected.values {
            let key = (scope?.uuidString ?? "all") + "." + item.symbol.storageKey + "." + item.kind
            if let last = delivered[key], item.stamp.timeIntervalSince(last) < Double(policy.cooldown * 60) {
                continue
            }
            delivered[key] = item.stamp
            alerts.append(item)
        }
        if !alerts.isEmpty { delivered = delivered.filter { now.timeIntervalSince($0.value) < 86400 } }
        return alerts.sorted { $0.stamp == $1.stamp ? $0.kind < $1.kind : $0.stamp > $1.stamp }
    }
}

/// One request in flight, at most one start every five seconds globally
/// and one per symbol every fifteen seconds. Never expand the selected scope.
struct LargeTradeRotation: Sendable {
    private var next = Date.distantPast
    private var last = [SymbolID: Date]()
    mutating func pick(_ ticks: [SymbolID: Quote], policy: LargeTradePolicy, now: Date, clock: MarketClock) -> Quote?
    {
        guard policy.enabled, policy.valid, now >= next, clock.status(.a, at: now) == .open else { return nil }
        let choices = ticks.filter { symbol, tick in
            symbol.mainlandStock && symbol == tick.symbol && tick.isRecent(at: now) && tick.high != nil
                && tick.low != nil
                && clock.status(.a, at: tick.timestamp) == .open
                && now.timeIntervalSince(last[symbol] ?? .distantPast) >= 15
        }
        guard
            let chosen = choices.keys.min(by: { a, b in
                let first = last[a] ?? .distantPast
                let second = last[b] ?? .distantPast
                return first == second ? a.code < b.code : first < second
            })
        else { return nil }
        next = now.addingTimeInterval(5)
        last = last.filter { now.timeIntervalSince($0.value) < 86400 }
        last[chosen] = now
        return choices[chosen]
    }
    mutating func pause(_ error: Error, now: Date) {
        next = now.addingTimeInterval((error as? FeedIssue) == .limited ? 300 : 15)
    }
}

extension WatchSettings {
    var largeTrades: LargeTradePolicy {
        get { blockPolicy ?? LargeTradePolicy() }
        set { blockPolicy = newValue }
    }
}
