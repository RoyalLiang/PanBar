import SwiftUI
import AppKit

/// The remote approval belongs to exactly one reviewed preview and destination.
private struct RemoteApproval: Identifiable {
    let id: UUID
    let profile: RemoteProfile
    let input: InsightRequest
    let scope: UUID?
}

struct AnalysisPane: View {
    @Environment(\.container) private var container
    @EnvironmentObject private var refresher: QuoteRefresher
    @EnvironmentObject private var navigation: SettingsNavigation
    @State private var cashCurrency: Currency?
    @State private var remote = false
    @State private var profile: RemoteProfile?
    @State private var model: LocalModel = .system
    @State private var request: InsightRequest?
    @State private var chosen = Set<String>()
    @State private var focus: AnalysisFocus = .highlights
    @State private var findings: [InsightFinding] = []
    @State private var problem: String?
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var approval: RemoteApproval?
    @State private var scope: UUID?

    var body: some View {
        Form {
            options
            if remote {
                RemoteModelSettings(selection: $profile).disabled(job != nil)
            }
            Section {
                Text(remote ? L("remote.privacy") : L("ai.private")).font(.caption)
                HStack {
                    Button(L("ai.prepare")) { prepare() }.disabled(job != nil)
                    if job != nil {
                        ProgressView().controlSize(.small)
                        Button(L("action.cancel")) { reset() }
                    }
                }
                if let problem { Text(problem).foregroundColor(.secondary) }
            }
            if let request { preview(request) }
            if !findings.isEmpty { results }
        }
        .formStyle(.grouped)
        .alert(item: $approval, content: confirmation)
        .onChange(of: refresher.snapshot.portfolioID) { _ in reset() }
        .onChange(of: refresher.privacyHidden) { _ in close() }
        .onChange(of: navigation.analysisTopic) { _ in reset() }
        .onChange(of: navigation.reviewSelection) { _ in reset() }
        .onChange(of: cashCurrency) { _ in reset() }
        .onChange(of: remote) { enabled in
            if !enabled { profile = nil }
            reset()
        }
        .onChange(of: profile) { _ in reset() }
        .onChange(of: model) { _ in reset() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notification in
            if (notification.object as? NSWindow)?.identifier?.rawValue == "PanBar.Settings" { close() }
        }
        .onDisappear { close() }
    }

