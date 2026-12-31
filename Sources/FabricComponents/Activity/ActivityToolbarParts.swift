import AppKit

/// Slack's select split button: the page checkbox and a chevron for the select menu in one outlined box, a 1 pt rule
/// between them.
final class ActivitySelectSplit: FlippedProgrammaticView {
    /// Checks or unchecks the page.
    var onCheck: () -> Void = {}
    /// Opens the select menu under the box.
    var onMenu: () -> Void = {}
    /// The checkbox's state.
    var state: NSControl.StateValue = .off {
        didSet {
            if state != oldValue { needsDisplay = true }
            checkElement.setAccessibilityValue(state == .on ? 1 : state == .mixed ? 2 : 0)
        }
    }
    /// Whether the checkbox takes clicks.
    var isEnabled = true {
        didSet { checkElement.setAccessibilityEnabled(isEnabled) }
    }
    /// The chevron, a template.
    var caret: NSImage? {
        didSet { needsDisplay = true }
    }
    private var style = ActivityFeedStyle.system
    private let checkElement = PressElement(isCheck: true)
    private let menuElement = PressElement(isCheck: false)

    /// The box's size.
    static let size = CGSize(width: 54, height: 32)
    /// The rule's x between the checkbox and the chevron.
    private static let split: CGFloat = 29

    override init(frame: NSRect) {
        super.init(frame: frame)
        checkElement.setAccessibilityRole(.checkBox)
        checkElement.setAccessibilityParent(self)
        menuElement.setAccessibilityRole(.menuButton)
        menuElement.setAccessibilityParent(self)
        checkElement.setAccessibilityEnabled(true)
        menuElement.setAccessibilityEnabled(true)
        checkElement.owner = self
        menuElement.owner = self
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    /// Updates colours and the two parts' names.
    func show(style: ActivityFeedStyle, checkLabel: String, menuLabel: String) {
        self.style = style
        checkElement.setAccessibilityLabel(checkLabel)
        menuElement.setAccessibilityLabel(menuLabel)
        toolTip = nil
        needsDisplay = true
    }

    override func accessibilityChildren() -> [Any]? {
        checkElement.setAccessibilityFrameInParentSpace(NSRect(x: 0, y: 0, width: Self.split, height: bounds.height))
        menuElement.setAccessibilityFrameInParentSpace(NSRect(x: Self.split, y: 0, width: bounds.width - Self.split, height: bounds.height))
        return [checkElement, menuElement]
    }

    override func accessibilityPerformPress() -> Bool {
        press(check: true)
    }

    /// Does what a click on the checkbox or the chevron does.
    fileprivate func press(check: Bool) -> Bool {
        if check {
            guard isEnabled else { return false }
            onCheck()
        } else {
            onMenu()
        }
        return true
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let leading = userInterfaceLayoutDirection == .rightToLeft ? point.x > bounds.width - Self.split : point.x < Self.split
        if leading {
            if isEnabled { onCheck() }
        } else {
            onMenu()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        func place(_ rect: CGRect) -> CGRect { rtl ? CGRect(x: bounds.width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height) : rect }
        let face = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7.5, yRadius: 7.5)
        style.border.setStroke()
        face.lineWidth = 1
        face.stroke()
        style.border.setFill()
        place(CGRect(x: Self.split, y: 5, width: 1, height: 22)).fill()
        Self.drawCheckbox(state, in: place(CGRect(x: 7, y: 8, width: 16, height: 16)), style: style)
        if let caret {
            ActivityToolbarButton.draw(caret, in: place(CGRect(x: 33, y: 8, width: 16, height: 16)), ink: style.unreadText)
        }
    }

    /// Slack's checkbox in `box` of a flipped view: outlined when off, filled with a mark in the unticked fill when on or mixed.
    static func drawCheckbox(_ state: NSControl.StateValue, in box: CGRect, style: ActivityFeedStyle) {
        let square = NSBezierPath(roundedRect: box, xRadius: 2, yRadius: 2)
        if state == .off {
            style.checkboxFill.setFill()
            square.fill()
            let edge = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 1.5, yRadius: 1.5)
            edge.lineWidth = 1
            style.checkboxEdge.setStroke()
            edge.stroke()
        } else {
            style.checkboxChecked.setFill()
            square.fill()
            let mark = NSBezierPath()
            mark.lineWidth = 1.75
            mark.lineCapStyle = .round
            mark.lineJoinStyle = .round
            if state == .mixed {
                mark.move(to: CGPoint(x: box.minX + 4, y: box.midY))
                mark.line(to: CGPoint(x: box.maxX - 4, y: box.midY))
            } else {
                mark.move(to: CGPoint(x: box.minX + 3.75, y: box.midY))
                mark.line(to: CGPoint(x: box.minX + 6.5, y: box.maxY - 4.25))
                mark.line(to: CGPoint(x: box.maxX - 3.5, y: box.minY + 4.25))
            }
            style.checkboxFill.setStroke()
            mark.stroke()
        }
    }
}

