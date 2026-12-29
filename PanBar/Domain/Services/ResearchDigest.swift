import Foundation

struct RollingReview {
    let five, twenty, drawdown, volatility: Double

    /// Twenty returns require 21 consecutive, verified exchange closes.
    init?(_ series: ResearchSeries) {
        guard series.dailyStats.count >= 21 else { return nil }
        let closes = series.daily.suffix(21).compactMap { $0.bar?.close }
        guard closes.count == 21 else { return nil }
        five = closes[20] / closes[15] - 1
        twenty = closes[20] / closes[0] - 1
        var peak = closes[0]
        var low = 0.0
        var changes = [Double]()
        for i in 1...20 {
            peak = max(peak, closes[i])
            low = min(low, closes[i] / peak - 1)
            changes.append(closes[i] / closes[i - 1] - 1)
        }
        drawdown = low
        let mean = changes.reduce(0, +) / 20
        let deviations = changes.reduce(0.0) { sum, change in
            let delta = change - mean
            return sum + delta * delta
        }
        let variance = deviations / 19.0
        volatility = sqrt(variance * 252)
    }
}

extension ResearchSignal {
    /// Used only for the offline summary, not as a price forecast or trading score.
    var priority: Int {
        switch self {
        case .setup: return 105
        case .mismatch, .divergence: return 100
        case .prints(_, _, _, true): return 95
        case .reports(_, let p, let n, let up, let down) where (p > 0 && n > 0) || up + down > 0: return 90
        case .windowRisk(let loss, _) where loss <= -0.1: return 88
        case .ratingShift(_, _, _, let shift) where abs(shift) >= 0.2: return 87
        case .volume(let v) where v >= 2: return 86
        case .excess: return 82
        case .concentration(_, let share, _) where share >= 0.5: return 80
        case .day, .week, .horizons: return 75
        case .reports, .portfolio, .prints: return 70
        default: return 50
        }
    }
}

extension ResearchCard {
    var rulePicks: [Int] {
        let order = signals.indices.sorted { i, j in
            let a = signals[i].priority
            let b = signals[j].priority
            return a == b ? i < j : a > b
        }
        var result = [Int]()
        for index in order where !result.contains(where: { signals[$0].topic == signals[index].topic }) {
            result.append(index)
            if result.count == 3 { break }
        }
        return result
    }

    mutating func clearRanking() {
        highlights = []
        checks = nil
        modelID = nil
        rankingAttempt = nil
    }
}

protocol ReviewRanker: Sendable {
    func rank(_ request: InsightRequest, with model: LocalModel) async throws -> [InsightFinding]
}

struct DeviceReviewRanker: ReviewRanker {
    func rank(_ request: InsightRequest, with model: LocalModel) async throws -> [InsightFinding] {
        try await model.explain(request)
    }
}

extension ResearchBook {
    /// At most one daily and one weekly inference per cycle. A failed model
    /// does not invalidate local evidence, and can be retried after six hours.
    func rankedCards(now: Date, using ranker: any ReviewRanker) async throws -> Self {
        guard onDevice && automatic, let model = LocalModel(rawValue: plan.model) else { return self }
        var updated = self
        for cadence in [ResearchCard.Cadence.daily, .weekly] where (plan.frequency ?? .both).includes(cadence) {
            try Task.checkCancellation()
            guard let i = cards.firstIndex(where: { $0.cadence == cadence }) else { continue }
            var card = cards[i]
            guard card.verified, !card.signals.isEmpty, card.highlights.isEmpty else { continue }
            if let tried = card.rankingAttempt, now.timeIntervalSince(tried) < 21_600 { continue }
            let input = InsightRequest(
                research: ResearchEvidence(card, symbol: symbol),
                chinese: Locale.preferredLanguages.first?.hasPrefix("zh") == true, at: now)
            let preview = input.selecting(Set(input.facts.map(\.id)), focus: plan.focus)
            card.rankingAttempt = now
            do {
                let results = try await ranker.rank(preview, with: model)
                var checks = [Int]()
                for result in results.prefix(3) {
                    guard let index = input.facts.firstIndex(of: result.fact), card.signals.indices.contains(index),
                        !card.highlights.contains(index)
                    else { continue }
                    let signal = card.signals[index]
                    if result.explanation == signal.check {
                        checks.append(index)
                    } else if plan.focus == .verify || result.explanation != signal.explanation {
                        continue
                    }
                    card.highlights.append(index)
                }
                if !card.highlights.isEmpty {
                    card.modelID = model.rawValue
                    card.checks = checks
                }
            } catch is CancellationError { throw CancellationError() } catch
            { /* The rule summary remains available even without a model. */  }
            try Task.checkCancellation()
            updated.cards[i] = card
        }
        return updated
    }
}
