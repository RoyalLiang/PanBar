import Foundation

enum AgentStyle: String, Codable, CaseIterable, Sendable {
    case trend, defense, flow
    var title: String {
        switch self {
        case .trend: return L("auto.trend")
        case .defense: return L("auto.defense")
        case .flow: return L("auto.flow")
        }
    }
}

enum AgentCycle: String, Codable, CaseIterable, Sendable {
    case live, daily, weekly
    var title: String {
        switch self {
        case .live: return L("watch.live")
        case .daily: return L("watch.day")
        case .weekly: return L("watch.week")
        }
    }
}

struct AgentOptions: Codable, Equatable, Sendable {
    var live = false
    var daily = true
    var weekly = true
    var style = AgentStyle.trend
    var tolerance = 8
    var limit = 10
    var portfolio: Bool?
    var valid: Bool {
        (live || daily || weekly || portfolio == true) && (1...100).contains(limit) && (1...30).contains(tolerance)
    }

    func allows(_ cycle: AgentCycle) -> Bool {
        switch cycle {
        case .live: return live
        case .daily: return daily
        case .weekly: return weekly
        }
    }
}

/// The two UUIDs refer to a Keychain entry and its exact revision. There is no
/// endpoint, key, model name or free-form prompt in local preferences.
struct AgentGrant: Codable, Equatable, Sendable {
    let scope: UUID?
    let symbols: Set<SymbolID>
    let options: AgentOptions
    let profileID: UUID
    let revision: UUID
    var valid: Bool {
        options.valid && !symbols.isEmpty && symbols.allSatisfy(\.isValid)
            && (options.portfolio != true
                || Dictionary(grouping: symbols, by: { $0.market }).values.contains(where: { $0.count >= 2 }))
    }

    init(scope: UUID?, symbols: Set<SymbolID>, options: AgentOptions, profile: RemoteProfile) {
        self.scope = scope
        self.symbols = symbols
        self.options = options
        profileID = profile.id
        revision = profile.authorizationID
    }

    func matches(_ profile: RemoteProfile) -> Bool {
        profile.id == profileID && profile.authorizationID == revision
    }
}

struct AgentContext: Sendable {
    let cycle: AgentCycle
    let style: AgentStyle
    let tolerance: Int
    var basket = false

    func instructions(chinese: Bool) -> String {
        let purpose: String
        switch cycle {
        case .live:
            purpose =
                chinese
                ? "首条引用 F1 盘中异动。盘中变化尚未收盘确认。未标注盘中的指标来自前一收盘日。"
                : "Cite F1 first. Intraday observations are unconfirmed. Non-intraday facts are from the previous close."
        case .daily:
            purpose =
                chinese
                ? "复核日线形态及可能使信号失效的证据。"
                : "Review the daily setup and look for evidence against it."
        case .weekly:
            purpose =
                chinese
                ? "复核已结束交易周，注意日周线分歧。"
                : "Review a completed trading week and disagreements between time frames."
        }
        let lens: String
        switch style {
        case .trend: lens = chinese ? "关注突破、跌破、均线及放量确认。" : "Consider range breaks, trend and volume."
        case .defense: lens = chinese ? "关注回撤、波动和下行风险。" : "Emphasize drawdown, volatility and downside risk."
        case .flow: lens = chinese ? "关注成交样本、量价背离和评级分歧。" : "Focus on trade samples, divergence and rating conflicts."
        }
        let risk =
            chinese
            ? "回撤关注线 \(tolerance)%。出现回撤越线、量价背离或日周线冲突时，优先选取对应事实进行核对。不得将盘中触发视为已确认的买卖点。"
            : "Drawdown watch level \(tolerance)%. Prioritize checks for threshold breaches, price-volume divergence or conflicting time frames. Intraday triggers are unconfirmed."
        let group =
            chinese
            ? "比较本组同市场同日收盘统计，优先识别集体风险和分歧，不推断权重或方向。"
            : "Compare the group at one market close. Prefer systemic risks and disagreement. Do not infer weights or direction."
        return [basket ? group : purpose, lens, risk].joined(separator: " ")
    }
}

/// All absolute price levels are calculated locally from completed bars before
/// the bar being evaluated. A live alert uses the previous 20 completed days.
struct AgentRange: Codable, Equatable, Sendable {
    let high, low: Double
    let count: Int
    let adjusted: Bool
    let distances: ResearchSignal?
    var criteria: CandleCriteria?

