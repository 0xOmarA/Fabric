package import AppKit
internal import FabricComponents

/// The details' geometry (DESIGN.md 3.13.2, 3.13.3, 3.13.5), one place for every number the sheet, the panel and their
/// cards lay out by. The numbers are Slack's, measured on its channel details modal (`channel-header/039` at 2x,
/// `channel-header/041`) and its profile pane (`gallery-2026-11/01-desktop-app/slack-product-social-profile`).
nonisolated package enum DetailsMetrics {
    /// The sheet's width: Slack's channel details modal.
    package static let sheetWidth = ConversationDetailsHeaderMetrics.sheetWidth
    /// The sheet's tallest height: Slack's fixed dialog.
    package static let sheetMaxHeight: CGFloat = 820
    /// The margins Slack's modal overlay keeps inside the window, the dialog centred between them.
    package static let dialogInsets = NSEdgeInsets(top: 41, left: 28, bottom: 28, right: 28)
    /// The sheet's smallest height.
    package static let sheetMinHeight: CGFloat = 400
    /// The footnote's words under the last card, past the cards' gap.
    package static let footnoteDrop: CGFloat = 4
    /// The footnote's copy button.
    package static let copyTarget: CGFloat = 21
    /// What the sheet leaves of the window's height.
    package static let sheetWindowMargin: CGFloat = 69
    /// The sheet's side insets.
    package static let sideInset = ConversationDetailsHeaderMetrics.inset
    /// The close and back buttons' side.
    package static let closeSide = ConversationDetailsHeaderMetrics.controlSide
    /// The pills' height.
    package static let pillHeight = ConversationDetailsHeaderMetrics.pillHeight
    /// The pills' corner radius.
    package static let pillRadius = PillActionMetrics.compactRadius
    /// The gap between pills.
    package static let pillGap = ConversationDetailsHeaderMetrics.pillGap
    /// The details sheet skeleton uses the first two C38 bar widths (§3.31.2).
    static let loadingBars = 2
    /// The body's first card under the hairline.
    package static let bodyTop = DetailsCardDocumentMetrics.top
    /// The gap between cards.
    package static let cardGap = DetailsCardDocumentMetrics.gap
    /// The space after the last card.
    package static let bodyFoot = DetailsCardDocumentMetrics.foot
    /// A card's corner radius.
    package static let cardRadius = DetailsSectionMetrics.radius
    /// A row's side insets inside its card.
    package static let rowInset = DetailsRowMetrics.rowInset
    /// A label row's smallest height: the label's and the value's 22 pt lines with the padding, Slack's 76 pt between a
    /// card's lines (`channel-header/039`).
    package static let labelRowMinimum = DetailsRowMetrics.labelRowMinimum
    /// The line a card draws under each row and over its first, which Slack draws outside the rows' 76 pt (its card is
    /// 1 + 76 + 1 pt for one label row, `channel-header/039`).
    package static let cardLine = DetailsSectionMetrics.rule
    /// The space above and below a row's text.
    package static let labelRowPadding = DetailsRowMetrics.labelRowPadding
    /// A line of a row's 15 pt text.
    package static let rowLine = DetailsRowMetrics.rowLine
    /// Every other row's height: one 22 pt line with the padding, as Slack's Leave channel row.
    package static let row = DetailsRowMetrics.row
    /// A subtitle row with one line of subtitle: the title's line, an 18 pt subtitle line and the padding.
    package static let subtitleRowOne = DetailsRowMetrics.subtitleRowOne
    /// The Name row's avatar.
    package static let identityAvatar = DetailsRowMetrics.identityAvatar
    /// The title row's avatar for a group or a space.
    package static let titleAvatar = ConversationDetailsHeaderMetrics.avatarSide
    /// A member row and the Add People row.
    package static let memberRow = DetailsMemberRowMetrics.height
    /// A group header of the Members tab.
    package static let groupHeader: CGFloat = 28
    /// A member's avatar and the Add People tile.
    package static let memberAvatar = DetailsMemberRowMetrics.picture
    /// A conversation row's height (Shared Conversations, Add Conversations…).
    package static let conversationRow = DetailsRowMetrics.conversationRow
    /// A conversation row's avatar.
    package static let conversationAvatar = DetailsRowMetrics.conversationAvatar
    /// The member row's hover ⋯ button.
    package static let memberMore = DetailsMemberRowMetrics.accessory
    /// The initial size of the profile pane before the host supplies its viewport.
    static let profilePanelInitialSize = CGSize(width: 400, height: 700)
    /// The profile body's side insets.
    package static let panelInset = ProfileDocumentMetrics.paneInset
    /// The profile photo's largest side in DESIGN §3.13.3.
    package static let photoMaximum = PersonPictureTokens.profileMaximum
    /// What the photo leaves of the panel's width.
    package static let photoMargin = PersonPictureTokens.profileMargin
    /// The space above the photo, under the title row.
    package static let photoTop = ProfileDocumentMetrics.photoTop
    /// The profile photo's corner radius (DESIGN 3.13.3).
    package static let photoRadius = PersonPictureTokens.profileRadius
    /// The profile's overflow button's side: square, as tall as the profile's buttons.
    package static let overflowSide: CGFloat = profileButtonHeight
    /// The profile's buttons' height: Slack's profile pane buttons, about 29.5 pt in `people/027` at 2x and 32 pt in the
    /// gallery's profile.
    package static let profileButtonHeight = ProfileSplitActionMetrics.height
    /// The profile's buttons' corner radius: Slack's 8 pt (`people/027`: 16 px at 2x).
    package static let profileButtonRadius = ProfileSplitActionMetrics.radius
    /// How many buttons share the profile's row, the overflow aside: Slack's two (Message and Huddle, `people/033`; Set a
    /// status and View as, the gallery's profile), each about 45 percent of the pane, so a lone button keeps that width.
    package static let profileButtonShares = 2

    /// The sheet's height in a window `windowHeight` tall: Slack's dialog height, less where the overlay's margins need it.
    package static func sheetHeight(windowHeight: CGFloat) -> CGFloat {
        max(sheetMinHeight, min(sheetMaxHeight, windowHeight - sheetWindowMargin))
    }
}

