package import AppKit

/// Whether the list pane reads as dark or light in an appearance: C32's tone rule. System controls on the pane (the
/// Unreads switch, C36's buttons, C38's list-state buttons) set their own `appearance` to the one whose text matches
/// the pane's tone, so a system push button never draws dark titles on the dark pane. With [D43] the pane is dark in
/// both modes, so they take Dark Aqua in light as well; the pane's own views never take a forced appearance, so list
/// roles keep resolving with the window's appearance.
///
/// ```swift
/// button.appearance = PaneTone.listPane(in: appearance).controlAppearance(contrast: appearance)
/// ```
nonisolated package enum PaneTone: Sendable, Hashable {
    /// The pane is dark: its controls take Dark Aqua.
    case dark
    /// The pane is light: its controls take Aqua.
    case light

    /// The tone of the list pane in `appearance`, read from the theme's opaque wash (2.6), so a theme whose pane is
    /// light in one mode gives Aqua there without a code change.
    package static func listPane(in appearance: DesignAppearance, theme: FabricTheme = .current) -> PaneTone {
        FabricColor.resolved(.listWashOpaque, in: appearance, theme: theme).relativeLuminance < 0.5 ? .dark : .light
    }

    /// The design appearance a control on the pane resolves in: the tone's mode at the contrast of `appearance`.
    package func controlDesignAppearance(contrast appearance: DesignAppearance) -> DesignAppearance {
        switch self {
        case .dark: appearance.isHighContrast ? .highContrastDark : .dark
        case .light: appearance.isHighContrast ? .highContrastLight : .light
        }
    }

    /// The AppKit appearance a control on the pane takes.
    package func controlAppearance(contrast appearance: DesignAppearance) -> NSAppearance {
        controlDesignAppearance(contrast: appearance).appearance
    }
}
