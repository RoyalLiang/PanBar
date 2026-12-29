import Foundation

/// Reconstruct setups from the last 90 exchange sessions. Outcomes are never
/// written back into a card or an AI prompt. A gap breaks the entire path.
struct SignalObservation: Identifiable, Equatable, Sendable {
    enum Outcome: Equatable, Sendable {
        case waiting, missing
        case measured(Double)
        var value: Double? {
            if case .measured(let r) = self { return r }
            return nil
        }
    }
    static let horizons = [1, 5, 20]
    let symbol: SymbolID
    let day: String
    let weekly: Bool
    let setup: CandleSetup
    let boundary: Double
    let adjusted: Bool
    let outcomes: [Outcome]
    let invalidated: String?
    let worstAgainst: Double?
    let tracked: Int
    let gap: Bool
    let nextOpen: Date?

    /// A late rerun has already seen part of the observation window.
    func reviewed(by report: AgentReport) -> Bool {
        // Rescaled prices can preserve the setup and percentage while changing
        // its original break level. Do not credit that review to a revised series.
        if let range = report.range {
            guard range.adjusted == adjusted, (entry ? range.high : range.low) == boundary else { return false }
        }
        return report.remote && report.symbol == symbol && report.day == day && report.setup == setup
            && report.cycle == (weekly ? .weekly : .daily)
            && report.generated < (nextOpen ?? .distantFuture)
    }
    var id: String { "\(symbol.storageKey)-\(day)-\(weekly)" }
    var entry: Bool { setup.side == .entry }

    static func history(_ book: ResearchBook, calendar: ResearchCalendar) -> [Self] {
        guard calendar.market == book.symbol.market, let last = calendar.last else { return [] }
        let series = ResearchSeries(rows: book.rows, calendar: calendar, through: last)
        let positions = Dictionary(
            uniqueKeysWithValues: series.daily.enumerated().map { ($0.element.day, $0.offset) })
        var result = [Self]()
        for weekly in [false, true] {
            let slots = weekly ? series.weekly : series.daily
            let period = weekly ? CandleCriteria.weeklyPeriods : CandleCriteria.dailyPeriods
            guard slots.count > period else { continue }
            for i in max(period, slots.count - 90)..<slots.count {
                let day = slots[i].day
                guard let index = positions[day], index >= series.daily.count - 90 else { continue }
                let rows = slots[(i - period)...i].compactMap { calendar.uncertain.contains($0.day) ? nil : $0.bar }
                let comparable = weekly || !rows.contains { calendar.halfDays.contains($0.day) }
                guard let setup = CandleSetup(rows: rows, weekly: weekly, comparableVolume: comparable),
                    let base = rows.last?.close,
                    let level = setup.side == .entry
                        ? rows.dropLast().map(\.high).max() : rows.dropLast().map(\.low).min()
                else { continue }
                let future = series.daily.dropFirst(index + 1).prefix(20)
                let path = future.prefix { $0.bar != nil && !calendar.uncertain.contains($0.day) }.compactMap(\.bar)
                let outcomes: [Outcome] = horizons.map { n in
                    if n <= path.count { return .measured(path[n - 1].close / base - 1) }
                    return path.count < future.count ? .missing : .waiting
                }
                let failed = path.first { bar in
                    setup.side == .entry ? bar.close <= level : bar.close >= level
                }
                let adverse = path.map { min(0, ($0.close / base - 1) * (setup.side == .entry ? 1.0 : -1.0)) }.min()
                result.append(
                    Self(
                        symbol: book.symbol, day: day, weekly: weekly, setup: setup, boundary: level,
                        adjusted: book.yahoo || book.status(.bars).origin == .tencent, outcomes: outcomes,
                        invalidated: failed?.day, worstAgainst: adverse, tracked: path.count,
                        gap: path.count < future.count,
                        nextOpen: future.first.flatMap {
                            QuoteClock.compact($0.day.filter(\.isNumber) + "093000", market: book.symbol.market)
                        }))
            }
        }
        return result.sorted { $0.day == $1.day ? $0.id < $1.id : $0.day > $1.day }
    }

    static func score(_ rows: [Self], horizon: Int) -> (hits: Int, samples: Int, average: Double?) {
        guard let i = horizons.firstIndex(of: horizon) else { return (0, 0, nil) }
        let returns = rows.compactMap { row in
            row.outcomes[safe: i]?.value.map { $0 * (row.entry ? 1 : -1) }
        }
        return (
            returns.filter { $0 > 0 }.count, returns.count,
            returns.isEmpty ? nil : returns.reduce(0, +) / Double(returns.count)
        )
    }
}

