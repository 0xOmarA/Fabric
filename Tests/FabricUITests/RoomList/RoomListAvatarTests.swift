import AppKit
import Foundation
import ImageIO
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricStore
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

    /// A direct conversation's row shows its person's default avatar, seeded by their user ID so it matches their
    /// messages, in compact and standard rows; a direct conversation whose person is not known yet falls back to the
    /// room ID, and a room keeps its monogram (C28).
    @Test func directRowShowsItsPersonsDefaultAvatar() throws {
        // Arrange
        let ava = try UserId("@ava:example.org")
        let direct = try Self.item("!dm-ava:example.org", direct: true, peer: ava)
        let unknown = try Self.item("!dm-new:example.org", direct: true, peer: nil)
        let room = try Self.item("!design:example.org", direct: false, peer: nil)
        let avatars = RecordingRoomAvatars()

        // Act
        let shown = [(direct, RoomListDensity.compact), (direct, .standard), (unknown, .compact), (room, .standard)].map { item, density in
            let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 320, height: 52))
            row.configure(item, density: density, locale: Locale(identifier: "en_US_POSIX"), avatars: avatars)
            return row.avatarContent
        }

        // Assert
        #expect(shown[0] == .defaultAvatar(userID: ava.rawValue))
        #expect(shown[1] == .defaultAvatar(userID: ava.rawValue))
        #expect(shown[2] == .defaultAvatar(userID: "!dm-new:example.org"))
        #expect(shown[3] == .roomMonogram(roomID: "!design:example.org", name: "Room"))
    }

    /// A list item of `room` titled "Room", direct or not, with `peer` as its direct conversation's person.
    static func item(_ room: String, direct: Bool, peer: UserId?) throws -> RoomListItem {
        RoomListItem(
            id: try RoomId(room), section: .rooms, title: .plain(UserText("Room")), avatar: .none, preview: .none, badge: .none,
            directness: direct ? .direct : .notDirect, encryption: .unknown, sendQueue: .empty, health: .healthy, directPeer: peer)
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
