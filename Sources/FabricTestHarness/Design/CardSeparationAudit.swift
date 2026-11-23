/// DESIGN.md 5.5 `cardsCarryTheirSeparation` over one render's sidecar (2.9.6, R9): card layer shadows draw nothing
/// offscreen (R9's answer), so the check reads the shadow, rim, highlight and edge the card's layers carry from the
/// sidecar instead of its pixels. The cards sit in Slack's container (2.9.6 as revised on 2026-11-08): in light they
/// need nothing, as Slack's sidebar meets its white conversation with no line or shadow; in dark each carries its
/// `cardRim` border, Slack's dark divider and rim; under Increase Contrast a `cardEdge` border in both modes.
///
/// Cards are found by class (C30's `FloatingCardView`) and by the `card` region; the separation lines live in the
/// card's own layers and in its edge overlay view (`CardEdgeOverlay`), whose colours count as the card's. The role
/// values come from the caller (FabricUI's `FabricColor` owns them), so this check holds no copy of a token.
/// The edge-to-edge layout's 1 pt `hairline` between the conversation and the right card is W14.3's shell check.
package enum CardSeparationAudit {
    /// C30's card classes.
    package static let cardClasses: Set<String> = ["FabricUI.FloatingCardView"]
    /// The shell card's overlay, including the module name retained in earlier render sidecars.
    package static let overlayClasses: Set<String> = ["FabricComponents.CardEdgeOverlay", "FabricUI.CardEdgeOverlay"]

    /// The findings of `sidecar` with the separation roles' values in `roles`.
    package static func findings(in sidecar: RenderSidecar, roles: CardSeparationRoles) -> [DesignFinding] {
        let tree = SidecarTree(sidecar)
        return sidecar.views.compactMap { view -> DesignFinding? in
            guard view.visibility == .shown, cardClasses.contains(view.className) || view.region == .card else {
                return nil
            }
            let colours = view.colours + tree.descendants(of: view).filter { overlayClasses.contains($0.className) }.flatMap(\.colours)
            let missing = missingSeparation(in: colours, render: sidecar.render, roles: roles)
            guard !missing.isEmpty else {
                return nil
            }
            return DesignFinding(
                audit: .cardSeparation, render: sidecar.render, view: view.id,
                problem: .cardWithoutSeparation(className: view.className, missing: missing.joined(separator: ", ")))
        }
    }

    /// The roles of 2.9.6 the colours lack for the render's appearance and contrast.
    private static func missingSeparation(in colours: [SidecarColour], render: RenderKey, roles: CardSeparationRoles) -> [String] {
        let variant = AppearanceVariant(appearance: render.appearance, contrast: render.contrast)
        func has(_ slot: ColourSlot, _ value: SRGBColour?) -> Bool {
            guard let value else {
                return false
            }
            return colours.contains { $0.slot == slot && $0.colour.deltaE(to: value) <= 1 && abs($0.colour.alpha - value.alpha) <= 0.02 }
        }
        switch (render.contrast, render.appearance) {
        case (.high, _):
            return has(.border, roles.edge[variant]) ? [] : ["cardEdge"]
        case (.standard, .light):
            return []
        case (.standard, .dark):
            return has(.border, roles.rim[variant]) ? [] : ["cardRim"]
        }
    }
}

/// The values of 2.9.6's separation roles in each appearance, handed in by the caller.
package struct CardSeparationRoles: Sendable, Equatable {
    /// `cardRim`.
    package let rim: [AppearanceVariant: SRGBColour]
    /// `cardHighlight`.
    package let highlight: [AppearanceVariant: SRGBColour]
    /// `cardEdge`.
    package let edge: [AppearanceVariant: SRGBColour]

    /// The roles' values.
    package init(rim: [AppearanceVariant: SRGBColour], highlight: [AppearanceVariant: SRGBColour], edge: [AppearanceVariant: SRGBColour]) {
        self.rim = rim
        self.highlight = highlight
        self.edge = edge
    }
}
