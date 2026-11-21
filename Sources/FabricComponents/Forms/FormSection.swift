package import SwiftUI

/// The measure, header gaps and section breaks shared by Settings forms (DESIGN.md C69 and 3.24).
nonisolated package enum FormSectionMetrics {
    /// Maximum width of a Settings column.
    package static let measure: CGFloat = 496
    /// From the section heading to its optional description.
    fileprivate static let descriptionGap: CGFloat = 4
    /// From the heading or description to the first row.
    fileprivate static let rowGap: CGFloat = 12
    /// Space before and after a divider, or between undivided groups.
    package static let breakGap: CGFloat = 24
    /// The divider's stroke height.
    fileprivate static let ruleHeight: CGFloat = 1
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
                .padding(.top, FormSectionMetrics.rowGap)
            }
            .frame(maxWidth: FormSectionMetrics.measure, alignment: .leading)
            .accessibilityElement(children: .contain)
        }
    }
}

/// A Settings section break, with a hairline between sections or just a gap within one section.
package struct FormSectionBreak: View {
    /// A hairline in its current appearance, or no stroke between groups.
    private let ink: Color?

    /// Creates a divider when `ink` is supplied and a group gap otherwise.
    package init(ink: Color? = nil) {
        self.ink = ink
    }

    /// Reserves the measured room for the break.
    @ViewBuilder package var body: some View {
        if let ink {
            Rectangle().fill(ink).frame(height: FormSectionMetrics.ruleHeight)
                .padding(.vertical, FormSectionMetrics.breakGap).frame(maxWidth: FormSectionMetrics.measure)
        } else {
            Color.clear.frame(width: 0, height: FormSectionMetrics.breakGap).accessibilityHidden(true)
        }
    }
}
