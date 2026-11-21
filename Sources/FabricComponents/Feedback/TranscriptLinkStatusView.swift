public import AppKit

/// The transcript's centred notice while a linked message is loading or unavailable.
open class TranscriptLinkStatusView: NSView {
    /// The line's clearance from either edge of the transcript.
    private static let inset: CGFloat = 16
    /// The space above its retry button.
    private static let actionGap: CGFloat = 8
    /// The wrapping notice.
    package let label = NSTextField(wrappingLabelWithString: "")
    /// The native retry action.
    package let retryControl: NSButton

    /// Starts hidden with the host's resolved type and colour.
    package init(retryTitle: String, font: NSFont, ink: NSColor) {
        retryControl = NSButton(title: retryTitle, target: nil, action: nil)
        super.init(frame: .zero)
        label.alignment = .center
        label.textColor = ink
        label.font = font
        retryControl.bezelStyle = .rounded
        addSubview(label)
        addSubview(retryControl)
        isHidden = true
    }

    /// The transcript constructs its notice in code.
    public required init?(coder: NSCoder) { nil }

    /// Displays the current notice, with a retry only when its request allows it.
    package func display(_ message: String?, allowsRetry: Bool) {
        label.stringValue = message ?? ""
        retryControl.isHidden = message == nil || !allowsRetry
        isHidden = message == nil
        needsLayout = true
    }

    /// Places the line and its optional action as a single centred group.
    override public func layout() {
        super.layout()
        let width = max(bounds.width - 2 * Self.inset, 0)
        let labelHeight = label.sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude)).height
        let buttonSize = retryControl.isHidden ? .zero : retryControl.fittingSize
        let total = labelHeight + (retryControl.isHidden ? 0 : Self.actionGap + buttonSize.height)
        let top = (bounds.height - total) / 2
        label.frame = NSRect(x: Self.inset, y: top, width: width, height: labelHeight)
        retryControl.frame = NSRect(
            x: ((bounds.width - buttonSize.width) / 2).rounded(), y: top + labelHeight + Self.actionGap,
            width: buttonSize.width, height: buttonSize.height)
    }

    /// Like the transcript, starts from the top.
    override public var isFlipped: Bool { true }

    /// Keeps the underlying transcript reachable except on the visible retry action.
    override public func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, !retryControl.isHidden else { return nil }
        let hit = super.hitTest(point)
        return hit === retryControl || hit?.isDescendant(of: retryControl) == true ? hit : nil
    }
}