/// The action column of the Room Info form kept for its composition tests.
nonisolated package enum RoomInfoLayoutMetrics {
    /// Between two native actions.
    package static let actionGap: CGFloat = 6
    /// Above the first action.
    package static let top: CGFloat = 12
    /// The column's side insets.
    package static let side: CGFloat = 16
    /// Under the last action, before the settings form.
    package static let foot: CGFloat = 8
}

/// The details' type (3.13.2, 3.13.3): Slack's, measured on its channel details modal and profile pane, each through
/// `FabricFont` in Lato.
@MainActor
enum DetailsType {
    /// The sheet's title: 22 pt Black, as Slack's modal titles.
    static var title: NSFont { FabricFont.font(size: 22, weight: .black, design: .standard) }
    /// The C70 copy confirmation's 13 pt Semibold caption.
    static var confirmation: NSFont { FabricFont.font(size: 13, weight: .semibold, design: .standard) }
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
    /// The incomplete-members caption in DESIGN §3.13.5.
    static var memberCoverage: NSFont { FabricFont.font(size: 12.5, weight: .regular, design: .standard) }
    /// A section's caption: 15 pt Black, as Slack's profile pane heads Contact information.
    static var caption: NSFont { FabricFont.font(size: 15, weight: .black, design: .standard) }
    /// A member's name: 15 pt Bold.
    static var memberName: NSFont { FabricFont.font(size: 15, weight: .bold, design: .standard) }
    /// Add People: 15 pt Bold.
    static var addPeople: NSFont { FabricFont.font(size: 15, weight: .bold, design: .standard) }
    /// A group header: 13 pt Bold.
    static var groupHeader: NSFont { FabricFont.font(size: 13, weight: .bold, design: .standard) }
    /// The profile panel's title in DESIGN §3.13.3.
    static var panelTitle: NSFont { FabricFont.font(size: 17, weight: .bold, design: .standard) }
    /// The conversation link or label below the profile title.
    static var panelContext: NSFont { FabricFont.font(size: 12.5, weight: .regular, design: .standard) }
    /// The profile's identity lines: 15 pt.
    static var identity: NSFont { FabricFont.font(size: 15, weight: .regular, design: .standard) }
}

