import AppKit

/// 固定显示已选指数和组合汇总。多选指数使用简称，悬停可查看完整点位。
final class CompactTickerView: NSView {
    struct Slots {
        let todayPnL: Decimal?
        let allTimePnL: Decimal?
        let totalAssets: Decimal?
        let baseCurrency: Currency
        var indexPieces: [NSAttributedString] = []
        var warning: String?
    }

    private var slots: Slots = Slots(todayPnL: nil, allTimePnL: nil, totalAssets: nil, baseCurrency: .cny)
    var scheme: TickerColorScheme = .east
    var privacyHidden: Bool = false
    var preferredTotalWidth: CGFloat?
    var showsIcon: Bool = true
    /// hover 状态(放着满足协议,固定模式实际用不到)
    var hovered: Bool = false
    var onContentChanged: (() -> Void)?
    var showsDirectionArrow: Bool = false

    private let visibleIconWidth: CGFloat = 18
    var iconWidth: CGFloat { showsIcon ? visibleIconWidth : -4 }
    private let slotSpacing: CGFloat = 10
    private let labelFont = NSFont.systemFont(ofSize: 9, weight: .semibold)
    private let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
    /// 没有任何可见内容时仍保留一点点击区域,但不显示占位文字。
    private let emptyHitTargetWidth: CGFloat = 24

    private var pieces: [NSAttributedString] = []
    private var contentWidth: CGFloat = 0

    var totalWidth: CGFloat {
        let width = contentWidth
        guard width > 0 else { return emptyHitTargetWidth }
        if let preferredTotalWidth {
            return max(40, preferredTotalWidth)
        }
        return min(520, iconWidth + 6 + max(60, width) + 4)
    }

    override var isFlipped: Bool { false }
    override var allowsVibrancy: Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        wantsLayer = true
        layer?.backgroundColor = .clear
        appearance = NSAppearance(named: .darkAqua)
    }

    func update(slots: Slots) {
        self.slots = slots
        pieces = renderPieces()
        contentWidth = pieces.reduce(CGFloat.zero) { $0 + $1.size().width }
            + CGFloat(max(0, pieces.count - 1)) * slotSpacing
        needsDisplay = true
        onContentChanged?()
    }

    override func draw(_ dirtyRect: NSRect) {
        if showsIcon {
            drawIcon(in: NSRect(x: 2, y: (bounds.height - visibleIconWidth) / 2, width: visibleIconWidth, height: visibleIconWidth))
        }

        if privacyHidden {
            let dots = NSAttributedString(string: "•••", attributes: [
                .font: valueFont,
                .foregroundColor: NSColor.secondaryLabelColor
            ])
            dots.draw(at: NSPoint(x: iconWidth + 10, y: bounds.midY - dots.size().height / 2))
            return
        }

        var x: CGFloat = iconWidth + 6
        for (i, piece) in pieces.enumerated() {
            if i > 0 { x += slotSpacing }
            let size = piece.size()
            if x + size.width > bounds.width {
                let remaining = max(0, bounds.width - x)
                let clipped = NSMutableAttributedString(attributedString: piece)
                let style = NSMutableParagraphStyle()
                style.lineBreakMode = .byTruncatingTail
                clipped.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: clipped.length))
                clipped.draw(in: NSRect(x: x, y: (bounds.height - size.height) / 2, width: remaining, height: size.height))
                break
            }
            let y = (bounds.height - size.height) / 2
            piece.draw(at: NSPoint(x: x, y: y))
            x += size.width
        }
    }

    /// 当前要展示的三个简写片段(组合 label + 数字 + 颜色,返回 AttributedString)。
    /// nil 的字段跳过(比如汇率还没来时 totalAssets=nil)。
    private func renderPieces() -> [NSAttributedString] {
        var out = slots.indexPieces
        if let warning = slots.warning {
            out.append(NSAttributedString(string: warning, attributes: [
                .font: valueFont, .foregroundColor: NSColor.systemOrange
            ]))
        }

        if let pnl = slots.todayPnL {
            out.append(piece(label: L("compact.label.today", comment: ""), value: pnl, direction: directionOf(pnl)))
        }
        if let pnl = slots.allTimePnL {
            out.append(piece(label: L("compact.label.allTime", comment: ""), value: pnl, direction: directionOf(pnl)))
        }
        if let v = slots.totalAssets {
            out.append(piece(label: L("compact.label.total", comment: ""), value: v, direction: .neutral))
        }
        return out
    }

    private func piece(label: String, value: Decimal, direction: TickerDirection) -> NSAttributedString {
        let labelAttr: [NSAttributedString.Key: Any] = [
            .font: labelFont,
            .foregroundColor: NSColor.white.withAlphaComponent(0.55),
            .kern: 0.3
        ]
        let color: NSColor = {
            switch direction {
            case .up:      return SemanticColors.upNS(scheme: scheme)
            case .down:    return SemanticColors.downNS(scheme: scheme)
            case .neutral: return NSColor.white.withAlphaComponent(0.92)
            }
        }()
        let valueAttr: [NSAttributedString.Key: Any] = [
            .font: valueFont,
            .foregroundColor: color
        ]
        let s = NSMutableAttributedString()
        s.append(NSAttributedString(string: label + " ", attributes: labelAttr))
        let text: String
        if direction == .neutral {
            text = NumberAbbreviation.formatCurrency(value, currency: slots.baseCurrency)
        } else {
            let arrow: String
            if showsDirectionArrow {
                arrow = direction == .up ? "↑ " : "↓ "
            } else {
                arrow = ""
            }
            let sign = value < 0 ? "-" : "+"
            text = arrow + sign + slots.baseCurrency.symbol + NumberAbbreviation.format(value, currency: slots.baseCurrency)
        }
        s.append(NSAttributedString(string: text, attributes: valueAttr))
        return s
    }

    private func directionOf(_ v: Decimal) -> TickerDirection {
        if v > 0 { return .up }
        if v < 0 { return .down }
        return .neutral
    }

    private func drawIcon(in rect: NSRect) {
        MenuBarIcon.draw(in: rect)
    }
}
