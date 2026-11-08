/// DESIGN.md 5.5 `ColourAudit` over one render's sidecar, with revision 3's rules:
///
/// - every colour a drawn view resolved maps to a role of 2.6 within ΔE 1 for the render's appearance, or belongs to an
///   image (`colourWithoutRole`);
/// - the red roles (`failure`, `destructive`, `destructiveFill`, `listFailure`) appear only where a view uses one of
///   them on purpose: a failed send's glyph and line, a destructive control, the `otherUsersDevice` shield
///   (`redOutsideFailure`);
/// - `newLine` appears only on the New line, beside its "New" label (principle 5, `newLineOutsideTheNewLine`);
/// - theme roles appear only in the frame (the field, the band, the rail and the list pane, with what they hold), and
///   inside a card only as the tab underline and the jump flash (principle 13, `themeRoleInCard`,
///   `themeRoleOutsideTheFrame`); the Settings window carries none outside its Appearance examples
///   (`settingsCarriesNoThemeColourOutsideExamples`, `themeColourInSettings`);
/// - inside a glass subtree only label roles, 2.9.2's status tints and images (2.9.7 rule 7, `colourOnGlass`);
/// - in dark, the fills of cards, rows, pills, code blocks, dividers, hover fills and notice bands resolve to neutral
///   roles (`noticeSurfacesAreNeutralInDark`, `notNeutralInDark`).
///
/// Revision 2's rule that every light role resolves to a system definition (D34) is retired (5.5): light mode has the
/// theme's roles now.
///
/// The palette is data handed in: FabricUI's `FabricColor` and `FabricTheme` own the values, and the design tests build
/// the palette from them, so this audit never holds a second copy of a token.
package enum ColourAudit {
    /// The text the New line's label draws, which marks the views `newLine` may colour.
    package static let newLineLabel = "New"

    /// The findings of `sidecar` against `palette`, in view order.
    package static func findings(in sidecar: RenderSidecar, palette: ColourRolePalette) -> [DesignFinding] {
        let variant = AppearanceVariant(appearance: sidecar.render.appearance, contrast: sidecar.render.contrast)
        let tree = ViewTree(sidecar.views)
        var findings: [DesignFinding] = []
        for view in sidecar.views where view.visibility == .shown {
            let place = ColourPlace(of: view, in: tree)
            let recorded = view.colours.compactMap(\.role) + view.textRuns.compactMap(\.colourRole)
            for painted in paints(of: view) {
                let problems = judge(painted, recorded: recorded, place: place, view: view, palette: palette, variant: variant, tree: tree)
                findings += problems.map { DesignFinding(audit: .colour, render: sidecar.render, view: view.id, problem: $0) }
            }
        }
        return findings
    }

    /// The colours `view` paints itself: its visible fills and strokes, its text runs' declared inks and its symbols'
    /// tints.
    private static func paints(of view: SidecarView) -> [PaintedColour] {
        let own = view.colours.filter { $0.source == .colour && $0.colour.alpha > 0 }.map {
            PaintedColour(colour: $0.colour, role: $0.role, fill: $0.slot == .background || $0.slot == .fill)
        }
        let inks = view.textRuns.compactMap { run in run.ink.declared.map { PaintedColour(colour: $0, role: run.colourRole, fill: false) } }
        let tints = view.symbols.compactMap { symbol in symbol.colour.map { PaintedColour(colour: $0, role: symbol.colourRole, fill: false) } }
        return own + inks + tints
    }

    /// The problems of one painted colour.
    private static func judge(
        _ painted: PaintedColour, recorded: [String], place: ColourPlace, view: SidecarView, palette: ColourRolePalette, variant: AppearanceVariant,
        tree: ViewTree
    ) -> [AuditProblem] {
        guard let match = palette.match(painted.colour, named: painted.role, in: variant) else {
            return [.colourWithoutRole(colour: painted.colour, nearestRole: nil, deltaE: .infinity)]
        }
        guard match.deltaE <= 1 else {
            return [.colourWithoutRole(colour: painted.colour, nearestRole: match.role.name, deltaE: match.deltaE)]
        }
        let role = match.role
        var problems: [AuditProblem] = []
        if role.traits.contains(.red), !recorded.contains(where: palette.mayBeRed) {
            problems.append(.redOutsideFailure(className: view.className))
        }
        if role.traits.contains(.newLine), !tree.besideText(newLineLabel, view) {
            problems.append(.newLineOutsideTheNewLine(className: view.className))
        }
        if role.traits.contains(.theme) {
            switch place.theme {
            case .frame, .settingsExample:
                break
            case .card where role.traits.contains(.cardMark):
                break
            case .card:
                problems.append(.themeRoleInCard(role: role.name, className: view.className))
            case .settings:
                problems.append(.themeColourInSettings(role: role.name, className: view.className))
            case .elsewhere:
                problems.append(.themeRoleOutsideTheFrame(role: role.name, className: view.className))
            }
        }
        if place.inGlass, role.traits.isDisjoint(with: [.glassLabel, .glassStatus]) {
            problems.append(.colourOnGlass(role: role.name, className: view.className))
        }
        if variant.appearance == .dark, place.inCard, painted.fill, !role.traits.contains(.theme),
            role.traits.isDisjoint(with: [.neutralInDark, .colouredMark])
        {
            problems.append(.notNeutralInDark(role: role.name, className: view.className))
        }
        return problems
    }
}

