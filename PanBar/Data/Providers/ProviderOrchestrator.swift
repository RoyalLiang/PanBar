import Foundation

/// Provider 标识。统一 ID 串便于持久化和 UI 显示。
enum ProviderID: String, Codable, CaseIterable, Sendable {
    case tencent
    case eastmoney
    case yahoo
    case finnhub
    case sina

    var markets: Set<Market> {
        switch self {
        case .finnhub: return [.us]
        case .sina: return [.a]
        default: return Set(Market.allCases)
        }
    }

    func enabledByDefault(in market: Market) -> Bool {
        switch self {
        case .tencent, .eastmoney: return true
        case .yahoo: return market == .us
        case .finnhub, .sina: return false
        }
    }

    var displayName: String {
        switch self {
        case .tencent:   return L("provider.tencent")
        case .eastmoney: return L("provider.eastmoney")
        case .yahoo:     return "Yahoo Finance"
        case .finnhub:   return "Finnhub"
        case .sina:      return L("live.sina")
        }
    }
}

/// 每市场的 provider 优先级列表 + 启用标志。
struct ProviderPreference: Codable, Equatable, Sendable {
    var order: [ProviderID]
    var enabled: [ProviderID: Bool]

    static let defaults = Dictionary(uniqueKeysWithValues: Market.allCases.map { market in
        let ids = ProviderID.allCases.filter { $0.markets.contains(market) }
        let flags = Dictionary(uniqueKeysWithValues: ids.map { ($0, $0.enabledByDefault(in: market)) })
        return (market, ProviderPreference(order: ids, enabled: flags))
    })

    /// Preserve saved order and opt-outs. Newly supported feeds start disabled
    /// for existing installations unless the user explicitly opts in.
    func normalized(for market: Market) -> Self {
        var seen = Set<ProviderID>()
        let supported = (order + ProviderID.allCases).filter { $0.markets.contains(market) && seen.insert($0).inserted }
        return Self(order: supported,
                    enabled: Dictionary(uniqueKeysWithValues: supported.map { ($0, enabled[$0] ?? false) }))
    }
}

struct ProviderHealth: Sendable {
    var requested: Int
    var received: Int
    var elapsedMS: Int
    var retryAfter: Date?
    var delayed = 0
    var rejected = 0
    var staleRounds = 0
    var failures = 0
    var oldestTimestamp: Date?
}

