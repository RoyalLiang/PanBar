import Foundation

enum InsightTopic: String, Codable, CaseIterable, Identifiable, Sendable {
    case profit, risk, activity, period, cash, allocation, research
    var id: Self { self }
    var title: String {
        switch self {
        case .research: return L("lab.title")
        case .profit: return L("ai.profit")
        case .risk: return L("ai.risk")
        case .activity: return L("ai.activity")
        case .period: return L("period.title")
        case .cash: return L("cash.title")
        case .allocation: return L("review.mix")
        }
    }
}

enum AnalysisFocus: String, Codable, CaseIterable, Identifiable, Sendable {
    case highlights, risk, verify
    var id: Self { self }
    var title: String {
        switch self {
        case .highlights: return L("ai.focusSummary")
        case .risk: return L("ai.focusRisk")
        case .verify: return L("ai.focusVerify")
        }
    }

    func instruction(chinese: Bool) -> String {
        switch self {
        case .highlights:
            return chinese ? "突出对复盘最有用的变化或集中度。" : "Highlight the changes or concentrations most useful for review. "
        case .risk:
            return chinese
                ? "优先说明下行风险和证据局限，不把样本外推。" : "Focus on downside risk and data limitations. Do not extrapolate. "
        case .verify:
            return chinese
                ? "针对每条证据给出一项可以在持仓、流水或行情记录中核实的具体检查。"
                : "For each cited fact, propose a specific check against holdings, transactions or recorded quotes. "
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
    private(set) var facts: [InsightFact]
    private(set) var focus: AnalysisFocus = .highlights
    private(set) var localRange: String?
    private(set) var partialPeriod = false
    let topic: InsightTopic
    let chinese: Bool

    private var researchSignals: [String: ResearchSignal] = [:]
    private var agentContext: AgentContext?

    func forAgent(_ context: AgentContext) -> Self {
        var copy = self
        copy.agentContext = context
        return copy
    }

    init(basket: ResearchBasket, style: AgentStyle, at now: Date) {
        topic = .research
        chinese = Locale.preferredLanguages.first?.hasPrefix("zh") == true
        timestamp = now
        facts = []
        focus = style == .defense ? .risk : .highlights
        agentContext = AgentContext(cycle:.daily,style:style,tolerance:basket.threshold,basket:true)
        for (index,signal) in basket.facts.enumerated() {
            let id = "F\(index+1)"
            facts.append(InsightFact(id:id,localSymbol:nil,detail:signal.detail))
            researchSignals[id] = signal
        }
    }

    init(research: ResearchEvidence, chinese: Bool, at now: Date = Date()) {
        topic = .research
        self.chinese = chinese
        timestamp = now
        localRange = research.day
        facts = []
        for (index, signal) in research.signals.prefix(24).enumerated() {
            let id = "F\(index+1)"
            facts.append(InsightFact(id: id, localSymbol: research.symbol, detail: signal.detail))
            researchSignals[id] = signal
        }
    }

    init(
        snapshot: PortfolioSnapshot, topic: InsightTopic, chinese: Bool, activity: [MarketActivity] = [],
        triggers: [AlertEvent] = [], sessions: [SessionReturn] = [], period: ReviewSelection = ReviewSelection(),
        cash: CashReport? = nil, allocation: AllocationMark? = nil, baseline: AllocationMark? = nil,
        categories: Set<AssetClass> = Set(AssetClass.allCases)
    ) {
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
        case .research: break  // Built only from a frozen set of typed evidence.
        case .allocation:
            guard let mark = allocation, mark.scope == snapshot.portfolioID,
                mark.base == snapshot.baseCurrency
            else { break }
            let prior = baseline.flatMap { mark.comparable(to: $0) ? $0 : nil }
            let zh = mark.source == .live ? "实时证券" : "日末资产"
            let en = mark.source == .live ? "Live securities" : "Statement assets"
            localRange = mark.statementDay ?? mark.when.formatted()
            if let prior { localRange = (prior.statementDay ?? prior.when.formatted()) + " → " + (localRange ?? "") }
            func metric(_ value: Double, _ old: Double?, _ name: String, _ english: String) {
                let amount = String(format: "%.2f%%", value * 100)
                let delta = old.map { String(format: "%+.2f", (value - $0) * 100) }
                let change = delta.map { "，比上次保存时变化 \($0) 个百分点" } ?? ""
                let shift = delta.map { ", a change of \($0) percentage points since the saved review" } ?? ""
                add(nil, "\(zh)中\(name)占比 \(amount)\(change)。", "\(en), \(english) weight \(amount)\(shift).")
            }
            for kind in AssetClass.allCases where categories.contains(kind) {
                guard mark.shares[kind] != nil || prior?.shares[kind] != nil else { continue }
                let label = kind == .cash ? "现金" : kind.title
                metric(mark.shares[kind] ?? 0, prior.map { $0.shares[kind] ?? 0 }, label, kind.rawValue)
            }
            if let top = mark.top { metric(top, prior?.top, "最大单一标的", "largest security") }
        case .cash:
            guard let cash, cash.account == snapshot.portfolioID, cash.gain != nil, let range = cash.range else {
                break
            }
            localRange = range + " · " + cash.currency.rawValue
            let currency = cash.currency.rawValue
            add(
                nil, "\(currency) 现金已核对 \(cash.checks) 个区间，另有 \(cash.outside) 条流水不在计算区间内。",
                "\(currency) cash matches over \(cash.checks) intervals. \(cash.outside) entries fall outside the calculation."
            )
            if let rate = cash.moneyWeighted {
                let value = String(format: "%.2f%%", 100 * rate)
                add(
                    nil, "\(currency) 对账期间的资金加权收益率为 \(value)，未年化。",
                    "\(currency) money-weighted return for the statement period is \(value), without annualization.")
            }
            if let rate = cash.timeWeighted {
                let value = String(format: "%.2f%%", 100 * rate)
                add(
                    nil, "\(currency) 按日末入出金口径计算的期间时间加权收益率为 \(value)，未年化。",
                    "\(currency) time-weighted return with end-of-day flows is \(value), without annualization.")
            }
        case .period:
            let review = PeriodReview(sessions, scope: snapshot.portfolioID, selection: period, asOf: snapshot.asOf)
            let current = review.current
            localRange = review.coverage?.range ?? current.range
            let n = current.rows.count
            let market = period.market.rawValue.uppercased()
            func rate(_ amount: Double) -> String { String(format: "%.2f%%", amount * 100) }
            func points(_ amount: Double) -> String { String(format: "%+.2f", amount * 100) }
            if let gain = current.gain {
                let zhWindow = period.interval == .week ? "上个自然周" : (period.interval == .month ? "上个自然月" : "最近")
                let enWindow =
                    period.interval == .week
                    ? "last calendar week" : (period.interval == .month ? "last calendar month" : "recent")
                let incomplete = review.coverage.map { !$0.complete(current.rows) } ?? false
                partialPeriod = incomplete
                let zhLimit = incomplete ? "区间不完整或日历待核实，仅代表可用样本。" : ""
                let enLimit = incomplete ? "Partial or unverified coverage. Observations only. " : ""
                add(
                    nil,
                    zhLimit
                        + "\(market) 市场\(zhWindow) \(n) 个有效收盘记录的累计收益率为 \(rate(gain))，最大回撤为 \(rate(current.curve.maxDrawdown))。",
                    enLimit
                        + "\(market) market, \(enWindow), \(n) observed closes. Linked return \(rate(gain)), maximum drawdown \(rate(current.curve.maxDrawdown))."
                )
                add(
                    nil, "该期间盈利 \(current.positive) 次、亏损 \(current.negative) 次，合计 \(n) 个观测日。",
                    "Across \(n) observations, \(current.positive) gains and \(current.negative) losses.")
                if let high = current.best, let low = current.worst, n > 1 {
                    add(
                        nil, "期间最高单日收益率 \(rate(high.rate))，最低 \(rate(low.rate))。",
                        "Best observed return \(rate(high.rate)), worst \(rate(low.rate)).")
                }
                if let drop = current.drawdown {
                    let recovered = drop.recovery != nil
                    let text = rate(drop.atEnd)
                    add(
                        nil, "本期最大回撤\(recovered ? "已修复" : "尚未修复")，期末相对期内峰值仍有 \(text) 的回撤。",
                        "Deepest drawdown \(recovered ? "recovered" : "unrecovered"). End drawdown from the running peak is \(text)."
                    )
                }
                if let excess = current.excess {
                    add(
                        nil, "同期组合累计收益率减基准累计收益率为 \(points(excess)) 个百分点。",
                        "Portfolio return minus the matched benchmark is \(points(excess)) percentage points.")
                } else {
                    add(
                        nil, "基准覆盖 \(current.curve.matchedSessions) / \(n) 个观测日，无法比较完整期间。",
                        "Benchmark covers \(current.curve.matchedSessions) of \(n) observations. No full-period comparison."
                    )
                }
                if let prior = review.previous, let old = prior.gain {
                    let change = points(gain - old)
                    let drawdown = points(current.curve.maxDrawdown - prior.curve.maxDrawdown)
                    add(
                        nil, "与前期的 \(prior.rows.count) 个有效收盘记录相比，累计收益率变化 \(change) 个百分点，最大回撤幅度变化 \(drawdown) 个百分点。",
                        "Compared with the preceding \(prior.rows.count) observations, return changed by \(change) percentage points and drawdown magnitude by \(drawdown) percentage points."
                    )
                } else {
                    add(
                        nil, "未确认两个完整区间，无法与前期比较。",
                        "Two complete periods could not be verified. No previous-period comparison.")
                }
            }
        case .profit:
            if let total = report.total, let capital = report.capital, capital > 0 {
                let change = percent(total / capital)
                add(
                    nil, "各市场最近交易日合计盈亏占投入资本的 \(change)，按当前汇率折算。",
                    "Latest sessions at current FX. P&L as a share of capital deployed is \(change).")
                for row in report.rows.prefix(6) {
                    guard let profit = row.converted else { continue }
                    let share = percent(profit / capital)
                    let fee = row.capital > 0 ? percent(row.fees / row.capital) : "—"
                    add(
                        row.id, "此标的对组合的盈亏贡献率 \(share)，费用占该标的投入资本的 \(fee)。",
                        "Contribution to portfolio return \(share). Fees relative to this holding's capital \(fee).")
                }
            } else if !report.gaps.isEmpty {
                add(nil, "交易记录、报价或汇率不足，无法确认组合盈亏。", "The session result is unknown due to missing inputs.")
            }
        case .risk:
            if snapshot.hasCompleteValuation && !snapshot.hasEstimate && snapshot.totalAssets > 0 {
                let grouped = Dictionary(grouping: snapshot.positions, by: { $0.holding.symbol })
                let weights = grouped.mapValues {
                    $0.compactMap(\.baseMarketValue).reduce(0, +) / snapshot.totalAssets
                }
                for (symbol, weight) in weights.sorted(by: { $0.value > $1.value }).prefix(5) {
                    add(symbol, "单一标的占持仓市值的 \(percent(weight))。", "Single security weight \(percent(weight)).")
                }
                let sectors = IndustryShare.distribution(snapshot)
                if let first = sectors.first, !sectors.contains(where: { $0.id == L("performance.unassigned") }) {
                    add(
                        nil, "第一大行业占比 \(percent(first.amount / snapshot.totalAssets))。",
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
                add(
                    nil, "\(market.rawValue.uppercased()) 市场最近 \(observed.count) 个有效收盘记录最大回撤 \(drawdown)。",
                    "\(market.rawValue.uppercased()) maximum drawdown across \(observed.count) observed closes \(drawdown)."
                )
            }
        case .activity:
            let cutoff = snapshot.asOf.addingTimeInterval(-86400)
            let events = activity.filter {
                $0.portfolioID == snapshot.portfolioID && $0.date >= cutoff && $0.date <= snapshot.asOf
            }
            let alerts = triggers.filter { event in
                (event.evidence?.portfolioID == nil || event.evidence?.portfolioID == snapshot.portfolioID)
                    && event.date >= cutoff && event.date <= snapshot.asOf
            }
            if !events.isEmpty || !alerts.isEmpty {
                let gaps = events.filter { $0.kind == .gap }.count
                add(
                    nil, "过去 24 小时可见预警记录 \(alerts.count) 条，采样中断 \(gaps) 次。",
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

    /// Preserve the displayed identifiers even after the user deselects a row.
    func selecting(_ ids: Set<String>, focus: AnalysisFocus) -> Self {
        var copy = self
        copy.facts = facts.filter { ids.contains($0.id) }
        copy.focus = focus
        return copy
    }

    var instructions: String {
        if topic == .research {
            let task =
                chinese
                ? "从允许的事实中选出最相关的一至三条并按重要性排序。每行仅输出 F编号|WHY 或 F编号|CHECK。WHY 表示说明意义和限制，CHECK 表示要求核对。禁止其他文字。"
                : "Rank up to three relevant evidence items. Output only Fnumber|WHY or Fnumber|CHECK per line. WHY explains limitations, CHECK requests verification. No other text."
            let priority: String
            switch focus {
            case .highlights:
                priority = chinese ? "优先展示周期冲突和重要变化。" : "Prioritize conflicting horizons and material changes."
            case .risk: priority = chinese ? "优先展示风险与证据限制。" : "Prefer risk and evidence limits."
            case .verify: priority = chinese ? "只选择 CHECK 动作。" : "Select CHECK actions only."
            }
            return [task, priority, agentContext?.instructions(chinese: chinese)].compactMap { $0 }.joined(separator: " ")
        }
        let coverage =
            chinese
            ? "统计可能缺少交易日，只能描述已有样本，必须说明覆盖限制。"
            : "Some trading days may be missing. Discuss recorded observations only and state this coverage limitation. "
        let emphasis = (partialPeriod ? coverage : "") + focus.instruction(chinese: chinese)
        if chinese {
            return emphasis
                + "只分析提供的本地统计，按重要性选择一至三条。每行格式为 F编号|简短中文解释，必须引用已有编号。只做定性解读，解释中不重复数字，不猜测新闻、原因或未来走势，不提供交易建议。不输出其他文字。"
        }
        return emphasis
            + "Select one to three important observations from the supplied statistics. One line per observation in the form Fnumber|brief English explanation. Cite only supplied IDs. No numbers in explanations, invented events, causal claims, forecasts or trading advice. No other text."
    }

    var prompt: String { facts.map(\.modelText).joined(separator: "\n") }

    func interpret(_ text: String) throws -> [InsightFinding] {
        var used = Set<String>()
        var findings: [InsightFinding] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if topic == .research {
                // A paid background report must not attribute a partial or mixed
                // answer to the model. Interactive review retains its line filter.
                if agentContext != nil && findings.count == 3 { throw AnalysisFailure.invalidOutput }
                guard parts.count == 2, let item = facts.first(where: { $0.id == parts[0] }),
                    let signal = researchSignals[item.id], ["WHY", "CHECK"].contains(parts[1]),
                    focus != .verify || parts[1] == "CHECK",
                    used.insert(item.id).inserted
                else {
                    if agentContext != nil { throw AnalysisFailure.invalidOutput }
                    continue
                }
                findings.append(
                    InsightFinding(fact: item, explanation: parts[1] == "CHECK" ? signal.check : signal.explanation))
                if agentContext == nil && findings.count == 3 { break }
                continue
            }
            guard parts.count == 2, let fact = facts.first(where: { $0.id == parts[0] }),
                !parts[1].isEmpty, parts[1].count <= 280,
                // Character.isNumber also rejects natural phrases such as “单一标的”.
                parts[1].rangeOfCharacter(from: .decimalDigits) == nil,
                parts[1].rangeOfCharacter(from: CharacterSet(charactersIn: "%％|")) == nil,
                !parts[1].contains("://"), used.insert(fact.id).inserted
            else { continue }
            findings.append(InsightFinding(fact: fact, explanation: parts[1]))
            if findings.count == 3 { break }
        }
        guard !findings.isEmpty else { throw AnalysisFailure.invalidOutput }
        return findings
    }
}
