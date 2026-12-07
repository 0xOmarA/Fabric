package import QuartzCore

/// The geometry of the results page (DESIGN.md 3.6.3, C64).
nonisolated package enum SearchPageMetrics {
    /// Width below which unused quick filters move into the Filters menu.
    static let compactFiltersWidth: CGFloat = 700
    /// The title row's height.
    package static let titleRow: CGFloat = 48
    /// The padding a label keeps before its words, which its frame starts ahead of the ink by.
    package static let labelPadding: CGFloat = 2
    /// The title label's top in the title row.
    package static let titleTop: CGFloat = 16.5
    /// The space between the header’s control rows.
    package static let rowTop: CGFloat = 8
    /// A chip's height.
    package static let chipHeight: CGFloat = 28
    /// A chip's corner radius.
    package static let chipRadius: CGFloat = 8
    /// A chip's padding before its glyph, inside the edge.
    package static let chipPadding: CGFloat = 9
    /// A chip's padding after its words, inside the edge.
    static let chipTrailing: CGFloat = 9
    /// A chip's padding after its caret, inside the edge.
    static let chipMarkTrailing: CGFloat = 5
    /// The symbol in the leading slot of a chip.
    static let chipSymbolSide: CGFloat = 16
    /// The separation between that symbol and the title.
    static let chipSymbolGap: CGFloat = 6
    /// The More chip's separation between its glyph and its words.
    static let moreSymbolGap: CGFloat = 4
    /// The chevron or remove symbol at the trailing edge.
    static let chipTrailingSide: CGFloat = 16
    /// The kind chip's padding before its glyph, its glyph and the gap after it.
    static let kindChip = (padding: CGFloat(13), symbol: CGFloat(15), gap: CGFloat(8))
    /// The separation before the chevron.
    static let chipMenuGap: CGFloat = 4
    /// The separation before the remove symbol.
    static let chipRemoveGap: CGFloat = 6
    /// The centred edge stroke.
    static let chipStroke: CGFloat = 1
    /// The chip's words and count.
    static let chipFontSize: CGFloat = 13
    /// The space between chips.
    package static let chipGap: CGFloat = 8
    /// The space between wrapped lines of chips.
    package static let chipLineGap: CGFloat = 6
    /// The divider's height and the space either side of it.
    package static let divider = (height: CGFloat(24), side: CGFloat(12))
    /// The thin line between inline filter groups.
    static let filterDividerStroke: CGFloat = 1
    /// The rounded facet panel backing.
    static let facetRadius: CGFloat = 8
    /// The separation between the picker and its opening chip.
    static let facetAnchorGap: CGFloat = 4
    /// Clear space after the fixed picker field and at the bottom of its rows.
    static let facetRowsTop: CGFloat = 6
    /// Padding below the last choice.
    static let facetBottom: CGFloat = 8
    /// The held row rounds its corners inside the facet panel.
    static let facetHeldRadius: CGFloat = 4
    /// The facet's regular entry and semibold section labels.
    static let facetEntryFont: CGFloat = 13
    /// The facet's section captions.
    static let facetSectionFont: CGFloat = 12
    /// The regular text naming a choice in the facet list.
    static let facetNameFont: CGFloat = 13.5
    /// The secondary account or room address in suggestions and facet choices.
    static let identityFont: CGFloat = 12
    /// Vertical inset around the text of a facet choice.
    static let choiceAddressGap: CGFloat = 6
    /// A Files result row's height (DESIGN 3.6.3).
    static let fileRowHeight: CGFloat = 52
    /// The space under a Files result row.
    static let fileRowGap: CGFloat = 6
    /// A Conversations or People result row's height.
    static let otherRowHeight: CGFloat = 46
    /// The inset after the choice name or its address.
    static let facetTrailingInset: CGFloat = 12
    /// Clear Filters sits on the chip's optical centre line.
    package static let clearHeight: CGFloat = 18
    /// The gap before the word or phrase describing the current sort.
    package static let sortLabelGap: CGFloat = 4
    /// The search-in-progress indicator in the metadata row.
    package static let countSpinnerSide: CGFloat = 12
    /// The stroke of the static search arc.
    static let countSpinnerStroke: CGFloat = 1.5
    /// The static search arc occupies three quarters of a turn.
    static let countSpinnerFraction: CGFloat = 0.75
    /// The static search arc's path inset.
    static let countSpinnerInset: CGFloat = 1
    /// The gap after the indicator.
    package static let countSpinnerGap: CGFloat = 6
    /// The space between the filters and the metadata.
    package static let sortTop: CGFloat = 10
    /// The sort line's height.
    package static let sortLine: CGFloat = 24
    /// The count line's height.
    package static let countLine: CGFloat = 19.5
    /// The space between the sort line and the count line.
    package static let countTop: CGFloat = 0
    /// The older-mention note's height.
    package static let metaLine: CGFloat = 17
    /// The space between the count line and the coverage note.
    package static let noteTop: CGFloat = 8
    /// The coverage note's title and action share this point size.
    static let coverageFont: CGFloat = 13
    /// The space above the first result.
    package static let firstResultTop: CGFloat = 8
    /// The warning's outline, gap to its sentence, and offset from the first line.
    static let failureMark = (side: CGFloat(14), gap: CGFloat(5), top: CGFloat(4))
    /// The width of the centred empty or unavailable message column.
    static let stateColumn: CGFloat = 460
    /// A one-line state takes this height; a wrapping failure can take more.
    static let stateLine: CGFloat = 24
    /// The space below the state heading.
    static let stateGap: CGFloat = 4.5
    /// The widest the page's column is, centred in the pane; the title, the row, the lines and the cards share its edges.
    package static let widest: CGFloat = 1_152
    /// The least space each side of the column.
    package static let wideMargin: CGFloat = 24
    /// The space between Custom Range…'s From and To calendars (C-197): the sheet's own 24 pt padding.
    package static let rangeCalendarGap: CGFloat = 24
    /// The space between cards: Slack's 10 at 0.9.
    package static let cardGap: CGFloat = 8
    /// A card's corner radius.
    package static let cardRadius: CGFloat = 12
    /// A file card's corners, as Slack's file card under a result.
    static let fileCardRadius: CGFloat = 12
    /// The least width of the page's menus (sort, More), as Slack's sort menu.
    static let menuWidth: CGFloat = 282
    /// More's card and its submenus, as wide as Slack's filter card.
    static let moreMenuWidth: CGFloat = 240
    /// The side of the glyphs on More's rows.
    static let moreGlyphSide: CGFloat = 16
    /// Where More's card corner stands from the More chip's top-leading corner, as Slack's opens over the chip's foot.
    static func moreMenuOffset(chipHeight: CGFloat) -> CGPoint {
        CGPoint(x: -10, y: chipHeight - 4)
    }
    /// The space between a folded result's last word and its Show more.
    static let foldGap: CGFloat = 4
    /// The empty state's title top under the sort line's top.
    static let emptyBelowSort: CGFloat = 120
    /// Where the sort menu's corner stands from the bottom leading corner of "Sorted by".
    static let sortMenuDrop = CGPoint(x: 1.5, y: -2)
    /// A file card under a result's text, as Slack's: its width and height, the space above the first and between
    /// cards, the lead's inset, the words' leading edge, the name's and second line's tops, the lead's corners, and the
    /// first card's top under the sender's baseline when the message has no text, the hover actions' inset and their More's width.
    static let fileCard = (
        width: CGFloat(300), height: CGFloat(62), gap: CGFloat(8), leadInset: CGFloat(13), wordsX: CGFloat(61), nameTop: CGFloat(10.5),
        nameHeight: CGFloat(18), sharedTop: CGFloat(33), sharedHeight: CGFloat(16), leadRadius: CGFloat(8), belowName: CGFloat(12), actionsInset: CGFloat(12), moreWidth: CGFloat(28))
    /// The result's ordinary outline.
    static let cardStroke: CGFloat = 1
    /// The heavier outline of the selected result.
    static let cardSelectedStroke: CGFloat = 1.5
    /// The status label's pill has the attachment plate's 8 pt corners.
    static let resultBadgeRadius: CGFloat = 8
    /// The status label's semibold body size.
    static let resultBadgeFont: CGFloat = 10.5
    /// A card's top padding, above the avatar: Slack's 16 at 0.9.
    package static let cardPadding: CGFloat = 14
    /// A card's side padding.
    package static let cardSide: CGFloat = 16
    /// The conversation line's height above a card's message.
    package static let contextLine: CGFloat = 18
    /// The space between the conversation line and the message.
    static let contextGap: CGFloat = 2
    /// The conversation mark's side.
    static let contextGlyph: CGFloat = 13
    /// The space after the conversation mark.
    static let contextGlyphGap: CGFloat = 4
    /// The height of the conversation line's words and badges.
    static let contextLabel: CGFloat = 16
    /// The space before a badge of the conversation line.
    static let badgeGap: CGFloat = 6
    /// A badge's width beyond its words.
    static let badgeInset: CGFloat = 12
    /// The space under a card's message or its Show More: the row's own space under its last line makes up the rest of
    /// the card's bottom padding.
    static let resultBottom: CGFloat = 9
    /// A result card's insets: the row inside the edge, the conversation after the name, the date's trailing inset, the
    /// pills under the text and the space under the card's last line.
    package static let card = (
        messageTop: CGFloat(9), messageLeading: CGFloat(1), messageTrailing: CGFloat(17), contextGap: CGFloat(4), glyph: CGFloat(13),
        glyphGap: CGFloat(2), dateTrailing: CGFloat(33), pillsTop: CGFloat(8), pillHeight: CGFloat(24), pillGlyph: CGFloat(14),
        bottom: CGFloat(13), actionsInset: CGFloat(1))
    /// A count pill's padding inside its edge, its glyph-to-count gap, the gap between pills and an emoji's box.
    static let pill = (padding: CGFloat(9), glyphGap: CGFloat(4), gap: CGFloat(8), emoji: CGFloat(20))
    /// The most body lines a card shows before Show More.
    package static let bodyLines = 3
}