/// 编排多 provider:按市场拆分 symbols → 按用户设定顺序 fallback。
actor ProviderOrchestrator: QuoteProvider {
    let id = "orchestrator"
    let supportedMarkets: Set<Market> = [.a, .hk, .us]

    private let providers: [ProviderID: QuoteProvider]
    private var preferences: [Market: ProviderPreference]
    private(set) var health: [Market: [ProviderID: ProviderHealth]] = [:]
    private let clock: MarketClock
    private let now: @Sendable () -> Date
    private var generation = 0
    private var mainland = MainlandQuoteGate()


    init(providers: [ProviderID: QuoteProvider], preferences: [Market: ProviderPreference],
         clock: MarketClock = MarketClock(), now: @escaping @Sendable () -> Date = { Date() }) {
        self.clock = clock
        self.now = now
        self.providers = providers
        self.preferences = preferences
    }

    func updatePreferences(_ prefs: [Market: ProviderPreference]) {
        self.preferences = prefs
        generation &+= 1
        health.removeAll()
        mainland = MainlandQuoteGate()
    }

    func currentPreferences() -> [Market: ProviderPreference] {
        preferences
    }

    func fetch(_ symbols: [SymbolID]) async throws -> [SymbolID: Quote] {
        let grouped = Dictionary(grouping: Set(symbols.filter(\.isValid)), by: \.market)
        let liveA = grouped[.a] != nil && clock.status(.a, at: now()) == .open
        if let batch = grouped[.a] { mainland.retain(Set(batch), now: now()) }
        let version = generation
        var combined: [SymbolID: Quote] = [:]
        await withTaskGroup(of: [SymbolID: Quote].self) { group in
            for (market, batch) in grouped {
                group.addTask { await self.fetchForMarket(market, symbols: batch, liveA: liveA && market == .a) }
            }
            for await batch in group { combined.merge(batch) { first, _ in first } }
        }
        try Task.checkCancellation()
        guard version == generation else { throw CancellationError() }
        if !symbols.isEmpty && combined.isEmpty { throw ProviderError.empty }
        return combined
    }

    private struct Response: Sendable {
        var quotes: [SymbolID: Quote] = [:]
        var failed = false
        var limited = false
    }

    /// Bound fan-out even for a large watchlist. A timeout cancels the remaining
    /// URLSession tasks, keeping successful slices available for this refresh.
    private static func request(_ provider: QuoteProvider, batch: [SymbolID], budget: TimeInterval?) async -> Response {
        let size = max(1, provider.batchLimit)
        let chunks = stride(from: 0, to: batch.count, by: size).map {
            Array(batch[$0..<min($0 + size, batch.count)])
        }
        // Per-symbol HTTP sources already enforce their own concurrency quota.
        let width = provider.id == ProviderID.yahoo.rawValue || provider.id == ProviderID.finnhub.rawValue ? 1 : 2
        return await withTaskGroup(of: Response?.self) { group in
            var next = 0, active = 0
            var result = Response()
            if let budget {
                group.addTask {
                    try? await Task.sleep(nanoseconds: UInt64(budget * 1e9))
                    return nil
                }
            }
            while !Task.isCancelled {
                while active < width, next < chunks.count, !result.limited {
                    let slice = chunks[next]
                    group.addTask {
                        do {
                            let values = try await provider.fetch(slice)
                            let wanted = Set(slice)
                            return Response(quotes: values.filter { wanted.contains($0.key) })
                        } catch HTTPError.badStatus(429) {
                            return Response(failed: true, limited: true)
                        } catch { return Response(failed: true) }
                    }
                    next += 1
                    active += 1
                }
                if active == 0 { break }
                guard let outcome = await group.next(), let response = outcome else {
                    result.failed = true
                    break
                }
                active -= 1
                result.failed = result.failed || response.failed
                result.limited = result.limited || response.limited
                result.quotes.merge(response.quotes) { first, _ in first }
            }
            group.cancelAll()
            return result
        }
    }

    private func freshAlternative(to source: ProviderID, enabled: [ProviderID], at date: Date) -> Bool {
        enabled.contains { other in
            guard other != source, let h = health[.a]?[other], h.received > 0,
                  h.retryAfter == nil, let stamp = h.oldestTimestamp else { return false }
            return (-5...30).contains(date.timeIntervalSince(stamp))
        }
    }

    private func fetchForMarket(_ market: Market, symbols: [SymbolID], liveA: Bool) async -> [SymbolID: Quote] {
        guard let pref = preferences[market] ?? ProviderPreference.defaults[market] else { return [:] }
        let version = generation
        let start = ProcessInfo.processInfo.systemUptime
        let at = now()
        let close = clock.status(market, at: at) == .open ? nil : clock.referenceClose(market, at: at)
        var pending = Set(symbols)
        var found: [SymbolID: Quote] = [:]
        let enabled = pref.order.filter { pref.enabled[$0] == true && providers[$0]?.supportedMarkets.contains(market) == true }
        // A lagging source remains a last resort for symbols the backup misses.
        // Never spend its timeout budget before trying a healthy feed.
        let deferred = Set(enabled.filter { pid in
            guard liveA, let h = health[market]?[pid], h.staleRounds >= 3, let until = h.retryAfter,
                  until > at else { return false }
            return freshAlternative(to: pid, enabled: enabled, at: at)
        })
        let order = enabled.filter { !deferred.contains($0) } + enabled.filter(deferred.contains)
        for (index,pid) in order.enumerated() where !pending.isEmpty {
            guard !Task.isCancelled, version == generation, let provider = providers[pid] else { return [:] }
            let previous = health[market]?[pid]
            // Transport errors and rate limits are hard cooldowns.
            if let previous, previous.staleRounds == 0, let until = previous.retryAfter, until > now() { continue }
            let started = ProcessInfo.processInfo.systemUptime
            let remaining = 3 - (started - start)
            if liveA && remaining < 0.15 { break }
            // Reserve time for an enabled third source if two upstreams hang.
            let waiting = order.dropFirst(index + 1).filter { candidate in
                guard let h = health[market]?[candidate], h.staleRounds == 0, let until=h.retryAfter else {return true}
                return until <= at
            }.count
            let share = waiting == 0 ? remaining : min(1.5,remaining/Double(min(3,waiting+1)))
            let budget = liveA ? share : nil
            let batch = pending.sorted { $0.code < $1.code }
            let response = await Self.request(provider, batch: batch, budget: budget)
            guard version == generation, !Task.isCancelled else { return [:] }
            let receivedAt = now()
            var received = 0, delayed = 0, rejected = 0
            var oldest: Date?
            for symbol in batch {
                guard var quote = response.quotes[symbol] else { continue }
                guard quote.symbol == symbol, quote.isValid,
                      quote.timestamp.timeIntervalSince(receivedAt) <= (market == .a ? 5 : 60) else {
                    rejected += 1
                    continue
                }
                quote.source = pid
                let timely = quote.isTimely(at: receivedAt, sessionClose: close)
                if liveA && timely {
                    guard clock.status(.a, at: quote.timestamp) == .open,
                          mainland.approve(quote, source: pid, now: receivedAt) else {
                        rejected += 1
                        continue
                    }
                }
                if timely { received += 1 } else { delayed += 1 }
                if quote.timestamp > Quote.unknownTime { oldest = min(oldest ?? quote.timestamp, quote.timestamp) }
                if let prior = found[symbol] {
                    let priorTimely = prior.isTimely(at: receivedAt, sessionClose: close)
                    if priorTimely != timely ? priorTimely : prior.timestamp >= quote.timestamp { continue }
                }
                found[symbol] = quote
                // Probe the next enabled source only for missing or lagging instruments.
                if timely && !(market == .a && liveA && receivedAt.timeIntervalSince(quote.timestamp) > 8) {
                    pending.remove(symbol)
                }
            }
            let failed = response.limited || (response.failed && response.quotes.isEmpty)
            let failures = failed ? min(5, (previous?.failures ?? 0) + 1) : 0
            let backoff = response.limited ? 120 : min(240, 15 << failures)
            let stale = liveA && !failed && received == 0 && rejected == 0 ? min(6, (previous?.staleRounds ?? 0) + 1) : 0
            let staleDelay = min(30, 1 << stale)
            let pauseStale = stale >= 3 && freshAlternative(to: pid, enabled: enabled, at: receivedAt)
            let retry = failed ? backoff : (pauseStale ? staleDelay : 0)
            let millis = (ProcessInfo.processInfo.systemUptime - started) * 1000
            health[market, default: [:]][pid] = ProviderHealth(
                requested: batch.count, received: received, elapsedMS: Int(millis),
                retryAfter: retry > 0 ? receivedAt.addingTimeInterval(Double(retry)) : nil,
                delayed: delayed, rejected: rejected, staleRounds: stale, failures: failures, oldestTimestamp: oldest
            )
        }
        return found
    }
}
