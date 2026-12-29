import Foundation

struct BasketReport: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let market: Market
    let day: String
    let members: [SymbolID]
    let generated: Date
    let remote: Bool
    let picks: [AgentReport.Selection]
}

/// Use only active daily plans explicitly selected for this market. A missing
/// close delays the batch instead of reporting a changing, biased sample.
struct BasketWork: Sendable {
    let key: String
    let basket: ResearchBasket
    let request: InsightRequest
    let revisions: [String: UUID?]
    static func prepare(_ books: [ResearchBook], grant: AgentGrant, now: Date, clock: MarketClock) async -> Self? {
        guard !Task.isCancelled, grant.valid, grant.options.portfolio == true, books.count >= 2,
            let market = books.first?.symbol.market,
            books.allSatisfy({
                $0.symbol.market == market && grant.symbols.contains($0.symbol) && $0.scope == grant.scope
            })
        else { return nil }
        let calendar = ResearchCalendar(market: market, now: now, clock: clock)
        let values = books.compactMap { CloseAssessment($0, calendar: calendar) }
        guard values.count == books.count, let basket = ResearchBasket(values, threshold: grant.options.tolerance)
        else { return nil }
        let key =
            "group." + market.rawValue + "." + basket.day + "."
            + basket.rows.map { "\($0.symbol.storageKey).\($0.revision)" }.joined(separator: ",")
        return Self(
            key: key, basket: basket, request: InsightRequest(basket: basket, style: grant.options.style, at: now),
            revisions: Dictionary(uniqueKeysWithValues: books.map { ($0.id, $0.stamp) }))
    }

    func report(_ findings: [InsightFinding]?, at date: Date) throws -> BasketReport {
        let facts = basket.facts
        let items: [AgentReport.Selection]
        if let findings {
            guard (1...3).contains(findings.count), Set(findings.map(\.id)).count == findings.count else {
                throw AnalysisFailure.invalidOutput
            }
            items = try findings.map { finding in
                guard let i = request.facts.firstIndex(of: finding.fact), let fact = facts[safe: i],
                    finding.explanation == fact.check || finding.explanation == fact.explanation
                else { throw AnalysisFailure.invalidOutput }
                return .init(signal: fact, check: finding.explanation == fact.check)
            }
        } else {
            items = facts.map { .init(signal: $0, check: true) }
        }
        return BasketReport(
            id: key, market: basket.market, day: basket.day, members: basket.rows.map(\.symbol),
            generated: date, remote: findings != nil, picks: items)
    }
}
