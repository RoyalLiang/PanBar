import Foundation

/// A read-only explanation of the same gates used before charging a request.
enum AgentReadiness: Equatable, Sendable {
    case ready, completed, paused, budget
    case cooldown(Date)
    case needsApproval
    case noPlan, frequency, incomplete, noEvent, noMonitoring, noGroup, offline, processing, queued, previewOnly
}

struct AgentInspection: Sendable {
    struct Check: Sendable {
        let title: String
        let state: AgentReadiness
    }
    var checks = [Check]()
    var items = [AgentWork]()
    var group: BasketWork?
}

struct AgentLedger: Codable, Equatable, Sendable {
    var grant: AgentGrant?
    var reports = [AgentReport]()
    var baskets: [BasketReport]?
    var attempts = [String: Date]()
    var charges = [Date]()
    var completed = [String: Date]()
    var retryAfter: Date?
    var disabled = false
    var failure: String?

    func used(at now: Date) -> Int {
        charges.filter { Calendar.current.isDate($0, inSameDayAs: now) }.count
    }

    mutating func reserve(_ work: AgentWork, at now: Date) -> Bool {
        guard let grant, !disabled, grant.valid, grant.options.allows(work.context.cycle),
            grant.symbols.contains(work.symbol)
        else { return false }
        return reserve(key: work.key, at: now)
    }

    mutating func reserve(_ work: BasketWork, at now: Date) -> Bool {
        guard let grant, grant.options.portfolio == true,
            work.basket.rows.allSatisfy({ grant.symbols.contains($0.symbol) })
        else { return false }
        return reserve(key: work.key, at: now)
    }

    func readiness(_ key: String, grant proposed: AgentGrant, at now: Date) -> AgentReadiness {
        guard grant == proposed else { return .needsApproval }
        if completed[key] != nil { return .completed }
        if disabled { return .paused }
        if used(at: now) >= proposed.options.limit { return .budget }
        let next = max(retryAfter ?? .distantPast, attempts[key]?.addingTimeInterval(3600) ?? .distantPast)
        return next > now ? .cooldown(next) : .ready
    }

    private mutating func reserve(key: String, at now: Date) -> Bool {
        guard let grant, grant.valid, readiness(key, grant: grant, at: now) == .ready else { return false }
        attempts = attempts.filter { now.timeIntervalSince($0.value) < 2 * 86400 }
        charges = charges.filter { now.timeIntervalSince($0) < 2 * 86400 }
        charges.append(now)
        completed = completed.filter { now.timeIntervalSince($0.value) < 21 * 86400 }
        attempts[key] = now
        return true
    }

    mutating func record(_ report: AgentReport, error: Error?, now: Date) {
        reports.removeAll {
            $0.id == report.id
                || (report.cycle != .live && $0.cycle == report.cycle
                    && $0.symbol == report.symbol && $0.day == report.day)
        }
        reports.insert(report, at: 0)
        reports = Array(reports.prefix(40))
        finish(report.id, error: error, now: now)
    }

    mutating func record(_ report: BasketReport, error: Error?, now: Date) {
        let past = (baskets ?? []).filter { $0.day != report.day || $0.market != report.market }
        baskets = [report] + Array(past.prefix(11))
        finish(report.id, error: error, now: now)
    }

    private mutating func finish(_ key: String, error: Error?, now: Date) {
        if let error {
            failed(error, now: now)
        } else {
            completed[key] = now
            failure = nil
            retryAfter = nil
        }
    }

    // A provider rejection still applies if the plan changed while awaiting the response.
    mutating func failed(_ error: Error, now: Date) {
        let problem = error as? RemoteFailure
        switch problem {
        case .authentication, .key, .redirect, .notFound, .keychain, .model, .endpoint:
            disabled = true
        case .limited: retryAfter = now.addingTimeInterval(1800)
        default: retryAfter = now.addingTimeInterval(300)
        }
        failure = problem?.localizedDescription ?? AnalysisFailure.invalidOutput.localizedDescription
    }
}

/// Serializes background requests independently of polling and the local model.
/// Injected dependencies let the same state machine run with isolated data in tests.
@MainActor
final class RemoteAgent {
    typealias BookLoader = @Sendable (String) async throws -> ResearchBook?
    typealias ProfileLoader = @Sendable () throws -> [RemoteProfile]
    typealias Analyzer = @Sendable (InsightRequest, RemoteProfile) async throws -> [InsightFinding]
    private let defaults: UserDefaults
    private let clock: MarketClock
    private let now: @Sendable () -> Date
    private let books: BookLoader
    private let profiles: ProfileLoader
    private let analyze: Analyzer
    private let storageKey = "agent.background.v1"
    private var ledgers: [String: AgentLedger]
    private var pending = [Job]()
    private var task: Task<Void, Never>?
    var isBusy: Bool { task != nil }
    var onChange: (() -> Void)?
    private var current: Job?
    var activity: String? { current?.title }
    var queueDepth: Int { pending.count }

