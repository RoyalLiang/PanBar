import SwiftUI
import Charts

/// Account selection is shared by the status item, the popover and analytics.
/// Watchlists and alerts remain independent of the selected account.
struct PortfolioSelector: View {
    let container: DependencyContainer
    @EnvironmentObject private var refresher: QuoteRefresher
    @State private var accounts: [Portfolio] = []

    private var name: String {
        refresher.privacyHidden ? L("privacy.hidden") : (refresher.snapshot.portfolioName ?? L("portfolio.all"))
    }

    var body: some View {
        Menu {
            if !refresher.privacyHidden {
                Picker(L("portfolio.account"), selection: Binding(
                    get: { refresher.snapshot.portfolioID }, set: select
                )) {
                    Text(L("portfolio.all")).tag(UUID?.none)
                    ForEach(accounts) { account in
                        Text(verbatim: account.name).tag(Optional(account.id))
                    }
                }
                .pickerStyle(.inline).labelsHidden()
                Divider()
                Button(L("portfolio.accounts")) { SettingsWindowController.shared.show(pane: .accounts) }
            }
        } label: {
            Text(verbatim: name).lineLimit(1).truncationMode(.middle)
        }
        .labelStyle(.titleOnly)
        .menuIndicator(.visible)
        .fixedSize(horizontal: false, vertical: true)
        .disabled(refresher.privacyHidden)
        .accessibilityLabel(Text(L("portfolio.account")))
        .accessibilityValue(Text(verbatim: name))
        .help(name)
        .onAppear {
            do { accounts = try container.portfolios.accounts() }
            catch { NSAlert(error: error).runModal() }
        }
    }

    private func select(_ id: UUID?) {
        do {
            try container.portfolios.select(id)
            container.refresher.portfolioDidChange()
        } catch { NSAlert(error: error).runModal() }
    }
}

/// Grouped forms align LabeledContent on the first text baseline. A menu has
/// its own insets, so center the label and control within the same row.
struct PortfolioScopeRow: View {
    let container: DependencyContainer

    var body: some View {
        SettingsControlRow(L("performance.scope")) {
            PortfolioSelector(container: container)
        }
    }
}

