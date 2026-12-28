package import AppKit
package import FabricMedia
package import FabricRichText

/// What the composer's text view asks of its controller: the actions keys trigger and the state keys depend on.
///
/// The text view owns the text rules (marked text, shortcuts, pills, paste); everything that reaches beyond the
/// text (sending, the autocomplete popup, focus, attachments, asynchronous parsing) goes through this protocol, so
/// the view is testable with a recording double and the controller is the only object holding the model.
package protocol ComposerTextViewActions: AnyObject {
    /// Whether the autocomplete popup shows (its keys then go to it).
    var popupVisibility: PopupVisibility { get }
    /// Whether the composer replies to or edits a message (Escape then cancels it).
    var replyState: ReplyState { get }

    /// Return (or its swapped chord) asked to send.
    func composerShouldSend(_ view: ComposerTextView)
    /// Up in an empty composer asked to edit the last own message.
    func composerShouldEditLastMessage(_ view: ComposerTextView)
    /// Escape asked to cancel the reply or edit.
    func composerShouldCancelReplyOrEdit(_ view: ComposerTextView)
    /// Escape with nothing to cancel asked to give focus back.
    func composerShouldReturnFocus(_ view: ComposerTextView)
    /// Tab or Shift-Tab outside a code block asked to move focus along the key-view loop (I18N-03).
    func composer(_ view: ComposerTextView, moveFocus direction: FocusDirection)
    /// A key for the autocomplete popup.
    func composer(_ view: ComposerTextView, popupCommand command: AutocompleteCommand)
    /// Committed text changed, by the text system or by an edit the composer made for the user (a paste, an accepted
    /// suggestion, a Format menu action), once per change and never while text is marked: autocomplete, typing and
    /// drafts react here. `setDocument` and `clear`, which the controller calls itself, are not reported.
    func composerDidCommitChange(_ view: ComposerTextView)
    /// Files or images were pasted; `changeCount` identifies the pasteboard contents so a repeated paste of the same
    /// contents adds nothing.
    func composer(_ view: ComposerTextView, didPasteAttachments attachments: [ComposerAttachment], changeCount: Int)
    /// Plain text above 64 KiB was pasted: offer to send it as a file instead of inserting it (DESKTOP-07).
    func composer(_ view: ComposerTextView, offersToSendAsFile text: String)
    /// HTML was pasted; the controller parses it off the main actor and inserts the result with `insert(_:)`.
    func composer(_ view: ComposerTextView, needsParsing html: String, spacing: PastedLineSpacing)
    /// The Format menu asked for a link on `range`.
    func composer(_ view: ComposerTextView, requestsLinkFor range: NSRange)
}

/// A file or image pasted into the composer, shown as a chip until sent.
nonisolated package enum ComposerAttachment: Sendable, Hashable {
    /// A file on disk, including the revision the person chose.
    case selected(SelectedFile)
    package static func file(_ url: URL) -> Self { .selected(SelectedFile(url)) }
    /// Display-only reminder from a sealed draft. The person must explicitly choose a file again.
    case missing(String)
    /// The file at this path changed after selection. Keep just its name for reattachment.
    case changed(String)
    /// Image data from the pasteboard with its type identifier.
    case image(Data, typeIdentifier: String)

    package var needsFile: Bool { reminder != nil }

    /// A replaced selection needs a new choice. Keep the other attachments in
    /// order, without comparing pasted image bytes when every file is current.
    package static func markingChanges(in items: [Self]) -> [Self]? {
        var checked = items
        var changed = false
        for (index, item) in items.enumerated() {
            guard case .selected(let file) = item, !file.isCurrent else { continue }
            checked[index] = .changed(file.url.lastPathComponent)
            changed = true
        }
        return changed ? checked : nil
    }

    var reminder: String? {
        switch self {
        case .missing(let name), .changed(let name): name
        case .image, .selected: nil
        }
    }
}

/// The paste threshold and caps of ES 1.8.6.
nonisolated package enum ComposerLimits {
    /// Plain text larger than this many UTF-8 bytes opens "Send as file?" instead of being inserted.
    package static let pasteAsFileThreshold = 64 * 1024
    /// A draft larger than this many bytes of HTML is not saved.
    package static let draftCap = 256 * 1024
}

/// Shortcut settings of a composer that never reads them from anywhere else.
extension ShortcutSettings {
    /// The settings when the user turned "Format as you type" off.
    package static let off = ShortcutSettings(formatAsYouType: .disabled, headings: .disabled)
}
