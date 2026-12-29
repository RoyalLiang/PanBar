import Foundation

struct AgentLedger: Codable, Equatable, Sendable {
    var grant: AgentGrant?
    var reports = [AgentReport]()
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
            grant.symbols.contains(work.symbol), (retryAfter ?? .distantPast) <= now,
            completed[work.key] == nil
        else { return false }
        if let last = attempts[work.key], now.timeIntervalSince(last) < 3600 { return false }
        guard used(at: now) < grant.options.limit else { return false }
        attempts = attempts.filter { now.timeIntervalSince($0.value) < 2 * 86400 }
        charges = charges.filter { now.timeIntervalSince($0) < 2 * 86400 }
        charges.append(now)
        completed = completed.filter { now.timeIntervalSince($0.value) < 21 * 86400 }
        attempts[work.key] = now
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
        if let error {
            let problem = error as? RemoteFailure
            switch problem {
            case .authentication, .key, .redirect, .notFound, .keychain:
                disabled = true
            case .limited: retryAfter = now.addingTimeInterval(1800)
            default: retryAfter = now.addingTimeInterval(300)
            }
            failure = problem?.localizedDescription ?? AnalysisFailure.invalidOutput.localizedDescription
        } else {
            completed[report.id] = now
            failure = nil
            retryAfter = nil
        }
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
    private(set) var running: SymbolID?

    private struct Job {
        let bookID: String
        let grant: AgentGrant
        let event: WatchEvent?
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
    func preview(_ grant: AgentGrant, symbol: SymbolID, events: [WatchEvent]) async -> [AgentWork] {
        guard grant.valid, grant.symbols.contains(symbol) else { return [] }
        let key = ResearchBook(scope: grant.scope, symbol: symbol).id
        guard let book = try? await books(key), book.id == key else { return [] }
        let asOf = now()
        var result = [AgentWork]()
        for cycle in AgentCycle.allCases where grant.options.allows(cycle) {
            let event = cycle == .live ? events.first { $0.symbol == symbol } : nil
            if let work = await AgentWork.prepare(
                grant: grant, book: book, cycle: cycle, event: event,
                now: asOf, clock: clock)
            {
                result.append(work)
            }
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
        running = nil
        onChange?()
    }

    func schedule(scope: UUID?, keys: [String], active: Set<SymbolID>, events: [WatchEvent] = []) {
        let state = ledger(scope)
        let live = !events.isEmpty
        guard let grant = state.grant, grant.scope == scope, grant.valid, !state.disabled,
            (state.retryAfter ?? .distantPast) <= now(), state.used(at: now()) < grant.options.limit,
            live ? grant.options.live : (grant.options.daily || grant.options.weekly)
        else { return }
        let authorized = grant.symbols.intersection(active)
        let selected = Set(keys)
        var additions = [Job]()
        if live {
            var seen = Set(pending.compactMap { $0.event?.id })
            for event in events where authorized.contains(event.symbol) {
                let id = ResearchBook(scope: scope, symbol: event.symbol).id
                if seen.insert(event.id).inserted {
                    additions.append(Job(bookID: id, grant: grant, event: event))
                }
            }
            // Keep the newest burst bounded without dropping close reviews.
            let intraday = additions + pending.filter { $0.event != nil }
            pending = Array(intraday.prefix(12)) + pending.filter { $0.event == nil }
        } else {
            for symbol in authorized.sorted(by: { $0.storageKey < $1.storageKey }) {
                let id = ResearchBook(scope: scope, symbol: symbol).id
                guard selected.contains(id), !pending.contains(where: { $0.bookID == id && $0.event == nil }) else {
                    continue
                }
                pending.append(Job(bookID: id, grant: grant, event: nil))
            }
        }
        guard task == nil, !pending.isEmpty else { return }
        task = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled && !pending.isEmpty { await perform(pending.removeFirst()) }
            if !Task.isCancelled {
                task = nil
                running = nil
                onChange?()
            }
        }
    }

    private func perform(_ job: Job) async {
        let grant = job.grant
        let id = scopeID(grant.scope)
        guard !Task.isCancelled, let current = ledgers[id], current.grant == grant, !current.disabled,
            (current.retryAfter ?? .distantPast) <= now(), current.used(at: now()) < grant.options.limit,
            let book = try? await books(job.bookID), book.id == job.bookID, !Task.isCancelled
        else { return }
        let cycles: [AgentCycle] = job.event == nil ? [.daily, .weekly] : [.live]
        for cycle in cycles {
            guard !Task.isCancelled, let active = ledgers[id], !active.disabled,
                (active.retryAfter ?? .distantPast) <= now(), active.used(at: now()) < grant.options.limit
            else { return }
            let key: String
            if let event = job.event {
                key = event.id
            } else if let card = book.cards.first(where: { $0.cadence.rawValue == cycle.rawValue }) {
                key = AgentWork.closeKey(book.symbol, card)
            } else {
                continue
            }
            guard active.completed[key] == nil, grant.options.allows(cycle),
                let work = await AgentWork.prepare(
                    grant: grant, book: book, cycle: cycle,
                    event: job.event, now: now(), clock: clock)
            else { continue }
            guard !Task.isCancelled, var state = ledgers[id], state.grant == grant else { return }
            if let event = job.event, now().timeIntervalSince(event.at) > 60 { return }
            guard state.reserve(work, at: now()) else { continue }
            guard let profile = try? profiles().first(where: grant.matches) else {
                ledgers[id]?.disabled = true
                ledgers[id]?.failure = RemoteFailure.keychain.localizedDescription
                commit()
                return
            }
            // Persist before dispatch. A cancellation may already have incurred a charge.
            ledgers[id] = state
            running = book.symbol
            commit()
            guard !Task.isCancelled, ledgers[id]?.grant == grant else { return }
            let report: AgentReport
            var failure: Error?
            do {
                let picks = try await analyze(work.request, profile)
                report = try work.report(picks, at: now())
            } catch is CancellationError { return } catch {
                guard !Task.isCancelled, let fallback = try? work.report(nil, at: now()) else { return }
                failure = error
                report = fallback
            }
            guard !Task.isCancelled, let saved = try? await books(job.bookID), !Task.isCancelled,
                saved.automatic, saved.stamp == book.stamp, ledgers[id]?.grant == grant
            else { return }
            ledgers[id]?.record(report, error: failure, now: now())
            commit()
        }
    }
}
