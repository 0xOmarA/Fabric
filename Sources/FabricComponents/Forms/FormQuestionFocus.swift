package import AppKit

/// Keeps the keyboard and accessibility inside an in-page form question and gives them back on dismissal.
@MainActor
package final class FormQuestionFocus {
    /// The question's two key-loop actions.
    package enum Key {
        /// Moves to the other available action or keeps the only key stop.
        case advance
        /// Cancels the question.
        case dismiss
    }

    /// The page whose contents the question covers.
    private weak var page: NSView?
    /// The applicable window for the local key route.
    private weak var window: NSWindow?
    /// The responder before the question replaced the page's actions.
    private weak var previous: NSResponder?
    /// The safe action while this question is visible.
    private weak var cancel: NSButton?
    /// The second key stop once the question offers confirmation.
    private weak var confirm: NSButton?
    /// Cancels the current question, including its discovery stage.
    private let dismiss: () -> Void
    /// The route for keys AppKit would otherwise send through the window's normal key loop.
    private var monitor: Any?

    /// Starts once the covered page has a window.
    package init(
        page: NSView, window: NSWindow, previous: NSResponder?, questionKey: @escaping (NSEvent) -> Key?, dismiss: @escaping () -> Void
    ) {
        self.page = page
        self.window = window
        self.previous = Self.control(of: previous ?? window.firstResponder)
        self.dismiss = dismiss
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.windowNumber == self.window?.windowNumber, let key = questionKey(event) else { return event }
            return route(key) ? nil : event
        }
    }

    /// Removes the local route if the owning page goes away with the question still open.
    isolated deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    /// Replaces the exposed card and starts its key loop on Cancel.
    package func present(_ question: NSView, cancel: NSButton, confirm: NSButton?) {
        self.cancel = cancel
        self.confirm = confirm
        if let surface = page as? AppKitFormSurface {
            surface.accessibilityCover = question
        } else {
            page?.setAccessibilityChildren([question])
        }
        window?.makeFirstResponder(cancel)
    }

    /// Routes Escape and native forward/backward Tab inside the question.
    @discardableResult
    package func route(_ key: Key) -> Bool {
        guard let window, let cancel else {
            return false
        }
        switch key {
        case .dismiss:
            dismiss()
            return true
        case .advance:
            let next = (confirm?.isEnabled == true && window.firstResponder === cancel) ? confirm : cancel
            window.makeFirstResponder(next)
            return true
        }
    }

    /// Returns the page's normal accessibility tree and its previous available responder.
    package func end() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let surface = page as? AppKitFormSurface {
            surface.accessibilityCover = nil
        } else {
            page?.setAccessibilityChildren(nil)
        }
        guard let window, let content = window.contentView, let view = previous as? NSView,
              view.isDescendant(of: content), !view.isHiddenOrHasHiddenAncestor
        else {
            window?.makeFirstResponder(nil)
            return
        }
        if let control = view as? NSControl, !control.isEnabled {
            window.selectKeyView(following: control)
        } else {
            window.makeFirstResponder(view)
        }
    }

    /// A field editor belongs to its text control, which survives the short-lived editing session.
    private static func control(of responder: NSResponder?) -> NSResponder? {
        if let editor = responder as? NSTextView, editor.isFieldEditor, let control = editor.delegate as? NSResponder {
            return control
        }
        return responder
    }
}