struct AccountsPane: View {
    @Environment(\.container) private var container
    @EnvironmentObject private var refresher: QuoteRefresher
    @State private var accounts: [Portfolio] = []
    @State private var holdings: [Holding] = []
    @State private var trades: [Trade] = []
    @State private var daily: [DailyValue] = []
    @State private var editing: Portfolio?
    @State private var showTrade = false
    @State private var showPractice = false
    @State private var showOrdinary = false
    @State private var showWebTrading = false
    @State private var cashAccount: Portfolio?
    @State private var days = 30
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section(L("portfolio.accounts")) {
                HStack {
                    if let container { PortfolioSelector(container: container).id(accounts.map { $0.id.uuidString + $0.name }) }
                    Spacer()
                    Button(L("portfolio.add")) {
                        editing = Portfolio(name: "", baseCurrency: refresher.snapshot.baseCurrency)
                    }
                }
                ForEach(accounts) { account in
                    HStack {
                        Text(verbatim: account.name).lineLimit(1).truncationMode(.middle).help(account.name)
                        Spacer()
                        if !account.included { Text(L("portfolio.excluded")).foregroundColor(.secondary) }
                        Text(account.baseCurrency.rawValue)
                        Button(L("cash.title")) { cashAccount = account }
                        Button(L("action.edit")) { editing = account }
                    }
                }
            }
            if let errorMessage { Text(errorMessage).foregroundColor(.red) }
            if !refresher.privacyHidden {
                Section {
                    SettingsControlRow(L("ordinary.title")) {
                        Button(L("web.open")) { showWebTrading = true }
                    }
                    SettingsControlRow(L("web.files")) {
                        Button(L("ordinary.open")) { showOrdinary = true }
                    }
                    Text(L("web.summary")).font(.caption).foregroundColor(.secondary)
                }
                Section {
                    SettingsControlRow(L("paper.title")) {
                        Button(L("paper.enter")) { showPractice = true }
                    }
                    Text(L("paper.notice")).font(.caption).foregroundColor(.secondary)
                }
                trend
                ledger
            } else { Text(L("privacy.hidden")) }
        }
        .formStyle(.grouped)
        .onAppear(perform: reload)
        .onChange(of: refresher.snapshot.portfolioID) { _ in reload() }
        .onChange(of: refresher.lastRecord) { record in
            guard let record else { return }
            if let index = daily.firstIndex(where: { $0.id == record.id }) {
                daily[index] = record
            } else {
                daily.append(record)
            }
        }
        .sheet(item: $cashAccount) { account in
            CashLedgerSheet(account: account, currency: account.baseCurrency)
        }
        .sheet(item: $editing) { account in
            if let container {
                AccountEditor(account: account) { updated in
                    try container.portfolios.save(updated)
                    refresh()
                }
            }
        }
        .sheet(isPresented: $showWebTrading) { EastMoneyWebSheet(changed: refresh) }
        .sheet(isPresented: $showOrdinary) { EastMoneyAccountSheet(changed: refresh) }
        .sheet(isPresented: $showPractice) { BrokerPracticeSheet() }
        .sheet(isPresented: $showTrade) {
            if let container {
                TradeEditor(accounts: accounts, holdings: holdings, initial: refresher.snapshot.portfolioID) { entry, holding in
                    try container.portfolios.post(entry, against: holding)
                    refresh()
                }
            }
        }
    }

    private var trend: some View {
        let snap = refresher.snapshot
        let start = Calendar.current.date(byAdding: .day, value: 1 - days, to: Date()) ?? Date()
        let firstDay = MarketClock.dateString(start, tz: .current)
        let values = daily.filter {
            $0.account == snap.portfolioID && $0.currency == snap.baseCurrency && $0.day >= firstDay
        }.sorted { $0.day < $1.day }
        return Section(L("portfolio.trend") + " · " + snap.baseCurrency.rawValue) {
            Picker(L("portfolio.period"), selection: $days) {
                ForEach([7, 30, 90, 365], id: \.self) { n in Text(String(format: L("portfolio.days"), n)).tag(n) }
            }.adaptiveSegments()
            if !values.isEmpty {
                Chart(values) { point in
                    LineMark(x: .value("Day", point.day), y: .value("Value", NSDecimalNumber(decimal: point.value).doubleValue))
                        .symbol(.circle)
                }
                .frame(height: 130)
                .chartXAxis(.hidden)
                HStack {
                    Text(values.first?.day ?? "")
                    Spacer()
                    Text(values.last?.day ?? "")
                }.font(.caption)
            }
            Text(L("portfolio.trendHint")).font(.caption).foregroundColor(.secondary)
            if snap.hasCompleteValuation && snap.totalAssets > 0 {
                ForEach(Market.allCases, id: \.self) { market in
                    let amount = snap.positions.filter { $0.holding.symbol.market == market }
                        .compactMap(\.baseMarketValue).reduce(Decimal.zero, +)
                    let share = NSDecimalNumber(decimal: amount / snap.totalAssets).doubleValue
                    HStack {
                        Text(market.displayName).frame(width: 64, alignment: .leading)
                        ProgressView(value: min(1, max(0, share)))
                        Text(share.formatted(.percent.precision(.fractionLength(1)))).monospacedDigit()
                    }
                }
            }
        }
    }

    private var ledger: some View {
        let scope = refresher.snapshot.portfolioID
        let ids = Set(accounts.filter(\.included).map(\.id))
        let rows = trades.filter { trade in scope.map { $0 == trade.account } ?? ids.contains(trade.account) }
        return Section(L("trade.ledger")) {
            Button(L("trade.add")) { showTrade = true }
            Text(L("trade.hint")).font(.caption).foregroundColor(.secondary)
            ForEach(Currency.allCases, id: \.self) { currency in
                let matching = rows.filter { $0.symbol.market.defaultCurrency == currency }
                if !matching.isEmpty {
                    LabeledContent(L("trade.realized"), value: currency.format(matching.map(\.realized).reduce(Decimal.zero, +)))
                }
            }
            ForEach(Array(rows.reversed())) { trade in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(trade.symbol.code).bold()
                        Text(L("trade." + trade.kind.rawValue))
                        Spacer()
                        Text(trade.date, style: .date)
                    }
                    Text((accounts.first { $0.id == trade.account }?.name ?? "") + " · " + trade.detail)
                        .font(.caption).foregroundColor(.secondary)
                }
            }
        }
    }

    private func refresh() {
        reload()
        container?.refresher.portfolioDidChange()
    }

    private func reload() {
        guard let container else { return }
        do {
            accounts = try container.portfolios.accounts()
            holdings = try container.holdingsRepo.all()
            trades = try container.portfolios.list(Trade.self)
            daily = try container.portfolios.list(DailyValue.self)
            errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
    }
}

private extension Trade {
    var detail: String {
        let currency = symbol.market.defaultCurrency
        let gross = kind == .split ? "×\(quantity)" : "\(quantity) × " + currency.format(price, fractionDigits: 3)
        return gross + " · " + L("trade.fee") + " " + currency.format(fee) + " · " + L("trade.realized") + " " + currency.format(realized)
    }
}

