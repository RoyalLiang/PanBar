import Foundation

enum ResearchQuestion: String, CaseIterable, Codable, Sendable, Identifiable {
    case overview, trend, volume, consensus, exposure
    var id: Self { self }
    var title: String {
        switch self {
        case .overview: return L("lab.overview")
        case .trend: return L("lab.trend")
        case .volume: return L("lab.volume")
        case .consensus: return L("lab.consensus")
        case .exposure: return L("lab.exposure")
        }
    }
}

/// Only typed statistics cross the model boundary. Issuer, analyst, price,
/// timestamp, analyst text, account, and the original file never enter it.
enum ResearchSignal: Codable, Equatable, Sendable {
    case basketSetups(Int,Int,Int)
    case basketBreadth(Int,Int,Int,Double)
    case basketConflict(Int,Int)
    case basketRisk(Int,Int,Int)
    case intraday(WatchEvent.Kind, Double)
    case liveRange(Double, Double)
    case channel(Int, Double, Double)
    case setup(CandleSetup)
    case horizons(Double, Double)
    case windowRisk(Double, Double)
    case concentration(Int, Double, Double)
    case divergence
    case ratingShift(Int, Int, Double, Double)
    case day(Double)
    case week(Double, Int)
    case mismatch
    case volume(Double)
    case range(Double, Double)
    case momentum(Double)
    case moving(Double)
    case prints(Int, Double, Int?, Bool)
    case reports(Int, Int, Int, Int, Int)
    case portfolio(Double, Int)
    case excess(Market, Double, Int)
    case contribution(Double)
    case stress(Double, Int, Int, Double)

    static func index(_ market: Market) -> String {
        switch market {
        case .a: return "SH000300"
        case .hk: return "HSI"
        case .us: return "SPX"
        }
    }

