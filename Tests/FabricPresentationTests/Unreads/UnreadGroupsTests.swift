import FabricCore
import FabricE2EE
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// The Unreads view's read model (Slack's All unreads): every conversation with unread messages, in the sidebar's order,
/// each with exactly the messages its New line and its count call unread, oldest first; a read conversation is absent;
/// a group's collapse is kept while it shows and forgotten once its conversation is read.
@MainActor
@Suite(.scratchDirectory)
struct UnreadGroupsTests {
    /// Two messages after the receipt.
    static let lounge = try! RoomId("!lounge:example.org")
    /// Read to its newest message.
    static let garden = try! RoomId("!garden:example.org")
    /// One message and no receipt, the newest activity.
    static let attic = try! RoomId("!attic:example.org")
    /// The times' formatter.
    static let formatter = TimeFormatter(calendar: Calendar(identifier: .gregorian), locale: Locale(identifier: "en_US_POSIX"))
    /// This device of the account.
    static let own = OwnDevice(user: PresentationStore.me, device: try! DeviceId("UNREADS"), account: PresentationStore.account)

    /// The groups follow the sidebar's order, newest activity first; each lists its unread messages oldest first and
    /// says how many are unread; the read conversation has no group, and each row opens its message.
    @Test func groupsListEachConversationsUnreadMessagesOldestFirst() async throws {
        // Arrange
        let store = try await Self.prepared()

        // Act
        let output = try await Self.read(store, messages: 50)
        let limited = try await Self.read(store, messages: 1)
        await store.release()

        // Assert
        #expect(output.groups.map(\.id) == [Self.attic, Self.lounge])
        #expect(output.groups.map { $0.messages.map(\.id.rawValue) } == [["$a1"], ["$l2", "$l3"]])
        #expect(output.groups.map(\.count) == [1, 2])
        #expect(output.groups.last?.messages.first?.destination == .event(PresentationStore.account, Self.lounge, try EventId("$l2"), .main))
        #expect(limited.groups.last?.messages.map(\.id.rawValue) == ["$l2"])
        #expect(limited.groups.last?.count == 2)
    }

    /// A collapsed group stays collapsed while it shows; reading its conversation takes the group away and forgets it.
    @Test func aGroupsCollapseIsForgottenOnceItsConversationIsRead() async throws {
        // Arrange
        let store = try await Self.prepared()
        let frames = TestFrames()
        let model = UnreadGroupsModel(
            own: Self.own, reader: store.readers, feed: store.feed, scheduler: frames, formatter: Self.formatter)
        await frames.run { if case .loaded = model.content { true } else { false } }
        model.setCollapsed(true, Self.lounge)
        let collapsedWhileShown = model.collapsed

        // Act
        try await store.receipt(Self.lounge, from: PresentationStore.me, at: "$l3")
        await frames.run {
            if case .loaded(let output) = model.content { !output.groups.contains { $0.id == Self.lounge } } else { false }
        }
        let groups: [RoomId] = if case .loaded(let output) = model.content { output.groups.map(\.id) } else { [] }
        let collapsedAfter = model.collapsed
        await store.release()

        // Assert
        #expect(collapsedWhileShown == [Self.lounge])
        #expect(groups == [Self.attic])
        #expect(collapsedAfter.isEmpty)
    }

    /// One read and build of the groups with at most `messages` messages each.
    static func read(_ store: PresentationStore, messages: Int) async throws -> UnreadGroupsOutput {
        let definition = UnreadGroupsDefinition(own: own)
        let parameters = UnreadGroupsParameters(account: PresentationStore.account, groups: 50, messages: messages, formatter: Self.formatter)
        let page = try await store.readers.read { snapshot throws(StoreFailure) in try definition.read(parameters, in: snapshot) }.value
        return definition.build(page, parameters: parameters, prior: .nothingShown)
    }

    /// The three conversations: the lounge read up to `$l1`, the garden read to its newest, the attic never read.
    static func prepared() async throws -> PresentationStore {
        let store = try await PresentationStore.composed()
        try await store.join(Self.lounge, name: "Lounge", members: [PresentationStore.alice, PresentationStore.bob])
        try await store.join(Self.garden, name: "Garden", members: [PresentationStore.alice, PresentationStore.bob])
        try await store.join(Self.attic, name: "Attic", members: [PresentationStore.alice, PresentationStore.bob])
        try await store.sync([
            TestMessage("$l1", in: Self.lounge, from: PresentationStore.bob, body: "first", at: 1_700_000_100_000),
            TestMessage("$l2", in: Self.lounge, from: PresentationStore.bob, body: "second", at: 1_700_000_200_000),
            TestMessage("$l3", in: Self.lounge, from: PresentationStore.alice, body: "third", at: 1_700_000_300_000),
            TestMessage("$g1", in: Self.garden, from: PresentationStore.bob, body: "garden", at: 1_700_000_400_000),
            TestMessage("$a1", in: Self.attic, from: PresentationStore.alice, body: "attic", at: 1_700_000_500_000),
        ])
        try await store.receipt(Self.lounge, from: PresentationStore.me, at: "$l1")
        try await store.receipt(Self.garden, from: PresentationStore.me, at: "$g1")
        return store
    }
}
