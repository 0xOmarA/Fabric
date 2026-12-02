public import AppKit

/// Whether an action can run on the first click in an inactive window (DESIGN 3.0).
nonisolated package enum ActionButtonReach: Sendable {
    /// Keep the native button policy for existing local controls.
    case native
    /// The action only affects this window or this person.
    case local
    /// The action changes something other people can see. The window first becomes key.
    case shared
}

/// A native button that owns first-click policy and keyboard admission. Form and shell hosts still register the button
/// in their own key-view loop and attach their action as a native target and selector.
open class ActionButtonView: NSButton {
    /// Who is affected by the currently installed action.
    package var reach: ActionButtonReach = .native
    /// When supplied, the host window's current Keyboard Navigation setting.
    package var keyboardNavigation: (() -> Bool)?

    /// A focused row action can take Return without becoming the window's default.
    package var activatesFocusedReturn = false

    /// Installs the system's button and its native activation and accessibility.
    override public init(frame: NSRect) {
        super.init(frame: frame)
    }

    /// Buttons are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// An inactive window can execute an available local action on the click that activates it.
    override open func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        guard isEnabled else {
            return false
        }
        switch reach {
        case .native: return super.acceptsFirstMouse(for: event)
        case .local: return true
        case .shared: return false
        }
    }

    /// A visible, enabled window button admits a key-view stop only under its host's keyboard policy.
    override open var canBecomeKeyView: Bool {
        if keyboardNavigation == nil {
            return super.canBecomeKeyView
        }
        return isEnabled && !isHiddenOrHasHiddenAncestor && acceptsFirstResponder && keyboardNavigation?() == true
    }

    /// Runs an explicit row activation while leaving the window's default-key behavior to AppKit.
    override open func keyDown(with event: NSEvent) {
        if event.keyCode == 49, event.modifierFlags.intersection([.shift, .option, .control, .command]).isEmpty,
           isEnabled {
            if !event.isARepeat { performClick(nil) }
        } else if activatesFocusedReturn, Self.isUnmodifiedReturn(event) {
            performClick(nil)
        } else {
            super.keyDown(with: event)
        }
    }

    /// Return or Enter without modifiers activates a focused directory action.
    private static func isUnmodifiedReturn(_ event: NSEvent) -> Bool {
        event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
            && [.carriageReturn, .enter].contains(event.specialKey)
    }

    /// Return reaches the default action.
    package func setDefaultAction(_ isDefault: Bool) {
        keyEquivalent = isDefault ? "\r" : ""
    }
}
