package import SwiftUI

/// The measured placements of Settings and sheet form rows (DESIGN.md C69 and 3.24.2).
nonisolated package enum LabeledFormRowStyle: Equatable, Sendable {
    /// A selection control below a row or section label, with optional help.
    case select
    /// A read-only value immediately below its label.
    case value
    /// An editable Settings row with room for a confirmation, validation and help.
    case field
    /// A labeled control in a sheet whose body supplies the distance to the next row.
    case sheetField

    /// The space from the label to its content.
    fileprivate var labelGap: CGFloat {
        switch self {
        case .select, .field, .sheetField: 6
        case .value: 2
        }
    }

    /// Space above an inline confirmation that follows an edited field.
    fileprivate static let confirmationGap: CGFloat = 6
    /// Space above validation and help, measured from the previous visible slot.
    fileprivate static let noteGap: CGFloat = 4
    /// Settings leaves room below the final line, except under a select, as Slack's; a sheet spaces rows in its body.
    fileprivate var bottomInset: CGFloat { self == .sheetField || self == .select ? 0 : 10 }
}

/// A Settings row in reading order. The label is absent when the enclosing section names the control. The caller
/// supplies that name to the control and controls whether the body value can be selected or changed.
package struct LabeledFormRow<Label: View, Content: View, Confirmation: View, Validation: View, Help: View>: View {
    /// The measured distances for this role.
    private let style: LabeledFormRowStyle
    /// The visible label supplied by the row.
    private let label: Label?
    /// The control or read-only content.
    private let content: Content
    /// The optional confirmation immediately after the control.
    private let confirmation: Confirmation?
    /// The optional validation message before help.
    private let validation: Validation?
    /// The optional line after the control.
    private let help: Help?

    /// A row with the supplied purposes in reading order. Absent slots take no space.
    package init(
        style: LabeledFormRowStyle, label: Label?, confirmation: Confirmation?, validation: Validation?, help: Help?,
        @ViewBuilder content: () -> Content
    ) {
        self.style = style
        self.label = label
        self.content = content()
        self.confirmation = confirmation
        self.validation = validation
        self.help = help
    }

    /// Measures and lays out the visible slots in their reading order.
    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let label {
                label
            }
            content.padding(.top, label == nil ? 0 : style.labelGap)
            if let confirmation {
                confirmation.padding(.top, LabeledFormRowStyle.confirmationGap)
            }
            if let validation {
                validation.padding(.top, LabeledFormRowStyle.noteGap)
            }
            if let help {
                help.padding(.top, LabeledFormRowStyle.noteGap)
            }
        }
        .padding(.bottom, style.bottomInset)
    }
}

/// Rows with no inline confirmation or validation use only the label, content and help.
extension LabeledFormRow where Confirmation == EmptyView, Validation == EmptyView {
    /// A row with the supplied label and help, which can each be absent.
    package init(style: LabeledFormRowStyle, label: Label?, help: Help?, @ViewBuilder content: () -> Content) {
        self.init(style: style, label: label, confirmation: nil, validation: nil, help: help, content: content)
    }
}
