package import SwiftUI

/// The measure and spacing of grouped controls within a Settings section (DESIGN.md 3.24.6).
nonisolated package enum LabeledFormGroupMetrics {
    /// The distance after a group title and between its controls.
    package static let titleGap: CGFloat = 4
    /// The distance between groups within the section.
    fileprivate static let groupGap: CGFloat = 20
    /// The inset after the final group.
    fileprivate static let bottomInset: CGFloat = 10
}

/// A title and its related status, actions or other controls.
package struct LabeledFormGroup<Title: View, Content: View>: View {
    /// The group's heading.
    private let title: Title
    /// The available controls, in reading order.
    private let content: Content

    /// Places the supplied controls below their shared heading.
    package init(@ViewBuilder title: () -> Title, @ViewBuilder content: () -> Content) {
        self.title = title()
        self.content = content()
    }

    /// The heading and the controls have the same measured density.
    package var body: some View {
        VStack(alignment: .leading, spacing: LabeledFormGroupMetrics.titleGap) {
            title
            content
        }
    }
}

/// The available groups of a Settings section, fitted at the common form measure.
package struct FormGroupList<Content: View>: View {
    /// The current groups. A missing group consumes no space.
    private let content: Content

    /// Separates the supplied groups without inserting extra rules.
    package init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    /// The widest the content runs.
    @Environment(\.formMeasure) private var formMeasure

    /// Groups align to the same leading edge and keep the section's final inset.
    package var body: some View {
        VStack(alignment: .leading, spacing: LabeledFormGroupMetrics.groupGap) {
            content
        }
        .frame(maxWidth: formMeasure, alignment: .leading)
        .padding(.bottom, LabeledFormGroupMetrics.bottomInset)
    }
}
