
/// The colour roles DESIGN.md 2.6 marks [T]: everything that paints the field or the list pane or sits on them, and
/// inside a card only the tab underline and the jump flash (2.7.1). The raw value is the role's name in the tables;
/// the roles the tables state inside another role's cell ("on `listSelected`", "with a 1 pt edge") have their own
/// names here.
nonisolated package enum ThemeColourRole: String, CaseIterable, Sendable, Codable {
    /// 2.6.3: tab symbols, the +, the rail tiles' focus ring.
    case railGlyph
    /// 2.6.3: the tab labels.
    case railLabel
    /// 2.6.3: the selected and pressed tab tile.
    case railTileSelected
    /// 2.6.3: the 1 pt inner edge the selected tile gains under Increase Contrast ("and a 1 pt `railGlyph` inner edge").
    case railTileSelectedEdge
    /// 2.6.3: the band's search field (Slack's title-bar search), flat on the field.
    case bandSearchFill
    /// 2.6.3: hover, the pressed space tile, the account tile's ring.
    case railTileHover
    /// 2.6.3: the + circle.
    case railCreateFill
    /// 2.6.3: the hairline under the tabs.
    case railHairline
    /// 2.6.3: rail count badges.
    case railBadge
    /// 2.6.3: the digits on a rail badge.
    case railBadgeText
    /// 2.6.3: rail dots (unread on another account, space and tab dots).
    case railDot
    /// 2.6.3: the chosen space's ring.
    case railRing
    /// 2.6.3: the account tile.
    case accountTile
    /// 2.6.3: the account tile's letter.
    case accountTileText
    /// 2.6.3: space tiles while the hierarchy loads.
    case railSkeleton
    /// 2.6.3: presence on the rail's own avatar, on the field.
    case presenceOnTheme
    /// 2.6.3: presence on the theme's selected pill ("on `listSelected`").
    case presenceOnThemeOnSelected
    /// 2.6.5: the wash under Reduce Transparency.
    case listWashOpaque
    /// 2.6.5: unread names, the list title, the unread dot.
    case listTextUnread
    /// 2.6.5: read row names, previews, the count tile's digits, health lines.
    case listText
    /// 2.6.5: section labels, suffixes, times, trailing glyphs, the hollow dot.
    case listMeta
    /// 2.6.5: hover pills.
    case listHover
    /// 2.6.5: the selected pill.
    case listSelected
    /// 2.6.5: everything on the selected pill.
    case listSelectedText
    /// 2.6.5: the selected pill while the window is not key.
    case listSelectedInactive
    /// 2.6.5: text on the inactive selected pill.
    case listSelectedInactiveText
    /// 2.6.5: the pill's 1 pt inner edge under Increase Contrast.
    case listSelectedEdge
    /// 2.6.5: keyboard focus on list rows.
    case listFocusRing
    /// 2.6.5: count and "@" pills, the invitation dot.
    case listCountPill
    /// 2.6.5: the digits on a count pill.
    case listCountText
    /// 2.6.5: the count tile's fill and the progress track.
    case listTile
    /// 2.6.5: the count tile's 1 pt edge.
    case listTileEdge
    /// 2.6.5: the find field's fill under the list header (Slack's `--dt_color-theme-surf-inv-sec`).
    case listField
    /// 2.6.5: the find field's 1 pt edge at rest (Slack's `--dt_color-theme-otl-inv-pry`).
    case listFieldEdge
    /// 2.6.5: the rule under the Home list's header.
    case listRule
    /// 2.6.5: the section that accepts a drop.
    case listDropTarget
    /// 2.6.5: skeletons on the pane.
    case listSkeleton
    /// 2.6.5: the pill that names the person in a Mentions row.
    case listMentionPill
    /// 2.6.5: the text on that pill.
    case listMentionText
    /// 2.6.5: presence in rows.
    case listPresence
    /// 2.6.5: presence on the selected pill; in dark the pill's text colour, as Slack draws the active dot on its
    /// selected row.
    case listPresenceOnSelected
    /// 2.6.5: presence on the selected pill while the window is not key: the row's green on light's receded pill, the
    /// selected pill's text colour in dark, where the pill stays as it is while the window is key, as Slack's does.
    case listPresenceOnSelectedInactive
    /// 2.6.5: the not-delivered glyph in rows.
    case listFailure
    /// 2.6.5: the not-delivered glyph on the selected pill; in dark it takes `listSelectedText`, since no red reaches 3:1 there.
    case listFailureOnSelected
    /// 2.6.7: the selected tab's underline, one of the two theme marks a card may carry.
    case tabUnderline
    /// 2.6.8: the jump flash's row tint.
    case jumpFlashTint
    /// 2.6.8: the jump flash's 3 pt bar.
    case jumpFlashBar
}

