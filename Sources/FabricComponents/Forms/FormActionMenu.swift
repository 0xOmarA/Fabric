package import AppKit
package import SwiftUI

/// The disclosure symbol used by a Settings form pull-down.
nonisolated package enum FormActionMenuMetrics {
    /// The point size of the form's chevron.
    package static let disclosureSize: CGFloat = 11
}

/// The standard form pull-down label keeps its title, disclosure glyph and the native menu path together.
package struct FormActionMenu<Style: ButtonStyle, Actions: View>: View {
    /// What the control says when its menu is closed.
    private let title: String
    /// The form's disclosure glyph.
    private let disclosure: NSImage?
    /// The supplied form button role.
    private let style: Style
    /// The currently available commands.
    private let actions: Actions

    /// Creates the menu and retains the host's styling and actions.
    package init(_ title: String, disclosure: NSImage?, style: Style, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.disclosure = disclosure
        self.style = style
        self.actions = actions()
    }

    /// C69's spacing between the name and its disclosure symbol.
    private static var disclosureGap: CGFloat { 6 }

    /// The native system still controls presentation and menu focus.
    package var body: some View {
        Menu {
            actions
        } label: {
            HStack(spacing: Self.disclosureGap) {
                Text(title)
                if let disclosure {
                    Image(nsImage: disclosure).renderingMode(.template).accessibilityHidden(true)
                }
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(style)
        .fixedSize()
        .accessibilityLabel(title)
    }
}
