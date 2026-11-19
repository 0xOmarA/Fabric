package import AppKit
internal import FabricRichText
internal import FabricStrings
package import FabricPresentation
package import FabricUI

/// What Open Link…'s sheet answered.
package enum OpenLinkAnswer: Equatable {
    /// The person opened this link.
    case open(PastedLink)
    /// Cancel, Escape or the close ×.
    case cancelled
}

extension SheetPrompts {
    /// File › Open Link…'s sheet: one field that takes a pasted link and says at once what it reads as ("This is a link
    /// to a message.", to a conversation, to a person) or that it is not one Fabric opens, then Cancel and Open. Open
    /// is offered only while the text reads as a link; Return in the field opens it. The field reads only what the
    /// person typed or pasted into it: the sheet never reads the pasteboard itself.
    @discardableResult
    package func askForLinkToOpen(on window: NSWindow?, answer: @escaping @MainActor (OpenLinkAnswer) -> Void) -> ShownPrompt {
        guard let window else {
            answer(.cancelled)
            return .gone
        }
        let (sheet, field) = Self.linkSheet()
        return begin(sheet, on: window) { response in
            guard response == .alertFirstButtonReturn, let link = PastedLink(field.field.stringValue) else {
                answer(.cancelled)
                return
            }
            answer(.open(link))
        }
    }

    /// Open Link…'s sheet and its field: the line under the title follows what is typed or pasted, and Open is offered
    /// only while the text reads as a link.
    package static func linkSheet() -> (PromptSheet, FormTextBox) {
        let field = FormTextBox(placeholder: "https://matrix.to/#/…")
        field.field.setAccessibilityLabel(L10n.openLinkTitle())
        let sheet = PromptSheet(
            question: PromptQuestion(title: L10n.openLinkTitle(), detail: L10n.openLinkDetail(), confirm: L10n.openLinkConfirm(), cancel: AppCopy.cancel, reach: .onlyHere),
            field: field)
        _ = sheet.view
        sheet.confirmButton?.isEnabled = false
        field.onChange = { [weak sheet] text in
            let reading = Self.reading(of: text)
            sheet?.showDetail(reading.line)
            sheet?.confirmButton?.isEnabled = reading.link != nil
        }
        field.onReturn = { [weak sheet] in
            guard sheet?.confirmButton?.isEnabled == true else {
                return
            }
            sheet?.confirmButton?.performClick(nil)
        }
        return (sheet, field)
    }

    /// What the sheet says for `text`, and the link it reads as: the sentence before anything is typed, the kind of a
    /// link, or that the text is not a link Fabric opens (a text longer than any link is refused so before it is read).
    package static func reading(of text: String) -> (line: String, link: PastedLink?) {
        guard !PastedLink.isTooLong(text) else {
            return (L10n.openLinkUnreadable(), nil)
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return (L10n.openLinkDetail(), nil)
        }
        guard let link = PastedLink(text) else {
            return (L10n.openLinkUnreadable(), nil)
        }
        switch link {
        case .message: return (L10n.openLinkReadsMessage(), link)
        case .conversation: return (L10n.openLinkReadsConversation(), link)
        case .person: return (L10n.openLinkReadsPerson(), link)
        }
    }
}
