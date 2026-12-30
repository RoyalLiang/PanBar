import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Foreground an existing app only after the user checks the displayed path.
/// There is no broker session, credential entry, clipboard polling or order API.
struct EastMoneyAccountSheet: View {
    @Environment(\.container) private var container
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var refresher: QuoteRefresher
    @State private var review: MainlandPositions.Review?
    @State private var busy = false
    @State private var issue: String?
    @State private var confirm = false
    let changed: () -> Void

    init(preview: MainlandPositions.Review? = nil, changed: @escaping () -> Void) {
        _review = State(initialValue: preview)
        self.changed = changed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PaneToolbar(L("ordinary.title")) {
                Button(L("history.done")) { dismiss() }.disabled(busy)
            }
            if !refresher.privacyHidden {
                VStack(alignment: .leading, spacing: 7) {
                    Label(L("ordinary.terminal"), systemImage: "macwindow").font(.headline)
                    Text(L("ordinary.notice")).font(.callout).foregroundColor(.secondary)
                    Button(L("ordinary.switch"), action: focusTerminal)
                }
                Divider()
                if let id = refresher.snapshot.portfolioID, refresher.snapshot.baseCurrency == .cny {
                    Text(L("ordinary.target") + " · " + (refresher.snapshot.portfolioName ?? "") +
                         " · " + String(id.uuidString.prefix(8))).font(.headline).lineLimit(2)
                    AdaptiveActions {
                        Button(L("ordinary.select"), action: select).disabled(busy)
                        Button(L("ordinary.sample")) {
                            CSVPortfolioIO.presentExportPanel(suggestedName: "PanBar-positions.csv",
                                                              content: MainlandPositions.example)
                        }
                        if busy { ProgressView().controlSize(.small) }
                    }
                    if let issue { Text(issue).foregroundColor(.red).font(.callout) }
                    if let review {
                        preview(review)
                    } else {
                        Text(L("ordinary.hint")).foregroundColor(.secondary)
                        Text(L("ordinary.privacy")).font(.callout).foregroundColor(.secondary)
                        Spacer()
                    }
                } else {
                    Text(L("ordinary.portfolio")).foregroundColor(.secondary)
                    Spacer()
                }
            }
        }
        .padding(20).frame(width: 620, height: 560).panBarControls()
        .interactiveDismissDisabled(busy)
        .onChange(of: refresher.privacyHidden) { if $0 { review = nil; dismiss() } }
        .onChange(of: refresher.snapshot.portfolioID) { _ in review = nil; dismiss() }
        .confirmationDialog(L("ordinary.confirm"), isPresented: $confirm, titleVisibility: .visible,
                            presenting: review) { plan in
            Button(L("ordinary.apply")) { apply(plan) }
            Button(L("action.cancel"), role: .cancel) {}
        } message: { plan in
            Text(plan.account.name + " · " + String(format: L("ordinary.count"), plan.changeCount) +
                 "\n" + L("ordinary.privacy"))
        }
    }

    @ViewBuilder private func preview(_ plan: MainlandPositions.Review) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(plan.changes) { change in
                    let row = change.row
                    HStack {
                        Text(verbatim: row.symbol.code + "  " + row.name).textSelection(.enabled)
                        Spacer()
                        if let available = row.sellable {
                            Text(String(format: L("ordinary.available"), available)).foregroundColor(.secondary)
                        }
                    }
                    HStack {
                        if let old = change.before {
                            Text(verbatim: "\(old.quantity) × ¥\(old.costPrice)").lineLimit(1)
                                .help(old.name + "  \(old.quantity) × ¥\(old.costPrice)")
                        } else { Text(L("ordinary.new")) }
                        Image(systemName: "arrow.right")
                        Text(verbatim: "\(row.shares) × ¥\(row.cost)")
                        Spacer()
                        Text(change.changed ? L("ordinary.change") : L("ordinary.same"))
                            .foregroundColor(change.changed ? Color.accentColor : .secondary)
                    }.monospacedDigit().font(.callout)
                    Divider()
                }
                ForEach(plan.omitted) { kept in
                    Text(kept.symbol.code + " · " + kept.name + " · " + L("ordinary.keep"))
                        .foregroundColor(.secondary)
                }
            }.padding(.trailing, 5)
        }
        Text(L("ordinary.warning")).font(.caption).foregroundColor(.secondary)
        HStack {
            Text(String(format: L("ordinary.count"), plan.changeCount))
            Spacer()
            Button(L("action.cancel")) { review = nil; issue = nil }
            Button(L("ordinary.apply")) { confirm = true }.disabled(plan.changeCount == 0)
        }
    }

    private func focusTerminal() {
        let names = ["东方财富", "东方财富证券", "东方财富Mac版", "东方财富证券交易"]
        let matches = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated && names.contains($0.localizedName ?? "")
        }
        let alert = NSAlert()
        guard matches.count == 1, let app = matches.first, let path = app.bundleURL?.path else {
            alert.messageText = L("ordinary.noApp")
            alert.runModal()
            return
        }
        alert.messageText = L("ordinary.checkApp")
        alert.informativeText = path
        alert.addButton(withTitle: L("action.cancel"))
        alert.addButton(withTitle: L("ordinary.switch"))
        if alert.runModal() == .alertSecondButtonReturn && !refresher.privacyHidden && !app.isTerminated {
            if !app.activate(options: []) {
                let failed = NSAlert()
                failed.messageText = L("ordinary.noApp")
                failed.runModal()
            }
        }
    }

    private func select() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .tabSeparatedText, .plainText]
        guard panel.runModal() == .OK, let url = panel.url, !refresher.privacyHidden,
              let scope = refresher.snapshot.portfolioID, let container else { return }
        review = nil
        issue = nil
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let table = try await Task.detached { () throws -> MainlandPositions in
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    let file = try FileHandle(forReadingFrom: url)
                    defer { try? file.close() }
                    let size = try file.seekToEnd()
                    guard size <= UInt64(CashImport.limit) else { throw MainlandPositions.Failure.format }
                    try file.seek(toOffset: 0)
                    let bytes = try file.read(upToCount: CashImport.limit + 1) ?? Data()
                    guard bytes.count == size, try file.seekToEnd() == size else { throw StoreError.changed }
                    return try MainlandPositions(bytes)
                }.value
                guard !refresher.privacyHidden, scope == refresher.snapshot.portfolioID else { return }
                let data = try container.portfolios.loadPortfolio()
                guard let selected = data.portfolio, selected.id == scope else { throw StoreError.changed }
                review = try MainlandPositions.Review(table, account: selected, holdings: data.holdings)
            } catch { issue = error.localizedDescription }
        }
    }

    private func apply(_ plan: MainlandPositions.Review) {
        guard let container, !refresher.privacyHidden, refresher.snapshot.portfolioID == plan.account.id else { return }
        do {
            try container.portfolios.applyPositions(plan)
            review = nil
            changed()
            dismiss()
        } catch {
            review = nil
            issue = error.localizedDescription
        }
    }
}
