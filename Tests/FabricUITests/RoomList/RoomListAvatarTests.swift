import AppKit
import Foundation
import ImageIO
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Testing

/// The room list's avatars (ES 1.8.4): a row of a room with an avatar asks the avatar images for it and shows the
/// image once decoded, a room without one asks nothing and keeps its initial.
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(1)))
struct RoomListAvatarTests {
    /// A room with `m.room.avatar` shows its image in its row; a room without keeps the initial.
    @Test func rowOfARoomWithAnAvatarShowsTheDecodedImage() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let sky = try RoomId("!sky:example.org")
        let plain = try RoomId("!plain:example.org")
        try await store.joinAll([ListsRoom(room: sky, name: "Sky", avatar: "sky-picture"), ListsRoom(room: plain, name: "Plain")])
        try await store.sync([ListsMessage("$sky", in: sky, body: "hi", at: 1_700_000_200_000), ListsMessage("$plain", in: plain, body: "yo", at: 1_700_000_100_000)])
        let window = RoomListWindow(store: store)
        await window.run { window.shownRooms == [sky, plain] && window.scheduler.state == .paused }

        // Act
        window.avatars.deliverToAll(try Self.image())
        let skyRow = window.list.table.rowView(atRow: 0, makeIfNecessary: false) as? RoomListRowView
        let plainRow = window.list.table.rowView(atRow: 1, makeIfNecessary: false) as? RoomListRowView

        // Assert
        #expect(window.avatars.asked == [try MxcUri("mxc://example.org/sky-picture")])
        #expect(skyRow?.showsAvatarImage == true)
        #expect(plainRow?.showsAvatarImage == false)
        window.close()
        await store.release()
    }

    /// A 1 × 1 image, decoded from a PNG.
    static func image() throws -> CGImage {
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="))
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }
}
