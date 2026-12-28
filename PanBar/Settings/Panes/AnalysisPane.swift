import SwiftUI
import AppKit

/// A frozen, user-reviewed snapshot. Navigating away, hiding the app or
/// changing scopes invalidates even a model response that races cancellation.
struct AnalysisPane: View {
    @Environment(\.container) private var container
    @EnvironmentObject private var refresher: QuoteRefresher
    @State private var topic: InsightTopic = .profit
    @State private var model: LocalModel = .system
    @State private var request: InsightRequest?
    @State private var findings: [InsightFinding] = []
    @State private var problem: String?
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()

    var body: some View {
        Form {
            Section(L("ai.title")) {
                LabeledContent(L("performance.scope")) {
                    Text(refresher.snapshot.portfolioName ?? L("portfolio.all"))
                    if let container { PortfolioSelector(container: container) }
                }
                Picker(L("ai.topic"), selection: $topic) {
                    ForEach(InsightTopic.allCases) { Text($0.title).tag($0) }
                }
                Picker(L("ai.model"), selection: $model) {
                    ForEach(LocalModel.allCases) { Text($0.title).tag($0) }
                }
                Text(model == .system ? L("ai.appleHelp") : L("ai.ollamaHelp"))
                    .font(.caption).foregroundColor(.secondary)
                if model != .system {
                    Text(verbatim: "ollama pull " + model.rawValue).font(.body.monospaced()).textSelection(.enabled)
                }
                Text(L("ai.private")).font(.caption)
                HStack {
                    Button(L("ai.prepare")) { prepare() }.disabled(job != nil)
                    if job != nil {
                        ProgressView().controlSize(.small)
                        Button(L("action.cancel")) { reset() }
                    }
                }
                if let problem { Text(problem).foregroundColor(.secondary) }
            }
            if let request {
                Section(L("ai.snapshot") + " · " + request.timestamp.formatted()) {
                    ForEach(request.facts) { fact in
                        VStack(alignment: .leading, spacing: 4) {
                            if let symbol = fact.localSymbol {
                                Text(symbol.description).font(.caption).bold()
                            }
                            Text(verbatim: fact.modelText).textSelection(.enabled)
                        }
                    }
                    DisclosureGroup(L("ai.instructions")) {
                        Text(verbatim: request.instructions).font(.caption).textSelection(.enabled)
                    }
                    Button(L("ai.generate")) { generate(request) }
                        .disabled(job != nil || request.facts.isEmpty)
                }
            }
            if !findings.isEmpty {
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
        }
        .formStyle(.grouped)
        .onChange(of: refresher.snapshot.portfolioID) { _ in reset() }
        .onChange(of: refresher.privacyHidden) { _ in reset() }
        .onChange(of: model) { _ in reset() }
        .onChange(of: topic) { _ in reset() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notification in
            if (notification.object as? NSWindow)?.identifier?.rawValue == "PanBar.Settings" { reset() }
        }
        .onDisappear { reset() }
    }

    private func reset() {
        generation = UUID()
        job?.cancel()
        job = nil
        findings = []
        request = nil
        problem = nil
    }

    private func prepare() {
        guard let repo = container?.portfolios, !refresher.privacyHidden else { return }
        reset()
        let token = generation
        let snap = refresher.snapshot
        let chinese = Bundle.main.preferredLocalizations.first?.hasPrefix("zh") ?? true
        let selection = topic
        job = Task { @MainActor in
            defer { if token == generation { job = nil } }
            do {
                let activity = selection == .activity ? try await repo.activities(for: snap.portfolioID) : []
                let alerts = selection == .activity ? try await repo.latestAlerts() : []
                let sessions: [SessionReturn] = selection == .risk
                    ? try await Task.detached { try repo.list(SessionReturn.self) }.value : []
                guard token == generation, !Task.isCancelled, !refresher.privacyHidden else { return }
                let value = InsightRequest(snapshot: snap, topic: selection, chinese: chinese,
                                           activity: activity, triggers: alerts, sessions: sessions)
                if value.facts.isEmpty { problem = AnalysisFailure.noEvidence.localizedDescription }
                else { request = value }
            } catch { if generation == token { problem = error.localizedDescription } }
        }
    }

    private func generate(_ input: InsightRequest) {
        guard !refresher.privacyHidden, job == nil else { return }
        let token = generation
        let selectedModel = model
        problem = nil
        findings = []
        job = Task { @MainActor in
            defer { if generation == token { job = nil } }
            do {
                let result = try await selectedModel.explain(input)
                guard generation == token, !Task.isCancelled, !refresher.privacyHidden else { return }
                findings = result
            } catch {
                guard generation == token, !Task.isCancelled else { return }
                let fallback: AnalysisFailure = selectedModel == .system ? .unavailable : .localServer
                problem = ((error as? AnalysisFailure) ?? fallback).localizedDescription
            }
        }
    }
}
