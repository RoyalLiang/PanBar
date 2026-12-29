import SwiftUI

/// A point-in-time local view of the two text fields sent to the selected model.
struct AgentPreview: View {
    let assistant: WatchAssistant
    let grant: AgentGrant
    @Environment(\.dismiss) private var dismiss
    @State private var selected: SymbolID?
    @EnvironmentObject private var refresher: QuoteRefresher
    @State private var content: AgentInspection?
    private var symbols: [SymbolID] { grant.symbols.sorted { $0.storageKey < $1.storageKey } }
    private var current: SymbolID? { selected ?? symbols.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(L("auto.previewTitle"), systemImage: "eye").font(.headline)
                Spacer()
                Picker(L("auto.targets"), selection: Binding(get: { current }, set: { selected = $0 })) {
                    ForEach(symbols, id: \.self) { item in
                        Text(verbatim: item.description).tag(item as SymbolID?)
                    }
                }.labelsHidden().fixedSize()
            }
            Text(L("auto.previewInfo")).font(.callout).foregroundColor(.secondary).fixedSize(
                horizontal: false, vertical: true)
            if let content {
                AgentPreviewContent(
                    items: content.items, live: grant.options.live, group: content.group, checks: content.checks)
            } else {
                Spacer()
                ProgressView().frame(maxWidth: .infinity)
                Spacer()
            }
            HStack {
                Spacer()
                Button(L("history.done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(18).frame(width: 560, height: 560)
        .task(id: current) {
            content = nil
            guard let symbol = current else { return }
            let settings = assistant.settings
            let monitored = settings.monitoring && settings.symbols(in: refresher.snapshot).contains(symbol)
            let snapshot = await assistant.remote.inspect(
                grant, symbol: symbol, events: assistant.events, monitored: monitored, offline: refresher.isOffline)
            guard !Task.isCancelled, !refresher.privacyHidden, grant.scope == refresher.snapshot.portfolioID else {
                return
            }
            content = snapshot
        }
    }
}

struct AgentPreviewContent: View {
    let items: [AgentWork]
    let live: Bool
    var group: BasketWork? = nil
    var checks: [AgentInspection.Check] = []
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !checks.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(L("audit.title"), systemImage: "checklist").font(.headline)
                        ForEach(Array(checks.enumerated()), id: \.offset) { _, check in
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(verbatim: check.title).fontWeight(.medium).fixedSize()
                                Spacer(minLength: 0)
                                Text(verbatim: check.state.detail).multilineTextAlignment(.trailing)
                                    .foregroundColor(.secondary)
                            }.font(.callout)
                        }
                    }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                }
                if let group {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("desk.groupAI")).font(.headline)
                        Text(verbatim: group.request.instructions).font(.callout)
                        Text(verbatim: group.request.prompt).font(.system(.callout, design: .monospaced))
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                }
                if checks.isEmpty && items.isEmpty && group == nil {
                    Text(L("auto.previewMissing")).foregroundColor(.secondary)
                } else if checks.isEmpty, live, !items.contains(where: { $0.context.cycle == .live }) {
                    Text(L("auto.previewMissingLive")).font(.callout).foregroundColor(.secondary)
                }
                ForEach(items, id: \.key) { work in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: work.context.cycle.title).font(.headline)
                        Divider()
                        Text(L("auto.prompt")).font(.caption).foregroundColor(.secondary)
                        Text(verbatim: work.request.instructions).font(.callout)
                        Text(L("auto.facts")).font(.caption).foregroundColor(.secondary)
                        Text(verbatim: work.request.prompt).font(.system(.callout, design: .monospaced))
                    }.frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                }
            }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
        }
    }
}

extension AgentReadiness {
    fileprivate var detail: String {
        switch self {
        case .ready: return L("audit.ready")
        case .completed: return L("audit.done")
        case .paused: return L("auto.paused")
        case .budget: return L("auto.budget")
        case .cooldown(let time):
            return L("auto.retry") + " " + time.formatted(date: .abbreviated, time: .shortened)
        case .needsApproval: return L("audit.approve")
        case .noPlan: return L("auto.empty")
        case .frequency: return L("audit.frequency")
        case .incomplete: return L("audit.incomplete")
        case .noEvent: return L("auto.previewMissingLive")
        case .noMonitoring: return L("audit.monitor")
        case .noGroup: return L("audit.group")
        case .offline: return L("auto.offline")
        case .processing: return L("audit.processing")
        case .queued: return L("audit.queued")
        case .previewOnly: return L("audit.previewOnly")
        }
    }
}