/// System symbol sizes measured against the title row in DESIGN §3.13.2.
nonisolated enum DetailsHeaderTokens {
    /// Slack's close glyph box inside the hit target.
    static let closeGlyph: CGFloat = 20
    /// Slack's star glyph box inside the favourite button.
    static let starGlyph: CGFloat = 16
    /// Slack's All new posts bell box inside the notifications pill.
    static let bellGlyph: CGFloat = 15
    /// The chevron for a pushed page.
    static let backGlyph: CGFloat = 13
    /// The public room's number glyph.
    static let numberGlyph: CGFloat = 22
    /// The symbol inside a titled details action.
    static let pillGlyph: CGFloat = 14
    /// The close glyph of the profile pane inside its glass circle.
    static let profileCloseGlyph: CGFloat = 12.5
    /// The verification seal beside a 22 pt profile name.
    static let profileSealGlyph: CGFloat = 15
    /// The inline box that contains the verified seal.
    static let profileSealBox: CGFloat = 17
    /// Optical offset for the seal on the name's baseline.
    static let profileSealBaseline: CGFloat = -1
    /// The search magnifier’s symbol size, giving 12.5 pt of visible ink.
    static let membersSearchGlyph: CGFloat = 13.5
    /// The Settings tab’s upgrade mark.
    static let upgradeGlyph: CGFloat = 11
    /// The footnote's copy glyph box.
    static let copyGlyph: CGFloat = 13
    /// The filled lock before a private room's title.
    static let lockSize: CGFloat = 18
}

extension DetailsType {
    /// Slack's line pitch for wrapped text in `font`: 22 pt for its 15 pt text and 18 pt for its 13 pt, the line heights
    /// its pages give them (1.4667 and 1.3846 of the size); a Description wraps on 22 pt lines (`channel-header/039`).
    static func pitch(of font: NSFont) -> CGFloat {
        font.pointSize >= 15 ? font.pointSize * 1.5 : (font.pointSize * 18 / 13).rounded()
    }

    /// The attributes that set text in `font` on Slack's pitch, each line's glyphs centred on its line as Slack's are: a
    /// paragraph of exactly the pitch, and the baseline raised by half of what the pitch leaves of the font's height.
    static func lineAttributes(for font: NSFont) -> [NSAttributedString.Key: Any] {
        let pitch = pitch(of: font)
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = pitch
        style.maximumLineHeight = pitch
        style.lineBreakMode = .byWordWrapping
        return [.paragraphStyle: style, .baselineOffset: baselineLift(for: font)]
    }

    /// How far the line's attributes raise its glyphs above AppKit's layout baseline.
    private static func baselineLift(for font: NSFont) -> CGFloat {
        max((pitch(of: font) - (font.ascender - font.descender)) / 2, 0)
    }

    /// The distance from AppKit's layout baseline to the middle of a lined label's capital letters.
    static func capCentreAboveBaseline(for font: NSFont) -> CGFloat {
        baselineLift(for: font) + font.capHeight / 2
    }

    /// `string` set on Slack's pitch for `font`, every run keeping its own attributes.
    static func lined(_ string: NSAttributedString, font: NSFont) -> NSAttributedString {
        let lined = NSMutableAttributedString(attributedString: string)
        lined.addAttributes(lineAttributes(for: font), range: NSRange(location: 0, length: lined.length))
        return lined
    }

    /// Shows `text` in `field` in its font on Slack's pitch; the field's text colour still applies.
    static func setLined(_ field: NSTextField, _ text: String) {
        let font = field.font ?? DetailsType.row
        field.attributedStringValue = lined(NSAttributedString(string: text, attributes: [.font: font]), font: font)
    }
}
