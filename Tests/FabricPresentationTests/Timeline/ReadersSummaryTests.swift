import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Other users' read receipts projected onto the account's newest own message (DESIGN C8 status line, C22; spec
/// `receipts.md`): who counts, in which timeline, and the one-to-one read time.
@MainActor
@Suite(.scratchDirectory)
struct ReadersSummaryTests {
    /// A group room.
    static let group = try! RoomId("!group:example.org")
    /// A one-to-one room.
    static let pair = try! RoomId("!pair:example.org")
    /// Carol, a third member.
    static let carol = try! UserId("@carol:example.org")

    /// Alice's receipt at the own message and Bob's at a later message both count, the newer receipt first, with names.
    @Test func otherUsersReceiptAtOrAfterOwnMessageCountsAsRead() async throws {
        // Arrange
        let store = try await Self.group(messages: [Self.own("$own", at: 1), TestMessage("$later", in: Self.group, body: "later", at: 1_700_000_102_000)])
        try await store.receipt(Self.group, from: PresentationStore.alice, at: "$own", readAt: 1_700_000_200_000)
        try await store.receipt(Self.group, from: PresentationStore.bob, at: "$later", readAt: 1_700_000_300_000)

        // Act
        let shown = try await Self.summary(of: Self.group, thread: .main, in: store)

        // Assert
        #expect(shown?.event == (try EventId("$own")))
        #expect(shown?.readers.map(\.reader.user) == [PresentationStore.bob, PresentationStore.alice])
        #expect(shown?.readers.map(\.name) == [.named(UserText("Bob")), .named(UserText("Alice"))])
        #expect(shown?.count == 2)
        await store.release()
    }

    /// A receipt at an event before the own message does not count: the status line still says "Delivered".
    @Test func receiptBeforeOwnMessageDoesNotCount() async throws {
        // Arrange
        let store = try await Self.group(messages: [TestMessage("$m1", in: Self.group, body: "first", at: 1_700_000_100_000), Self.own("$own", at: 2)])
        try await store.receipt(Self.group, from: PresentationStore.alice, at: "$m1")

        // Act
        let shown = try await Self.summary(of: Self.group, thread: .main, in: store)

        // Assert
        #expect(shown?.event == (try EventId("$own")))
        #expect(shown?.readers.isEmpty == true)
        await store.release()
    }

    /// The account's own receipt and an ignored user's never count; Alice's does.
    @Test func ownAndIgnoredUsersNeverCount() async throws {
        // Arrange
        let store = try await Self.group(messages: [Self.own("$own", at: 1)])
        try await store.receipt(Self.group, from: PresentationStore.me, at: "$own")
        try await store.receipt(Self.group, from: PresentationStore.bob, at: "$own")
        try await store.receipt(Self.group, from: PresentationStore.alice, at: "$own")
        try await store.ignore([PresentationStore.bob])

        // Act
        let shown = try await Self.summary(of: Self.group, thread: .main, in: store)

        // Assert
        #expect(shown?.readers.map(\.reader.user) == [PresentationStore.alice])
        await store.release()
    }

    /// A receipt of thread R counts on the newest own reply of R and not on the main timeline; a `main` receipt never
    /// marks the thread reply read.
    @Test func threadReceiptCountsOnlyInItsThread() async throws {
        // Arrange
        let reply = TestMessage(
            "$reply", in: Self.group, from: PresentationStore.me,
            content: #"{"msgtype":"m.text","body":"in thread","m.relates_to":{"rel_type":"m.thread","event_id":"$root"}}"#, at: 1_700_000_103_000)
        let store = try await Self.group(messages: [
            Self.own("$ownMain", at: 1), TestMessage("$root", in: Self.group, body: "root", at: 1_700_000_102_000), reply,
        ])
        try await store.receipt(Self.group, from: PresentationStore.alice, at: "$reply", thread: "$root")
        try await store.receipt(Self.group, from: PresentationStore.bob, at: "$reply", thread: "main")

        // Act
        let inThread = try await Self.summary(of: Self.group, thread: .thread(root: try EventId("$root")), in: store)
        let inMain = try await Self.summary(of: Self.group, thread: .main, in: store)

        // Assert
        #expect(inThread?.event == (try EventId("$reply")))
        #expect(inThread?.readers.map(\.reader.user) == [PresentationStore.alice])
        #expect(inMain?.event == (try EventId("$ownMain")))
        #expect(inMain?.readers.map(\.reader.user) == [PresentationStore.bob])
        await store.release()
    }

    /// In a room of two, the summary carries when the other person read the message ("Read 9:41 AM").
    @Test func oneToOneSummaryCarriesTheReadTime() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.pair, name: "Alice", members: [PresentationStore.alice])
        try await store.sync([TestMessage("$own", in: Self.pair, from: PresentationStore.me, body: "hi", at: 1_700_000_101_000)])
        try await store.receipt(Self.pair, from: PresentationStore.alice, at: "$own", readAt: 1_700_000_400_000)

        // Act
        let shown = try await Self.summary(of: Self.pair, thread: .main, in: store)

        // Assert
        #expect(shown?.room == .oneToOne)
        #expect(shown?.oneToOneReadTime == .readAt(ServerInstant(milliseconds: 1_700_000_400_000)))
        await store.release()
    }

    /// A group room (the account, Alice, Bob and Carol) holding `messages`.
    static func group(messages: [TestMessage]) async throws -> PresentationStore {
        let store = try await PresentationStore.make()
        try await store.join(Self.group, name: "Group", members: [PresentationStore.alice, PresentationStore.bob, Self.carol])
        try await store.sync(messages)
        return store
    }

    /// An own text message of the group room, `offset` seconds after the first.
    static func own(_ id: String, at offset: Int64) -> TestMessage {
        TestMessage(id, in: Self.group, from: PresentationStore.me, body: "mine", at: 1_700_000_100_000 + offset * 1_000)
    }

    /// The readers a fresh model shows once it applied its first read.
    static func summary(of room: RoomId, thread: ThreadSelection, in store: PresentationStore) async throws -> ShownReaders? {
        let model = ReadersSummaryModel(room: room, thread: thread, account: PresentationStore.me, readers: store.readers, feed: store.feed)
        await model.applied(atLeast: 1)
        guard case .readers(let shown) = model.summary else {
            return nil
        }
        return shown
    }
}