    init?(book: ResearchBook, calendar: ResearchCalendar, card: ResearchCard, cycle: AgentCycle) {
        let series = ResearchSeries(rows: book.rows, calendar: calendar, through: card.day)
        let weekly = cycle == .weekly
        let n = weekly ? CandleCriteria.weeklyPeriods : CandleCriteria.dailyPeriods
        let exclude = cycle == .live ? 0 : 1
        let stats = weekly ? series.weeklyStats : series.dailyStats
        guard stats.count >= n + exclude else { return nil }
        let slots = weekly ? series.weekly : series.daily
        let rows = slots.dropLast(exclude).suffix(n).compactMap(\.bar)
        guard rows.count == n, let ceiling = rows.map(\.high).max(), let floor = rows.map(\.low).min() else {
            return nil
        }
        if cycle != .live, let current = slots.last?.bar {
            distances = .channel(n, current.close / ceiling - 1, current.close / floor - 1)
            criteria = CandleCriteria(
                rows: rows + [current], weekly: weekly, comparableVolume: weekly || stats.relativeVolume != nil)
        } else {
            distances = nil
        }
        high = ceiling
        low = floor
        count = n
        adjusted = card.adjusted
    }
}

/// Retest a previous setup only against closes known when this report was prepared.
/// Neither the original level nor the subsequent outcome enters a model prompt.
struct AgentRetest: Codable, Equatable, Sendable {
    let day: String
    let side: CandleSetup.Side
    let level: Double
    let periods: Int
    let invalidated: String?

    init?(book: ResearchBook, calendar: ResearchCalendar, through card: ResearchCard) {
        let weekly = card.cadence == .weekly
        let series = ResearchSeries(rows: book.rows, calendar: calendar, through: card.day)
        let slots = weekly ? series.weekly : series.daily
        guard slots.last?.day == card.day else { return nil }
        let recent = slots.dropLast().suffix(5)
        for slot in recent.reversed() {
            guard let prior = book.cards.first(where: { $0.day == slot.day && $0.cadence == card.cadence }),
                prior.verified, prior.complete, prior.adjusted == card.adjusted,
                prior.priceSource == card.priceSource
            else { return nil }
            guard
                let setup = prior.signals.compactMap({ signal -> CandleSetup? in
                    if case .setup(let setup) = signal { return setup }
                    return nil
                }).first
            else { continue }
            let cycle: AgentCycle = weekly ? .weekly : .daily
            guard let range = AgentRange(book: book, calendar: calendar, card: prior, cycle: cycle) else {
                return nil
            }
            let after = slots.filter { $0.day > slot.day }
            guard after.allSatisfy({ $0.bar != nil && !calendar.uncertain.contains($0.day) }) else { return nil }
            let boundary = setup.side == .entry ? range.high : range.low
            day = prior.day
            side = setup.side
            level = boundary
            periods = after.count
            invalidated =
                after.compactMap(\.bar).first {
                    setup.side == .entry ? $0.close <= boundary : $0.close >= boundary
                }?.day
            return
        }
        return nil
    }

    var detail: String {
        let signal = side == .entry ? L("watch.entry") : L("watch.exit")
        let result = invalidated.map { L("auto.failedLevel") + " " + $0 } ?? L("auto.heldLevel")
        return "\(day) · \(signal) · \(String(format: "%.3f", level)) · \(L("auto.periods")) \(periods) · \(result)"
    }
}

struct AgentReport: Codable, Equatable, Identifiable, Sendable {
    struct Selection: Codable, Equatable, Sendable {
        let signal: ResearchSignal
        let check: Bool
        var note: String { check ? signal.check : signal.explanation }
    }
    let id: String
    let symbol: SymbolID
    let cycle: AgentCycle
    let day: String
    let generated: Date
    let style: AgentStyle
    let threshold: Int
    let drawdown: Double?
    var breached: Bool { (drawdown ?? 0) <= -Double(threshold) / 100 }
    var riskSummary: String? {
        guard let drawdown else { return nil }
        let window = cycle == .live ? L("auto.sessionRisk") : L("auto.closeRisk")
        return window + " " + ResearchSignal.pct(drawdown) + " · " + L("auto.tolerance") + " " + String(threshold)
            + "%"
    }
    let range: AgentRange?
    let setup: CandleSetup?
    let retest: AgentRetest?
    let counterpoint: ResearchSignal?
    let sections: [Selection]
    let remote: Bool
    let revision: Int

