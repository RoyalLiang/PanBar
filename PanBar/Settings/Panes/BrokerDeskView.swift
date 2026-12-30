import AppKit
import SwiftUI
import Combine

struct BrokerDeskView: View {
    @State private var desk: TradingDesk
    @Binding var page: Int
    @Environment(\.container) private var container
    @EnvironmentObject private var refresher: QuoteRefresher
    @State private var entry = Entry()
    @State private var step = 0
    @State private var budget = "3000"
    @State private var lower = ""
    @State private var upper = ""
    @State private var automatic = false
    @State private var pending: TradingDesk.Rule?
    @State private var single = "50000"
    @State private var turnover = "200000"
    @State private var reserve = "0"
    @State private var weight = 100
    @State private var problem: String?
    @State private var analyzing = false

    private struct Entry: Equatable {
        var code = ""
        var price = ""
        var shares = "100"
        var side = BrokerSimulation.Side.buy
    }

    init(desk: TradingDesk, page: Binding<Int>) {
        _desk = State(initialValue: desk)
        _page = page
        var ticket = Entry()
        let last = desk.rule?.order ?? desk.book.orders.first
        ticket.code = last?.code ?? (desk.demo ? "600000" : desk.book.positions.keys.sorted().first ?? "")
        if let last {
            ticket.price = NSDecimalNumber(decimal: last.price).stringValue
            ticket.shares = String(last.shares)
            ticket.side = last.side
        } else if desk.demo {
            ticket.price = "10.00"
        }
        _entry = State(initialValue: ticket)
        if let rule = desk.rule {
            _automatic = State(initialValue: rule.automatic)
            _lower = State(initialValue: rule.lower.map { NSDecimalNumber(decimal: $0).stringValue } ?? "")
            _upper = State(initialValue: rule.upper.map { NSDecimalNumber(decimal: $0).stringValue } ?? "")
        } else if desk.demo {
            _lower = State(initialValue: "9.50")
            _upper = State(initialValue: "10.80")
        }
    }

    private var market: TradingMarket {
        if desk.demo { return .sample(step: step) }
        return TradingMarket(snapshot: refresher.snapshot, now: Date(), clock: container?.clock ?? MarketClock(),
                             online: !refresher.isOffline && !refresher.privacyHidden && !refresher.snapshotIsFromCache)
    }

