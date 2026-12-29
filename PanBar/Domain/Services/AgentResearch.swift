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
    var valid: Bool { (live || daily || weekly) && (1...100).contains(limit) && (1...30).contains(tolerance) }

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
    var valid: Bool { options.valid && !symbols.isEmpty && symbols.allSatisfy(\.isValid) }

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

    func instructions(chinese: Bool) -> String {
        let purpose: String
        switch cycle {
        case .live:
            purpose =
                chinese
                ? "首条引用 F1 盘中异动，其余为此前收盘证据。盘中变化尚未收盘确认。"
                : "Cite F1 first. It is an unconfirmed intraday move. Other observations are from the prior close."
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
            ? "回撤关注线 \(tolerance)%。尽量提供一条反向证据或核对项。"
            : "Drawdown watch level \(tolerance)%. Include a counterpoint or a check when possible."
        return [purpose, lens, risk].joined(separator: " ")
    }
}

/// All absolute price levels are calculated locally from completed bars before
/// the bar being evaluated. A live alert uses the previous 20 completed days.
struct AgentRange: Codable, Equatable, Sendable {
    let high, low: Double
    let count: Int
    let adjusted: Bool

    init?(book: ResearchBook, calendar: ResearchCalendar, card: ResearchCard, cycle: AgentCycle) {
        let series = ResearchSeries(rows: book.rows, calendar: calendar, through: card.day)
        let weekly = cycle == .weekly
        let n = weekly ? 10 : 20
        let exclude = cycle == .live ? 0 : 1
        let stats = weekly ? series.weeklyStats : series.dailyStats
        guard stats.count >= n + exclude else { return nil }
        let slots = weekly ? series.weekly : series.daily
        let rows = slots.dropLast(exclude).suffix(n).compactMap(\.bar)
        guard rows.count == n, let ceiling = rows.map(\.high).max(), let floor = rows.map(\.low).min() else {
            return nil
        }
        high = ceiling
        low = floor
        count = n
        adjusted = card.adjusted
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
    let breached: Bool
    let range: AgentRange?
    let setup: CandleSetup?
    let sections: [Selection]
    let remote: Bool
    let revision: Int

    var summary: String {
        if cycle == .live { return L("auto.intraday") }
        guard let setup else { return range == nil ? L("auto.gap") : L("auto.neutral") }
        return setup.detail
    }

    var validation: String {
        if cycle == .live { return L("watch.liveWhy") }
        guard let setup else { return L("watch.levelHelp") }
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
    let card: ResearchCard
    let symbol: SymbolID
    let event: WatchEvent?
    let signals: [ResearchSignal]
    let range: AgentRange?
    let key: String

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
        guard cycle == .live || (book.plan.frequency ?? .both).includes(cadence),
            let latest = book.cards.first(where: { $0.cadence == cadence }),
            latest.complete, latest.verified, !grid.uncertain.contains(latest.day)
        else { return nil }
        let expected =
            cycle == .weekly
            ? grid.weeks.last(where: { ($0.days.last ?? "") <= (grid.last ?? "") })?.days.last : grid.last
        guard expected == latest.day else { return nil }

        var selected = latest.signals.filter { $0.topic != .exposure }
        if let event {
            guard event.symbol == book.symbol, (-5...60).contains(now.timeIntervalSince(event.at)),
                clock.status(market, at: now) == .open, clock.status(market, at: event.at) == .open,
                latest.day == MarketClock.dateString(clock.referenceClose(market, at: now), tz: market.timeZone)
            else { return nil }
            selected.insert(.intraday(event.kind, event.value), at: 0)
        }
        guard !selected.isEmpty else { return nil }
        let options = grant.options
        let lens = AgentContext(cycle: cycle, style: options.style, tolerance: options.tolerance)
        var evidence = ResearchEvidence(latest, symbol: book.symbol)
        evidence.signals = Array(selected.prefix(24))
        let base = InsightRequest(research: evidence, chinese: chinese, at: now)
        let focus: AnalysisFocus = cycle == .live ? .verify : (options.style == .defense ? .risk : .highlights)
        request = base.selecting(Set(base.facts.map(\.id)), focus: focus).forAgent(lens)
        range = AgentRange(book: book, calendar: grid, card: latest, cycle: cycle)
        context = lens
        card = latest
        self.event = event
        symbol = book.symbol
        signals = evidence.signals
        // Rebuilding a card after a data correction permits one fresh analysis.
        key = event?.id ?? "\(book.symbol.storageKey).\(latest.id).\(latest.revision)"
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
        let breach = signals.contains {
            if case .windowRisk(let drop, _) = $0 { return drop <= -Double(context.tolerance) / 100 }
            if case .intraday(.pullback, let drop) = $0 { return drop <= -Double(context.tolerance) / 100 }
            return false
        }
        return AgentReport(
            id: key, symbol: symbol, cycle: context.cycle, day: card.day, generated: now,
            style: context.style, threshold: context.tolerance, breached: breach, range: range,
            setup: event == nil ? setup : nil, sections: picks, remote: response != nil, revision: card.revision)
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
