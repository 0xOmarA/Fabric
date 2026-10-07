import AppKit
import FabricRichText
import FabricUI

/// A composer text view wired to a recording controller and an undo manager of its own, driven the way the text
/// system drives it: `insertText`, `setMarkedText` and `doCommand(by:)` of `NSTextInputClient`.
@MainActor
final class ComposerHarness {
    /// The view under test.
    let view: ComposerTextView
    /// What the view asked of its controller.
    let actions = RecordingComposerActions()
    /// The view's undo manager.
    let undo = UndoManager()
    /// Hands the undo manager to the view.
    private let undoSource: UndoSource

    /// A composer with the standard settings.
    init(settings: ShortcutSettings = .standard) {
        view = ComposerTextView(typography: .standard)
        undoSource = UndoSource(undo: undo)
        view.delegate = undoSource
        view.actions = actions
        view.shortcutSettings = settings
    }

    /// Types `text` one character at a time, each its own event; a newline is Option-Return, which inserts a newline
    /// without sending.
    func type(_ text: String) {
        for character in text {
            if character == "\n" {
                view.doCommand(by: #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)))
            } else {
                commit(String(character))
            }
            endEvent()
        }
    }

    /// Ends the current event as the application's run loop does after each key: one pass of the main run loop,
    /// whose observer closes the undo group the event opened (undo groups follow events).
    func endEvent() {
        _ = RunLoop.main.run(mode: .default, before: .distantPast)
    }

    /// A committed insertion at the selection.
    func commit(_ text: String, replacing range: NSRange = NSRange(location: NSNotFound, length: 0)) {
        view.insertText(text, replacementRange: range)
    }

    /// Marked text from an input method, with the caret at its end.
    func mark(_ text: String, replacing range: NSRange = NSRange(location: NSNotFound, length: 0)) {
        view.setMarkedText(text, selectedRange: NSRange(location: (text as NSString).length, length: 0), replacementRange: range)
    }

    /// Return, as the text system sends it.
    func pressReturn() {
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    }

    /// The composer's text.
    var text: String {
        view.string
    }
}

/// The text view's delegate in tests: it only supplies the undo manager.
@MainActor
private final class UndoSource: NSObject, NSTextViewDelegate {
    /// The manager.
    let undo: UndoManager

    /// A source of `undo`.
    init(undo: UndoManager) {
        self.undo = undo
    }

    /// The composer's undo manager.
    func undoManager(for view: NSTextView) -> UndoManager? {
        undo
    }
}

/// Records every request the composer view makes.
@MainActor
final class RecordingComposerActions: ComposerTextViewActions {
    /// What the popup shows.
    var popupVisibility = PopupVisibility.hidden
    /// Whether a reply or edit is active.
    var replyState = ReplyState.none
    /// Sends asked for, with the text at that moment.
    private(set) var sends: [String] = []
    /// Committed changes heard.
    private(set) var commits = 0
    /// Popup commands.
    private(set) var popupCommands: [AutocompleteCommand] = []
    /// Attachment pastes with their change counts.
    private(set) var attachmentPastes: [AttachmentPaste] = []
    /// Texts offered as files.
    private(set) var offeredFiles: [String] = []
    /// HTML handed over for parsing.
    private(set) var htmlToParse: [String] = []
    /// Other requests by name.
    private(set) var requests: [String] = []

    /// Records a send with the text it would send.
    func composerShouldSend(_ view: ComposerTextView) {
        sends.append(view.string)
    }

    /// Records the request.
    func composerShouldEditLastMessage(_ view: ComposerTextView) {
        requests.append("editLast")
    }

    /// Records the request.
    func composerShouldCancelReplyOrEdit(_ view: ComposerTextView) {
        requests.append("cancel")
    }

    /// Records the request.
    func composerShouldReturnFocus(_ view: ComposerTextView) {
        requests.append("returnFocus")
    }

    /// Records the request.
    func composer(_ view: ComposerTextView, moveFocus direction: FocusDirection) {
        requests.append(direction == .forward ? "focusForward" : "focusBackward")
    }

    /// Records the command.
    func composer(_ view: ComposerTextView, popupCommand command: AutocompleteCommand) {
        popupCommands.append(command)
    }

    /// Counts the change.
    func composerDidCommitChange(_ view: ComposerTextView) {
        commits += 1
    }

    /// Records the paste.
    func composer(_ view: ComposerTextView, didPasteAttachments attachments: [ComposerAttachment], changeCount: Int) {
        attachmentPastes.append(AttachmentPaste(attachments: attachments, changeCount: changeCount))
    }

    /// Records the offer.
    func composer(_ view: ComposerTextView, offersToSendAsFile text: String) {
        offeredFiles.append(text)
    }

    /// Records the HTML.
    func composer(_ view: ComposerTextView, needsParsing html: String) {
        htmlToParse.append(html)
    }

    /// Records the request.
    func composer(_ view: ComposerTextView, requestsLinkFor range: NSRange) {
        requests.append("link")
    }
}

/// One recorded attachment paste.
struct AttachmentPaste: Equatable {
    /// What was pasted.
    let attachments: [ComposerAttachment]
    /// The pasteboard's change count.
    let changeCount: Int
}
