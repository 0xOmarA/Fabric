import AppKit
import FabricAppRole
import FabricComponents
import FabricCore
import FabricTestScratchTesting
import FabricUI
import Testing

/// The owner's report of 2026-11-24 on the Threads tab: the active reply box stood 20 pt in from the card's sides, the
/// idle "Reply…" field 8 pt, the avatars 12 pt, and the space under the box changed when it went live. In Slack's Threads
/// view the field has one set of edges: 20 pt in on both sides (`p-threads_footer__input_container`), 4 pt inside the
/// messages' 16 pt gutter, a top that does not move when the field grows into the full message box, and the same space
/// above and below it in both states.
/// A card is laid out idle and live in one window at two widths, and every frame is read in the turn the box goes live.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThreadsTabReplyFieldCompositionTests {
    /// The field's edges, gaps and top are the same idle and live, its sides 4 pt inside the avatars' edge, and the
    /// card's rows below it are in their new places in the same turn (no animated height).
    @Test(arguments: [1200.0, 820.0])
    func theReplyFieldKeepsItsEdgesWhenItGoesLive(width: Double) async throws {
        // Arrange
        let open = try await ThreadsTabCardsCompositionTests.launch()
        let list = try await ThreadsTabCardsCompositionTests.showThreadsTab(open)
        let window = try #require(open.window.window)
        window.setContentSize(NSSize(width: width, height: 800))
        window.layoutIfNeeded()
        _ = await open.scene.rest()
        let root = ThreadsTabCardsCompositionTests.older
        let idle = try Self.card(of: root, in: list, live: false)

        // Act
        list.reply(in: root)
        let live = try Self.card(of: root, in: list, live: true)
        await open.close()

        // Assert
        for card in [idle, live] {
            #expect(abs(card.field.minX - card.avatar.minX - 4) <= 0.5, "field \(card.field), avatar \(card.avatar)")
            #expect(abs((card.width - card.field.maxX) - card.field.minX) <= 0.5, "field \(card.field) in \(card.width)")
            #expect(card.rowsInPlace, "a row view below the field is not where the table puts its row")
        }
        #expect(abs(live.field.minY - idle.field.minY) <= 0.5, "idle \(idle.field), live \(live.field)")
        #expect(abs(live.above - idle.above) <= 0.5, "space above: idle \(idle.above), live \(live.above)")
        #expect(abs(live.below - idle.below) <= 0.5, "space below: idle \(idle.below), live \(live.below)")
        #expect(live.field.height > idle.field.height - 0.5)
    }

    /// What a card's reply field reads, in the table's coordinates.
    struct CardReading {
        /// The field: the resting box, or the live message box's glass.
        let field: CGRect
        /// The last reply's avatar.
        let avatar: CGRect
        /// The card's width (the table's).
        let width: CGFloat
        /// From the last reply's row to the field's top.
        let above: CGFloat
        /// From the field's bottom to the card's bottom edge row.
        let below: CGFloat
        /// Whether the row views from the reply row down stand where the table lays out their rows.
        let rowsInPlace: Bool
    }

    /// Reads the card of `root` now, without waiting for a frame.
    static func card(of root: EventId, in list: ThreadListViewController, live: Bool) throws -> CardReading {
        let table = list.table
        table.layoutSubtreeIfNeeded()
        let reply = try #require(list.rows.firstIndex { $0.id.root == root && $0.id.place == .reply })
        let message = try #require((0..<reply).last { list.rows[$0].item != nil && table.rect(ofRow: $0).height > 2 })
        let replyView = try #require(table.rowView(atRow: reply, makeIfNecessary: true))
        replyView.layoutSubtreeIfNeeded()
        let field: CGRect
        if live {
            list.replySurface.layoutSubtreeIfNeeded()
            field = list.replySurface.glass.convert(list.replySurface.glass.bounds, to: table)
        } else {
            let rest = try #require(Self.views(in: replyView).first { $0 is ThreadReplyRestButton && !$0.isHidden })
            field = rest.convert(rest.bounds, to: table)
        }
        let messageView = try #require(table.rowView(atRow: message, makeIfNecessary: true))
        let avatarView = try #require(Self.views(in: messageView).first { String(describing: type(of: $0)) == "AvatarView" })
        let avatar = avatarView.convert(avatarView.bounds, to: table)
        let inPlace = (reply..<min(reply + 3, table.numberOfRows)).allSatisfy { index in
            table.rowView(atRow: index, makeIfNecessary: false).map { abs($0.frame.minY - table.rect(ofRow: index).minY) <= 0.5 && abs($0.frame.height - table.rect(ofRow: index).height) <= 0.5 } ?? true
        }
        return CardReading(
            field: field, avatar: avatar, width: table.bounds.width, above: field.minY - table.rect(ofRow: message).maxY,
            below: table.rect(ofRow: reply + 1).minY - field.maxY, rowsInPlace: inPlace)
    }

    /// Every view under `view`, depth first.
    static func views(in view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + views(in: $0) }
    }
}
