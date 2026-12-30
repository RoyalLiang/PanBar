import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct BrokerPracticeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var refresher: QuoteRefresher
    @State private var broker: BrokerSimulation.Broker
    @State private var session: TradingDesk?
    @State var page = 0
    @State private var showLink = false
    @State private var problem: String?
    @State private var busy = false
    @State private var resetting = false

    init(initial: TradingDesk? = nil, page: Int = 0) {
        _broker = State(initialValue: initial?.book.broker ?? .eastmoney)
        _session = State(initialValue: initial)
        _page = State(initialValue: page)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PaneToolbar(L("paper.title")) {
                if session != nil { Button(L("paper.reset")) { resetting = true } }
                Button(L("history.done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Label(L("paper.notice"), systemImage: "lock.shield")
                .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            if !refresher.privacyHidden {
                if let session {
                    BrokerDeskView(desk: session, page: $page)
                } else {
                    setup
                }
            }
            if let problem {
                Text(verbatim: problem).foregroundColor(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(PaneMetrics.inset).frame(width: 640, height: session == nil ? 482 : 612).panBarControls()
        .interactiveDismissDisabled(busy)
        .onChange(of: refresher.privacyHidden) { hidden in if hidden { session = nil; dismiss() } }
        .onChange(of: refresher.snapshot.portfolioID) { _ in session = nil; dismiss() }
        .sheet(isPresented: $showLink) {
            BrokerFeedView(broker: broker) { copy in
                session = TradingDesk(book: copy)
                problem = nil
            }
        }
        .onChange(of: broker) { _ in problem = nil }
        .confirmationDialog(L("paper.discard"), isPresented: $resetting, titleVisibility: .visible) {
            Button(L("paper.reset"), role: .destructive) { session = nil; page = 0; problem = nil }
            Button(L("action.cancel"), role: .cancel) {}
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker(L("paper.broker"), selection: $broker) {
                ForEach(BrokerSimulation.Broker.allCases, id: \.self) { Text($0.title).tag($0) }
            }.adaptiveSegments()
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    Label(L("paper.snapshot"), systemImage: "doc.text").font(.headline)
                    Text(L("paper.importHint")).fixedSize(horizontal: false, vertical: true)
                    Text(broker == .eastmoney ? L("paper.emtNote") : L("paper.cmsNote"))
                        .foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                    AdaptiveActions {
                        Button(L("paper.open"), action: open).buttonStyle(.borderedProminent)
                        Button(L("paper.template"), action: saveExample)
                        if busy { ProgressView().controlSize(.small) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            Button(L("link.title")) { showLink = true }
            Text(L("paper.rules")).font(.callout).foregroundColor(.secondary)
            Button(L("paper.demo")) {
                session = TradingDesk(book: .sample(broker))
                problem = nil
            }
            Spacer(minLength: 0)
        }.disabled(busy)
    }

    private func open() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url, !refresher.privacyHidden else { return }
        let selected = broker
        busy = true
        problem = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                let imported = try await Task.detached {
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    let file = try FileHandle(forReadingFrom: url)
                    defer { try? file.close() }
                    let size = try file.seekToEnd()
                    guard size <= UInt64(CashImport.limit) else { throw BrokerSimulation.Failure.format }
                    try file.seek(toOffset: 0)
                    let bytes = try file.read(upToCount: CashImport.limit + 1) ?? Data()
                    guard UInt64(bytes.count) == size, try file.seekToEnd() == size else { throw StoreError.changed }
                    return try BrokerSimulation(csv: bytes, broker: selected)
                }.value
                guard !refresher.privacyHidden, broker == selected else { return }
                session = TradingDesk(book: imported)
            } catch { problem = error.localizedDescription }
        }
    }

    private func saveExample() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "PanBar-\(broker.rawValue)-example.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try BrokerSimulation.example(broker).write(to: url, atomically: true, encoding: .utf8) }
        catch { problem = error.localizedDescription }
    }
}
