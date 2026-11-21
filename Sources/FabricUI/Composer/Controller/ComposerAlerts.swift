package import AppKit
internal import FabricRichText
internal import FabricStrings

/// The composer's questions as sheets on its window (ES 1.8.6 rules 7 and 10): whether to send an unknown command as
/// text, whether to send long pasted text as a file, and a link's address.
///
/// While a sheet shows, the window's focus coordinator holds `.transient(.composerPrompt)`, and the composer gets
/// focus back when it closes. Off screen (`SurfacePresentation.offscreen`) no sheet begins: the recorder keeps the
/// alert until the test answers it, and the answer takes the same path as the user's click.
///
/// ```swift
/// let alerts = ComposerAlerts(window: window, focus: focus, presentation: .onScreen)
/// composer.prompts = alerts
/// ```
package final class ComposerAlerts: ComposerPrompting {
    /// The window the sheets attach to.
    private weak var window: NSWindow?
    /// The window's focus coordinator.
    private weak var focus: FocusCoordinator?
    /// Whether sheets begin on the window or are recorded.
    private let presentation: SurfacePresentation

    /// Sheets on `window`, with focus kept by `focus`, shown as `presentation` says.
    package init(window: NSWindow, focus: FocusCoordinator, presentation: SurfacePresentation) {
        self.window = window
        self.focus = focus
        self.presentation = presentation
    }

    /// "/name isn't a command. Send it as text?"
    package func composerAsksToSendUnknownCommand(_ name: String, answer: @escaping @MainActor (PromptAnswer) -> Void) {
        present(Self.unknownCommandAlert(name)) { response in
            answer(response == .alertFirstButtonReturn ? .confirmed : .cancelled)
        }
    }

    /// "This text is too long to paste. Send it as a file?"
    package func composerAsksToSendAsFile(byteCount: Int, answer: @escaping @MainActor (PromptAnswer) -> Void) {
        present(Self.sendAsFileAlert()) { response in
            answer(response == .alertFirstButtonReturn ? .confirmed : .cancelled)
        }
    }

    /// The address of a link showing `text`; an address without an allowlisted scheme counts as cancelled.
    package func composerAsksForLink(text: String, answer: @escaping @MainActor (LinkAnswer) -> Void) {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = "https://"
        let alert = Self.linkAlert(field: field)
        present(alert) { response in
            guard response == .alertFirstButtonReturn, let url = try? LinkURL(field.stringValue) else {
                answer(.cancelled)
                return
            }
            answer(.link(url, text: text))
        }
    }

    /// The unknown-command question.
    package static func unknownCommandAlert(_ name: String, bindings: ShortcutBindings = .shared) -> NSAlert {
        alert(title: L10n.composerUnknownCommandTitle(command: name), confirm: L10n.composerSendAsText(),
              command: ComposerShortcuts.sendUnknownCommand, bindings: bindings)
    }

    /// The send-as-file question.
    package static func sendAsFileAlert() -> NSAlert {
        alert(title: L10n.composerSendAsFileTitle(), confirm: L10n.composerSendAsFile(), command: ComposerShortcuts.sendLongPaste)
    }

    /// The link question with `field` for the address.
    package static func linkAlert(field: NSTextField) -> NSAlert {
        let alert = alert(title: L10n.composerLinkTitle(), confirm: L10n.composerLinkApply(), command: ComposerShortcuts.applyLink)
        alert.accessoryView = field
        return alert
    }

    /// An alert with a confirming and a cancelling button.
    private static func alert(title: String, confirm: String, command: ShortcutCommand, bindings: ShortcutBindings = .shared) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        let confirmButton = alert.addButton(withTitle: confirm)
        let cancelButton = alert.addButton(withTitle: L10n.composerCancel())
        assign(command, to: confirmButton, bindings: bindings)
        assign(ComposerShortcuts.cancelPrompt, to: cancelButton, bindings: bindings)
        return alert
    }

    /// Follows the assignment while the button lives and restores AppKit's default when it is cleared.
    private static func assign(_ command: ShortcutCommand, to button: NSButton, bindings: ShortcutBindings) {
        let defaultKey = button.keyEquivalent
        let defaultModifiers = button.keyEquivalentModifierMask
        let update: @MainActor () -> Void = { [weak button, weak bindings] in
            guard let button, let bindings else { return }
            let key = bindings.keys(for: command).first
            button.keyEquivalent = key?.key ?? defaultKey
            button.keyEquivalentModifierMask = key?.modifiers.mask ?? defaultModifiers
        }
        update()
        bindings.observe(button, update: update)
    }

    /// Shows `alert` as a sheet, holding focus for it, and hands its response to `completion`.
    private func present(_ alert: NSAlert, completion: @escaping @MainActor (NSApplication.ModalResponse) -> Void) {
        guard let window else {
            completion(.alertSecondButtonReturn)
            return
        }
        focus?.register(alert.window.contentView ?? NSView(), as: .transient(.composerPrompt), in: alert.window)
        focus?.push(.transient(.composerPrompt))
        let ended: @MainActor (NSApplication.ModalResponse) -> Void = { [weak self] response in
            self?.focus?.returnToPrevious()
            self?.focus?.unregister(.transient(.composerPrompt))
            completion(response)
        }
        switch presentation {
        case .onScreen:
            SheetWindow.begin(alert, on: window, ended: ended)
        case .offscreen(let recorder):
            recorder.recordSheet(.composerPrompt, alert: alert, completion: ended)
        }
    }
}
