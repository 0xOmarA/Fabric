internal import AppKit
internal import FabricComponents
internal import SwiftUI

/// Shares the first-run grouped key card with Settings, without owning an action or receiving the confirmation.
struct RecoveryKeyCard: NSViewRepresentable {
    /// The same formatted key that the host already shows.
    let key: String
    /// The accessible name of the code.
    let label: String
    /// The Settings host's current contrast.
    @Environment(\.colorSchemeContrast) private var contrast

    /// Builds the same passive card used by the setup page.
    func makeNSView(context: Context) -> RecoveryKeyCardView {
        RecoveryKeyCardView(key: key, description: label, palette: currentPalette)
    }

    /// Keeps the shown key and palette current if Settings reuses the result slot.
    func updateNSView(_ view: RecoveryKeyCardView, context: Context) {
        view.show(key: key, palette: currentPalette)
    }

    /// Both hosts measure the card from the space the wrapped text actually needs.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: RecoveryKeyCardView, context: Context) -> CGSize? {
        let width = proposal.width ?? view.preferredWidth
        return CGSize(width: width, height: view.fittedHeight(forWidth: width))
    }

    /// Resolves the three roles shared by the recovery key surfaces.
    static func palette(
        in native: NSAppearance, contrast: ContrastSetting
    ) -> (ink: NSColor, fill: NSColor, edge: NSColor) {
        let appearance = DesignAppearance(native, contrast: contrast)
        return (
            FabricColor.resolved(.nameText, in: appearance).color,
            FabricColor.resolved(.codeBlockFill, in: appearance).color,
            FabricColor.resolved(.codeBlockEdge, in: appearance).color
        )
    }

    /// Adapts SwiftUI's environment to the shared semantic roles.
    private var currentPalette: (NSAppearance) -> (ink: NSColor, fill: NSColor, edge: NSColor) {
        let setting: ContrastSetting = contrast == .increased ? .increased : .standard
        return { appearance in Self.palette(in: appearance, contrast: setting) }
    }
}
