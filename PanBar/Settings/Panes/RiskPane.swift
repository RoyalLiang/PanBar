import SwiftUI

struct RiskPane: View {
    @Environment(\.container) private var container
    @EnvironmentObject private var refresher: QuoteRefresher
    @EnvironmentObject private var navigation: SettingsNavigation
    @State private var original: RiskBook?
    @State private var draft = RiskPolicy()
    @State private var issue: String?

    private var scope: UUID? { refresher.snapshot.portfolioID }
    private var current: RiskBook? {
        if let book = refresher.riskBook, book.scope == scope { return book }
        return original
    }
    private var unchanged: Bool { draft == original?.policy }

    var body: some View {
        Form {
            Section(L("risk.title")) {
                LabeledContent(L("performance.scope")) {
                    Text(refresher.snapshot.portfolioName ?? L("portfolio.all"))
                    if let container { PortfolioSelector(container: container) }
                }
                Text(L("risk.scope")).font(.caption).foregroundColor(.secondary)
                if let issue { Text(issue).foregroundColor(.red) }
            }
            if let book = current {
                Section(L("risk.thresholds")) {
                    rule(.security, threshold: $draft.security)
                    rule(.industry, threshold: $draft.industry)
                    rule(.drawdown, threshold: $draft.drawdown)
                    if draft.enabled.contains(.drawdown) { drawdownOptions }
                    Picker(L("risk.cooldown"), selection: $draft.cooldownMinutes) {
                        ForEach([0, 15, 30, 60, 240, 1440], id: \.self) { minutes in
                            Text(String(format: L("risk.minutes"), minutes)).tag(minutes)
                        }
                    }
                    Text(L("risk.hint")).font(.caption).foregroundColor(.secondary)
                    HStack {
                        Button(L("action.save")) { save() }.disabled(unchanged || original == nil)
                        if !unchanged {
                            Button(L("action.cancel")) { load() }
                            Text(L("risk.unsaved")).font(.caption).foregroundColor(.secondary)
                        }
                    }
                }
                if !book.policy.enabled.isEmpty {
                    Section(L("risk.live")) {
                        ForEach(RiskMetric.allCases.filter { book.policy.enabled.contains($0) }) { item in
                            live(item, book: book)
                        }
                    }
                }
                Section(L("risk.history")) {
                    if book.events.isEmpty { Text(L("risk.none")).foregroundColor(.secondary) }
                    ForEach(book.events) { event in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(event.metric.title).bold()
                                Text(event.kind.title)
                                Spacer()
                                Text(event.date.formatted()).font(.caption).foregroundColor(.secondary)
                                Button {
                                    let evidence = [event.date.formatted(), event.metric.title,
                                                    event.kind.title, event.explanation].joined(separator: " · ")
                                    navigation.noteSeed = DecisionNote(scope: scope, market: event.market ?? book.policy.market,
                                        now: Date(), evidence: evidence, sourceID: event.id.uuidString)
                                    navigation.selectedPane = .notes
                                } label: {
                                    Image(systemName: "square.and.pencil")
                                }.help(L("notes.new")).accessibilityLabel(L("notes.new"))
                            }
                            Text(verbatim: event.explanation).font(.caption).monospacedDigit()
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { load() }
    }

    private var drawdownOptions: some View {
        Group {
            Picker(L("performance.market"), selection: $draft.market) {
                ForEach(Market.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }.pickerStyle(.segmented)
            Picker(L("performance.days"), selection: $draft.length) {
                ForEach([5, 20, 60, 90], id: \.self) { n in Text(String(n)).tag(n) }
            }.pickerStyle(.segmented)
            Button(L("risk.inspect")) {
                let market = draft.market
                let index = IndexCatalog.all.first { $0.market == market }?.id ?? ""
                navigation.reviewSelection = ReviewSelection(market: market, benchmark: index, length: draft.length)
                navigation.selectedPane = .performance
            }.disabled(!unchanged)
        }
    }

    private func rule(_ metric: RiskMetric, threshold: Binding<Int>) -> some View {
        HStack {
            Toggle(metric.title, isOn: Binding(get: { draft.enabled.contains(metric) }, set: { enabled in
                if enabled { draft.enabled.insert(metric) } else { draft.enabled.remove(metric) }
            })).toggleStyle(.checkbox)
            Spacer()
            Text(verbatim: "≥ \(threshold.wrappedValue)%").monospacedDigit()
            Stepper("", value: threshold, in: 1...100).labelsHidden()
                .disabled(!draft.enabled.contains(metric))
        }
    }

    private func live(_ item: RiskMetric, book: RiskBook) -> some View {
        let evaluation = refresher.riskEvaluation
        let reading = evaluation?.scope == scope ? evaluation?.readings[item] : nil
        let state = book.states[item] ?? RiskBook.State()
        let status = state.above ? (state.notified ? L("risk.breach") : L("risk.suppressed")) : L("risk.safe")
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(item.title)
                Spacer()
                if let ratio = reading?.ratio {
                    Text(ratio.formatted(.percent.precision(.fractionLength(2)))).monospacedDigit()
                    Text(status).foregroundColor(state.above ? .orange : .secondary)
                }
            }
            if let reading, reading.ratio != nil {
                let prefix = item == .drawdown ? book.policy.market.displayName + " · " : ""
                Text(verbatim: prefix + reading.label).font(.caption).foregroundColor(.secondary)
            } else {
                Text(reading?.missing?.message ?? L("risk.wait")).font(.caption).foregroundColor(.secondary)
            }
        }
    }

    private func load() {
        guard let repo = container?.portfolios else { return }
        do {
            let value = try repo.riskBook(scope: scope)
            original = value
            draft = value.policy
            issue = nil
        } catch { issue = error.localizedDescription }
    }

    private func save() {
        guard let repo = container?.portfolios, let original, original.scope == scope, !refresher.privacyHidden else { return }
        do {
            let value = try repo.configureRisk(draft, scope: scope, replacing: original.policy)
            self.original = value
            refresher.riskPolicyChanged(value)
            if !draft.enabled.isEmpty { NotificationService.shared.requestAuthorizationIfNeeded() }
            issue = nil
        } catch { issue = error.localizedDescription }
    }
}
