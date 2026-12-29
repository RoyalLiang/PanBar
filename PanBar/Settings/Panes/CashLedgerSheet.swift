import SwiftUI
import AppKit
import UniformTypeIdentifiers

private struct CashDisplay: Sendable {
    let ledger: CashLedger
    let rows: [CashLine]
    let report: CashReport

    init(_ ledger: CashLedger) {
        self.ledger = ledger
        rows = Array(ledger.ordered.reversed())
        report = CashReport(ledger)
    }
}

struct CashLedgerSheet: View {
    let account: Portfolio
    @State var currency: Currency
    @Environment(\.container) private var container
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var refresher: QuoteRefresher
    @State private var display: CashDisplay?
    @State private var adding = false
    @State private var pending: CashImport?
    @State private var broker: BrokerTable?
    @State private var annotating: CashLine?
    @State private var removing: CashLine?
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("cash.title") + " · " + account.name).font(.title2.bold()).lineLimit(1)
                    .truncationMode(.middle).help(account.name)
                Spacer()
                Picker(L("cash.currency"), selection: $currency) {
                    ForEach(Currency.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().frame(width: 95).disabled(busy)
                Button(L("history.done")) { dismiss() }.disabled(busy).keyboardShortcut(.cancelAction)
            }
            Text(L("cash.scope")).font(.caption).foregroundColor(.secondary)
            if let problem { Text(problem).foregroundColor(.red).font(.callout) }
            if let display, display.ledger.currency == currency {
                CashSummary(report: display.report)
                HStack {
                    Button(L("cash.add")) { adding = true }
                    Button(L("cash.import")) { choose(display.ledger) }
                    Button(L("broker.title")) { choose(display.ledger, mapping: true) }
                    Button(L("cash.template")) { saveExample() }
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    Text(String(format: L("cash.total"), display.rows.count)).foregroundColor(.secondary)
                }.disabled(busy)
                List(display.rows) { line in
                    HStack {
                        CashLineView(line: line)
                        if line.action == .balance || (currency != account.baseCurrency && line.external != 0 && !line.isExchange) {
                            Button { annotating = line } label: {
                                Image(systemName: line.fx != nil || line.classes != nil ? "chart.pie.fill" : "chart.pie")
                            }.help(L("assets.detail")).accessibilityLabel(L("assets.detail")).disabled(busy)
                        }
                        Button(role: .destructive) { removing = line } label: {
                            Image(systemName: "trash")
                        }.disabled(busy).accessibilityLabel(L("action.delete"))
                    }
                }
            } else if problem == nil { ProgressView() }
            Spacer(minLength: 0)
            Text(L("cash.exchange")).font(.caption).foregroundColor(.secondary)
        }
        .padding(18).frame(width: 660, height: 605)
        .task(id: currency) { await load(currency) }
        .interactiveDismissDisabled(busy)
        .onChange(of: refresher.privacyHidden) { hidden in if hidden { dismiss() } }
        .sheet(isPresented: $adding) {
            if let ledger = display?.ledger {
                CashEntryEditor(ledger: ledger) { result in
                    adding = false
                    persist(result, replacing: ledger)
                }
            }
        }
        .sheet(item: $annotating) { line in
            if let ledger = display?.ledger {
                StatementDetailEditor(line: line, ledger: ledger, base: account.baseCurrency) { next in
                    annotating = nil
                    persist(next, replacing: ledger)
                }
            }
        }
        .sheet(item: $broker) { table in
            if let ledger = display?.ledger {
                BrokerMappingView(table: table, ledger: ledger, account: account.name, mapping: table.suggested) { item in
                    broker = nil
                    persist(item.result, replacing: item.original)
                }
            }
        }
        .sheet(item: $pending) { item in
            CashPreview(item: item, account: account.name) {
                pending = nil
                persist(item.result, replacing: item.original)
            }
        }
        .alert(item: $removing) { line in
            SwiftUI.Alert(title: Text(L("cash.remove")), message: Text(verbatim: line.day + " · " + line.id),
                          primaryButton: .destructive(Text(L("action.delete"))) {
                if let ledger = display?.ledger { persist(ledger.removing(line), replacing: ledger) }
            }, secondaryButton: .cancel())
        }
    }

    private func load(_ unit: Currency) async {
        guard let repo = container?.portfolios else { return }
        display = nil
        problem = nil
        do {
            let ledger = try await repo.cashLedger(account: account.id, currency: unit)
            let content = await Task.detached { CashDisplay(ledger) }.value
            guard !Task.isCancelled, !refresher.privacyHidden, currency == unit else { return }
            display = content
        } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }

    private func persist(_ next: CashLedger, replacing old: CashLedger) {
        guard !busy, !refresher.privacyHidden, old.currency == currency, let repo = container?.portfolios else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                try await repo.saveLedger(next, replacing: old)
                let content = await Task.detached { CashDisplay(next) }.value
                display = content
                problem = nil
            } catch {
                await load(old.currency)
                problem = error.localizedDescription
            }
        }
    }

    private func choose(_ ledger: CashLedger, mapping: Bool = false) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = mapping ? [.commaSeparatedText, .tabSeparatedText, .plainText] : [.commaSeparatedText]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, !refresher.privacyHidden else { return }
        busy = true
        problem = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                let batch = try await Task.detached { () throws -> (BrokerTable?, CashImport?) in
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    let file = try FileHandle(forReadingFrom: url)
                    defer { try? file.close() }
                    let size = try file.seekToEnd()
                    guard size <= UInt64(CashImport.limit) else { throw CashFailure.tooLarge }
                    try file.seek(toOffset: 0)
                    let bytes = try file.read(upToCount: CashImport.limit + 1) ?? Data()
                    guard UInt64(bytes.count) == size, try file.seekToEnd() == size else {
                        throw StoreError.changed
                    }
                    if mapping { return (try BrokerTable(bytes), nil) }
                    return (nil, try CashImport.parse(bytes, ledger: ledger))
                }.value
                guard !refresher.privacyHidden else { return }
                broker = batch.0
                pending = batch.1
            } catch { problem = error.localizedDescription }
        }
    }

    private func saveExample() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "PanBar-example-" + currency.rawValue + ".csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try CashImport.example(currency).write(to: url, atomically: true, encoding: .utf8) }
        catch { problem = error.localizedDescription }
    }
}

