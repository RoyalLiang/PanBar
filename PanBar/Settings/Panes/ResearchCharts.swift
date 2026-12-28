import SwiftUI

private func number(_ value: Double?) -> String {
    value.map { String(format: "%.2f", $0) } ?? "—"
}

struct ResearchChart: View {
    let book: ResearchBook
    let calendar: ResearchCalendar
    @State private var week = false
    @State private var offset = 0
    var body: some View {
        Section(L("lab.chart")) {
            Picker(L("lab.period"), selection: $week) {
                Text(L("lab.day")).tag(false)
                Text(L("lab.week")).tag(true)
            }.pickerStyle(.segmented).onChange(of: week) { _ in offset = 0 }
            if let end = book.rows.last {
                let series = ResearchSeries(rows: book.rows, calendar: calendar, through: end.day)
                let bars = week ? series.weekly : series.daily
                let visible = Array(bars.suffix(48))
                let stats = week ? series.weeklyStats : series.dailyStats
                if calendar.last != end.day { Text(L("lab.outdated")).foregroundColor(.orange) }
                Text(
                    book.barCaption + " · "
                        + book.symbol.market.defaultCurrency.rawValue
                ).font(.caption)
                if let last = visible.last {
                    let index = max(0, visible.count - 1 - offset)
                    LabeledContent(last.day, value: stats.change.map(ResearchSignal.pct) ?? "—")
                    CandlePlot(bars: visible, selected: index)
                    HStack {
                        Text(visible.first?.day ?? "")
                        Spacer()
                        Text(last.day)
                    }.font(.caption.monospacedDigit())
                    if visible.count > 1 {
                        Slider(
                            value: Binding(get: { Double(index) }, set: { offset = visible.count - 1 - Int($0) }),
                            in: 0...Double(visible.count - 1), step: 1
                        ).accessibilityLabel(L("lab.selectBar"))
                    }
                    let slot = visible[index]
                    if let bar = slot.bar {
                        let rangeText = bar.location.map(ResearchSignal.pct) ?? "—"
                        let prices =
                            "O \(number(bar.open))   H \(number(bar.high))   L \(number(bar.low))   C \(number(bar.close))"
                        Text(verbatim: "\(bar.day) · \(prices)")
                            .font(.caption.monospacedDigit()).textSelection(.enabled)
                        Text(verbatim: "V \(number(bar.volume)) · \(L("lab.location")) \(rangeText)")
                            .font(.caption.monospacedDigit())
                    } else {
                        Text(slot.day + " · " + L("lab.gap")).foregroundColor(.orange)
                    }
                    Text(L("lab.legend")).font(.caption).foregroundColor(.secondary)
                    Text(L("lab.closedWeek") + " \(series.received) / \(series.expected)").font(.caption)
                    if !series.verified { Text(L("history.unknown")).foregroundColor(.orange) }
                    TrendTable(stats: stats, through: last.day)
                }
            } else {
                Text(L("lab.empty")).foregroundColor(.secondary)
            }
        }
    }
}

