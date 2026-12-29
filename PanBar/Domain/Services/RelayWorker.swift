#if SWIFT_PACKAGE
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct RelayMessage: Codable, Sendable {
    let id: String
    let time: Date
    let type: String
    let symbol: SymbolID?
    let ratio: Double?
    let missing: Int?
}

struct RelayState: Codable, Sendable {
    var engine = MarketWatch()
    var largeTrades: LargeTradeLedger?
    var queue = [RelayMessage]()
    var coverage = WatchCoverage()
    enum CodingKeys: String, CodingKey { case engine, queue, largeTrades }

    mutating func collect(_ sample: IntradayTape, plan: RelayPlan, at now: Date, clock: MarketClock) {
        guard let policy = plan.blockPolicy, policy.enabled, plan.symbols.contains(sample.symbol) else { return }
        var ledger = largeTrades ?? LargeTradeLedger()
        let hits = ledger.observe(sample, policy: policy, scope: nil, now: now, clock: clock)
        largeTrades = ledger
        queue.append(
            contentsOf: hits.map {
                RelayMessage(id: $0.id, time: $0.stamp, type: $0.kind, symbol: $0.symbol, ratio: nil, missing: nil)
            })
    }

    mutating func expire(plan: RelayPlan, at now: Date, clock: MarketClock) {
        let active = WatchCoverage.open(Set(plan.symbols), clock: clock, at: now)
        queue.removeAll { event in
            if event.symbol.map({ !active.contains($0) }) ?? active.isEmpty { return true }
            let age = now.timeIntervalSince(event.time)
            switch event.type {
            case "largeBuy": return plan.blockPolicy?.buys != true || age > 30
            case "largeSell": return plan.blockPolicy?.sells != true || age > 30
            default: return age > 300
            }
        }
    }

    mutating func observe(plan: RelayPlan, ticks: [SymbolID: Quote], at now: Date, clock: MarketClock) {
        let active = WatchCoverage.open(Set(plan.symbols), clock: clock, at: now)
        let valid = ticks.filter {
            active.contains($0.key) && $0.key == $0.value.symbol && $0.value.isRecent(at: now)
                && clock.status($0.key.market, at: $0.value.timestamp) == .open
        }
        let input = PortfolioInputs(
            holdings: [], watchlist: active.map { WatchItem(symbol: $0, name: "") }, alertSymbols: [],
            baseCurrency: .cny)
        let snap = PortfolioService.assemble(
            input, updates: valid, cached: [:], converter: CurrencyConverter(fromCache: [:]), now: now, clock: clock)
        let events = engine.observe(snap, settings: plan.settings, reports: [], now: now, clock: clock)
        expire(plan: plan, at: now, clock: clock)
        if let signal = coverage.observe(active, fresh: Set(valid.keys), at: now) {
            queue.append(
                RelayMessage(
                    id: signal.rawValue + "." + String(Int(now.timeIntervalSince1970)), time: now,
                    type: signal.rawValue, symbol: nil, ratio: nil, missing: coverage.missing.count))
        }
        queue.append(
            contentsOf: events.map {
                RelayMessage(
                    id: $0.id, time: $0.at, type: $0.kind.rawValue, symbol: $0.symbol, ratio: $0.value, missing: nil)
            })
    }
}

public enum PanBarMonitor {
    private enum Failure: Error { case configuration, delivery }
    static func endpoint(_ value: String) -> URL? {
        guard let url = URL(string: value), url.scheme?.lowercased() == "https", url.host?.isEmpty == false,
            url.user == nil, url.password == nil, url.fragment == nil
        else { return nil }
        return url
    }

    static func send(_ events: [RelayMessage], to url: URL, session: URLSession) async throws {
        guard endpoint(url.absoluteString) != nil else { throw Failure.configuration }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        request.httpBody = try encoder.encode(events)
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw Failure.delivery
        }
    }

    /// The host supplies its own secret URL. Nothing here reads app storage.
    public static func run(_ arguments: [String]) async throws {
        guard arguments.count == 2, ["--check", "--run", "--once"].contains(arguments[0]) else {
            throw Failure.configuration
        }
        let file = URL(fileURLWithPath: arguments[1])
        let plan = try JSONDecoder().decode(RelayPlan.self, from: Data(contentsOf: file))
        guard plan.valid else { throw Failure.configuration }
        if arguments[0] == "--check" {
            print("Valid monitor plan · \(plan.symbols.count) symbols")
            return
        }
        guard let url = endpoint(ProcessInfo.processInfo.environment["PANBAR_WEBHOOK"] ?? "") else {
            throw Failure.configuration
        }
        let storage = file.appendingPathExtension("state")
        var state = RelayState()
        if FileManager.default.fileExists(atPath: storage.path) {
            state = try JSONDecoder().decode(RelayState.self, from: Data(contentsOf: storage))
        }
        let clock = MarketClock()
        let session = AnalysisTransport.session(.ephemeral)
        defer { session.invalidateAndCancel() }
        let router = ProviderOrchestrator(
            providers: [.tencent: TencentProvider(), .eastmoney: EastMoneyProvider(), .sina: SinaProvider()],
            preferences: plan.preferences, clock: clock)
        var rotation = LargeTradeRotation()
        var failures = 0
        var retry = Date.distantPast
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var persisted = try encoder.encode(state)
        func save() throws {
            let data = try encoder.encode(state)
            guard data != persisted else { return }
            try data.write(to: storage, options: .atomic)
            persisted = data
        }
        while !Task.isCancelled {
            let active = WatchCoverage.open(Set(plan.symbols), clock: clock, at: Date())
            let quotes = active.isEmpty ? [:] : ((try? await router.fetch(Array(active))) ?? [:])
            try Task.checkCancellation()
            state.observe(plan: plan, ticks: quotes, at: Date(), clock: clock)
            var tapeFailed = false
            if let policy = plan.blockPolicy,
                let quote = rotation.pick(quotes, policy: policy, now: Date(), clock: clock)
            {
                do {
                    let sample = try await IntradayTape.fetch(.sina, quote: quote)
                    try Task.checkCancellation()
                    state.collect(sample, plan: plan, at: Date(), clock: clock)
                } catch {
                    try Task.checkCancellation()
                    tapeFailed = true
                    rotation.pause(error, now: Date())
                    print("Trade samples unavailable. Quote monitoring remains active.")
                }
            }
            state.expire(plan: plan, at: Date(), clock: clock)
            try save()
            if !state.queue.isEmpty, Date() >= retry {
                do {
                    try await send(state.queue, to: url, session: session)
                    state.queue = []
                    failures = 0
                } catch {
                    failures = min(failures + 1, 5)
                    retry = Date().addingTimeInterval(Double(5 << failures))
                    print("Delivery paused. Pending alerts expire after five minutes.")
                }
                try save()
            }
            if arguments[0] == "--once" {
                guard !tapeFailed, state.queue.isEmpty, active.isEmpty || state.coverage.missing.isEmpty else {
                    throw Failure.delivery
                }
                print("Checked \(active.count) open-market instruments")
                return
            }
            try await Task.sleep(nanoseconds: UInt64(active.isEmpty ? 30 : plan.interval) * 1_000_000_000)
        }
    }
}
#endif
