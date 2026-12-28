import SwiftUI

struct AssetsPane: View {
    @Environment(\.container) private var container
    @EnvironmentObject private var refresher: QuoteRefresher
    @EnvironmentObject private var navigation: SettingsNavigation
    @State private var report: AssetReport?
    @State private var errorText: String?
    @State private var editing: Currency?
    @State private var revision = 0
    private var snap: PortfolioSnapshot { refresher.snapshot }

    var body: some View {
        Form {
            Section(L("assets.title")) {
                HStack {
                    Text(snap.portfolioName ?? L("portfolio.all")).bold()
                    if let container { PortfolioSelector(container: container) }
                    Spacer()
                    Text(snap.baseCurrency.rawValue)
                }
                if snap.portfolioID == nil {
                    Text(L("cash.select")).foregroundColor(.secondary)
                } else {
                    HStack {
                        Text(L("cash.title"))
                        Spacer()
                        ForEach(Currency.allCases, id: \.self) { unit in
                            Button(unit.rawValue) { editing = unit }
                        }
                    }
                    Text(L("assets.help")).font(.caption).foregroundColor(.secondary)
                }
                if let errorText { Text(errorText).foregroundColor(.red) }
            }
            if let report {
                Section(L("assets.statement")) {
                    ForEach(report.ledgers) { ledger in
                        if let last = ledger.ordered.last(where: { $0.action == .balance }), let equity = last.equity
                        {
                            LabeledContent(
                                ledger.currency.rawValue + " · " + last.day,
                                value: ledger.currency.format(equity))
                        }
                    }
                    if let issue = report.issue {
                        Text(issue.title + " " + report.detail).foregroundColor(.orange)
                    }
                    if let total = report.total {
                        LabeledContent(L("cash.equity"), value: report.base.format(total)).bold()
                        rows(report.allocation, in: report.base, total: total)
                    }
                    if let net = report.net, let gain = report.gain, let start = report.start, let end = report.end {
                        Text(start + " – " + end).font(.caption)
                        LabeledContent(L("cash.net"), value: report.base.format(net))
                        LabeledContent(L("cash.gain"), value: report.base.format(gain))
                        LabeledContent(
                            L("cash.mwr"),
                            value: report.moneyWeighted?.formatted(.percent.precision(.fractionLength(2))) ?? "—")
                    }
                    Text(L("assets.scope")).font(.caption).foregroundColor(.secondary)
                }
            }
            if let report, report.total != nil {
                StatementStressPanel(report: report)
            }
            Section(L("assets.live")) {
                if let amounts = AssetClass.live(snap) {
                    rows(amounts, in: snap.baseCurrency, total: snap.totalAssets)
                }
                Text(L("assets.liveHint")).font(.caption).foregroundColor(.secondary)
                Button(L("ai.title")) {
                    navigation.analysisTopic = .allocation
                    navigation.selectedPane = .analysis
                }
            }
        }
        .formStyle(.grouped)
        .task(id: revision) {
            guard let scope = snap.portfolioID, let repo = container?.portfolios else { return }
            do {
                let value = try await repo.assetReport(account: scope, base: snap.baseCurrency)
                if !Task.isCancelled {
                    report = value
                    errorText = nil
                }
            } catch {
                if !Task.isCancelled {
                    report = nil
                    errorText = error.localizedDescription
                }
            }
        }
        .sheet(
            isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } }),
            onDismiss: { revision += 1 }
        ) {
            if let id = snap.portfolioID, let currency = editing {
                CashLedgerSheet(
                    account: Portfolio(id: id, name: snap.portfolioName ?? "", baseCurrency: snap.baseCurrency),
                    currency: currency)
            }
        }
    }

    private func rows(_ amounts: [AssetClass: Decimal], in currency: Currency, total: Decimal) -> some View {
        ForEach(AssetClass.allCases) { kind in
            if let amount = amounts[kind] {
                HStack {
                    Text(kind.title).frame(width: 110, alignment: .leading)
                    if total > 0 {
                        let share = NSDecimalNumber(decimal: amount / total).doubleValue
                        ProgressView(value: min(1, max(0, share)))
                        Text(share.formatted(.percent.precision(.fractionLength(1))))
                    }
                    Spacer()
                    Text(currency.format(amount)).monospacedDigit()
                }
            }
        }
    }
}