private struct CashSummary: View {
    let report: CashReport

    private func money(_ amount: Decimal?) -> String {
        guard let amount else { return "—" }
        return amount.formatted(.number.precision(.fractionLength(2...6)))
    }

    private func rate(_ value: Double?) -> String {
        value?.formatted(.percent.precision(.fractionLength(2))) ?? "—"
    }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent(L("cash.latest") + " · " + report.currency.rawValue,
                               value: money(report.latestCash)).font(.headline)
                if let range = report.range {
                    Text(range + " · " + String(format: L("cash.outside"), report.outside)).font(.caption)
                    if let gap = report.gap {
                        Text(String(format: L("cash.gap"), gap.day, money(gap.difference))).foregroundColor(.orange)
                    } else {
                        Grid(alignment: .trailing, horizontalSpacing: 20, verticalSpacing: 3) {
                            GridRow {
                                Text(L("cash.net"))
                                Text(L("cash.charges"))
                                Text(L("cash.gain"))
                                Text(L("cash.mwr"))
                                Text(L("cash.twr"))
                            }.font(.caption).foregroundColor(.secondary)
                            GridRow {
                                Text(money(report.netExternal))
                                Text(money(report.feesAndTaxes))
                                Text(money(report.gain))
                                Text(rate(report.moneyWeighted))
                                Text(rate(report.timeWeighted))
                            }.monospacedDigit()
                        }
                    }
                    Text(L("cash.method")).font(.caption).foregroundColor(.secondary)
                } else {
                    Text(L("cash.start")).font(.callout)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
        }
    }
}

private struct CashLineView: View {
    let line: CashLine
    var body: some View {
        HStack {
            Text(verbatim: line.day)
            Text(line.action.title).frame(width: 100, alignment: .leading)
            Text(verbatim: line.id).lineLimit(1).truncationMode(.middle).help(line.id)
                .font(.caption).foregroundColor(.secondary)
            Spacer()
            Text(verbatim: String(describing: line.action == .balance ? line.amount : line.delta))
            if let equity = line.equity {
                Text(L("cash.equity") + " " + String(describing: equity)).font(.caption)
            }
        }.monospacedDigit()
    }
}

struct CashPreview: View {
    let item: CashImport
    let account: String
    let save: () -> Void
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var refresher: QuoteRefresher

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("cash.import") + " · " + account + " · " + item.original.currency.rawValue)
                .font(.title2.bold()).lineLimit(1)
            Text(String(format: L("cash.preview"), item.additions.count, item.skipped))
            if item.ignored > 0 {
                Text(String(format: L("broker.ignored"), item.ignored)).foregroundColor(.orange)
            }
            if let gap = item.gap {
                Text(String(format: L("cash.gap"), gap.day, String(describing: gap.difference)))
                    .font(.caption).foregroundColor(.orange)
            }
            Text(L("cash.verify")).font(.caption)
            List(item.additions) { line in CashLineView(line: line) }
            HStack {
                Spacer()
                Button(L("action.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("cash.confirm"), action: save).disabled(item.additions.isEmpty)
            }
        }
        .padding(18).frame(width: 610, height: 460)
        .onChange(of: refresher.privacyHidden) { hidden in if hidden { dismiss() } }
    }
}

private struct CashEntryEditor: View {
    let ledger: CashLedger
    let save: (CashLedger) -> Void
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var refresher: QuoteRefresher
    @State private var reference = ""
    @State private var day = Date()
    @State private var action: CashLine.Action = .balance
    @State private var amount = ""
    @State private var equity = ""
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("cash.add") + " · " + ledger.currency.rawValue).font(.headline)
            Form {
                TextField(L("cash.reference"), text: $reference)
                DatePicker(L("cash.date"), selection: $day, in: ...Date(), displayedComponents: .date)
                Picker(L("cash.type"), selection: $action) {
                    ForEach(CashLine.Action.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                TextField(action == .balance ? L("cash.balance") : L("cash.amount"), text: $amount)
                if action == .balance { TextField(L("cash.equity"), text: $equity) }
            }
            Text(L("cash.entryHint")).font(.caption).foregroundColor(.secondary)
            if let problem { Text(problem).foregroundColor(.red) }
            HStack {
                Spacer()
                Button(L("action.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("action.save")) { submit() }.keyboardShortcut(.defaultAction)
            }
        }.padding(18).frame(width: 430)
        .onChange(of: refresher.privacyHidden) { hidden in if hidden { dismiss() } }
    }

    private func submit() {
        do {
            let row = try CashLine.make(id: reference, day: MarketClock.dateString(day, tz: .current),
                                        action: action, amount: amount, equity: action == .balance ? equity : "")
            let next = try ledger.adding([row])
            guard next != ledger else { problem = L("cash.exists"); return }
            save(next)
        } catch { problem = error.localizedDescription }
    }
}
