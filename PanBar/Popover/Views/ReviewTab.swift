import SwiftUI

struct ReviewTab: View {
    let snapshot: PortfolioSnapshot

    @State private var section = 0

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $section) {
                Text(L("activity.profit")).tag(0)
                Text(L("activity.title")).tag(1)
            }.labelsHidden().pickerStyle(.segmented).padding(.horizontal, 14).padding(.top, 8)
            if section == 1 {
                ActivityFeed(scope: snapshot.portfolioID).id(snapshot.portfolioID)
            } else {
                breakdown(snapshot.attribution.display)
            }
        }
    }

    private func breakdown(_ day: DayAttribution) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(L("day.earnings")).font(.headline)
                    Spacer()
                    Text(day.total.map { (day.hasEstimates ? "≈" : "") + snapshot.baseCurrency.format($0) } ?? "—")
                        .font(.headline).monospacedDigit()
                }
                AdaptiveActions {
                    Button(L("lab.title")) { SettingsWindowController.shared.show(pane: .research) }
                    Button(L("performance.title")) { SettingsWindowController.shared.show(pane: .performance) }
                    Button { SettingsWindowController.shared.show(pane: .analysis) } label: {
                        Label(L("ai.title"), systemImage: "sparkles")
                    }
                }.controlSize(.small)
                Text(L("day.explain")).font(.caption).foregroundColor(.secondary)
                if day.hasEstimates {
                    Label(L("day.estimateHint"), systemImage: "clock")
                        .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if day.days.count > 1 { Text(L("day.several")).font(.caption) }
                ForEach(day.gaps.keys.sorted { $0.storageKey < $1.storageKey }, id: \.self) { symbol in
                    Label(symbol.code + " · " + (day.gaps[symbol]?.message ?? ""), systemImage: "exclamationmark.triangle")
                        .foregroundColor(.orange).font(.caption)
                }
                if day.rows.isEmpty && day.gaps.isEmpty {
                    Text(L("day.empty")).foregroundColor(.secondary)
                }
                if !day.rows.isEmpty {
                    Text(L("day.top")).font(.subheadline.bold())
                    ForEach(Array(day.rows.prefix(3))) { row in contribution(row) }
                    if day.rows.count > 3 {
                        DisclosureGroup(L("day.more")) {
                            ForEach(Array(day.rows.dropFirst(3))) { row in contribution(row) }
                        }
                    }
                }
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func contribution(_ row: DayContribution) -> some View {
        let native = row.id.market.defaultCurrency
        return DisclosureGroup {
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent(L("day.opening"), value: native.format(row.opening))
                LabeledContent(L("day.ending"), value: native.format(row.ending))
                LabeledContent(L("day.buys"), value: native.format(row.buys))
                LabeledContent(L("day.sells"), value: native.format(row.sales))
                LabeledContent(L("day.dividends"), value: native.format(row.dividends))
                LabeledContent(L("day.fees"), value: native.format(row.fees))
                LabeledContent(L("day.earnings"), value: native.format(row.profit))
                if let date = row.quotedAt {
                    Text((row.source?.displayName ?? row.id.market.displayName) + " · " +
                         date.formatted(date: .abbreviated, time: .standard)).foregroundColor(.secondary)
                }
            }.font(.caption).monospacedDigit().padding(.vertical, 5)
        } label: {
            HStack {
                Text(row.id.code).fontWeight(.medium)
                Text(row.day).font(.caption).foregroundColor(.secondary)
                Spacer()
                Text((row.estimated ? "≈" : "") + (row.converted.map { snapshot.baseCurrency.format($0) } ?? native.format(row.profit)))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
            }
        }
    }
}