/// One part of the split button as VoiceOver reaches it; assistive applications call it on the main thread.
private nonisolated final class PressElement: NSAccessibilityElement {
    private let isCheck: Bool
    weak var owner: ActivitySelectSplit?

    init(isCheck: Bool) {
        self.isCheck = isCheck
        super.init()
    }

    override func accessibilityPerformPress() -> Bool {
        let owner = owner
        let isCheck = isCheck
        return MainActor.assumeIsolated { owner?.press(check: isCheck) ?? false }
    }
}

/// Slack's Detailed / Dense toggle: two 30 pt glyph buttons on a rounded track, the chosen one on a raised outlined half.
final class ActivityDensityToggle: FlippedProgrammaticView {
    /// The detailed layout's button.
    let detailed: IconButtonView
    /// The dense layout's button.
    let dense: IconButtonView
    /// Whether the dense half is chosen.
    var isDense = false {
        didSet {
            guard isDense != oldValue else { return }
            updateChoice()
            needsDisplay = true
        }
    }
    private var style = ActivityFeedStyle.system

    static let size = CGSize(width: 60, height: 28)

    init(detailed: IconButtonView, dense: IconButtonView) {
        self.detailed = detailed
        self.dense = dense
        super.init(frame: .zero)
        addSubview(detailed)
        addSubview(dense)
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        for button in [detailed, dense] {
            button.setAccessibilityRole(.radioButton)
            button.cell?.setAccessibilityRole(.radioButton)
        }
        updateChoice()
    }

    private func updateChoice() {
        for button in [detailed, dense] {
            button.isOn = (button === dense) == isDense
            let chosen = NSNumber(value: button.isOn)
            button.setAccessibilityValue(chosen)
            button.cell?.setAccessibilityValue(chosen)
        }
    }

    func show(style: ActivityFeedStyle, label: String) {
        self.style = style
        setAccessibilityLabel(label)
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        detailed.frame = CGRect(x: rtl ? 30 : 0, y: -0.5, width: 30, height: 29)
        dense.frame = CGRect(x: rtl ? 0 : 30, y: -0.5, width: 30, height: 29)
    }

    override func draw(_ dirtyRect: NSRect) {
        style.toggleTrack.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        let half = CGRect(x: isDense != rtl ? 30 : 0, y: 0, width: 30, height: 28)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.047)
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.shadowBlurRadius = 2
        shadow.set()
        style.surface.setFill()
        NSBezierPath(roundedRect: half, xRadius: 8, yRadius: 8).fill()
        NSGraphicsContext.restoreGraphicsState()
        let edge = NSBezierPath(roundedRect: half.insetBy(dx: 0.5, dy: 0.5), xRadius: 7.5, yRadius: 7.5)
        edge.lineWidth = 1
        style.toggleEdge.setStroke()
        edge.stroke()
    }
}
