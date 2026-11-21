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
        let sheet = PromptSheet(question: Self.words(of: question), control: picker, width: question.chooserWidth)
        _ = sheet.view
        if case .edit(let alternate) = question.optionBehavior {
            sheet.confirmButton?.isEnabled = picker.selectedIndex != selected
            picker.onSelection = { [weak sheet] index in
                if index == alternate {
                    sheet?.onEnd(.alertFirstButtonReturn)
                } else {
                    sheet?.confirmButton?.isEnabled = index != selected
                }
            }
        }
        return begin(sheet, on: window) { response in
            let index = picker.selectedIndex
            guard response == .alertFirstButtonReturn, options.indices.contains(index) else {
                answer(.cancelled)
                return
            }
            answer(.chosen(index))
        }
    }

    /// Shows the room's member picker and advances only a member selected from its results.
    @discardableResult
    package func chooseRoleMember(
        _ question: Confirmation, picker: RoomRoleMemberPicker, on window: NSWindow?, answer: @escaping @MainActor (PersonSuggestion?) -> Void
    ) -> ShownPrompt {
        guard let window else {
            answer(nil)
            return .gone
        }
        let sheet = PromptSheet(question: Self.words(of: question), control: picker.view, focus: picker.field.tokens.input)
        _ = sheet.view
        sheet.confirmButton?.isEnabled = false
        picker.onChange = { [weak sheet] in sheet?.confirmButton?.isEnabled = $0 }
        picker.onNext = { [weak sheet] in sheet?.confirmButton?.performClick(nil) }
        picker.open()
        return begin(sheet, on: window) { response in
            picker.close()
            answer(response == .alertFirstButtonReturn ? picker.member : nil)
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
        let stepper = question.stepperRange.map { range in
            AppKitNumberStepper(label: question.message, range: range, value: field.text) { [weak field] value in
                field?.text = value
                field?.field.currentEditor()?.string = value
                field?.onChange?(value)
            }
        }
        let sheet = PromptSheet(question: Self.words(of: question), field: field, accessory: stepper, validation: validation)
        _ = sheet.view
        if let stepper {
            let refresh = field.onChange
            field.onChange = { [weak stepper] value in
                stepper?.update(from: value)
                refresh?(value)
            }
        }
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
