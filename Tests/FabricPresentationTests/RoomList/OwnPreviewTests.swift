import FabricCore
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// A room whose latest message is the account's own previews it as `yours`, which the list says after "You:" as Slack's
/// DMs list does; someone else's stays plain text.
@MainActor
@Suite(.scratchDirectory)
struct OwnPreviewTests {
    @Test func onlyTheDirectMessagesViewAddsTheCurrentFilesSafeName() async throws {
        let store = try await PresentationStore.composed()
        let room = try RoomId("!books:example.org")
        try await store.join(room, name: "Books", members: [PresentationStore.alice])
        try await store.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:example.org":["!books:example.org"]}"#)
        let content = #"{"msgtype":"m.file","body":"../Cover.pdf","url":"mxc://example.org/file"}"#
        try await store.sync([TestMessage("$cover", in: room, from: PresentationStore.alice, content: content, at: 1_700_000_050_000)])
        let frames = TestFrames()
        let model = RoomListModel(
            own: PresentationStore.own, reader: store.readers, feed: store.feed, scheduler: frames, freshness: FreshnessBoard())
        await frames.run { model.hasCurrentPage }
        #expect(model.content.items.first?.preview == .media)
        model.setFilter(.people)
        await frames.run { model.hasCurrentPage }
        let name = SafeFileName(untrusted: "Cover.pdf", sniffedExtension: .unknown)
        #expect(model.content.items.first?.preview == .file(name))
        let applications = model.statistics.applications
        try await store.sync([.redaction("$removed", of: "$cover", in: room, at: 1_700_000_060_000)])
        await frames.run { model.statistics.applications > applications }
        #expect(model.content.items.first?.preview != .file(name))
        await store.release()
    }

    @Test func theAccountsOwnLatestMessageIsYoursAndAnotherPersonsIsPlainText() async throws {
        let store = try await PresentationStore.composed()
        let rooms = [try RoomId("!mine:example.org"), try RoomId("!theirs:example.org")]
        try await store.joinAll(rooms, members: [PresentationStore.alice])
        let frames = TestFrames()
        let model = RoomListModel(
            own: PresentationStore.own, reader: store.readers, feed: store.feed, scheduler: frames, freshness: FreshnessBoard(),
            locale: Locale(identifier: "en_US_POSIX"))
        await frames.run { model.statistics.applications == 1 }

        try await store.sync([
            TestMessage("$mine", in: rooms[0], from: PresentationStore.me, body: "sent by me", at: 1_700_000_100_000),
            TestMessage("$theirs", in: rooms[1], body: "sent by alice", at: 1_700_000_100_001),
        ])
        await frames.run { model.statistics.applications == 2 }
        let previews = Dictionary(uniqueKeysWithValues: model.content.items.map { ($0.id, $0.preview) })

        #expect(previews[rooms[0]] == .yours(.text(UserText("sent by me"))))
        #expect(previews[rooms[1]] == .text(UserText("sent by alice")))
        await store.release()
    }
}
