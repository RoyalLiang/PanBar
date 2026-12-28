import AppKit
import QuartzCore

/// 「上下滚动」/「轮播」模式:每 N 秒切换显示下一条 item,带 300ms 垂直滑入 + 淡入。
/// 比真正的连续滚动眼花少很多,菜单栏空间合适。
final class CarouselTickerView: NSView {
    /// 单条 item 的渲染结果。
    private var items: [NSAttributedString] = []
    private var currentIndex: Int = 0
    /// 当前 transition 进度,0..1,1 表示完全到达 currentIndex,0 表示从上一条刚开始切。
    private var transition: CGFloat = 1
    private var transitionStart: CFTimeInterval = 0
    private let transitionDuration: CFTimeInterval = 0.35
    /// 每条停留秒数,通过 controller 注入(配置里调)
    private var paused = false
    var dwell: CFTimeInterval = 4 { didSet { if oldValue != dwell { reschedule() } } }
    private var timer: Timer?
    /// 由 controller 同步过来的 hover 状态
    var hovered: Bool = false { didSet { syncTimer() } }
    var pauseOnHover: Bool = true { didSet { syncTimer() } }
    /// 动画帧或数据更新后通知 controller 重新捕图
    var onContentChanged: (() -> Void)?

    let iconWidth: CGFloat = 18
    var preferredTotalWidth: CGFloat?
    var showsIcon: Bool = true
    var visibleTextWidth: CGFloat = 200
    var privacyHidden: Bool = false { didSet { syncTimer() } }
    /// 没有任何可见内容时仍保留一点点击区域,但不显示占位文字。
    private let emptyHitTargetWidth: CGFloat = 24

    var totalWidth: CGFloat {
        if items.isEmpty {
            return emptyHitTargetWidth
        }
        if let preferredTotalWidth {
            return max(40, preferredTotalWidth)
        }
        return leadingTextX + visibleTextWidth + 4
    }

    private var leadingTextX: CGFloat {
        showsIcon ? iconWidth + 6 : 2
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

    deinit {
        timer?.invalidate()
    }

    func update(items: [NSAttributedString]) {
        guard self.items != items else {
            onContentChanged?()
            return
        }
        if paused { currentIndex = 0 }
        self.items = items
        if paused || items.count < 2 { transition = 1 }
        syncTimer()
        if currentIndex >= items.count { currentIndex = 0 }
        let maxW = items.map { $0.size().width }.max() ?? 0
        if maxW > 0 {
            visibleTextWidth = min(360, max(100, maxW + 8))
        } else {
            visibleTextWidth = 0
        }
        needsDisplay = true
        onContentChanged?()
    }

    func setPaused(_ value: Bool) {
        paused = value
        syncTimer()
    }

    func invalidateAnimation() {
        timer?.invalidate()
        timer = nil
    }

    private func syncTimer() {
        guard !paused, !privacyHidden, !(hovered && pauseOnHover), items.count > 1 else {
            invalidateAnimation()
            return
        }
        guard timer == nil else { return }
        let frame = 1.0 / (ProcessInfo.processInfo.isLowPowerModeEnabled ? 15.0 : 30.0)
        let interval = transition < 1 ? frame : dwell
        let next = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.timer = nil
                self.step(now: CACurrentMediaTime())
                self.syncTimer()
            }
        }
        next.tolerance = transition < 1 ? 0.002 : 0.1
        timer = next
        RunLoop.main.add(next, forMode: .common)
    }

    private func step(now: CFTimeInterval) {
        if items.count <= 1 {
            return
        }
        if pauseOnHover && hovered { return }

        if transition < 1 {
            let p = min(1, (now - transitionStart) / transitionDuration)
            transition = CGFloat(easeOut(p))
            needsDisplay = true
            onContentChanged?()
            return
        }

        currentIndex = (currentIndex + 1) % items.count
        transitionStart = now
        transition = 0
        needsDisplay = true
        onContentChanged?()
    }

    private func reschedule() {
        invalidateAnimation()
        syncTimer()
    }

    private func easeOut(_ t: CFTimeInterval) -> CFTimeInterval {
        // 三次缓出,过渡末段更平
        let u = 1 - t
        return 1 - u * u * u
    }

    override func draw(_ dirtyRect: NSRect) {
        if showsIcon {
            drawIcon(in: NSRect(x: 2, y: (bounds.height - iconWidth) / 2, width: iconWidth, height: iconWidth))
        }

        let textRect = NSRect(
            x: leadingTextX,
            y: 0,
            width: max(20, totalWidth - leadingTextX - 4),
            height: bounds.height
        )

        if privacyHidden {
            let dots = NSAttributedString(string: "•••", attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .semibold),
                .foregroundColor: NSColor.secondaryLabelColor
            ])
            let p = NSPoint(x: textRect.minX + 4, y: textRect.midY - dots.size().height / 2)
            dots.draw(at: p)
            return
        }

        guard !items.isEmpty else { return }

        let current = items[currentIndex]
        // transition: 0 → 1.从上往下滑入(从 y=-6 到 y=0),配 alpha 0..1
        let slideY: CGFloat = (1 - transition) * -6
        let alpha = transition

        let ctx = NSGraphicsContext.current?.cgContext
        ctx?.saveGState()
        NSBezierPath(rect: textRect).addClip()

        // 重绘 alpha
        ctx?.setAlpha(alpha)
        let textY = (bounds.height - current.size().height) / 2 + slideY
        current.draw(at: NSPoint(x: textRect.minX, y: textY))
        ctx?.restoreGState()
    }

    private func drawIcon(in rect: NSRect) {
        MenuBarIcon.draw(in: rect)
    }
}
