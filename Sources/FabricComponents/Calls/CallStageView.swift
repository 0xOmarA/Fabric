package import AppKit
internal import CoreImage

/// The call window's root view: Slack's huddle aubergine, laid out by its controller.
package final class CallStageView: NSView {
    /// Lays the stage's parts out.
    package var onLayout: () -> Void = {}
    /// The views that take no click now: the chrome while it fades out. A click there reaches the stage, which moves
    /// the window as its background does.
    package var refusingClicks: [NSView] = []
    /// Hears the pointer move over the window, entering it included (3.25.4's controls hiding).
    package var onPointerMoved: () -> Void = {}

    /// The inset dark panel shown in the mini window.
    package let panel = NSView()
    /// The full-size peer screen while it is being shared.
    package let screen = NSView()
    /// The scrim over a frozen held screen.
    package let heldVeil = NSView()
    /// Visible hold information over the stage.
    package let heldLabel = NSTextField(labelWithString: "")
    /// The explanation at the center of an ended call.
    package let endedReason = NSTextField(wrappingLabelWithString: "")
    /// Current semantic stage roles from the host.
    private let colours: (NSAppearance) -> (stage: NSColor, panel: NSColor, ink: NSColor, veil: NSColor)

    /// A layer-backed stage that follows the pointer across its whole area.
    package init(heldFont: NSFont, endedFont: NSFont, colours: @escaping (NSAppearance) -> (NSColor, NSColor, NSColor, NSColor)) {
        self.colours = colours
        super.init(frame: .zero)
        wantsLayer = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        setAccessibilityRole(.group)
        panel.wantsLayer = true
        panel.layer?.cornerRadius = CallWindowMetrics.controlRadius
        panel.layer?.cornerCurve = .continuous
        screen.wantsLayer = true
        screen.setAccessibilityElement(true)
        screen.setAccessibilityRole(.image)
        screen.layerUsesCoreImageFilters = true
        heldVeil.wantsLayer = true
        heldLabel.font = heldFont
        heldLabel.alignment = .center
        heldLabel.maximumNumberOfLines = CallVisualMetrics.heldLineCount
        heldLabel.lineBreakMode = .byWordWrapping
        heldLabel.cell?.wraps = true
        heldLabel.cell?.truncatesLastVisibleLine = true
        endedReason.font = endedFont
        endedReason.alignment = .center
        endedReason.lineBreakMode = .byWordWrapping
        endedReason.maximumNumberOfLines = CallVisualMetrics.endedReasonLines
        endedReason.cell?.wraps = true
        paint()
    }

    /// Updates the inset panel for the mini-window arrangement.
    package func showMiniPanel(_ shown: Bool) {
        panel.isHidden = !shown
    }

    /// Shows hold information and freezes the shared screen under its veil.
    package func showHold(_ text: String?, showLabel: Bool, overScreen: Bool) {
        heldLabel.stringValue = text ?? ""
        heldLabel.isHidden = !showLabel || text == nil
        let overHeldScreen = overScreen && text != nil
        heldVeil.isHidden = !overHeldScreen
        screen.layer?.filters = overHeldScreen ? [heldBlur].compactMap(\.self) : nil
    }

    /// The measured hold label for a stage or participant tile.
    package func heldLabelFrame(in area: CGRect) -> CGRect {
        let inset = CallVisualMetrics.heldInset
        let width = max(0, area.width - 2 * inset)
        let height = ceil(heldLabel.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        return CGRect(x: area.minX + inset, y: (area.midY - height / 2).rounded(), width: width, height: height)
    }

    /// The avatar and fully visible reason on the ended window's stage.
    package func placeEndedContent(avatar: NSView, in area: CGRect, width: CGFloat) {
        let inset = CallVisualMetrics.endedReasonInset
        let gap = CallVisualMetrics.endedReasonGap
        let measure = max(0, width - 2 * inset)
        let reasonHeight = ceil(endedReason.sizeThatFits(CGSize(width: measure, height: .greatestFiniteMagnitude)).height)
        let side = CallWindowMetrics.avatar
        let height = side + gap + reasonHeight
        let avatarY = (area.midY + height / 2 - side).rounded()
        avatar.frame = CGRect(x: ((width - side) / 2).rounded(), y: avatarY, width: side, height: side)
        endedReason.frame = CGRect(x: inset, y: avatarY - gap - reasonHeight, width: measure, height: reasonHeight)
    }

    /// A blur on the last media frame, separate from the stage's own control plates.
    private var heldBlur: CIFilter? {
        let filter = CIFilter(name: "CIGaussianBlur")
        filter?.setValue(CallVisualMetrics.heldBlurRadius, forKey: kCIInputRadiusKey)
        return filter
    }

    /// The stage's layers redraw under the new display appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// Uses the current roles for the call's backplate and passive labels.
    private func paint() {
        let roles = colours(effectiveAppearance)
        layer?.backgroundColor = roles.stage.cgColor
        panel.layer?.backgroundColor = roles.panel.cgColor
        heldVeil.layer?.backgroundColor = roles.veil.cgColor
        heldLabel.textColor = roles.ink
        endedReason.textColor = roles.ink
    }

    /// The view under `point`; the stage itself over a view that refuses clicks now.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if let hit, refusingClicks.contains(where: { hit.isDescendant(of: $0) }) {
            return self
        }
        return hit
    }

    /// The pointer moved over the window.
    override package func mouseMoved(with event: NSEvent) {
        onPointerMoved()
    }

    /// The pointer came over the window.
    override package func mouseEntered(with event: NSEvent) {
        onPointerMoved()
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Asks the controller to lay the parts out.
    override package func layout() {
        super.layout()
        onLayout()
    }
}
