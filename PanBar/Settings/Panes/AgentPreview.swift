import SwiftUI

/// A point-in-time local view of the two text fields sent to the selected model.
struct AgentPreview: View {
    let assistant: WatchAssistant
    let grant: AgentGrant
    @Environment(\.dismiss) private var dismiss
    @State private var selected: SymbolID?
    @State private var group: BasketWork?
    @State private var content: [AgentWork]?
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
                AgentPreviewContent(items: content, live: grant.options.live, group: group)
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
            let items = await assistant.remote.preview(grant, symbol: symbol, events: assistant.events)
            let basket = await assistant.remote.basketPreview(
                grant, members: symbols.filter { $0.market == symbol.market })
            guard !Task.isCancelled else { return }
            group = basket
            content = items
        }
    }
}

struct AgentPreviewContent: View {
    let items: [AgentWork]
    let live: Bool
    var group: BasketWork? = nil
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let group {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("desk.groupAI")).font(.headline)
                        Text(verbatim: group.request.instructions).font(.callout)
                        Text(verbatim: group.request.prompt).font(.system(.callout, design: .monospaced))
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                }
                if items.isEmpty && group == nil {
                    Text(L("auto.previewMissing")).foregroundColor(.secondary)
                } else if live, !items.contains(where: { $0.context.cycle == .live }) {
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
