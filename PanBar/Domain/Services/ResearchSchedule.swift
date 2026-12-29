import Foundation

/// The saved plan and the data's origin are different. Changing a switch
/// must never relabel a cached sample while a replacement is still pending.
struct ResearchPlan: Codable, Equatable, Sendable {
    var history: ResearchSource = .yahoo
    var trades = false
    var ratings = false
    var model = LocalModel.system.rawValue
    var focus = AnalysisFocus.highlights
    var frequency: ReviewFrequency?
    var importantOnly: Bool?
}

struct FeedStatus: Codable, Equatable, Sendable {
    var origin: ResearchSource?
    var updated: Date?
    var accepted = 0
    var received = 0
    var tried: ResearchSource?
    var attempted: Date?
    var issue: FeedIssue?
    var consecutiveFailures: Int?
    var requestedDay: String?
}

extension ResearchBook {
    var plan: ResearchPlan {
        get { schedule ?? ResearchPlan() }
        set { schedule = newValue }
    }

    var selectedSources: [ResearchSource] {
        guard automatic else { return [] }
        var feeds = [ResearchSource]()
        if online && plan.history.kind == .bars { feeds.append(plan.history) }
        if plan.trades { feeds.append(.sina) }
        if plan.ratings { feeds.append(.eastmoney) }
        return feeds.filter { $0.supports(symbol) }
    }

    func status(_ kind: ResearchFile) -> FeedStatus {
        if let saved = feeds?[kind.rawValue] { return saved }
        if kind == .bars && (attempted != nil || yahoo) {
            return FeedStatus(
                origin: yahoo ? .yahoo : nil, updated: failed ? nil : attempted,
                accepted: rows.count, received: rows.count, tried: .yahoo,
                attempted: attempted, issue: failed ? .network : nil)
        }
        return FeedStatus()
    }

    var barCaption: String {
        if status(.bars).origin == .tencent { return L("feed.qfq") }
        return yahoo ? L("lab.adjusted") : L("lab.raw")
    }

    func nextAttempt(_ source: ResearchSource, day: String) -> Date? {
        let state = status(source.kind)
        guard state.tried == source, let attempted = state.attempted else { return nil }
        let interval: TimeInterval
        if state.issue == .limited {
            interval = 21_600
        } else if source == .sina, state.issue == .network || state.issue == .noRows || state.issue == .delayed {
            interval = [180, 600, 1800][min(2, max(0, (state.consecutiveFailures ?? 1) - 1))]
        } else if state.issue != nil {
            interval = 1_800
        } else {
            let missing = source.kind == .bars ? rows.last?.day != day : source.kind == .prints && tape?.day != day
            interval = missing ? 1_800 : 21_600
        }
        return attempted.addingTimeInterval(interval)
    }

    func due(_ source: ResearchSource, day: String, now: Date) -> Bool {
        guard let next = nextAttempt(source, day: day), let attempted = status(source.kind).attempted else {
            return true
        }
        if now < attempted { return true }
        let previous = status(source.kind)
        // A check just before close must not suppress the new session.
        if previous.issue != .limited, let tried = previous.requestedDay, tried < day { return true }
        if source.kind == .prints && tape?.day == day && status(.prints).issue == nil { return false }
        return now >= next
    }

    /// Commit each stream independently. Cancellation aborts the whole save.
    func refreshing(
        _ sources: [ResearchSource], now: Date, calendar: ResearchCalendar,
        feed: any ResearchFeed, manual: Bool = false
    ) async throws -> Self {
        var next = self
        guard let day = calendar.last, calendar.market == symbol.market else { return self }
        for source in sources where source.supports(symbol) {
            try Task.checkCancellation()
            if !manual && (!selectedSources.contains(source) || !due(source, day: day, now: now)) { continue }
            var state = status(source.kind)
            if state.requestedDay != day || state.tried != source { state.consecutiveFailures = nil }
            state.requestedDay = day
            state.tried = source
            state.attempted = now
            do {
                let batch = try await feed.fetch(source, symbol: symbol, calendar: calendar)
                try Task.checkCancellation()
                guard batch.value.count > 0 else { throw FeedIssue.noRows }
                switch (source.kind, batch.value) {
                case (.bars, .bars(let prices)):
                    guard prices.last?.day == day else { throw FeedIssue.delayed }
                    // A truncated reply containing only today's bar must not
                    // silently destroy a usable year of history.
                    if prices.count < min(rows.count, 60) { throw FeedIssue.partial }
                    next.rows = prices
                    next.yahoo = source == .yahoo
                    if manual && plan.history != source { next.online = false }
                case (.prints, .prints(let sample)):
                    guard sample.day == day else { throw FeedIssue.delayed }
                    if let old = tape, state.origin == source, old.day == day {
                        guard sample.trades.count >= old.trades.count,
                            (sample.trades.last?.seconds ?? -1) >= (old.trades.last?.seconds ?? 0)
                        else { throw FeedIssue.partial }
                    }
                    // Sina only echoes time of day. Cross-check the requested
                    // date against a fresh, same-day Tencent range when present.
                    if next.status(.bars).origin == .tencent, let bar = next.rows.last, bar.day == day {
                        guard
                            sample.trades.allSatisfy({ trade in
                                let price = NSDecimalNumber(decimal: trade.price).doubleValue
                                return price >= bar.low - 0.005 && price <= bar.high + 0.005
                            })
                        else { throw FeedIssue.delayed }
                    }
                    if let old = tape, state.origin == source, old.day < day {
                        let keep = Set(calendar.days.suffix(21))
                        next.pastSamples = ((pastSamples ?? []) + [old]).filter { keep.contains($0.day) }
                    }
                    next.tape = sample
                case (.reports, .reports(let items)):
                    guard items.allSatisfy({ $0.day <= day }) else { throw FeedIssue.delayed }
                    next.papers = items
                default: throw FeedIssue.format
                }
                state.origin = source
                state.updated = now
                state.accepted = batch.value.count
                state.received = batch.inputCount
                state.issue = nil
                state.consecutiveFailures = nil
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw CancellationError() }
                state.consecutiveFailures = min(10, (state.consecutiveFailures ?? 0) + 1)
                state.issue = (error as? FeedIssue) ?? (error is URLError ? .network : .format)
            }
            if source.kind == .bars {
                next.failed = state.issue != nil
                next.attempted = now
            }
            if next.feeds == nil { next.feeds = [:] }
            next.feeds?[source.kind.rawValue] = state
        }
        return next
    }
}
