package import AppKit
internal import FabricComponents
package import FabricCore

/// Keyboard focus in one window (ES 1.8.7, DESKTOP-05): which field owns it, and where it goes back to.
///
/// Views register under their `FocusOwner`. Focusing an owner makes its view first responder synchronously, inside
/// the call, so a panel opened by a shortcut receives every following key event in order without any timing.
/// Transient surfaces (sheets, popovers, the reply overlay's composer) push themselves and give focus back to the previous owner
/// when they are dismissed; Escape does the same. Typing while the timeline has focus is forwarded, first character
/// included, to the active composer. Explicitly opening a room focuses its visible composer. Stepping through the
/// list, or opening a room that cannot be composed in, keeps the focus on the list.
///
/// ```swift
/// focus.register(composer.textView, as: .mainComposer(room), in: window)
/// focus.roomOpened(room)       // the composer is first responder when this returns
/// ```
package final class FocusCoordinator {
    /// The registered views, held weakly.
    private var registrations: [FocusOwner: FocusRegistration] = [:]
    /// Owners in the order they took focus; the last one holds it.
    private(set) var stack: [FocusOwner] = []
    /// The room whose composer typing goes to.
    private var activeRoom: RoomId?

    /// A coordinator with nothing registered.
    package init() {}

    package var current: FocusOwner? {
        stack.last
    }

    package func register(_ view: NSView, as owner: FocusOwner, in window: NSWindow) {
        registrations[owner] = FocusRegistration(view: view, window: window)
    }

    /// Forgets `owner`'s field (its room closed, its sheet went away).
    package func unregister(_ owner: FocusOwner) {
        registrations[owner] = nil
        stack.removeAll { $0 == owner }
    }

    /// Whether a field or its native editor currently owns the keyboard.
    package func hasKeyboard(_ owner: FocusOwner) -> Bool {
        guard let registration = registrations[owner], let view = registration.view,
              let responder = registration.window?.firstResponder
        else {
            return false
        }
        return responder === view || responder === (view as? NSTextField)?.currentEditor()
    }

    /// Gives focus to `owner`, replacing the current owner unless that is a transient surface still showing.
    @discardableResult
    package func focus(_ owner: FocusOwner) -> FocusOutcome {
        guard makeFirstResponder(owner) else {
            return .notRegistered
        }
        stack.removeAll { $0 == owner }
        stack.append(owner)
        if case .mainComposer(let room) = owner {
            activeRoom = room
        }
        return .focused
    }

    /// Opens a transient surface: it takes focus and the previous owner is remembered.
    @discardableResult
    package func push(_ owner: FocusOwner) -> FocusOutcome {
        guard makeFirstResponder(owner) else {
            return .notRegistered
        }
        stack.append(owner)
        return .focused
    }

    /// Escape or a dismissed surface: focus returns to the owner before the current one.
    @discardableResult
    package func returnToPrevious() -> FocusOutcome {
        guard stack.count > 1 else {
            return .notRegistered
        }
        stack.removeLast()
        while let previous = stack.last {
            if makeFirstResponder(previous) {
                return .focused
            }
            stack.removeLast()
        }
        return .notRegistered
    }

    /// Closes the transient surface or overlay `owner` (the reply overlay, a sheet): when it holds focus, focus returns
    /// to the owner before it, so the main composer gets its focus back when the overlay composer closes; otherwise it
    /// is only forgotten.
    @discardableResult
    package func close(_ owner: FocusOwner) -> FocusOutcome {
        guard current == owner else {
            stack.removeAll { $0 == owner }
            return .notRegistered
        }
        let outcome = returnToPrevious()
        registrations[owner] = nil
        return outcome
    }

    /// A restored conversation must accept later typing from its transcript, even when the window
    /// keeps focus elsewhere. A returning tab can already have its own active editor.
    package func roomOpened(_ room: RoomId, keepingListFocus: Bool = false, activeTab: NSView? = nil, moveFocus: Bool = true) {
        activeRoom = room
        guard moveFocus else { return }
        if let activeTab, let responder = FormKit.window(of: activeTab)?.firstResponder as? NSView,
            responder.isDescendant(of: activeTab) { return }
        if keepingListFocus || focus(.mainComposer(room)) == .notRegistered {
            focus(.roomList)
        }
    }

    /// Typing while the timeline has focus: the active composer takes focus and receives `event`, so no character
    /// is lost. Returns whether the event was forwarded; keys with Command or Control, function keys and keys
    /// without text are not typing.
    @discardableResult
    package func forwardTyping(_ event: NSEvent, intent: ReturningComposer.Intent = .resume) -> TypingForward {
        guard TypingForward.isTyping(event), let room = activeRoom, case .focused = focus(.mainComposer(room)),
            let composer = registrations[.mainComposer(room)]?.view
        else {
            return .notForwarded
        }
        TypingForward.deliver(event, to: composer, in: registrations[.mainComposer(room)]?.window, intent: intent)
        return .forwarded
    }

    /// Makes `owner`'s view first responder of its window, at once; never a view that is not drawn. AppKit makes a view
    /// under a hidden ancestor first responder and types into it, so a composer under a locked account's page (DESIGN.md
    /// 3.20.6) would take keystrokes no one sees and queue what they typed.
    private func makeFirstResponder(_ owner: FocusOwner) -> Bool {
        // An inactive account can keep an editor alive after its view left
        // the window. AppKit may accept that editor as first responder.
        guard let registration = registrations[owner], let view = registration.view, let window = registration.window,
            !view.isHiddenOrHasHiddenAncestor
        else {
            return false
        }
        if owner.isComposer {
            guard let content = window.contentView, view.isDescendant(of: content) else { return false }
        }
        if let list = view as? SidebarListTable {
            return list.takeKeyboardFocus(in: window)
        }
        // A view under the picture of the conversation shown before gets the keyboard when the picture lifts: its request
        // stands, so it is not answered by giving the keyboard to the list (a click on another row left it there, A16).
        return window.makeFirstResponder(view) || (window as? ShellWindow)?.defersFocus(to: view) == true
    }
}