struct StatementDetailEditor: View {
    let line: CashLine
    let ledger: CashLedger
    let base: Currency
    let save: (CashLedger) -> Void
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var refresher: QuoteRefresher
    @State private var fields: [AssetClass: String] = [:]
    @State private var rate = ""
    @State private var errorText: String?
    private let kinds: [AssetClass] = [.stock, .etf, .fund, .bond]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(line.day + " · " + line.action.title + " · " + ledger.currency.rawValue).font(.headline)
            Form {
                if ledger.currency != base {
                    TextField("1 " + ledger.currency.rawValue + " → " + base.rawValue, text: $rate)
                    if let old = line.fx, old.base != base { Text(L("assets.oldFX") + " " + old.base.rawValue) }
                }
                if let equity = line.equity {
                    LabeledContent(L("assets.nonCash"), value: String(describing: equity - line.amount))
                    ForEach(kinds) { kind in
                        TextField(kind.title, text: Binding(get: { fields[kind] ?? "" }, set: { fields[kind] = $0 }))
                    }
                }
                StatementPricingEditor(currency: ledger.currency, date: line.day, fields: $fields)
            }
            Text(L("assets.detailHint")).font(.caption).foregroundColor(.secondary)
            if let errorText { Text(errorText).foregroundColor(.red) }
            HStack {
                Spacer()
                Button(L("action.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("action.save")) { submit() }.keyboardShortcut(.defaultAction)
            }
        }.padding(18).frame(width: 460, height: 530)
            .onAppear {
                if let fx = line.fx, fx.base == base { rate = String(describing: fx.value) }
                fields = (line.classes ?? [:]).mapValues { String(describing: $0) }
            }
            .onChange(of: refresher.privacyHidden) { hidden in if hidden { dismiss() } }
    }

    private func submit() {
        do {
            var fx = line.fx
            if ledger.currency != base {
                if rate.isEmpty {
                    fx = nil
                } else {
                    guard let value = MarketNumber.parse(rate) else { throw CashFailure.invalid }
                    fx = HistoricRate(base: base, value: value)
                }
            }
            var amounts: [AssetClass: Decimal] = [:]
            for (kind, text) in fields where !text.isEmpty {
                guard let value = MarketNumber.parse(text) else { throw CashFailure.invalid }
                amounts[kind] = value
            }
            save(try ledger.annotating(line, fx: fx, classes: amounts.isEmpty ? nil : amounts))
        } catch { errorText = L("assets.invalid") }
    }
}
struct StatementPricingEditor: View {
    let currency: Currency
    let date: String
    @Binding var fields: [AssetClass: String]
    @State private var kind: AssetClass = .fund
    @State private var units = ""
    @State private var quote = ""
    @State private var interest = "0"
    var body: some View {
        DisclosureGroup(L("lab.pricing")) {
            Text(date + " · " + currency.rawValue).font(.caption)
            Picker(L("lab.assetPrice"), selection: $kind) {
                Text(AssetClass.fund.title).tag(AssetClass.fund)
                Text(AssetClass.bond.title).tag(AssetClass.bond)
            }.pickerStyle(.segmented).onChange(of: kind) { _ in
                units = ""
                quote = ""
                interest = "0"
            }
            TextField(kind == .fund ? L("lab.units") : L("lab.face"), text: $units)
            TextField(kind == .fund ? L("lab.nav") : L("lab.clean"), text: $quote)
            if kind == .bond { TextField(L("lab.accrued"), text: $interest) }
            if let result = StatementPricing.value(kind: kind, units: units, quote: quote, accrued: interest) {
                HStack {
                    Text(currency.format(result))
                    Button(L("lab.use")) { fields[kind] = String(describing: result) }
                }
            }
            Text(L("lab.pricingHelp")).font(.caption).foregroundColor(.secondary)
        }
    }
}
