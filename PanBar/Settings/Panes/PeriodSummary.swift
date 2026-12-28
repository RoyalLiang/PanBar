import SwiftUI

struct PeriodControls: View {
    @Binding var selection: ReviewSelection
    private var indices: [IndexDescriptor] { IndexCatalog.all.filter { $0.market == selection.market } }

    var body: some View {
        Picker(L("performance.market"), selection: Binding(get: { selection.market }, set: { market in
            let first = IndexCatalog.all.first { $0.market == market }
            selection = ReviewSelection(market: market, benchmark: first?.id ?? "", length: selection.length)
        })) {
            ForEach(Market.allCases, id: \.self) { Text($0.displayName).tag($0) }
        }.pickerStyle(.segmented)
        Picker(L("performance.benchmark"), selection: $selection.benchmark) {
            ForEach(indices) { Text($0.displayName).tag($0.id) }
        }
        Picker(L("performance.days"), selection: $selection.length) {
            ForEach(ReviewSelection.lengths, id: \.self) { Text(String($0)).tag($0) }
        }.pickerStyle(.segmented)
    }
}

struct PeriodSummary: View {
    @EnvironmentObject private var navigation: SettingsNavigation
    let review: PeriodReview
    let selection: ReviewSelection
    private var window: PeriodReview.Window { review.current }
    private var prior: PeriodReview.Window? { review.previous }

    var body: some View {
        Section(L("period.title")) {
            LabeledContent(L("period.current"), value: window.range)
            if let prior {
                LabeledContent(L("period.previous"), value: prior.range)
            } else {
                Text(String(format: L("period.short"), review.available, review.required))
                    .font(.caption).foregroundColor(.secondary)
            }
            comparison
            if prior != nil {
                Text(L("period.pointsHint")).font(.caption).foregroundColor(.secondary)
            }
            Text(String(format: L("period.gains"), window.rows.count, window.positive, window.negative,
                        window.rows.count - window.positive - window.negative))
            if let best = window.best, let worst = window.worst, window.rows.count > 1 {
                LabeledContent(L("period.best"), value: best.day + "  ·  " + percent(best.rate))
                LabeledContent(L("period.worst"), value: worst.day + "  ·  " + percent(worst.rate))
            }
            DisclosureGroup(L("period.detail")) {
                LazyVStack(spacing: 6) {
                    ForEach(window.rows.reversed()) { row in
                        HStack {
                            Text(verbatim: row.day)
                            Spacer()
                            Text(selection.market.defaultCurrency.format(row.profit))
                            Text(percent(row.rate)).frame(minWidth: 65, alignment: .trailing)
                        }.monospacedDigit().font(.caption)
                    }
                }
            }
            Button {
                navigation.analysisTopic = .period
                navigation.selectedPane = .analysis
            } label: {
                Label(L("period.explain"), systemImage: "sparkles")
            }
        }
    }

    private var comparison: some View {
        Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 8) {
            GridRow {
                Text(L("period.metric")).gridColumnAlignment(.leading)
                Text(L("period.current"))
                if prior != nil {
                    Text(L("period.previous"))
                    Text(L("period.delta"))
                }
            }.font(.caption).foregroundColor(.secondary)
            metric(L("performance.return"), window.gain, prior?.gain)
            metric(L("performance.drawdown"), window.curve.maxDrawdown, prior?.curve.maxDrawdown)
            metric(L("performance.benchmark"), window.curve.points.last?.benchmark, prior?.curve.points.last?.benchmark)
            metric(L("period.excess"), window.excess, prior?.excess, isSpread: true)
        }.monospacedDigit().frame(maxWidth: .infinity, alignment: .leading)
    }

    private func metric(_ label: String, _ current: Double?, _ previous: Double?, isSpread: Bool = false) -> some View {
        GridRow {
            Text(label)
            Text(display(current, points: isSpread))
            if prior != nil {
                Text(display(previous, points: isSpread))
                if let current, let previous {
                    Text(display(current - previous, points: true))
                } else { Text("—") }
            }
        }
    }

    private func display(_ value: Double?, points: Bool) -> String {
        guard let value else { return "—" }
        return points ? String(format: "%+.2f", value * 100) : percent(value)
    }

    private func percent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(2)))
    }
}
