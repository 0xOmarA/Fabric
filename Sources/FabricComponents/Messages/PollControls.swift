package import AppKit

/// A key on one of a poll's controls that moves the focus.
package enum PollControlKey: Equatable {
    /// Tab.
    case next
    /// Shift-Tab.
    case previous
    /// Escape.
    case escape
}

/// A control inside a poll's message: borderless, refusing the click that only brings Fabric forward, taking the keyboard
/// focus only when the row moves it there by the keyboard, drawing the system's focus ring round its own shape, pressed by
/// Space or Return, and handing Tab, Shift-Tab and Escape to the row.
package class PollKeyButton: NSButton {
    /// Takes Tab, Shift-Tab and Escape for the row; answers whether it took the key.
    package var onKey: (PollKeyButton, PollControlKey) -> Bool = { _, _ in false }
    /// The host resolves the window that owns the button.
    package var windowResolver: @MainActor (NSView) -> NSWindow? = { _ in nil }
    /// Whether the keyboard brought the focus here: only then does the control take it, so a click never moves it.
    private var focusFromKeyboard = false

    /// A borderless button.
    override package init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        focusRingType = .exterior
        isHidden = true
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Takes the keyboard focus, as the row's Tab and Shift-Tab do; false when it cannot.
    package func takeKeyboardFocus() -> Bool {
        guard let window = windowResolver(self) else {
            return false
        }
        focusFromKeyboard = true
        let taken = window.makeFirstResponder(self)
        if !taken {
            focusFromKeyboard = false
        }
        return taken
    }

    /// Hides the control, handing keyboard focus back to the host if the control still has it.
    package func leave(returnFocus: () -> Void) {
        if windowResolver(self)?.firstResponder === self {
            returnFocus()
        }
        isHidden = true
    }

    /// The control acts for others or asks first: the click that only brings Fabric forward from another app never presses
    /// it (`FirstClick.swift`).
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        false
    }

    /// Only while the keyboard brings the focus, and only while it can be pressed.
    override package var acceptsFirstResponder: Bool {
        focusFromKeyboard && isEnabled && !isHidden
    }

    /// Never a stop of the window's key-view loop: Tab reaches it only from its message.
    override package var canBecomeKeyView: Bool {
        false
    }

    /// The focus comes only from the keyboard: a window asked to make the control first responder otherwise (a click's
    /// focus, a test, an assistive tool's focus request goes through `takeKeyboardFocus`) is refused.
    override package func becomeFirstResponder() -> Bool {
        focusFromKeyboard && isEnabled && !isHidden && super.becomeFirstResponder()
    }

    /// Losing the focus ends the keyboard's claim on it.
    override package func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            focusFromKeyboard = false
        }
        return resigned
    }

    /// Space and Return press the control; Tab, Shift-Tab and Escape go to the row.
    override package func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty, let key = event.charactersIgnoringModifiers else {
            super.keyDown(with: event)
            return
        }
        let moving: PollControlKey? =
            switch key {
            case "\t": event.modifierFlags.contains(.shift) ? .previous : .next
            case "\u{19}": .previous
            case "\u{1b}": .escape
            default: nil
            }
        if let moving {
            if !onKey(self, moving) {
                super.keyDown(with: event)
            }
            return
        }
        if key == " " || key == "\r" || key == "\u{3}" {
            performClick(nil)
            return
        }
        super.keyDown(with: event)
    }

    /// The ring follows the control's rounded shape.
    override package func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: PollResultSpacing.optionRadius, yRadius: PollResultSpacing.optionRadius).fill()
    }

    /// The ring's extent: the control.
    override package var focusRingMaskBounds: NSRect {
        bounds
    }
}

/// The click target over one answer's voters' faces: transparent, above the answer's button so a click on the faces
/// opens Poll Details and never votes; the click that only brings Fabric forward does nothing. VoiceOver reaches Poll
/// Details through the message's actions, so the target is not an element of its own.
package final class PollFacesTarget: NSButton {
    /// A titleless, transparent button.
    override package init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        isTransparent = true
        title = ""
        setAccessibilityElement(false)
        cell?.setAccessibilityElement(false)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The first click from another app only brings Fabric forward (`FirstClick.swift`).
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        false
    }

    /// Never a stop of the keyboard: the message menu's Poll Details is the keyboard's way.
    override package var acceptsFirstResponder: Bool {
        false
    }

    /// The pointing hand over the whole tally says it opens something, unlike the answer beside it.
    override package func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

