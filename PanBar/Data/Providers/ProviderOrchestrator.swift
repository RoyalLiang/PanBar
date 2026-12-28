import Foundation

/// Provider 标识。统一 ID 串便于持久化和 UI 显示。
enum ProviderID: String, Codable, CaseIterable, Sendable {
    case tencent
    case eastmoney
    case yahoo
    case finnhub

    var markets: Set<Market> { self == .finnhub ? [.us] : Set(Market.allCases) }

    func enabledByDefault(in market: Market) -> Bool {
        switch self {
        case .tencent, .eastmoney: return true
        case .yahoo: return market == .us
        case .finnhub: return false
        }
    }

    var displayName: String {
        switch self {
        case .tencent:   return L("provider.tencent")
        case .eastmoney: return L("provider.eastmoney")
        case .yahoo:     return "Yahoo Finance"
        case .finnhub:   return "Finnhub"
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
    private let cooldownDuration: TimeInterval = 30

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
    }

    func currentPreferences() -> [Market: ProviderPreference] {
        preferences
    }

    func fetch(_ symbols: [SymbolID]) async throws -> [SymbolID: Quote] {
        let grouped = Dictionary(grouping: Set(symbols.filter(\.isValid)), by: \.market)
        var combined: [SymbolID: Quote] = [:]
        await withTaskGroup(of: [SymbolID: Quote].self) { group in
            for (market, batch) in grouped {
                group.addTask { await self.fetchForMarket(market, symbols: batch) }
            }
            for await batch in group { combined.merge(batch) { first, _ in first } }
        }
        try Task.checkCancellation()
        if !symbols.isEmpty && combined.isEmpty { throw ProviderError.empty }
        return combined
    }

    private func fetchForMarket(_ market: Market, symbols: [SymbolID]) async -> [SymbolID: Quote] {
        guard let pref = preferences[market] ?? ProviderPreference.defaults[market] else { return [:] }
        let version = generation
        let at = now()
        let close = clock.status(market, at: at) == .open ? nil : clock.referenceClose(market, at: at)
        var pending = Set(symbols)
        var found: [SymbolID: Quote] = [:]
        for pid in pref.order where !pending.isEmpty {
            guard !Task.isCancelled, pref.enabled[pid] == true, let provider = providers[pid],
                  provider.supportedMarkets.contains(market) else { continue }
            if let until = health[market]?[pid]?.retryAfter, until > Date() { continue }
            let started = ProcessInfo.processInfo.systemUptime
            var retry: Date?
            let batch = pending.sorted { $0.code < $1.code }
            let size = max(1, provider.batchLimit)
            for start in stride(from: 0, to: batch.count, by: size) {
                if Task.isCancelled || version != generation { return [:] }
                let slice = Array(batch[start..<min(start + size, batch.count)])
                do {
                    let result = try await provider.fetch(slice)
                    for symbol in slice {
                        guard var quote = result[symbol], quote.symbol == symbol, quote.isValid,
                              quote.timestamp.timeIntervalSince(at) <= 60 else { continue }
                        quote.source = pid
                        if quote.isTimely(at: at, sessionClose: close) {
                            found[symbol] = quote
                            pending.remove(symbol)
                        } else if found[symbol].map({ $0.timestamp < quote.timestamp }) ?? true {
                            // Keep the best estimate while trying other enabled providers.
                            found[symbol] = quote
                        }
                    }
                } catch {
                    retry = Date().addingTimeInterval(cooldownDuration)
                    break
                }
            }
            guard version == generation, !Task.isCancelled else { return [:] }
            let millis = (ProcessInfo.processInfo.systemUptime - started) * 1000
            health[market, default: [:]][pid] = ProviderHealth(
                requested: batch.count, received: batch.count - pending.count, elapsedMS: Int(millis), retryAfter: retry
            )
        }
        return found
    }
}
