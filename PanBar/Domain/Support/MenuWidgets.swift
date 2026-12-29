import Foundation

enum MenuWidget: String, Codable, CaseIterable, Identifiable, Sendable {
    case session, sinceClose, unrealized, value
    var id: Self { self }
    var title: String {
        switch self {
        case .session: return L("day.earnings")
        case .sinceClose: return L("summary.today")
        case .unrealized: return L("summary.allTime")
        case .value: return L("summary.totalAssets")
        }
    }
    var short: String {
        switch self {
        case .session: return L("widget.day")
        case .sinceClose: return L("compact.label.today")
        case .unrealized: return L("compact.label.allTime")
        case .value: return L("compact.label.total")
        }
    }

    static func normalized(_ order: [Self]) -> [Self] {
        var seen = Set<Self>()
        return (order + allCases).filter { seen.insert($0).inserted }
    }

    func read(_ snap: PortfolioSnapshot) -> WidgetReading {
        if self == .session {
            let day = snap.attribution.display
            let amount = day.total
            return WidgetReading(widget: self, amount: amount, estimated: amount != nil && day.hasEstimates)
        }
        let amount: Decimal
        var ratio: Double?
        switch self {
        case .sinceClose: amount = snap.todayPnL; ratio = snap.todayPnLPct
        case .unrealized: amount = snap.allTimePnL; ratio = snap.allTimePnLPct
        default: amount = snap.totalAssets
        }
        return WidgetReading(widget: self, amount: snap.hasCompleteValuation ? amount : nil,
                             estimated: snap.hasEstimate, percent: ratio)
    }
}

struct WidgetReading: Equatable, Sendable {
    let widget: MenuWidget
    let amount: Decimal?
    let estimated: Bool
    var percent: Double? = nil
    var label: String { (amount != nil && estimated ? "≈" : "") + widget.short }
    var signed: Bool { widget != .value }
}
