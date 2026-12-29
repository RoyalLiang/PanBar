import Foundation
import Combine
import AppKit
import UserNotifications

/// 全局行情刷新泵。根据当前可见性 / 系统休眠 / 市场状态切换不同刷新频率。
@MainActor
final class QuoteRefresher: ObservableObject {
    enum Pace {
        case popoverOpen   // 3s,用户正盯着,固定快
        case tickerOnly    // 用户配置的间隔(默认 5s)
        case sleeping      // 暂停(全市场休市 / 系统休眠 / 离线 都走这条)
    }

    /// 用户在设置里改了「行情刷新间隔」时,更新这个值;runLoop 下次循环生效。
    @Published var tickerInterval: TimeInterval = 5
    /// 是否在全市场休市时完全暂停自动刷新。用户开关,默认 true。
    @Published var pauseWhenClosed: Bool = true

    private func interval(for pace: Pace) -> TimeInterval {
        switch pace {
        case .popoverOpen: return min(tickerInterval, 3)  // popover 开着至少 3s,不能更慢
        case .tickerOnly:  return tickerInterval
        case .sleeping:    return .infinity
        }
    }

    @Published private(set) var snapshot: PortfolioSnapshot = .empty
    @Published private(set) var quotes: [SymbolID: Quote] = [:]
    @Published private(set) var indexQuotes: [IndexQuote] = []
    @Published private(set) var lastError: String?
    @Published private(set) var lastUpdated: Date?
    /// true 表示一次网络刷新正在进行中,UI 可以显示 spinner。
    @Published private(set) var isRefreshing: Bool = false
    /// 本轮是否全部沿用上一轮或磁盘上的行情。
    @Published private(set) var snapshotIsFromCache: Bool = false

    private let service: PortfolioService
    private let indexService: IndexService
    private let clock: MarketClock
    private let quoteCacheRepo: QuoteCacheRepository?
    private let fxCacheRepo: FXCacheRepository?
    private let portfolios: PortfolioRepository
    @Published private(set) var isRefreshingIndices = false
    @Published private(set) var indexLastUpdated: Date?
    @Published private(set) var privacyHidden = false
    @Published private(set) var openMarkets: Set<Market> = []
    var allClosed: Bool { openMarkets.isEmpty }
    @Published private(set) var storageError: String?
    @Published private(set) var ruleStatuses: [UUID: RuleStatus] = [:]
    @Published private(set) var activityRevision = 0
    private var recorder = ActivityRecorder()
    @Published private(set) var performanceRevision = 0
    @Published private(set) var riskBook: RiskBook?
    @Published private(set) var riskEvaluation: RiskEvaluation?
    private var riskCloses: [SessionReturn] = []
    private var riskHistoryRevision = -1
    private var riskDay: String?
    private var lastChecks: [String: [DayAttribution.Gap]] = [:]
    lazy var watchAssistant = WatchAssistant(clock: clock, portfolios: portfolios)
    private var reviewTask: Task<Void, Never>?
    @Published private(set) var reviewRevision = 0
    @Published private(set) var reviewProgress: String?
    @Published private(set) var lastReviewCheck: Date?
    @Published private(set) var reviewErrors = 0
    private var reviewGeneration = 0

    // The market polling loop is allowed to sleep after the close. Keep
    // a separate check for delayed bars, revisions and launch/wake catch-up.
    // A manual poll must not cancel an already charged remote analysis or a live inspection.
    func checkDueReviews() {
        guard reviewProgress == nil else { return }
        startReviewLoop(invalidatePlans: false)
    }

    func reviewScheduleChanged() {
        startReviewLoop(invalidatePlans: true)
    }