private struct CandlePlot: View {
    let bars: [ResearchSeries.Slot]
    let selected: Int
    var body: some View {
        Canvas { context, size in
            let rows = bars.compactMap(\.bar)
            guard let lo = rows.map(\.low).min(), let hi = rows.map(\.high).max(), !bars.isEmpty else { return }
            let range = max(hi - lo, 0.0000001)
            let step = size.width / CGFloat(bars.count)
            let maximum = max(rows.compactMap(\.volume).max() ?? 1, 1)
            func y(_ value: Double) -> CGFloat { 5 + CGFloat((hi - value) / range) * (size.height * 0.72) }
            for (i, slot) in bars.enumerated() {
                let x = (CGFloat(i) + 0.5) * step
                let strip = CGRect(x: x - step / 2, y: 0, width: step, height: size.height)
                if i == selected { context.fill(Path(strip), with: .color(.accentColor.opacity(0.15))) }
                guard let bar = slot.bar else {
                    context.fill(Path(strip.insetBy(dx: 1, dy: 0)), with: .color(.secondary.opacity(0.12)))
                    continue
                }
                let color = bar.close >= bar.open ? Color.red : Color.green
                var wick = Path()
                wick.move(to: CGPoint(x: x, y: y(bar.high)))
                wick.addLine(to: CGPoint(x: x, y: y(bar.low)))
                context.stroke(wick, with: .color(color), lineWidth: 1)
                let height = max(1, abs(y(bar.close) - y(bar.open)))
                let body = CGRect(
                    x: x - step * 0.32, y: min(y(bar.close), y(bar.open)), width: step * 0.64, height: height)
                context.fill(Path(body), with: .color(color))
                if let v = bar.volume {
                    let h = CGFloat(v / maximum) * size.height * 0.18
                    let rect = CGRect(x: body.minX, y: size.height - h, width: body.width, height: h)
                    context.fill(Path(rect), with: .color(color.opacity(0.55)))
                }
            }
            for length in [5, 20] {
                var curve = Path()
                var connect = false
                for i in bars.indices where i + 1 >= length {
                    let data = bars[(i + 1 - length)...i].compactMap(\.bar)
                    guard data.count == length else {
                        connect = false
                        continue
                    }
                    let mean = data.map(\.close).reduce(0, +) / Double(length)
                    let point = CGPoint(x: (CGFloat(i) + 0.5) * step, y: y(mean))
                    if connect { curve.addLine(to: point) } else { curve.move(to: point) }
                    connect = true
                }
                context.stroke(curve, with: .color(length == 5 ? .blue : .orange), lineWidth: 1.4)
            }
        }.frame(height: 180)
    }
}

private struct TrendTable: View {
    let stats: TrendMetrics
    let through: String
    private func values(_ items: Double?...) -> String { items.map(number).joined(separator: " / ") }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(through + " · \(stats.count) " + L("lab.contiguous")).bold()
            LabeledContent("MA 5 / 10 / 20 / 60", value: values(stats.ma5, stats.ma10, stats.ma20, stats.ma60))
            LabeledContent("EMA 12 · DIF / DEA", value: values(stats.ema12, stats.macd, stats.signal))
            LabeledContent("K / D / J", value: values(stats.k, stats.d, stats.j))
            LabeledContent("RSI 14 / ATR 14", value: values(stats.rsi, stats.atr))
            LabeledContent("BOLL +2σ / −2σ", value: values(stats.upper, stats.lower))
        }.font(.caption.monospacedDigit())
    }
}

struct TradeFlowView: View {
    let tape: TradeSample
    let minimum: Int
    let currency: Currency
    var body: some View {
        let f = tape.flow(minimum: Decimal(minimum))
        let high = tape.flow(minimum: Decimal(minimum) * 2)
        VStack(alignment: .leading, spacing: 6) {
            let start = tape.trades.first?.time ?? "—"
            let end = tape.trades.last?.time ?? "—"
            let coverage = f.coverage.map(ResearchSignal.pct) ?? "—"
            let count = "\(f.count) / \(tape.trades.count)"
            Text(verbatim: "\(tape.day) · \(start) – \(end)")
            Text(verbatim: "\(L("lab.sample")) \(count) · \(L("lab.coverage")) \(coverage)")
            LabeledContent(L("lab.purchase"), value: currency.format(f.buy))
            LabeledContent(L("lab.sale"), value: currency.format(f.sell))
            LabeledContent(L("lab.unknown"), value: currency.format(f.unknown))
            LabeledContent(L("lab.net"), value: f.count == 0 ? "—" : currency.format(f.net))
            LabeledContent(L("lab.twice"), value: high.count == 0 ? "—" : currency.format(high.net))
            if f.sign == nil { Text(L("lab.uncertain")).foregroundColor(.orange) }
            if (f.sign ?? 0) * (high.sign ?? 0) < 0 { Text(L("lab.sensitive")).foregroundColor(.orange) }
            Text(L("lab.explainPrint")).foregroundColor(.secondary)
        }.font(.callout.monospacedDigit())
    }
}

