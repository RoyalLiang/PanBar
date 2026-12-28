import SwiftUI
import Charts

struct PerformancePane: View {
    @Environment(\.container) private var container
    @EnvironmentObject private var refresher: QuoteRefresher
    private struct ReviewKey: Equatable {
        let scope: UUID?
        let selection: ReviewSelection
        let day: String
        let revision: Int
    }
    @State private var showHistory = false
    @State private var loaded: ReviewKey?
    @State private var report: PeriodReview?
    @EnvironmentObject private var navigation: SettingsNavigation
    @State private var issue: String?

    private var snapshot: PortfolioSnapshot { refresher.snapshot }

    var body: some View {
        let now = snapshot.asOf
        let selection = navigation.reviewSelection
        let key = ReviewKey(scope: snapshot.portfolioID, selection: selection,
                            day: MarketClock.dateString(now, tz: selection.market.timeZone),
                            revision: refresher.performanceRevision)
        let review = loaded == key ? report : nil
        Form {
            Section(L("performance.title")) {
                if loaded == key, let issue { Text(issue).foregroundColor(.red) }
                LabeledContent(L("performance.scope")) {
                    Text(snapshot.portfolioName ?? L("portfolio.all"))
                    if let container { PortfolioSelector(container: container) }
                }
                PeriodControls(selection: $navigation.reviewSelection)
                HStack {
                    Button { showHistory = true } label: {
                        Label(L("history.title"), systemImage: "calendar.badge.clock")
                    }
                    Button { navigation.selectedPane = .risk } label: {
                        Label(L("risk.title"), systemImage: "shield.lefthalf.filled")
                    }
                }
                if let review {
                    if let coverage = review.coverage, review.current.rows.isEmpty {
                        Text(coverage.range).font(.caption)
                        Text(String(format: L("report.coverage"), review.available, review.required))
                        if !coverage.verified { Text(L("history.unknown")).foregroundColor(.orange) }
                    }
                    series(review.current.curve)
                }
                else if loaded != key { ProgressView().controlSize(.small) }
                Text(L("performance.explain")).font(.caption).foregroundColor(.secondary)
            }
            if let review, !review.current.rows.isEmpty {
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
        .sheet(isPresented: $showHistory) {
            CloseHistorySheet(scope: key.scope, selection: key.selection)
        }
        .task(id: key) {
            guard let repo = container?.portfolios else { return }
            do {
                let rows = try await repo.recentSessions(scope: key.scope, markets: [selection.market],
                                                         through: now, limit: selection.recordLimit)
                guard !Task.isCancelled else { return }
                report = PeriodReview(rows, scope: key.scope, selection: selection, asOf: now)
                issue = nil
            } catch {
                guard !Task.isCancelled else { return }
                report = nil
                issue = error.localizedDescription
            }
            loaded = key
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
