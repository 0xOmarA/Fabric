package import AppKit
package import SwiftUI

/// Embeds the passive AppKit recovery key card in Settings or another SwiftUI form.
package struct RecoveryKeyCard: NSViewRepresentable {
    /// The same formatted key that the form already shows.
    private let key: String
    /// The accessible name of the code.
    private let label: String
    /// The form's roles, resolved for the native appearance and the user's contrast setting.
    private let palette: (NSAppearance, Bool) -> (ink: NSColor, fill: NSColor, edge: NSColor)
    /// The Settings host's current contrast.
    @Environment(\.colorSchemeContrast) private var contrast

    /// Shows the formatted key using the appearance roles the form supplies.
    package init(
        key: String, label: String, palette: @escaping (NSAppearance, Bool) -> (ink: NSColor, fill: NSColor, edge: NSColor)
    ) {
        self.key = key
        self.label = label
        self.palette = palette
    }

    /// Builds the same passive card used by the setup page.
    package func makeNSView(context: Context) -> RecoveryKeyCardView {
        RecoveryKeyCardView(key: key, description: label, palette: currentPalette)
    }

    /// Keeps the shown key and palette current if Settings reuses the result slot.
    package func updateNSView(_ view: RecoveryKeyCardView, context: Context) {
        view.show(key: key, palette: currentPalette)
    }

    /// Both hosts wrap the same card to the proposed width.
    package func sizeThatFits(_ proposal: ProposedViewSize, nsView view: RecoveryKeyCardView, context: Context) -> CGSize? {
        let width = proposal.width ?? view.preferredWidth
        return CGSize(width: width, height: view.fittedHeight(forWidth: width))
    }

    /// Adapts SwiftUI's environment to the host's appearance roles.
    private var currentPalette: (NSAppearance) -> (ink: NSColor, fill: NSColor, edge: NSColor) {
        let increased = contrast == .increased
        return { appearance in palette(appearance, increased) }
    }
}