    var topic: ResearchQuestion {
        switch self {
        case .volume, .prints, .concentration, .divergence: return .volume
        case .reports, .ratingShift: return .consensus
        case .portfolio, .excess, .contribution, .stress: return .exposure
        default: return .trend
        }
    }
    static func pct(_ x: Double) -> String { String(format: "%.2f%%", 100 * x) }
    var detail: String {
        let pct = Self.pct
        switch self {
        case .basketSetups(let n,let a,let b): return L("desk.setups") + " \(n) / \(a) / \(b)"
        case .basketBreadth(let a,let b,let n,let move): return L("desk.breadth") + " \(a) / \(b) / \(n) · " + pct(move)
        case .basketConflict(let a,let b): return L("desk.conflict") + " \(a) / \(b)"
        case .basketRisk(let threshold,let count,let n): return L("desk.risk") + " ≥\(threshold)% · \(count) / \(n)"
        case .intraday(let kind, let change): return L("watch.live") + " · " + kind.title + " " + pct(change)
        case .liveRange(let change, let drawdown):
            return L("auto.liveRange") + " " + pct(change) + " / " + pct(drawdown)
        case .channel(let count, let upper, let lower):
            return L("auto.distance") + " (\(count)) " + pct(upper) + " / " + pct(lower)
        case .setup(let trigger): return trigger.detail
        case .horizons(let short, let long):
            return L("feed.returns") + " " + pct(short) + " / " + pct(long)
        case .windowRisk(let loss, let sigma):
            return L("feed.risk") + " " + pct(loss) + " / " + pct(sigma)
        case .concentration(let count, let fraction, let top):
            return L("feed.share") + " " + pct(fraction) + " / " + pct(top) + " · n=\(count)"
        case .divergence: return L("feed.diverge")
        case .day(let x): return L("lab.dayMove") + " " + pct(x)
        case .week(let x, let n):
            return L("lab.weekMove") + " " + pct(x) + " · " + String(n) + " " + L("lab.sessions")
        case .mismatch: return L("lab.mismatch")
        case .volume(let x): return L("lab.relative") + " " + String(format: "%.2f×", x)
        case .range(let x, let size):
            return L("lab.location") + " " + pct(x) + " · " + L("lab.body") + " " + pct(size)
        case .momentum(let x): return "RSI(14) " + String(format: "%.2f", x)
        case .moving(let x): return L("lab.distance") + " " + pct(x)
        case .prints(let n, let coverage, let sign, let sensitive):
            let direction = sign.map { $0 > 0 ? L("lab.buy") : L("lab.sell") } ?? L("lab.uncertain")
            return L("lab.sample") + " \(n) · " + L("lab.coverage") + " " + pct(coverage) + " · " + direction
                + (sensitive ? " · " + L("lab.sensitive") : "")
        case .ratingShift(let n, let prior, let positive, let shift):
            return L("feed.shift") + " " + pct(positive) + " · " + String(format: "%+.2f", shift * 100)
                + " · n=\(n)/\(prior)"
        case .reports(let n, let pos, let neg, let up, let down):
            return L("lab.ratings") + " \(n) · " + L("lab.posNeg") + " \(pos) / \(neg) · " + L("lab.upDown")
                + " \(up) / \(down)"
        case .excess(let market, let value, let count):
            return L("lab.excess") + " " + Self.index(market) + " · " + String(format: "%+.2f", value * 100)
                + " · \(count) " + L("lab.sessions")
        case .portfolio(let value, let count):
            return L("lab.marketReturn") + " " + pct(value) + " · \(count) " + L("lab.sessions")
        case .contribution(let value): return L("lab.contribution") + " " + pct(value)
        case .stress(let w, let price, let fx, let ratio):
            return L("lab.weight") + " " + pct(w) + " · " + L("lab.shocks") + " \(price)% / \(fx)% · "
                + L("lab.scenario") + " " + pct(ratio)
        }
    }
    var explanation: String {
        switch self {
        case .basketSetups: return L("desk.setupsHelp")
        case .basketBreadth: return L("desk.breadthHelp")
        case .basketConflict: return L("desk.conflictHelp")
        case .basketRisk: return L("desk.riskHelp")
        case .intraday, .liveRange: return L("watch.liveWhy")
        case .channel: return L("auto.channelHelp")
        case .setup(let trigger): return trigger.side == .entry ? L("watch.entryWhy") : L("watch.exitWhy")
        case .windowRisk: return L("feed.riskHelp")
        case .horizons: return L("feed.horizonHelp")
        case .divergence: return L("feed.divergeHelp")
        case .concentration: return L("feed.shareHelp")
        case .mismatch: return L("lab.explainMixed")
        case .day, .week, .range, .momentum, .moving: return L("lab.explainPrice")
        case .volume: return L("lab.explainVol")
        case .prints: return L("lab.explainPrint")
        case .ratingShift: return L("feed.shiftHelp")
        case .reports(_, let p, let n, _, _) where p > 0 && n > 0: return L("feed.disagree")
        case .reports: return L("lab.explainRating")
        case .portfolio, .excess, .contribution: return L("lab.explainReturns")
        case .stress: return L("lab.explainStress")
        }
    }
    var check: String {
        switch self {
        case .basketSetups: return L("desk.checkSetups")
        case .basketBreadth: return L("desk.checkBreadth")
        case .basketConflict: return L("desk.checkConflict")
        case .basketRisk: return L("desk.checkRisk")
        default: break
        }
        switch topic {
        case .volume: return L("lab.verifyVol")
        case .consensus: return L("lab.verifyReport")
        case .exposure: return L("lab.verifyAssets")
        default: return L("lab.verifyTrend")
        }
    }
}

struct ResearchCard: Codable, Sendable, Equatable, Identifiable {
    enum Cadence: String, Codable, Sendable { case daily, weekly }
    let day: String
    let cadence: Cadence
    let verified: Bool
    let complete: Bool
    let expected: Int
    let received: Int
    let adjusted: Bool
    let signals: [ResearchSignal]
    var revision = 1
    var highlights: [Int] = []
    var checks: [Int]?
    var modelID: String?
    var rankingAttempt: Date?
    var priceSource: ResearchSource?
    var id: String { cadence.rawValue + "." + day }

