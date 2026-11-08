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
@Suite(.serialized, .scratchDirectory)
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

        try #require(window.list.shownRooms.count == 2, "both rows must be in the table before a row view is read")

        // Act
        window.avatars.deliverToAll(try Self.image())
        let skyRow = Self.row(of: sky, in: window)
        let plainRow = Self.row(of: plain, in: window)

        // Assert
        #expect(window.avatars.asked == [try MxcUri("mxc://example.org/sky-picture")])
        #expect(skyRow?.showsAvatarImage == true)
        #expect(plainRow?.showsAvatarImage == false)
        window.close()
        await store.release()
    }

    /// The loaded row view of `room`, or `nil` when the table has no row for it: AppKit raises an exception that ends
    /// the process for a row index outside the table, so a test whose table never filled fails instead of aborting
    /// the run.
    static func row(of room: RoomId, in window: RoomListWindow) -> RoomListRowView? {
        guard let index = window.list.row(of: room), index < window.list.table.numberOfRows else {
            return nil
        }
        return window.list.table.rowView(atRow: index, makeIfNecessary: false) as? RoomListRowView
    }

    /// A 1 × 1 image, decoded from a PNG.
    static func image() throws -> CGImage {
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="))
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }
}
