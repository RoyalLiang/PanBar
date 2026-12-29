import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ResearchPane: View {
    @Environment(\.container) private var container
    @EnvironmentObject private var refresher: QuoteRefresher
    @State private var selected: SymbolID?
    @EnvironmentObject private var nav: SettingsNavigation
    @State private var board = false
    @State private var automation = false
    @State private var revision = 0
    @State private var saved: [SymbolID] = []
    @State private var error: String?
    private var snap: PortfolioSnapshot { refresher.snapshot }
    private var symbols: [SymbolID] {
        Set(snap.positions.map(\.holding.symbol) + snap.watchlist.map(\.symbol) + saved).sorted {
            $0.description < $1.description
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    if let container { PortfolioSelector(container: container) }
                    Spacer(minLength: 4)
                    Button(L("agent.title")) { automation = true }.disabled(symbols.isEmpty)
                    Button(L("feed.board")) { board = true }
                }
                let hasStatus = refresher.reviewProgress != nil || refresher.lastReviewCheck != nil
                HStack(spacing: 10) {
                    if !symbols.isEmpty {
                        SearchableChoice(title: L("lab.symbol"), items: symbols.map { item in
                            ChoiceItem(id: item, symbol: item, name: snap.instrumentName(item))
                        }, selection: Binding(
                            get: { selected.flatMap { symbols.contains($0) ? $0 : nil } ?? symbols.first },
                            set: { selected = $0 }))
                    }
                    if !hasStatus { ReviewRunStatus().fixedSize() }
                }
                if hasStatus { ReviewRunStatus() }
            }
            .padding(.horizontal, PaneMetrics.inset)
            .padding(.vertical, 12)
            .sheet(isPresented: $automation) {
                AutomationSheet(snapshot: snap, symbols: symbols) { applied in
                    if !applied.isEmpty {
                        saved = Array(Set(saved).union(applied))
                        revision += 1
                    }
                    automation = false
                }
            }
            .sheet(isPresented: $board) {
                ResearchBoard(snapshot: snap) { symbol in
                    board = false
                    if let symbol { selected = symbol }
                }
            }
            Divider()
            if let error { Text(error).foregroundColor(.red) }
            if let symbol = selected.flatMap({ symbols.contains($0) ? $0 : nil }) ?? symbols.first {
                ResearchDesk(book: ResearchBook(scope: snap.portfolioID, symbol: symbol)) { kept in
                    saved.removeAll { $0 == symbol }
                    if kept { saved.append(symbol) }
                }.id(symbol).id(revision)
            } else {
                Text(L("lab.add")).foregroundColor(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.task {
            if let target = nav.researchTarget { selected = target; nav.researchTarget = nil }
            guard let repo = container?.portfolios else { return }
            let prefix = (snap.portfolioID?.uuidString ?? "all") + "."
            do {
                saved = try await repo.researchKeys(automaticOnly: false).compactMap { key -> SymbolID? in
                    guard key.hasPrefix(prefix) else { return nil }
                    let parts = key.dropFirst(prefix.count).split(separator: "_", maxSplits: 1)
                    guard parts.count == 2, let market = Market(rawValue: String(parts[0])) else { return nil }
                    return SymbolID(code: String(parts[1]), market: market)
                }
                if nav.openPlans { nav.openPlans = false; automation = !symbols.isEmpty }
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct ModelPreview: Identifiable {
    let id = UUID()
    let evidence: ResearchEvidence
}

struct ResearchDesk: View {
    @State var book: ResearchBook
    let changed: (Bool) -> Void
    @Environment(\.container) private var container
    @EnvironmentObject private var refresher: QuoteRefresher
    @EnvironmentObject private var navigation: SettingsNavigation
    @State private var grid: ResearchCalendar?
    @State private var job: Task<Void, Never>?
    @State private var errorText: String?
    @State var section = 0
    @State private var fileKind: ResearchFile = .bars
    @State private var url = ""
    @State private var pending: ResearchImport?
    @State private var deleting = false
    @State private var question: ResearchQuestion = .overview
    @State private var preview: ModelPreview?
    @State var selectedID: String? = nil
    @State private var shock = -5
    @State private var fx = -3
    @State private var unit: Currency = .usd
    @State private var limit = "500000"
    @State private var stale = false
    @State private var automatic = false
    @State private var online = false
    @State private var plan = ResearchPlan()
    @State private var onDevice = false
    @State private var notify = false
    @State private var statusText: String?

    private var snap: PortfolioSnapshot { refresher.snapshot }
    private var card: ResearchCard? {
        let scheduled = book.plan.frequency == .weekly ? book.cards.first { $0.cadence == .weekly } : nil
        return book.cards.first { $0.id == selectedID } ?? scheduled ?? book.latest
    }
    private var scenario: AssetScenario? {
        AssetScenario(snapshot: snap, symbol: book.symbol, currency: unit, pricePercent: shock, fxPercent: fx)
    }
    private var isActive: Bool { !refresher.privacyHidden && book.scope == snap.portfolioID }

    var body: some View {
        Form {
            Section {
                Picker(L("lab.title"), selection: $section) {
                    Text(L("lab.brief")).tag(0)
                    Text(L("lab.chart")).tag(1)
                    Text(L("lab.sources")).tag(2)
                    Text(L("lab.plan")).tag(3)
                }.labelsHidden().adaptiveSegments()
                if job != nil { ProgressView().controlSize(.small) }
                if let errorText { Text(errorText).foregroundColor(.red) }
                if ResearchFile.allCases.contains(where: { book.status($0).issue != nil }) {
                    Text(L("feed.failed")).foregroundColor(.orange)
                }
                if let statusText { Text(statusText).font(.caption) }
                if stale { Text(L("lab.stale")).foregroundColor(.orange) }
                HStack {
                    let source = book.status(.bars).origin?.title ?? "CSV"
                    let through = book.rows.last?.day ?? "—"
                    Text(verbatim: "\(source) · \(book.rows.count) · \(through)")
                    Spacer()
                    Button(L("lab.reload")) { perform(.load) }
                }.font(.caption)
                if book.rows.isEmpty && section != 2 {
                    Button(L("lab.start")) { section = 2 }
                }
            }
            if let grid {
                switch section {
                case 0: summary
                case 1: ResearchChart(book: book, calendar: grid)
                case 2: inputs
                default: schedule
                }
            }
        }.formStyle(.grouped).disabled(job != nil)
            .onAppear { perform(.load) }
            .onChange(of: refresher.reviewRevision) { _ in
                guard job == nil, pending == nil, preview == nil, let repo = container?.portfolios else { return }
                let key = book.id
                Task { @MainActor in
                    if let saved = try? await repo.research(key), saved.stamp != book.stamp { stale = true }
                }
            }
            .onDisappear { stop() }
            .onChange(of: refresher.privacyHidden) { if $0 { stop() } }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
                if (note.object as? NSWindow)?.identifier?.rawValue == "PanBar.Settings" { stop() }
            }
            .sheet(item: $preview) { item in
                VStack(alignment: .trailing) {
                    Button(L("action.cancel")) { preview = nil }.keyboardShortcut(.cancelAction).padding(.horizontal)
                    AnalysisPane(research: item.evidence)
                }.padding(.top).frame(width: 550, height: 550)
            }
            .confirmationDialog(
                L("lab.replace"), isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                titleVisibility: .visible
            ) {
                if let pending {
                    Button(fileKind.title + " · \(pending.count)") { perform(.apply(pending)) }
                }
            }
            .confirmationDialog(L("lab.removeHelp"), isPresented: $deleting, titleVisibility: .visible) {
                Button(L("lab.remove"), role: .destructive) { perform(.remove) }
            }
    }

    @ViewBuilder private var summary: some View {
        if let card {
            Section(L("lab.brief")) {
                Picker(L("lab.record"), selection: Binding(get: { card.id }, set: { selectedID = $0 })) {
                    ForEach(book.cards) { item in
                        let cadence = item.cadence == .weekly ? L("lab.week") : L("lab.day")
                        Text(verbatim: "\(item.day) · \(cadence) · v\(item.revision)").tag(item.id)
                    }
                }
                let basis = book.barCaption
                Text(verbatim: "\(card.received) / \(card.expected) \(L("lab.sessions")) · \(basis)")
                    .font(.caption)
                if !card.verified {
                    Text(L("history.unknown")).foregroundColor(.orange)
                } else if !card.complete {
                    Text(L("lab.gap")).foregroundColor(.orange)
                }
                if question == .overview { ReviewDigestView(card: card) }
                Picker(L("lab.ask"), selection: $question) {
                    ForEach(ResearchQuestion.allCases) { Text($0.title).tag($0) }
                }
                evidenceArea(card)
                if card.id != book.latest?.id, let grid {
                    DisclosureGroup(L("lab.after")) {
                        ForEach([1, 5, 20], id: \.self) { horizon in
                            let value = book.followUp(from: card.day, sessions: horizon, calendar: grid)
                            LabeledContent(
                                "+\(horizon) " + L("lab.sessions"), value: value.map(ResearchSignal.pct) ?? "—")
                        }
                        Text(L("lab.afterHint")).font(.caption)
                    }
                }
            }
            ResearchStress(snapshot: snap, scenario: scenario, shock: $shock, fx: $fx, unit: $unit)
        }
    }

    private func evidenceArea(_ card: ResearchCard) -> some View {
        let recent = card.id == book.latest?.id
        let evidence = ResearchEvidence(
            card, symbol: book.symbol, snapshot: recent ? snap : nil,
            scenario: recent ? scenario : nil, price: shock, fx: fx, question: question)
        return Group {
            if evidence.signals.isEmpty { Text(L("lab.missing")).foregroundColor(.secondary) }
            ForEach(evidence.signals.indices, id: \.self) { idx in
                let item = evidence.signals[idx]
                DisclosureGroup {
                    Text(item.explanation)
                    Text(item.check).foregroundColor(.secondary)
                } label: {
                    Text(verbatim: "F\(idx+1) · " + item.detail).font(.callout.monospacedDigit()).textSelection(
                        .enabled)
                }
            }
            HStack {
                Button(L("lab.ai")) { preview = ModelPreview(evidence: evidence) }
                Button(L("lab.note")) {
                    let text = ([book.symbol.description, card.day] + evidence.signals.map(\.detail)).joined(
                        separator: " · ")
                    navigation.noteSeed = DecisionNote(
                        scope: book.scope, market: book.symbol.market, now: Date(), evidence: text,
                        sourceID: book.id + "." + card.id)
                    navigation.selectedPane = .notes
                }
            }.disabled(evidence.signals.isEmpty || stale)
            Text(L("lab.evidenceHint")).font(.caption).foregroundColor(.secondary)
        }
    }

    @ViewBuilder private var schedule: some View {
        Section(L("lab.plan")) {
            Text(book.symbol.description + " · " + (snap.portfolioName ?? L("portfolio.all")))
            Toggle(L("lab.auto"), isOn: $automatic)
            ResearchPlanControls(symbol: book.symbol, plan: $plan, online: $online, onDevice: $onDevice)
                .disabled(!automatic)
            ReviewTimingControls(plan: $plan, notify: $notify).disabled(!automatic)
            Text(L("lab.scheduleHelp")).font(.caption).foregroundColor(.secondary)
            Button(L("action.save")) { perform(.save) }.disabled(stale)
        }
        Section {
            Button(L("lab.remove"), role: .destructive) { deleting = true }
            Text(L("lab.removeHelp")).font(.caption)
        }
    }

    @ViewBuilder private var inputs: some View {
        ResearchSourcesView(book: book, disabled: refresher.isOffline || stale) { perform(.fetch($0)) }
        Section(L("lab.csv")) {
            Picker(L("lab.format"), selection: $fileKind) {
                ForEach(ResearchFile.allCases) { Text($0.title).tag($0) }
            }
            Text(verbatim: fileKind.header).font(.caption.monospaced()).textSelection(.enabled)
            Text(verbatim: book.symbol.market.rawValue + "," + book.symbol.code + ",…").font(.caption.monospaced())
            Text(
                fileKind == .reports
                    ? L("lab.paperHelp") : (fileKind == .prints ? L("lab.printHelp") : L("lab.barHelp"))
            ).font(.caption)
            Button(L("lab.choose")) {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.commaSeparatedText, .plainText]
                if panel.runModal() == .OK, let file = panel.url { perform(.file(file)) }
            }.disabled(stale)
            DisclosureGroup(L("lab.https")) {
                TextField("https://…", text: $url)
                Text(L("lab.urlHelp")).font(.caption)
                Button(L("lab.preview")) { perform(.web(url)) }.disabled(url.isEmpty || refresher.isOffline || stale)
            }
        }
        Section(L("lab.prints")) {
            HStack {
                TextField(L("lab.threshold") + " · " + book.symbol.market.defaultCurrency.rawValue, text: $limit)
                Button(L("action.save")) {
                    guard let value = Int(limit), (1...1_000_000_000).contains(value) else {
                        errorText = L("lab.bad")
                        return
                    }
                    perform(.minimum(value))
                }.disabled(stale)
            }
            if let tape = book.tape {
                TradeFlowView(tape: tape, minimum: book.minimum, currency: book.symbol.market.defaultCurrency)
            } else {
                Text(L("lab.noTape")).foregroundColor(.secondary)
            }
        }
        Section(L("lab.reports")) {
            AnalystView(
                papers: book.papers, symbol: book.symbol,
                through: MarketClock.dateString(Date(), tz: book.symbol.market.timeZone))
        }
    }

    private enum Action {
        case load, save, remove
        case fetch(ResearchSource)
        case minimum(Int)
        case file(URL)
        case web(String)
        case apply(ResearchImport)
    }
    private func stop() {
        job?.cancel()
        job = nil
        pending = nil
        preview = nil
        url = ""
    }

    private func perform(_ action: Action) {
        guard let container, job == nil, isActive else { return }
        let repo = container.portfolios
        let clock = container.clock
        let current = book
        let kind = fileKind
        errorText = nil
        statusText = nil
        job = Task { @MainActor in
            defer { if !Task.isCancelled { job = nil } }
            do {
                let now = Date()
                let calendar = await Task.detached {
                    ResearchCalendar(market: current.symbol.market, now: now, clock: clock)
                }.value
                var item = current
                var save = true
                try Task.checkCancellation()
                switch action {
                case .load:
                    item =
                        try await repo.research(current.id)
                        ?? ResearchBook(scope: current.scope, symbol: current.symbol)
                    save = false
                case .remove:
                    item = try await repo.saveResearch(current, removing: true)
                    save = false
                    changed(false)
                    refresher.reviewScheduleChanged()
                case .fetch(let source):
                    item = try await current.refreshing(
                        [source], now: now, calendar: calendar,
                        feed: MarketResearchFeed(), manual: true)
                case .file, .web:
                    let batch = try await Task.detached { () throws -> ResearchImport in
                        let data: Data
                        switch action {
                        case .file(let file):
                            let access = file.startAccessingSecurityScopedResource()
                            defer { if access { file.stopAccessingSecurityScopedResource() } }
                            let handle = try FileHandle(forReadingFrom: file)
                            defer { try? handle.close() }
                            let size = try handle.seekToEnd()
                            guard size <= 2_097_152 else { throw ResearchError.malformed }
                            try handle.seek(toOffset: 0)
                            data = try handle.read(upToCount: 2_097_153) ?? Data()
                            guard size == UInt64(data.count), try handle.seekToEnd() == size else {
                                throw ResearchError.changed
                            }
                        case .web(let address): data = try await ResearchFile.download(address)
                        default: throw ResearchError.malformed
                        }
                        return try kind.parse(data, symbol: current.symbol, calendar: calendar, now: now)
                    }.value
                    guard !Task.isCancelled, isActive else { return }
                    pending = batch
                    return
                case .apply(let batch): item.apply(batch)
                case .minimum(let value): item.minimum = value
                case .save:
                    item.automatic = automatic
                    item.online = automatic && online
                    item.onDevice = automatic && onDevice
                    item.notify = automatic && notify
                    item.plan = plan
                    item.resetRankingIfNeeded(previous: current)
                    item.plan.trades = automatic && plan.trades
                    item.plan.ratings = automatic && plan.ratings
                }
                item = try await repo.researchReview(item, calendar: calendar, now: now)
                guard !Task.isCancelled, isActive else { return }
                if save {
                    item = try await repo.saveResearch(item)
                    changed(true)
                    if case .save = action, item.notify { NotificationService.shared.requestAuthorizationIfNeeded() }
                    refresher.reviewScheduleChanged()
                }
                guard !Task.isCancelled, isActive else { return }
                book = item
                automatic = item.automatic
                onDevice = item.onDevice
                online = item.online
                plan = item.plan
                notify = item.notify
                if save { statusText = L("review.saved") }
                limit = String(item.minimum)
                grid = calendar
                stale = false
                if case .fetch(let source) = action {
                    if let failure = item.status(source.kind).issue {
                        statusText = nil
                        errorText = failure.localizedDescription
                    } else {
                        selectedID = nil
                        if source.kind == .bars { section = 1 }
                    }
                }
                if case .apply(.bars) = action { section = 1 }
                if case .apply(let batch) = action {
                    switch batch {
                    case .bars(let rows): selectedID = rows.last.map { "daily." + $0.day }
                    case .prints(let tape): selectedID = "daily." + tape.day
                    case .reports: selectedID = nil
                    }
                }
            } catch { if !Task.isCancelled { errorText = error.localizedDescription } }
        }
    }
}
