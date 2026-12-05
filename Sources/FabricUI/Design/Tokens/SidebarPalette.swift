package import AppKit
internal import FabricComponents

/// The color treatment chosen by the window's destination, independent of row density and workspace theme.
nonisolated package enum SidebarPalette: Sendable, Equatable {
    /// Home, including its temporary people filter, and the account-colored surfaces around it.
    case workspace
    /// The Direct Messages pane: neutral in light mode, the workspace's own sidebar in dark mode, as Slack's dark DMs
    /// list paints the sidebar's colours.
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

    /// The palette that paints in `appearance`: the Direct Messages pane draws the workspace's sidebar in dark mode, as
    /// Slack's dark DMs list does, and its own neutral surface in light mode.
    package func painting(in appearance: DesignAppearance) -> SidebarPalette {
        if case .directMessages = self, appearance.isDark {
            return .workspace
        }
        return self
    }

    /// The tone of the pane this palette paints, for the system controls on it: the workspace's wash, or the light
    /// Direct Messages surface.
    package func paneTone(in appearance: DesignAppearance) -> PaneTone {
        switch painting(in: appearance) {
        case .workspace: .listPane(in: appearance)
        case .directMessages: .light
        }
    }

    /// Resolves a mark role while leaving non-list roles with their own design tokens.
    package func color(_ role: PaintRole, in appearance: DesignAppearance) -> NSColor {
        if case .theme(let role) = role { return color(role, in: appearance) }
        return FabricColor.resolved(role, in: appearance).color
    }

    /// Resolves the same sidebar role for the pane, headers, rows and marks in the chosen destination.
    package func color(_ role: ThemeColourRole, in appearance: DesignAppearance) -> NSColor {
        if case .directMessages = self, appearance.isDark, !appearance.isHighContrast, let ink = Self.darkDirectMessagesInk(role) {
            return ink
        }
        guard case .directMessages = painting(in: appearance), let ink = Self.directMessagesInk(role) else {
            return FabricColor.resolved(role, in: appearance).color
        }
        return DirectMessagesPalette.color(ink, dark: appearance.isDark, increasedContrast: appearance.isHighContrast)
    }

    /// The same sidebar role as a colour resolved at draw time, in whatever appearance draws it, for words and glyphs
    /// that stay on screen across an appearance change: the theme's own dynamic colour on the workspace, otherwise the
    /// Direct Messages palette's (its ink in light mode, the theme's in dark), named apart per role and contrast as
    /// `FabricColor.color(_:contrast:)` names its own.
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

    /// Slack's dark DMs page draws its secondary words, its off switch and its row rules in translucent inks over the
    /// sidebar's wash; nil for a role that keeps the workspace's colour.
    private static func darkDirectMessagesInk(_ role: ThemeColourRole) -> NSColor? {
        switch role {
        case .listMeta, .listText: NSColor(srgbRed: 227 / 255, green: 206 / 255, blue: 235 / 255, alpha: 0.8)
        case .listRule: NSColor(srgbRed: 239 / 255, green: 225 / 255, blue: 245 / 255, alpha: 0.22)
        default: nil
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
        case .listSelectedEdge, .listRule, .listTileEdge, .listFieldEdge: .separator
        case .listField: .field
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
