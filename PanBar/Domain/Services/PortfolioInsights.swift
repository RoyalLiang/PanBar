import Foundation

enum InsightTopic: String, CaseIterable, Identifiable, Sendable {
    case profit, risk, activity
    var id: Self { self }
    var title: String {
        switch self {
        case .profit: return L("ai.profit")
        case .risk: return L("ai.risk")
        case .activity: return L("ai.activity")
        }
    }
}

struct InsightFact: Equatable, Identifiable, Sendable {
    let id: String
    let localSymbol: SymbolID?
    let detail: String
    var modelText: String { id + " | " + detail }
}

struct InsightFinding: Identifiable, Sendable, Equatable {
    let fact: InsightFact
    let explanation: String
    var id: String { fact.id }
}

enum AnalysisFailure: LocalizedError {
    case noEvidence, unavailable, invalidOutput, localServer, modelMissing
    var errorDescription: String? {
        switch self {
        case .noEvidence: return L("ai.noEvidence")
        case .unavailable: return L("ai.unavailable")
        case .invalidOutput: return L("ai.invalid")
        case .localServer: return L("ai.serverError")
        case .modelMissing: return L("ai.modelMissing")
        }
    }
}

/// Model input is deliberately separate from the symbol mapping used by the UI.
/// Neither free text nor raw holdings, account IDs, prices or keys enter a prompt.
struct InsightRequest: Sendable {
    let timestamp: Date
    let facts: [InsightFact]
    let topic: InsightTopic
    let chinese: Bool