/// A single current, verified close per authorized plan.
struct CloseAssessment: Sendable, Equatable {
    let symbol: SymbolID
    let day: String
    let revision: Int
    var move: Double?
    var setup: CandleSetup.Side?
    var drawdown: Double?
    var divided = false
    var elevatedVolume = false
    init?(_ book: ResearchBook, calendar: ResearchCalendar) {
        guard book.automatic, book.symbol.market == calendar.market, let card = book.latest,
            book.plan.frequency != .weekly, card.verified, card.complete, card.day == calendar.last,
            !calendar.uncertain.contains(card.day)
        else { return nil }
        symbol = book.symbol
        day = card.day
        revision = card.revision
        for signal in card.signals {
            switch signal {
            case .setup(let point): setup = point.side
            case .day(let value): move = value
            case .windowRisk(let loss, _): drawdown = loss
            case .mismatch, .divergence: divided = true
            case .reports(_, let positive, let negative, _, _) where positive > 0 && negative > 0: divided = true
            case .volume(let ratio): elevatedVolume = ratio >= 1.5
            default: break
            }
        }
    }
    func caution(_ tolerance: Int) -> Bool {
        setup == .exit || (drawdown ?? 0) <= -Double(tolerance) / 100
    }
}

struct ResearchBasket: Sendable {
    let market: Market
    let day: String
    let rows: [CloseAssessment]
    let threshold: Int
    init?(_ values: [CloseAssessment], threshold: Int) {
        guard let first = values.first,
            values.allSatisfy({ $0.day == first.day && $0.symbol.market == first.symbol.market }),
            Set(values.map(\.symbol)).count == values.count
        else { return nil }
        self.market = first.symbol.market
        self.day = first.day
        self.threshold = threshold
        self.rows = values.sorted { $0.symbol.storageKey < $1.symbol.storageKey }
    }
    var risks: Set<SymbolID> { Set(rows.filter { $0.caution(threshold) }.map(\.symbol)) }
    var facts: [ResearchSignal] {
        let moves = rows.compactMap(\.move)
        let losses = rows.compactMap(\.drawdown)
        var items: [ResearchSignal] = [
            .basketSetups(
                rows.count, rows.filter { $0.setup == .entry }.count, rows.filter { $0.setup == .exit }.count),
            .basketConflict(rows.filter(\.divided).count, rows.filter(\.elevatedVolume).count),
        ]
        if !moves.isEmpty {
            items.append(
                .basketBreadth(
                    moves.filter { $0 > 0 }.count, moves.filter { $0 < 0 }.count, moves.count,
                    moves.reduce(0, +) / Double(moves.count)))
        }
        if !losses.isEmpty {
            items.append(.basketRisk(threshold, losses.filter { $0 <= -Double(threshold) / 100 }.count, losses.count))
        }
        return items
    }
}

struct PortfolioCoverage: Sendable {
    let held: Set<SymbolID>
    let uncovered: Set<SymbolID>
    let largest: (SymbolID, Double)?
    let exposure: Double?
    let stress: Double?
    init(snapshot: PortfolioSnapshot, assessments: [CloseAssessment], tolerance: Int) {
        let symbols = Set(snapshot.positions.map(\.holding.symbol))
        held = symbols
        uncovered = symbols.subtracting(assessments.map(\.symbol))
        guard snapshot.hasCompleteValuation, !snapshot.hasEstimate, snapshot.totalAssets > 0,
            snapshot.positions.allSatisfy({ $0.baseMarketValue != nil })
        else {
            largest = nil
            exposure = nil
            stress = nil
            return
        }
        var amounts = [SymbolID: Decimal]()
        for row in snapshot.positions { amounts[row.holding.symbol, default: 0] += row.baseMarketValue ?? 0 }
        let weights = amounts.mapValues { NSDecimalNumber(decimal: $0 / snapshot.totalAssets).doubleValue }
        largest = weights.sorted {
            $0.value == $1.value ? $0.key.storageKey < $1.key.storageKey : $0.value > $1.value
        }.first.map { ($0.key, $0.value) }
        let atRisk = Set(assessments.filter { $0.caution(tolerance) }.map(\.symbol))
        let covered = symbols.intersection(assessments.map(\.symbol))
        let fraction = atRisk.compactMap { weights[$0] }.reduce(0, +)
        exposure = covered.isEmpty ? nil : fraction
        stress = exposure.map { -$0 * Double(tolerance) / 100 }
    }
}
