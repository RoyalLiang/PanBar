import SwiftUI

struct RemoteAgentPane: View {
    @ObservedObject var assistant: WatchAssistant
    @EnvironmentObject private var refresher: QuoteRefresher
    @EnvironmentObject private var navigation: SettingsNavigation
    @State private var profile: RemoteProfile?
    @State private var options = AgentOptions()
    @State private var selected = Set<SymbolID>()
    @State private var query = ""
    @State private var confirming = false
    @State private var previewing = false
    @State private var error: String?
    @State private var initialized = false

    private var snapshot: PortfolioSnapshot { refresher.snapshot }
    private var state: AgentLedger { assistant.remote.ledger(snapshot.portfolioID) }
    private var eligible: [SymbolID] {
        let active = Set(snapshot.positions.map(\.holding.symbol) + snapshot.watchlist.map(\.symbol))
        return assistant.reports.map(\.symbol).filter(active.contains)
    }
    private var filtered: [SymbolID] {
        eligible.filter { SymbolSearch.matches(query, symbol: $0, name: snapshot.instrumentName($0)) }
    }
    private var proposed: AgentGrant? {
        guard let profile, !selected.isEmpty, selected.isSubset(of: Set(eligible)) else { return nil }
        return AgentGrant(scope: snapshot.portfolioID, symbols: selected, options: options, profile: profile)
    }