/// One colour a view paints, with the role it recorded and whether it fills an area (rather than inking text or a line).
private struct PaintedColour {
    /// The colour.
    let colour: SRGBColour
    /// The role name the drawing recorded, when the colour was named.
    let role: String?
    /// Whether it is a fill (a background or a fill slot).
    let fill: Bool
}

/// Where a view sits, as the placement rules read it.
private struct ColourPlace {
    /// Whether the view is a card or inside one (`card`, `card-document`, `conversation-header`).
    let inCard: Bool
    /// Whether the view is glass or inside a glass view or bezel.
    let inGlass: Bool
    /// Where the view sits as principle 13 reads it.
    let theme: ThemePlace

    /// The regions of the frame, where theme roles belong.
    static let frame: Set<DesignRegion> = [.field, .toolbar, .rail, .listPane, .listCapsuleHost]

    /// The place of `view` in `tree`.
    init(of view: SidecarView, in tree: ViewTree) {
        let lineage = [view] + tree.ancestors(of: view)
        let regions = lineage.compactMap(\.region)
        inCard = regions.contains { [.card, .cardDocument, .conversationHeader].contains($0) }
        inGlass = lineage.contains { $0.glass != .notGlass && $0.glass != .container }
        if regions.contains(.settingsExample) {
            theme = .settingsExample
        } else if regions.contains(.settingsWindow) {
            theme = .settings
        } else if inCard {
            theme = .card
        } else if regions.contains(where: Self.frame.contains) {
            theme = .frame
        } else {
            theme = .elsewhere
        }
    }
}

/// Where a view sits for principle 13's theme rule, nearest rule first.
private enum ThemePlace {
    /// In an Appearance example of Settings, which draws the real components: the rule does not apply.
    case settingsExample
    /// In the Settings window outside its examples: no theme role.
    case settings
    /// In a card: only the tab underline and the jump flash.
    case card
    /// In the frame: any theme role.
    case frame
    /// Anywhere else (a sheet, a popover, a view no region holds): no theme role.
    case elsewhere
}

/// The view records by index, for walks up and across the tree.
private struct ViewTree {
    /// The records by `id`.
    let byID: [Int: SidecarView]
    /// The children of each record, by the parent's `id`.
    let children: [Int: [SidecarView]]

