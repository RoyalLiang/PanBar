import SwiftUI

extension PortfolioSnapshot {
    func instrumentName(_ symbol: SymbolID) -> String {
        let names = [allQuotes[symbol]?.name,
                     positions.first { $0.holding.symbol == symbol }?.holding.name,
                     watchlist.first { $0.symbol == symbol }?.name]
        return names.compactMap { $0 }.first { !$0.isEmpty && $0 != symbol.code } ?? ""
    }
}

struct ReviewRunStatus: View {
    @EnvironmentObject private var refresher: QuoteRefresher

    var body: some View {
        HStack(spacing: 6) {
            if let progress = refresher.reviewProgress {
                ProgressView().controlSize(.small)
                Text(verbatim: progress)
            } else if let date = refresher.lastReviewCheck {
                Text(L("agent.checked"))
                Text(date, style: .time)
                if refresher.reviewErrors > 0 {
                    Text(verbatim: "\(L("agent.errors")) \(refresher.reviewErrors)").foregroundColor(.orange)
                }
            }
            if refresher.reviewProgress != nil || refresher.lastReviewCheck != nil { Spacer() }
            Button(L("agent.check")) { refresher.reviewScheduleChanged() }
                .disabled(refresher.reviewProgress != nil)
                .help(L("agent.checkHelp"))
        }.font(.caption).foregroundColor(.secondary).controlSize(.small)
    }
}

struct ReviewTimingControls: View {
    @Binding var plan: ResearchPlan
    @Binding var notify: Bool
    var body: some View {
        TimingOptions(
            frequency: Binding(get: { plan.frequency ?? .both }, set: { plan.frequency = $0 }),
            notify: $notify,
            important: Binding(get: { plan.importantOnly ?? false }, set: { plan.importantOnly = $0 }))
    }
}

private struct TimingOptions: View {
    @Binding var frequency: ReviewFrequency
    @Binding var notify: Bool
    @Binding var important: Bool

    var body: some View {
        Picker(L("agent.timing"), selection: $frequency) {
            ForEach(ReviewFrequency.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        Toggle(L("lab.notify"), isOn: $notify)
        if notify {
            Toggle(L("agent.important"), isOn: $important)
            if important { Text(L("agent.importantHelp")).font(.caption).foregroundColor(.secondary) }
        }
    }
}

struct AutomationSheet: View {
    let snapshot: PortfolioSnapshot
    let symbols: [SymbolID]
    let finish: ([SymbolID]) -> Void
    @Environment(\.container) private var container
    @EnvironmentObject private var refresher: QuoteRefresher
    @State private var originals = [ResearchBook]()
    @State private var selected = Set<SymbolID>()
    @State private var query = ""
    @State private var draft = ReviewAutomation()
    @State private var error: String?
    @State private var busy = true
    @State private var preview = false
    @State private var reload = 0
    @State private var job: Task<Void, Never>?

    private var held: Set<SymbolID> { Set(snapshot.positions.map(\.holding.symbol)) }
    private var watched: Set<SymbolID> { Set(snapshot.watchlist.map(\.symbol)) }
    private var targets: [ResearchBook] { originals.filter { selected.contains($0.symbol) } }
    private var changes: [ResearchBook] { targets.compactMap { draft.applying(to: $0) } }
    private var active: Bool { !refresher.privacyHidden && snapshot.portfolioID == refresher.snapshot.portfolioID }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(L("agent.title"), systemImage: "calendar.badge.clock").font(.title3.bold())
                Spacer()
                Text(snapshot.portfolioName ?? L("portfolio.all")).foregroundColor(.secondary).lineLimit(1)
            }
            if let error {
                HStack {
                    Text(verbatim: error).foregroundColor(.orange)
                    Button(L("lab.reload")) { reload += 1 }
                }
            }
            if busy {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if preview {
                confirmation
            } else {
                selection
            }
            Divider()
            HStack {
                Button(L("action.cancel")) { finish([]) }.keyboardShortcut(.cancelAction).disabled(job != nil)
                Spacer()
                if preview {
                    Button(L("agent.back")) { preview = false }
                    Button(L("action.save")) { save() }.buttonStyle(.borderedProminent)
                        .disabled(changes.isEmpty || busy || error != nil || !active)
                } else {
                    Button(L("agent.preview")) { preview = true }.buttonStyle(.borderedProminent)
                        .disabled(selected.isEmpty || busy || error != nil || !active)
                }
            }
        }
        .padding(18).frame(width: 536, height: 576)
        .panBarControls()
        .task(id: reload) { await load() }
        .onDisappear { job?.cancel() }
        .onChange(of: active) {
            if !$0 {
                job?.cancel()
                finish([])
            }
        }
    }