    private var options: some View {
        Section(L("ai.title")) {
            LabeledContent(L("performance.scope")) {
                Text(refresher.snapshot.portfolioName ?? L("portfolio.all"))
                if let container { PortfolioSelector(container: container) }
            }
            Picker(L("ai.topic"), selection: $navigation.analysisTopic) {
                ForEach(InsightTopic.allCases) { Text($0.title).tag($0) }
            }
            if navigation.analysisTopic == .period { PeriodControls(selection: $navigation.reviewSelection) }
            if navigation.analysisTopic == .cash {
                Picker(L("cash.currency"), selection: Binding(get: {
                    cashCurrency ?? refresher.snapshot.baseCurrency
                }, set: { cashCurrency = $0 })) {
                    ForEach(Currency.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Text(L("cash.aiInfo")).font(.caption).foregroundColor(.secondary)
            }
            Picker(L("ai.destination"), selection: $remote) {
                Text(L("ai.local")).tag(false)
                Text(L("remote.title")).tag(true)
            }.pickerStyle(.segmented)
            if !remote {
                Picker(L("ai.model"), selection: $model) {
                    ForEach(LocalModel.allCases) { Text($0.title).tag($0) }
                }
                Text(model == .system ? L("ai.appleHelp") : L("ai.ollamaHelp"))
                    .font(.caption).foregroundColor(.secondary)
                if model != .system {
                    Text(verbatim: "ollama pull " + model.rawValue).font(.body.monospaced()).textSelection(.enabled)
                }
            }
        }
    }

    private func preview(_ source: InsightRequest) -> some View {
        let input = source.selecting(chosen, focus: focus)
        return Section(L("ai.snapshot") + " · " + source.timestamp.formatted()) {
            if let range = source.localRange { Text(range).font(.caption).foregroundColor(.secondary) }
            if source.partialPeriod { Text(L("report.partial")).font(.caption).foregroundColor(.orange) }
            Picker(L("ai.focus"), selection: $focus) {
                ForEach(AnalysisFocus.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented)
            HStack {
                Text(String(format: L("ai.selected"), input.facts.count, source.facts.count))
                Spacer()
                Button(chosen.count == source.facts.count ? L("ai.unselect") : L("ai.select")) {
                    chosen = chosen.count == source.facts.count ? [] : Set(source.facts.map(\.id))
                }
            }
            ForEach(source.facts) { fact in
                Toggle(isOn: included(fact.id)) {
                    VStack(alignment: .leading, spacing: 4) {
                        if let symbol = fact.localSymbol {
                            Text(verbatim: symbol.description).font(.caption).bold()
                        }
                        Text(verbatim: fact.modelText).textSelection(.enabled)
                    }
                }.toggleStyle(.checkbox)
            }
            DisclosureGroup(L("ai.reviewPrompt")) {
                Text(verbatim: input.instructions).font(.caption).textSelection(.enabled)
                Text(verbatim: input.prompt).font(.caption.monospaced()).textSelection(.enabled)
            }
            Button(remote ? L("remote.review") : L("ai.generate")) {
                guard !refresher.privacyHidden, scope == refresher.snapshot.portfolioID else { reset(); return }
                if remote {
                    guard let profile else { return }
                    approval = RemoteApproval(id: generation, profile: profile, input: input, scope: scope)
                } else {
                    generate(input, using: nil)
                }
            }.disabled(input.facts.isEmpty || (remote && profile == nil))
        }
        .disabled(job != nil)
        .onChange(of: focus) { _ in clearResponse() }
        .onChange(of: chosen) { _ in clearResponse() }
    }

    private func included(_ id: String) -> Binding<Bool> {
        Binding(get: { chosen.contains(id) }, set: { value in
            if value { chosen.insert(id) } else { chosen.remove(id) }
        })
    }

    private var results: some View {
        Section(L("ai.findings")) {
            ForEach(findings) { finding in
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: finding.explanation).textSelection(.enabled)
                    Text(verbatim: (finding.fact.localSymbol.map { $0.code + " · " } ?? "") + finding.fact.modelText)
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            Text(L("ai.disclaimer")).font(.caption).foregroundColor(.secondary)
            Button(L("ai.clear")) { reset() }
        }
    }

    private func confirmation(_ action: RemoteApproval) -> SwiftUI.Alert {
        let destination = action.profile.endpoint.absoluteString + "\n" + action.profile.model
        let detail = String(format: L("remote.confirmHelp"), action.input.facts.count)
        return SwiftUI.Alert(title: Text(L("remote.confirm")), message: Text(verbatim: destination + "\n\n" + detail),
                     primaryButton: .default(Text(L("remote.send"))) {
            guard remote, action.id == generation, profile == action.profile, scope == action.scope,
                  action.scope == refresher.snapshot.portfolioID, action.input.focus == focus,
                  Set(action.input.facts.map(\.id)) == chosen else { return }
            generate(action.input, using: action.profile)
        }, secondaryButton: .cancel())
    }

    private func clearResponse() {
        approval = nil
        findings = []
        problem = nil
    }

    private func close() {
        reset()
        remote = false
        profile = nil
    }

    private func reset() {
        generation = UUID()
        job?.cancel()
        job = nil
        clearResponse()
        request = nil
        scope = nil
        chosen = []
    }

    private func prepare() {
        guard let repo = container?.portfolios, !refresher.privacyHidden else { return }
        reset()
        let token = generation
        let snap = refresher.snapshot
        let chinese = Bundle.main.preferredLocalizations.first?.hasPrefix("zh") ?? true
        let selection = navigation.analysisTopic
        let period = navigation.reviewSelection
        let currency = cashCurrency ?? snap.baseCurrency
        job = Task { @MainActor in
            defer { if token == generation { job = nil } }
            guard token == generation, !Task.isCancelled, !refresher.privacyHidden else { return }
            do {
                let activity = selection == .activity ? try await repo.activities(for: snap.portfolioID) : []
                let alerts = selection == .activity ? try await repo.latestAlerts() : []
                let sessions: [SessionReturn]
                var cash: CashReport?
                switch selection {
                case .cash:
                    guard let account = snap.portfolioID else { problem = L("cash.select"); return }
                    let ledger = try await repo.cashLedger(account: account, currency: currency)
                    cash = CashReport(ledger)
                    sessions = []
                case .period:
                    sessions = try await repo.recentSessions(scope: snap.portfolioID, markets: [period.market],
                                                             through: snap.asOf, limit: period.recordLimit)
                case .risk:
                    sessions = try await repo.recentSessions(scope: snap.portfolioID, markets: Market.allCases,
                                                             through: snap.asOf, limit: 30)
                default: sessions = []
                }
                guard token == generation, !Task.isCancelled, !refresher.privacyHidden else { return }
                let value = InsightRequest(snapshot: snap, topic: selection, chinese: chinese,
                                           activity: activity, triggers: alerts, sessions: sessions, period: period, cash: cash)
                guard !value.facts.isEmpty else {
                    if selection == .cash { problem = L("cash.aiMissing") }
                    else if selection == .period { problem = L("performance.empty") }
                    else { problem = AnalysisFailure.noEvidence.localizedDescription }
                    return
                }
                scope = snap.portfolioID
                chosen = Set(value.facts.map(\.id))
                request = value
            } catch { if generation == token { problem = error.localizedDescription } }
        }
    }

    private func generate(_ input: InsightRequest, using service: RemoteProfile?) {
        guard !refresher.privacyHidden, job == nil, !input.facts.isEmpty,
              scope == refresher.snapshot.portfolioID, remote == (service != nil) else { return }
        let token = generation
        let selectedModel = model
        clearResponse()
        job = Task { @MainActor in
            defer { if generation == token { job = nil } }
            do {
                guard generation == token, !refresher.privacyHidden, scope == refresher.snapshot.portfolioID else { return }
                let result: [InsightFinding]
                if let service {
                    result = try await RemoteAnalysisClient().explain(input, using: service)
                } else {
                    result = try await selectedModel.explain(input)
                }
                guard generation == token, !Task.isCancelled, !refresher.privacyHidden else { return }
                findings = result
            } catch {
                guard generation == token, !Task.isCancelled else { return }
                let fallback: AnalysisFailure = selectedModel == .system ? .unavailable : .localServer
                problem = (error as? RemoteFailure)?.localizedDescription ??
                    ((error as? AnalysisFailure) ?? fallback).localizedDescription
            }
        }
    }
}
