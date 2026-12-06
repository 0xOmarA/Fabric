package import SwiftUI

/// The measure, header gaps and section breaks shared by Settings forms (DESIGN.md C69 and 3.24).
nonisolated package enum FormSectionMetrics {
    /// Maximum width of a Settings column.
    package static let measure: CGFloat = 496
    /// From the section heading to its optional description.
    package static let descriptionGap: CGFloat = 4
    /// Space between a trailing form switch and the text it controls in AppKit and SwiftUI.
    package static let switchGap: CGFloat = 12
    /// Space between a switch title and its explanation.
    package static let switchHelpGap: CGFloat = 3
    /// From the heading or description to the first row.
    package static let rowGap: CGFloat = 12
    /// Space before and after a divider, or between undivided groups.
    package static let breakGap: CGFloat = 24
    /// The divider's stroke height.
    static let ruleHeight: CGFloat = 1
}

extension EnvironmentValues {
    /// The widest a form's sections run; Settings raises it to its own measure.
    @Entry package var formMeasure: CGFloat = FormSectionMetrics.measure
    /// From a section's heading or description to its first row; Settings uses Slack's legend margin.
    @Entry package var formHeadingGap: CGFloat = FormSectionMetrics.rowGap
    /// The space on each side of a section rule; Settings uses Slack's.
    @Entry package var formBreakGap: CGFloat = FormSectionMetrics.breakGap
}

/// A form section places its description and rows below its heading. A section without rows takes no space and
/// adds no accessibility group. The caller provides the heading and description in its text roles.
package struct FormSection<Heading: View, Description: View, Content: View>: View {
    /// Whether the section has any available rows.
    private let hasRows: Bool
    /// The heading visible above the rows.
    private let heading: Heading
    /// The optional description below the heading.
    private let description: Description?
    /// The available rows, in reading order.
    private let content: Content
    /// The widest the section runs.
    @Environment(\.formMeasure) private var measure
    /// The space above the first row.
    @Environment(\.formHeadingGap) private var headingGap

    /// Creates a section, including its rows only when there are choices or information to show.
    package init(
        hasRows: Bool, description: Description?, @ViewBuilder heading: () -> Heading, @ViewBuilder content: () -> Content
    ) {
        self.hasRows = hasRows
        self.description = description
        self.heading = heading()
        self.content = content()
    }

    /// Wraps all rows together before adding the single gap under the heading.
    package var body: some View {
        if hasRows {
            VStack(alignment: .leading, spacing: 0) {
                heading
                if let description {
                    description.padding(.top, FormSectionMetrics.descriptionGap)
                }
                VStack(alignment: .leading, spacing: 0) {
                    content
                }
                .padding(.top, headingGap)
            }
            .frame(maxWidth: measure, alignment: .leading)
            .accessibilityElement(children: .contain)
        }
    }
}

/// A Settings section break, with a hairline between sections or just a gap within one section.
package struct FormSectionBreak: View {
    /// A hairline in its current appearance, or no stroke between groups.
    private let ink: Color?
    /// The widest the rule runs.
    @Environment(\.formMeasure) private var measure
    /// The space on each side of the rule.
    @Environment(\.formBreakGap) private var gap

    /// Creates a divider when `ink` is supplied and a group gap otherwise.
    package init(ink: Color? = nil) {
        self.ink = ink
    }

    /// Reserves the measured room for the break.
    @ViewBuilder package var body: some View {
        if let ink {
            Rectangle().fill(ink).frame(height: FormSectionMetrics.ruleHeight)
                .padding(.vertical, gap).frame(maxWidth: measure)
        } else {
            Color.clear.frame(width: 0, height: gap).accessibilityHidden(true)
        }
    }
}

/// A column whose visible sections always have the same measured break between them.
package struct FormSectionStack<Sections: View>: View {
    /// The section rule's appearance-aware ink.
    private let ink: Color
    /// The visible sections, in reading order.
    private let sections: Sections

    /// Supplies whole sections. A conditional section can omit itself before the column adds its breaks.
    package init(ink: Color, @ViewBuilder sections: () -> Sections) {
        self.ink = ink
        self.sections = sections()
    }

    /// Inserts the shared break between sections with no gap at either end.
    package var body: some View {
        Group(subviews: sections) { parts in
            VStack(alignment: .leading, spacing: 0) {
                let first = parts.first?.id
                ForEach(parts) { section in
                    if section.id != first { FormSectionBreak(ink: ink) }
                    section.environment(\.formSectionLeads, section.id == first)
                }
            }
        }
    }
}

/// Whether a section is the first of its stack, which a pane may title larger.
extension EnvironmentValues {
    /// True for the first section of a `FormSectionStack`.
    @Entry package var formSectionLeads = false
}

/// The vertical rhythm of a form body's fields, status, or supporting copy.
nonisolated package enum FormSectionBodyStyle {
    /// Related controls whose own rows already include their insets.
    case adjoiningControls
    /// A field with nearby directions and validation.
    case fieldNotes
    /// Separate fields in a sheet's body.
    case sheetFields
    /// A confirmation or result above the form it belongs to.
    case status
    /// A field followed by its confirmation actions.
    case confirmation
    /// Settings help and its optional refusal.
    case settingsNotes
    /// Separate Settings status and action groups within a pane.
    case settingsGroups
    /// A Settings group title and its status line.
    case settingsGroupBody

    /// The distance between groups in the encryption section.
    package static let settingsGroupGap: CGFloat = 20

    /// The gap between visible children.
    fileprivate var spacing: CGFloat {
        switch self {
        case .adjoiningControls: 0
        case .fieldNotes: 8
        case .sheetFields: FormSectionMetrics.rowGap
        case .status, .confirmation: 6
        case .settingsNotes: 10
        case .settingsGroups: Self.settingsGroupGap
        case .settingsGroupBody: 4
        }
    }

    /// The separation from the next row in the surrounding form.
    fileprivate var bottom: CGFloat {
        switch self {
        case .status: 12
        case .settingsNotes, .settingsGroups: 10
        case .adjoiningControls, .fieldNotes, .sheetFields, .confirmation, .settingsGroupBody: 0
        }
    }
}

/// Places related form controls and notes in their reading order.
package struct FormSectionBody<Content: View>: View {
    /// The design placement inside the form.
    private let style: FormSectionBodyStyle
    /// The rows in their reading order.
    private let content: Content

    /// A non-drawing marker used to locate the form's presentation host.
    private let attachment: AnyView?
    /// Whether the body sits in a sheet's body, whose own gaps replace the one it leaves under itself in a pane.
    @Environment(\.isInSheetBody) private var inSheetBody

    /// Uses the spacing for the supplied form placement and mounts any presentation marker behind it.
    package init(_ style: FormSectionBodyStyle, attachment: AnyView? = nil, @ViewBuilder content: () -> Content) {
        self.style = style
        self.attachment = attachment
        self.content = content()
    }

    /// Visibility of the child rows drives the height of the group.
    package var body: some View {
        VStack(alignment: .leading, spacing: style.spacing) {
            content
        }
        // In a sheet the sheet's gaps separate the rows and its padding ends it: a body's own gap under itself would
        // add to them (N28M-27: 12 pt of it under the recovery key sheet's last row).
        .padding(.bottom, inSheetBody ? 0 : style.bottom)
        .background { attachment }
    }

    /// The gap before actions that confirm entered data.
    package static var actionTop: CGFloat { 4 }

    /// The inset after a field confirmation's actions.
    package static var confirmationBottom: CGFloat { 10 }
}
