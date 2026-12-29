import Foundation

/// The same closed-bar criteria drive both the signal and the local explanation
/// of why it did or did not trigger. Never use candles after the chosen close.
struct CandleCriteria: Codable, Equatable, Sendable {
    let periods: Int
    let aboveHigh, belowLow, meanSpread: Double
    let volumeRatio: Double?
    static let minimumVolume = 1.2
    static let dailyPeriods = 20
    static let weeklyPeriods = 10

    static func volumeTitle(periods: Int) -> String {
        periods == weeklyPeriods ? L("criteria.weeklyVolume") : L("lab.relative")
    }

    init?(rows: [PriceBar], weekly: Bool, comparableVolume: Bool) {
        let count = weekly ? CandleCriteria.weeklyPeriods : CandleCriteria.dailyPeriods
        guard rows.count == count + 1, let current = rows.last else { return nil }
        let previous = rows.dropLast()
        guard let high = previous.map(\.high).max(), let low = previous.map(\.low).min() else { return nil }
        let volumes = previous.compactMap(\.volume)
        let mean = volumes.reduce(0, +) / Double(count)
        volumeRatio = comparableVolume && volumes.count == count && mean > 0 ? current.volume.map { $0 / mean } : nil
        let fast = rows.suffix(5).map(\.close).reduce(0, +) / 5.0
        let slow = rows.suffix(count).map(\.close).reduce(0, +) / Double(count)
        periods = count
        meanSpread = fast / slow - 1
        aboveHigh = current.close / high - 1
        belowLow = current.close / low - 1
    }

    var side: CandleSetup.Side? {
        if aboveHigh > 0 && meanSpread > 0 && (volumeRatio ?? 0) >= Self.minimumVolume { return .entry }
        if belowLow < 0 && meanSpread < 0 { return .exit }
        return nil
    }

    var entryGaps: [String] {
        var gaps = [String]()
        if aboveHigh <= 0 { gaps.append(L("criteria.high")) }
        if meanSpread <= 0 { gaps.append(L("criteria.up")) }
        if let volumeRatio {
            if volumeRatio < Self.minimumVolume { gaps.append(L("criteria.lowVolume")) }
        } else {
            gaps.append(L("criteria.noVolume"))
        }
        return gaps
    }

    var exitGaps: [String] {
        var gaps = [String]()
        if belowLow >= 0 { gaps.append(L("criteria.low")) }
        if meanSpread >= 0 { gaps.append(L("criteria.down")) }
        return gaps
    }
}

/// Percentages only. The model never receives the price level or ticker.
struct CandleSetup: Codable, Equatable, Sendable {
    enum Side: String, Codable, Sendable { case entry, exit }
    let side: Side
    let distance: Double
    let volumeRatio: Double?
    let periods: Int

    init?(series: ResearchSeries, weekly: Bool) {
        let count = weekly ? CandleCriteria.weeklyPeriods : CandleCriteria.dailyPeriods
        let slots = weekly ? series.weekly : series.daily
        let metrics = weekly ? series.weeklyStats : series.dailyStats
        guard metrics.count >= count + 1 else { return nil }
        let rows = slots.suffix(count + 1).compactMap(\.bar)
        self.init(rows: Array(rows), weekly: weekly, comparableVolume: weekly || metrics.relativeVolume != nil)
    }

    // One definition for live cards and rolling, point-in-time evaluations.
    init?(rows: [PriceBar], weekly: Bool, comparableVolume: Bool) {
        guard let criteria = CandleCriteria(rows: rows, weekly: weekly, comparableVolume: comparableVolume),
            let side = criteria.side
        else { return nil }
        self.side = side
        distance = side == .entry ? criteria.aboveHigh : criteria.belowLow
        periods = criteria.periods
        volumeRatio = criteria.volumeRatio
    }

    var detail: String {
        let title = side == .entry ? L("watch.entry") : L("watch.exit")
        let basis = CandleCriteria.volumeTitle(periods: periods)
        let volume = volumeRatio.map { " · " + basis + String(format: " %.2f×", $0) } ?? ""
        return "\(title) · \(periods) \(L("watch.bars")) \(ResearchSignal.pct(distance))" + volume
    }
}

