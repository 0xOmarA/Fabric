import AppKit
import FabricComponents
import Testing

/// The Threads tab gallery covers the painted card, its four visible parts and the spacer.
@MainActor
struct ThreadListChromeGalleryTests {
    /// A card shows the host's box at rest under its press target, or hosts the live editor, in the same measured box.
    @Test(arguments: Part.allCases, ComponentGalleryAppearance.allCases)
    func theThreadCardFitsItsCurrentPart(part: Part, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let colours = DetailsGalleryPictures.palette(appearance)
        let rest = ThreadReplyRestButton(label: "Reply in thread")
        let look = NSTextField(labelWithString: "Reply to thread…")
        look.textColor = colours.ink.withAlphaComponent(0.7)
        let row = ThreadCardRowFace(
            titleFont: .boldSystemFont(ofSize: 15), titleInk: colours.ink, peopleFont: .systemFont(ofSize: 13), peopleInk: colours.ink.withAlphaComponent(0.7),
            linkLeading: 56, linkInk: colours.ink, reply: rest, fieldInset: 20, editorInsets: NSEdgeInsets())
        let live = NSTextField(string: "A reply")
        live.textColor = colours.ink
        live.backgroundColor = colours.card
        row.restingLook = look
        var opened = 0
        row.onMore = { opened += 1 }
        row.showHeading(part == .heading ? ("Design Review", "Mara Avery and you") : nil, more: part == .more ? "Show 3 more replies" : nil)
        row.showReply(part == .editing ? live : nil, press: part == .resting ? { opened += 1 } : nil)

        // Act
        let size = CGSize(width: 360, height: Self.fieldHeight + ThreadCardReplyMetrics.topGap + ThreadCardReplyMetrics.bottomGap)
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            DetailsGalleryPictures.card(row, size: size, appearance: appearance)
        })
        try DetailsGalleryPictures.write(bitmap, named: "threads-card-\(part)", appearance: appearance)
        if part == .resting, let action = rest.action { _ = rest.sendAction(action, to: rest.target) }

        // Assert
        #expect(bitmap.pixelsWide == 720)
        #expect(rest.isHidden == (part != .resting))
        #expect(look.isHidden == (part != .resting))
        #expect(rest.frame.size == CGSize(width: 320, height: Self.fieldHeight))
        #expect(look.frame == rest.frame)
        #expect(row.subviews.contains { $0 === live } == (part == .editing))
        #expect(opened == (part == .resting ? 1 : 0))
        if part == .editing { #expect(live.frame == rest.frame) }
        if part == .heading { #expect(row.spokenHeading == "Design Review, Mara Avery and you") }
    }

    /// The shared card paint can read the natural boundaries of the native table's rows.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func theCardAndUnreadBandFollowTheTable(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let rows = GalleryRows()
        let colours = DetailsGalleryPictures.palette(appearance)
        let palette = ActivityCard.Palette(fill: colours.card, border: colours.rule, hover: .clear,
                                           selection: .clear, focus: .clear, unread: .systemBlue.withAlphaComponent(0.18))
        let table = ThreadCardsTable(palette: { palette })
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("thread"))
        column.width = 360
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.rowHeight = 24
        table.intercellSpacing = .zero
        table.dataSource = rows
        table.cardSpans = { [0...2] }
        table.unreadSpans = { [2...2] }
        table.reloadData()

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 360, height: 100), appearance: appearance) { _ in table })
        try DetailsGalleryPictures.write(bitmap, named: "threads-card-table", appearance: appearance)

        // Assert
        #expect(table.numberOfRows == 3)
        #expect(table.rect(ofRow: 2).size == CGSize(width: 360, height: 24))
        #expect(bitmap.pixelsHigh == 200)
    }

    /// The height of the reply field the gallery's card gives its box.
    static let fieldHeight: CGFloat = 44

    /// The distinct chrome compositions the app reuses in every card.
    enum Part: CaseIterable, Sendable {
        /// Conversation and participants.
        case heading
        /// Show more replies.
        case more
        /// The host's box at rest under its press target.
        case resting
        /// Mounted native composer.
        case editing
        /// End cap or space between cards.
        case spacer
    }

    /// A static data source gives the painter three ordinary rows.
    @MainActor
    private final class GalleryRows: NSObject, NSTableViewDataSource {
        /// The row count used to place the unread band beneath the final row.
        func numberOfRows(in tableView: NSTableView) -> Int { 3 }

        /// Leaves the native cells empty so only the card field is visible in the gallery.
        func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? { nil }
    }
}
