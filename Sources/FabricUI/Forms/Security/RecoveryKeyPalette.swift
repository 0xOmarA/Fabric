internal import AppKit

/// Maps the app's semantic roles to the recovery key card in setup and Settings.
enum RecoveryKeyPalette {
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
}
