import SwiftUI

struct ResearchSourcesView: View {
    let book: ResearchBook
    let disabled: Bool
    let fetch: (ResearchSource) -> Void
    @State private var pending: ResearchSource?

    var body: some View {
        Section(L("feed.providers")) {
            Text(L("feed.consent")).font(.caption)
            ForEach(ResearchFile.allCases) { kind in
                let services = ResearchSource.allCases.filter { $0.kind == kind && $0.supports(book.symbol) }
                if !services.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(services) { service in
                            Button {
                                pending = service
                            } label: {
                                Label(service.title, systemImage: "arrow.down.circle")
                            }.disabled(disabled)
                        }
                        FeedDetails(state: book.status(kind))
                        if kind == .prints { Text(L("feed.tradeHelp")).font(.caption) }
                        if kind == .reports { Text(L("feed.ratingHelp")).font(.caption) }
                    }
                }
            }
            Text(L("feed.coverage")).font(.caption).foregroundColor(.secondary)
        }
        .confirmationDialog(
            L("feed.ask"),
            isPresented: Binding(
                get: { pending != nil }, set: { if !$0 { pending = nil } }
            ), titleVisibility: .visible, presenting: pending
        ) { item in
            Button(item.title) { fetch(item) }
        } message: { item in
            Text(verbatim: "\(book.symbol.description) · \(item.title)\n\(L("feed.consent"))")
        }
    }
}

private struct FeedDetails: View {
    let state: FeedStatus
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let origin = state.origin, let date = state.updated {
                Text(verbatim: "\(origin.title) · \(state.accepted) / \(state.received)")
                Text(verbatim: "\(L("feed.updated")) \(date.formatted(date: .abbreviated, time: .shortened))")
            }
            if let failure = state.issue, let source = state.tried {
                Text(verbatim: "\(source.title) · \(failure.localizedDescription)").foregroundColor(.orange)
                if let attempted = state.attempted {
                    Text(
                        verbatim: "\(L("feed.attempt")) \(attempted.formatted(date: .abbreviated, time: .shortened))")
                }
            }
        }.font(.caption).foregroundColor(.secondary)
    }
}

struct ResearchPlanControls: View {
    let symbol: SymbolID
    @Binding var plan: ResearchPlan
    @Binding var online: Bool
    @Binding var onDevice: Bool
    var body: some View {
        Group {
            Toggle(L("feed.autoHistory"), isOn: $online)
            if online {
                Picker(L("lab.bars"), selection: $plan.history) {
                    ForEach(ResearchSource.allCases.filter { $0.kind == .bars && $0.supports(symbol) }) { item in
                        Text(item.title).tag(item)
                    }
                }
            }
            if ResearchSource.sina.supports(symbol) {
                Toggle(ResearchSource.sina.title, isOn: $plan.trades)
                Toggle(ResearchSource.eastmoney.title, isOn: $plan.ratings)
                Text(L("feed.tradeHelp")).font(.caption)
            }
            Text(L("feed.consent")).font(.caption)
            Toggle(L("feed.model"), isOn: $onDevice)
            if onDevice {
                Picker(L("ai.model"), selection: $plan.model) {
                    ForEach(LocalModel.allCases) { choice in
                        Text(choice.title).tag(choice.rawValue)
                    }
                }
                Picker(L("feed.focus"), selection: $plan.focus) {
                    ForEach(AnalysisFocus.allCases) { choice in Text(choice.title).tag(choice) }
                }
                Text(L("feed.modelHelp")).font(.caption)
            }
        }
    }
}

struct ReviewDigestView: View {
    let card: ResearchCard
    var body: some View {
        let automatic = !card.highlights.isEmpty
        let picks = automatic ? card.highlights : card.rulePicks
        if !picks.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                if automatic {
                    let name = card.modelID.flatMap { LocalModel(rawValue: $0) }?.title ?? L("lab.ranked")
                    Label(name, systemImage: "sparkles").font(.headline)
                } else {
                    Label(L("feed.offline"), systemImage: "list.bullet").font(.headline)
                    if card.rankingAttempt != nil {
                        Text(L("feed.fallback")).foregroundColor(.orange).font(.caption)
                    }
                }
                ForEach(picks, id: \.self) { index in
                    if card.signals.indices.contains(index) {
                        let fact = card.signals[index]
                        let verify = card.checks?.contains(index) == true
                        Text(verbatim: fact.detail).font(.callout.bold())
                        Text(verbatim: verify ? fact.check : fact.explanation)
                            .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }.textSelection(.enabled)
        }
    }
}
/// Read only saved plans in this scope. Opening this overview must never
/// register symbols for market data or request a model.
struct ResearchBoard: View {
    let snapshot: PortfolioSnapshot
    let select: (SymbolID?) -> Void
    @Environment(\.container) private var container
    @EnvironmentObject private var refresher: QuoteRefresher
    @State private var items = [ResearchSummary]()
    @State private var filter = 0
    @State private var query = ""
    private var filtered: [ResearchSummary] {
        items.filter { item in
            if filter == 1 && !item.important { return false }
            if filter == 2 && !item.needsAttention { return false }
            return SymbolSearch.matches(query, symbol: item.id, name: snapshot.instrumentName(item.id))
        }
    }
    @State private var loading = true
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("feed.board")).font(.title3.bold())
                Spacer()
                Button(L("action.cancel")) { select(nil) }.keyboardShortcut(.cancelAction)
            }
            Text(L("feed.boardHelp")).font(.caption).foregroundColor(.secondary)
            Picker("", selection: $filter) {
                Text(L("notes.all")).tag(0)
                Text(L("agent.priority")).tag(1)
                Text(L("agent.diagnostics")).tag(2)
            }.labelsHidden().pickerStyle(.segmented)
            SearchBox(title: L("control.filter"), text: $query)
            if failed { Text(L("feed.readError")).foregroundColor(.orange) }
            if loading { ProgressView() } else if items.isEmpty { Text(L("feed.noPlans")) }
            if !items.isEmpty && filtered.isEmpty { Text(L("search.noResults")).foregroundColor(.secondary) }
            List(filtered) { item in
                Button {
                    select(item.id)
                } label: {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(verbatim: item.title).font(.headline)
                            Text(verbatim: item.cadence.title + " · " + item.method).font(.caption)
                                .foregroundColor(item.modelFallback ? .orange : .secondary)
                            if let fact = item.primary { Text(verbatim: fact.detail).font(.callout) }
                            if item.incomplete { Text(L("feed.needsReview")).font(.caption).foregroundColor(.orange) }
                            if !item.failedSources.isEmpty {
                                Text(verbatim: item.failedSources.joined(separator: " · ")).font(.caption)
                            }
                            if let retry = item.retry {
                                HStack(spacing: 4) {
                                    Text(L("agent.retryAfter"))
                                    Text(retry.formatted(date: .abbreviated, time: .shortened))
                                }.font(.caption).foregroundColor(.secondary)
                            }
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                    }.contentShape(Rectangle()).padding(.vertical, 5)
                }.buttonStyle(.plain)
            }
        }.padding().frame(width: 510, height: 480)
            .task(id: refresher.reviewRevision) {
                failed = false
                defer { loading = false }
                guard let repo = container?.portfolios else {
                    failed = true
                    return
                }
                do { items = try await repo.researchBoard(snapshot: snapshot) } catch { failed = true }
            }
    }
}
