package import AppKit
internal import FabricComponents

/// The details' geometry (DESIGN.md 3.13.2, 3.13.3, 3.13.5), one place for every number the sheet, the panel and their
/// cards lay out by. The numbers are Slack's, measured on its channel details modal (`channel-header/039` at 2x,
/// `channel-header/041`) and its profile pane (`gallery-2026-11/01-desktop-app/slack-product-social-profile`).
nonisolated package enum DetailsMetrics {
    /// The sheet's width: Slack's channel details modal.
    package static let sheetWidth = ConversationDetailsHeaderMetrics.sheetWidth
    /// The sheet's tallest height.
    package static let sheetMaxHeight: CGFloat = 640
    /// The sheet's smallest height.
    package static let sheetMinHeight: CGFloat = 400
    /// What the sheet leaves of the window's height.
    package static let sheetWindowMargin: CGFloat = 80
    /// The sheet's side insets.
    package static let sideInset = ConversationDetailsHeaderMetrics.inset
    /// The close and back buttons' side.
    package static let closeSide = ConversationDetailsHeaderMetrics.controlSide
    /// The pills' height.
    package static let pillHeight = ConversationDetailsHeaderMetrics.pillHeight
    /// The pills' corner radius.
    package static let pillRadius: CGFloat = 4
    /// The gap between pills.
    package static let pillGap = ConversationDetailsHeaderMetrics.pillGap
    /// The details sheet skeleton uses the first two C38 bar widths (§3.31.2).
    static let loadingBars = 2
    /// The body's first card under the hairline.
    package static let bodyTop: CGFloat = 16
    /// The gap between cards.
    package static let cardGap: CGFloat = 16
    /// The space after the last card.
    package static let bodyFoot: CGFloat = 24
    /// A card's corner radius.
    package static let cardRadius = DetailsSectionMetrics.radius
    /// A row's side insets inside its card.
    package static let rowInset: CGFloat = 20
    /// A label row's smallest height: the label's and the value's 22 pt lines with the padding, Slack's 76 pt between a
    /// card's lines (`channel-header/039`).
    package static let labelRowMinimum: CGFloat = 76
    /// The line a card draws under each row and over its first, which Slack draws outside the rows' 76 pt (its card is
    /// 1 + 76 + 1 pt for one label row, `channel-header/039`).
    package static let cardLine = DetailsSectionMetrics.rule
    /// The space above and below a row's text.
    package static let labelRowPadding: CGFloat = 16
    /// A line of a row's 15 pt text.
    package static let rowLine: CGFloat = 22
    /// Every other row's height: one 22 pt line with the padding, as Slack's Leave channel row.
    package static let row: CGFloat = 54
    /// A subtitle row with one line of subtitle: the title's line, an 18 pt subtitle line and the padding.
    package static let subtitleRowOne: CGFloat = 72
    /// The Name row's avatar.
    package static let identityAvatar: CGFloat = 48
    /// The title row's avatar for a group or a space.
    package static let titleAvatar = ConversationDetailsHeaderMetrics.avatarSide
    /// A member row and the Add People row.
    package static let memberRow: CGFloat = 60
    /// A group header of the Members tab.
    package static let groupHeader: CGFloat = 28
    /// A member's avatar and the Add People tile.
    package static let memberAvatar: CGFloat = 36
    /// A conversation row's height (Shared Conversations, Add Conversations…).
    package static let conversationRow: CGFloat = 32
    /// A conversation row's avatar.
    package static let conversationAvatar: CGFloat = 20
    /// The member row's hover ⋯ button.
    package static let memberMore: CGFloat = 26
    /// The profile panel's header: Slack's pane title row, with no edge under it.
    package static let panelHeader: CGFloat = 44
    /// The profile panel's title row.
    package static let panelTitleRow: CGFloat = 44
    /// The profile body's side insets.
    package static let panelInset: CGFloat = 14
    /// The profile photo's largest side, measured in SM61.
    package static let photoMaximum = PersonPictureTokens.profileMaximum
    /// What the photo leaves of the panel's width.
    package static let photoMargin = PersonPictureTokens.profileMargin
    /// The space above the photo, under the title row.
    package static let photoTop: CGFloat = 10
    /// The profile photo's corner radius (DESIGN 3.13.3).
    package static let photoRadius = PersonPictureTokens.profileRadius
    /// The profile's overflow button's side: square, as tall as the profile's buttons.
    package static let overflowSide: CGFloat = profileButtonHeight
    /// The profile's buttons' height: Slack's profile pane buttons, about 29.5 pt in `people/027` at 2x and 32 pt in the
    /// gallery's profile.
    package static let profileButtonHeight: CGFloat = 30
    /// The profile's buttons' corner radius: Slack's 8 pt (`people/027`: 16 px at 2x).
    package static let profileButtonRadius: CGFloat = 8
    /// How many buttons share the profile's row, the overflow aside: Slack's two (Message and Huddle, `people/033`; Set a
    /// status and View as, the gallery's profile), each about 45 percent of the pane, so a lone button keeps that width.
    package static let profileButtonShares = 2

    /// The sheet's height in a window `windowHeight` tall: min(640, the window's height minus 80), at least 400.
    package static func sheetHeight(windowHeight: CGFloat) -> CGFloat {
        max(sheetMinHeight, min(sheetMaxHeight, windowHeight - sheetWindowMargin))
    }
}