    private var selection: some View {
        VStack(spacing: 9) {
            Picker("", selection: $draft.preset) {
                ForEach(ReviewAutomation.Preset.allCases, id: \.self) { Text($0.title).tag($0) }
            }.labelsHidden().pickerStyle(.segmented)
            SearchBox(title: L("control.filter"), text: $query)
            HStack {
                Button(L("agent.holdings")) { selected = held }
                Button(L("agent.watchlist")) { selected = watched }
                Button(L("agent.filtered")) { selected.formUnion(filtered.map(\.symbol)) }
                Button(L("control.clearSelection")) { selected = [] }
                Spacer()
                Text(verbatim: "\(selected.count) / \(originals.count)").monospacedDigit()
            }.controlSize(.small)
            List {
                if filtered.isEmpty { Text(L("search.noResults")).foregroundColor(.secondary) }
                ForEach(filtered) { book in
                    Toggle(isOn: toggle(book.symbol)) {
                        HStack {
                            Text(verbatim: book.symbol.description).monospacedDigit()
                            Text(verbatim: snapshot.instrumentName(book.symbol)).lineLimit(1)
                            Spacer()
                            if book.automatic { Image(systemName: "clock.badge.checkmark").help(L("lab.auto")) }
                            if draft.preset == .mainland && !book.symbol.mainlandStock {
                                Text(L("agent.skip")).foregroundColor(.secondary).font(.caption)
                            }
                        }
                    }.toggleStyle(.checkbox)
                }
            }.listStyle(.inset).frame(minHeight: 96)
            if draft.preset != .pause {
                Form {
                    Picker(L("ai.model"), selection: $draft.model) {
                        Text(L("agent.rules")).tag(LocalModel?.none)
                        ForEach(LocalModel.allCases) { Text($0.title).tag(Optional($0)) }
                    }
                    if draft.model != nil {
                        Picker(L("feed.focus"), selection: $draft.focus) {
                            ForEach(AnalysisFocus.allCases) { Text($0.title).tag($0) }
                        }
                    }
                    TimingOptions(frequency: $draft.frequency, notify: $draft.notify, important: $draft.importantOnly)
                }.fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var filtered: [ResearchBook] {
        originals.filter { SymbolSearch.matches(query, symbol: $0.symbol, name: snapshot.instrumentName($0.symbol)) }
    }

    private func toggle(_ symbol: SymbolID) -> Binding<Bool> {
        Binding(
            get: { selected.contains(symbol) },
            set: { value in
                if value { selected.insert(symbol) } else { selected.remove(symbol) }
            })
    }

    private var confirmation: some View {
        let count = changes.count
        return VStack(alignment: .leading, spacing: 9) {
            Text(
                verbatim:
                    "\(draft.preset.title)  ·  \(L("agent.apply")) \(count)  ·  \(L("agent.skip")) \(targets.count - count)"
            )
            .font(.headline)
            if draft.preset != .pause {
                Text(verbatim: (draft.model?.title ?? L("agent.rules")) + "  ·  " + draft.frequency.title)
                if draft.preset == .mainland {
                    Text(L("agent.network")).foregroundColor(.orange)
                } else {
                    Text(L("agent.offline"))
                }
                if draft.model != nil { Text(L("feed.modelHelp")) }
                Text(L("lab.scheduleHelp"))
            } else {
                Text(L("agent.pauseHelp"))
            }
            List(targets) { before in
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: before.symbol.description + "  " + snapshot.instrumentName(before.symbol)).font(
                        .body)
                    if let next = draft.applying(to: before) {
                        if draft.preset == .pause {
                            Text(L("agent.pause"))
                        } else {
                            let feeds = next.selectedSources.map(\.title)
                            Text(verbatim: feeds.isEmpty ? L("agent.local") : feeds.joined(separator: " · "))
                            if draft.preset == .mainland && feeds.count < 3 {
                                Text(L("agent.protected")).foregroundColor(.orange)
                            }
                        }
                    } else {
                        Text(draft.preset == .pause ? L("agent.inactive") : L("agent.unsupported")).foregroundColor(
                            .secondary)
                    }
                }.padding(.vertical, 3)
            }
            Text(L("agent.replace")).fontWeight(.medium)
        }.font(.callout)
    }

    @MainActor private func load() async {
        busy = true
        preview = false
        defer { busy = false }
        do {
            guard let repo = container?.portfolios else { throw StoreError.invalidRecord }
            originals = try await repo.automationPreview(scope: snapshot.portfolioID, symbols: symbols)
            if reload == 0 { selected = held }
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func save() {
        guard active, let repo = container?.portfolios, job == nil else { return }
        let updates = changes
        busy = true
        job = Task { @MainActor in
            defer {
                busy = false
                job = nil
            }
            do {
                try await repo.saveAutomation(updates, scope: snapshot.portfolioID)
                guard !Task.isCancelled, active else { return }
                if updates.contains(where: { $0.automatic && $0.notify }) {
                    NotificationService.shared.requestAuthorizationIfNeeded()
                }
                refresher.reviewScheduleChanged()
                finish(updates.map(\.symbol))
            } catch { self.error = error.localizedDescription }
        }
    }
}
