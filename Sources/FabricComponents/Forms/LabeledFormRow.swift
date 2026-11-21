package import SwiftUI

/// The measured placements of Settings values, select controls, and their help (DESIGN.md C69).
nonisolated package enum LabeledFormRowStyle: Sendable {
    /// A selection control below a row or section label, with optional help.
    case select
    /// A read-only value immediately below its label.
    case value

    /// The space from the label to its content.
    fileprivate var labelGap: CGFloat {
        switch self {
        case .select: 6
        case .value: 2
        }
    }

    /// The space from the content to optional help.
    fileprivate static let helpGap: CGFloat = 4
    /// The distance after the final line.
    fileprivate static let bottomInset: CGFloat = 10
}

/// A Settings row in reading order. The label is absent when the enclosing section names the control. The caller
/// supplies that name to the control and controls whether the body value can be selected or changed.
package struct LabeledFormRow<Label: View, Content: View, Help: View>: View {
    /// The measured distances for this role.
    private let style: LabeledFormRowStyle
    /// The visible label supplied by the row.
    private let label: Label?
    /// The control or read-only content.
    private let content: Content
    /// The optional line after the control.
    private let help: Help?

    /// A row with the supplied label and help, which can each be absent.
    package init(style: LabeledFormRowStyle, label: Label?, help: Help?, @ViewBuilder content: () -> Content) {
        self.style = style
        self.label = label
        self.content = content()
        self.help = help
    }

    /// The control always precedes help, with spacing only between present slots.
    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let label {
                label
            }
            content.padding(.top, label == nil ? 0 : style.labelGap)
            if let help {
                help.padding(.top, LabeledFormRowStyle.helpGap)
            }
        }
        .padding(.bottom, LabeledFormRowStyle.bottomInset)
    }
}