    init(day: String, cadence: Cadence, book: ResearchBook, calendar: ResearchCalendar, sessions: [SessionReturn]) {
        let series = ResearchSeries(rows: book.rows, calendar: calendar, through: day)
        let week = calendar.weekEnding(day)
        let weekly = cadence == .weekly
        let dates = weekly ? (week?.days ?? []) : [day]
        self.day = day
        self.cadence = cadence
        priceSource = book.status(.bars).origin
        self.adjusted = book.yahoo || priceSource == .tencent
        expected = dates.count
        received = series.daily.suffix(dates.count).compactMap(\.bar).count
        verified =
            (weekly ? week?.verified == true : !calendar.uncertain.contains(day)) && calendar.days.contains(day)
        complete = verified && expected > 0 && expected == received
        var facts: [ResearchSignal] = []
        if verified {
            let daily = series.dailyStats
            let longer = series.weeklyStats
            if let d = daily.change, let w = longer.change, week != nil, d * w < 0 { facts.append(.mismatch) }
            if let value = daily.change { facts.append(.day(value)) }
            if week != nil, let value = longer.change { facts.append(.week(value, series.expected)) }
            let span = weekly ? longer : daily
            let last = weekly ? series.weekly.last?.bar : series.daily.last?.bar
            if complete, let last {
                if let setup = CandleSetup(series: series, weekly: weekly) { facts.append(.setup(setup)) }
                if let metrics = RollingReview(series) {
                    facts.append(.horizons(metrics.five, metrics.twenty))
                    facts.append(.windowRisk(metrics.drawdown, metrics.volatility))
                }
                if !weekly, let multiple = daily.relativeVolume { facts.append(.volume(multiple)) }
                if !weekly, let loc = last.location, let body = last.body { facts.append(.range(loc, body)) }
                if !weekly, let rsi = span.rsi { facts.append(.momentum(rsi)) }
                if !weekly, let ma = span.ma20 { facts.append(.moving(last.close / ma - 1)) }
            }
            let values = sessions.filter {
                $0.portfolioID == book.scope && $0.market == book.symbol.market && dates.contains($0.day) && $0.valid
            }
            if !dates.isEmpty, Set(values.map(\.day)) == Set(dates), values.count == dates.count,
                let gain = PerformanceCurve(values, benchmark: "").points.last?.cumulative
            {
                facts.append(.portfolio(gain, dates.count))
                let index = ResearchSignal.index(calendar.market)
                let reference = PerformanceCurve(values, benchmark: index)
                if reference.points.count == dates.count, let matched = reference.points.last?.benchmark {
                    facts.append(.excess(calendar.market, gain - matched, dates.count))
                }
            }
            let sample = book.tape?.day == day ? book.tape : book.pastSamples?.first { $0.day == day }
            if !weekly, let tape = sample {
                let flow = tape.flow(minimum: Decimal(book.minimum))
                let amounts = tape.trades.map(\.amount)
                let total = amounts.reduce(Decimal.zero, +)
                if total > 0, let peak = amounts.max() {
                    let share = NSDecimalNumber(decimal: flow.total / total).doubleValue
                    let largest = NSDecimalNumber(decimal: peak / total).doubleValue
                    facts.append(.concentration(amounts.count, share, largest))
                }
                if let coverage = flow.coverage {
                    let high = tape.flow(minimum: Decimal(book.minimum) * 2)
                    let opposite = (flow.sign ?? 0) * (high.sign ?? 0) < 0
                    facts.append(.prints(flow.count, coverage, flow.sign, opposite))
                    if let sign = flow.sign, let move = daily.change, move * Double(sign) < 0 {
                        facts.append(.divergence)
                    }
                }
            }
        }
        let reports = ResearchConsensus(book.papers, through: day)
        if !reports.latest.isEmpty {
            facts.append(
                .reports(
                    reports.latest.count, reports.positive, reports.negative, reports.upgrades, reports.downgrades))
        }
        if reports.latest.count >= 3, let date = ResearchCalendar.date(day, market: calendar.market) {
            let monthAgo = MarketClock.dateString(date.addingTimeInterval(-30 * 86400), tz: calendar.market.timeZone)
            let earlier = ResearchConsensus(book.papers, through: monthAgo)
            if earlier.latest.count >= 3 {
                let ratio = Double(reports.positive) / Double(reports.latest.count)
                let old = Double(earlier.positive) / Double(earlier.latest.count)
                facts.append(.ratingShift(reports.latest.count, earlier.latest.count, ratio, ratio - old))
            }
        }
        signals = facts
    }
}

