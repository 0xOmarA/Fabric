package import AppKit

/// A named Settings card and the status or action underneath it.
@MainActor
package enum AppKitSettingsCardSection {
    /// The section title's measured text size.
    package static let titleSize: CGFloat = 15
    /// Time a cold section gives its read before revealing progress (DESIGN.md 3.31.4).
    package static let loadingGrace = Duration.milliseconds(150)
    /// Space between the heading, card and its feedback.
    private static let gap: CGFloat = 8

    /// Aligns the heading, card rows and feedback to one column at the available width.
    package static func make(title: NSView, card: NSView, footer: NSView? = nil) -> NSStackView {
        let children = [title, card] + [footer].compactMap(\.self)
        let column = AppKitFormLayout.column(children, spacing: gap)
        for child in children {
            child.translatesAutoresizingMaskIntoConstraints = false
            child.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        return column
    }
}