struct AccountEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var account: Portfolio
    var save: (Portfolio) throws -> Void
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Form {
                TextField(L("col.name"), text: $account.name)
                Picker(L("settings.baseCurrency"), selection: $account.baseCurrency) {
                    ForEach(Currency.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Toggle(L("portfolio.include"), isOn: $account.included)
                if let errorMessage { Text(errorMessage).foregroundColor(.red) }
            }
            EditorActions(cancel: { dismiss() }, save: commit)
        }
        .panBarControls().padding(PaneMetrics.inset).frame(width: 400)
    }

    private func commit() {
        do { try save(account); dismiss() }
        catch { errorMessage = error.localizedDescription }
    }
}

struct TradeEditor: View {
    @Environment(\.dismiss) private var dismiss
    let accounts: [Portfolio]
    let holdings: [Holding]
    let initial: UUID?
    var save: (Trade, Holding) throws -> Void
    @State private var account = Portfolio.defaultID
    @State private var selection: UUID?
    @State private var kind = Trade.Kind.buy
    @State private var market = Market.a
    @State private var code = ""
    @State private var quantity = ""
    @State private var price = ""
    @State private var fee = "0"
    @State private var executed = Date()
    @State private var preSplit = ""
    @State private var errorMessage: String?

    private var candidates: [Holding] { holdings.filter { $0.account == account } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Form {
                Picker(L("portfolio.account"), selection: $account) {
                    ForEach(accounts) { Text($0.name).tag($0.id) }
                }.onChange(of: account) { _ in selection = nil }
                DatePicker(L("trade.executionDate"), selection: $executed, in: ...Date())
                Picker(L("trade.kind"), selection: $kind) {
                    ForEach(Trade.Kind.allCases, id: \.self) { Text(L("trade." + $0.rawValue)).tag($0) }
                }.onChange(of: kind) { next in
                    if next != .buy && selection == nil { selection = candidates.first?.id }
                }
                SearchableChoice(title: L("col.symbol"), items: candidates.map { holding in
                    ChoiceItem(id: holding.id, symbol: holding.symbol, name: holding.name, detail: "\(holding.quantity)")
                }, selection: $selection, emptyTitle: kind == .buy ? L("trade.new") : L("trade.select"))
                if selection == nil && kind == .buy {
                    Picker(L("col.market"), selection: $market) {
                        ForEach(Market.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    TextField(L("col.symbol"), text: $code)
                }
                if kind != .dividend {
                    TextField(kind == .split ? L("trade.ratio") : L("col.qty"), text: $quantity)
                }
                if kind == .split {
                    TextField(L("day.previousClose"), text: $preSplit)
                }
                if kind != .split {
                    TextField(kind == .dividend ? L("trade.gross") : L("trade.price"), text: $price)
                    TextField(L("trade.fee"), text: $fee)
                }
                if let errorMessage { Text(errorMessage).foregroundColor(.red) }
            }
            EditorActions(cancel: { dismiss() }, save: submit)
        }
        .panBarControls().padding(PaneMetrics.inset).frame(width: 460)
        .onAppear { account = initial ?? Portfolio.defaultID }
    }

    private func submit() {
        let holding: Holding
        if let current = candidates.first(where: { $0.id == selection }) {
            holding = current
        } else if kind == .buy && selection == nil {
            let symbol = SymbolID(code: code, market: market)
            holding = Holding(portfolioID: account, symbol: symbol, name: symbol.code, quantity: 0, costPrice: 0)
        } else { errorMessage = L("trade.select"); return }
        guard let qty = MarketNumber.parse(kind == .dividend ? "1" : quantity),
              let amount = MarketNumber.parse(kind == .split ? "0" : price),
              let fees = MarketNumber.parse(kind == .split ? "0" : fee) else {
            errorMessage = L("store.invalid")
            return
        }
        var trade = Trade(date: executed, account: account, holdingID: holding.id, symbol: holding.symbol,
                          kind: kind, quantity: qty, price: amount, fee: fees)
        if kind == .split, !preSplit.isEmpty {
            guard let prior = MarketNumber.parse(preSplit), prior > 0 else { errorMessage = L("store.invalid"); return }
            trade.splitPreviousClose = prior
        }
        do { try save(trade, holding); dismiss() }
        catch Trade.Validation.outOfOrder { errorMessage = L("trade.outOfOrder") }
        catch Trade.Validation.insufficientShares { errorMessage = L("trade.insufficient") }
        catch Trade.Validation.invalid { errorMessage = L("store.invalid") }
        catch { errorMessage = error.localizedDescription }
    }
}