/// Per-portfolio, per-instrument, local only. Network and on-device inference
/// are separate opt-ins. Never infer them from a saved analysis preset.
struct ResearchBook: Codable, Sendable, Equatable, Identifiable {
    let scope: UUID?
    let symbol: SymbolID
    var id: String { (scope?.uuidString ?? "all") + "." + symbol.storageKey }
    var rows: [PriceBar] = []
    var yahoo = false
    var tape: TradeSample?
    var papers: [AnalystReport] = []
    var minimum = 500_000
    var automatic = false
    var online = false
    var notify = false
    var onDevice = false
    var attempted: Date?
    var failed = false
    var notified: String?
    var ranked: String?
    var cards: [ResearchCard] = []
    // Optional additions decode 2.5 payloads without enabling any new network access.
    var schedule: ResearchPlan?
    var feeds: [String: FeedStatus]?
    var pastSamples: [TradeSample]?
    var stamp: UUID?
    var latest: ResearchCard? { cards.first { $0.cadence == .daily } }

    mutating func apply(_ value: ResearchImport) {
        switch value {
        case .bars(let items):
            feeds?[ResearchFile.bars.rawValue] = nil
            rows = items
            yahoo = false
            online = false
            attempted = nil
            failed = false
        case .prints(let sample):
            plan.trades = false
            feeds?[ResearchFile.prints.rawValue] = nil
            pastSamples = nil
            tape = sample
        case .reports(let items):
            plan.ratings = false
            feeds?[ResearchFile.reports.rawValue] = nil
            papers = items
        }
    }

    mutating func rebuild(calendar: ResearchCalendar, sessions: [SessionReturn]) {
        var result = [ResearchCard]()
        var covered = Set(calendar.days.suffix(21))
        pastSamples = pastSamples?.filter { covered.contains($0.day) }
        // A user may have imported an older file. Keep a separate report for
        // its end date without treating it as the latest session.
        for day in [rows.last?.day, tape?.day].compactMap({ $0 }) where calendar.days.contains(day) {
            covered.insert(day)
        }
        for day in covered.sorted(by: >) {
            let periods: [ResearchCard.Cadence] = calendar.weekEnding(day) == nil ? [.daily] : [.daily, .weekly]
            for period in periods {
                var card = ResearchCard(day: day, cadence: period, book: self, calendar: calendar, sessions: sessions)
                if let old = cards.first(where: { $0.id == card.id }) {
                    card.revision = old.revision
                    var baseline = old
                    baseline.clearRanking()
                    if baseline == card { card = old } else { card.revision += 1 }
                }
                result.append(card)
            }
        }
        cards = result
    }

    // Look-forward performance is deliberately unavailable to ResearchCard
    // and the model. A gap invalidates every horizon spanning the gap.
    func followUp(from day: String, sessions: Int, calendar: ResearchCalendar) -> Double? {
        guard (1...60).contains(sessions), let i = calendar.days.firstIndex(of: day),
            i + sessions < calendar.days.count
        else { return nil }
        let window = Set(calendar.days[i...(i + sessions)])
        guard window.isDisjoint(with: calendar.uncertain) else { return nil }
        let prices = rows.filter { window.contains($0.day) }
        guard prices.count == window.count, let first = prices.first, let last = prices.last else { return nil }
        return last.close / first.close - 1
    }

    mutating func claimNotification() -> Bool {
        guard automatic, notify, let card = notificationCandidate,
            (notified ?? "") < card.day
        else { return false }
        notified = card.day
        return true
    }
}

struct ResearchEvidence: Sendable {
    let symbol: SymbolID
    let day: String
    var signals: [ResearchSignal]
    init(symbol: SymbolID, day: String, signals: [ResearchSignal]) {
        self.symbol = symbol
        self.day = day
        self.signals = signals
    }
    init(event: WatchEvent, previous: ResearchCard) {
        symbol = event.symbol
        day = previous.day
        signals = [.intraday(event.kind, event.value)] + previous.signals
    }
    init(
        _ card: ResearchCard, symbol: SymbolID, snapshot: PortfolioSnapshot? = nil, scenario: AssetScenario? = nil,
        price: Int = 0, fx: Int = 0, question: ResearchQuestion = .overview
    ) {
        self.symbol = symbol
        self.day = card.day
        var values = card.signals
        if let snap = snapshot, let total = snap.attribution.capital, total > 0,
            let row = snap.attribution.rows.first(where: { $0.id == symbol && $0.day == card.day }),
            let amount = row.converted
        {
            values.append(.contribution(NSDecimalNumber(decimal: amount / total).doubleValue))
        }
        if let scenario { values.append(.stress(scenario.weight, price, fx, scenario.ratio)) }
        self.signals = values.filter { question == .overview || $0.topic == question }
    }
}