    var body: some View {
        Group {
            Section {
                HStack {
                    Label(L("auto.title"), systemImage: "sparkles").font(.headline)
                    Spacer()
                    if state.grant != nil {
                        Button(L("auto.stop"), role: .destructive) {
                            assistant.remote.revoke(snapshot.portfolioID)
                            selected = []
                            error = nil
                        }
                    }
                }
                if let saved = state.grant {
                    AgentStatus(state: state, grant: saved, remote: assistant.remote)
                    Text(verbatim: saved.symbols.map(\.code).sorted().joined(separator: " · "))
                        .font(.caption).foregroundColor(.secondary)
                } else {
                    Text(L("auto.off")).font(.callout)
                }
                Text(L("auto.scope")).font(.caption).foregroundColor(.secondary)
            }
            RemoteModelSettings(selection: $profile, preferredID: state.grant?.profileID)
            Section(L("auto.jobs")) {
                Toggle(L("auto.moves"), isOn: $options.live)
                if options.live && !assistant.settings.monitoring {
                    Text(L("auto.monitorHint")).foregroundColor(.orange).font(.caption)
                }
                Toggle(L("auto.daily"), isOn: $options.daily)
                Toggle(L("auto.weekly"), isOn: $options.weekly)
                Toggle(
                    L("desk.groupAI"),
                    isOn: Binding(get: { options.portfolio == true }, set: { options.portfolio = $0 ? true : nil }))
                if options.portfolio == true {
                    Text(L("desk.groupConsent")).font(.caption).foregroundColor(.secondary)
                    if !Dictionary(grouping: selected, by: { $0.market }).values.contains(where: { $0.count >= 2 }) {
                        Text(L("desk.two")).font(.caption).foregroundColor(.orange)
                    }
                }
                Picker(L("auto.style"), selection: $options.style) {
                    ForEach(AgentStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Stepper("\(L("auto.tolerance"))  \(options.tolerance)%", value: $options.tolerance, in: 1...30)
                Stepper("\(L("auto.cap"))  \(options.limit)", value: $options.limit, in: 1...100)
            }
            coverage
            Section {
                Text(L("auto.privacy")).font(.caption)
                HStack {
                    Button(L("auto.preview")) { previewing = true }.disabled(proposed?.valid != true)
                    Spacer()
                    Button(L("auto.review")) { confirming = true }.buttonStyle(.borderedProminent)
                        .disabled(proposed?.valid != true || (state.grant == proposed && !state.disabled))
                }
                if let error { Text(verbatim: error).foregroundColor(.orange) }
            }
            .alert(L("auto.confirm"), isPresented: $confirming) {
                Button(L("action.cancel"), role: .cancel) {}
                Button(L("auto.allow")) { authorize() }
            } message: {
                Text(verbatim: disclosure)
            }
        }
        .sheet(isPresented: $previewing) {
            if let proposed {
                AgentPreview(assistant: assistant, grant: proposed)
            }
        }
        .onAppear {
            guard !initialized else { return }
            initialized = true
            if let saved = state.grant {
                options = saved.options
                selected = saved.symbols
            }
        }
    }

    private var coverage: some View {
        Section(L("auto.targets")) {
            HStack {
                Text(verbatim: "\(selected.count) / \(eligible.count)").monospacedDigit()
                Spacer()
                Button(L("agent.title")) {
                    navigation.openPlans = true
                    navigation.selectedPane = .research
                }
                Button(L("control.clearSelection")) { selected.removeAll() }.disabled(selected.isEmpty)
            }
            if eligible.isEmpty {
                Text(L("auto.empty")).foregroundColor(.secondary).font(.callout)
            } else {
                SearchBox(title: L("control.filter"), text: $query)
                Button(L("audit.select")) { selected.formUnion(filtered) }
                    .disabled(filtered.allSatisfy(selected.contains))
                ForEach(filtered, id: \.self) { id in
                    Toggle(
                        isOn: Binding(
                            get: { selected.contains(id) },
                            set: { value in
                                if value { selected.insert(id) } else { selected.remove(id) }
                            })
                    ) {
                        Text(verbatim: id.description + "  " + snapshot.instrumentName(id))
                    }.toggleStyle(.checkbox)
                }
            }
            if !selected.isSubset(of: Set(eligible)) {
                Text(L("auto.removed")).font(.caption).foregroundColor(.orange)
                Button(L("audit.prune")) { selected.formIntersection(eligible) }
                    .disabled(assistant.reportError || eligible.isEmpty)
            }
        }
    }

    private var disclosure: String {
        guard let profile else { return "" }
        let cycles = AgentCycle.allCases.filter(options.allows).map(\.title).joined(separator: " · ")
        return [
            profile.endpoint.absoluteString, profile.model,
            snapshot.portfolioName ?? L("portfolio.all"),
            selected.map(\.description).sorted().joined(separator: ", "),
            cycles + " · " + options.style.title,
            L("auto.tolerance") + " \(options.tolerance)% · " + L("auto.cap") + " \(options.limit)",
            L("auto.privacy"),
            options.portfolio == true ? L("desk.groupConsent") : "",
            state.grant != nil && proposed != state.grant ? L("auto.replaces") : "",
        ].joined(separator: "\n")
    }

    private func authorize() {
        guard !refresher.privacyHidden, let grant = proposed else { return }
        do {
            try assistant.remote.approve(grant)
            error = nil
            refresher.reviewScheduleChanged()
        } catch { self.error = error.localizedDescription }
    }
}

private struct AgentStatus: View {
    let state: AgentLedger
    let grant: AgentGrant
    let remote: RemoteAgent
    @EnvironmentObject private var refresher: QuoteRefresher
    private var paused: Bool {
        state.disabled || refresher.isOffline || state.used(at: Date()) >= grant.options.limit
            || (state.retryAfter ?? .distantPast) > Date()
    }

    var body: some View {
        HStack {
            Image(systemName: paused ? "pause.circle" : "checkmark.circle")
                .foregroundColor(paused ? Color.orange : .green)
            Text(state.disabled ? L("auto.paused") : grant.options.style.title)
            Spacer()
            Text(verbatim: "\(L("auto.used")) \(state.used(at: Date())) / \(grant.options.limit)")
                .monospacedDigit()
        }.font(.callout)
        if let activity = remote.activity {
            HStack {
                ProgressView().controlSize(.small)
                Text(verbatim: activity)
                Spacer()
                Text(verbatim: L("audit.queued") + " " + String(remote.queueDepth)).monospacedDigit()
            }.font(.caption)
        }
        if refresher.isOffline { Text(L("auto.offline")).font(.caption).foregroundColor(.secondary) }
        if state.used(at: Date()) >= grant.options.limit {
            Text(L("auto.budget")).font(.caption).foregroundColor(.secondary)
        }
        if let problem = state.failure { Text(verbatim: problem).foregroundColor(.orange).font(.caption) }
        if let until = state.retryAfter, until > Date() {
            Text(verbatim: L("auto.retry") + " " + until.formatted(date: .abbreviated, time: .shortened))
                .font(.caption).foregroundColor(.secondary)
        }
    }
}

struct AgentReports: View {
    @ObservedObject var assistant: WatchAssistant
    let configure: () -> Void
    @EnvironmentObject private var refresher: QuoteRefresher
    @State private var showAll = false

    var body: some View {
        let snapshot = refresher.snapshot
        let state = assistant.remote.ledger(snapshot.portfolioID)
        Section {
            HStack {
                Label(L("auto.reports"), systemImage: "doc.text.magnifyingglass").font(.headline)
                Spacer()
                Button(L("watch.configure"), action: configure).controlSize(.small)
            }
            if let grant = state.grant {
                AgentStatus(state: state, grant: grant, remote: assistant.remote)
                if grant.options.live && !assistant.settings.monitoring {
                    Text(L("auto.monitorHint")).font(.caption).foregroundColor(.orange)
                }
                if let group = state.baskets?.first {
                    BasketReportRow(item: group)
                }
                if state.reports.isEmpty && (state.baskets ?? []).isEmpty && !state.disabled && !refresher.isOffline {
                    Text(
                        grant.options.daily || grant.options.weekly || grant.options.portfolio == true
                            ? L("auto.wait") : L("auto.waitLive")
                    )
                    .font(.caption).foregroundColor(.secondary)
                }
                ForEach(state.reports.prefix(showAll ? 40 : 3)) { report in
                    AgentReportRow(report: report, snapshot: snapshot)
                }
                if state.reports.count > 3 {
                    Button(showAll ? L("auto.less") : L("auto.more")) { showAll.toggle() }
                }
            } else {
                Text(L("auto.off")).font(.caption).foregroundColor(.secondary)
            }
        }
    }
}

struct AgentReportRow: View {
    let report: AgentReport
    let snapshot: PortfolioSnapshot
    @State var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: report.validation).font(.callout)
                if let range = report.range {
                    let values = String(format: "%.3f – %.3f", range.low, range.high)
                    Text(
                        verbatim: "\(L("auto.levels")) · \(range.count) · \(values) · "
                            + (range.adjusted ? L("lab.adjusted") : L("lab.raw"))
                    )
                    .monospacedDigit().font(.caption)
                }
                if let distances = report.range?.distances {
                    Text(verbatim: distances.detail).font(.caption).foregroundColor(.secondary)
                }
                if let criteria = report.range?.criteria {
                    CriteriaSummary(criteria: criteria)
                }
                if let retest = report.retest {
                    Text(verbatim: L("auto.retest") + " · " + retest.detail).font(.callout)
                        .foregroundColor(retest.invalidated == nil ? Color.secondary : .orange)
                }
                if let conflict = report.counterpoint, !report.sections.contains(where: { $0.signal == conflict }) {
                    Text(verbatim: L("auto.conflict") + " · " + conflict.detail).font(.callout).foregroundColor(
                        .orange)
                }
                if let risk = report.riskSummary {
                    Label(
                        risk,
                        systemImage: report.breached ? "exclamationmark.triangle" : "chart.line.downtrend.xyaxis"
                    )
                    .font(.callout).foregroundColor(report.breached ? Color.orange : .secondary)
                }
                if let impact = report.impact(snapshot) { Text(verbatim: impact).font(.callout) }
                ForEach(Array(report.sections.enumerated()), id: \.offset) { _, pick in
                    let headline =
                        report.counterpoint == pick.signal
                        ? L("auto.conflict") + " · " + pick.signal.detail : pick.signal.detail
                    Text(verbatim: headline).fontWeight(.medium)
                        .foregroundColor(report.counterpoint == pick.signal ? Color.orange : .primary)
                    Text(verbatim: pick.note).font(.callout).foregroundColor(.secondary)
                }
                if report.day.isEmpty {
                    Text(L("auto.liveOnly")).font(.caption).foregroundColor(.orange)
                } else {
                    Text(verbatim: "\(report.style.title) · \(L("auto.basis")) \(report.day) · v\(report.revision)")
                        .font(.caption).foregroundColor(.secondary)
                }
                Text(L("watch.caution")).font(.caption).foregroundColor(.secondary)
            }.padding(.vertical, 6).textSelection(.enabled)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(
                    verbatim:
                        "\(report.symbol.code)  \(snapshot.instrumentName(report.symbol)) · \(report.cycle.title)"
                )
                .font(.headline).lineLimit(1)
                Text(verbatim: report.summary).font(.callout)
                Text(
                    verbatim: (report.remote ? L("auto.ranked") : L("auto.fallback")) + " · "
                        + report.generated.formatted(date: .abbreviated, time: .shortened)
                ).font(.caption).foregroundColor(.secondary)
            }
        }
    }
}

/// Local checks stay visible even if the remote service omits a counterpoint.
private struct CriteriaSummary: View {
    let criteria: CandleCriteria

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(L("criteria.title")).fontWeight(.medium)
            let ratio = criteria.volumeRatio.map { String(format: "%.2f×", $0) } ?? "—"
            Text(
                verbatim: "MA5 / MA\(criteria.periods) − 1 = " + ResearchSignal.pct(criteria.meanSpread)
                    + "   ·   " + CandleCriteria.volumeTitle(periods: criteria.periods) + " " + ratio
            )
            .monospacedDigit().foregroundColor(.secondary)
            line(L("criteria.entry"), criteria.entryGaps)
            line(L("criteria.exit"), criteria.exitGaps)
        }.font(.caption).fixedSize(horizontal: false, vertical: true)
    }

    private func line(_ title: String, _ gaps: [String]) -> some View {
        let status = gaps.isEmpty ? L("criteria.met") : gaps.joined(separator: " · ")
        return Text(verbatim: title + "   " + status)
            .foregroundColor(gaps.isEmpty ? Color.primary : Color.secondary)
    }
}
