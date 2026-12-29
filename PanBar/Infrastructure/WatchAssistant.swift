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
    @Published private(set) var failed = false
    @Published private(set) var reportError = false
    private static let planKey = "watch.daily.v1"
    private static let historyKey = "watch.delivered.v1"
    private let clock: MarketClock
    private let portfolios: PortfolioRepository
    private let defaults: UserDefaults
    private let center = UNUserNotificationCenter.current()
    private var engine: MarketWatch
    private weak var refresher: QuoteRefresher?
    private var scheduleTask: Task<Void, Never>?
    private var reportTask: Task<Void, Never>?
    private var observation: AnyCancellable?
    private var suspended = false
    private var scope: UUID?
    private var running = false

    init(clock: MarketClock, portfolios: PortfolioRepository, defaults: UserDefaults = .standard) {
        self.clock = clock
        self.portfolios = portfolios
        self.defaults = defaults
        let plan = defaults.data(forKey: Self.planKey).flatMap {
            try? JSONDecoder().decode(WatchSettings.self, from: $0)
        }
        settings = plan?.valid == true ? (plan ?? WatchSettings()) : WatchSettings()
        engine =
            defaults.data(forKey: Self.historyKey).flatMap {
                try? JSONDecoder().decode(MarketWatch.self, from: $0)
            } ?? MarketWatch()
    }

    func start(_ refresher: QuoteRefresher) {
        self.refresher = refresher
        running = true
        scope = refresher.snapshot.portfolioID
        observation = NotificationService.shared.$authorizationStatus.removeDuplicates().sink { [weak self] _ in
            Task { @MainActor in self?.reschedule() }
        }
    }

    func stop() {
        running = false
        scheduleTask?.cancel()
        reportTask?.cancel()
        observation = nil
    }

    func save(_ plan: WatchSettings) throws {
        guard plan.valid else { throw StoreError.invalidRecord }
        defaults.set(try JSONEncoder().encode(plan), forKey: Self.planKey)
        settings = plan
        if plan.enabled { NotificationService.shared.requestAuthorizationIfNeeded() }
        reschedule()
    }

    func environmentChanged(sleeping: Bool) {
        suspended = sleeping
        if sleeping || refresher?.privacyHidden == true {
            reportTask?.cancel()
            events = []
            reports = []
        }
        reschedule()
    }

    func portfolioChanged() {
        events = []
        reports = []
        reportTask?.cancel()
        scope = nil
        reschedule()
    }

    func loadReports(for source: QuoteRefresher? = nil) {
        guard !suspended, let refresher = source ?? self.refresher, !refresher.privacyHidden else { return }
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
            } catch { if !Task.isCancelled { self?.reportError = true } }
        }
    }

    func observe(_ snapshot: PortfolioSnapshot) {
        guard running, settings.monitoring, !suspended, let refresher,
            !refresher.privacyHidden, !refresher.isOffline
        else { return }
        let signals = engine.observe(
            snapshot, settings: settings, reports: scope == snapshot.portfolioID ? reports : [],
            now: Date(), clock: clock)
        guard !signals.isEmpty else { return }
        // Keep the per-day deduplication ledger on this Mac and out of exports.
        if let blob = try? JSONEncoder().encode(engine) { defaults.set(blob, forKey: Self.historyKey) }
        events = Array((signals + events).prefix(40))
        guard NotificationService.shared.authorizationStatus == .authorized else { return }
        let top = signals.prefix(3).map(\.title).joined(separator: "  ·  ")
        let body = settings.details ? top : L("watch.generic")
        NotificationService.shared.send(
            identifier: "panbar.monitor.\(UUID().uuidString)",
            title: L("watch.monitor") + " · \(signals.count)", body: body, sound: settings.sound)
    }

    private func reschedule() {
        guard running else { return }
        scheduleTask?.cancel()
        scheduleTask = Task { [weak self] in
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
            suspended || refresher.isOffline || refresher.privacyHidden || scope != refresher.snapshot.portfolioID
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
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(secondsFromGMT: 0)!
            let parts = cal.dateComponents(
                [.calendar, .timeZone, .year, .month, .day, .hour, .minute, .second], from: slot.date)
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            let request = UNNotificationRequest(identifier: slot.id, content: content, trigger: trigger)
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
