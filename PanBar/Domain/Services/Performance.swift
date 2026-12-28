import Foundation

/// Native-currency close observations. No zero-return days or prices are interpolated.
struct SessionReturn: Codable, Identifiable, Sendable, Equatable {
    let portfolioID: UUID?
    let market: Market
    let day: String
    let profit: Decimal
    let capital: Decimal
    var benchmarks: [String: Double]
    var revisions: [SessionRevision]? = nil
    var isManual: Bool { revisions?.isEmpty == false }
    static func prefix(scope: UUID?, market: Market) -> String {
        (scope?.uuidString ?? "all") + "." + market.rawValue + "."
    }
    var id: String { Self.prefix(scope: portfolioID, market: market) + day }
    var rate: Double { capital > 0 ? NSDecimalNumber(decimal: profit / capital).doubleValue : 0 }
    var valid: Bool {
        capital > 0 && rate.isFinite && rate >= -1 &&
        day.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil &&
        benchmarks.allSatisfy { $0.value.isFinite && $0.value >= -1 }
    }

    static func observations(_ snapshot: PortfolioSnapshot, indices: [IndexQuote], clock: MarketClock) -> [Self] {
        let now = snapshot.asOf
        let groups = Dictionary(grouping: snapshot.attribution.rows, by: { $0.id.market })
        return groups.compactMap { market, rows in
            guard clock.status(market, at: now) == .closed,
                  let day = rows.first?.day, day == clock.sessionDay(market, at: now),
                  rows.allSatisfy({ $0.day == day }),
                  !snapshot.attribution.gaps.contains(where: { $0.key.market == market && $0.value != .fx })
            else { return nil }
            let close = clock.referenceClose(market, at: now)
            var references: [String: Double] = [:]
            for index in indices where index.descriptor.market == market && !index.isCached {
                guard let sourceTime = index.quotedAt, MarketClock.matchesClose(sourceTime, market: market, close: close),
                      sourceTime <= now.addingTimeInterval(60),
                      MarketClock.dateString(sourceTime, tz: market.timeZone) == day,
                      index.changePct.isFinite, index.changePct >= -1 else { continue }
                references[index.id] = index.changePct
            }
            let result = Self(portfolioID: snapshot.portfolioID, market: market, day: day,
                              profit: rows.map(\.profit).reduce(0,+), capital: rows.map(\.capital).reduce(0,+),
                              benchmarks: references)
            return result.valid ? result : nil
        }
    }
}

struct PerformanceCurve {
    struct Point: Identifiable {
        let id: String
        let cumulative: Double
        let benchmark: Double?
        let drawdown: Double
    }
    let points: [Point]
    let maxDrawdown: Double
    let matchedSessions: Int

    init(_ raw: [SessionReturn], benchmark: String) {
        let sessions = raw.filter(\.valid).sorted { $0.day < $1.day }
        let matched = sessions.filter { $0.benchmarks[benchmark] != nil }.count
        var wealth = 1.0, peak = 1.0, reference = 1.0, largestLoss = 0.0
        var series: [Point] = []
        for session in sessions {
            let next = wealth * (1 + session.rate)
            guard next.isFinite else { break }
            wealth = next
            peak = max(wealth, peak)
            let drawdown = 1 - wealth / peak
            largestLoss = max(largestLoss, drawdown)
            // Do not combine returns from unequal sets of trading days.
            var compared: Double?
            if matched == sessions.count, let change = session.benchmarks[benchmark] {
                reference *= 1 + change
                if reference.isFinite { compared = reference - 1 }
            }
            series.append(Point(id: session.day, cumulative: wealth - 1, benchmark: compared, drawdown: drawdown))
        }
        points = series
        maxDrawdown = largestLoss
        matchedSessions = matched
    }
}

struct IndustryShare: Identifiable, Equatable {
    let id: String
    let amount: Decimal
    let weight: Double

    static func distribution(_ snapshot: PortfolioSnapshot) -> [Self] {
        guard snapshot.hasCompleteValuation, !snapshot.hasEstimate, snapshot.totalAssets > 0 else { return [] }
        var groups: [String: Decimal] = [:]
        for row in snapshot.positions {
            let label = row.holding.industry?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            groups[label.isEmpty ? L("performance.unassigned") : label, default: 0] += row.baseMarketValue ?? 0
        }
        return groups.map { label, amount in
            Self(id: label, amount: amount,
                 weight: NSDecimalNumber(decimal: amount / snapshot.totalAssets).doubleValue)
        }.sorted { $0.amount == $1.amount ? $0.id < $1.id : $0.amount > $1.amount }
    }
}
