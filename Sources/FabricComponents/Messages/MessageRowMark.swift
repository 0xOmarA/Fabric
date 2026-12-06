package import AppKit

/// The C40 leading marks for message selection, a jump or the open thread, and the matching focus ring.
package final class MessageRowMark: NSView {
    /// The three authored mark shapes.
    package enum Role {
        /// A two-point keyboard selection stripe.
        case selection
        /// The three-point stripe for a jump or an open thread.
        case navigation
        /// The keyboard focus outline: Slack's field ring, a 1 pt edge inside a 4 pt halo that reaches the row's edge.
        case focus
    }

    /// The edge stroke on the focus outline.
    private static let focusWidth = ComponentSlackFocus.edge
    /// The focus outline's inset: its halo fills the band between it and the row's edge.
    private static let focusInset = ComponentSlackFocus.halo
    /// The corner of the ring around the whole message list (N28F-5).
    package static let focusRadius: CGFloat = 6
    /// The message focus outline's round corner, as Slack's.
    private static let ringRadius: CGFloat = 8
    /// Keyboard selection is the narrower leading stripe.
    private static let selectionWidth: CGFloat = 2
    /// A jump or open thread uses the same wider stripe.
    private static let navigationWidth: CGFloat = 3

    /// The installed mark's geometry and paint style.
    private let role: Role
    /// The focus outline's halo, outside its edge.
    private let halo = ComponentFocusHaloLayer()
    /// The focus outline's colour, kept to place the halo again when the frame changes.
    private var focusColour: CGColor?

    /// A passive, initially hidden mark that leaves the row's input and accessibility with the row.
    package init(_ role: Role, identifier: NSUserInterfaceItemIdentifier? = nil) {
        self.role = role
        super.init(frame: .zero)
        self.identifier = identifier
        wantsLayer = true
        isHidden = true
        setAccessibilityElement(false)
        if case .focus = role {
            layer?.borderWidth = Self.focusWidth
            layer?.cornerRadius = Self.ringRadius
            layer?.cornerCurve = .circular
            layer?.masksToBounds = false
            layer?.addSublayer(halo)
        }
    }

    /// Views are assembled in code.
    package required init?(coder: NSCoder) { nil }

    /// No stripe or outline takes a click from the message it marks.
    package override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The rectangle in the row that this mark paints in either writing direction.
    package func frame(in row: CGRect, direction: NSUserInterfaceLayoutDirection) -> CGRect {
        let width: CGFloat
        switch role {
        case .focus: return row.insetBy(dx: Self.focusInset, dy: Self.focusInset)
        case .selection: width = Self.selectionWidth
        case .navigation: width = Self.navigationWidth
        }
        let leading = direction == .rightToLeft ? row.maxX - width : row.minX
        return CGRect(x: leading, y: row.minY, width: width, height: row.height)
    }

    /// Applies the resolved theme colour to the same shape used for placement.
    package func paint(_ colour: NSColor) {
        switch role {
        case .focus:
            layer?.borderColor = colour.cgColor
            focusColour = colour.cgColor
            placeHalo()
        case .selection, .navigation: layer?.backgroundColor = colour.cgColor
        }
    }

    /// The halo follows the outline's frame.
    package override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        placeHalo()
    }

    /// Draws the focus outline's halo around its bounds.
    private func placeHalo() {
        guard case .focus = role else { return }
        halo.placeHalo(around: bounds, radius: Self.ringRadius, link: focusColour, shown: true)
    }
}
