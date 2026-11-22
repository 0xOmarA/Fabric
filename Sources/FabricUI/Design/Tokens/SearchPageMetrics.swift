package import QuartzCore

/// The geometry of the results page (DESIGN.md 3.6.3, C64).
nonisolated package enum SearchPageMetrics {
    /// The title row's height.
    package static let titleRow: CGFloat = 44
    /// The space between the header’s control rows.
    package static let rowTop: CGFloat = 8
    /// A chip's height.
    package static let chipHeight: CGFloat = 28
    /// A chip's corner radius.
    package static let chipRadius: CGFloat = 6
    /// A chip's side padding.
    package static let chipPadding: CGFloat = 10
    /// The symbol in the leading slot of a chip.
    static let chipSymbolSide: CGFloat = 13
    /// The separation between that symbol and the title.
    static let chipSymbolGap: CGFloat = 6
    /// The chevron or remove symbol at the trailing edge.
    static let chipTrailingSide: CGFloat = 9
    /// The separation before the chevron.
    static let chipMenuGap: CGFloat = 5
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
    package static let divider = (height: CGFloat(20), side: CGFloat(8))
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
    /// Horizontal space between a choice name and its secondary address.
    static let identityGap: CGFloat = 6
    /// The inset after the choice name or its address.
    static let facetTrailingInset: CGFloat = 12
    /// Clear Filters sits on the chip's optical centre line.
    package static let clearHeight: CGFloat = 18
    /// The gap before the word or phrase describing the current sort.
    package static let sortLabelGap: CGFloat = 2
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
    /// The space between the sort line and the count line.
    package static let countTop: CGFloat = 4
    /// The sort and count lines' height.
    package static let metaLine: CGFloat = 17
    /// The space between the count line and the coverage note.
    package static let noteTop: CGFloat = 8
    /// The coverage note's title and action share this point size.
    static let coverageFont: CGFloat = 12.5
    /// The space above the first result.
    package static let firstResultTop: CGFloat = 8
    /// The warning's outline, gap to its sentence, and offset from the first line.
    static let failureMark = (side: CGFloat(14), gap: CGFloat(5), top: CGFloat(4))
    /// The width of the centred empty or unavailable message column.
    static let stateColumn: CGFloat = 460
    /// A one-line state takes this height; a wrapping failure can take more.
    static let stateLine: CGFloat = 24
    /// The space below the state heading.
    static let stateGap: CGFloat = 6
    /// The widest the page's column is: Slack's 1,310 at 0.9 (`search/022` and `search/023`, measured 2026-11-16, both
    /// windows about 1,700 wide: cards from x 297 to 1,607 in a pane from 196 to 1,708). The title, the row, the lines
    /// and the cards share the column's edges, as Slack's do.
    package static let widest: CGFloat = 1_180
    /// The least space each side of the column: Slack's 28 in a narrower window (`search/029`) at 0.9.
    package static let wideMargin: CGFloat = 24
    /// The space between cards: Slack's 10 at 0.9.
    package static let cardGap: CGFloat = 9
    /// A card's corner radius.
    package static let cardRadius: CGFloat = 10
    /// The attachment's inset plate uses the smaller corners shown inside C64.
    static let fileCardRadius: CGFloat = 8
    /// The result's ordinary outline.
    static let cardStroke: CGFloat = 1
    /// The heavier outline of the selected result.
    static let cardSelectedStroke: CGFloat = 1.5
    /// The status label's pill has the attachment plate's 8 pt corners.
    static let resultBadgeRadius: CGFloat = 8
    /// The status label's semibold body size.
    static let resultBadgeFont: CGFloat = 10.5
    /// The height of a card placeholder while C38 is waiting.
    static let loadingCardHeight: CGFloat = 72
    /// The avatar placeholder's frame and corners, within the loading card.
    static let loadingAvatar = (frame: CGRect(x: 16, y: 14, width: 28, height: 28), radius: CGFloat(6))
    /// The two rounded lines beside the avatar and their trailing allowance.
    static let loadingLines = (x: CGFloat(54), ys: [CGFloat(18), 36], widths: [CGFloat(210), 420], height: CGFloat(8), radius: CGFloat(4), trailing: CGFloat(16))
    /// A card's top padding, above the avatar: Slack's 16 at 0.9.
    package static let cardPadding: CGFloat = 14
    /// A card's bottom padding, under its last line: Slack's 17 at 0.9.
    package static let cardBottom: CGFloat = 15
    /// A card's side padding.
    package static let cardSide: CGFloat = 16
    /// The sender's avatar: Slack's 40 at 0.9.
    package static let avatar: CGFloat = 36
    /// The space between the avatar and the text.
    package static let avatarGap: CGFloat = 10
    /// The name line's height.
    package static let nameLine: CGFloat = 18
    /// The space between the name line and the body: the name's line to the body's first is 22, Slack's 24 at 0.9.
    package static let bodyTop: CGFloat = 1
    /// The body's line height.
    package static let bodyLine: CGFloat = 19
    /// The most body lines a card shows before Show More.
    package static let bodyLines = 3
    /// The space above the files and the replies line.
    package static let attachmentTop: CGFloat = 8
    /// A file card's height.
    package static let fileCard: CGFloat = 52
    /// A file preview can grow to this width on either a one- or two-column row.
    static let fileCardMaxWidth: CGFloat = 360
}
