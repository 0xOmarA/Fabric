import FabricCore
import FabricNotify
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The Mentions list's read model (owner decision 16, answer 17; PN 1.7.1 `notify_history`; CR-W7-19) through the
/// store every running account composes: it lists the highlight records the ledger made, newest first, never a
/// message that only notified, narrows to a scope's conversations, follows new records, and each row opens its message.
@MainActor
@Suite(.scratchDirectory)
struct MentionsListTests {
    /// A group conversation where alice may notify the room.
    static let lounge = try! RoomId("!lounge:example.org")
    /// Another conversation.
    static let garden = try! RoomId("!garden:example.org")

    /// Mentions of the user and alice's `@room` are listed newest first with rows that open each message; bob's plain
    /// message is not; a new mention arrives in the list.
    @Test func mentionsListHoldsHighlightRecordsNewestFirst() async throws {
        // Arrange
        let store = try await Self.prepared()
        let frames = TestFrames()
        let query = LiveQuery(
            definition: MentionsDefinition(), parameters: MentionsParameters(account: PresentationStore.account, rooms: .every, rows: .roomListFirstPage),
            reader: store.readers, feed: store.feed, scheduler: frames)
        let shown = MentionsShown()
        query.start { application in shown.take(application) }
        await frames.run { query.statistics.applications == 1 }
        let first = shown.events

        // Act
        try await store.sync([Self.mention("$late", in: Self.garden, from: PresentationStore.bob, at: 1_700_000_500_000)])
        await frames.run { query.statistics.applications == 2 }

        // Assert
        #expect(first == ["$garden", "$room", "$mention"])
        #expect(shown.events == ["$late", "$garden", "$room", "$mention"])
        #expect(
            shown.items.last?.destination == .event(PresentationStore.account, Self.lounge, try EventId("$mention"), .main))
        await store.release()
    }

    /// A scope narrows the list to its conversations.
    @Test func mentionsListNarrowsToTheScopesConversations() async throws {
        // Arrange
        let store = try await Self.prepared()
        let parameters = MentionsParameters(account: PresentationStore.account, rooms: .only([Self.garden]), rows: .roomListFirstPage)

        // Act
        let page = try await store.readers.read { snapshot throws(StoreFailure) in try MentionsDefinition().read(parameters, in: snapshot) }.value
        let output = MentionsDefinition().build(page, parameters: parameters, prior: .nothingShown)

        // Assert
        #expect(output.items.map(\.id.rawValue) == ["$garden"])
        #expect(output.more == .complete)
        await store.release()
    }

    /// The two conversations with alice's power to notify the room in the lounge, and their messages: bob's plain
    /// message, bob's mention of the user, alice's `@room`, and alice's mention in the garden.
    static func prepared() async throws -> PresentationStore {
        let store = try await PresentationStore.composed()
        let power =
            #"{"event_id":"$power","type":"m.room.power_levels","state_key":"","sender":"@alice:example.org","origin_server_ts":1700000000000,"content":{"users":{"@alice:example.org":50},"users_default":0,"notifications":{"room":50}}}"#
        try await store.join(Self.lounge, name: "Lounge", members: [PresentationStore.alice, PresentationStore.bob], state: [power])
        try await store.join(Self.garden, name: "Garden", members: [PresentationStore.alice, PresentationStore.bob])
        try await store.sync([
            TestMessage("$plain", in: Self.lounge, from: PresentationStore.bob, body: "hello all", at: 1_700_000_100_000),
            Self.mention("$mention", in: Self.lounge, from: PresentationStore.bob, at: 1_700_000_200_000),
            TestMessage(
                "$room", in: Self.lounge, from: PresentationStore.alice, content: #"{"msgtype":"m.text","body":"@room lunch","m.mentions":{"room":true}}"#,
                at: 1_700_000_300_000),
            Self.mention("$garden", in: Self.garden, from: PresentationStore.alice, at: 1_700_000_400_000),
        ])
        return store
    }

    /// A message from `sender` that mentions the user through `m.mentions`.
    static func mention(_ id: String, in room: RoomId, from sender: UserId, at timestamp: Int64) -> TestMessage {
        TestMessage(
            id, in: room, from: sender, content: #"{"msgtype":"m.text","body":"Me, look","m.mentions":{"user_ids":["@me:example.org"]}}"#, at: timestamp)
    }
}

/// What the Mentions list shows, as the query delivers it.
@MainActor
final class MentionsShown {
    /// The rows of the latest output.
    private(set) var items: [MentionItem] = []

    /// The rows' event IDs.
    var events: [String] {
        items.map(\.id.rawValue)
    }

    /// Takes one application.
    func take(_ application: QueryApplication<MentionsOutput>) {
        if case .output(let output, _) = application {
            items = output.items
        }
    }
}
