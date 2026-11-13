package import AppKit
internal import FabricStrings
internal import FabricUI

extension SheetPrompts {
    /// A question with one field for an optional reason under its detail (Slack's confirm dialog with a field), then
    /// Cancel and the confirming button; a destructive question's button is red and gives up Return. Without a window
    /// nothing is asked; dismissing the prompt takes the sheet down.
    @discardableResult
    package func askWithReason(_ question: Confirmation, on window: NSWindow?, answer: @escaping @MainActor (ReasonAnswer) -> Void) -> ShownPrompt {
        guard let window else {
            answer(.cancelled)
            return .gone
        }
        let field = FormTextBox(placeholder: L10n.moderationReasonPlaceholder())
        field.field.setAccessibilityLabel(L10n.moderationReasonPlaceholder())
        let sheet = PromptSheet(question: Self.words(of: question), field: field)
        _ = sheet.view
        if !question.destructive {
            field.onReturn = { [weak sheet] in
                sheet?.confirmButton?.performClick(nil)
            }
        }
        return begin(sheet, on: window) { response in
            guard response == .alertFirstButtonReturn else {
                answer(.cancelled)
                return
            }
            answer(.confirmed(reason: field.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
    }
}
