import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricStrings
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A thread's unread state through the app as it ships (the spec's threaded read receipts, `threading.md`): Bob replies
/// in the thread of Alice's message (she follows it: she wrote its root) from nio while Alice looks at the conversation;
/// the root's replies bar shows the unread dot and "1 new reply", and the header's Threads tab lists the thread as unread. Alice selects the thread's card in the list and presses Return, which
/// opens it in the thread card (selecting alone opens nothing, DESIGN.md C54), and reads the reply: tuwunel serves her
/// receipt for that thread, and both the replies bar and the list show the thread read.
///
/// Breakage (recorded 2026-11-12): the thread's own unread count left unread by the replies bar and the thread list, as
/// it was before this test (both drew every thread alike): the app comes to rest before the dot shows.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThreadUnreadCapabilityTests {
    @Test func sidebarCountsOnlyHighlightsInTheThreadsBadge() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let plans = try await bob.createRoom(named: "Highlight plans", members: [alice])
            let other = try await bob.createRoom(named: "Other conversation", members: [alice])
            let root = try await scenario.server.sendEvent(
                type: "m.room.message", content: ["msgtype": "m.text", "body": "Agenda"], to: plans, as: alice)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(other)
            let session = try #require(try app.window.session)
            @MainActor func badge() -> RoomBadge? {
                session.list.displayed.first(where: { $0.id == plans })?.badge
            }

            // Act
            _ = try await bob.replyInThread(of: root, latest: root, with: "A routine reply", in: plans)
            _ = try await scenario.server.sendEvent(
                type: "m.room.message", content: ["msgtype": "m.text", "body": "A routine message"], to: plans, as: bob.account)
            try await app.settle("ordinary traffic in the room") { badge() == .notify(.exact(1)) }
            let ordinaryThreads = session.list.threadHighlightCount

            let mention: JSONValue = ["user_ids": [.string(alice.userID.rawValue)]]
            _ = try await scenario.server.sendEvent(
                type: "m.room.message", content: ["msgtype": "m.text", "body": "Channel mention", "m.mentions": mention], to: plans, as: bob.account)
            try await app.settle("the channel highlight") { badge() == .highlight(.exact(1)) }
            let channelOnlyThreads = session.list.threadHighlightCount
            _ = try await scenario.server.sendEvent(
                type: "m.room.message",
                content: ["msgtype": "m.text", "body": "Thread mention", "m.mentions": mention,
                          "m.relates_to": ["rel_type": "m.thread", "event_id": .string(root.rawValue)]],
                to: plans, as: bob.account)
            try await app.settle("both room highlights and one thread highlight") {
                badge() == .highlight(.exact(2)) && session.list.threadHighlightCount == 1
            }

            // Assert
            #expect(ordinaryThreads == 0)
            #expect(channelOnlyThreads == 0)
            #expect(badge() == .highlight(.exact(2)))
            #expect(session.list.threadHighlightCount == 1)
        }
    }

    /// Bob's thread reply shows unread on the root and in the thread list; reading it in the card sends Alice's receipt
    /// for the thread to tuwunel and clears both.
    @Test func threadReplyFromNioShowsUnreadUntilReadInTheCard() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let root = try await scenario.server.sendEvent(
                type: "m.room.message", content: ["msgtype": "m.text", "body": "Offsite agenda"], to: room, as: alice)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.attend()
            try await app.settle("Bob's message in Alice's timeline") { (try? app.shownItem(root)) != nil }
            let window = try app.window

            // Act
            let reply = try await bob.replyInThread(of: root, latest: root, with: "Room booked", in: room)
            try await app.settle("the root's replies bar unread") { Self.barMark(of: root, in: app) == .unread(1) }
            let bar = try #require(try Self.repliesBar(of: root, in: app))
            let barUnread = bar.unread
            let barWords = bar.accessibilityLabel() ?? ""
            await app.act { Self.pressTab(L10n.headerTabThreads(), in: window) }
            try await app.settle("the thread listed unread") { Self.listed(root, in: window)?.unread == .unread(1) }
            let threads = try #require(window.threadsTab)
            let listedUnread = Self.listed(root, in: window).map(threads.text(of:)) ?? ""
            let row = try #require(threads.rows.firstIndex { $0.item?.id == .item(.event(root)) })
            let returnKey = try Self.returnKey()
            await app.act {
                threads.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                threads.table.keyDown(with: returnKey)
            }
            try await app.settle("Bob's reply in the thread card") { (try? app.shownThreadItem(reply)) != nil }
            try await app.settle("Alice's receipt for the thread at tuwunel", untilAsync: {
                (try? await scenario.server.served(room, as: bob.account).receipts.contains { $0.user == alice.userID && $0.thread == root.rawValue }) == true
            })
            try await app.settle("the thread listed read") { Self.listed(root, in: window)?.unread == .read }
            let listedRead = Self.listed(root, in: window).map { window.threadsTab?.text(of: $0) ?? "" }
            await app.act { Self.pressTab(L10n.headerTabMessages(), in: window) }
            try await app.settle("the root's replies bar read") { Self.barMark(of: root, in: app) == .read }

            // Assert
            let receipts = try await scenario.server.served(room, as: bob.account).receipts.filter { $0.user == alice.userID && $0.thread == root.rawValue }
            #expect(receipts == [CapabilityReceipt(user: alice.userID, event: reply, thread: root.rawValue)])
            #expect(barWords.hasPrefix("1 new reply"), "\(barWords)")
            #expect(listedUnread.hasSuffix("· Unread replies"), "\(listedUnread)")
            #expect(listedRead?.contains("Unread replies") == false)
            #expect(barUnread == .unread(1))
            #expect(try Self.repliesBar(of: root, in: app)?.unread == .read)
        }
    }

    /// The unread mark the conversation's row of `root` gives its replies bar; nil while it shows no bar.
    static func barMark(of root: EventId, in app: CapabilityApp) -> ThreadUnreadMark? {
        guard case .message(let message) = try? app.shownItem(root)?.content, let replies = message.header.replies else {
            return nil
        }
        return replies.unread
    }

    /// The replies bar the conversation's row of `root` draws.
    static func repliesBar(of root: EventId, in app: CapabilityApp) throws -> RepliesBarView? {
        try app.rowView(of: root, in: .conversation).descendants(of: RepliesBarView.self).first
    }

    /// The thread of `root` as the shown thread list lists it.
    static func listed(_ root: EventId, in window: MainWindowController) -> ThreadListItem? {
        window.threadsTab?.displayed.first { $0.id == root }
    }

    /// Return pressed with no modifier, as the Threads tab's table receives it.
    static func returnKey() throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    }

    /// Presses the conversation header's tab labelled `label`, as a click on it does.
    static func pressTab(_ label: String, in window: MainWindowController) {
        _ = window.header.tabs.first { $0.accessibilityLabel() == label }?.accessibilityPerformPress()
    }
}
