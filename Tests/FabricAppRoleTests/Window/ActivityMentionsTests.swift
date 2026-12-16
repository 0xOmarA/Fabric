import AppKit
import FabricAPI
@testable import FabricAppRole
import FabricComponents
import FabricCore
import FabricStrings
import FabricTestScratchTesting
import FabricTextLayout
import FabricUI
import Testing

@MainActor
@Suite(.serialized, .scratchDirectory)
struct ActivityMentionsTests {
    @Test func activityFollowsTextSizeChangesWhileHomeIsOpen() async throws {
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let window = open.window
        window.perform(.activityInbox)
        let feed = try #require(window.activityInbox?.activityFeed)

        window.perform(.home)
        #expect(window.activityInbox == nil)
        window.applyTextSize(try TextSize(points: 30))
        window.perform(.activityInbox)
        #expect(window.activityInbox?.activityFeed === feed)
        #expect(feed.style.scale == 2)

        window.perform(.home)
        window.perform(.actualSize)
        window.perform(.activityInbox)
        #expect(window.activityInbox?.activityFeed.style.scale == 1)
        await open.close()
    }

    /// A failed request leaves the retry in the empty view. Retrying stores the event and makes
    /// its preview available to both keyboard navigation and VoiceOver. Opening it asks for the missing root.
    @Test func retryingOlderMentionsShowsTheRecoveredMessage() async throws {
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let path = "/_matrix/client/v3/notifications"
        let root = try EventId("$parent:fabric.test")
        let rootPath = "/_matrix/client/v3/rooms/\(open.rooms[0].rawValue)/event/\(root.rawValue)"
        let wire = open.scene.transport
        wire.hold(.get, rootPath)
        wire.answerOnce(.get, path, status: 400, body: #"{"errcode":"M_UNKNOWN","error":"Try later"}"#)
        wire.answer(.get, path, status: 200, body: #"""
            {"notifications":[{"actions":["notify",{"set_tweak":"highlight"}],"read":false,"room_id":"!room0:fabric.test",
              "ts":1700000010000,"event":{"event_id":"$older:fabric.test","sender":"@alice:fabric.test",
              "type":"m.room.message","origin_server_ts":1700000010000,
              "content":{"msgtype":"m.text","body":"Prints are ready","m.mentions":{"user_ids":["@me:fabric.test"]},
                "m.relates_to":{"rel_type":"m.thread","event_id":"$parent:fabric.test"}}}}]}
            """#)
        open.window.perform(.mentions)
        let inbox = try #require(open.window.activityInbox)
        let feed = try #require(inbox.view as? ActivityFeedPane)
        func action(_ title: String) -> NSButton? {
            feed.subviews.compactMap { $0 as? NSButton }.first { !$0.isHidden && $0.isEnabled && $0.title == title }
        }
        await open.scene.settle { action(L10n.activityInboxLoadOlderMentions()) != nil }
        let automatic = wire.requests(.get, path).count

        action(L10n.activityInboxLoadOlderMentions())?.performClick(nil)
        await open.scene.settle { action(L10n.mentionsOlderRetry()) != nil }
        action(L10n.mentionsOlderRetry())?.performClick(nil)
        await open.scene.settle { inbox.adjacentActivity(.next, unreadOnly: false) == "$older:fabric.test" }
        feed.layoutSubtreeIfNeeded()
        let table = try #require(feed.keyboardTarget as? NSTableView)
        let row = try #require(table.view(atColumn: 0, row: try checkedRow(0, of: table.numberOfRows, "older mentions"), makeIfNecessary: true))
        let label = row.accessibilityLabel()
        let requests = wire.requests(.get, path)
        let pressed = row.accessibilityPerformPress()
        await open.scene.settle { wire.count(.get, rootPath) == 1 }
        let pending = open.window.inspector.content == .thread(open.rooms[0], root: root)
        wire.answerOnce(.get, rootPath, status: 200, body: #"""
            {"event_id":"$parent:fabric.test","room_id":"!room0:fabric.test","type":"m.room.message","sender":"@alice:fabric.test",
             "origin_server_ts":1700000005000,"content":{"msgtype":"m.text","body":"Which prints?"}}
            """#)
        await open.scene.settle { open.window.threadCard.content?.root == root }
        let opened = open.window.threadCard.content?.root
        await open.close()

        #expect(automatic == 0)
        #expect(requests.map { $0.query("only") } == ["highlight", "highlight"])
        #expect(label?.contains("Prints are ready") == true)
        #expect(pressed)
        #expect(pending)
        #expect(opened == root)
    }
}
