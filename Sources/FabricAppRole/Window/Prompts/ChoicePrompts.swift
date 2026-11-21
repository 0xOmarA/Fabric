package import AppKit
internal import FabricComponents
internal import FabricUI

extension SheetPrompts {
    /// A question with its options in a menu under its detail (Room Settings' Permissions and Roles), `selected` chosen
    /// at first, then Cancel and the confirming button; without a window or an option nothing is chosen.
    @discardableResult
    package func chooseOption(
        _ question: Confirmation, options: [String], selected: Int?, on window: NSWindow?, answer: @escaping @MainActor (OptionAnswer) -> Void
    ) -> ShownPrompt {
        guard let window, !options.isEmpty else {
            answer(.cancelled)
            return .gone
        }
        let picker = AppKitPromptPicker(
            options.map { AppKitPromptChoice(title: $0) }, selected: selected, label: question.message, font: FormKit.bodyFont)
        let sheet = PromptSheet(question: Self.words(of: question), control: picker)
        _ = sheet.view
        return begin(sheet, on: window) { response in
            let index = picker.selectedIndex
            guard response == .alertFirstButtonReturn, options.indices.contains(index) else {
                answer(.cancelled)
                return
            }
            answer(.chosen(index))
        }
    }

    /// A question with one text field under its detail, `initial` typed in it and `placeholder` while empty (a room
    /// address); Return confirms. Without a window nothing is asked.
    @discardableResult
    package func askForText(
        _ question: Confirmation, placeholder: String, initial: String, on window: NSWindow?, answer: @escaping @MainActor (ReasonAnswer) -> Void
    ) -> ShownPrompt {
        textPrompt(question, placeholder: placeholder, initial: initial, on: window, validation: nil, answer: answer)
    }

    /// Keeps invalid text and the reason under the field until the user corrects it or cancels.
    @discardableResult
    package func askForText(
        _ question: Confirmation, placeholder: String, initial: String, on window: NSWindow?,
        validating validation: @escaping @MainActor (String) -> String?, answer: @escaping @MainActor (ReasonAnswer) -> Void
    ) -> ShownPrompt {
        textPrompt(question, placeholder: placeholder, initial: initial, on: window, validation: validation, answer: answer)
    }

    /// Presents the same field and footer with or without a validation rule.
    private func textPrompt(
        _ question: Confirmation, placeholder: String, initial: String, on window: NSWindow?,
        validation: (@MainActor (String) -> String?)?, answer: @escaping @MainActor (ReasonAnswer) -> Void
    ) -> ShownPrompt {
        guard let window else {
            answer(.cancelled)
            return .gone
        }
        let field = FormTextBox(placeholder: placeholder)
        field.text = initial
        field.field.setAccessibilityLabel(question.message)
        let sheet = PromptSheet(question: Self.words(of: question), field: field, validation: validation)
        _ = sheet.view
        field.onReturn = { [weak sheet] in
            sheet?.confirmButton?.performClick(nil)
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
