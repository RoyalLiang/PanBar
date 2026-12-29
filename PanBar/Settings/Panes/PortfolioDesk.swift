import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ContinuousControls: View {
    @ObservedObject var assistant: WatchAssistant
    @Binding var draft: WatchSettings
    @EnvironmentObject private var refresher: QuoteRefresher
    @Environment(\.container) private var container
    @State var relayExpanded = false
    @State private var problem: String?

    private var plan: RelayPlan {
        RelayPlan(
            symbols: assistant.settings.symbols(in: refresher.snapshot),
            settings: assistant.settings, preferences: container?.dataSourcePrefs.preferences ?? [:])
    }
    var body: some View {
        Section(L("desk.always")) {
            Toggle(
                L("desk.warn"),
                isOn: Binding(get: { draft.connectionAlerts == true }, set: { draft.connectionAlerts = $0 }))
            Toggle(L("desk.stay"), isOn: Binding(get: { draft.keepAwake == true }, set: { draft.keepAwake = $0 }))
            Text(L("desk.stayHelp")).font(.caption).foregroundColor(.secondary)
            if assistant.holdingAwake { Label(L("desk.active"), systemImage: "moon.zzz").font(.caption) }
            let health = assistant.coverage
            if !health.expected.isEmpty {
                LabeledContent(
                    L("desk.coverage"),
                    value: "\(health.expected.count-health.missing.count) / \(health.expected.count)"
                )
                .monospacedDigit()
                if health.confirmed { Text(L("desk.lost")).foregroundColor(.orange).font(.caption) }
            }
        }.disabled(!draft.monitoring)
        Section {
            DisclosureGroup(L("desk.relay"), isExpanded: $relayExpanded) {
                Text(L("desk.exportHelp")).font(.caption).foregroundColor(.secondary).fixedSize(
                    horizontal: false, vertical: true)
                HStack {
                    Button(L("desk.export")) { exportPlan() }.disabled(
                        !assistant.settings.monitoring || !plan.valid || draft != assistant.settings)
                    Spacer()
                    if let url = URL(
                        string: "https://github.com/RoyalLiang/PanBar/blob/2.8.0-rc.1/docs/MONITOR.md")
                    {
                        Link(L("desk.guide"), destination: url)
                    }
                }
                if !plan.valid || !assistant.settings.monitoring || draft != assistant.settings {
                    Text(L("desk.noPlan")).font(.caption)
                }
                if let problem { Text(verbatim: problem).font(.caption).foregroundColor(.orange) }
            }
        }
    }
    private func exportPlan() {
        let selected = plan
        let scope = refresher.snapshot.portfolioID
        guard selected.valid, !refresher.privacyHidden else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "PanBar-monitor.json"
        guard panel.runModal() == .OK, let url = panel.url, !refresher.privacyHidden,
            refresher.snapshot.portfolioID == scope
        else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(selected).write(to: url, options: .atomic)
            problem = nil
        } catch { problem = error.localizedDescription }
    }
}

struct PortfolioDesk: View {
    @ObservedObject var assistant: WatchAssistant
    @EnvironmentObject private var refresher: QuoteRefresher
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0