struct ChannelLevels: Equatable, Sendable {
    let through: String
    let close, high, low: Double
    init?(book: ResearchBook, calendar: ResearchCalendar) {
        let days = Array(calendar.days.suffix(20))
        let bars = Array(book.rows.suffix(20))
        guard calendar.market == book.symbol.market, days.count == 20, bars.map(\.day) == days,
            calendar.uncertain.isDisjoint(with: days), bars.allSatisfy(\.valid),
            let last = bars.last, let ceiling = bars.map(\.high).max(), let floor = bars.map(\.low).min()
        else { return nil }
        through = last.day
        close = last.close
        high = ceiling
        low = floor
    }
}

struct WatchReport: Identifiable, Sendable {
    let symbol: SymbolID
    var id: SymbolID { symbol }
    let day, headline: String
    let lines: [String]
    let important: Bool
    let levels: ChannelLevels?
    let model: String?
    let complete: Bool
    let study: [SignalObservation]
    let assessment: CloseAssessment?
    let tapeCount: Int?

    init(book: ResearchBook, calendar: ResearchCalendar) {
        symbol = book.symbol
        study = SignalObservation.history(book, calendar: calendar)
        assessment = CloseAssessment(book, calendar: calendar)
        tapeCount = book.tape?.day == calendar.last ? book.tape?.trades.count : nil
        levels = ChannelLevels(book: book, calendar: calendar)
        let daily = book.latest
        let weekly = book.cards.first { $0.cadence == .weekly }
        let card = book.plan.frequency == .weekly ? weekly : daily
        day = card?.day ?? "—"
        model = card?.modelID.flatMap { LocalModel(rawValue: $0)?.title }
        let expected =
            book.plan.frequency == .weekly
            ? calendar.weeks.last(where: { ($0.days.last ?? "") <= (calendar.last ?? "") })?.days.last : calendar.last
        complete = card?.complete == true && card?.verified == true && card?.day == expected
        let ranked =
            card.map { item in
                (item.highlights + item.rulePicks).compactMap { item.signals[safe: $0] }
            } ?? []
        let importantSignal = card?.signals.filter { $0.priority >= 86 }.max { $0.priority < $1.priority }
        important = complete && importantSignal != nil
        headline = (importantSignal ?? ranked.first)?.detail ?? L("feed.needsReview")
        var evidence = [String]()
        var seen = Set([headline])
        for item in [daily, weekly].compactMap({ $0 }) where item.verified && item.complete {
            let title = item.cadence == .daily ? L("watch.day") : L("watch.week")
            let facts = item.signals.filter {
                switch $0 {
                case .setup: return true
                case .day, .volume, .momentum: return item.cadence == .daily
                case .week: return item.cadence == .weekly
                default: return false
                }
            }
            let details = facts.map(\.detail).filter { seen.insert($0).inserted }
            if !details.isEmpty {
                evidence.append("\(title) \(item.day) · " + details.joined(separator: " · "))
            }
        }
        if let daily, daily.verified {
            for topic in [ResearchQuestion.volume, .consensus, .exposure] {
                let candidates = daily.signals.filter { $0.topic == topic && !seen.contains($0.detail) }
                if let signal = candidates.max(by: { $0.priority < $1.priority }) {
                    evidence.append(signal.detail)
                }
            }
        }
        lines = evidence
    }
}

struct WatchEvent: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable, Codable {
        case rise, fall, pullback, breakout, breakdown
        var title: String {
            switch self {
            case .rise: return L("watch.rise")
            case .fall: return L("watch.fall")
            case .pullback: return L("watch.pullback")
            case .breakout: return L("watch.breakout")
            case .breakdown: return L("watch.breakdown")
            }
        }
    }
    let symbol: SymbolID
    let kind: Kind
    let value: Double
    let at: Date
    var sessionChange: Double?
    var fromHigh: Double?
    var id: String { signalKey + "." + MarketClock.dateString(at, tz: symbol.market.timeZone) }
    var signalKey: String { symbol.storageKey + "." + kind.rawValue }
    var title: String { "\(symbol.code) · \(kind.title) \(ResearchSignal.pct(value))" }
}

struct MarketWatch: Codable, Sendable {
    private var delivered = [String: String]()