/// The four values of every theme colour role, one stored property each, so a theme that leaves a role out does
/// not compile; nil where the table says "none".
nonisolated package struct ThemeColours: Codable, Equatable, Sendable {
    /// 2.6.3: tab symbols, the +, the rail tiles' focus ring.
    package let railGlyph: AppearanceValues<ThemeColour?>
    /// 2.6.3: the tab labels.
    package let railLabel: AppearanceValues<ThemeColour?>
    /// 2.6.3: the selected and pressed tab tile.
    package let railTileSelected: AppearanceValues<ThemeColour?>
    /// 2.6.3: the 1 pt inner edge the selected tile gains under Increase Contrast ("and a 1 pt `railGlyph` inner edge").
    package let railTileSelectedEdge: AppearanceValues<ThemeColour?>
    /// 2.6.3: the band's search field (Slack's title-bar search), flat on the field.
    package let bandSearchFill: AppearanceValues<ThemeColour?>
    /// 2.6.3: hover, the pressed space tile, the account tile's ring.
    package let railTileHover: AppearanceValues<ThemeColour?>
    /// 2.6.3: the + circle.
    package let railCreateFill: AppearanceValues<ThemeColour?>
    /// 2.6.3: the hairline under the tabs.
    package let railHairline: AppearanceValues<ThemeColour?>
    /// 2.6.3: rail count badges.
    package let railBadge: AppearanceValues<ThemeColour?>
    /// 2.6.3: the digits on a rail badge.
    package let railBadgeText: AppearanceValues<ThemeColour?>
    /// 2.6.3: rail dots (unread on another account, space and tab dots).
    package let railDot: AppearanceValues<ThemeColour?>
    /// 2.6.3: the chosen space's ring.
    package let railRing: AppearanceValues<ThemeColour?>
    /// 2.6.3: the account tile.
    package let accountTile: AppearanceValues<ThemeColour?>
    /// 2.6.3: the account tile's letter.
    package let accountTileText: AppearanceValues<ThemeColour?>
    /// 2.6.3: space tiles while the hierarchy loads.
    package let railSkeleton: AppearanceValues<ThemeColour?>
    /// 2.6.3: presence on the rail's own avatar, on the field.
    package let presenceOnTheme: AppearanceValues<ThemeColour?>
    /// 2.6.3: presence on the theme's selected pill ("on `listSelected`").
    package let presenceOnThemeOnSelected: AppearanceValues<ThemeColour?>
    /// 2.6.5: the wash under Reduce Transparency.
    package let listWashOpaque: AppearanceValues<ThemeColour?>
    /// 2.6.5: unread names, the list title, the unread dot.
    package let listTextUnread: AppearanceValues<ThemeColour?>
    /// 2.6.5: read row names, previews, the count tile's digits, health lines.
    package let listText: AppearanceValues<ThemeColour?>
    /// 2.6.5: section labels, suffixes, times, trailing glyphs, the hollow dot.
    package let listMeta: AppearanceValues<ThemeColour?>
    /// 2.6.5: hover pills.
    package let listHover: AppearanceValues<ThemeColour?>
    /// 2.6.5: the selected pill.
    package let listSelected: AppearanceValues<ThemeColour?>
    /// 2.6.5: everything on the selected pill.
    package let listSelectedText: AppearanceValues<ThemeColour?>
    /// 2.6.5: the selected pill while the window is not key.
    package let listSelectedInactive: AppearanceValues<ThemeColour?>
    /// 2.6.5: text on the inactive selected pill.
    package let listSelectedInactiveText: AppearanceValues<ThemeColour?>
    /// 2.6.5: the pill's 1 pt inner edge under Increase Contrast.
    package let listSelectedEdge: AppearanceValues<ThemeColour?>
    /// 2.6.5: keyboard focus on list rows.
    package let listFocusRing: AppearanceValues<ThemeColour?>
    /// 2.6.5: count and "@" pills, the invitation dot.
    package let listCountPill: AppearanceValues<ThemeColour?>
    /// 2.6.5: the digits on a count pill.
    package let listCountText: AppearanceValues<ThemeColour?>
    /// 2.6.5: the count tile's fill and the progress track.
    package let listTile: AppearanceValues<ThemeColour?>
    /// 2.6.5: the count tile's 1 pt edge.
    package let listTileEdge: AppearanceValues<ThemeColour?>
    /// 2.6.5: the find field's fill under the list header (Slack's `--dt_color-theme-surf-inv-sec`).
    package let listField: AppearanceValues<ThemeColour?>
    /// 2.6.5: the find field's 1 pt edge at rest (Slack's `--dt_color-theme-otl-inv-pry`).
    package let listFieldEdge: AppearanceValues<ThemeColour?>
    /// 2.6.5: the rule under the Home list's header.
    package let listRule: AppearanceValues<ThemeColour?>
    /// 2.6.5: the section that accepts a drop.
    package let listDropTarget: AppearanceValues<ThemeColour?>
    /// 2.6.5: skeletons on the pane.
    package let listSkeleton: AppearanceValues<ThemeColour?>
    /// 2.6.5: the pill that names the person in a Mentions row.
    package let listMentionPill: AppearanceValues<ThemeColour?>
    /// 2.6.5: the text on that pill.
    package let listMentionText: AppearanceValues<ThemeColour?>
    /// 2.6.5: presence in rows.
    package let listPresence: AppearanceValues<ThemeColour?>
    /// 2.6.5: presence on the selected pill; in dark the pill's text colour, as Slack draws the active dot on its
    /// selected row.
    package let listPresenceOnSelected: AppearanceValues<ThemeColour?>
    /// 2.6.5: presence on the selected pill while the window is not key: the row's green on light's receded pill, the
    /// selected pill's text colour in dark, where the pill stays as it is while the window is key, as Slack's does.
    package let listPresenceOnSelectedInactive: AppearanceValues<ThemeColour?>
    /// 2.6.5: the not-delivered glyph in rows.
    package let listFailure: AppearanceValues<ThemeColour?>
    /// 2.6.5: the not-delivered glyph on the selected pill; in dark it takes `listSelectedText`, since no red reaches 3:1 there.
    package let listFailureOnSelected: AppearanceValues<ThemeColour?>
    /// 2.6.7: the selected tab's underline, one of the two theme marks a card may carry.
    package let tabUnderline: AppearanceValues<ThemeColour?>
    /// 2.6.8: the jump flash's row tint.
    package let jumpFlashTint: AppearanceValues<ThemeColour?>
    /// 2.6.8: the jump flash's 3 pt bar.
    package let jumpFlashBar: AppearanceValues<ThemeColour?>

    /// The values of `role`.
    package subscript(role: ThemeColourRole) -> AppearanceValues<ThemeColour?> {
        switch role {
        case .railGlyph: railGlyph
        case .railLabel: railLabel
        case .railTileSelected: railTileSelected
        case .railTileSelectedEdge: railTileSelectedEdge
        case .bandSearchFill: bandSearchFill
        case .railTileHover: railTileHover
        case .railCreateFill: railCreateFill
        case .railHairline: railHairline
        case .railBadge: railBadge
        case .railBadgeText: railBadgeText
        case .railDot: railDot
        case .railRing: railRing
        case .accountTile: accountTile
        case .accountTileText: accountTileText
        case .railSkeleton: railSkeleton
        case .presenceOnTheme: presenceOnTheme
        case .presenceOnThemeOnSelected: presenceOnThemeOnSelected
        case .listWashOpaque: listWashOpaque
        case .listTextUnread: listTextUnread
        case .listText: listText
        case .listMeta: listMeta
        case .listHover: listHover
        case .listSelected: listSelected
        case .listSelectedText: listSelectedText
        case .listSelectedInactive: listSelectedInactive
        case .listSelectedInactiveText: listSelectedInactiveText
        case .listSelectedEdge: listSelectedEdge
        case .listFocusRing: listFocusRing
        case .listCountPill: listCountPill
        case .listCountText: listCountText
        case .listTile: listTile
        case .listTileEdge: listTileEdge
        case .listField: listField
        case .listFieldEdge: listFieldEdge
        case .listRule: listRule
        case .listDropTarget: listDropTarget
        case .listSkeleton: listSkeleton
        case .listMentionPill: listMentionPill
        case .listMentionText: listMentionText
        case .listPresence: listPresence
        case .listPresenceOnSelected: listPresenceOnSelected
        case .listPresenceOnSelectedInactive: listPresenceOnSelectedInactive
        case .listFailure: listFailure
        case .listFailureOnSelected: listFailureOnSelected
        case .tabUnderline: tabUnderline
        case .jumpFlashTint: jumpFlashTint
        case .jumpFlashBar: jumpFlashBar
        }
    }
}
