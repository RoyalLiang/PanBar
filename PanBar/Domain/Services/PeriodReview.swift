import Foundation

struct ReviewSelection: Equatable, Sendable {
    static let lengths = [5, 7, 20, 30, 60, 90, 365]
    var market: Market = .a
    var benchmark = "SH000300"
    var length = 20
}

/// Compare disjoint windows of actual close observations in one market.
/// Missing sessions are never filled. A partial window cannot set a baseline.
struct PeriodReview {
    struct Window {
        let rows: [SessionReturn]
        let curve: PerformanceCurve
        var gain: Double? { curve.points.last?.cumulative }
        var excess: Double? {
            guard let point = curve.points.last, let reference = point.benchmark else { return nil }
            return point.cumulative - reference
        }
        var positive: Int { rows.filter { $0.profit > 0 }.count }
        var negative: Int { rows.filter { $0.profit < 0 }.count }
        var best: SessionReturn? { rows.max { $0.rate < $1.rate } }
        var worst: SessionReturn? { rows.min { $0.rate < $1.rate } }
        var range: String {
            guard let first = rows.first, let last = rows.last else { return "—" }
            return first.day == last.day ? first.day : first.day + " – " + last.day
        }

        init(_ rows: ArraySlice<SessionReturn>, benchmark: String) {
            self.rows = Array(rows)
            curve = PerformanceCurve(self.rows, benchmark: benchmark)
        }
    }

    let current: Window
    let previous: Window?
    let available: Int
    let required: Int

    init(_ all: [SessionReturn], scope: UUID?, selection: ReviewSelection, asOf: Date) {
        let n = min(365, max(1, selection.length))
        let lastDay = MarketClock.dateString(asOf, tz: selection.market.timeZone)
        let sessions = all.filter {
            $0.portfolioID == scope && $0.market == selection.market && $0.day <= lastDay && $0.valid
        }.sorted { $0.day < $1.day }
        current = Window(sessions.suffix(n), benchmark: selection.benchmark)
        previous = sessions.count >= 2 * n
            ? Window(sessions.dropLast(n).suffix(n), benchmark: selection.benchmark) : nil
        available = sessions.count
        required = 2 * n
    }
}