/// Whether focusing worked.
nonisolated package enum FocusOutcome: Sendable, Equatable {
    /// The owner's view is first responder.
    case focused
    /// The owner has no registered view, its view is not drawn, or its window refused.
    case notRegistered
}

/// Whether a key typed in the timeline went to the composer.
package enum TypingForward: Equatable {
    /// The composer took focus and the key.
    case forwarded
    /// The key was not typing, or no composer is active.
    case notForwarded

    /// The first character that moved focus has already passed through the
    /// window. Keep it with the following keys until the draft selection returns.
    package static func deliver(_ event: NSEvent, to composer: NSView, in window: NSWindow?, intent: ReturningComposer.Intent = .resume) {
        if let shell = window as? ShellWindow,
            let field = composer as? ComposerTextView, let controller = field.actions as? ComposerController {
            if case .answer = intent, let key = controller.draftKey, key.thread == .main,
               !controller.isEditing, shell.returningComposer == nil, shell.firstResponder === field {
                let pending = ReturningComposer(draft: key, reply: field, intent: .answer)
                shell.returningComposer = pending
                if pending.take(event, in: shell) {
                    pending.resume(in: shell, composer: controller)
                    return
                }
                shell.returningComposer = nil
            }
            if let answer = ReturningComposer.waitForDraft(in: controller) {
                answer.keyDown(with: event)
                return
            }
            if shell.returningComposer?.take(event, in: shell) == true { return }
        }
        composer.keyDown(with: event)
    }

    /// Whether `event` types text: a key-down with characters, no Command or Control, not a function key.
    package static func isTyping(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, !event.modifierFlags.contains(.command), !event.modifierFlags.contains(.control),
            let characters = event.characters, let first = characters.unicodeScalars.first
        else {
            return false
        }
        let functionKeys: ClosedRange<UInt32> = 0xF700...0xF8FF
        return !functionKeys.contains(first.value) && first.properties.generalCategory != .control
    }
}

/// One registered field, held weakly with its window.
private struct FocusRegistration {
    /// The field.
    weak var view: NSView?
    /// The window it lives in.
    weak var window: NSWindow?
}
