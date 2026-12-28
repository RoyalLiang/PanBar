import Foundation

struct ReviewSelection: Codable, Equatable, Sendable {
    static let lengths = [5, 7, 20, 30, 60, 90, 365]
    var market: Market = .a
    var benchmark = "SH000300"
    var length = 20
    var interval: ReviewInterval = .samples
    var recordLimit: Int { interval == .samples ? 2 * min(365, max(1, length)) : 93 }
}

/// Compare disjoint windows of actual close observations in one market.
/// Missing sessions are never filled. A partial window cannot set a baseline.
struct PeriodReview {
    struct Drawdown {
        let peak: String?
        let trough: String
        let recovery: String?
        let atEnd: Double
        var gainToPeak: Double? {
            guard atEnd > 0, atEnd < 1 else { return nil }
            return atEnd / (1 - atEnd)
        }

        init?(_ curve: PerformanceCurve) {
            let points = curve.points
            // A return to the same compounded value can differ by a few ulps.
            let tolerance = 1e-12
            guard let bottom = points.firstIndex(where: { $0.drawdown == curve.maxDrawdown }),
                  curve.maxDrawdown > tolerance, let last = points.last else { return nil }
            peak = points[..<bottom].last { $0.drawdown <= tolerance }?.id
            trough = points[bottom].id
            recovery = points.dropFirst(bottom + 1).first { $0.drawdown <= tolerance }?.id
            atEnd = last.drawdown <= tolerance ? 0 : last.drawdown
        }
    }

    struct Window {
        let rows: [SessionReturn]
        let curve: PerformanceCurve
        let drawdown: Drawdown?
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
            drawdown = Drawdown(curve)
        }
    }

    let coverage: ReportCoverage?
    let priorCoverage: ReportCoverage?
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
        coverage = ReportCoverage.window(selection, at: asOf, prior: false)
        priorCoverage = ReportCoverage.window(selection, at: asOf, prior: true)
        if let coverage, let priorCoverage {
            let now = sessions.filter(coverage.contains)
            let old = sessions.filter(priorCoverage.contains)
            current = Window(now[...], benchmark: selection.benchmark)
            previous = coverage.complete(now) && priorCoverage.complete(old)
                ? Window(old[...], benchmark: selection.benchmark) : nil
            available = now.count
            required = coverage.expected.count
            return
        }
        current = Window(sessions.suffix(n), benchmark: selection.benchmark)
        previous = sessions.count >= 2 * n
            ? Window(sessions.dropLast(n).suffix(n), benchmark: selection.benchmark) : nil
        available = sessions.count
        required = 2 * n
    }
}
