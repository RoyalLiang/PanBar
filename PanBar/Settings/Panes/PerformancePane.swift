import SwiftUI
import Charts

struct PerformancePane: View {
    @Environment(\.container) private var container
    @EnvironmentObject private var refresher: QuoteRefresher
    @State private var sessions: [SessionReturn] = []
    @EnvironmentObject private var navigation: SettingsNavigation
    @State private var issue: String?

    private var snapshot: PortfolioSnapshot { refresher.snapshot }

    var body: some View {
        let review = PeriodReview(sessions, scope: snapshot.portfolioID, selection: navigation.reviewSelection,
                                  asOf: snapshot.asOf)
        Form {
            Section(L("performance.title")) {
                if let issue { Text(issue).foregroundColor(.red) }
                LabeledContent(L("performance.scope")) {
                    Text(snapshot.portfolioName ?? L("portfolio.all"))
                    if let container { PortfolioSelector(container: container) }
                }
                PeriodControls(selection: $navigation.reviewSelection)
                series(review.current.curve)
                Text(L("performance.explain")).font(.caption).foregroundColor(.secondary)
            }
            if !review.current.rows.isEmpty {
                PeriodSummary(review: review, selection: navigation.reviewSelection)
            }
            Section(L("performance.sectors") + " · " + snapshot.baseCurrency.rawValue) {
                ForEach(IndustryShare.distribution(snapshot)) { row in
                    HStack {
                        Text(row.id).frame(width: 95, alignment: .leading).lineLimit(1)
                        ProgressView(value: max(0, min(1, row.weight)))
                        Text(percent(row.weight)).monospacedDigit()
                    }.help(snapshot.baseCurrency.format(row.amount))
                }
                Text(L("performance.hint")).font(.caption).foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
        .task(id: refresher.performanceRevision) {
            guard let repo = container?.portfolios else { return }
            do {
                sessions = try await Task.detached { try repo.list(SessionReturn.self) }.value
                issue = nil
            } catch { issue = error.localizedDescription }
        }
    }

    @ViewBuilder private func series(_ performance: PerformanceCurve) -> some View {
        if let last = performance.points.last {
            Chart(performance.points) { point in
                LineMark(x: .value("Day", point.id), y: .value("Return", point.cumulative))
                    .foregroundStyle(by: .value("Series", L("performance.scope")))
                    .symbol(.circle)
                if let value = point.benchmark {
                    LineMark(x: .value("Day", point.id), y: .value("Return", value))
                        .foregroundStyle(by: .value("Series", L("performance.benchmark")))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .symbol(.diamond)
                }
            }.chartXAxis(.hidden).chartYAxis { AxisMarks { mark in AxisGridLine(); AxisValueLabel { if let value = mark.as(Double.self) { Text(percent(value)) } } } }
                .frame(height: 165)
            HStack {
                Text(performance.points.first?.id ?? "")
                Spacer()
                Text(last.id)
            }.font(.caption)
            Text(String(format: L("performance.coverage"), performance.matchedSessions, performance.points.count))
                .font(.caption).foregroundColor(.secondary)
        } else {
            Text(L("performance.empty")).foregroundColor(.secondary)
        }
    }

    private func percent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(2)))
    }
}