    var summary: String {
        if cycle == .live { return sections.first?.signal.detail ?? L("auto.intraday") }
        guard let setup else { return range == nil ? L("auto.gap") : L("auto.neutral") }
        return setup.detail
    }

    var validation: String {
        if cycle == .live { return L("watch.liveWhy") }
        guard range != nil else { return L("auto.needBars") }
        guard let setup else { return L("auto.criteria") }
        return setup.side == .entry ? L("auto.invalidateEntry") : L("auto.invalidateExit")
    }

    // Keep the position weight and portfolio scenario on this Mac.
    func impact(_ snapshot: PortfolioSnapshot) -> String? {
        guard snapshot.hasCompleteValuation, !snapshot.hasEstimate, snapshot.totalAssets > 0 else { return nil }
        let held = snapshot.positions.filter { $0.holding.symbol == symbol }
        guard !held.isEmpty, held.allSatisfy({ $0.baseMarketValue != nil }) else { return nil }
        let value = held.compactMap(\.baseMarketValue).reduce(Decimal.zero, +)
        let weight = NSDecimalNumber(decimal: value / snapshot.totalAssets).doubleValue
        guard weight > 0 && weight <= 1 else { return nil }
        return L("lab.weight") + " " + ResearchSignal.pct(weight) + " · "
            + L("auto.stress") + " −\(threshold)% → " + ResearchSignal.pct(-weight * Double(threshold) / 100)
    }
}

struct AgentWork: Sendable {
    let request: InsightRequest
    let context: AgentContext
    let card: ResearchCard?
    let symbol: SymbolID
    let event: WatchEvent?
    let signals: [ResearchSignal]
    let range: AgentRange?
    let retest: AgentRetest?
    let key: String

    // Build the trading calendar and rolling statistics off the main actor.
    static func prepare(
        grant: AgentGrant, book: ResearchBook, cycle: AgentCycle, event: WatchEvent?,
        now: Date, clock: MarketClock
    ) async -> AgentWork? {
        guard !Task.isCancelled else { return nil }
        return AgentWork(grant: grant, book: book, cycle: cycle, event: event, now: now, clock: clock)
    }

    init?(
        grant: AgentGrant, book: ResearchBook, cycle: AgentCycle, event: WatchEvent? = nil,
        now: Date, clock: MarketClock, chinese: Bool = Locale.preferredLanguages.first?.hasPrefix("zh") == true
    ) {
        guard grant.valid, book.automatic, grant.scope == book.scope, grant.symbols.contains(book.symbol),
            grant.options.allows(cycle), (cycle == .live) == (event != nil)
        else { return nil }
        let market = book.symbol.market
        let grid = ResearchCalendar(market: market, now: now, clock: clock)
        let cadence: ResearchCard.Cadence = cycle == .weekly ? .weekly : .daily
        guard cycle == .live || (book.plan.frequency ?? .both).includes(cadence) else { return nil }
        let expected =
            cycle == .weekly
            ? grid.weeks.last(where: { ($0.days.last ?? "") <= (grid.last ?? "") })?.days.last : grid.last
        var latest = book.cards.first { $0.cadence == cadence }
        if let card = latest,
            !card.complete || !card.verified || grid.uncertain.contains(card.day) || card.day != expected
        {
            latest = nil
        }
        if let event {
            guard event.symbol == book.symbol, event.isCurrent(at: now, clock: clock)
            else { return nil }
            if latest?.day != MarketClock.dateString(clock.referenceClose(market, at: now), tz: market.timeZone) {
                latest = nil
            }
            // Without a verified prior close, only same-session telemetry is eligible.
            if latest == nil && (event.sessionChange == nil || event.fromHigh == nil) { return nil }
        } else if latest == nil {
            return nil
        }

        var selected = latest?.signals.filter { $0.topic != .exposure } ?? []
        let priceRange = latest.flatMap { AgentRange(book: book, calendar: grid, card: $0, cycle: cycle) }
        if let distances = priceRange?.distances { selected.append(distances) }
        if let event {
            selected.insert(.intraday(event.kind, event.value), at: 0)
            if let move = event.sessionChange, let drop = event.fromHigh {
                selected.insert(.liveRange(move, drop), at: 1)
            }
        }
        guard !selected.isEmpty else { return nil }
        let options = grant.options
        let lens = AgentContext(cycle: cycle, style: options.style, tolerance: options.tolerance)
        let evidence = ResearchEvidence(
            symbol: book.symbol, day: latest?.day ?? "", signals: Array(selected.prefix(24)))
        let base = InsightRequest(research: evidence, chinese: chinese, at: now)
        let focus: AnalysisFocus = cycle == .live ? .verify : (options.style == .defense ? .risk : .highlights)
        request = base.selecting(Set(base.facts.map(\.id)), focus: focus).forAgent(lens)
        range = priceRange
        retest = event == nil ? latest.flatMap { AgentRetest(book: book, calendar: grid, through: $0) } : nil
        context = lens
        card = latest
        self.event = event
        symbol = book.symbol
        signals = evidence.signals
        // Rebuilding a card after a data correction permits one fresh analysis.
        if let event {
            key = event.id
        } else if let latest {
            key = Self.closeKey(book.symbol, latest)
        } else {
            return nil
        }
    }