    var body: some View {
        header
        Picker(L("paper.title"), selection: $page) {
            Text(L("plan.manual")).tag(0)
            Text(L("plan.title")).tag(1)
            Text(L("plan.rules")).tag(2)
            Text(L("plan.risk")).tag(3)
        }.labelsHidden().adaptiveSegments()
        .onChange(of: entry) { _ in desk.clearDraft(); problem = nil }
        .onChange(of: budget) { _ in desk.clearDraft(); problem = nil }
        .onChange(of: lower) { _ in desk.clearDraft(); problem = nil }
        .onChange(of: upper) { _ in desk.clearDraft(); problem = nil }
        .onChange(of: automatic) { _ in desk.clearDraft(); problem = nil }
        .onChange(of: page) { _ in problem = nil }
        .onChange(of: refresher.lastUpdated) { _ in observe() }
        .onReceive(Timer.publish(every: 5, on: .main, in: .common).autoconnect()) { _ in
            if !desk.demo { observe() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in stop() }
        .confirmationDialog(L("plan.authorize"), isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), titleVisibility: .visible, presenting: pending) { rule in
            Button(rule.automatic ? L("plan.auto") : L("plan.notify")) {
                attempt { try desk.arm(rule, market: market) }
            }
            Button(L("action.cancel"), role: .cancel) {}
        } message: { rule in
            Text(description(rule.order) + "\n" + bounds(rule) + "\n" + L("plan.armHint"))
        }
        if let problem { Text(problem).foregroundColor(.red).font(.callout).fixedSize(horizontal: false, vertical: true) }
        if let draft = desk.draft { confirmation(draft) }
        if desk.armed || desk.events.first != nil { status }
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if page == 3 {
                    risk
                } else {
                    ticket
                    if page == 0 { manual }
                    if page == 1 { analysis }
                    if page == 2 { conditions }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 4)
        }
    }

    private var header: some View {
        HStack {
            Text(desk.book.broker.title).font(.headline)
            Text(origin(desk.book)).foregroundColor(.secondary).font(.callout)
            Spacer()
            Text(L("paper.cash") + "  " + Currency.cny.format(desk.book.cash)).monospacedDigit()
        }
    }

    private var ticket: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom, spacing: 12) {
                field(L("col.symbol"), $entry.code)
                Menu(L("paper.holdings")) {
                    ForEach(desk.book.positions.keys.sorted(), id: \.self) { code in
                        Button(code) { entry.code = code }
                    }
                }.frame(width: 112).disabled(desk.book.positions.isEmpty)
                if page == 1 {
                    field(L("plan.budget"), $budget)
                } else {
                    field(L("paper.limit"), $entry.price)
                    field(L("paper.shares"), $entry.shares)
                }
            }
            HStack {
                if page != 1 {
                    Picker(L("paper.side"), selection: $entry.side) {
                        Text(L("trade.buy")).tag(BrokerSimulation.Side.buy)
                        Text(L("trade.sell")).tag(BrokerSimulation.Side.sell)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 155)
                }
                Spacer()
                if entry.code.isEmpty {
                    Text(L("paper.choose")).foregroundColor(.secondary)
                } else if let position = desk.book.positions[entry.code] {
                    Text(String(format: L("paper.position"), position.total, position.sellable)).monospacedDigit()
                } else {
                    Text(L("paper.unlisted")).foregroundColor(.secondary)
                }
            }
            if page != 0 {
                HStack {
                    Text(L("plan.mark") + " " + (market.quotes[entry.code].map { Currency.cny.format($0.price) } ?? "—"))
                    Spacer()
                    if desk.demo && !desk.armed {
                        Text("\(step + 1) / \(TradingMarket.lastStep + 1)").monospacedDigit()
                        Button(L("plan.advance")) {
                            step += 1
                            observe()
                        }.disabled(step >= TradingMarket.lastStep)
                    }
                }.font(.callout)
            }
        }.disabled(desk.armed || analyzing)
    }

    private func order() throws -> BrokerSimulation.Order {
        try desk.book.preview(entry.side, code: entry.code, quantity: entry.shares, limit: entry.price)
    }

    private var manual: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("paper.rules")).font(.caption).foregroundColor(.secondary)
            Button(L("paper.preview")) {
                attempt { try desk.preview(order(), market: market) }
            }.disabled(desk.armed || analyzing)
            Divider()
            history(desk.book.orders)
        }
    }

    private func confirmation(_ draft: TradingDesk.Draft) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if let signal = draft.signal {
                Text(signal.day + " · " + signal.setup.detail).font(.callout)
                Text(source(signal) + " · " + signal.explanation).font(.caption).lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true).help(signal.explanation)
            }
            if draft.rule != nil { Text(L("plan.triggered")).font(.headline) }
            HStack {
                Text(description(draft.order)).fontWeight(.medium).monospacedDigit()
                Spacer()
                Button(L("action.cancel")) { desk.clearDraft() }
                Button(L("paper.confirm")) {
                    if draft.signal != nil { analyze(confirming: draft) }
                    else { attempt { try desk.confirm(draft, market: market) } }
                }.buttonStyle(.borderedProminent).disabled(analyzing)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
    }

    private func source(_ signal: TradingSignal) -> String {
        switch signal.origin {
        case .sample: return L("paper.sample")
        case .rules: return L("plan.localRules")
        case .local: return L("plan.localAI")
        case .remote: return L("plan.remoteAI")
        }
    }

    private var analysis: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("plan.analysisHint")).fixedSize(horizontal: false, vertical: true)
            if !desk.demo {
                Text(L("plan.coverage")).foregroundColor(.secondary).font(.callout)
            }
            Button(L("plan.generate")) { analyze(confirming: nil) }.disabled(analyzing || desk.armed)
            if analyzing { ProgressView().controlSize(.small) }
        }
    }

    private func analyze(confirming previous: TradingDesk.Draft?) {
        let code = entry.code
        let symbol = SymbolID(code: code, market: .a)
        let scope = refresher.snapshot.portfolioID
        guard BrokerSimulation.supports(code), !analyzing else { problem = L("paper.invalidCode"); return }
        analyzing = true
        problem = nil
        Task { @MainActor in
            defer { analyzing = false }
            do {
                let signal: TradingSignal
                if desk.demo && code == "600000" {
                    signal = .sample
                } else {
                    let key = ResearchBook(scope: scope, symbol: symbol).id
                    guard !desk.demo, let container, let book = try await container.portfolios.research(key),
                          scope == refresher.snapshot.portfolioID else { throw TradingDesk.Failure.evidence }
                    let now = Date()
                    let calendar = ResearchCalendar(market: .a, now: now, clock: container.clock, depth: 45)
                    signal = try TradingSignal(book: book, calendar: calendar,
                                               ledger: refresher.watchAssistant.remote.ledger(scope), now: now)
                }
                guard !refresher.privacyHidden, !desk.armed, code == entry.code else { return }
                if let previous {
                    guard previous.signal == signal else { throw TradingDesk.Failure.expired }
                    try desk.confirm(previous, market: market)
                } else {
                    guard let amount = BrokerSimulation.money(budget) else { throw TradingDesk.Failure.limits }
                    try desk.propose(signal, budget: amount, market: market)
                }
            } catch {
                desk.clearDraft()
                problem = error.localizedDescription
            }
        }
    }

    private var conditions: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                field(entry.side == .sell ? L("plan.stopLoss") : L("plan.lower"), $lower)
                field(entry.side == .sell ? L("plan.takeProfit") : L("plan.upper"), $upper)
            }.disabled(desk.armed)
            Toggle(L("plan.auto"), isOn: $automatic).disabled(desk.armed)
            Text(L("plan.armHint")).font(.callout).foregroundColor(.secondary)
            if !desk.demo { Text(L("plan.coverage")).font(.caption).foregroundColor(.secondary) }
            Button(L("plan.arm")) {
                attempt {
                    func parse(_ value: String) throws -> Decimal? {
                        if value.isEmpty { return nil }
                        guard let price = BrokerSimulation.money(value) else { throw TradingDesk.Failure.trigger }
                        return price
                    }
                    pending = try TradingDesk.Rule(order: order(), lower: parse(lower), upper: parse(upper),
                                                   automatic: automatic)
                }
            }.disabled(desk.armed || analyzing)
        }
    }

    private func bounds(_ rule: TradingDesk.Rule) -> String {
        [rule.lower.map { "≤ " + Currency.cny.format($0) }, rule.upper.map { "≥ " + Currency.cny.format($0) }]
            .compactMap { $0 }.joined(separator: "  /  ")
    }

    private var status: some View {
        HStack {
            if let rule = desk.rule {
                Text((rule.automatic ? L("plan.auto") : L("plan.notify")) + " · " + rule.order.code + " " + bounds(rule))
            } else if let o = desk.working {
                Text(L("plan.working") + " · " + description(o))
            } else if let event = desk.events.first {
                Text(event.text).lineLimit(2)
            }
            Spacer()
            if desk.armed {
                if desk.demo {
                    Button(L("plan.advance")) { step += 1; observe() }.disabled(step >= TradingMarket.lastStep)
                }
                Button(L("plan.stop"), role: .destructive) { stop() }
            }
        }.font(.callout)
    }

    private var risk: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                field(L("plan.single"), $single)
                field(L("plan.turnover"), $turnover)
                field(L("plan.reserve"), $reserve)
            }
            Stepper(L("plan.weight") + " \(weight)%", value: $weight, in: 1...100)
            Text(L("plan.limitsHint")).font(.caption).foregroundColor(.secondary)
            HStack {
                Text(L("plan.used") + " " + Currency.cny.format(desk.committed))
                Spacer()
                Button(L("plan.apply")) {
                    attempt {
                        guard let cap = BrokerSimulation.money(single), let total = BrokerSimulation.money(turnover),
                              let cash = BrokerSimulation.money(reserve) else { throw TradingDesk.Failure.limits }
                        try desk.configure(.init(single: cap, turnover: total, reserve: cash, weight: weight), at: market.now)
                    }
                }
            }
            Divider()
            Text(L("plan.events")).font(.headline)
            ForEach(desk.events) { event in
                HStack {
                    Text(event.time, style: .time).foregroundColor(.secondary)
                    Text(event.text)
                }
            }
        }
    }

    private func attempt(_ action: () throws -> Void) {
        do { try action(); problem = nil }
        catch { problem = error.localizedDescription }
    }

    private func stop() { desk.stop(at: market.now, reason: L("plan.stopped")) }
    private func observe() {
        guard desk.armed, !refresher.privacyHidden else { return }
        desk.observe(market)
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
        return name + " · " + BrokerTime.display(book.capturedAt)
    }

    private func description(_ order: BrokerSimulation.Order) -> String {
        let side = order.side == .buy ? L("trade.buy") : L("trade.sell")
        return "\(side) \(order.code) · \(order.shares) × \(Currency.cny.format(order.price)) = \(Currency.cny.format(order.amount))"
    }

    @ViewBuilder private func history(_ orders: [BrokerSimulation.Order]) -> some View {
        Text(L("paper.history")).font(.headline)
        if orders.isEmpty {
            Text(L("paper.empty")).foregroundColor(.secondary).font(.callout)

        } else {
            Group {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(orders) { order in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(description(order)).monospacedDigit()
                            HStack {
                                Text(String(format: L("paper.filled"), order.filled, order.shares))
                                if order.cancelled { Text(L("paper.cancelled")) }
                                Spacer()
                                if order.active && order.id != desk.working?.id {
                                    if order.remaining > 100 {
                                        Button(L("paper.fillLot")) { attempt { try desk.fill(order, shares: 100, market: market) } }
                                    }
                                    Button(L("paper.fill")) { attempt { try desk.fill(order, shares: order.remaining, market: market) } }
                                    Button(L("paper.cancel")) { attempt { try desk.cancel(order, at: market.now) } }
                                }
                            }.foregroundColor(.secondary).font(.callout).controlSize(.small)
                        }
                        Divider()
                    }
                }
            }
        }
    }
}
