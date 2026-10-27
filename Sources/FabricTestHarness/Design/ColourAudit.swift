/// DESIGN.md 5.5 `ColourAudit` over one render's sidecar: every colour a drawn view resolved maps to a role of
/// DESIGN.md 2.6 within ΔE 1 for the render's appearance, unless it belongs to an image; in light renders every role
/// used resolves to a system definition (D34, OWNER-RULES 4); and `systemRed` appears only as `failure` and on
/// destructive buttons (principle 5, rubric G7).
///
/// The palette is data handed in: W14.1's `FabricColor` owns the values, and its tests feed them here, so this audit
/// never holds a second copy of a token.
package enum ColourAudit {
    /// The findings of `sidecar` against `palette`, in view order.
    package static func findings(in sidecar: RenderSidecar, palette: ColourRolePalette) -> [DesignFinding] {
        let variant = AppearanceVariant(appearance: sidecar.render.appearance, contrast: sidecar.render.contrast)
        var findings: [DesignFinding] = []
        var reportedLight: Set<String> = []
        for view in sidecar.views where view.visibility == .shown {
            let colours = view.colours.filter { $0.source == .colour && $0.colour.alpha > 0 }.map(\.colour) + view.textRuns.compactMap(\.ink.declared)
            let roles = view.colours.compactMap(\.role) + view.textRuns.compactMap(\.colourRole)
            for colour in colours {
                guard let nearest = palette.nearest(to: colour, in: variant) else {
                    findings.append(
                        DesignFinding(
                            audit: .colour, render: sidecar.render, view: view.id,
                            problem: .colourWithoutRole(colour: colour, nearestRole: nil, deltaE: .infinity)))
                    continue
                }
                if nearest.deltaE > 1 {
                    findings.append(
                        DesignFinding(
                            audit: .colour, render: sidecar.render, view: view.id,
                            problem: .colourWithoutRole(colour: colour, nearestRole: nearest.role.name, deltaE: nearest.deltaE)))
                    continue
                }
                if nearest.role.usage == .red, !roles.contains(where: palette.mayBeRed) {
                    findings.append(DesignFinding(audit: .colour, render: sidecar.render, view: view.id, problem: .redOutsideFailure(className: view.className)))
                }
                if sidecar.render.appearance == .light, nearest.role.light == .fabricOwn, reportedLight.insert(nearest.role.name).inserted {
                    findings.append(DesignFinding(audit: .colour, render: sidecar.render, view: view.id, problem: .lightRoleNotSystem(role: nearest.role.name)))
                }
            }
        }
        return findings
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

/// The colour roles of DESIGN.md 2.6 with their resolved values, as W14.1's `FabricColor` resolves them in the four
/// appearances, plus the system colours drawn directly (`labelColor`, `separatorColor`).
package struct ColourRolePalette: Sendable, Equatable {
    /// Every role.
    package let roles: [ColourRole]
    /// The names of the roles and recorded role names under which red is allowed (`failure`, destructive buttons).
    package let redAllowedRoles: Set<String>

    /// A palette of `roles`, red allowed under `redAllowedRoles`.
    package init(roles: [ColourRole], redAllowedRoles: Set<String>) {
        self.roles = roles
        self.redAllowedRoles = redAllowedRoles
    }

    /// The role nearest to `colour` in `variant` and its difference, or `nil` when no role resolves in it.
    package func nearest(to colour: SRGBColour, in variant: AppearanceVariant) -> RoleMatch? {
        var best: RoleMatch?
        for role in roles {
            for value in role.values[variant] ?? [] {
                let difference = value.deltaE(to: colour)
                if best.map({ difference < $0.deltaE }) ?? true {
                    best = RoleMatch(role: role, deltaE: difference)
                }
            }
        }
        return best
    }

    /// Whether a view whose colours carry the role name `role` may draw red.
    package func mayBeRed(_ role: String) -> Bool {
        redAllowedRoles.contains(role)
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
    /// The role's name (`bubbleReceived`, `labelColor`).
    package let name: String
    /// The values it resolves to per appearance: one, or several for a role that spans values (a gradient's stops,
    /// a translucent colour over its usual backdrops).
    package let values: [AppearanceVariant: [SRGBColour]]
    /// What its light value is.
    package let light: LightDefinition
    /// Whether the role is red, which only failure and destructive buttons may use.
    package let usage: RoleUsage

    /// A role from its parts.
    package init(name: String, values: [AppearanceVariant: [SRGBColour]], light: LightDefinition, usage: RoleUsage) {
        self.name = name
        self.values = values
        self.light = light
        self.usage = usage
    }
}

/// Where a role's light-mode value comes from (D34: the light column holds only system definitions).
package enum LightDefinition: Sendable, Equatable {
    /// An AppKit colour or a listed ChatKit value.
    case system
    /// A value Fabric made up, which light mode must never use.
    case fabricOwn
}

/// What a role is for, as far as the colour audit's red rule cares.
package enum RoleUsage: Sendable, Equatable {
    /// `systemRed`: failure and destructive buttons only.
    case red
    /// Any other role.
    case general
}
