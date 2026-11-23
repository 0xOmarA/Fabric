public import AppKit

/// An area that lends its clicks to one control: it lies over the control and the parts that belong to it (a rail tab's
/// tile, the gap under it and its label), draws nothing and is no element for assistive applications, and a click in
/// it reaches the control while the control shows and is enabled, so the control tracks the press as its own.
///
/// ```swift
/// let reach = ControlClickReach()
/// reach.control = tile
/// reach.frame = tile.frame.union(label.frame)
/// ```
open class ControlClickReach: NSView {
    /// The control that takes the area's clicks.
    public weak var control: NSControl?

    /// An area that takes no click of its own.
    public init() {
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    /// Built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// A click in the area reaches the control, while the control shows and takes clicks.
    override open func hitTest(_ point: NSPoint) -> NSView? {
        guard let target = self.control, !target.isHidden, target.isEnabled, super.hitTest(point) != nil else {
            return nil
        }
        return target
    }
}