    private struct Job {
        let grant: AgentGrant
        let target: Target

        enum Target {
            case live(WatchEvent)
            case close(SymbolID, AgentCycle)
            case group(Market, [SymbolID])
        }

        var event: WatchEvent? {
            if case .live(let event) = target { return event }
            return nil
        }

        var id: String {
            switch target {
            case .live(let event): return event.id
            case .close(let symbol, let cycle): return symbol.storageKey + "." + cycle.rawValue
            case .group(let market, _): return "basket." + market.rawValue
            }
        }

        func uses(_ key: String) -> Bool {
            func matches(_ symbol: SymbolID) -> Bool { ResearchBook(scope: grant.scope, symbol: symbol).id == key }
            switch target {
            case .live(let event): return matches(event.symbol)
            case .close(let symbol, _): return matches(symbol)
            case .group(_, let symbols): return symbols.contains(where: matches)
            }
        }

        var title: String {
            switch target {
            case .live(let event): return event.symbol.code + " · " + AgentCycle.live.title
            case .close(let symbol, let cycle): return symbol.code + " · " + cycle.title
            case .group(let market, _): return market.displayName + " · " + L("desk.groupAI")
            }
        }
    }

    init(
        defaults: UserDefaults, clock: MarketClock, books: @escaping BookLoader, profiles: @escaping ProfileLoader,
        now: @escaping @Sendable () -> Date = { Date() },
        analyze: @escaping Analyzer = { input, profile in
            try await RemoteAnalysisClient().explain(input, using: profile)
        }
    ) {
        self.defaults = defaults
        self.clock = clock
        self.books = books
        self.profiles = profiles
        self.now = now
        self.analyze = analyze
        ledgers =
            defaults.data(forKey: storageKey).flatMap {
                try? JSONDecoder().decode([String: AgentLedger].self, from: $0)
            } ?? [:]
    }

    private func scopeID(_ scope: UUID?) -> String { scope?.uuidString ?? "all" }
    func ledger(_ scope: UUID?) -> AgentLedger { ledgers[scopeID(scope)] ?? AgentLedger() }

    private func commit() {
        if let data = try? JSONEncoder().encode(ledgers) {
            defaults.set(data, forKey: storageKey)
        } else {
            // Never leave an older grant enabled on disk if a new state cannot be saved.
            defaults.removeObject(forKey: storageKey)
            ledgers = [:]
        }
        onChange?()
    }

    /// Dry run of the exact evidence projection. Does not read credentials,
    /// reserve quota, change the grant or call either model service.
    func inspect(
        _ grant: AgentGrant, symbol: SymbolID, events: [WatchEvent], monitored: Bool, offline: Bool
    ) async -> AgentInspection {
        var result = AgentInspection()
        guard grant.valid, grant.symbols.contains(symbol) else { return result }
        let key = ResearchBook(scope: grant.scope, symbol: symbol).id
        guard let book = try? await books(key), book.id == key, book.automatic else {
            result.checks.append(.init(title: symbol.code, state: .noPlan))
            return result
        }
        let asOf = now()
        func status(_ key: String, target: Job.Target) -> AgentReadiness {
            let job = Job(grant: grant, target: target)
            if current?.grant == grant, current?.id == job.id { return .processing }
            let state = ledger(grant.scope).readiness(key, grant: grant, at: asOf)
            guard state == .ready else { return state }
            if offline { return .offline }
            if pending.contains(where: { $0.grant == grant && $0.id == job.id }) { return .queued }
            // Past events are never re-sent by a preview or a fresh authorization.
            return job.event == nil ? .ready : .previewOnly
        }
        for cycle in AgentCycle.allCases where grant.options.allows(cycle) {
            guard !Task.isCancelled else { return result }
            let event =
                cycle == .live ? events.first { $0.symbol == symbol && $0.isCurrent(at: asOf, clock: clock) } : nil
            let state: AgentReadiness
            if cycle == .live && !monitored {
                state = .noMonitoring
            } else if cycle == .live && event == nil {
                state = .noEvent
            } else if cycle != .live && !(book.plan.frequency ?? .both).includes(cycle == .daily ? .daily : .weekly) {
                state = .frequency
            } else if let work = await AgentWork.prepare(
                grant: grant, book: book, cycle: cycle, event: event, now: asOf, clock: clock)
            {
                result.items.append(work)
                state = status(work.key, target: event.map(Job.Target.live) ?? .close(symbol, cycle))
            } else {
                state = .incomplete
            }
            result.checks.append(.init(title: cycle.title, state: state))
        }
        if grant.options.portfolio == true {
            let members = grant.symbols.filter { $0.market == symbol.market }.sorted { $0.code < $1.code }
            let group = await basketPreview(grant, members: members)
            result.group = group
            let state = group.map { status($0.key, target: .group(symbol.market, members)) } ?? .noGroup
            result.checks.append(.init(title: symbol.market.displayName + " · " + L("desk.groupAI"), state: state))
        }
        return result
    }

