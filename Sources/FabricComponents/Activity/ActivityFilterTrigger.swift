import AppKit

/// A single target for the filter icon, count and disclosure. Its accessible name retains the localized caption.
final class ActivityFilterTrigger: ActionButtonView {
    /// Controls the chevron independently of whether any filters are active.
    var expanded = false {
        didSet { if expanded != oldValue { needsDisplay = true } }
    }
    /// Number of filter choices applied to the current view.
    private var count = 0
    /// Feed colors, type and text scale used by the trigger.
    private var style = ActivityFeedStyle.system

    /// Uses the native button for keyboard and pointer tracking.
    override init(frame: CGRect) {
        super.init(frame: frame)
        isBordered = false
        reach = .local
    }

    /// The feed builds its toolbar in code.
    required init?(coder: NSCoder) { nil }

    /// Updates the count, spoken name and tint in one pass.
    func show(count: Int, label: String, style: ActivityFeedStyle) {
        self.count = count
        self.style = style
        toolTip = label
        setAccessibilityLabel(label)
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    /// Only an active count occupies the space between the two glyphs.
    private var caption: NSAttributedString {
        NSAttributedString(string: count == 0 ? "" : "(\(count.formatted()))", attributes: [.font: style.font(13), .foregroundColor: ink])
    }

    /// A selected filter adopts the feed accent.
    private var ink: NSColor { count == 0 ? style.ink : style.accent }

    /// Reserves room for both glyphs and the full localized count.
    override var intrinsicContentSize: CGSize { CGSize(width: 58 + ceil(caption.size().width), height: 32) }

    /// Mirrors the glyphs around the count and draws the current disclosure state.
    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let face = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
        if count > 0 || cell?.isHighlighted == true {
            (count > 0 ? style.accent.withAlphaComponent(0.09) : style.hover).setFill()
            face.fill()
        }
        (count > 0 ? style.accent.withAlphaComponent(0.45) : style.border).setStroke()
        face.stroke()
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rtl ? bounds.maxX - x : x, y: bounds.midY + y)
        }
        ink.setStroke()
        let icon = NSBezierPath()
        icon.lineWidth = 1.5
        icon.lineCapStyle = .round
        for (index, half) in [5.5, 3.5, 1.5].enumerated() {
            let offset = CGFloat(index - 1) * (isFlipped ? 3 : -3)
            icon.move(to: point(17 - half, offset))
            icon.line(to: point(17 + half, offset))
        }
        let x = bounds.width - 17
        let tip: CGFloat = expanded == isFlipped ? -1.5 : 1.5
        icon.move(to: point(x - 2.8, -tip))
        icon.line(to: point(x, tip))
        icon.line(to: point(x + 2.8, -tip))
        icon.stroke()
        if count > 0 {
            let size = caption.size()
            caption.draw(at: CGPoint(x: rtl ? bounds.width - 29 - size.width : 29, y: floor(bounds.midY - size.height / 2)))
        }
    }
}