/// The details' type (3.13.2, 3.13.3): Slack's, measured on its channel details modal and profile pane, each through
/// `FabricFont` in Lato.
@MainActor
enum DetailsType {
    /// The sheet's title: 22 pt Black, as Slack's modal titles.
    static var title: NSFont { FabricFont.font(size: 22, weight: .black, design: .standard) }
    /// The profile's name: 22 pt Black, as Slack's profile pane names the person (`people/030`: the x-height of
    /// "sieun" against the 18 pt "Profile" gives 22.3 pt).
    static var profileName: NSFont { FabricFont.font(size: 22, weight: .black, design: .standard) }
    /// A label row's label and an action row's words: 15 pt Bold.
    static var label: NSFont { FabricFont.font(size: 15, weight: .bold, design: .standard) }
    /// A row's title and a label row's value: 15 pt.
    static var row: NSFont { FabricFont.font(size: 15, weight: .regular, design: .standard) }
    /// A link, a pill's words and a tab: 13 pt Bold.
    static var link: NSFont { FabricFont.font(size: 13, weight: .bold, design: .standard) }
    /// A profile button's words: 15 pt Bold, as Slack's profile pane's Message (`people/027`).
    static var profileButton: NSFont { FabricFont.font(size: 15, weight: .bold, design: .standard) }
    /// A tab's count: 13 pt Regular.
    static var count: NSFont { FabricFont.font(size: 13, weight: .regular, design: .standard) }
    /// Subtitles, roles, presence and the context row: 13 pt.
    static var meta: NSFont { FabricFont.font(size: 13, weight: .regular, design: .standard) }
    /// A section's caption: 15 pt Black, as Slack's profile pane heads Contact information.
    static var caption: NSFont { FabricFont.font(size: 15, weight: .black, design: .standard) }
    /// A member's name: 15 pt Bold.
    static var memberName: NSFont { FabricFont.font(size: 15, weight: .bold, design: .standard) }
    /// Add People: 15 pt Bold.
    static var addPeople: NSFont { FabricFont.font(size: 15, weight: .bold, design: .standard) }
    /// A group header: 13 pt Bold.
    static var groupHeader: NSFont { FabricFont.font(size: 13, weight: .bold, design: .standard) }
    /// The profile panel's title: 18 pt Black, as Slack's pane titles.
    static var panelTitle: NSFont { FabricFont.font(size: 18, weight: .black, design: .standard) }
    /// The profile's identity lines: 15 pt.
    static var identity: NSFont { FabricFont.font(size: 15, weight: .regular, design: .standard) }
}

/// System symbol sizes measured against the title row in DESIGN §3.13.2.
nonisolated enum DetailsHeaderTokens {
    /// The close glyph inside the 28 pt hit target.
    static let closeGlyph: CGFloat = 15
    /// The chevron for a pushed page.
    static let backGlyph: CGFloat = 13
    /// The public room's number glyph.
    static let numberGlyph: CGFloat = 20.25
    /// The filled lock before a private room's title.
    static let lockSize: CGFloat = 18
}
