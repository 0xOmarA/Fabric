package import AppKit
internal import FabricComponents

/// The color treatment chosen by the window's destination, independent of row density and workspace theme.
nonisolated package enum SidebarPalette: Sendable, Equatable {
    /// Home, including its temporary people filter, and the account-colored surfaces around it.
    case workspace
    /// The neutral Direct Messages pane.
    case directMessages(contrast: ContrastSetting)

    /// Offscreen and window draws use the same contrast only for the scoped pane.
    package func appearance(_ native: NSAppearance, contrast: ContrastSetting = .standard) -> DesignAppearance {
        DesignAppearance(native, contrast: self.contrast(over: contrast))
    }

    /// The Direct Messages palette follows the window contrast even on a reused mark.
    package func contrast(over workspaceContrast: ContrastSetting) -> ContrastSetting {
        switch self {
        case .workspace: workspaceContrast
        case .directMessages(let directContrast): directContrast
        }
    }

    /// The tone of the pane this palette paints, for the system controls on it: the workspace's wash, or the Direct
    /// Messages surface, which is light in light mode and dark in dark mode.
    package func paneTone(in appearance: DesignAppearance) -> PaneTone {
        switch self {
        case .workspace: .listPane(in: appearance)
        case .directMessages: appearance.isDark ? .dark : .light
        }
    }

    /// Resolves a mark role while leaving non-list roles with their own design tokens.
    package func color(_ role: PaintRole, in appearance: DesignAppearance) -> NSColor {
        if case .theme(let role) = role { return color(role, in: appearance) }
        return FabricColor.resolved(role, in: appearance).color
    }

    /// Resolves the same sidebar role for the pane, headers, rows and marks in the chosen destination.
    package func color(_ role: ThemeColourRole, in appearance: DesignAppearance) -> NSColor {
        guard case .directMessages = self, let ink = Self.directMessagesInk(role) else {
            return FabricColor.resolved(role, in: appearance).color
        }
        return DirectMessagesPalette.color(ink, dark: appearance.isDark, increasedContrast: appearance.isHighContrast)
    }

    /// The same sidebar role as a colour resolved at draw time, in whatever appearance draws it, for words and glyphs
    /// that stay on screen across an appearance change: the theme's own dynamic colour on the workspace, the Direct
    /// Messages ink, named apart per role and contrast as `FabricColor.color(_:contrast:)` names its own, otherwise.
    package func drawTimeColor(_ role: ThemeColourRole, contrast: ContrastSetting) -> NSColor {
        guard case .directMessages(let own) = self, Self.directMessagesInk(role) != nil else {
            return FabricColor.color(.theme(role), contrast: contrast)
        }
        let palette = self
        let name = "directMessages." + role.rawValue + (own == .increased ? "@increasedContrast" : "")
        return NSColor(name: NSColor.Name(name)) { native in
            palette.color(role, in: palette.appearance(native, contrast: contrast))
        }
    }

    /// Adapts existing row and control roles so their painters remain shared with Home.
    private static func directMessagesInk(_ role: ThemeColourRole) -> DirectMessagesInk? {
        switch role {
        case .listText: .text
        case .listTextUnread: .unread
        case .listMeta: .metadata
        case .listHover: .hover
        case .listSelected: .selected
        case .listSelectedText: .selectedInk
        case .listSelectedInactive: .inactiveSelection
        case .listSelectedInactiveText: .inactiveSelectionInk
        case .listSelectedEdge, .listRule, .listTileEdge: .separator
        case .listFocusRing, .listDropTarget: .focus
        case .listTile, .listSkeleton: .tile
        case .listWashOpaque: .surface
        case .listCountPill, .listMentionPill: .selected
        case .listCountText, .listMentionText, .listFailureOnSelected: .selectedInk
        case .listPresence: .presence
        case .listPresenceOnSelected: .selectedPresence
        case .listFailure: .failure
        default: nil
        }
    }
}
