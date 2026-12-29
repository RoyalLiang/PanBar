import Foundation

enum ReviewFrequency: String, Codable, CaseIterable, Sendable {
    case both, daily, weekly

    func includes(_ period: ResearchCard.Cadence) -> Bool {
        self == .both || rawValue == period.rawValue
    }

    var title: String {
        switch self {
        case .both: return L("agent.both")
        case .daily: return L("agent.daily")
        case .weekly: return L("agent.weekly")
        }
    }
}

/// A preview contains the exact changes applied by the repository, including
/// source-level opt-outs for manually supplied observations.
struct ReviewAutomation: Sendable {
    enum Preset: String, CaseIterable, Sendable {
        case local, mainland, pause
        var title: String {
            switch self {
            case .local: return L("agent.local")
            case .mainland: return L("agent.mainland")
            case .pause: return L("agent.pause")
            }
        }
    }
    var preset = Preset.local
    var frequency = ReviewFrequency.both
    var model: LocalModel?
    var focus = AnalysisFocus.highlights
    var notify = false
    var importantOnly = false

    func applying(to original: ResearchBook) -> ResearchBook? {
        guard original.symbol.isValid else { return nil }
        var book = original
        if preset == .pause {
            guard original.automatic else { return nil }
            book.automatic = false
            return book
        }
        if preset == .mainland && !original.symbol.mainlandStock { return nil }
        let remoteData = preset == .mainland
        let bars = original.rows.isEmpty || original.status(.bars).origin != nil
        let tape = original.tape == nil || original.status(.prints).origin != nil
        let ratings = original.papers.isEmpty || original.status(.reports).origin != nil
        book.automatic = true
        book.online = remoteData && bars
        book.onDevice = model != nil
        book.notify = notify
        book.plan = ResearchPlan(
            history: remoteData ? .tencent : original.plan.history,
            trades: remoteData && tape, ratings: remoteData && ratings,
            model: model?.rawValue ?? original.plan.model, focus: focus,
            frequency: frequency, importantOnly: importantOnly)
        book.resetRankingIfNeeded(previous: original)
        return book
    }
}

extension ResearchBook {
    mutating func resetRankingIfNeeded(previous: ResearchBook) {
        if !onDevice || plan.model != previous.plan.model || plan.focus != previous.plan.focus {
            ranked = nil
            for i in cards.indices { cards[i].clearRanking() }
        }
    }

    /// No catch-up notification for an old week on a new trading day.
    var notificationCandidate: ResearchCard? {
        guard let today = latest?.day else { return nil }
        return cards.first { card in
            card.day == today && card.verified && !card.signals.isEmpty
                && (plan.frequency ?? .both).includes(card.cadence)
                && (plan.importantOnly != true || card.signals.contains { $0.priority >= 86 })
        }
    }
}