    func approve(_ grant: AgentGrant) throws {
        guard grant.valid, try profiles().contains(where: grant.matches) else { throw RemoteFailure.keychain }
        cancel()
        let id = scopeID(grant.scope)
        var state = ledger(grant.scope)
        if state.grant != grant {
            state.reports = []
            state.baskets = nil
            state.completed = [:]
        }
        state.grant = grant
        state.disabled = false
        state.failure = nil
        ledgers[id] = state
        commit()
    }

    func revoke(_ scope: UUID?) {
        cancel()
        let id = scopeID(scope)
        // Re-enabling or switching keys must not reset the day's budget.
        if let state = ledgers[id] {
            ledgers[id] = AgentLedger(attempts: state.attempts, charges: state.charges, retryAfter: state.retryAfter)
        }
        commit()
    }

    func validateProfiles(_ available: [RemoteProfile]) {
        let invalid = ledgers.values.compactMap(\.grant).filter { grant in
            !available.contains(where: grant.matches)
        }
        for grant in invalid { revoke(grant.scope) }
    }

    func reset() {
        cancel()
        ledgers = [:]
        defaults.removeObject(forKey: storageKey)
        onChange?()
    }

    func cancel() {
        task?.cancel()
        task = nil
        pending = []
        current = nil
        onChange?()
    }