    init(snapshot: PortfolioSnapshot, topic: InsightTopic, chinese: Bool, activity: [MarketActivity] = [],
         triggers: [AlertEvent] = [], sessions: [SessionReturn] = []) {
        self.topic = topic
        self.chinese = chinese
        timestamp = snapshot.asOf
        var result: [InsightFact] = []
        func add(_ symbol: SymbolID?, _ zh: String, _ en: String) {
            guard result.count < 12 else { return }
            result.append(InsightFact(id: "F\(result.count + 1)", localSymbol: symbol, detail: chinese ? zh : en))
        }
        func percent(_ decimal: Decimal) -> String {
            String(format: "%.2f%%", NSDecimalNumber(decimal: decimal).doubleValue * 100)
        }
        let report = snapshot.attribution
        switch topic {
        case .profit:
            if let total = report.total, let capital = report.capital, capital > 0 {
                let change = percent(total / capital)
                add(nil, "各市场最近交易日合计盈亏占投入资本的 \(change)，按当前汇率折算。",
                    "Latest sessions at current FX. P&L as a share of capital deployed is \(change).")
                for row in report.rows.prefix(6) {
                    guard let profit = row.converted else { continue }
                    let share = percent(profit / capital)
                    let fee = row.capital > 0 ? percent(row.fees / row.capital) : "—"
                    add(row.id, "此标的对组合的盈亏贡献率 \(share)，费用占该标的投入资本的 \(fee)。",
                        "Contribution to portfolio return \(share). Fees relative to this holding's capital \(fee).")
                }
            } else if !report.gaps.isEmpty {
                add(nil, "交易记录、报价或汇率不足，无法确认组合盈亏。", "The session result is unknown due to missing inputs.")
            }
        case .risk:
            if snapshot.hasCompleteValuation && !snapshot.hasEstimate && snapshot.totalAssets > 0 {
                let grouped = Dictionary(grouping: snapshot.positions, by: { $0.holding.symbol })
                let weights = grouped.mapValues { $0.compactMap(\.baseMarketValue).reduce(0,+) / snapshot.totalAssets }
                for (symbol, weight) in weights.sorted(by: { $0.value > $1.value }).prefix(5) {
                    add(symbol, "单一标的占持仓市值的 \(percent(weight))。", "Single security weight \(percent(weight)).")
                }
                let sectors = IndustryShare.distribution(snapshot)
                if let first = sectors.first, !sectors.contains(where: { $0.id == L("performance.unassigned") }) {
                    add(nil, "第一大行业占比 \(percent(first.amount / snapshot.totalAssets))。",
                        "Largest sector weight \(percent(first.amount / snapshot.totalAssets)).")
                }
            } else if !snapshot.positions.isEmpty {
                add(nil, "估值不完整或含估算值，无法确认集中度。", "Incomplete valuation. Concentration is unknown.")
            }
            for market in Market.allCases {
                let through = MarketClock.dateString(snapshot.asOf, tz: market.timeZone)
                let observed = sessions.filter {
                    $0.portfolioID == snapshot.portfolioID && $0.market == market && $0.day <= through && $0.valid
                }.sorted { $0.day < $1.day }.suffix(30)
                guard observed.count > 1 else { continue }
                let loss = PerformanceCurve(Array(observed), benchmark: "").maxDrawdown
                let drawdown = String(format: "%.2f%%", loss * 100)
                add(nil, "\(market.rawValue.uppercased()) 市场最近 \(observed.count) 个有效收盘记录最大回撤 \(drawdown)。",
                    "\(market.rawValue.uppercased()) maximum drawdown across \(observed.count) observed closes \(drawdown).")
            }
        case .activity:
            let cutoff = snapshot.asOf.addingTimeInterval(-86400)
            let events = activity.filter { $0.portfolioID == snapshot.portfolioID && $0.date >= cutoff && $0.date <= snapshot.asOf }
            let alerts = triggers.filter { event in
                (event.evidence?.portfolioID == nil || event.evidence?.portfolioID == snapshot.portfolioID)
                    && event.date >= cutoff && event.date <= snapshot.asOf
            }
            if !events.isEmpty || !alerts.isEmpty {
                let gaps = events.filter { $0.kind == .gap }.count
                add(nil, "过去 24 小时可见预警记录 \(alerts.count) 条，采样中断 \(gaps) 次。",
                    "Last 24 hours in available records. Alerts \(alerts.count), sampling gaps \(gaps).")
            }
            for item in events.filter({ $0.kind == .move }).sorted(by: {
                abs($0.movePercent ?? 0) > abs($1.movePercent ?? 0)
            }).prefix(5) {
                guard let amount = item.movePercent else { continue }
                let text = String(format: "%+.2f%%", amount)
                add(item.symbol, "两次采样间的价格变化 \(text)。", "Change between recorded samples \(text).")
            }
        }
        facts = result
    }

    var instructions: String {
        if chinese {
            return "只分析提供的本地统计，按重要性选择一至三条。每行格式为 F编号|简短中文解释，必须引用已有编号。只做定性解读，解释中不重复数字，不猜测新闻、原因或未来走势，不提供交易建议。不输出其他文字。"
        }
        return "Select one to three important observations from the supplied statistics. One line per observation in the form Fnumber|brief English explanation. Cite only supplied IDs. No numbers in explanations, invented events, causal claims, forecasts or trading advice. No other text."
    }

    var prompt: String { facts.map(\.modelText).joined(separator: "\n") }

    func interpret(_ text: String) throws -> [InsightFinding] {
        var used = Set<String>()
        var findings: [InsightFinding] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, let fact = facts.first(where: { $0.id == parts[0] }),
                  !parts[1].isEmpty, parts[1].count <= 280,
                  // Character.isNumber also rejects natural phrases such as “单一标的”.
                  parts[1].rangeOfCharacter(from: .decimalDigits) == nil,
                  parts[1].rangeOfCharacter(from: CharacterSet(charactersIn: "%％|")) == nil,
                  !parts[1].contains("://"), used.insert(fact.id).inserted else { continue }
            findings.append(InsightFinding(fact: fact, explanation: parts[1]))
            if findings.count == 3 { break }
        }
        guard !findings.isEmpty else { throw AnalysisFailure.invalidOutput }
        return findings
    }
}
