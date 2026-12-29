import Foundation

/// Keep anomalous ticks out of snapshots, alert baselines and the quote cache.
/// The evidence window is in exchange timestamps, not polling intervals.
struct MainlandQuoteGate {
    private var accepted = [SymbolID: Quote]()
    private var candidates = [SymbolID: [ProviderID: Quote]]()

    mutating func retain(_ symbols: Set<SymbolID>, now: Date) {
        accepted = accepted.filter { symbols.contains($0.key) && now.timeIntervalSince($0.value.timestamp) < 86400 }
        candidates = candidates.filter { symbols.contains($0.key) }
    }

    private func near(_ a: Decimal, _ b: Decimal, tolerance: Decimal) -> Bool {
        abs(a - b) <= max(a, b) * tolerance
    }

    mutating func approve(_ quote: Quote, source: ProviderID, now: Date) -> Bool {
        let symbol = quote.symbol
        guard symbol.market == .a, quote.isRecent(at: now) else { return false }
        let day = MarketClock.dateString(quote.timestamp, tz: Market.a.timeZone)
        let last = accepted[symbol].flatMap {
            MarketClock.dateString($0.timestamp, tz: Market.a.timeZone) == day ? $0 : nil
        }
        if let last {
            guard quote.timestamp >= last.timestamp else { return false }
            if quote.timestamp == last.timestamp && quote.price != last.price { return false }
        }
        let changedClose = last.map { !near($0.prevClose, quote.prevClose, tolerance: 0.001) } ?? false
        let jump =
            last.map {
                quote.timestamp.timeIntervalSince($0.timestamp) <= 15 && !near($0.price, quote.price, tolerance: 0.02)
            } ?? (abs(quote.changePct) >= 0.095)
        if changedClose || jump {
            let other = candidates[symbol, default: [:]]
            let confirmed = other.contains { pid, tick in
                let elapsed = quote.timestamp.timeIntervalSince(tick.timestamp)
                // Repeated identical timestamps do not constitute corroboration.
                // A revised previous close always requires two independent sources.
                let independent = pid != source && abs(elapsed) <= 5
                let persisted = pid == source && !changedClose && elapsed > 0 && elapsed <= 15
                return (independent || persisted) && tick.isRecent(at: now)
                    && near(tick.prevClose, quote.prevClose, tolerance: 0.001)
                    && near(tick.price, quote.price, tolerance: 0.005)
            }
            if !confirmed {
                candidates[symbol, default: [:]][source] = quote
                return false
            }
        }
        candidates[symbol] = nil
        accepted[symbol] = quote
        return true
    }
}
