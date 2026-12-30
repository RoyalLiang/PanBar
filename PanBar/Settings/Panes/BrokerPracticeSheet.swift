import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct BrokerPracticeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var refresher: QuoteRefresher
    @State private var broker: BrokerSimulation.Broker
    @State private var session: BrokerSimulation?
    @State private var preview: BrokerSimulation.Order?
    @State private var entry = Entry()
    @State private var problem: String?
    @State private var busy = false
    @State private var resetting = false

    private struct Entry: Equatable {
        var code = ""
        var price = ""
        var shares = "100"
        var side = BrokerSimulation.Side.buy
    }

    init(initial: BrokerSimulation? = nil) {
        _broker = State(initialValue: initial?.broker ?? .eastmoney)
        _session = State(initialValue: initial)
        if let order = initial?.orders.first {
            _entry = State(initialValue: Entry(code: order.code, price: NSDecimalNumber(decimal: order.price).stringValue,
                                             shares: String(order.shares), side: order.side))
        }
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
                    ticket(session)
                    Divider()
                    history(session.orders)
                } else {
                    setup
                }
            }
            if let problem {
                Text(verbatim: problem).foregroundColor(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(PaneMetrics.inset).frame(width: 640, height: session == nil ? 456 : 538).panBarControls()
        .interactiveDismissDisabled(busy)
        .onChange(of: refresher.privacyHidden) { hidden in if hidden { session = nil; dismiss() } }
        .onChange(of: entry) { _ in preview = nil; problem = nil }
        .onChange(of: broker) { _ in problem = nil }
        .confirmationDialog(L("paper.discard"), isPresented: $resetting, titleVisibility: .visible) {
            Button(L("paper.reset"), role: .destructive) { session = nil; clearTicket() }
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
            Text(L("paper.rules")).font(.callout).foregroundColor(.secondary)
            Button(L("paper.demo")) {
                session = .sample(broker)
                clearTicket()
                entry.code = "600000"
                entry.price = "10.00"
            }
            Spacer(minLength: 0)
        }.disabled(busy)
    }

    @ViewBuilder private func ticket(_ book: BrokerSimulation) -> some View {
        let position = book.positions[entry.code] ?? BrokerSimulation.Position()
        HStack {
            Text(book.broker.title).font(.headline)
            Text(origin(book)).foregroundColor(.secondary).font(.callout)
            Spacer()
            Text(L("paper.cash") + "  " + Currency.cny.format(book.cash)).monospacedDigit()
        }
        HStack(alignment: .bottom, spacing: 12) {
            field(L("col.symbol"), $entry.code)
            Menu(L("paper.holdings")) {
                ForEach(book.positions.keys.sorted(), id: \.self) { code in
                    Button(code) { entry.code = code }
                }
            }.frame(width: 112).disabled(book.positions.isEmpty)
            field(L("paper.limit"), $entry.price)
            field(L("paper.shares"), $entry.shares)
        }
        HStack {
            Picker(L("paper.side"), selection: $entry.side) {
                Text(L("trade.buy")).tag(BrokerSimulation.Side.buy)
                Text(L("trade.sell")).tag(BrokerSimulation.Side.sell)
            }.labelsHidden().pickerStyle(.segmented).frame(width: 160)
            Spacer()
            if entry.code.isEmpty {
                Text(L("paper.choose")).foregroundColor(.secondary)
            } else if book.positions[entry.code] == nil {
                Text(L("paper.unlisted")).foregroundColor(.secondary)
            } else {
                Text(String(format: L("paper.position"), position.total, position.sellable)).monospacedDigit()
            }
        }
        Text(L("paper.rules")).font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
        if let preview {
            HStack {
                Text(description(preview)).fontWeight(.medium).monospacedDigit()
                Spacer()
                Button(L("action.cancel")) { self.preview = nil }
                Button(L("paper.confirm")) { change { try $0.confirm(preview) } }.buttonStyle(.borderedProminent)
            }
        } else {
            Button(L("paper.preview")) {
                do {
                    preview = try book.preview(entry.side, code: entry.code, quantity: entry.shares, limit: entry.price)
                    problem = nil
                } catch { problem = error.localizedDescription }
            }.buttonStyle(.borderedProminent)
        }
    }

    private func field(_ title: String, _ value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundColor(.secondary)
            TextField(title, text: value).monospacedDigit()
        }
    }

    private func origin(_ book: BrokerSimulation) -> String {
        if book.source == "demo" { return L("paper.sample") }
        let name = book.source == "manual" ? L("paper.manual") : book.source.uppercased()
        guard let date = QuoteClock.compact(book.capturedAt, market: .a) else { return name }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = Market.a.timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return name + " · " + formatter.string(from: date) + " UTC+8"
    }

    private func description(_ order: BrokerSimulation.Order) -> String {
        let side = order.side == .buy ? L("trade.buy") : L("trade.sell")
        return "\(side) \(order.code) · \(order.shares) × \(Currency.cny.format(order.price)) = \(Currency.cny.format(order.amount))"
    }

    @ViewBuilder private func history(_ orders: [BrokerSimulation.Order]) -> some View {
        Text(L("paper.history")).font(.headline)
        if orders.isEmpty {
            Text(L("paper.empty")).foregroundColor(.secondary).font(.callout)
            Spacer(minLength: 0)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(orders) { order in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(description(order)).monospacedDigit()
                            HStack {
                                Text(String(format: L("paper.filled"), order.filled, order.shares))
                                if order.cancelled { Text(L("paper.cancelled")) }
                                Spacer()
                                if order.active {
                                    if order.remaining > 100 {
                                        Button(L("paper.fillLot")) { change { try $0.fill(order, shares: 100) } }
                                    }
                                    Button(L("paper.fill")) { change { try $0.fill(order, shares: order.remaining) } }
                                    Button(L("paper.cancel")) { change { try $0.cancel(order) } }
                                }
                            }.foregroundColor(.secondary).font(.callout).controlSize(.small)
                        }
                        Divider()
                    }
                }
            }
        }
    }

    private func change(_ action: (inout BrokerSimulation) throws -> Void) {
        guard !refresher.privacyHidden, var book = session else { return }
        preview = nil
        do {
            try action(&book)
            session = book
            problem = nil
        } catch { problem = error.localizedDescription }
    }

    private func clearTicket() {
        entry = Entry()
        preview = nil
        problem = nil
    }

    private func open() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url, !refresher.privacyHidden else { return }
        let selected = broker
        busy = true
        clearTicket()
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
                session = imported
                entry.code = imported.positions.keys.sorted().first ?? ""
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
