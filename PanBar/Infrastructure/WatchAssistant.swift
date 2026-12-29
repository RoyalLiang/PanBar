import Combine
import Foundation
import UserNotifications

/// Register calendar reminders with macOS even when quote polling is paused.
/// Written content is generic until the last seconds of a visible, online session.
@MainActor
final class WatchAssistant: ObservableObject {
    @Published private(set) var settings: WatchSettings
    @Published private(set) var reminders: [WatchReminder] = []
    @Published private(set) var reports: [WatchReport] = []
    @Published private(set) var events: [WatchEvent] = []
    @Published private(set) var checks: [String: String] = [:]
    private var inspections: [WatchEvent] = []
    private var inspectionTask: Task<Void, Never>?
    @Published private(set) var failed = false
    @Published private(set) var reportError = false
    private static let planKey = "watch.daily.v1"
    private static let historyKey = "watch.delivered.v1"
    private let clock: MarketClock
    private let portfolios: PortfolioRepository
    private let defaults: UserDefaults
    private let center = UNUserNotificationCenter.current()
    let remote: RemoteAgent
    private static let tradesKey = "watch.largeTrades.v1"
    private var largeTradeLedger: LargeTradeLedger
    private var rotation = LargeTradeRotation()
    private var tradeTask: Task<Void, Never>?
    @Published private(set) var largeTrades = [LargeTradeEvent]()
    @Published private(set) var tradeIssue: FeedIssue?
    @Published private(set) var lastTradeCheck: Date?
    private var engine: MarketWatch
    private weak var refresher: QuoteRefresher?
    private var scheduleTask: Task<Void, Never>?
    private var reportTask: Task<Void, Never>?
    private var observation: AnyCancellable?
    private var calendarChanges: AnyCancellable?
    private var suspended = false
    private var scope: UUID?
    private var awaitingSnapshot = false
    private var running = false
    private var activity: NSObjectProtocol?
    @Published private(set) var coverage = WatchCoverage()
    @Published private(set) var holdingAwake = false

