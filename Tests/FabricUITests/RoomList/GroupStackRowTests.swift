import AppKit
import enum FabricComponents.StandardRowGeometry
import FabricCore
import FabricPresentation
import FabricStore
import FabricUI
import Testing

/// A group conversation without a photo of its own shows two faces in the DMs list and its count in Home (C-142).
@MainActor
@Suite
struct GroupStackRowTests {
    /// The standard row draws the 36 pt two-member stack in the avatar's place, its first face the first stacked member,
    /// and no count tile; the compact row of the same group keeps the count tile.
    @Test func standardRowsStackTwoFacesAndCompactRowsKeepTheCount() throws {
        // Arrange
        let first = try UserId("@heron:example.org")
        let second = try UserId("@wren:example.org")
        let item = RoomListItem(
            id: try RoomId("!circle:example.org"), section: .rooms,
            title: .sentence(.heroesAndOthers([UserText("Heron"), UserText("Wren")], others: 1)), avatar: .none, preview: .text(UserText("See you there")),
            badge: .none, directness: .direct, encryption: .unknown, sendQueue: .empty, health: .healthy, otherMembers: 3, groupLead: first,
            stack: [StackMember(user: first, photo: nil), StackMember(user: second, photo: nil)])
        let standard = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 288, height: StandardRowGeometry.height(previewLines: 1)))
        let compact = RoomListRowView(frame: NSRect(x: 0, y: 0, width: 288, height: 28))

        // Act
        standard.configure(item, density: .standard, locale: Locale(identifier: "en_US_POSIX"), time: "9:12 AM", avatars: RecordingRoomAvatars())
        compact.configure(item, density: .compact, locale: Locale(identifier: "en_US_POSIX"), avatars: RecordingRoomAvatars())
        for row in [standard, compact] {
            row.layoutSubtreeIfNeeded()
        }
        let stack = standard.shownMemberStack

        // Assert
        #expect(stack?.frame == NSRect(x: 16, y: 16, width: 36, height: 36))
        #expect(stack?.first.content == .defaultAvatar(userID: first) && stack?.second.content == .defaultAvatar(userID: second))
        #expect(standard.shownCountTile == nil)
        #expect(compact.shownMemberStack == nil && compact.shownCountTile == 3)
    }
}