    /// The tree of `views`.
    init(_ views: [SidecarView]) {
        byID = Dictionary(views.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        children = Dictionary(grouping: views.filter { $0.parent != nil }, by: { $0.parent ?? -1 })
    }

    /// The ancestors of `view`, nearest first.
    func ancestors(of view: SidecarView) -> [SidecarView] {
        var found: [SidecarView] = []
        var next = view.parent.flatMap { byID[$0] }
        while let ancestor = next, found.count < byID.count {
            found.append(ancestor)
            next = ancestor.parent.flatMap { byID[$0] }
        }
        return found
    }

    /// Whether `view`, one of its siblings or one of its own subviews draws exactly `text`: the New line's rule and its
    /// label are one view or neighbours under one parent.
    func besideText(_ text: String, _ view: SidecarView) -> Bool {
        let siblings = view.parent.flatMap { children[$0] } ?? [view]
        let near = siblings + (children[view.id] ?? [])
        return near.contains { $0.textRuns.contains { $0.text == text } }
    }
}

/// The appearance and contrast a colour role resolves for.
package struct AppearanceVariant: Sendable, Hashable {
    /// Light or dark.
    package let appearance: DesignAppearance
    /// Standard or high contrast.
    package let contrast: DesignContrast

    /// A variant from its parts.
    package init(appearance: DesignAppearance, contrast: DesignContrast) {
        self.appearance = appearance
        self.contrast = contrast
    }
}

/// The colour roles of DESIGN.md 2.6 with their resolved values, as FabricUI's `FabricColor` and the theme resolve them
/// in the four appearances, the [Sys] roles AppKit draws directly, and the monogram hues of 2.6.11.
package struct ColourRolePalette: Sendable, Equatable {
    /// Every role.
    package let roles: [ColourRole]
    /// The role names a view records when it uses red on purpose (`failure`, `destructive`, `destructiveFill`,
    /// `listFailure`, and the names AppKit records for a destructive control).
    package let redAllowedRoles: Set<String>

    /// A palette of `roles`, red allowed under `redAllowedRoles`.
    package init(roles: [ColourRole], redAllowedRoles: Set<String>) {
        self.roles = roles
        self.redAllowedRoles = redAllowedRoles
    }

    /// The role `colour` stands for in `variant`: the role its drawing named when that role resolves to it within ΔE 1,
    /// otherwise the nearest role; `nil` when no role resolves in `variant`.
    package func match(_ colour: SRGBColour, named name: String?, in variant: AppearanceVariant) -> RoleMatch? {
        if let name, let role = roles.first(where: { $0.answers(to: name) }),
            let named = Self.distance(of: colour, to: role, in: variant), named <= 1
        {
            return RoleMatch(role: role, deltaE: named)
        }
        return nearest(to: colour, in: variant)
    }

    /// The role nearest to `colour` in `variant` and its difference, or `nil` when no role resolves in it.
    package func nearest(to colour: SRGBColour, in variant: AppearanceVariant) -> RoleMatch? {
        var best: RoleMatch?
        for role in roles {
            guard let difference = Self.distance(of: colour, to: role, in: variant) else {
                continue
            }
            if best.map({ difference < $0.deltaE }) ?? true {
                best = RoleMatch(role: role, deltaE: difference)
            }
        }
        return best
    }

    /// Whether a view whose colours carry the role name `role` may draw red.
    package func mayBeRed(_ role: String) -> Bool {
        redAllowedRoles.contains(role)
    }

    /// The smallest difference between `colour` and a value of `role` in `variant`, or `nil` when it has none there.
    private static func distance(of colour: SRGBColour, to role: ColourRole, in variant: AppearanceVariant) -> Double? {
        (role.values[variant] ?? []).map { $0.deltaE(to: colour) }.min()
    }
}

/// The role a colour matched and how far it was from it.
package struct RoleMatch: Sendable, Equatable {
    /// The role.
    package let role: ColourRole
    /// CIEDE2000 between the colour and the role's nearest value.
    package let deltaE: Double

    /// A match from its parts.
    package init(role: ColourRole, deltaE: Double) {
        self.role = role
        self.deltaE = deltaE
    }
}

/// One colour role and its resolved values.
package struct ColourRole: Sendable, Equatable {
    /// The role's name in 2.6 (`cardBackground`, `listSelected`, `labelColor`).
    package let name: String
    /// The values it resolves to per appearance: one, or several for a role that spans values (the monogram hues, a
    /// gradient's stops).
    package let values: [AppearanceVariant: [SRGBColour]]
    /// What the placement rules know of the role.
    package let traits: Set<RoleTrait>
    /// The other names a drawing records for the role: AppKit's catalog name of a [Sys] role (`labelColor` for
    /// `label`), which is what a sidecar records for a colour AppKit draws.
    package let aliases: Set<String>

    /// A role from its parts.
    package init(name: String, values: [AppearanceVariant: [SRGBColour]], traits: Set<RoleTrait>, aliases: Set<String> = []) {
        self.name = name
        self.values = values
        self.traits = traits
        self.aliases = aliases
    }

    /// Whether a drawing that recorded `recorded` named this role: its name, an alias, or either in its increased
    /// contrast variant.
    package func answers(to recorded: String) -> Bool {
        let base = recorded.hasSuffix("@increasedContrast") ? String(recorded.dropLast("@increasedContrast".count)) : recorded
        return base == name || aliases.contains(base)
    }
}

/// What `ColourAudit`'s placement rules know of a role (DESIGN.md 2.6, 2.9.7, 5.5).
package enum RoleTrait: String, Sendable, Hashable, CaseIterable {
    /// A theme role [T]: the frame only.
    case theme
    /// One of the two theme marks a card may carry: the tab underline and the jump flash.
    case cardMark
    /// A red role: only where a view uses it on purpose.
    case red
    /// `newLine`: only on the New line.
    case newLine
    /// A label role, which text and glyphs on glass use.
    case glassLabel
    /// One of 2.9.2's status tints on glass (the in-call green, End's red, Send's green and its glyph).
    case glassStatus
    /// A role whose dark value is neutral by 2.6.13's limit.
    case neutralInDark
    /// A coloured mark a card may draw in dark (accent, links, the row tints, own reactions, status, monograms).
    case colouredMark
}
