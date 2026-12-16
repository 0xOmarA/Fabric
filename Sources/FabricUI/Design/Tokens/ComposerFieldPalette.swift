package import AppKit
package import FabricComponents

/// Resolves the themed field palette in the current drawing appearance.
package enum ComposerFieldPalette {
    /// The editor draws mention text and its translucent capsule in the system accent.
    nonisolated static var mentionInk: NSColor { SystemColour.controlAccent.color }
    /// Tint behind a mention, derived from the same accent as the text.
    nonisolated static var mentionFill: NSColor { mentionInk.withAlphaComponent(0.15) }

    /// The glass field for a conversation or thread reply.
    package static func conversation() -> ComposerFieldChrome {
        ComposerFieldChrome(
            body: { FabricColor.color(.composerBody) },
            outline: { focus in
                switch focus {
                case .resting: FabricColor.color(.composerEdge)
                case .editing: FabricColor.color(.composerEdgeFocused)
                case .keyboard: FabricColor.color(.composerFocusRing)
                }
            },
            halo: { FabricColor.color(.composerFocusHalo) })
    }

    /// The solid outline for the editor inside a message row.
    package static func inlineOutline(_ focus: ComposerFieldFocus) -> NSColor {
        FabricColor.color(focus == .resting ? .composerEditEdge : .composerEdgeFocused)
    }
}