    static func closeKey(_ symbol: SymbolID, _ card: ResearchCard) -> String {
        "\(symbol.storageKey).\(card.id).\(card.revision)"
    }

    func report(_ response: [InsightFinding]?, at now: Date) throws -> AgentReport {
        var picks = [AgentReport.Selection]()
        if let response {
            guard (1...3).contains(response.count), event == nil || response.first?.id == "F1" else {
                throw AnalysisFailure.invalidOutput
            }
            var used = Set<String>()
            for result in response {
                guard used.insert(result.id).inserted, let i = request.facts.firstIndex(of: result.fact),
                    let signal = signals[safe: i],
                    result.explanation == signal.check
                        || (request.focus != .verify && result.explanation == signal.explanation)
                else { throw AnalysisFailure.invalidOutput }
                picks.append(.init(signal: signal, check: result.explanation == signal.check))
            }
        } else {
            let ranked = signals.enumerated().sorted {
                let a = score($0.element)
                let b = score($1.element)
                return a == b ? $0.offset < $1.offset : a > b
            }
            picks = ranked.prefix(3).map { .init(signal: $0.element, check: context.cycle == .live) }
        }
        let setup = signals.compactMap { signal -> CandleSetup? in
            if case .setup(let point) = signal { return point }
            return nil
        }.first
        let conflicts = signals.first { signal in
            switch signal {
            case .divergence, .mismatch: return true
            case .reports(_, let pos, let neg, _, _): return pos > 0 && neg > 0
            default: return false
            }
        }
        let drawdown = signals.compactMap { signal -> Double? in
            switch signal {
            case .liveRange(_, let drop), .intraday(.pullback, let drop): return drop
            case .windowRisk(let drop, _) where event == nil: return drop
            default: return nil
            }
        }.first
        return AgentReport(
            id: key, symbol: symbol, cycle: context.cycle, day: card?.day ?? "", generated: now,
            style: context.style, threshold: context.tolerance, drawdown: drawdown, range: range,
            setup: event == nil ? setup : nil, retest: retest, counterpoint: conflicts, sections: picks,
            remote: response != nil, revision: card?.revision ?? 0)
    }

    private func score(_ signal: ResearchSignal) -> Int {
        switch signal {
        case .intraday: return 1000
        case .windowRisk where context.style == .defense: return 200
        case .setup where context.style == .trend: return 200
        default:
            let favored = context.style == .flow && (signal.topic == .volume || signal.topic == .consensus)
            return signal.priority + (favored ? 100 : 0)
        }
    }
}

extension WatchEvent {
    func isCurrent(at now: Date, clock: MarketClock) -> Bool {
        let market = symbol.market
        return (-5...60).contains(now.timeIntervalSince(at))
            && clock.status(market, at: now) == .open && clock.status(market, at: at) == .open
            && MarketClock.dateString(at, tz: market.timeZone) == MarketClock.dateString(now, tz: market.timeZone)
    }
}