    func updateActivity(open: Set<Market>) {
        let enabled =
            running && !suspended && !awaitingSnapshot && settings.monitoring
            && refresher?.privacyHidden == false && refresher?.isOffline == false
        let active =
            enabled && !open.isEmpty
            && (refresher.map { ref in
                ref.snapshot.positions.contains { open.contains($0.holding.symbol.market) }
                    || (settings.includeWatchlist
                        && ref.snapshot.watchlist.contains { open.contains($0.symbol.market) })
            } ?? false)
        if !active, tradeTask != nil {
            tradeTask?.cancel()
            tradeTask = nil
        }
        if !active, coverage.checked != nil { coverage = WatchCoverage() }
        let keep = active && settings.keepAwake == true
        if keep && activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.idleSystemSleepDisabled], reason: L("desk.stay"))
            holdingAwake = true
        } else if !keep, let token = activity {
            ProcessInfo.processInfo.endActivity(token)
            activity = nil
            holdingAwake = false
        }
    }

    init(clock: MarketClock, portfolios: PortfolioRepository, defaults: UserDefaults = .standard) {
        self.clock = clock
        self.portfolios = portfolios
        self.defaults = defaults
        remote = RemoteAgent(
            defaults: defaults, clock: clock,
            books: { try await portfolios.research($0) },
            profiles: { try CredentialStore.read(.analysis).map(RemoteProfile.decodeProfiles) ?? [] })
        let plan = defaults.data(forKey: Self.planKey).flatMap {
            try? JSONDecoder().decode(WatchSettings.self, from: $0)
        }
        settings = plan?.valid == true ? (plan ?? WatchSettings()) : WatchSettings()
        largeTradeLedger =
            defaults.data(forKey: Self.tradesKey).flatMap {
                try? JSONDecoder().decode(LargeTradeLedger.self, from: $0)
            } ?? LargeTradeLedger()
        engine =
            defaults.data(forKey: Self.historyKey).flatMap {
                try? JSONDecoder().decode(MarketWatch.self, from: $0)
            } ?? MarketWatch()
        remote.onChange = { [weak self] in self?.objectWillChange.send() }
    }

    func start(_ refresher: QuoteRefresher) {
        self.refresher = refresher
        running = true
        scope = refresher.snapshot.portfolioID
        let notices = NotificationCenter.default
        calendarChanges = notices.publisher(for: .NSSystemTimeZoneDidChange)
            .merge(with: notices.publisher(for: .NSCalendarDayChanged)).sink { [weak self] _ in
                Task { @MainActor in self?.reschedule() }
            }
        observation = NotificationService.shared.$authorizationStatus.removeDuplicates().sink { [weak self] _ in
            Task { @MainActor in self?.reschedule() }
        }
    }

    func stop() {
        running = false
        updateActivity(open: [])
        stopInspections()
        scheduleTask?.cancel()
        reportTask?.cancel()
        observation = nil
        calendarChanges = nil
    }

    func save(_ plan: WatchSettings) throws {
        guard plan.valid else { throw StoreError.invalidRecord }
        defaults.set(try JSONEncoder().encode(plan), forKey: Self.planKey)
        if plan.blockPolicy != settings.blockPolicy || !plan.monitoring
            || plan.includeWatchlist != settings.includeWatchlist
        {
            largeTrades = []
            tradeIssue = nil
            lastTradeCheck = nil
        }
        settings = plan
        coverage = WatchCoverage()
        updateActivity(open: refresher?.openMarkets ?? [])
        stopInspections()
        if plan.enabled { NotificationService.shared.requestAuthorizationIfNeeded() }
        reschedule()
    }

    func environmentChanged(sleeping: Bool) {
        suspended = sleeping
        updateActivity(open: [])
        stopInspections()
        if sleeping || refresher?.privacyHidden == true {
            reportTask?.cancel()
            events = []
            reports = []
            largeTrades = []
            tradeIssue = nil
            lastTradeCheck = nil
        }
        reschedule()
    }

    func portfolioChanged() {
        stopInspections()
        events = []
        reports = []
        reportTask?.cancel()
        scope = nil
        largeTrades = []
        tradeIssue = nil
        lastTradeCheck = nil
        awaitingSnapshot = true
        updateActivity(open: [])
        reportError = false
        reschedule()
    }

    func snapshotReady(_ snapshot: PortfolioSnapshot) {
        guard awaitingSnapshot else { return }
        awaitingSnapshot = false
        scope = snapshot.portfolioID
        loadReports()
        reschedule()
    }

    func calendarChanged() {
        loadReports()
        reschedule()
    }

    func loadReports(for source: QuoteRefresher? = nil) {
        guard !awaitingSnapshot, !suspended, let refresher = source ?? self.refresher, !refresher.privacyHidden else {
            return
        }
        let current = refresher.snapshot.portfolioID
        scope = current
        reportTask?.cancel()
        let repository = portfolios
        let clock = clock
        reportTask = Task { [weak self] in
            do {
                let rows = try await repository.watchReports(scope: current, now: Date(), clock: clock)
                guard !Task.isCancelled, let self, self.scope == current, !refresher.privacyHidden
                else { return }
                self.reports = rows
                self.reportError = false
            } catch {
                if !Task.isCancelled {
                    self?.reports = []
                    self?.reportError = true
                }
            }
        }
    }

    func observe(_ snapshot: PortfolioSnapshot) {
        guard running, settings.monitoring, !suspended, let refresher,
            !refresher.privacyHidden, !refresher.isOffline
        else { return }
        let now = Date()
        let symbols = WatchCoverage.open(settings.symbols(in: snapshot), clock: clock, at: now)
        let fresh = symbols.filter {
            snapshot.freshSymbols.contains($0) && !snapshot.estimated($0)
                && snapshot.allQuotes[$0]?.isRecent(at: now) == true
        }
        if let transition = coverage.observe(symbols, fresh: fresh, at: now), settings.connectionAlerts == true,
            NotificationService.shared.authorizationStatus == .authorized
        {
            NotificationService.shared.send(
                identifier: "panbar.coverage.\(transition.rawValue)", title: L("watch.monitor"),
                body: transition == .gap ? L("desk.lost") : L("desk.restored"), sound: settings.sound)
        }
        scanTrades(snapshot, fresh: fresh, now: now)
        let signals = engine.observe(
            snapshot, settings: settings, reports: scope == snapshot.portfolioID ? reports : [],
            now: Date(), clock: clock)
        guard !signals.isEmpty else { return }
        // Keep the per-day deduplication ledger on this Mac and out of exports.
        if let blob = try? JSONEncoder().encode(engine) { defaults.set(blob, forKey: Self.historyKey) }
        events = Array((signals + events).prefix(40))
        if settings.reviewMoves { enqueue(signals, snapshot: snapshot) }
        if !awaitingSnapshot && snapshot.portfolioID == scope {
            remote.schedule(scope: scope, keys: [], active: settings.symbols(in: snapshot), events: signals)
        }
        guard NotificationService.shared.authorizationStatus == .authorized else { return }
        let top = signals.prefix(3).map(\.title).joined(separator: "  ·  ")
        let body = settings.details ? top : L("watch.generic")
        NotificationService.shared.send(
            identifier: "panbar.monitor.\(UUID().uuidString)",
            title: L("watch.monitor") + " · \(signals.count)", body: body, sound: settings.sound)
    }

    private func scanTrades(_ snapshot: PortfolioSnapshot, fresh: Set<SymbolID>, now: Date) {
        let policy = settings.largeTrades
        if let lastTradeCheck,
            MarketClock.dateString(lastTradeCheck, tz: Market.a.timeZone)
                != MarketClock.dateString(now, tz: Market.a.timeZone)
        {
            largeTrades = []
            self.lastTradeCheck = nil
            tradeIssue = nil
        }
        guard policy.enabled, !awaitingSnapshot, tradeTask == nil, scope == snapshot.portfolioID else { return }
        let selected = snapshot.allQuotes.filter { fresh.contains($0.key) && $0.key.mainlandStock }
        guard let tick = rotation.pick(selected, policy: policy, now: now, clock: clock) else { return }
        let portfolio = snapshot.portfolioID
        tradeTask = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.tradeTask = nil } }
            let tape: IntradayTape
            do {
                tape = try await IntradayTape.fetch(.sina, quote: tick)
            } catch {
                guard !Task.isCancelled else { return }
                rotation.pause(error, now: Date())
                tradeIssue = error as? FeedIssue ?? .network
                return
            }
            let time = Date()
            guard !Task.isCancelled, running, settings.monitoring, settings.largeTrades == policy,
                !suspended, !awaitingSnapshot, portfolio == scope, let refresher,
                !refresher.privacyHidden, !refresher.isOffline, refresher.snapshot.portfolioID == portfolio,
                settings.symbols(in: refresher.snapshot).contains(tick.symbol),
                !refresher.snapshot.estimated(tick.symbol),
                refresher.snapshot.allQuotes[tick.symbol]?.isRecent(at: time) == true
            else { return }
            lastTradeCheck = time
            tradeIssue = time.timeIntervalSince(tape.latest) > 30 ? .delayed : nil
            let hits = largeTradeLedger.observe(tape, policy: policy, scope: portfolio, now: time, clock: clock)
            guard !hits.isEmpty else { return }
            if let data = try? JSONEncoder().encode(largeTradeLedger) { defaults.set(data, forKey: Self.tradesKey) }
            largeTrades = Array((hits + largeTrades).prefix(20))
            guard NotificationService.shared.authorizationStatus == .authorized else { return }
            for item in hits {
                NotificationService.shared.send(
                    identifier: "panbar.block.\(UUID().uuidString)",
                    title: item.title + " · " + L("block.vendor"),
                    body: settings.details ? item.detail : L("block.generic"), sound: settings.sound)
            }
        }
    }

    func closeReviews(_ keys: [String]) {
        guard running, !suspended, !awaitingSnapshot, let refresher, !refresher.isOffline,
            !refresher.privacyHidden, refresher.snapshot.portfolioID == scope
        else { return }
        let snap = refresher.snapshot
        let active = Set(snap.positions.map(\.holding.symbol) + snap.watchlist.map(\.symbol))
        remote.schedule(scope: scope, keys: keys, active: active)
    }

    func stopInspections() {
        tradeTask?.cancel()
        tradeTask = nil
        remote.cancel()
        inspectionTask?.cancel()
        inspectionTask = nil
        inspections = []
        checks = [:]
    }

    private func enqueue(_ signals: [WatchEvent], snapshot: PortfolioSnapshot) {
        let portfolio = snapshot.portfolioID
        var seen = Set(inspections.map(\.symbol))
        for event in signals where inspections.count < 8 && seen.insert(event.symbol).inserted {
            inspections.append(event)
        }
        guard inspectionTask == nil else { return }
        inspectionTask = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.inspectionTask = nil } }
            while !inspections.isEmpty && !Task.isCancelled {
                let event = inspections.removeFirst()
                let key = ResearchBook(scope: portfolio, symbol: event.symbol).id
                do {
                    guard let book = try await portfolios.research(key), !Task.isCancelled,
                        refresher?.snapshot.portfolioID == portfolio, refresher?.privacyHidden == false,
                        let inspection = WatchInspection(
                            event: event, book: book, settings: settings,
                            now: Date(), clock: clock)
                    else { continue }
                    checks[event.id] = L("agent.waiting")
                    let text = try await inspection.review()
                    guard !Task.isCancelled, let saved = try await portfolios.research(key), !Task.isCancelled,
                        saved.stamp == book.stamp
                    else {
                        if !Task.isCancelled { checks[event.id] = nil }
                        continue
                    }
                    checks[event.id] = text
                } catch {
                    if !Task.isCancelled { checks[event.id] = L("agent.fallback") }
                }
                if !Task.isCancelled {
                    let known = Set(events.map(\.id))
                    checks = checks.filter { known.contains($0.key) }
                }
            }
        }
    }

    private func reschedule() {
        guard running else { return }
        let previous = scheduleTask
        previous?.cancel()
        scheduleTask = Task { [weak self] in
            // Serialize edits with in-flight notification writes so a superseded
            // task cannot reinstall a removed slot after the next reconciliation.
            await previous?.value
            while !Task.isCancelled {
                guard let interval = await self?.synchronize() else { return }
                try? await Task.sleep(nanoseconds: UInt64(max(1, min(900, interval)) * 1e9))
            }
        }
    }

    private func synchronize() async -> TimeInterval? {
        let pending = await center.pendingNotificationRequests().filter {
            $0.identifier.hasPrefix(WatchReminder.prefix)
        }
        guard !Task.isCancelled, let refresher else { return nil }
        let now = Date()
        let plan = settings
        let authorized = NotificationService.shared.authorizationStatus == .authorized
        // Wait for the initial permission lookup before touching existing slots.
        if !authorized && NotificationService.shared.authorizationStatus == .notDetermined && plan.enabled {
            return 30
        }
        let slots = authorized ? plan.upcoming(after: now, zone: .current, clock: clock) : []
        let desired = Set(slots.map(\.id))
        let old = Dictionary(pending.map { ($0.identifier, $0.content) }, uniquingKeysWith: { a, _ in a })
        let obsolete = Set(old.keys).subtracting(desired)
        if !obsolete.isEmpty { center.removePendingNotificationRequests(withIdentifiers: Array(obsolete)) }
        var accepted = [WatchReminder]()
        var hadFailure = false
        let generic =
            awaitingSnapshot || suspended || refresher.isOffline || refresher.privacyHidden
            || scope != refresher.snapshot.portfolioID
        for slot in slots {
            guard !Task.isCancelled else { return nil }
            let remaining = slot.date.timeIntervalSinceNow
            guard remaining > 0 else { continue }
            let message = slot.content(
                settings: plan, snapshot: refresher.snapshot,
                privateMode: generic || remaining > 18, now: now, clock: clock, reports: reports)
            let title = "PanBar · " + slot.topic.title
            if let previous = old[slot.id], previous.title == title, previous.body == message,
                (previous.sound != nil) == plan.sound
            {
                accepted.append(slot)
                continue
            }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = message
            if plan.sound { content.sound = .default }
            let request = UNNotificationRequest(identifier: slot.id, content: content, trigger: slot.trigger)
            do {
                try await center.add(request)
                accepted.append(slot)
            } catch { hadFailure = true }
        }
        guard !Task.isCancelled else { return nil }
        failed = hadFailure
        if reminders != accepted { reminders = accepted }
        guard !suspended, plan.profit.enabled || plan.focus.enabled else { return nil }
        guard let next = slots.first else { return 300 }
        let seconds = next.date.timeIntervalSinceNow
        if seconds > 18 { return min(hadFailure ? 60 : 900, seconds - 17) }
        if seconds > 5 { return seconds - 4 }
        return seconds + 1
    }
}

extension WatchReminder {
    var trigger: UNCalendarNotificationTrigger {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let fields = cal.dateComponents(
            [.calendar, .timeZone, .year, .month, .day, .hour, .minute, .second], from: date)
        return UNCalendarNotificationTrigger(dateMatching: fields, repeats: false)
    }
}
