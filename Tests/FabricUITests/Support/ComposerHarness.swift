import AppKit
import FabricRichText
import FabricUI

/// A composer text view wired to a recording controller and an undo manager of its own, driven the way the text
/// system drives it: `insertText`, `setMarkedText` and `doCommand(by:)` of `NSTextInputClient`.
///
/// Undo groups follow the simulated events with no run-loop pass: `EventUndoManager` opens an event's group at its
/// first registration, as the app's manager does, and `endEvent()` closes it where the app's run loop would. No pass of
/// the main run loop runs, so no other test's main-actor job ever runs inside this test.
@MainActor
final class ComposerHarness {
    /// The view under test.
    let view: ComposerTextView
    /// What the view asked of its controller.
    let actions = RecordingComposerActions()
    /// The view's undo manager.
    let undo = EventUndoManager()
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

    /// Ends the current event as the application's run loop does after each key: closes the undo group the event's
    /// first registration opened, so the next event's edits form a step of their own.
    func endEvent() {
        undo.endEvent()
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

    /// Backspace, as the text system sends it.
    func pressBackspace() {
        view.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        endEvent()
    }

    /// The composer's text.
    var text: String {
        view.string
    }
}

/// An undo manager that groups by simulated event without a run loop.
///
/// The app's manager groups by event: the first registration of an event opens a top-level group and the run loop
/// closes it when the event ends, so an event that registers nothing adds no undo step and an explicit group begun
/// while none is open is a step of its own. This manager does the same with `groupsByEvent` off: every registration
/// entry point opens the event's group when no group is open, `endEvent()` closes it, and Undo or Redo closes an
/// event's group still open first, as the app's manager does when the menu item runs.
@MainActor
final class EventUndoManager: UndoManager {
    /// Whether the open top-level group is the current event's, opened by a registration.
    private var eventGroupOpen = false

    /// A manager that never groups through the run loop.
    override init() {
        super.init()
        groupsByEvent = false
    }

    /// Opens the event's group, then registers.
    override func registerUndo(withTarget target: Any, selector: Selector, object anObject: Any?) {
        openEventGroupIfNeeded()
        super.registerUndo(withTarget: target, selector: selector, object: anObject)
    }

    /// Opens the event's group, then registers.
    override func __registerUndoWithTarget(_ target: Any, handler undoHandler: @escaping @MainActor (Any) -> Void) {
        openEventGroupIfNeeded()
        super.__registerUndoWithTarget(target, handler: undoHandler)
    }

    /// Opens the event's group, then prepares the invocation.
    override func prepare(withInvocationTarget target: Any) -> Any {
        openEventGroupIfNeeded()
        return super.prepare(withInvocationTarget: target)
    }

    /// Closes an event's group still open, then undoes the last step.
    override func undo() {
        endEvent()
        super.undo()
    }

    /// Closes an event's group still open, then redoes the last undone step.
    override func redo() {
        endEvent()
        super.redo()
    }

    /// Closes the current event's group; an event that registered nothing has none.
    func endEvent() {
        guard eventGroupOpen else {
            return
        }
        eventGroupOpen = false
        endUndoGrouping()
    }

    /// Opens a top-level group for the current event when no group is open, as the first registration of an event
    /// does in the app.
    private func openEventGroupIfNeeded() {
        guard groupingLevel == 0, !isUndoing, !isRedoing else {
            return
        }
        beginUndoGrouping()
        eventGroupOpen = true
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
    func composer(_ view: ComposerTextView, needsParsing html: String, spacing: PastedLineSpacing) {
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
