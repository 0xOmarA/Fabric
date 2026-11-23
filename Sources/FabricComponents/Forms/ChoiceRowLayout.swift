package import SwiftUI

/// The parent checkbox state for a nested choice.
nonisolated package enum ChoiceRowParentState: Sendable, Hashable {
    /// The parent allows changes.
    case on
    /// The parent is off. The dependent choice retains its value.
    case off
}

/// Choice line placement within a form or sheet.
nonisolated package enum ChoiceRowPlacement: CaseIterable, Sendable, Hashable {
    /// A line in a stack that already supplies the gap between choices.
    case inline
    /// A row that supplies the Settings gap below itself.
    case topLevel
    /// A row nested under a parent checkbox.
    case dependent(parent: ChoiceRowParentState)

    /// Both parent states and the two unindented placements.
    package static let allCases: [Self] = [.inline, .topLevel, .dependent(parent: .on), .dependent(parent: .off)]

    /// The nested choice's indent from the parent (C69).
    package var indent: CGFloat {
        switch self {
        case .inline, .topLevel: 0
        case .dependent: ChoiceRowMetrics.dependentIndent
        }
    }

    /// Whether the parent allows changes to the current choice.
    package var allowsChanges: Bool { self != .dependent(parent: .off) }
}

/// Settings choice geometry from C69 and preferences/003, 040 and 045.
nonisolated package enum ChoiceRowMetrics {
    /// The gap after a row when it is responsible for spacing to the next row.
    package static let rowGap: CGFloat = 4
    /// The first-line height, including the text inset on both edges.
    package static let lineHeight: CGFloat = 22
    /// Above and below the 18 pt text used in a choice row.
    package static let lineInset: CGFloat = 2
    /// The indent of a dependent row below its parent.
    package static let dependentIndent: CGFloat = 24
    /// The distance between adjacent one-line Settings choices.
    package static var pitch: CGFloat { lineHeight + rowGap }
}

/// Arranges an existing native mark alongside the choice label and optional help. The caller provides the mark's
/// activation, drawing and accessibility and the label's behavior. A dependent placement disables both together.
package struct ChoiceRowLayout<Mark: View, Label: View, Help: View>: View {
    /// The native mark.
    private let mark: Mark
    /// The label, including its first-line text inset and optional tap region.
    private let label: Label
    /// The help, aligned with the first line and padded underneath.
    private let help: Help?
    /// The mark's edge, as supplied by the control.
    private let markSide: CGFloat
    /// Distance between the mark and the label.
    private let markGap: CGFloat
    /// Top inset for aligning the mark with the first line.
    private let markTop: CGFloat
    /// Spacing and availability of this placement.
    private let placement: ChoiceRowPlacement

    /// A choice using the existing control and text, with optional help.
    package init(
        markSide: CGFloat, markGap: CGFloat, markTop: CGFloat, placement: ChoiceRowPlacement = .inline, help: Help?,
        @ViewBuilder mark: () -> Mark, @ViewBuilder label: () -> Label
    ) {
        self.mark = mark()
        self.label = label()
        self.help = help
        self.markSide = markSide
        self.markGap = markGap
        self.markTop = markTop
        self.placement = placement
    }

    /// The mark stays beside the first line when the label wraps or help is present.
    package var body: some View {
        HStack(alignment: .top, spacing: markGap) {
            mark.frame(width: markSide, height: markSide).padding(.top, markTop)
            VStack(alignment: .leading, spacing: 0) {
                label
                if let help {
                    help.padding(.vertical, ChoiceRowMetrics.lineInset)
                }
            }
        }
        .padding(.leading, placement.indent)
        .disabled(!placement.allowsChanges)
        .padding(.bottom, placement == .inline ? 0 : ChoiceRowMetrics.rowGap)
    }
}


/// Forwards taps on a choice's visible title to the same action as its native mark.
package struct ChoiceRowTitle<Label: View>: View {
    /// The supplied visible title.
    private let label: Label
    /// The native mark's action.
    private let press: () -> Void
    /// Disabled dependent choices do not accept a tap.
    @Environment(\.isEnabled) private var isEnabled

    /// Adds the same target around text in different hosts.
    package init(press: @escaping () -> Void, @ViewBuilder label: () -> Label) {
        self.press = press
        self.label = label()
    }

    /// Keeps the title's full line clickable while the native mark speaks.
    package var body: some View {
        label.padding(.vertical, ChoiceRowMetrics.lineInset)
            .contentShape(Rectangle()).onTapGesture { if isEnabled { press() } }.accessibilityHidden(true)
    }
}