    func schedule(scope: UUID?, keys: [String], active: Set<SymbolID>, events: [WatchEvent] = []) {
        let state = ledger(scope)
        let live = !events.isEmpty
        guard let grant = state.grant, grant.scope == scope, grant.valid, !state.disabled,
            (state.retryAfter ?? .distantPast) <= now(), state.used(at: now()) < grant.options.limit,
            live
                ? grant.options.live
                : (grant.options.daily || grant.options.weekly || grant.options.portfolio == true)
        else { return }
        let authorized = grant.symbols.intersection(active)
        var known = Set(pending.map(\.id))
        if let current { known.insert(current.id) }
        let timestamp = now()
        if live {
            let additions = events.compactMap { event -> Job? in
                guard authorized.contains(event.symbol), (-5...60).contains(timestamp.timeIntervalSince(event.at)),
                    state.readiness(event.id, grant: grant, at: timestamp) == .ready,
                    known.insert(event.id).inserted
                else { return nil }
                return Job(grant: grant, target: .live(event))
            }
            let intraday =
                additions
                + pending.filter {
                    guard let event = $0.event else { return false }
                    return (-5...60).contains(timestamp.timeIntervalSince(event.at))
                }
            pending = Array(intraday.prefix(12)) + pending.filter { $0.event == nil }
        } else {
            let selected = Set(keys)
            let symbols = authorized.sorted { $0.storageKey < $1.storageKey }
            func included(_ symbol: SymbolID) -> Bool {
                selected.contains(ResearchBook(scope: scope, symbol: symbol).id)
            }
            // Spend small budgets on the least recently reviewed markets / tasks first.
            // Both sorts are stable, keeping deterministic order for ties.
            var groups = [(Job, Date)]()
            if grant.options.portfolio == true {
                for market in Market.allCases {
                    let group = symbols.filter { $0.market == market }
                    let job = Job(grant: grant, target: .group(market, group))
                    guard group.count >= 2, group.allSatisfy(included), !known.contains(job.id) else { continue }
                    let last = state.baskets?.first { $0.market == market }?.generated
                    groups.append((job, last ?? .distantPast))
                }
            }
            var closes = [(Job, Date)]()
            for cycle in [AgentCycle.daily, .weekly] where grant.options.allows(cycle) {
                for symbol in symbols where included(symbol) {
                    let job = Job(grant: grant, target: .close(symbol, cycle))
                    guard !known.contains(job.id) else { continue }
                    let last = state.reports.first { $0.symbol == symbol && $0.cycle == cycle }?.generated
                    closes.append((job, last ?? .distantPast))
                }
            }
            pending += groups.sorted { $0.1 < $1.1 }.map(\.0)
            pending += closes.sorted { $0.1 < $1.1 }.map(\.0)
        }
        guard task == nil, !pending.isEmpty else {
            onChange?()
            return
        }
        task = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled && !pending.isEmpty {
                let job = pending.removeFirst()
                let state = ledger(job.grant.scope)
                guard state.grant == job.grant, !state.disabled, (state.retryAfter ?? .distantPast) <= now(),
                    state.used(at: now()) < job.grant.options.limit
                else { continue }
                current = job
                onChange?()
                await perform(job)
            }
            if !Task.isCancelled {
                current = nil
                task = nil
                onChange?()
            }
        }
    }

    func basketPreview(_ grant: AgentGrant, members: [SymbolID]) async -> BasketWork? {
        guard grant.options.portfolio == true, Set(members).isSubset(of: grant.symbols), members.count >= 2 else {
            return nil
        }
        var plans = [ResearchBook]()
        for symbol in members {
            let key = ResearchBook(scope: grant.scope, symbol: symbol).id
            guard !Task.isCancelled, let plan = try? await books(key), plan.id == key, plan.automatic else {
                return nil
            }
            if plan.plan.frequency != .weekly { plans.append(plan) }
        }
        return await BasketWork.prepare(plans, grant: grant, now: now(), clock: clock)
    }

    private func perform(_ job: Job) async {
        let grant = job.grant
        switch job.target {
        case .group(_, let members):
            guard let work = await basketPreview(grant, members: members) else { return }
            await dispatch(
                grant, request: work.request, revisions: work.revisions,
                reserve: { $0.reserve(work, at: $1) }, report: work.report,
                record: { $0.record($1, error: $2, now: $3) })
        case .live(let event):
            await performSingle(grant, symbol: event.symbol, cycle: .live, event: event)
        case .close(let symbol, let cycle):
            await performSingle(grant, symbol: symbol, cycle: cycle, event: nil)
        }
    }

    private func performSingle(_ grant: AgentGrant, symbol: SymbolID, cycle: AgentCycle, event: WatchEvent?) async {
        let id = ResearchBook(scope: grant.scope, symbol: symbol).id
        guard !Task.isCancelled, let book = try? await books(id), book.id == id, !Task.isCancelled else { return }
        let key: String
        if let event {
            key = event.id
        } else if let card = book.cards.first(where: { $0.cadence.rawValue == cycle.rawValue }) {
            key = AgentWork.closeKey(symbol, card)
        } else {
            return
        }
        guard ledger(grant.scope).readiness(key, grant: grant, at: now()) == .ready,
            let work = await AgentWork.prepare(
                grant: grant, book: book, cycle: cycle, event: event, now: now(), clock: clock)
        else { return }
        if let event, !event.isCurrent(at: now(), clock: clock) { return }
        await dispatch(
            grant, request: work.request, revisions: [id: book.stamp],
            reserve: { $0.reserve(work, at: $1) }, report: work.report,
            record: { $0.record($1, error: $2, now: $3) })
    }

    /// Share the exact cost, cancellation and version checks for single and portfolio reports.
    private func dispatch<Report>(
        _ grant: AgentGrant, request: InsightRequest, revisions: [String: UUID?],
        reserve: (inout AgentLedger, Date) -> Bool,
        report: ([InsightFinding]?, Date) throws -> Report,
        record: (inout AgentLedger, Report, Error?, Date) -> Void
    ) async {
        let id = scopeID(grant.scope)
        guard !Task.isCancelled, var state = ledgers[id], state.grant == grant, reserve(&state, now()) else { return }
        guard let profile = try? profiles().first(where: grant.matches) else {
            ledgers[id]?.failed(RemoteFailure.keychain, now: now())
            commit()
            return
        }
        if let event = current?.event, !event.isCurrent(at: now(), clock: clock) { return }
        // Persist before dispatch. Even a cancelled request may incur a charge.
        ledgers[id] = state
        commit()
        guard !Task.isCancelled, ledgers[id]?.grant == grant else { return }
        let result: Report
        var failure: Error?
        do {
            let findings = try await analyze(request, profile)
            result = try report(findings, now())
        } catch is CancellationError { return } catch {
            guard !Task.isCancelled, ledgers[id]?.grant == grant else { return }
            ledgers[id]?.failed(error, now: now())
            commit()
            guard let fallback = try? report(nil, now()) else { return }
            failure = error
            result = fallback
        }
        for (key, stamp) in revisions {
            guard !Task.isCancelled, let book = try? await books(key), book.id == key, book.automatic,
                book.stamp == stamp
            else {
                if !Task.isCancelled { pending.removeAll { $0.uses(key) } }
                return
            }
        }
        guard !Task.isCancelled, var latest = ledgers[id], latest.grant == grant else { return }
        record(&latest, result, failure, now())
        ledgers[id] = latest
        commit()
    }
}
