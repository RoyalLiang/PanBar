import Foundation

enum AllocationSource: String, Sendable, Codable {
    case live, statement
}

/// Preferences deliberately exclude model destinations, prompts and credentials.
/// A saved selection never constitutes consent to contact a service.
struct ReviewPreset: Codable, Equatable, Sendable {
    let topic: InsightTopic
    let period: ReviewSelection
    let focus: AnalysisFocus
    let currency: Currency?
    let source: AllocationSource
    let categories: Set<AssetClass>
}

struct AllocationMark: Codable, Equatable, Sendable {
    let scope: UUID?
    let source: AllocationSource
    let base: Currency
    let when: Date
    let statementDay: String?
    let shares: [AssetClass:Double]
    let top: Double?

    init?(snapshot: PortfolioSnapshot, source: AllocationSource, report: AssetReport? = nil, now: Date) {
        scope = snapshot.portfolioID
        self.source = source
        base = snapshot.baseCurrency
        when = now
        let amounts: [AssetClass: Decimal]
        switch source {
        case .live:
            guard let live = AssetClass.live(snapshot), snapshot.totalAssets > 0 else { return nil }
            amounts = live
            statementDay = nil
            var groups: [SymbolID: Decimal] = [:]
            for position in snapshot.positions {
                groups[position.holding.symbol, default: 0] += position.baseMarketValue ?? 0
            }
            top = NSDecimalNumber(decimal: (groups.values.max() ?? 0) / snapshot.totalAssets).doubleValue
        case .statement:
            guard let report, report.account == scope, report.base == base, report.total != nil else { return nil }
            amounts = report.allocation
            statementDay = report.end
            top = nil
        }
        let total = amounts.values.reduce(0,+)
        guard total > 0, amounts.values.allSatisfy({ $0 >= 0 }) else { return nil }
        shares = amounts.mapValues { NSDecimalNumber(decimal: $0 / total).doubleValue }
    }

    func comparable(to old: Self) -> Bool {
        guard scope == old.scope, source == old.source, base == old.base, when >= old.when else { return false }
        if let day = statementDay, let previous = old.statementDay { return day >= previous }
        return source == .live
    }
}

struct ReviewPreferences {
    let scope: UUID?
    var defaults: UserDefaults = .standard
    private var key: String { "panbar.review.v1." + (scope?.uuidString ?? "combined") }

    var preset: ReviewPreset? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(ReviewPreset.self, from: data)
    }
    func save(_ value: ReviewPreset) throws {
        defaults.set(try JSONEncoder().encode(value), forKey: key)
    }
    func mark(_ source: AllocationSource) -> AllocationMark? {
        guard let data = defaults.data(forKey: key + "." + source.rawValue),
              let value = try? JSONDecoder().decode(AllocationMark.self, from: data),
              value.scope == scope, value.source == source else { return nil }
        return value
    }
    func save(_ mark: AllocationMark) throws {
        guard mark.scope == scope else { throw AnalysisFailure.noEvidence }
        defaults.set(try JSONEncoder().encode(mark), forKey: key + "." + mark.source.rawValue)
    }
    func clear() {
        for suffix in ["", ".live", ".statement"] { defaults.removeObject(forKey: key + suffix) }
    }
}