    mutating func observe(
        _ snap: PortfolioSnapshot, settings: WatchSettings, reports: [WatchReport],
        now: Date, clock: MarketClock
    ) -> [WatchEvent] {
        guard settings.monitoring && settings.valid else { return [] }
        let ids = settings.symbols(in: snap)
        let levels = Dictionary(
            reports.compactMap { item in item.levels.map { (item.symbol, $0) } },
            uniquingKeysWith: { first, _ in first })
        var fresh = [WatchEvent]()
        var priorDays: [Market: String] = [:]
        // A same-day, timed live quote can confirm activity on provisional
        // calendar dates. Historical channels still require verified sessions.
        let markets = Set(ids.map(\.market)).filter { clock.status($0, at: now) == .open }
        for id in ids where markets.contains(id.market) && snap.freshSymbols.contains(id) && !snap.estimated(id) {
            guard let q = snap.allQuotes[id], q.symbol == id, q.isRecent(at: now),
                MarketClock.dateString(q.timestamp, tz: id.market.timeZone)
                    == MarketClock.dateString(now, tz: id.market.timeZone)
            else { continue }
            let day = MarketClock.dateString(now, tz: id.market.timeZone)
            func record(_ kind: WatchEvent.Kind, _ value: Double) {
                var event = WatchEvent(symbol: id, kind: kind, value: value, at: q.timestamp)
                event.sessionChange = q.changePct
                if let high = q.high, high >= q.price {
                    event.fromHigh = NSDecimalNumber(decimal: (q.price - high) / high).doubleValue
                }
                let key = (snap.portfolioID?.uuidString ?? "all") + "." + event.signalKey
                guard delivered[key] != day else { return }
                delivered[key] = day
                fresh.append(event)
            }
            if settings.risk {
                if q.changePct <= -Double(settings.move) / 100 { record(.fall, q.changePct) }
                if let high = q.high, high >= q.price, high > 0 {
                    let drop = NSDecimalNumber(decimal: (high - q.price) / high).doubleValue
                    if drop >= Double(settings.drawdown) / 100 { record(.pullback, -drop) }
                }
            }
            guard settings.signals else { continue }
            if q.changePct >= Double(settings.move) / 100 { record(.rise, q.changePct) }
            guard let reference = levels[id] else { continue }
            if priorDays[id.market] == nil {
                priorDays[id.market] = MarketClock.dateString(
                    clock.referenceClose(id.market, at: now), tz: id.market.timeZone)
            }
            let yesterday = NSDecimalNumber(decimal: q.prevClose).doubleValue
            guard reference.through == priorDays[id.market], abs(reference.close / yesterday - 1) <= 0.001 else {
                continue
            }
            let price = NSDecimalNumber(decimal: q.price).doubleValue
            if price > reference.high { record(.breakout, price / reference.high - 1) }
            if price < reference.low { record(.breakdown, price / reference.low - 1) }
        }
        if !fresh.isEmpty {
            let floor = MarketClock.dateString(now.addingTimeInterval(-3 * 86400), tz: .current)
            delivered = delivered.filter { $0.value >= floor }
        }
        return fresh.sorted {
            abs($0.value) == abs($1.value) ? $0.id < $1.id : abs($0.value) > abs($1.value)
        }
    }
}

/// Only elected local plans are eligible. The model can choose a check
/// from the trigger and last verified close. It cannot author a trade.
struct WatchInspection {
    let model: LocalModel
    let request: InsightRequest

    init?(event: WatchEvent, book: ResearchBook, settings: WatchSettings, now: Date, clock: MarketClock) {
        let market = event.symbol.market
        guard settings.monitoring, settings.reviewMoves, book.automatic, book.onDevice, book.symbol == event.symbol,
            let model = LocalModel(rawValue: book.plan.model), let previous = book.latest, previous.complete,
            previous.verified, clock.status(market, at: now) == .open,
            (-5...60).contains(now.timeIntervalSince(event.at)),
            previous.day == MarketClock.dateString(clock.referenceClose(market, at: now), tz: market.timeZone)
        else { return nil }
        let evidence = ResearchEvidence(event: event, previous: previous)
        let raw = InsightRequest(
            research: evidence, chinese: Locale.preferredLanguages.first?.hasPrefix("zh") == true, at: now)
        self.model = model
        request = raw.selecting(Set(raw.facts.map(\.id)), focus: .verify)
    }

    func review(using ranker: any ReviewRanker = DeviceReviewRanker()) async throws -> String {
        try Task.checkCancellation()
        let answer = try await ranker.rank(request, with: model)
        try Task.checkCancellation()
        guard let first = answer.first, request.facts.contains(first.fact),
            let check = try request.interpret(first.id + "|CHECK").first, first == check
        else { throw AnalysisFailure.invalidOutput }
        return model.title + " · " + check.fact.detail + "\n" + check.explanation
    }
}
