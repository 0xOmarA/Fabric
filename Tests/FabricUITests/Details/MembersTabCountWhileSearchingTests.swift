import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricTestTime
@testable import FabricUI
import Foundation
import Testing

/// V2N-11: while Find members finds nobody, the Members tab still counts the room's members. The critic read
/// "Members 0" for a room of 3: the tab's number followed the search, telling the person the room was empty.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MembersTabCountWhileSearchingTests {
    /// Anna and the account in the room, the room facts saying 2 joined: a search for "no one" lists nobody, and the
    /// content the tab counts from still says 2 joined.
    @Test func aSearchThatFindsNobodyKeepsTheRoomsCount() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!crowd:example.org")
        try await store.join(room, name: "Crowd", members: [try UserId("@anna:example.org")])
        let frames = HandFrameSource()
        let scheduler = FrameScheduler(source: frames)
        let model = MemberListModel(room: room, own: nil, reader: store.readers, feed: store.feed, scheduler: scheduler, loading: IgnoredMemberLoading())
        let view = DetailsMembersView { _ in }
        let facts = DetailsMemberFacts(
            own: ListsStore.me, canInvite: true, capabilities: try DetailsMembersFeedTests.capabilities(users: [:]), knownJoined: 2)
        var shown: [DetailsMembersContent] = []
        let feed = DetailsMembersFeed(model: model, facts: facts, scheduler: scheduler, clock: store.time.continuous) { content in
            shown.append(content)
            view.show(content)
        }
        view.onFind = { feed.find($0) }
        let window = DetailsMembersViewTests.shown(view, height: 640)
        await frames.run { MembersFindKeepsRowsTests.listed(view).contains("Anna") && !frames.running }
        let joinedBefore = shown.last?.joined

        // Act
        view.findField.stringValue = "no one"
        view.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: view.findField))
        await frames.run { view.noMatches != nil && !frames.running }
        let searched = shown.last
        withExtendedLifetime(window) {}
        withExtendedLifetime(feed) {}
        await store.release()

        // Assert
        #expect(joinedBefore == 2)
        #expect(searched?.feedback == .noMatches)
        #expect(searched?.groups.isEmpty == true)
        #expect(searched?.joined == 2, "the tab would read Members \(searched?.joined ?? -1)")
    }
}
