/// What a role name in a theme file is (the owner's decision of 2026-11-17; DESIGN.md 2.7.6): a role a theme may set, a
/// role that is Fabric's own by its meaning, which a theme file may not name, or no role at all.
nonisolated package enum ThemeRoleStatus: Sendable, Equatable {
    /// A role a theme may set.
    case settable(ThemeSettableRole)
    /// Fabric's own: a theme that sets it is refused, saying why.
    case fabricsOwn(FabricsOwnColour)
    /// No role has the name.
    case unknown
}

/// Why a role stays Fabric's under any theme: its colour is its meaning, or another part of the system owns it.
nonisolated package enum FabricsOwnColour: Sendable, Hashable {
    /// The reds of what was not delivered, of a refusal and of what cannot be undone.
    case red
    /// The colours of presence.
    case presence
    /// The keyboard's focus rings.
    case focus
    /// The marks of encryption and verification.
    case trust
    /// The colours of a warning.
    case warning
    /// The colours of generated pictures.
    case generatedPicture
    /// The call windows, which are always Fabric's dark (3.25).
    case call
    /// What only Increase Contrast draws: the person asked for Fabric's own contrast.
    case increasedContrast
    /// A colour macOS gives (a [Sys] role, the system accent).
    case system

    /// The sentence a refusal gives.
    package var reason: String {
        switch self {
        case .red: "it is the red that marks what was not delivered and what cannot be undone"
        case .presence: "it is the colour of someone's presence"
        case .focus: "it is the keyboard's focus ring"
        case .trust: "it marks encryption and verification"
        case .warning: "it is the colour of a warning"
        case .generatedPicture: "it is a generated picture's colour"
        case .call: "calls always use Fabric's own colours"
        case .increasedContrast: "it is drawn only under Increase Contrast, which keeps Fabric's own colours"
        case .system: "it is a colour macOS gives"
        }
    }
}

/// A role a theme may set: one of the theme roles of 2.7.1, a surface the frame or the list pane is drawn with, or a
/// content role of 2.6.6 to 2.6.10.
nonisolated package enum ThemeSettableRole: Sendable, Hashable {
    /// A theme role.
    case theme(ThemeColourRole)
    /// A content role.
    case content(ColourRole)
    /// A surface of the frame or the list pane.
    case surface(ThemeSurface)

    /// The role's name in a theme file.
    package var name: String {
        switch self {
        case .theme(let role): role.rawValue
        case .content(let role): role.rawValue
        case .surface(let surface): surface.rawValue
        }
    }

    /// The role as views paint it; a surface is drawn by `FieldPainter`, not named by a view.
    package var paint: PaintRole? {
        switch self {
        case .theme(let role): .theme(role)
        case .content(let role): .fixed(role)
        case .surface: nil
        }
    }
}

/// The frame's and the list pane's colours a theme may give in place of Aubergine's painted field (2.7.3): the field
/// from its top to its bottom, and the list pane as one opaque fill.
nonisolated package enum ThemeSurface: String, CaseIterable, Sendable, Hashable {
    /// The field at its top: the band, the rail and the gutter.
    case field
    /// The field at its bottom; the field is flat in `field` without it.
    case fieldEnd
    /// The list pane, opaque.
    case listPane
}

/// The role names of the theme file (DESIGN.md 2.7.6) and what each is.
nonisolated package enum ThemeRoleCatalog {
    /// What `name` is.
    package static func status(of name: String) -> ThemeRoleStatus {
        if let surface = ThemeSurface(rawValue: name) {
            return .settable(.surface(surface))
        }
        if let role = ThemeColourRole(rawValue: name) {
            return ownColour(of: role).map(ThemeRoleStatus.fabricsOwn) ?? .settable(.theme(role))
        }
        if let role = ColourRole(rawValue: name) {
            return ownColour(of: role).map(ThemeRoleStatus.fabricsOwn) ?? .settable(.content(role))
        }
        return .unknown
    }

    /// Every role a theme may set, by name.
    package static let settable: [ThemeSettableRole] = {
        let surfaces = ThemeSurface.allCases.map(ThemeSettableRole.surface)
        let themes = ThemeColourRole.allCases.filter { ownColour(of: $0) == nil }.map(ThemeSettableRole.theme)
        let contents = ColourRole.allCases.filter { ownColour(of: $0) == nil }.map(ThemeSettableRole.content)
        return (surfaces + themes + contents).sorted { $0.name < $1.name }
    }()

    /// Every role name a theme file may not set, with why.
    package static let fabricsOwn: [(name: String, colour: FabricsOwnColour)] = {
        let themes = ThemeColourRole.allCases.compactMap { role in ownColour(of: role).map { (role.rawValue, $0) } }
        let contents = ColourRole.allCases.compactMap { role in ownColour(of: role).map { (role.rawValue, $0) } }
        return (themes + contents).sorted { $0.0 < $1.0 }
    }()

    /// Why the theme role `role` stays Fabric's, when it does.
    static func ownColour(of role: ThemeColourRole) -> FabricsOwnColour? {
        switch role {
        case .listFailure, .listFailureOnSelected: .red
        case .presenceOnTheme, .presenceOnThemeOnSelected, .listPresence, .listPresenceOnSelected: .presence
        case .listFocusRing: .focus
        case .railTileSelectedEdge, .listSelectedEdge: .increasedContrast
        default: nil
        }
    }

    /// Why the content role `role` stays Fabric's, when it does.
    static func ownColour(of role: ColourRole) -> FabricsOwnColour? {
        switch role {
        case .destructive, .destructiveFill, .destructiveButton, .failure, .inputError, .inputErrorEdge: return .red
        case .presenceOnline, .presenceAway: return .presence
        case .focusRing, .composerFocusRing, .composerFocusHalo, .prefsNavFocusRing, .prefsNavFocusHalo: return .focus
        case .securityMark, .notEncryptedBadge, .notEncryptedBadgeEdge: return .trust
        case .warningGlyph, .bannerWarningFill, .bannerWarningGlyph: return .warning
        case .monogramText: return .generatedPicture
        default: break
        }
        if role.rawValue.hasPrefix("call") || role.rawValue.hasPrefix("ring") {
            return .call
        }
        if role.isSystemRole || role.definition.values.contains(where: Self.followsTheSystem) {
            return .system
        }
        return nil
    }

    /// Whether a value is the system's own or follows the system accent.
    private static func followsTheSystem(_ value: ColourValue?) -> Bool {
        switch value {
        case .some(.system), .some(.accent): true
        case .some(.role(let other)): other.isSystemRole
        case .some(.srgb), .none: false
        }
    }
}
