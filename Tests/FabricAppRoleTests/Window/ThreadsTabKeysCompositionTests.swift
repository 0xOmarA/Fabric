import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The Threads tab's keys in the production window (R8): with two threads whose replies the account has not read,
/// the arrow keys move the selection over every message row of both cards and send nothing (no receipt, read marker or
/// typing notice) and mark no thread read; ⌥↓ selects the next card's root and ⌥↑ the previous one; Return opens the
/// selected card's thread in the thread panel. The key events are handed to the table, never posted to the screen.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThreadsTabKeysCompositionTests {
    static let room = try! RoomId("!room0:fabric.test")
    /// The older thread's root, and the newer one's.
    static let older = try! EventId("$older:fabric.test")
    static let newer = try! EventId("$newer:fabric.test")

    @Test func arrowsSendNothingOptionArrowsMoveBetweenCardsAndReturnOpensTheThread() async throws {
        let open = try await Self.launch()
        try await open.showRoomWithRows(open.rooms[0])
        open.window.perform(.threads)
        await open.scene.settle {
            let roots = open.window.threadsTab?.cardRoots ?? []
            return roots.count == 2
        }
        let tab = try #require(open.window.threadsTab)
        tab.view.layoutSubtreeIfNeeded()
        let roots = tab.cardRoots
        let unreadBefore = tab.displayed.map(\.unread)
        let sentBefore = Self.seenByOthers(in: open)
        let window = try #require(open.window.window)
        try #require(window.makeFirstResponder(tab.table))
        tab.table.keyDown(with: try Self.key(125))
        let chosen = try #require(tab.table.rowView(atRow: roots[0], makeIfNecessary: true) as? TimelineRowView)
        #expect(chosen.isSelected && chosen.tableKeyboardFocus == .focused)
        try #require(window.makeFirstResponder(nil))
        #expect(chosen.tableKeyboardFocus == .unfocused)
        try #require(window.makeFirstResponder(tab.table))
        #expect(chosen.isSelected && chosen.tableKeyboardFocus == .focused)

        var passed: [Int] = [tab.table.selectedRow]
        for _ in 0..<(tab.rows.count + 2) {
            tab.table.keyDown(with: try Self.key(125))
            passed.append(tab.table.selectedRow)
        }
        await open.scene.settled { }
        let sentAfterArrows = Self.seenByOthers(in: open)
        let unreadAfter = tab.displayed.map(\.unread)
        tab.table.selectRowIndexes(IndexSet(integer: roots[0]), byExtendingSelection: false)
        tab.table.keyDown(with: try Self.key(125, option: true))
        let afterNext = tab.table.selectedRow
        tab.table.keyDown(with: try Self.key(126, option: true))
        let afterPrevious = tab.table.selectedRow
        let first = tab.rows[roots[0]].id.root
        tab.table.keyDown(with: try Self.key(36))
        await open.scene.settle { open.window.threadCard.timeline.displayed.contains { $0.id == .item(.event(first)) } }
        let opened = open.window.threadCard.timeline.displayed.contains { $0.id == .item(.event(first)) }
        await open.close()

        #expect(Set(passed).isSuperset(of: roots), "the arrows passed over \(passed), the roots are at \(roots)")
        #expect(sentAfterArrows == sentBefore)
        #expect(unreadAfter == unreadBefore)
        #expect(afterNext == roots[1])
        #expect(afterPrevious == roots[0])
        #expect(opened)
    }

    /// A key-down event of `code`, with ⌥ when `option`, for the table's window (never posted).
    static func key(_ code: UInt16, option: Bool = false) throws -> NSEvent {
        let characters =
            switch code {
            case 36: "\r"
            case 125: String(UnicodeScalar(NSDownArrowFunctionKey)!)
            default: String(UnicodeScalar(NSUpArrowFunctionKey)!)
            }
        return try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: option ? [.option] : [], timestamp: 0, windowNumber: 0, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    /// One room holding two threads from Alice, each a root with two replies the account has not read, the newer thread's
    /// replies later than the older one's.
    static func launch() async throws -> OpenWindow {
        let relation = { (root: EventId) in
            #""m.relates_to":{"rel_type":"m.thread","event_id":"\#(root.rawValue)","is_falling_back":true,"m.in_reply_to":{"event_id":"\#(root.rawValue)"}}"#
        }
        let messages = [
            SceneMessage.text(older.rawValue, in: room, body: "older thread", at: 1_700_000_100_000),
            SceneMessage(room: room, id: "$older1:fabric.test", type: "m.room.message", content: #"{"msgtype":"m.text","body":"older one",\#(relation(older))}"#, timestamp: 1_700_000_110_000),
            SceneMessage(room: room, id: "$older2:fabric.test", type: "m.room.message", content: #"{"msgtype":"m.text","body":"older two",\#(relation(older))}"#, timestamp: 1_700_000_120_000),
            SceneMessage.text(newer.rawValue, in: room, body: "newer thread", at: 1_700_000_200_000),
            SceneMessage(room: room, id: "$newer1:fabric.test", type: "m.room.message", content: #"{"msgtype":"m.text","body":"newer one",\#(relation(newer))}"#, timestamp: 1_700_000_210_000),
            SceneMessage(room: room, id: "$newer2:fabric.test", type: "m.room.message", content: #"{"msgtype":"m.text","body":"newer two",\#(relation(newer))}"#, timestamp: 1_700_000_220_000),
        ]
        return try await OpenWindow.launch(rooms: 1, extra: messages) { scene, account in
            let live = try [
                ThreadLiveReply(event: EventId("$older1:fabric.test"), root: older), ThreadLiveReply(event: EventId("$older2:fabric.test"), root: older),
                ThreadLiveReply(event: EventId("$newer1:fabric.test"), root: newer), ThreadLiveReply(event: EventId("$newer2:fabric.test"), root: newer),
            ]
            let batch = ThreadLiveBatch(room: room, nextBatch: try SyncToken("s1"), liveGapSequence: 0)
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ThreadOrder.appendLive(live, batch: batch, in: &txn)
            }
        }
    }

    /// What another person could see that the scene's server received: receipts, read markers and typing notices.
    static func seenByOthers(in open: OpenWindow) -> [String] {
        open.scene.transport.paths.filter { $0.contains("/receipt/") || $0.contains("/read_markers") || $0.contains("/typing/") }
    }
}
