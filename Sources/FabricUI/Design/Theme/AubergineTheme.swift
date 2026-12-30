internal import Foundation

nonisolated extension FabricTheme {
    /// The one theme that ships: Slack's dark aubergine frame and list pane in light (variant B, [D43]) and its
    /// near-black plum in dark, with neutral cards in both.
    package static let aubergine = FabricTheme(
        name: "Aubergine",
        field: ThemeField(
            base: AppearanceValues(
                ThemeGradient(angle: 100, stops: [
                    ThemeGradientStop(colour: .init(hex: 0x4A154B), location: 0),
                    ThemeGradientStop(colour: .init(hex: 0x3F0E40), location: 0.7),
                    ThemeGradientStop(colour: .init(hex: 0x3A0C3B), location: 1),
                ]),
                ThemeGradient(angle: 45, stops: [
                    ThemeGradientStop(colour: .init(hex: 0x200221), location: 0),
                    ThemeGradientStop(colour: .init(hex: 0x431349), location: 0.25),
                    ThemeGradientStop(colour: .init(hex: 0x200221), location: 0.5),
                    ThemeGradientStop(colour: .init(hex: 0x431349), location: 0.75),
                    ThemeGradientStop(colour: .init(hex: 0x200221), location: 1),
                ], conic: true),
                ThemeGradient(angle: 100, stops: [
                    ThemeGradientStop(colour: .init(hex: 0x3F0E40), location: 0),
                    ThemeGradientStop(colour: .init(hex: 0x3A0C3B), location: 1),
                ]),
                ThemeGradient(angle: 100, stops: [
                    ThemeGradientStop(colour: .init(hex: 0x3A0E3F), location: 0),
                    ThemeGradientStop(colour: .init(hex: 0x2C0830), location: 0.6),
                    ThemeGradientStop(colour: .init(hex: 0x250427), location: 1),
                ])),
            lifts: AppearanceValues(
                [],
                [
                    // Slack's centred circle, out to the far corners.
                    ThemeLift(
                        centreX: 720, centreY: 450, radiusX: 849.06, radiusY: 849.06, colour: .init(hex: 0x431349),
                        stops: [ThemeAlphaStop(alpha: 1, location: 0), ThemeAlphaStop(alpha: 1, location: 0.2), ThemeAlphaStop(alpha: 0, location: 0.8)]),
                ],
                [], []),
            veil: ThemeVeil(brightness: 0.9, saturation: 0.85)),
        listWash: AppearanceValues(
            .stops([
                ThemeGradientStop(colour: .init(hex: 0x5A315D, alpha: 0.84), location: 0),
                ThemeGradientStop(colour: .init(hex: 0x542457, alpha: 0.86), location: 0.5),
                ThemeGradientStop(colour: .init(hex: 0x4C164D, alpha: 0.88), location: 1),
            ]),
            .stops([
                ThemeGradientStop(colour: .init(hex: 0x101214, alpha: 0.6), location: 0),
                ThemeGradientStop(colour: .init(hex: 0x101214, alpha: 0.6), location: 1),
            ]),
            .opaque(.init(hex: 0x552557)),
            .stops([
                ThemeGradientStop(colour: .init(hex: 0x1E1122, alpha: 0.92), location: 0),
                ThemeGradientStop(colour: .init(hex: 0x1C0F20, alpha: 0.92), location: 0.5),
                ThemeGradientStop(colour: .init(hex: 0x180D1C, alpha: 0.92), location: 1),
            ])),
        listMuted: AppearanceValues(0.72, 0.75, 0.80, 0.80))
}

