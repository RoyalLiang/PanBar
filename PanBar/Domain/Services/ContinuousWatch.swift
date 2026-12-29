import Foundation

/// Debounce intermittent quote gaps. Scheduled breaks never count as outages.
struct WatchCoverage: Equatable, Sendable {
    enum Transition: String, Codable, Sendable { case gap, recovered }
    private(set) var expected = Set<SymbolID>()
    private(set) var missing = Set<SymbolID>()
    private(set) var since: Date?
    private(set) var confirmed = false
    private(set) var checked: Date?
    private var rounds = 0

    mutating func observe(_ symbols: Set<SymbolID>, fresh: Set<SymbolID>, at now: Date) -> Transition? {
        if symbols != expected || (checked ?? .distantPast) > now {
            self = WatchCoverage()
            expected = symbols
        }
        checked = now
        let lost = symbols.subtracting(fresh)
        if lost.isEmpty {
            let recovered = confirmed
            missing = []
            since = nil
            rounds = 0
            confirmed = false
            return recovered ? .recovered : nil
        }
        if since == nil || missing.isDisjoint(with: lost) && !confirmed {
            since = now
            rounds = 0
        }
        missing = lost
        rounds += 1
        if !confirmed, rounds >= 3, let since, now.timeIntervalSince(since) >= 60 {
            confirmed = true
            return .gap
        }
        return nil
    }

    static func open(_ ids: Set<SymbolID>, clock: MarketClock, at now: Date) -> Set<SymbolID> {
        let markets = Set(ids.map(\.market)).filter { clock.status($0, at: now) == .open }
        return ids.filter { markets.contains($0.market) }
    }
}

struct RelayPlan: Codable, Sendable {
    let symbols: [SymbolID]
    let sources: [String: [ProviderID]]
    let move: Int
    let drawdown: Int
    let rises: Bool
    let risks: Bool
    let interval: Int
    let blockPolicy: LargeTradePolicy?

    init(
        symbols: Set<SymbolID>, settings: WatchSettings, preferences: [Market: ProviderPreference], interval: Int = 15
    ) {
        self.symbols = symbols.sorted { $0.storageKey < $1.storageKey }
        var allowed = [String: [ProviderID]]()
        for market in Set(symbols.map(\.market)) {
            guard let pref = preferences[market] else { continue }
            allowed[market.rawValue] = pref.order.filter {
                pref.enabled[$0] == true && Self.supported($0, market: market)
            }
        }
        self.sources = allowed
        move = settings.move
        drawdown = settings.drawdown
        rises = settings.signals
        risks = settings.risk
        self.interval = interval
        self.blockPolicy = settings.largeTrades.enabled ? settings.largeTrades : nil
    }
    private static func supported(_ id: ProviderID, market: Market) -> Bool {
        id == .tencent || id == .eastmoney || (id == .sina && market == .a)
    }
    var valid: Bool {
        guard (1...200).contains(symbols.count), Set(symbols).count == symbols.count,
            (5...300).contains(interval), settings.valid,
            Set(sources.keys) == Set(symbols.map(\.market.rawValue))
        else { return false }
        return symbols.allSatisfy { symbol in
            guard symbol.isValid, let ids = sources[symbol.market.rawValue], Set(ids).count == ids.count,
                ids.allSatisfy({ Self.supported($0, market: symbol.market) })
            else { return false }
            return ids.contains { id in
                switch id {
                case .sina: return symbol.mainlandStock
                case .tencent: return SymbolEncoder.tencent(symbol) != nil
                case .eastmoney: return SymbolEncoder.eastMoney(symbol) != nil
                default: return false
                }
            }
        }
    }
    var settings: WatchSettings {
        var value = WatchSettings()
        value.monitoring = true
        value.signals = rises
        value.risk = risks
        value.move = move
        value.drawdown = drawdown
        value.blockPolicy = blockPolicy
        return value
    }
    var preferences: [Market: ProviderPreference] {
        var result = [Market: ProviderPreference]()
        for market in Market.allCases {
            let ids = sources[market.rawValue] ?? []
            result[market] = ProviderPreference(
                order: ids, enabled: Dictionary(ids.map { ($0, true) }, uniquingKeysWith: { a, _ in a }))
        }
        return result
    }
}