    private func startReviewLoop(invalidatePlans: Bool) {
        reviewTask?.cancel()
        reviewGeneration &+= 1
        reviewProgress = nil
        guard task != nil, !privacyHidden, !sleeping else { return }
        if invalidatePlans { watchAssistant.stopInspections() }
        watchAssistant.loadReports()
        reviewTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                await self?.runReviews()
                try? await Task.sleep(nanoseconds: 179_000_000_000)
            }
        }
    }

    private func runReviews() async {
        let generation = reviewGeneration
        let runner = ResearchRunner(repository: portfolios, clock: clock)
        reviewProgress = L("loading")
        defer { if generation == reviewGeneration { reviewProgress = nil } }
        var errors = 0
        var notify = false
        var reviewed = [String]()
        do {
            let keys = try await portfolios.researchKeys(automaticOnly: true)
            for (offset, key) in keys.enumerated() {
                guard !Task.isCancelled, !privacyHidden, !sleeping else { return }
                do {
                    reviewProgress = "\(offset + 1) / \(keys.count)"
                    let flag = try await runner.run(key, now: Date(), online: !offline,
                                                    allowNotification: NotificationService.shared.authorizationStatus == .authorized)
                    notify = notify || flag
                    reviewed.append(key)
                } catch StoreError.changed { continue }
                catch is CancellationError { return }
                catch { errors += 1; storageError = error.localizedDescription }
            }
            guard !Task.isCancelled, !privacyHidden, !sleeping else { return }
            watchAssistant.loadReports()
            watchAssistant.closeReviews(reviewed)
            lastReviewCheck = Date()
            reviewErrors = errors
            if !keys.isEmpty { reviewRevision &+= 1 }
            if notify, NotificationService.shared.authorizationStatus == .authorized {
                NotificationService.shared.send(identifier: "panbar.research", title: "PanBar",
                                                body: L("lab.ready"), sound: false)
            }
        } catch { if !Task.isCancelled { storageError = error.localizedDescription } }
    }

    func historyChanged() {
        reviewScheduleChanged()
        performanceRevision &+= 1
        riskEvaluation = nil
        refreshNow()
    }

    func riskPolicyChanged(_ book: RiskBook) {
        riskBook = book
        riskEvaluation = nil
        riskHistoryRevision = -1
        refreshNow()
    }
    private var lastSessions: [String: SessionReturn] = [:]
    private var lastPersisted: [SymbolID: Quote] = [:]
    private var revision = 0
    private var refreshPending = false
    private var valuationPending = false
    @Published private(set) var lastRecord: DailyValue?
    private static let indexCacheKey = "index_cache_v1"
    private let alertEngine: AlertEngine?
    private var task: Task<Void, Never>?
    private var indexTask: Task<Void, Never>?
    private var pace: Pace = .tickerOnly
    private var lastIndexPoll: TimeInterval = -.infinity
    private var lastPoll: TimeInterval = -.infinity
    private var popoverOpen = false
    private var sleeping = false
    @Published private var offline = false
    private var observers: [NSObjectProtocol] = []

    init(
        service: PortfolioService,
        indexService: IndexService,
        clock: MarketClock,
        quoteCacheRepo: QuoteCacheRepository? = nil,
        fxCacheRepo: FXCacheRepository? = nil,
        portfolios: PortfolioRepository,
        alertEngine: AlertEngine? = nil
    ) {
        self.service = service
        self.indexService = indexService
        self.clock = clock
        self.quoteCacheRepo = quoteCacheRepo
        self.fxCacheRepo = fxCacheRepo
        self.portfolios = portfolios
        self.alertEngine = alertEngine
        if let data = UserDefaults.standard.data(forKey: Self.indexCacheKey),
           let disk = try? JSONDecoder().decode([IndexQuote].self, from: data) {
            indexQuotes = IndexQuote.merge([], cached: disk)
        }
        do {
            let now = Date()
            let input = try portfolios.loadPortfolio().currentSession(at: now, clock: clock)
            let cache = quoteCacheRepo?.loadAll() ?? [:]
            lastPersisted = cache
            snapshot = PortfolioService.assemble(input, updates: [:], cached: cache,
                converter: CurrencyConverter(fromCache: fxCacheRepo?.loadAll() ?? [:]), now: now, clock: clock)
            quotes = snapshot.allQuotes
            snapshotIsFromCache = !quotes.isEmpty
        } catch {
            storageError = error.localizedDescription
        }
        observeSystem()
        recomputePace()
    }

    func setPrivacy(_ value: Bool) {
        privacyHidden = value
        if task != nil { watchAssistant.environmentChanged(sleeping: sleeping) }
        reviewScheduleChanged()
    }

    func setOffline(_ value: Bool) {
        offline = value
        if task != nil { watchAssistant.environmentChanged(sleeping: sleeping) }
        reviewScheduleChanged()
        recomputePace()
        if value {
            indexQuotes = IndexQuote.merge([], cached: indexQuotes)
            portfolioDidChange()
        } else { refreshNow() }
    }

    func resetAfterRestore() {
        watchAssistant.remote.reset()
        reviewScheduleChanged()
        reviewRevision &+= 1
        quotes = [:]
        snapshot = .empty
        lastUpdated = nil
        lastRecord = nil
        lastPersisted = [:]
        snapshotIsFromCache = false
        lastError = nil
        alertEngine?.reset()
        recorder = ActivityRecorder()
        lastChecks = [:]
        lastSessions = [:]
        performanceRevision &+= 1
        activityRevision &+= 1
        ruleStatuses = [:]
        portfolioDidChange()
        refreshIndices()
    }

    /// Show changes from local storage immediately, even during a slow request.
    /// An obsolete response must not reselect a previous account or fire its alerts.
    func portfolioDidChange() {
        if task != nil { watchAssistant.portfolioChanged() }
        riskBook = nil
        riskEvaluation = nil
        riskHistoryRevision = -1
        revision &+= 1
        let version = revision
        Task {
            do {
                let preview = try await service.localSnapshot(cached: quotes, openMarkets: openMarkets)
                guard version == revision else { return }
                publish(preview)
                await tick()
            } catch {
                if version == revision { storageError = error.localizedDescription }
            }
        }
    }

    private func publish(_ snap: PortfolioSnapshot) {
        snapshot = snap
        if task != nil { watchAssistant.snapshotReady(snap) }
        quotes = snap.allQuotes
        snapshotIsFromCache = snap.freshSymbols.isEmpty && !snap.cachedSymbols.isEmpty
        storageError = nil
    }

    func revalue() {
        Task { await tick(fetch: false) }
    }

    var isOffline: Bool { offline }

    deinit {
        for o in observers { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        indexTask?.cancel()
        task?.cancel()
    }

    func start() {
        guard task == nil else { return }
        watchAssistant.start(self)
        task = Task { [weak self] in
            await self?.runLoop()
        }
        reviewScheduleChanged()
        indexTask = Task { [weak self] in
            await self?.runIndexLoop()
        }
    }

    func stop() {
        watchAssistant.stop()
        reviewTask?.cancel()
        task?.cancel()
        task = nil
        indexTask?.cancel()
        indexTask = nil
    }

    /// 触发立即刷新一次(不影响调度)。
    func refreshNow() {
        Task { await tick() }
        refreshIndices()
    }

    func refreshIndices() {
        Task { await tickIndices() }
    }

    func setPopoverOpen(_ open: Bool) {
        popoverOpen = open
        recomputePace()
        if open && pace != .sleeping && !isRefreshing && ProcessInfo.processInfo.systemUptime - lastPoll >= interval(for: pace) {
            Task { await tick() }
        }
    }

    private func observeSystem() {
        let nc = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.sleeping = true
                self?.watchAssistant.environmentChanged(sleeping: true)
                self?.reviewScheduleChanged()
                self?.recomputePace()
            }
        })
        observers.append(nc.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.sleeping = false
                self?.watchAssistant.environmentChanged(sleeping: false)
                self?.reviewScheduleChanged()
                self?.refreshNow()
                self?.recomputePace()
            }
        })
    }

    private func recomputePace() {
        let markets = Set(Market.allCases.filter { clock.status($0) == .open })
        if task != nil { watchAssistant.updateActivity(open:markets) }
        if markets != openMarkets {
            let justClosed = !openMarkets.subtracting(markets).isEmpty
            if !markets.subtracting(openMarkets).isEmpty { lastPoll = -.infinity }
            openMarkets = markets
            // Fetch a final sample even if all markets now pause polling.
            if justClosed && !sleeping && !offline { refreshNow() }
        }
        let next: Pace
        if sleeping || offline {
            next = .sleeping
        } else if allClosed && pauseWhenClosed {
            // 全市场休市 + 开关开着:完全暂停自动刷新,用户可点底部刷新按钮手动拉
            next = .sleeping
        } else if popoverOpen {
            next = .popoverOpen
        } else {
            next = .tickerOnly
        }
        pace = next
    }

    private func runLoop() async {
        await tick()
        while !Task.isCancelled {
            recomputePace()
            // Measure from request start. Never add network latency to every
            // interval or queue missed ticks after a slow request.
            let remaining = pace == .sleeping ? 5 : interval(for: pace) - (ProcessInfo.processInfo.systemUptime - lastPoll)
            if pace != .sleeping && remaining <= 0 && !isRefreshing {
                await tick(periodic: true)
                try? await Task.sleep(nanoseconds: 200_000_000)
            } else {
                let wait = min(pace == .sleeping ? 5 : 1, max(0.25, remaining))
                try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
            }
        }
    }

    /// Only accelerate the index poll while A shares are open and visible.
    private func runIndexLoop() async {
        await tickIndices()
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if Task.isCancelled { break }
            if sleeping || offline || (allClosed && pauseWhenClosed) { continue }
            let interval: TimeInterval = popoverOpen && openMarkets.contains(.a) ? 5 : 15
            if ProcessInfo.processInfo.systemUptime - lastIndexPoll >= interval { await tickIndices() }
        }
    }

    private func tickIndices() async {
        guard !isRefreshingIndices, !offline, !sleeping else { return }
        isRefreshingIndices = true
        defer { isRefreshingIndices = false }
        lastIndexPoll = ProcessInfo.processInfo.systemUptime
        let result = (try? await indexService.fetchAll(mainlandOpen: openMarkets.contains(.a))) ?? []
        guard !Task.isCancelled, !offline, !sleeping else { return }
        indexQuotes = IndexQuote.merge(result, cached: indexQuotes)
        if !result.isEmpty {
            indexLastUpdated = Date()
            if let data = try? JSONEncoder().encode(indexQuotes) {
                UserDefaults.standard.set(data, forKey: Self.indexCacheKey)
                do { try await recordSessions(snapshot) }
                catch { storageError = error.localizedDescription }
            }
        }
    }

    private func recordSessions(_ snap: PortfolioSnapshot) async throws {
        let records = SessionReturn.observations(snap, indices: indexQuotes, clock: clock)
            .filter { lastSessions[$0.id] != $0 }
        let checks = CloseCheck.observations(snap, clock: clock)
            .filter { lastChecks[$0.id] != $0.reasons }
        guard !records.isEmpty || !checks.isEmpty else { return }
        let version = revision
        try await portfolios.recordSessions(records, checks: checks)
        guard version == revision else { return }
        if lastSessions.count > 60 { lastSessions.removeAll() }
        if lastChecks.count > 60 { lastChecks.removeAll() }
        for check in checks { lastChecks[check.id] = check.reasons }
        for item in records { lastSessions[item.id] = item }
        performanceRevision &+= 1
    }

    /// Reload historical inputs only on a new close, edit, market day or scope.
    /// Persist the transition before notifying so a restart cannot send it twice.
    private func evaluateRisk(_ snap: PortfolioSnapshot, version: Int) async throws {
        let scope = snap.portfolioID
        if riskBook == nil || riskBook?.scope != scope {
            riskBook = try portfolios.riskBook(scope: scope)
            riskHistoryRevision = -1
        }
        guard let previous = riskBook, !previous.policy.enabled.isEmpty else { return }
        let policy = previous.policy
        if policy.enabled.contains(.drawdown) {
            let day = MarketClock.dateString(snap.asOf, tz: policy.market.timeZone)
            let stamp = performanceRevision
            if riskHistoryRevision != stamp || day != riskDay {
                let closes = try await portfolios.recentSessions(scope: scope, markets: [policy.market],
                                                                through: snap.asOf, limit: policy.length)
                guard revision == version, !refreshPending, !Task.isCancelled,
                      riskBook == previous, performanceRevision == stamp else { return }
                riskCloses = closes
                riskDay = day
                riskHistoryRevision = stamp
            }
        }
        var next = previous
        let result = next.evaluate(snap, sessions: riskCloses, clock: clock)
        if !result.changes.isEmpty {
            do { try portfolios.persistRisk(next, replacing: previous) }
            catch { riskBook = nil; riskEvaluation = nil; throw error }
            riskBook = next
            alertEngine?.deliverRisk(result.changes, portfolio: snap.portfolioName ?? L("portfolio.all"))
        }
        if riskEvaluation != result { riskEvaluation = result }
    }

    /// Coalesce refreshes while preserving edits made during an in-flight request.
    private func tick(fetch: Bool = true, periodic: Bool = false) async {
        guard !isRefreshing else {
            if periodic { return }
            if fetch { refreshPending = true } else { valuationPending = true }
            return
        }
        isRefreshing = true
        defer {
            isRefreshing = false
            if refreshPending || valuationPending {
                let needsFetch = refreshPending
                refreshPending = false
                valuationPending = false
                Task { await tick(fetch: needsFetch) }
            }
        }

        do {
            let version = revision
            let network = fetch && !offline && !sleeping
            if network { lastPoll = ProcessInfo.processInfo.systemUptime }
            let snap = try await service.computeSnapshot(
                cached: quotes, fetch: network, openMarkets: openMarkets,
                retainingFresh: (!fetch || periodic) ? snapshot.freshSymbols : [], reuseCloses: periodic)
            guard !Task.isCancelled, !refreshPending, version == revision else { return }
            publish(snap)
            if network {
                watchAssistant.observe(snap)
                let downloaded = snap.downloadedQuotes
                let fired = try alertEngine?.evaluate(quotes: downloaded, snapshot: snap) ?? []
                ruleStatuses = alertEngine?.statuses ?? [:]
                var next = recorder
                let events = next.observe(snap, clock: clock)
                if !events.isEmpty {
                    try await portfolios.saveActivity(events)
                    guard revision == version else { return }
                }
                recorder = next
                try await recordSessions(snap)
                guard revision == version else { return }
                if !events.isEmpty || !fired.isEmpty { activityRevision &+= 1 }
                if !downloaded.isEmpty {
                    lastUpdated = Date()
                    lastError = nil
                    let changed = downloaded.filter { lastPersisted[$0.key] != $0.value }
                    if !changed.isEmpty {
                        try await quoteCacheRepo?.upsertMany(changed)
                        guard revision == version else { return }
                        lastPersisted.merge(changed) { _, new in new }
                    }
                } else if snap.retainedCloses.isEmpty || snap.isPartial {
                    lastUpdated = nil
                    lastError = snap.isPartial ? L("footer.quoteFailed") : nil
                }
            }
            if !refreshPending, !Task.isCancelled, version == revision {
                try await evaluateRisk(snap, version: version)
            }
            if !refreshPending, version == revision, let value = DailyValue(snap), value != lastRecord {
                try await portfolios.record(value)
                lastRecord = value
            }
        } catch is CancellationError {
            return
        } catch {
            storageError = error.localizedDescription
            Log.db.error("Could not load or persist portfolio")
        }
    }
}