nonisolated extension ThemeColourRole {
    /// A theme supplies overrides only for roles the person changes.
    var aubergine: AppearanceValues<SRGBValue?> {
        switch self {
        case .railGlyph: .init(.init(hex: 0xFFFFFF), .init(hex: 0xFBEFFF), .init(hex: 0xFFFFFF), .init(hex: 0xFFFFFF))
        case .railLabel: .init(.init(hex: 0xFFFFFF), .init(hex: 0xF8F8F8), .init(hex: 0xFFFFFF), .init(hex: 0xFFFFFF))
        case .railTileSelected: .init(.white(alpha: 0.24), .white(alpha: 0.22), .white(alpha: 0.32), .white(alpha: 0.26))
        case .railTileSelectedEdge: .init(nil, nil, .init(hex: 0xFFFFFF), .init(hex: 0xFFFFFF))
        case .bandSearchFill: .init(.init(hex: 0x6A416B), .init(hex: 0xEFE1F5, alpha: 0.31), .init(hex: 0x7A527B), .init(hex: 0x7D5C82))
        case .railTileHover: .init(.white(alpha: 0.14), .white(alpha: 0.12), .white(alpha: 0.2), .white(alpha: 0.18))
        case .railCreateFill: .init(.white(alpha: 0.22), .init(hex: 0xEFE1F5, alpha: 0.25), .white(alpha: 0.28), .white(alpha: 0.26))
        case .railHairline: .init(.white(alpha: 0.26), .white(alpha: 0.16), .white(alpha: 0.5), .white(alpha: 0.4))
        case .railBadge: .init(.init(hex: 0xF9EDFF), .init(hex: 0xCFA1DE), .init(hex: 0xF9EDFF), .init(hex: 0xCFA1DE))
        case .railBadgeText: .init(.init(hex: 0x3B0537), .init(hex: 0x200221), .init(hex: 0x3B0537), .init(hex: 0x200221))
        case .railDot: .init(.init(hex: 0xFFFFFF), .init(hex: 0xFBEFFF), .init(hex: 0xFFFFFF), .init(hex: 0xFBEFFF))
        case .railRing: .init(.init(hex: 0xFFFFFF), .init(hex: 0xEDE3F0), .init(hex: 0xFFFFFF), .init(hex: 0xEDE3F0))
        case .accountTile: .init(.init(hex: 0xABACAE), .init(hex: 0xABACAE), .init(hex: 0xD1D2D3), .init(hex: 0xD1D2D3))
        case .accountTileText: .init(.init(hex: 0x1D1C1D), .init(hex: 0x1D1C1D), .init(hex: 0x000000), .init(hex: 0x000000))
        case .railSkeleton: .init(.white(alpha: 0.16), .white(alpha: 0.1), .white(alpha: 0.24), .white(alpha: 0.16))
        case .presenceOnTheme: .init(.init(hex: 0x3DBB83), .init(hex: 0x3DAA7C), .init(hex: 0x5FD39F), .init(hex: 0x5FD39F))
        case .presenceOnThemeOnSelected: .init(.init(hex: 0x0A6E42), .init(hex: 0x3DBB83), .init(hex: 0x075A36), .init(hex: 0x5FD39F))
        case .listWashOpaque: .init(.init(hex: 0x552557), .init(hex: 0x201024), .init(hex: 0x552557), .init(hex: 0x201024))
        case .listTextUnread: .init(.init(hex: 0xFFFFFF), .init(hex: 0xF8F8F8), .init(hex: 0xFFFFFF), .init(hex: 0xFFFFFF))
        case .listText: .init(.init(hex: 0xF7E0F9), .init(hex: 0xC1ADC8), .init(hex: 0xFAEBFB), .init(hex: 0xD3C6D8))
        case .listMeta: .init(.init(hex: 0xE6C0EB), .init(hex: 0xB8A8BC), .init(hex: 0xF4DAF6), .init(hex: 0xCFC2D4))
        case .listHover: .init(.white(alpha: 0.06), .init(hex: 0xEFE1F5, alpha: 0.08), .white(alpha: 0.09), .white(alpha: 0.08))
        case .listSelected: .init(.init(hex: 0xFAEDFF), .init(hex: 0x7D3986), .init(hex: 0xFFFFFF), .init(hex: 0x7D3986))
        case .listSelectedText: .init(.init(hex: 0x2A0F2D), .init(hex: 0xEFE1F5), .init(hex: 0x2A0F2D), .init(hex: 0xFFFFFF))
        case .listSelectedInactive: .init(.white(alpha: 0.16), .init(hex: 0x7D3986), .white(alpha: 0.16), .init(hex: 0x7D3986))
        case .listSelectedInactiveText: .init(.init(hex: 0xFFFFFF), .init(hex: 0xEFE1F5), .init(hex: 0xFFFFFF), .init(hex: 0xFFFFFF))
        case .listSelectedEdge: .init(nil, nil, .init(hex: 0x2A0F2D), .white(alpha: 0.9))
        case .listFocusRing: .init(.init(hex: 0xFFFFFF), .init(hex: 0xFBEFFF), .init(hex: 0xFFFFFF), .init(hex: 0xFFFFFF))
        case .listCountPill: .init(.init(hex: 0xE9BCFA), .init(hex: 0xCDA1DB), .init(hex: 0xF0CCFC), .init(hex: 0xDDB8E8))
        case .listCountText: .init(.init(hex: 0x3B0D48), .init(hex: 0x2E0E38), .init(hex: 0x3B0D48), .init(hex: 0x2E0E38))
        case .listTile: .init(.white(alpha: 0.14), .white(alpha: 0.08), .white(alpha: 0.14), .white(alpha: 0.08))
        case .listTileEdge: .init(.white(alpha: 0.18), .init(hex: 0x80648C, alpha: 0.25), .white(alpha: 0.3), .init(hex: 0x80648C, alpha: 0.5))
        case .listField: .init(.init(hex: 0xF9EDFF, alpha: 0.11), .init(hex: 0x101214, alpha: 0.6), .init(hex: 0xF9EDFF, alpha: 0.16), .init(hex: 0x101214, alpha: 0.8))
        case .listFieldEdge: .init(.init(hex: 0xF9EDFF, alpha: 0.22), .init(hex: 0xEFE1F5, alpha: 0.22), .white(alpha: 0.5), .init(hex: 0xEFE1F5, alpha: 0.5))
        case .listRule: .init(.white(alpha: 0.13), .white(alpha: 0.18), .white(alpha: 0.3), .white(alpha: 0.36))
        case .listDropTarget: .init(.white(alpha: 0.08), .white(alpha: 0.08), .white(alpha: 0.12), .white(alpha: 0.12))
        case .listSkeleton: .init(.white(alpha: 0.08), .white(alpha: 0.08), .white(alpha: 0.12), .white(alpha: 0.12))
        case .listMentionPill: .init(.init(hex: 0xC12050), .init(hex: 0xD02755), .init(hex: 0xA8134A), .init(hex: 0xA8134A))
        case .listMentionText: .init(.white(alpha: 1), .white(alpha: 1), .white(alpha: 1), .white(alpha: 1))
        case .listPresence: .init(.init(hex: 0x3DBB83), .init(hex: 0x3DAA7C), .init(hex: 0x5FD39F), .init(hex: 0x5FD39F))
        case .listPresenceOnSelected: .init(.init(hex: 0x0A6E42), .init(hex: 0xEFE1F5), .init(hex: 0x075A36), .init(hex: 0xFFFFFF))
        case .listPresenceOnSelectedInactive: .init(.init(hex: 0x3DBB83), .init(hex: 0xEFE1F5), .init(hex: 0x5FD39F), .init(hex: 0xFFFFFF))
        case .listFailure: .init(.init(hex: 0xFF6961), .init(hex: 0xFF6961), .init(hex: 0xFF8A80), .init(hex: 0xFF8A80))
        case .listFailureOnSelected: .init(.init(hex: 0xBE1E2B), .init(hex: 0xEFE1F5), .init(hex: 0xA3121F), .init(hex: 0xFFFFFF))
        case .tabUnderline: .init(.init(hex: 0x83388B), .init(hex: 0xE3CEEB), .init(hex: 0x611F69), .init(hex: 0xF7DDFB))
        case .jumpFlashTint: .init(.init(hex: 0xF6ECF9), .init(hex: 0x2B2338), .init(hex: 0xEEDCF3), .init(hex: 0x362742))
        case .jumpFlashBar: .init(.init(hex: 0x8C3D98), .init(hex: 0xCEA1DF), .init(hex: 0x6E2079), .init(hex: 0xE6B6FF))
        }
    }
}