struct AnalystView: View {
    let papers: [AnalystReport]
    let symbol: SymbolID
    let through: String
    var body: some View {
        let consensus = ResearchConsensus(papers, through: through)
        VStack(alignment: .leading, spacing: 6) {
            Text(through + " · " + L("lab.ratings") + " \(consensus.latest.count) / \(papers.count)")
            if !consensus.latest.isEmpty {
                Text(L("lab.posNeg") + " \(consensus.positive) / \(consensus.negative)")
                Text(L("lab.upDown") + " \(consensus.upgrades) / \(consensus.downgrades)")
                let median = "\(number(consensus.median)) \(symbol.market.defaultCurrency.rawValue)"
                Text(verbatim: "\(L("lab.median")) \(median) · n=\(consensus.targets.count)")
                ForEach(consensus.latest.prefix(10), id: \.source) { item in
                    if let title = item.title {
                        if let link = item.link {
                            Link(destination: link) {
                                Text(verbatim: title).fixedSize(horizontal: false, vertical: true)
                            }
                        } else {
                            Text(verbatim: title)
                        }
                    }
                    let rating = "\(item.rating.rawValue) · \(number(item.target))"
                    Text(verbatim: "\(item.day) · \(item.source) · \(rating)")
                }
            }
            Text(L("lab.explainRating")).foregroundColor(.secondary)
        }.font(.callout.monospacedDigit())
    }
}

struct ResearchStress: View {
    let snapshot: PortfolioSnapshot
    let scenario: AssetScenario?
    @Binding var shock: Int
    @Binding var fx: Int
    @Binding var unit: Currency
    var body: some View {
        Section(L("lab.stress")) {
            ShockControls(base: snapshot.baseCurrency, shock: $shock, fx: $fx, unit: $unit)
            if let scenario {
                let base = snapshot.baseCurrency
                LabeledContent(L("lab.weight"), value: ResearchSignal.pct(scenario.weight))
                LabeledContent(L("lab.priceImpact"), value: base.format(scenario.priceImpact))
                LabeledContent(L("lab.fxImpact"), value: base.format(scenario.fxImpact))
                LabeledContent(
                    L("lab.scenario"),
                    value: base.format(scenario.combined) + " · " + ResearchSignal.pct(scenario.ratio)
                ).bold()
            } else {
                Text(L("lab.stressMissing")).foregroundColor(.secondary)
            }
            Text(L("lab.explainStress")).font(.caption)
        }
    }
}

struct ShockControls: View {
    let base: Currency
    @Binding var shock: Int
    @Binding var fx: Int
    @Binding var unit: Currency
    var body: some View {
        Stepper(L("lab.price") + " \(shock)%", value: $shock, in: -100...100)
        Picker(L("lab.fx") + " → " + base.rawValue, selection: $unit) {
            ForEach(Currency.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        Stepper(L("lab.fx") + " \(fx)%", value: $fx, in: -50...50).disabled(unit == base)
            .onAppear { if unit == base { unit = base == .usd ? .cny : .usd } }
            .onChange(of: unit) { if $0 == base { fx = 0 } }
    }
}
struct StatementStressPanel: View {
    let report: AssetReport
    @State private var kind: AssetClass = .stock
    @State private var price = -5
    @State private var fx = -3
    @State private var target = 35
    @State private var currency: Currency = .usd
    var body: some View {
        Section(L("lab.statement")) {
            Picker(L("lab.assetPrice"), selection: $kind) {
                ForEach(AssetClass.securities) { Text($0.title).tag($0) }
            }
            Stepper(L("lab.target") + " \(target)%", value: $target, in: 0...100)
            ShockControls(base: report.base, shock: $price, fx: $fx, unit: $currency)
            if let result = StatementScenario(
                report: report, kind: kind, currency: currency, pricePercent: price, fxPercent: fx)
            {
                LabeledContent(L("lab.deviation"), value: number(result.weight * 100 - Double(target)))
                LabeledContent(currency.rawValue, value: report.base.format(result.fxExposure))
                LabeledContent(L("lab.scenario"), value: report.base.format(result.impact))
            } else {
                Text(L("lab.stressMissing"))
            }
            Text(L("lab.totalHint")).font(.caption)
        }
    }
}
