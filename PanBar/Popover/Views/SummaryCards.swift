import SwiftUI

struct SummaryCards: View {
    let snapshot: PortfolioSnapshot
    @EnvironmentObject private var vm: PopoverViewModel
    @EnvironmentObject var prefs: TickerPreferences

    var body: some View {
        HStack(spacing: 8) {
            Button { vm.currentTab = .review } label: {
                let reading = MenuWidget.session.read(snapshot)
                let amount = reading.amount
                card(label: L("day.earnings") + " ›",
                     value: amount.map { (reading.estimated ? "≈" : "") + signed($0, currency: snapshot.baseCurrency) } ?? "—",
                     sub: reading.estimated ? L("day.estimateDetails") : L("day.breakdown"),
                     tone: tone(for: amount ?? 0), featured: false,
                     independent: true)
            }
            .buttonStyle(.plain)
            .help(L("day.breakdown"))
            card(
                label: L("summary.allTime", comment: ""),
                value: signed(snapshot.allTimePnL, currency: snapshot.baseCurrency),
                sub: pct(snapshot.allTimePnLPct),
                tone: tone(for: snapshot.allTimePnL),
                featured: false
            )
            card(
                label: L("summary.totalAssets", comment: ""),
                value: snapshot.baseCurrency.format(snapshot.totalAssets),
                sub: "\(snapshot.baseCurrency.rawValue) · " + String(format: L("summary.positions", comment: ""), snapshot.positions.count),
                tone: .neutral,
                featured: true
            )
        }
    }

    private enum Tone { case up, down, neutral }

    private func tone(for value: Decimal) -> Tone {
        if value > 0 { return .up }
        if value < 0 { return .down }
        return .neutral
    }

    private func toneColor(_ t: Tone) -> Color {
        switch t {
        case .up:      return SemanticColors.up(scheme: prefs.colorScheme)
        case .down:    return SemanticColors.down(scheme: prefs.colorScheme)
        case .neutral: return .primary
        }
    }

    private func signed(_ value: Decimal, currency: Currency) -> String {
        let sign = value >= 0 ? "+" : "-"
        let abs = value.magnitude
        return sign + currency.format(abs)
    }

    private func pct(_ value: Double) -> String {
        String(format: "%+.2f%%", value * 100)
    }

    private func card(label: String, value: String, sub: String, tone: Tone, featured: Bool, independent: Bool = false) -> some View {
        let amount = independent ? value : (snapshot.hasCompleteValuation ? (snapshot.hasEstimate ? "≈" : "") + value : "—")
        let detail = independent || snapshot.hasCompleteValuation ? sub : L("data.incomplete")
        return VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .lineLimit(1).minimumScaleFactor(0.85)
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(.secondary)
                .textCase(.uppercase)
                .tracking(0.5)
            Text(amount)
                .font(.system(size: 14, weight: .bold))
                .monospacedDigit()
                .foregroundColor(featured ? .primary : toneColor(tone))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(detail)
                .font(.system(size: 9))
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help([label, amount, detail].joined(separator: " · "))
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(featured ? Color.primary.opacity(0.08) : Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.primary.opacity(0.06), lineWidth: 0.5)
        )
    }
}