    var body: some View {
        let snap = refresher.snapshot
        let state = assistant.remote.ledger(snap.portfolioID)
        let active = Set(snap.positions.map(\.holding.symbol) + snap.watchlist.map(\.symbol))
        let rows = assistant.reports.filter { active.contains($0.symbol) }
        VStack(spacing: 0) {
            HStack {
                Label(L("desk.title"), systemImage: "chart.xyaxis.line").font(.headline)
                Text(snap.portfolioName ?? L("portfolio.all")).lineLimit(1)
                    .truncationMode(.middle).foregroundColor(.secondary)
                    .help(snap.portfolioName ?? L("portfolio.all"))
                Spacer()
                Button(L("history.done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(.horizontal, PaneMetrics.inset).padding(.vertical, 14)
            Picker(L("desk.title"), selection: $page) {
                Text(L("desk.total")).tag(0)
                Text(L("desk.eval")).tag(1)
                Text(L("desk.reports")).tag(2)
            }.pickerStyle(.segmented).labelsHidden().padding(.horizontal, PaneMetrics.inset).padding(.bottom, 10)
            if page == 0 {
                PortfolioBriefView(snapshot: snap, reports: rows, tolerance: state.grant?.options.tolerance ?? 8)
            } else if page == 1 {
                SignalStudyView(observations: rows.flatMap(\.study), issued: state.reports)
            } else {
                Form {
                    if (state.baskets ?? []).isEmpty { Text(L("desk.groupConsent")).foregroundColor(.secondary) }
                    ForEach(state.baskets ?? []) { item in Section { BasketReportRow(item: item) } }
                }.formStyle(.grouped)
            }
        }.frame(width: 608, height: 602)
            .onChange(of: refresher.privacyHidden) { if $0 { dismiss() } }
            .onChange(of: snap.portfolioID) { _ in dismiss() }
    }
}

struct BasketReportRow: View {
    let item: BasketReport
    @State var expanded = false
    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: item.members.map(\.code).joined(separator: " · ")).font(.caption)
                ForEach(Array(item.picks.enumerated()), id: \.offset) { _, selection in
                    Text(verbatim: selection.signal.detail).fontWeight(.medium)
                    Text(verbatim: selection.note).foregroundColor(.secondary).font(.callout)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6).textSelection(.enabled)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: item.market.displayName + " · " + L("desk.groupAI") + " · " + item.day).font(.headline)
                Text(
                    verbatim: (item.remote ? L("auto.ranked") : L("auto.fallback")) + " · "
                        + item.generated.formatted(date: .abbreviated, time: .shortened)
                ).font(.caption).foregroundColor(.secondary)
            }
        }
    }
}

struct PortfolioBriefView: View {
    let snapshot: PortfolioSnapshot
    let reports: [WatchReport]
    let tolerance: Int
    var body: some View {
        let values = reports.compactMap(\.assessment)
        let weights = PortfolioCoverage(snapshot: snapshot, assessments: values, tolerance: tolerance)
        Form {
            Section(L("desk.total")) {
                LabeledContent(
                    L("desk.samples"),
                    value: "\(weights.held.count - weights.uncovered.count) / \(weights.held.count)")
                if let (id, weight) = weights.largest {
                    LabeledContent(L("desk.largest"), value: id.code + " · " + ResearchSignal.pct(weight))
                } else if !weights.held.isEmpty {
                    Text(L("desk.noValuation")).font(.caption).foregroundColor(.secondary)
                }
                if let fraction = weights.exposure, let stress = weights.stress {
                    LabeledContent(L("desk.riskWeight"), value: ResearchSignal.pct(fraction))
                    LabeledContent(L("desk.stress") + "  −\(tolerance)%", value: ResearchSignal.pct(stress))
                    Text(L("desk.explain")).font(.caption).foregroundColor(.secondary)
                }
                if !weights.uncovered.isEmpty {
                    Text(
                        verbatim: L("desk.deferred") + " · "
                            + weights.uncovered.map(\.description).sorted().joined(separator: " · ")
                    ).font(.caption).foregroundColor(.orange)
                }
            }.monospacedDigit()
            if values.isEmpty { Text(L("desk.noDaily")).foregroundColor(.secondary) }
            ForEach(Market.allCases, id: \.self) { market in
                if let basket = ResearchBasket(values.filter { $0.symbol.market == market }, threshold: tolerance) {
                    Section(market.displayName + " · " + basket.day) {
                        ForEach(Array(basket.facts.enumerated()), id: \.offset) { _, item in
                            Text(verbatim: item.detail).monospacedDigit().help(item.explanation)
                        }
                        if !basket.risks.isEmpty {
                            Label(
                                basket.risks.map(\.code).sorted().joined(separator: " · "),
                                systemImage: "exclamationmark.triangle"
                            ).foregroundColor(.orange)
                        }
                        ForEach(reports.filter { $0.symbol.market == market && $0.assessment != nil }) { row in
                            HStack {
                                Text(verbatim: row.symbol.code).fontWeight(.medium)
                                Text(verbatim: row.headline).lineLimit(2)
                                Spacer()
                                if let count = row.tapeCount {
                                    Text(verbatim: L("desk.trades") + " \(count)").foregroundColor(.secondary)
                                }
                            }.font(.callout)
                        }
                    }
                }
            }
            Text(L("watch.caution")).font(.caption).foregroundColor(.secondary)
        }.formStyle(.grouped)
    }
}

