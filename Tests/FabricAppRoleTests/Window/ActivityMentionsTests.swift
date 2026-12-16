import AppKit
import FabricAPI
@testable import FabricAppRole
import FabricComponents
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Testing

/// The current Activity view asks for older mentions through the account's lease.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ActivityMentionsTests {
    /// A failed request leaves the retry in the empty view. Retrying stores the event and makes
    /// its preview available to both keyboard navigation and VoiceOver.
    @Test func retryingOlderMentionsShowsTheRecoveredMessage() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let path = "/_matrix/client/v3/notifications"
        let wire = open.scene.transport
        wire.answerOnce(.get, path, status: 400, body: #"{"errcode":"M_UNKNOWN","error":"Try later"}"#)
        wire.answer(.get, path, status: 200, body: #"""
            {"notifications":[{"actions":["notify",{"set_tweak":"highlight"}],"read":false,"room_id":"!room0:fabric.test",
              "ts":1700000010000,"event":{"event_id":"$older:fabric.test","sender":"@alice:fabric.test",
              "type":"m.room.message","origin_server_ts":1700000010000,
              "content":{"msgtype":"m.text","body":"Prints are ready","m.mentions":{"user_ids":["@me:fabric.test"]}}}}]}
            """#)
        open.window.perform(.mentions)
        let inbox = try #require(open.window.activityInbox)
        let feed = try #require(inbox.view as? ActivityFeedPane)
        func action(_ title: String) -> NSButton? {
            feed.subviews.compactMap { $0 as? NSButton }.first { !$0.isHidden && $0.isEnabled && $0.title == title }
        }
        await open.scene.settle { action(L10n.activityInboxLoadOlderMentions()) != nil }
        let automatic = wire.requests(.get, path).count

        // Act
        action(L10n.activityInboxLoadOlderMentions())?.performClick(nil)
        await open.scene.settle { action(L10n.mentionsOlderRetry()) != nil }
        action(L10n.mentionsOlderRetry())?.performClick(nil)
        await open.scene.settle { inbox.adjacentActivity(.next, unreadOnly: false) == "$older:fabric.test" }
        feed.layoutSubtreeIfNeeded()
        let table = try #require(feed.keyboardTarget as? NSTableView)
        let row = table.numberOfRows > 0 ? table.view(atColumn: 0, row: 0, makeIfNecessary: true) : nil
        let label = row?.accessibilityLabel()
        let requests = wire.requests(.get, path)
        await open.close()

        // Assert
        #expect(automatic == 0)
        #expect(requests.map { $0.query("only") } == ["highlight", "highlight"])
        #expect(label?.contains("Prints are ready") == true)
    }
}
