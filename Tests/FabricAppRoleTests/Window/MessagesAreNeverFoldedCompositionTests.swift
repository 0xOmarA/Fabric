import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricTextLayout
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// A message is never folded where it is read in place (the owner, 2026-11-24, DECISIONS "Folding"): in the Messages
/// tab, the thread panel, a card of the Threads tab and Pins it shows whole, however long; "Show More" stays only where a
/// list shows excerpts of messages that live elsewhere, as the search results page.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MessagesAreNeverFoldedCompositionTests {
    /// The room.
    nonisolated static let room = try! RoomId("!room0:fabric.test")
    /// The long message: a thread root, pinned.
    nonisolated static let long = try! EventId("$long:fabric.test")
    /// Its lines.
    nonisolated static let lines = (1...60).map { "Paragraph line \($0) of the long note about the plan" }
    /// The room's server thread list.
    static let threadsPath = "/_matrix/client/v1/rooms/!room0:fabric.test/threads"

    /// The 60-line message in the Messages tab, the thread panel, a Threads tab card and Pins: in each its row offers no
    /// "Show More", its text view holds every line of the text and its row is at least as tall as the text.
    @Test func aLongMessageShowsWholeWhereverItIsRead() async throws {
        // Arrange
        let open = try await Self.launch()
        let window = open.window
        let id = TimelineRowID.item(.event(Self.long))

        // Act
        try await open.showRoomWithRows(Self.room)
        let messagesRow = await Self.settledRow(open) { Self.row(id, in: window.timeline) }
        let messages = Self.faults(of: messagesRow)
        window.openThread(Self.long, in: TimelineKey(account: open.account.key, room: Self.room, thread: .main))
        let panelRow = await Self.settledRow(open) { Self.row(id, in: window.threadCard.timeline) }
        let panel = Self.faults(of: panelRow)
        window.perform(.threads)
        let cardRow = await Self.settledRow(open) {
            guard let list = window.threadsTab, let index = list.rows.firstIndex(where: { $0.item?.id == id }) else {
                return nil
            }
            list.view.layoutSubtreeIfNeeded()
            return (list.table.rowView(atRow: index, makeIfNecessary: true) as? TimelineRowView).map { ($0, list.table.rect(ofRow: index).height) }
        }
        let card = Self.faults(of: cardRow)
        let pinsTab = try #require(window.header.tabs.first { $0.accessibilityLabel() == L10n.headerTabPins() })
        // The press creates the Pins controller. Its text preparation must belong to the
        // scene's activity so the manual clock cannot declare rest while the row is typesetting.
        await open.scene.settled { _ = pinsTab.accessibilityPerformPress() }
        let pinRow = await Self.settledRow(open) {
            window.pinsTab?.view.layoutSubtreeIfNeeded()
            return window.pinsTab?.shownCards.first { $0.row.item?.id == id }.map { ($0.row, $0.row.frame.height) }
        }
        let pin = Self.faults(of: pinRow)
        await open.close()

        // Assert
        #expect(messages.isEmpty, "Messages tab: \(messages)")
        #expect(panel.isEmpty, "thread panel: \(panel)")
        #expect(card.isEmpty, "Threads tab card: \(card)")
        #expect(pin.isEmpty, "Pins: \(pin)")
    }

    /// The same message as a search result is an excerpt of a message that lives in its conversation: the card cuts it
    /// and offers "Show More".
    @Test func theSameMessageFoldsInTheSearchResults() async throws {
        // Arrange
        let open = try await OpenWindow.launch(
            rooms: 1, messages: 0, extra: [Self.longMessage], state: [0: SearchPageWindowTests.privateRooms[0] ?? []], time: ManualTimeSource())
        await open.commandsSettled()
        open.session.showNoRoom()
        let window = try #require(open.window.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        let corpus = try SearchPageWindowTests.corpus(rooms: [Self.room], messages: [(Self.long, Self.room, Self.lines.joined(separator: "\n"))])

        // Act
        let page = try await SearchPageWindowTests.usePage(in: open, corpus: corpus, query: "plan") { page in
            guard let card = page.cards.first, card.drawsRow, card.row.textView.text != nil else {
                return false
            }
            card.layoutSubtreeIfNeeded()
            return !card.row.frame.isEmpty
        }
        let card = try #require(page.cards.first)
        let offersShowMore = card.folded && card.foldFrame != nil
        let whole = card.whole
        await open.close()

        // Assert
        #expect(offersShowMore)
        #expect(!whole)
    }

    /// Runs frames until `read` finds the row with its text prepared and laid out; nil if it never does.
    static func settledRow(
        _ open: OpenWindow, sourceLocation: SourceLocation = #_sourceLocation,
        _ read: @escaping @MainActor () -> (TimelineRowView, CGFloat)?
    ) async -> (TimelineRowView, CGFloat)? {
        await open.scene.settle(until: {
            guard let row = read()?.0, row.textView.text != nil else {
                return false
            }
            row.layoutSubtreeIfNeeded()
            return true
        }, sourceLocation: sourceLocation)
        _ = await open.scene.rest()
        return read()
    }

    /// The row of `id` in `timeline` and its height, laid out.
    static func row(_ id: TimelineRowID, in timeline: TimelineViewController) -> (TimelineRowView, CGFloat)? {
        guard let index = timeline.displayed.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        timeline.view.layoutSubtreeIfNeeded()
        return (timeline.table.rowView(atRow: index, makeIfNecessary: true) as? TimelineRowView).map { ($0, timeline.table.rect(ofRow: index).height) }
    }

    /// What keeps `shown` from showing the long message whole: no row, a visible "Show More", fewer than 60 lines, a text
    /// view or a row shorter than the text.
    static func faults(of shown: (TimelineRowView, CGFloat)?) -> [String] {
        guard let row = shown?.0, let height = shown?.1, let text = row.textView.text else {
            return ["no row with prepared text"]
        }
        var faults: [String] = []
        let textHeight = CGFloat(text.size.height)
        if Self.views(in: row).contains(where: { !$0.isHiddenOrHasHiddenAncestor && $0.accessibilityLabel() == L10n.searchPageShowMore() }) {
            faults.append("shows Show More")
        }
        if text.lines.count < lines.count {
            faults.append("\(text.lines.count) lines")
        }
        if row.textView.frame.height < textHeight {
            faults.append("text view \(row.textView.frame.height) under the text's \(textHeight)")
        }
        if height < textHeight {
            faults.append("row \(height) under the text's \(textHeight)")
        }
        return faults
    }

    /// Every view under `view`.
    static func views(in view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + views(in: $0) }
    }

    /// Launches over the room holding the long message as Alice's thread root with one reply, pinned, with an empty
    /// server thread list.
    static func launch() async throws -> OpenWindow {
        let reply = SceneMessage(
            room: room, id: "$long-reply:fabric.test", type: "m.room.message", content: ThreadRootFetchCompositionTests.threadReply("read it", to: long),
            timestamp: 1_700_000_300_000)
        let state = [PinsCompositionTests.moderator, PinsCompositionTests.pins(#"["$long:fabric.test"]"#)]
        let open = try await OpenWindow.launch(rooms: 1, extra: [longMessage, reply], state: [0: state]) { scene, _ in
            scene.transport.answer(.get, Self.threadsPath, status: 200, body: #"{"chunk":[]}"#)
        }
        await open.waitUntilOwned()
        return open
    }

    /// Alice's long message.
    static var longMessage: SceneMessage {
        let body = lines.joined(separator: "\\n")
        return SceneMessage(room: room, id: long.rawValue, type: "m.room.message", content: #"{"msgtype":"m.text","body":"\#(body)"}"#, timestamp: 1_700_000_200_000)
    }
}
