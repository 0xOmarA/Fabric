/// Shortens the four-value rows below.
private typealias Four = AppearanceValues<ThemeColour?>

nonisolated extension FabricTheme {
    /// The one theme that ships: Slack's dark aubergine frame and list pane in light (variant B, [D43]) and its
    /// near-black plum in dark, with neutral cards in both.
    package static let aubergine = FabricTheme(
        name: "Aubergine",
        field: ThemeField(
            base: AppearanceValues(
                ThemeGradient(angle: 100, stops: [
                    ThemeGradientStop(colour: ThemeColour(0x4A154B), location: 0),
                    ThemeGradientStop(colour: ThemeColour(0x3F0E40), location: 0.7),
                    ThemeGradientStop(colour: ThemeColour(0x3A0C3B), location: 1),
                ]),
                ThemeGradient(angle: 180, stops: [
                    ThemeGradientStop(colour: ThemeColour(0x28062A), location: 0),
                    ThemeGradientStop(colour: ThemeColour(0x260528), location: 1),
                ]),
                ThemeGradient(angle: 100, stops: [
                    ThemeGradientStop(colour: ThemeColour(0x3F0E40), location: 0),
                    ThemeGradientStop(colour: ThemeColour(0x3A0C3B), location: 1),
                ]),
                ThemeGradient(angle: 100, stops: [
                    ThemeGradientStop(colour: ThemeColour(0x3A0E3F), location: 0),
                    ThemeGradientStop(colour: ThemeColour(0x2C0830), location: 0.6),
                    ThemeGradientStop(colour: ThemeColour(0x250427), location: 1),
                ])),
            lifts: AppearanceValues(
                [],
                [
                    ThemeLift(
                        centreX: 1440, centreY: 900, radiusX: 700, radiusY: 420, colour: ThemeColour(0x3A0E3E),
                        stops: [ThemeAlphaStop(alpha: 0.85, location: 0), ThemeAlphaStop(alpha: 0, location: 0.8)]),
                    ThemeLift(
                        centreX: 330, centreY: -40, radiusX: 800, radiusY: 760, colour: ThemeColour(0x431249),
                        stops: [
                            ThemeAlphaStop(alpha: 1, location: 0), ThemeAlphaStop(alpha: 0.7, location: 0.4),
                            ThemeAlphaStop(alpha: 0.33, location: 0.7), ThemeAlphaStop(alpha: 0, location: 0.95),
                        ]),
                ],
                [], []),
            veil: ThemeVeil(brightness: 0.9, saturation: 0.85)),
        colours: ThemeColours(
            railGlyph: Four(ThemeColour(0xFFFFFF), ThemeColour(0xFBEFFF), ThemeColour(0xFFFFFF), ThemeColour(0xFFFFFF)),
            railLabel: Four(ThemeColour(0xFFFFFF), ThemeColour(0xFBEFFF, alpha: 0.9), ThemeColour(0xFFFFFF), ThemeColour(0xFFFFFF)),
            railTileSelected: Four(.white(0.24), .white(0.22), .white(0.32), .white(0.26)),
            railTileSelectedEdge: Four(nil, nil, ThemeColour(0xFFFFFF), ThemeColour(0xFFFFFF)),
            bandSearchFill: Four(ThemeColour(0x6A416B), ThemeColour(0x704F74), ThemeColour(0x7A527B), ThemeColour(0x7D5C82)),
            railTileHover: Four(.white(0.14), .white(0.12), .white(0.2), .white(0.18)),
            railCreateFill: Four(.white(0.22), .white(0.2), .white(0.28), .white(0.26)),
            railHairline: Four(.white(0.26), .white(0.16), .white(0.5), .white(0.4)),
            railBadge: Four(ThemeColour(0xF9EDFF), ThemeColour(0xCC9ED6), ThemeColour(0xF9EDFF), ThemeColour(0xCC9ED6)),
            railBadgeText: Four(ThemeColour(0x3B0537), ThemeColour(0x300338), ThemeColour(0x3B0537), ThemeColour(0x300338)),
            railDot: Four(ThemeColour(0xFFFFFF), ThemeColour(0xFBEFFF), ThemeColour(0xFFFFFF), ThemeColour(0xFBEFFF)),
            railRing: Four(ThemeColour(0xFFFFFF), ThemeColour(0xEDE3F0), ThemeColour(0xFFFFFF), ThemeColour(0xEDE3F0)),
            accountTile: Four(ThemeColour(0xABACAE), ThemeColour(0xABACAE), ThemeColour(0xD1D2D3), ThemeColour(0xD1D2D3)),
            accountTileText: Four(ThemeColour(0x1D1C1D), ThemeColour(0x1D1C1D), ThemeColour(0x000000), ThemeColour(0x000000)),
            railSkeleton: Four(.white(0.16), .white(0.1), .white(0.24), .white(0.16)),
            presenceOnTheme: Four(ThemeColour(0x3DBB83), ThemeColour(0x3DAA7C), ThemeColour(0x5FD39F), ThemeColour(0x5FD39F)),
            presenceOnThemeOnSelected: Four(ThemeColour(0x0A6E42), ThemeColour(0x3DBB83), ThemeColour(0x075A36), ThemeColour(0x5FD39F)),
            listWashOpaque: Four(ThemeColour(0x552557), ThemeColour(0x201024), ThemeColour(0x552557), ThemeColour(0x201024)),
            listTextUnread: Four(ThemeColour(0xFFFFFF), ThemeColour(0xF8F8F8), ThemeColour(0xFFFFFF), ThemeColour(0xFFFFFF)),
            listText: Four(ThemeColour(0xF7E0F9), ThemeColour(0xC1ADC8), ThemeColour(0xFAEBFB), ThemeColour(0xD3C6D8)),
            listMeta: Four(ThemeColour(0xE6C0EB), ThemeColour(0xB8A8BC), ThemeColour(0xF4DAF6), ThemeColour(0xCFC2D4)),
            listHover: Four(.white(0.06), ThemeColour(0xEFE1F5, alpha: 0.08), .white(0.09), .white(0.08)),
            listSelected: Four(ThemeColour(0xFAEDFF), ThemeColour(0x7D3986), ThemeColour(0xFFFFFF), ThemeColour(0x7D3986)),
            listSelectedText: Four(ThemeColour(0x2A0F2D), ThemeColour(0xEFE1F5), ThemeColour(0x2A0F2D), ThemeColour(0xFFFFFF)),
            listSelectedInactive: Four(.white(0.16), ThemeColour(0x7D3986), .white(0.16), ThemeColour(0x7D3986)),
            listSelectedInactiveText: Four(ThemeColour(0xFFFFFF), ThemeColour(0xEFE1F5), ThemeColour(0xFFFFFF), ThemeColour(0xFFFFFF)),
            listSelectedEdge: Four(nil, nil, ThemeColour(0x2A0F2D), .white(0.9)),
            listFocusRing: Four(ThemeColour(0xFFFFFF), ThemeColour(0xFBEFFF), ThemeColour(0xFFFFFF), ThemeColour(0xFFFFFF)),
            listCountPill: Four(ThemeColour(0xE9BCFA), ThemeColour(0xCDA1DB), ThemeColour(0xF0CCFC), ThemeColour(0xDDB8E8)),
            listCountText: Four(ThemeColour(0x3B0D48), ThemeColour(0x2E0E38), ThemeColour(0x3B0D48), ThemeColour(0x2E0E38)),
            listTile: Four(.white(0.14), .white(0.08), .white(0.14), .white(0.08)),
            listTileEdge: Four(.white(0.18), ThemeColour(0x80648C, alpha: 0.25), .white(0.3), ThemeColour(0x80648C, alpha: 0.5)),
            listField: Four(ThemeColour(0xF9EDFF, alpha: 0.11), ThemeColour(0x101214, alpha: 0.6), ThemeColour(0xF9EDFF, alpha: 0.16), ThemeColour(0x101214, alpha: 0.8)),
            listFieldEdge: Four(ThemeColour(0xF9EDFF, alpha: 0.22), ThemeColour(0xEFE1F5, alpha: 0.22), .white(0.5), ThemeColour(0xEFE1F5, alpha: 0.5)),
            listRule: Four(.white(0.13), .white(0.18), .white(0.3), .white(0.36)),
            listDropTarget: Four(.white(0.08), .white(0.08), .white(0.12), .white(0.12)),
            listSkeleton: Four(.white(0.08), .white(0.08), .white(0.12), .white(0.12)),
            listMentionPill: Four(ThemeColour(0xFBE7A6), ThemeColour(0xF2B634, alpha: 0.22), ThemeColour(0xF5D46B), ThemeColour(0xF2B634, alpha: 0.28)),
            listMentionText: Four(ThemeColour(0x5A4300), ThemeColour(0xF2C94C), ThemeColour(0x3D2D00), ThemeColour(0xFFE6A6)),
            listPresence: Four(ThemeColour(0x3DBB83), ThemeColour(0x3DAA7C), ThemeColour(0x5FD39F), ThemeColour(0x5FD39F)),
            listPresenceOnSelected: Four(ThemeColour(0x0A6E42), ThemeColour(0xEFE1F5), ThemeColour(0x075A36), ThemeColour(0xFFFFFF)),
            listPresenceOnSelectedInactive: Four(ThemeColour(0x3DBB83), ThemeColour(0xEFE1F5), ThemeColour(0x5FD39F), ThemeColour(0xFFFFFF)),
            listFailure: Four(ThemeColour(0xFF6961), ThemeColour(0xFF6961), ThemeColour(0xFF8A80), ThemeColour(0xFF8A80)),
            listFailureOnSelected: Four(ThemeColour(0xBE1E2B), ThemeColour(0xEFE1F5), ThemeColour(0xA3121F), ThemeColour(0xFFFFFF)),
            tabUnderline: Four(ThemeColour(0x83388B), ThemeColour(0xEDBBF7), ThemeColour(0x611F69), ThemeColour(0xF7DDFB)),
            jumpFlashTint: Four(ThemeColour(0xF6ECF9), .white(0.06), ThemeColour(0xEEDCF3), .white(0.09)),
            jumpFlashBar: Four(ThemeColour(0x8C3D98), ThemeColour(0x8A8D91), ThemeColour(0x6E2079), ThemeColour(0xB0B3B7))
        ),
        listWash: AppearanceValues(
            .stops([
                ThemeWashStop(colour: ThemeColour(0x5A315D, alpha: 0.84), location: 0),
                ThemeWashStop(colour: ThemeColour(0x542457, alpha: 0.86), location: 0.5),
                ThemeWashStop(colour: ThemeColour(0x4C164D, alpha: 0.88), location: 1),
            ]),
            .stops([
                ThemeWashStop(colour: ThemeColour(0x1E1122, alpha: 0.86), location: 0),
                ThemeWashStop(colour: ThemeColour(0x1C0F20, alpha: 0.87), location: 0.5),
                ThemeWashStop(colour: ThemeColour(0x180D1C, alpha: 0.89), location: 1),
            ]),
            .opaque(ThemeColour(0x552557)),
            .stops([
                ThemeWashStop(colour: ThemeColour(0x1E1122, alpha: 0.92), location: 0),
                ThemeWashStop(colour: ThemeColour(0x1C0F20, alpha: 0.92), location: 0.5),
                ThemeWashStop(colour: ThemeColour(0x180D1C, alpha: 0.92), location: 1),
            ])),
        listMuted: AppearanceValues(0.72, 0.75, 0.80, 0.80),
        driftLimits: ThemeDriftLimits(
            regions: [
                ThemeDriftLimit(mode: .dark, region: .field, hueLower: 312, hueUpper: 330, chromaFloor: 0.02, lightnessMax: 0.31, chromaMax: 0.11),
                ThemeDriftLimit(mode: .dark, region: .listPane, hueLower: 312, hueUpper: 330, chromaFloor: 0.02, lightnessMax: 0.24, chromaMax: 0.06),
                ThemeDriftLimit(
                    mode: .dark, region: .selectedRow, hueLower: 312, hueUpper: 330, chromaFloor: 0.02, lightnessMax: 0.47, chromaMax: 0.145),
                ThemeDriftLimit(mode: .light, region: .field, hueLower: 318, hueUpper: 334, chromaFloor: 0.02, lightnessMax: 0.33, chromaMax: 0.12),
                ThemeDriftLimit(mode: .light, region: .listPane, hueLower: 318, hueUpper: 334, chromaFloor: 0.02, lightnessMax: 0.40, chromaMax: 0.11),
                ThemeDriftLimit(mode: .light, region: .selectedRow, hueLower: 312, hueUpper: 334, chromaFloor: 0.02, lightnessMax: nil, chromaMax: 0.09),
            ],
            neutral: NeutralLimit(chromaMax: 0.015, hueChroma: 0.005, hueLower: 220, hueUpper: 290)))
}