/// One poll answer's button: transparent over the row the card draws, which shows the answer.
package final class PollOptionButton: PollKeyButton {
    /// The answer it votes for.
    package var answer: String?
    /// The ink of the hover and held faces (B-102): 5% of it under the pointer, 10% while held.
    package var faceInk: NSColor = .labelColor {
        didSet { needsDisplay = true }
    }
    /// Whether the pointer is over the answer.
    package var hovered = false {
        didSet {
            if hovered != oldValue { needsDisplay = true }
        }
    }
    /// The tracking area that hears the pointer enter and leave.
    private var tracking: NSTrackingArea?

    /// A titleless, transparent button.
    override package init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isTransparent = true
        title = ""
        setButtonType(.momentaryChange)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows `control`: its frame, whether it takes a press, and what assistive tools are told it is.
    package func show(_ control: PollOptionControl) {
        answer = control.answer
        frame = control.frame
        isEnabled = control.state == .pressable
        toolTip = control.label
        let role: NSAccessibility.Role = control.kind == .radio ? .radioButton : .checkBox
        let value = control.chosen ? 1 : 0
        setAccessibilityRole(role)
        setAccessibilityLabel(control.label)
        setAccessibilityValue(value)
        setAccessibilityHelp(control.result)
        cell?.setAccessibilityRole(role)
        cell?.setAccessibilityLabel(control.label)
        cell?.setAccessibilityValue(value)
        cell?.setAccessibilityHelp(control.result)
        isHidden = false
        noteFocusRingMaskChanged()
        needsDisplay = true
    }

    /// Hears the pointer over the whole answer while the window is key.
    override package func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }

    /// The pointer came over the answer.
    override package func mouseEntered(with event: NSEvent) {
        hovered = true
    }

    /// The pointer left the answer.
    override package func mouseExited(with event: NSEvent) {
        hovered = false
    }

    /// A button taken out of the window forgets the pointer.
    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        hovered = false
    }

    /// Over the card's own drawing of the answer: a quiet face under the pointer and a stronger one while held, only
    /// while a press can vote; native tracking drops the held face when the pointer is dragged out.
    override package func draw(_ dirtyRect: NSRect) {
        let held = cell?.isHighlighted == true
        if isEnabled, hovered || held {
            faceInk.withAlphaComponent(held ? 0.1 : 0.05).setFill()
            let radius = PollResultSpacing.optionRadius
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }
        super.draw(dirtyRect)
    }
}

/// A poll's End Poll… in its footer: the link colour, asking "End this poll?" before anything is sent.
package final class PollEndButton: PollKeyButton {
    /// The localized End Poll control in the link role.
    package init(title: String, hint: String, font: NSFont, ink: NSColor) {
        super.init(frame: .zero)
        attributedTitle = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: ink])
        toolTip = hint
        setAccessibilityLabel(title)
        setAccessibilityHelp(hint)
        cell?.setAccessibilityLabel(title)
        cell?.setAccessibilityHelp(hint)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }
}

/// One answer's control over its row.
nonisolated package struct PollOptionControl: Equatable {
    /// What kind of control assistive tools are told it is.
    package enum Kind: Equatable {
        /// One answer per vote: a radio button.
        case radio
        /// Several answers per vote: a checkbox.
        case checkbox
    }

    /// How the answer's row behaves.
    package enum State: Equatable {
        /// A click votes.
        case pressable
        /// A button that does nothing yet.
        case disabled
        /// Display only.
        case display
    }

    /// The answer's ID.
    package let answer: String
    /// The row's frame.
    package let frame: NSRect
    /// The answer's words.
    package let label: String
    /// Whether the user chose it.
    package let chosen: Bool
    /// How it behaves.
    package let state: State
    /// A radio button or a checkbox.
    package let kind: Kind
    /// Its votes and share, said after its text while the card shows results; nil otherwise.
    package let result: String?

    /// The measured row and its action state, as seen by accessibility and pointer input.
    package init(answer: String, frame: NSRect, label: String, chosen: Bool, state: State, kind: Kind, result: String?) {
        self.answer = answer
        self.frame = frame
        self.label = label
        self.chosen = chosen
        self.state = state
        self.kind = kind
        self.result = result
    }
}
