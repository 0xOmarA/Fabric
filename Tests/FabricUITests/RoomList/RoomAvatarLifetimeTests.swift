import AppKit
import FabricCore
import FabricMedia
import FabricPresentation
import FabricProtocol
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Who keeps the room list's avatar source and its reads alive (C77, C78, BB 6.4; CR-W13-170): the source's reading task
/// holds the source only while it records its subscription or counts a delivery, a row refers to the source it
/// subscribed to without owning it, and a row the table lets go of gives its avatar back.
@MainActor
@Suite(.scratchDirectory)
struct RoomAvatarLifetimeTests {
    /// The room with an avatar.
    static let sky = try! RoomId("!sky:example.org")
    /// Its avatar.
    static let skyPicture = try! MxcUri("mxc://example.org/sky-picture")

    /// The room list's avatar source whose owners let go is freed although a row's read is under way: the read ends and
    /// its subscription goes back to the repository.
    @Test func roomAvatarSourceWhoseOwnersLetGoEndsItsReadAndGivesItsSubscriptionBack() async throws {
        // Arrange
        let activity = Activity.tracked()
        let files = try CountingMediaFiles.overRepository(named: "avatar-source")
        var source = await MediaSourceBuilding.built(in: activity) { RepositoryRoomAvatars(repository: files) }
        _ = source?.subscribe(Self.skyPicture, pixels: 64) { _ in }
        await activity.quiescent()
        let whileHeld = SourceReading(activity: activity, files: files)
        let reference = HeldWeakly(source)

        // Act
        source = nil
        await activity.quiescent()

        // Assert
        #expect(whileHeld.live == 1)
        #expect(whileHeld.subscribed.count == 1)
        #expect(reference.isFreed, "the source's read kept the source alive")
        #expect(activity.snapshot?.live == 0)
        #expect(files.released == whileHeld.subscribed)
    }

    /// A row showing a room's avatar does not keep the avatar source alive once its owner let go of it.
    @Test func roomRowDoesNotKeepItsAvatarSourceAlive() async throws {
        // Arrange
        let item = try await Self.skyItem()
        var source: RecordingRoomAvatars? = RecordingRoomAvatars()
        let reference = HeldWeakly(source)
        let row = Self.row(showing: item, avatars: try #require(source))
        let asked = source?.asked

        // Act
        source = nil

        // Assert
        #expect(asked == [Self.skyPicture])
        #expect(reference.isFreed, "the row kept its avatar source alive")
        #expect(row.item?.id == Self.sky)
    }

    /// A row showing a room's avatar that the table lets go of, without reusing it, gives the avatar back to its source.
    @Test func roomRowLetGoGivesItsAvatarBack() async throws {
        // Arrange
        let item = try await Self.skyItem()
        let source = RecordingRoomAvatars()
        var row: RoomListRowView? = Self.row(showing: item, avatars: source)
        let reference = HeldWeakly(row)
        let asked = source.asked
        let releasedWhileShown = source.released

        // Act
        row = nil

        // Assert
        #expect(asked == [Self.skyPicture])
        #expect(releasedWhileShown.isEmpty)
        #expect(reference.isFreed)
        #expect(source.released == [MediaInterestToken(value: 1)])
    }

    /// A row showing `item` with its avatar from `avatars`. It is built and configured inside an autorelease pool that
    /// ends before the return, so the caller holds the only reference and letting it go frees the row at once.
    static func row(showing item: RoomListItem, avatars: any RoomAvatarImages) -> RoomListRowView {
        autoreleasepool {
            let row = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 320, height: 52))
            row.configure(item, density: .comfortable, locale: Locale(identifier: "en_US_POSIX"), avatars: avatars)
            return row
        }
    }

    /// The room list item of a room with an avatar, as the list's model builds it from a real store.
    static func skyItem() async throws -> RoomListItem {
        let store = try await ListsStore.make(named: "avatar-row")
        try await store.joinAll([ListsRoom(room: sky, name: "Sky", avatar: "sky-picture")])
        try await store.sync([ListsMessage("$sky", in: sky, body: "hi", at: 1_700_000_200_000)])
        let window = RoomListWindow(store: store)
        await window.run { window.shownRooms == [sky] && window.scheduler.state == .paused }
        let item = try #require(window.list.displayed.first)
        window.close()
        await store.release()
        return item
    }
}
