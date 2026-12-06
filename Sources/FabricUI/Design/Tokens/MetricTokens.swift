internal import FabricComponents
package import QuartzCore

/// Spacing, radii and sizes used by FabricMetric.
nonisolated package enum MetricToken: String, CaseIterable, Sendable {
    /// 2.3: general spacing on the 4 pt grid
    case space2
    /// 2.3: general spacing on the 4 pt grid
    case space4
    /// 2.3: general spacing on the 4 pt grid
    case space6
    /// 2.3: general spacing on the 4 pt grid
    case space8
    /// 2.3: general spacing on the 4 pt grid
    case space12
    /// 2.3: general spacing on the 4 pt grid
    case space16
    /// 2.3: general spacing on the 4 pt grid
    case space20
    /// 2.3: general spacing on the 4 pt grid
    case space24
    /// 2.3: general spacing on the 4 pt grid
    case space32
    /// 2.3: Slack's container inset: the field from the trailing card and the list pane to the window's trailing and bottom edges; 0 below `narrowWidth` or when floating is not allowed
    case cardGutter
    /// 2.3: how far a card view insets its card from a split edge it shares with a neighbour: none, so the list pane, the conversation and the right card meet as Slack's sidebar, conversation and thread do; from a window edge the inset is `cardGutter`
    case cardSharedInset
    /// 2.3: the band's bottom edge to the account tile (y 48)
    case railAccountTop
    /// 2.3: the account tile's bottom to Home's tile (y 106)
    case railTabTop
    /// 2.3: a tab's tile to its label
    case railLabelGap
    /// 2.3: the space region's top (just under the hairline below Mentions) to the first space tile: half the gap between tiles
    case railSpaceTop
    /// 2.3: the fade over the scrolling space region's clipped edges, and the gap between the region and the + circle
    case railSpaceFade
    /// 2.3: the window's bottom edge to the top of the + circle and of the own avatar
    case railCreateFromBottom
    /// 2.3: the window's bottom edge to the top of the + circle and of the own avatar
    case railAvatarFromBottom
    /// 2.3: the scope name's text from the pane's inner leading edge; the last header button from the inner trailing edge;
    /// buttons 6 apart (Slack's sidebar header: 8 px padding, the title button's own 8)
    case listHeaderLeading
    /// 2.3: the scope name's text from the pane's inner leading edge; the last header button from the inner trailing edge;
    /// buttons 6 apart (Slack's sidebar header: 8 px padding, the title button's own 8)
    case listHeaderTrailing
    /// 2.3: the header's top to the scope name's baseline; the topic's baseline 20 below it
    case listTitleBaseline
    /// 2.3: above every section header but the first
    case listSectionGap
    /// 2.3: the section caret's centre and the section label's leading edge, 16 pt before the rows' glyph column and name, as
    /// Slack's section headings sit 16 px outside the channels under them
    case listChevronCentre
    /// 2.3: the section caret's centre and the section label's leading edge, 16 pt before the rows' glyph column and name, as
    /// Slack's section headings sit 16 px outside the channels under them
    case listSectionLabel
    /// 2.3: the hover, selection and drop pills to both sides of the pane's inner edges
    case listRowInset
    /// 2.3: the list pane's rim on each side: the header and the rows lie between them, as Slack's sidebar lies inside its
    /// 1 px border by the rail and its 1 px separator before the conversation, so every inset of the pane is measured from
    /// its inner edges
    case listPaneRim
    /// 2.3: the leading slot's column, Slack's 16 px channel icon 24 px into the row's pill; the name starts at 56
    case listGlyphColumn
    /// 2.3: below this width between the pane's rims (Slack's sidebar at 218 px and less), rows move this far toward the
    /// leading edge, as Slack's narrow sidebar pads its rows 16 px instead of 24: the glyph column from 24 and the name at
    /// 48; section headings stay
    case listNarrowRows
    /// 2.3: the trailing slot's end, and a count pill's trailing edge, to the pane's trailing edge
    case listTrailingInset
    /// 2.3: between the items of a row's trailing slot
    case listTrailingGap
    /// 2.3: the name to its suffix
    case listSuffixGap
    /// 2.3: the lowest health line's bottom to the pane's bottom; the "Unread mentions" capsule floats 8 above the top line
    case healthLineBottom
    /// 2.3: the card's leading edge to the avatar column, and the text column's trailing margin
    case messageMargin
    /// 2.3: the 36 pt avatar to the text column, which starts at 64 (Slack's 8 pt gap)
    case avatarToText
    /// 2.3: above and below the first row of a run
    case runTop
    /// 2.3: above and below the first row of a run
    case runBottom
    /// 2.3: above and below a continuation row
    case continuationTop
    /// 2.3: above and below a continuation row
    case continuationBottom
    /// 2.3: the name to the name-row time
    case nameToTime
    /// 2.3: the time to the reply context
    case timeToContext
    /// 2.3: the reply context (or the time) to the badge slot
    case contextToBadge
    /// 2.3: the 4 pt quote bar to the quoted text
    case quoteBarGap
    /// 2.3: above the file name over media
    case fileNameAbove
    /// 2.3: above media
    case mediaAbove
    /// 2.3: above code blocks and link previews
    case blockAbove
    /// 2.3: above the replies bar's box, which holds its faces 5 pt inside, so they stand 6 pt under the body as Slack's
    case repliesAbove
    /// 2.3: above the "N replies" divider under the root in its thread card; with `threadDivider` it centres the count
    /// 22 pt under the root's last baseline, as Slack does
    case threadDividerAbove
    /// 2.3: above the reaction row
    case reactionsAbove
    /// 2.3: under the reaction row: the 4 pt margin Slack keeps under its pills
    case reactionsBelow
    /// 2.3: between reaction pills, across and between wrapped rows
    case reactionGap
    /// 2.3: inside a reaction pill, each side; emoji to count 4
    case reactionPadding
    /// 2.3: between the replies bar's avatars; avatars to count and count to the last-reply text
    case repliersGap
    /// 2.3: between the replies bar's avatars; avatars to count and count to the last-reply text
    case repliesGap
    /// 2.3: the replies bar's last face to its count: Slack's 4 pt after the avatar and 3 pt before the count
    case repliesCountGap
    /// 2.3: inside a code block; its copy button 4 inside the top trailing corner
    case codePadding
    /// 2.3: inside polls; link previews and file cards inset their content 10
    case cardPadding
    /// 2.3: system rows
    case systemRowGap
    /// 2.3: the room intro at the top of history; title to body 4, body to the encryption line 6
    case introInsets
    /// 2.3: the card header's title row (the star button at 18) and tab row; the More button ends 11 before the trailing edge
    case headerLeading
    /// 2.3: the card header's title row (the star button at 18) and tab row; the More button ends 12 before the trailing edge
    case headerTrailing
    /// 2.3: the star to the kind glyph or avatar; the kind to the name (an avatar to the name 8); the name to the chevron
    case headerKindGap
    /// 2.3: the star to the kind glyph or avatar; the kind to the name (an avatar to the name 8); the name to the chevron
    case headerNameGap
    /// 2.3: the star to the kind glyph or avatar; the kind to the name (an avatar to the name 8); the name to the chevron
    case headerChevronGap
    /// 2.3: the chevron (or name) to the badge slot; the badge slot to the topic, and the topic to the capsules
    case headerBadgeGap
    /// 2.3: the chevron (or name) to the badge slot; the badge slot to the topic, and the topic to the capsules
    case headerTopicGap
    /// 2.3: between the header's buttons (C35): Slack's `p-view_header__actions--gap-6px`
    case headerCapsuleGap
    /// 2.3: between header tabs; a tab's symbol to its label; the tab dot or count 4 after the label
    case tabGap
    /// 2.3: between header tabs; a tab's symbol to its label; the tab dot or count 4 after the label
    case tabSymbolGap
    /// 2.3: the hover bar's top above the row's top (8 inside the row on the first row under the header); its trailing edge inside the card's trailing edge
    case hoverBarRise
    /// 2.3: the hover bar's top above the row's top (8 inside the row on the first row under the header); its trailing edge inside the card's trailing edge
    case hoverBarInset
    /// 2.3: the header's hard edge to the jump pills and the sticky date pill; pills 8 apart
    case jumpPillTop
    /// 2.3: the composer to both sides of its card, in line with the messages' avatars as Slack's box is (3.11.0)
    case composerSideInset
    /// 2.3: the composer's bottom edge to the card's bottom edge, Slack's (3.11.0)
    case composerBottom
    /// 2.3: the typing strip's bottom edge on the card's bottom edge, the strip starting under the composer; the typing line from the composer's leading edge, the new-line hint ending at its trailing edge (3.11.0)
    case typingStripBottom
    /// 2.3: the composer's edge to the + circle; Send ends 6 inside the trailing edge (3.11.0)
    case composerInset
    /// 2.3: the bands at the composer's top run edge to edge, stacked with no gap, as Slack's toolbar band does (3.11.0)
    case composerFillInset
    /// 2.3: the newest message's bottom to the composer's top at the newest position
    case historyEndGap
    /// 2.3: tier-3 banners to both card sides, below the header's hairline and above the message list
    case bannerInset
    /// 2.3: the results card's group titles, rows and notes to its sides; result cards 6 apart, inset 14
    case searchContentInset
    /// 2.3: a sheet's content to its edges; buttons 8 apart
    case sheetPadding
    /// 2.3: the Settings window's content width, kept until 3.24 is redrawn
    case formWidth
    /// 2.4: the window with a compact toolbar (square in full screen); the system draws it, Fabric reads it through the container and uses the number only in offscreen renders, which have no window
    case windowCorner
    /// 2.4: Slack's container: the list pane's leading corners and the trailing card's top trailing corner; the trailing card's bottom trailing corner concentric with the window (20 − 4 = 16, minimum 6)
    case cardRadius
    /// 2.4: while `cardGutter` is 0, every card and list pane corner except the leading pane's top leading corner and the trailing card's top trailing corner (which keep `cardRadius`) and the trailing card's bottom trailing corner (which takes the window's 20); in Slack's container every corner two panes share
    case cardRadiusEdge
    /// 2.4: every avatar, monogram and skeleton block
    case avatarRadius
    /// 2.4: the account tile, rail tab tiles, the own avatar in the rail, and their fills; the + is a circle
    case railTileRadius
    /// 2.4: space tiles, Slack's workspace switcher tiles: the photo or monogram and its clip
    case railSpaceTileRadius
    /// 2.4: the chosen space's 2 pt ring, its inner edge 2 pt outside the tile, concentric with it
    case railRingRadius
    /// 2.4: hover, selection and drop pills of list rows; list header buttons and the scope button
    case listPillRadius
    /// 2.4: a section heading's hover plate and its buttons' plates, as Slack's section headings round theirs
    case listSectionRadius
    /// 2.4: a section's drop-target block, inset 4
    case dropTargetRadius
    /// 2.4: the hover fills of the header's bare buttons (the star, the bell, Find and More) and of its title button
    case headerButtonRadius
    /// 2.4: the 2 pt selected-tab underline
    case tabUnderlineRadius
    /// 2.4: the composer, the inline editor and the join and replacement bars, at every height
    case composerRadius
    /// 2.4: the bands inside the composer, square, clipped by the box's corners
    case composerFillRadius
    /// 2.4: hover and pressed fills of the hover bar's 32 pt cells, rounded squares 2 pt inside each cell (Slack's)
    case hoverCellRadius
    /// 2.4: images, video, file cards, link previews, polls and photo-group cells, with their 1 pt `hairline` edge
    case mediaRadius
    /// 2.4: code blocks; poll option rows; the replies bar's hover fill; picker cell fills
    case codeRadius
    /// 2.4: inline code and mention pills
    case inlineRadius
    /// 2.4: search match backgrounds on the matched words
    case matchRadius
    /// 2.4: a reply quote's 40 pt media thumbnail
    case quoteThumbnailRadius
    /// 2.4: message result cards
    case searchCardRadius
    /// 2.4: conversation result tiles; file result tiles
    case searchTileRadius
    /// 2.4: tier-3 banners, content cards inside sheets, the QR card, the verification emoji tiles
    case bannerRadius
    /// 2.4: the 36 pt tile of a local notice band
    case localNoticeTileRadius
    /// 2.4: skeleton bars (8 pt tall)
    case skeletonBarRadius
    /// 2.4: the 2 pt focus ring Fabric draws around a keyboard-selected row, inset 2 pt
    case focusRadius
    /// 2.4: the call window's self view
    case selfViewRadius
    /// 2.5: the frame is autosaved (ES 1.8.10); 3.3's `minimumWindowIs760By480`
    case windowDefault
    /// 2.5: the rail (70), which holds the spaces, and the conversation card at its minimum (400): narrower windows show an open right card in the conversation card's place, then collapse the list pane (3.3.3); the height 480
    case windowMinimum
    /// 2.5: below it the shell goes edge to edge (2.9.12) and search results replace the conversation
    case narrowWidth
    /// 2.5: below it, opening the right card collapses the list pane (3.3.3's `rightCardCollapsesListPaneBelow1100`)
    case listCollapseWidth
    /// 2.5: the window's `.unifiedCompact` toolbar; the field shows under its transparent band
    case toolbarBand
    /// 2.5: every control in the band: Back, Forward, the search field, Help, the in-call item
    case toolbarItem
    /// 2.5: Back's leading edge at the least, from the window's leading edge, clear of the traffic lights
    case bandArrowsFloor
    /// 2.5: Help's centre before the window's trailing edge
    case bandHelpTrailing
    /// 2.5: plain 28 pt arrows, their centres 32 apart, Forward's 25 before the search field
    case backForward
    /// 2.5: the band's search field from the conversation's leading edge: half the room to the window's trailing edge, within these bounds; 28 high with 6 corners
    case searchFieldWidth
    /// 2.5: on the field, outside the sidebar split item; every tile centred on x 35, as Slack's 70 px tab rail
    case railWidth
    /// 2.5: the account tile, tab tiles, the + circle and the own avatar
    case railTile
    /// 2.5: a space tile in the rail under the tabs: smaller than the tab tiles, so the labelled tabs lead
    case railSpaceTile
    /// 2.5: tab tiles at y 106, 174 and 242; tile 36, gap 3, an 11 pt label line, then the next tile
    case railTabPitch
    /// 2.5: space tiles centred half a pitch into a region of whole pitches under the hairline, so no tile is cut at rest; scrolling under the fixed tabs with no scroller
    case railSpacePitch
    /// 2.5: its centre 2 pt inside the tile's top trailing corner on each axis, with a 2 pt cut-out
    case railBadge
    /// 2.5: at the same place as the badge
    case railDot
    /// 2.5: the chosen space's ring, its inner edge 2 outside the tile
    case railRing
    /// 2.5: the sidebar opens at Slack's width for the window (`MainSplitViewController.listWidth(forWindowWidth:)`), 260 pt
    /// before a window is known, and shares Slack's 181 to 451 pt resize range across views, its rims included.
    case listWidth
    /// 2.5: the header's title and topic with a space's topic, and without one
    case listHeader
    /// 2.5: Filter and New Message, as Slack's 28 px header icon buttons
    case listHeaderButton
    /// 2.5: compact rows, section headers, the "N more" row
    case listRowPitch
    /// 2.5: the hover, selection and drop pill, the row's full height, as Slack's adjacent selected and hovered rows
    case listPill
    /// 2.5: DMs and people rows, the count tile
    case listRowAvatar
    /// 2.5: `number` and `lock` in the glyph column
    case listRoomGlyph
    /// 2.5: the trailing slot's glyphs
    case listTrailingGlyph
    /// 2.5: the count and mention pills
    case listCountPill
    /// 2.5: the unread dot under Differentiate Without Color and the hollow dot; the invitation dot
    case unreadDot
    /// 2.5: the unread dot under Differentiate Without Color and the hollow dot; the invitation dot
    case invitationDot
    /// 2.5: standard density and the DMs view; text from x 62
    case standardRow
    /// 2.5: the Mentions view
    case mentionsRow
    /// 2.5: an icon-only row's pill holding a 20 pt avatar or glyph
    case iconOnlyPill
    /// 2.5: at most two lines, then "N more…"
    case healthLine
    /// 2.5: glass, 8 above the top health line
    case unreadMentionsCapsule
    /// 2.5: its centre 0.3 of its diameter inside the avatar's bottom trailing corner; away is a ring (1.5 pt, 2 pt above 24);
    /// Slack's 5.4 px dot on the sidebar's 16 px avatars
    case presenceDot
    /// 2.5: the server notices seal, a room's space, the account tile's second account (14 pt)
    case cornerBadge
    /// 2.5: the conversation card's minimum width
    case contentMinimum
    /// 2.5: the default and minimum widths of the right card [C54, S13].
    case rightCardWidth
    /// 2.5: the results card beside the chosen conversation
    case searchResultsWidth
    /// 2.5: the conversation header and every card header with tabs (search results, search preview): Slack's title row and tab row; the hard scroll edge sits at 87; the right card's header is the title row and the hairline
    case headerHeight
    /// 2.5: the plain favourite button at x 18
    case headerStar
    /// 2.5: the facepile and call split buttons, Slack's outlined boxes 28 high with 8 corners and a 1 pt `headerButtonEdge`; the star, the bell, Find and More are bare 28 pt buttons
    case headerCapsule
    /// 2.5: three at most, each overlapping the previous by 5
    case facepileAvatar
    /// 2.5: a one-to-one conversation's avatar, or a group's member stack, in the title row
    case headerKindAvatar
    /// 2.5: 6 leading and 8 trailing padding
    case notEncryptedBadge
    /// 2.5: the selected tab, under its symbol and label, on the hairline
    case tabUnderline
    /// 2.5: the Threads tab's unread dot; the replies bar's unread dot
    case tabDot
    /// 2.5: the avatar column of every message row at every text size
    case messageAvatar
    /// 2.5: the text column ends at the smaller of this limit and 20 before the card's trailing edge (C40)
    case readableMeasure
    /// 2.5: media fit inside at the aspect the event reserves (ES 1.5.5), never upscaled
    case mediaBox
    /// 2.5:
    case fileCard
    /// 2.5: unencrypted rooms only (1.3)
    case linkPreview
    /// 2.5:
    case pollCard
    /// 2.5: reply quotes
    case quoteBar
    /// 2.5: reply quotes
    case quoteThumbnail
    /// 2.5: the leading bar of the mention-of-you, open-thread-root and jump-flash tints
    case rowTintBar
    /// 2.5: a code block's copy cell
    case codeCopyButton
    /// 2.5: the pill's height, the Add Reaction pill's height and width, and the box a single emoji centres in
    case reactionPill
    /// 2.5: the thread summary: Slack's 34 pt box, its 24 pt faces 5 pt inside its edge; its hover fill fills the box,
    /// which reaches the text column's end or 600
    case repliesBar
    /// 2.5: the band the thread card's "N replies" divider adds to its root, its count centred in it and overhanging it,
    /// as Slack's separator (`p-threads_flexpane__separator`) runs into the first reply's padding; its rule stops short
    /// of the row's trailing edge
    case threadDivider
    /// 2.5: the not-delivered glyph in the avatar gutter
    case failureGlyph
    /// 2.5: the inline pill on a centred hairline; the sticky pill is glass while scrolling
    case dateDivider
    /// 2.5: the rule from the text column's start to 16 before the trailing edge
    case newLine
    /// 2.5:
    case hoverBar
    /// 2.5: 12 pt symbol, 13 pt label, 12 pt padding
    case jumpPill
    /// 2.5: the composer with one line of text and the formatting bar hidden (Slack's `composer/039`)
    case composerOneRow
    /// 2.5: Slack's `composer/018`; the text always sits over the tool row (3.11.0)
    case composerTwoRow
    /// 2.5:
    case composerNarrow
    /// 2.5: the + in a fill circle; tool and formatting cells, 4 apart; Send, Slack's send half
    case composerPlus
    /// 2.5: the + in a fill circle; tool and formatting cells, 4 apart; Send, Slack's send half
    case composerToolCell
    /// 2.5: the + in a fill circle; tool and formatting cells, 4 apart; Send, Slack's send half
    case composerSend
    /// 2.5: Slack's attached bands and toolbar band, inside the glass
    case composerFillRows
    /// 2.5:
    case typingStrip
    /// 2.5: in the band's avatar column
    case localNoticeTile
    /// 2.5: tier-3 banners under the header
    case banner
    /// 2.5: the docked call bar, solid, the window's full width along its foot under the rail, the list pane and the cards, while the call window is hidden
    case callCapsule
    /// 2.5: the call window
    case callControl
    /// 2.5: the call window
    case callSelfView
    /// 2.5: readers, reactions
    case popoverList
    /// 2.5: "Why?"
    case sentencePopover
    /// 2.5:
    case reactionPicker
    /// 2.5:
    case searchConversationRow
    /// 2.5: message result cards
    case searchResultAvatar
    /// 2.5: the Files tab of results
    case searchFileTile
    /// 2.5: the Files tab of results
    case searchDocumentRow
    /// 2.5: the search field's suggestions
    case suggestionRow
    /// 2.5:
    case serverSearchButton
    /// 2.5: a DM's intro
    case introAvatar
    /// 2.5: the popover from a name
    case profileCard
    /// 2.5: the profile in the right card's slot
    case profilePanelAvatar
    /// 2.5: the account tile's menu items
    case accountMenuAvatar
    /// 2.5: Members in room details
    case memberRow
    /// 2.5: the verification sheet
    case verificationEmojiTile
    /// 2.5:
    case sheetWidth
    /// 2.5: the list's full empty state; the locked page and the store that cannot open
    case listEmptySymbol
    /// 2.5: the list's full empty state; the locked page and the store that cannot open
    case fullPageSymbol
    /// 2.5: after 150 ms of loading, no shimmer
    case skeleton

    /// The values in the order the table writes them.
    package var numbers: [CGFloat] {
        switch self {
        case .space2: [2]
        case .space4: [4]
        case .space6: [6]
        case .space8: [8]
        case .space12: [12]
        case .space16: [16]
        case .space20: [20]
        case .space24: [24]
        case .space32: [32]
        case .cardGutter: [4, 0]
        case .cardSharedInset: [0]
        case .railAccountTop: [8]
        case .railTabTop: [25.5]
        case .railLabelGap: [3]
        case .railSpaceTop: [6]
        case .railSpaceFade: [12]
        case .railCreateFromBottom: [108]
        case .railAvatarFromBottom: [60]
        case .listHeaderLeading: [16]
        case .listHeaderTrailing: [8]
        case .listTitleBaseline: [32]
        case .listSectionGap: [10]
        case .listChevronCentre: [24]
        case .listSectionLabel: [40]
        case .listRowInset: [8]
        case .listPaneRim: [1]
        case .listGlyphColumn: [32, 48]
        case .listNarrowRows: [219, 8]
        case .listTrailingInset: [16]
        case .listTrailingGap: [4]
        case .listSuffixGap: [6]
        case .healthLineBottom: [8]
        case .messageMargin: [20]
        case .avatarToText: [8]
        case .runTop: [4]
        case .runBottom: [4]
        case .continuationTop: [4]
        case .continuationBottom: [4]
        case .nameToTime: [6]
        case .timeToContext: [8]
        case .contextToBadge: [6]
        case .quoteBarGap: [8]
        case .fileNameAbove: [2]
        case .mediaAbove: [4]
        case .blockAbove: [6]
        case .repliesAbove: [0.5]
        case .threadDividerAbove: [10.5]
        case .reactionsAbove: [5]
        case .reactionsBelow: [4]
        case .reactionGap: [4]
        case .reactionPadding: [8]
        case .repliersGap: [4]
        case .repliesGap: [8]
        case .repliesCountGap: [7]
        case .codePadding: [8, 10]
        case .cardPadding: [12]
        case .systemRowGap: [4, 4, 24]
        case .introInsets: [20, 12]
        case .headerLeading: [18]
        case .headerTrailing: [12]
        case .headerKindGap: [10]
        case .headerNameGap: [6, 8]
        case .headerChevronGap: [4]
        case .headerBadgeGap: [6]
        case .headerTopicGap: [12]
        case .headerCapsuleGap: [6]
        case .tabGap: [20]
        case .tabSymbolGap: [6]
        case .hoverBarRise: [16]
        case .hoverBarInset: [18]
        case .jumpPillTop: [8]
        case .composerSideInset: [20]
        case .composerBottom: [20]
        case .typingStripBottom: [0]
        case .composerInset: [9]
        case .composerFillInset: [0]
        case .historyEndGap: [10]
        case .bannerInset: [8]
        case .searchContentInset: [18]
        case .sheetPadding: [24]
        case .formWidth: [600]
        case .windowCorner: [20]
        case .cardRadius: [12]
        case .cardRadiusEdge: [0]
        case .avatarRadius: PersonPictureTokens.avatarRadius
        case .railTileRadius: [9]
        case .railSpaceTileRadius: [8]
        case .railRingRadius: [12]
        case .listPillRadius: [6, 8]
        case .listSectionRadius: [4]
        case .dropTargetRadius: [8]
        case .headerButtonRadius: [6]
        case .tabUnderlineRadius: [1]
        case .composerRadius: [8]
        case .composerFillRadius: [0]
        case .hoverCellRadius: [6]
        case .mediaRadius: [8]
        case .codeRadius: [6]
        case .inlineRadius: [3]
        case .matchRadius: [3]
        case .quoteThumbnailRadius: [4]
        case .searchCardRadius: [10]
        case .searchTileRadius: [8]
        case .bannerRadius: [12]
        case .localNoticeTileRadius: [8]
        case .skeletonBarRadius: [4]
        case .focusRadius: [6]
        case .selfViewRadius: [10]
        case .windowDefault: [1280, 800]
        case .windowMinimum: [470, 480]
        case .narrowWidth: [980]
        case .listCollapseWidth: [1100]
        case .toolbarBand: [40]
        case .toolbarItem: [28]
        case .bandArrowsFloor: [84]
        case .bandHelpTrailing: [21]
        case .backForward: [28, 32, 25]
        case .searchFieldWidth: [200, 1000]
        case .railWidth: [70]
        case .railTile: [36]
        case .railSpaceTile: [32]
        case .railTabPitch: [68]
        case .railSpacePitch: [44]
        case .railBadge: [17, 17, 5]
        case .railDot: [10]
        case .railRing: [2]
        case .listWidth: [260, 181, 451]
        case .listHeader: [66, 50]
        case .listHeaderButton: [28, 28]
        case .listRowPitch: [28, 24, 32]
        case .listPill: [28, 28, 16]
        case .listRowAvatar: [16, 14, 20]
        case .listRoomGlyph: [14.5, 13, 16.5]
        case .listTrailingGlyph: [14, 12, 16]
        case .listCountPill: [18, 25, 7, 16, 20]
        case .unreadDot: [6]
        case .invitationDot: [8]
        case .standardRow: [64, 36, 56, 32, 72, 40]
        case .mentionsRow: [76, 28]
        case .iconOnlyPill: [40]
        case .healthLine: [28, 36]
        case .unreadMentionsCapsule: [28]
        case .presenceDot: [5.5, 16, 7, 18, 8, 20, 9, 24, 10, 28, 11, 32, 12, 36, 13, 40, 18, 72, 22, 96]
        case .cornerBadge: [40, 10]
        case .contentMinimum: [400]
        case .rightCardWidth: [400, 320]
        case .searchResultsWidth: [2, 400, 600]
        case .headerHeight: [87, 50, 36, 1]
        case .headerStar: [28, 28]
        case .headerCapsule: [28, 28, 8]
        case .facepileAvatar: [20]
        case .headerKindAvatar: [24]
        case .notEncryptedBadge: [20]
        case .tabUnderline: [2]
        case .tabDot: [6]
        case .messageAvatar: [36]
        case .readableMeasure: [820]
        case .mediaBox: [360, 360, 48, 48]
        case .fileCard: [360, 60, 40]
        case .linkPreview: [420, 220, 80]
        case .pollCard: [420, 32, 4]
        case .quoteBar: [4]
        case .quoteThumbnail: [40]
        case .rowTintBar: [3]
        case .codeCopyButton: [24]
        case .reactionPill: [24, 24, 34, 16]
        case .repliesBar: [34, 24]
        case .threadDivider: [13, 22]
        case .failureGlyph: [16]
        case .dateDivider: [40, 30, 24]
        case .newLine: [1]
        case .hoverBar: [40, 32, 1, 16]
        case .jumpPill: [TranscriptOverlayMetrics.unreadHeight]
        case .composerOneRow: [80]
        case .composerTwoRow: [118, 22, 40]
        case .composerNarrow: [480]
        case .composerPlus: [28]
        case .composerToolCell: [28, 28]
        case .composerSend: [32, 28]
        case .composerFillRows: [48, 36, 36, 39]
        case .typingStrip: [16]
        case .localNoticeTile: [36]
        case .banner: [16, 20]
        case .callCapsule: [56]
        case .callControl: [44]
        case .callSelfView: [200, 125]
        case .popoverList: [300, 420, 36, 28, 20]
        case .sentencePopover: [280, 14]
        case .reactionPicker: [361, 480, 41, 37, 33, 9, 22, 52]
        case .searchConversationRow: [46, 32]
        case .searchResultAvatar: [28]
        case .searchFileTile: [96]
        case .searchDocumentRow: [52]
        case .suggestionRow: [32, 20, 64]
        case .serverSearchButton: [34]
        case .introAvatar: [72]
        case .profileCard: [320, 72]
        case .profilePanelAvatar: [96]
        case .accountMenuAvatar: [28]
        case .memberRow: [48, 36]
        case .verificationEmojiTile: [64]
        case .sheetWidth: [420, 520, 640]
        case .listEmptySymbol: [28]
        case .fullPageSymbol: [48]
        case .skeleton: [8, 10]
        }
    }

    /// What the token follows: 2.3's "× s" column (transcript or list); 2.4 and 2.5 tokens give their list values in
    /// the numbers and are otherwise fixed.
    package var scaling: MetricScaling {
        switch self {
        case .runTop, .runBottom, .continuationTop, .continuationBottom, .nameToTime, .timeToContext, .contextToBadge, .quoteBarGap, .fileNameAbove, .mediaAbove, .blockAbove, .repliesAbove, .threadDividerAbove, .reactionsAbove, .reactionsBelow, .reactionGap, .reactionPadding, .repliersGap, .repliesGap, .repliesCountGap, .codePadding, .cardPadding, .systemRowGap: .transcript
        case .listSectionGap: .list
        default: .fixed
        }
    }
}
