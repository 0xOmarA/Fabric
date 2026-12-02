public import AppKit

/// The palette of a native C69 form switch.
package struct FormSwitchPalette {
    /// The on track.
    package let on: NSColor
    /// The off track.
    package let off: NSColor
    /// The off outline and knob.
    package let edge: NSColor
    /// The check and knob on a selected track.
    package let ink: NSColor
    /// The disabled wash.
    package let disabled: NSColor

    /// Assigns the switch's appearance-aware roles.
    package init(on: NSColor, off: NSColor, edge: NSColor, ink: NSColor, disabled: NSColor) {
        self.on = on
        self.off = off
        self.edge = edge
        self.ink = ink
        self.disabled = disabled
    }
}

/// Slack's toggle (`channel-management/012`'s Make private): a 54 by 30 pt pill. Off, a 1.5 pt `prefsChoiceEdge` edge
/// on `prefsChoiceWell` with a 22 pt knob of the edge's colour at the leading end; on, `primaryGreen` with a white knob
/// at the trailing end and a white check left of it. A `.switch` `NSButton` underneath, so a click, Space and VoiceOver ("switch") are AppKit's. It
/// shows the system's focus ring round its pill (DESIGN.md 3.32.5).
open class FormSwitchControl: NSButton {
    /// The switch roles supplied by the host.
    private let palette: FormSwitchPalette
    /// The pill's size (Slack's 54 by 30 pt, `gallery-2026-11/03…/02-create-channel/05`).
    package static let size = NSSize(width: 54, height: 30)
    /// The knob's side.
    package static let knob: CGFloat = 22

    /// A toggle, off.
    package init(palette: FormSwitchPalette) {
        self.palette = palette
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        setButtonType(.switch)
        title = ""
        imagePosition = .imageOnly
        isBordered = false
        focusRingType = .exterior
        setAccessibilityRole(.checkBox)
        cell?.setAccessibilityRole(.checkBox)
        setAccessibilitySubrole(.switch)
        cell?.setAccessibilitySubrole(.switch)
    }

    /// The focus ring's shape: the pill.
    override public func drawFocusRingMask() {
        Self.pill(in: .zero).fill()
    }

    /// A focused switch takes one unmodified Space per press, including inside a hosted Settings pane.
    override public func keyDown(with event: NSEvent) {
        guard event.charactersIgnoringModifiers == " ",
              event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        if isEnabled, !event.isARepeat { performClick(self) }
    }

    /// The focus ring's bounds: the pill's.
    override public var focusRingMaskBounds: NSRect {
        NSRect(origin: .zero, size: Self.size)
    }

    /// The pill's outline, its top-left corner at `origin`.
    static func pill(in origin: NSPoint) -> NSBezierPath {
        let pill = NSRect(origin: origin, size: Self.size).insetBy(dx: 0.75, dy: 0.75)
        return NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2)
    }

    /// Switches are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// The pill's size.
    override public var intrinsicContentSize: NSSize {
        Self.size
    }

    /// The pill and the knob in place of the system's checkbox.
    override public func draw(_ dirtyRect: NSRect) {
        let on = state == .on
        let path = Self.pill(in: .zero)
        let edge = palette.edge
        if on {
            palette.on.setFill()
            path.fill()
        } else {
            palette.off.setFill()
            path.fill()
            edge.setStroke()
            path.lineWidth = 1.5
            path.stroke()
        }
        let inset = (Self.size.height - Self.knob) / 2
        let x = on ? Self.size.width - inset - Self.knob : inset
        (on ? palette.ink : edge).setFill()
        NSBezierPath(ovalIn: NSRect(x: x, y: inset, width: Self.knob, height: Self.knob)).fill()
        if on {
            checkMark().stroke()
        }
        if !isEnabled {
            palette.disabled.withAlphaComponent(0.5).setFill()
            path.fill()
        }
    }
}

extension FormSwitchControl {
    /// The white check Slack draws inside the on pill, left of the knob: 2 pt round strokes from (10.5, 14.5) down to
    /// (13.8, 17.8) and up to (19.6, 11) from the pill's top leading corner (`02-create-channel/05`), set in
    /// `onPrimary`.
    private func checkMark() -> NSBezierPath {
        let height = Self.size.height
        let point = { (x: CGFloat, y: CGFloat) in NSPoint(x: x, y: self.isFlipped ? y : height - y) }
        let check = NSBezierPath()
        check.move(to: point(10.5, 14.5))
        check.line(to: point(13.8, 17.8))
        check.line(to: point(19.6, 11))
        check.lineWidth = 2
        check.lineCapStyle = .round
        check.lineJoinStyle = .round
        palette.ink.setStroke()
        return check
    }
}
