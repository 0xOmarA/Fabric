import AppKit

/// One of Activity's outlined toolbar buttons, as Slack's `p-refine_button`: a glyph, then words, a count or nothing, then
/// an optional chevron, inside a 1 pt edge with 8 pt corners. While on, Unreads takes Slack's highlight look.
final class ActivityToolbarButton: ActionButtonView {
    /// The leading glyph, a template.
    var glyph: NSImage? {
        didSet { invalidateIntrinsicContentSize(); needsDisplay = true }
    }
    /// The glyph's square.
    var glyphSide: CGFloat = 16
    /// The glyph's colour; nil takes the words'.
    var glyphInk: NSColor?
    /// The words after the glyph.
    var words: String? {
        didSet { invalidateIntrinsicContentSize(); needsDisplay = true }
    }
    /// The chevron after the words.
    var caret: NSImage? {
        didSet { invalidateIntrinsicContentSize(); needsDisplay = true }
    }
    /// The chevron points up while its menu is open.
    var expanded = false {
        didSet { if expanded != oldValue { needsDisplay = true } }
    }
    /// Whether the words keep Unreads' 4 pt trailing margin; the bulk buttons end at their words.
    var wordsMargin = true {
        didSet { invalidateIntrinsicContentSize() }
    }
    /// Whether the words and glyph take Slack's outline-button ink rather than the toggles' quieter one.
    var brightInk = false {
        didSet { if brightInk != oldValue { needsDisplay = true } }
    }
    /// Whether the button reads as on, as Unreads while it filters.
    var isOn = false {
        didSet { if isOn != oldValue { needsDisplay = true } }
    }
    /// Feed colours and type.
    private var style = ActivityFeedStyle.system
    /// Whether the pointer is over the button.
    private(set) var hovered = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isBordered = false
        title = ""
        reach = .local
        // On a non-clipping container AppKit's visible rect can span adjacent controls.
        clipsToBounds = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .inVisibleRect, .activeInKeyWindow], owner: self))
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    /// Updates the type and colours.
    func show(style: ActivityFeedStyle) {
        self.style = style
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    /// Sets the spoken name and tooltip.
    func name(_ label: String) {
        toolTip = label
        setAccessibilityLabel(label)
        cell?.setAccessibilityLabel(label)
    }

    private var wordsFont: NSFont { style.controlFont(13, emphasized: true) }
    private var wordsText: NSAttributedString? {
        words.map { NSAttributedString(string: $0, attributes: [.font: wordsFont]) }
    }

    /// The edge and padding round the glyph, the words' 4 pt margins and the chevron's 20 pt box.
    override var intrinsicContentSize: CGSize {
        var width: CGFloat = 18
        if glyph != nil { width += glyphSide + (wordsText != nil || caret != nil ? 4 : 0) }
        width += wordsText.map { ceil($0.size().width * 10) / 10 + (caret == nil && wordsMargin ? 4 : 0) } ?? 0
        if caret != nil { width += 20 }
        return CGSize(width: width, height: 32)
    }

    override var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            if !isEnabled { setHover(false) }
            alphaValue = isEnabled ? 1 : 0.48
            if let window = unsafe window { window.invalidateCursorRects(for: self) }
        }
    }

    override func mouseEntered(with event: NSEvent) { follow(event) }
    override func mouseMoved(with event: NSEvent) { follow(event) }
    override func mouseExited(with event: NSEvent) { setHover(false) }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
    }

    override func viewWillMove(toWindow window: NSWindow?) {
        if window == nil { setHover(false) }
        super.viewWillMove(toWindow: window)
    }

    private func follow(_ event: NSEvent) {
        let point = event.locationInWindow
        guard isEnabled, bounds.contains(convert(point, from: nil)), let content = unsafe window?.contentView else {
            setHover(false)
            return
        }
        setHover(content.hitTest(point)?.isDescendant(of: self) == true)
    }

    private func setHover(_ on: Bool) {
        guard on != hovered else { return }
        hovered = on
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let face = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7.5, yRadius: 7.5)
        let pressed = cell?.isHighlighted == true
        if isOn {
            style.quickFilterFill.setFill()
            face.fill()
        }
        if hovered || pressed {
            style.hover.setFill()
            face.fill()
        }
        (isOn ? style.quickFilterInk : style.border).setStroke()
        face.lineWidth = 1
        face.stroke()
        let ink = isOn ? style.quickFilterInk : brightInk ? style.unreadText : style.toolbarText
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        func place(_ x: CGFloat, _ width: CGFloat) -> CGFloat { rtl ? bounds.width - x - width : x }
        var x: CGFloat = 9
        if let glyph {
            let rect = CGRect(x: place(x, glyphSide), y: (bounds.height - glyphSide) / 2, width: glyphSide, height: glyphSide)
            Self.draw(glyph, in: rect, ink: isOn ? ink : (glyphInk ?? ink))
            x += glyphSide + (words != nil || caret != nil ? 4 : 0)
        }
        if let words {
            let string = NSAttributedString(string: words, attributes: [.font: wordsFont, .foregroundColor: ink])
            let size = string.size()
            string.draw(at: CGPoint(x: place(x, size.width), y: ((bounds.height - size.height) / 2 * 2).rounded() / 2))
            x += ceil(size.width * 10) / 10 + (caret == nil ? 4 : 0)
        }
        if let caret {
            let side: CGFloat = 16
            let rect = CGRect(x: place(x + 2, side), y: (bounds.height - side) / 2, width: side, height: side)
            Self.draw(caret, in: rect, ink: isOn ? ink : style.rowText, flipped: expanded)
        }
    }

    /// Draws a template `image` in `rect` tinted `ink`, upside down when `flipped`.
    static func draw(_ image: NSImage, in rect: CGRect, ink: NSColor, flipped: Bool = false) {
        let tinted = NSImage(size: rect.size, flipped: false) { area in
            image.draw(in: area)
            ink.set()
            area.fill(using: .sourceAtop)
            return true
        }
        NSGraphicsContext.saveGraphicsState()
        if flipped {
            let transform = NSAffineTransform()
            transform.translateX(by: rect.midX, yBy: rect.midY)
            transform.scaleX(by: 1, yBy: -1)
            transform.translateX(by: -rect.midX, yBy: -rect.midY)
            transform.concat()
        }
        tinted.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
    }
}