struct SignalStudyView: View {
    let observations: [SignalObservation]
    let issued: [AgentReport]
    @State private var horizon = 5
    @State private var side = 0
    @State private var cycle = 0
    @State private var market: Market?
    @State private var remote = false
    @State private var query = ""
    private func reviewed(_ row: SignalObservation) -> Bool {
        issued.contains(where: row.reviewed)
    }
    private var filtered: [SignalObservation] {
        observations.filter { row in
            (side == 0 || (side == 1) == row.entry) && (!remote || reviewed(row))
                && (cycle == 0 || (cycle == 2) == row.weekly) && (market == nil || market == row.symbol.market)
                && (query.isEmpty || row.symbol.description.localizedCaseInsensitiveContains(query))
        }.sorted { $0.day == $1.day ? $0.id < $1.id : $0.day > $1.day }
    }
    var body: some View {
        let items = filtered
        let score = SignalObservation.score(items, horizon: horizon)
        Form {
            Section {
                HStack {
                    Picker(L("desk.eval"), selection: $side) {
                        Text(L("desk.all")).tag(0)
                        Text(L("desk.buy")).tag(1)
                        Text(L("desk.sell")).tag(2)
                    }.pickerStyle(.segmented).labelsHidden()
                    Spacer(minLength: 12)
                    Text(L("desk.period")).foregroundColor(.secondary)
                    Picker(L("desk.period"), selection: $horizon) {
                        ForEach(SignalObservation.horizons, id: \.self) { n in
                            Text("\(n) " + L("desk.periods")).tag(n)
                        }
                    }.labelsHidden().fixedSize()
                }
                HStack {
                    Picker(L("desk.cycle"), selection: $cycle) {
                        Text(L("desk.cycle")).tag(0)
                        Text(L("watch.day")).tag(1)
                        Text(L("watch.week")).tag(2)
                    }.pickerStyle(.segmented).labelsHidden()
                    Spacer(minLength: 12)
                    Picker(L("desk.market"), selection: $market) {
                        Text(L("desk.market")).tag(nil as Market?)
                        ForEach(Market.allCases, id: \.self) { tag in
                            Text(tag.displayName).tag(Optional(tag))
                        }
                    }.labelsHidden().fixedSize()
                }
                Toggle(L("desk.aiChecked"), isOn: $remote).toggleStyle(.checkbox)
                if remote { Text(L("desk.aiWindow")).font(.caption).foregroundColor(.secondary) }
                LabeledContent(
                    L("desk.rate"),
                    value: "\(score.hits) / \(score.samples)"
                        + (score.samples > 0
                            ? " · " + ResearchSignal.pct(Double(score.hits) / Double(score.samples)) : ""))
                LabeledContent(L("desk.mean"), value: score.average.map(ResearchSignal.pct) ?? "—")
                Text(L("desk.studyHelp")).font(.caption).foregroundColor(.secondary).fixedSize(
                    horizontal: false, vertical: true)
            }
            Section {
                SearchBox(title: L("desk.find"), text: $query)
                if items.isEmpty { Text(L("desk.none")).foregroundColor(.secondary) }
                ForEach(items) { row in
                    DisclosureGroup {
                        Text(
                            verbatim: L("desk.bound") + String(format: " %.3f · ", row.boundary)
                                + (row.adjusted ? L("lab.adjusted") : L("lab.raw")))
                        if let adverse = row.worstAgainst {
                            Text(verbatim: L("desk.worst") + " · " + ResearchSignal.pct(adverse))
                        }
                        if let failed = row.invalidated {
                            Text(verbatim: L("auto.failedLevel") + " · " + failed).foregroundColor(.orange)
                        }
                        if reviewed(row) { Text(L("auto.ranked")).foregroundColor(.secondary) }
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(
                                verbatim: "\(row.symbol.market.displayName) \(row.symbol.code)  ·  \(row.day)  ·  "
                                    + (row.weekly ? L("watch.week") : L("watch.day")) + "  ·  "
                                    + (row.entry ? L("desk.buy") : L("desk.sell"))
                            ).fontWeight(.medium)
                            HStack(spacing: 18) {
                                ForEach(Array(row.outcomes.enumerated()), id: \.offset) { idx, value in
                                    let label =
                                        value.value.map(ResearchSignal.pct)
                                        ?? (value == .missing ? L("desk.missing") : L("desk.pending"))
                                    Text(verbatim: "T+\(SignalObservation.horizons[idx])  " + label).fontWeight(
                                        horizon == SignalObservation.horizons[idx] ? .semibold : .regular)
                                }
                            }.font(.callout).monospacedDigit().foregroundColor(.secondary)
                        }.padding(.vertical, 3)
                    }
                }
            }
        }.formStyle(.grouped)
    }
}
