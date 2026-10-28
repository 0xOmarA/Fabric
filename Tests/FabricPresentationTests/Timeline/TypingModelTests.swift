import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Synchronization
import Testing

/// Who is typing in a room (`TypingModel`; spec `typing_notifications.md`): the account's typing map for the room
/// without the account's own user, the server's whole list each time, empty once the account's sync stops.
@MainActor
@Suite(.scratchDirectory)
struct TypingModelTests {
    /// The room.
    static let room = try! RoomId("!typing:example.org")

    /// The account's own user is never listed; Alice is, with her name in the room.
    @Test func typingModelExcludesOwnUser() async throws {
        // Arrange
        let store = try await Self.prepared()
        let source = ScriptedEphemeral()
        let model = TypingModel(source: source, room: Self.room, account: PresentationStore.me, readers: store.readers, feed: store.feed)
        await model.applied(atLeast: 1)

        // Act
        source.setTyping([PresentationStore.me, PresentationStore.alice], in: Self.room)
        await model.applied(atLeast: 2)

        // Assert
        #expect(model.typing == [TypingMember(user: PresentationStore.alice, name: .named(UserText("Alice")))])
        await store.release()
    }

    /// A list without Alice replaces the one with her: the model shows the map's list for the room as it is, never a
    /// union with what it showed before.
    @Test func typingListIsReplacedNotMerged() async throws {
        // Arrange
        let store = try await Self.prepared()
        let source = ScriptedEphemeral()
        let model = TypingModel(source: source, room: Self.room, account: PresentationStore.me, readers: store.readers, feed: store.feed)
        await model.applied(atLeast: 1)
        source.setTyping([PresentationStore.alice, PresentationStore.bob], in: Self.room)
        await model.applied(atLeast: 2)

        // Act
        source.setTyping([PresentationStore.bob], in: Self.room)
        await model.applied(atLeast: 3)

        // Assert
        #expect(model.typing.map(\.user) == [PresentationStore.bob])
        await store.release()
    }

    /// When the account's sync stops (the lease ends and the maps empty), the list empties.
    @Test func typingClearsWhenSyncStops() async throws {
        // Arrange
        let store = try await Self.prepared()
        let source = ScriptedEphemeral()
        let model = TypingModel(source: source, room: Self.room, account: PresentationStore.me, readers: store.readers, feed: store.feed)
        await model.applied(atLeast: 1)
        source.setTyping([PresentationStore.alice], in: Self.room)
        await model.applied(atLeast: 2)
        let before = model.typing.map(\.user)

        // Act
        source.stopSync()
        await model.applied(atLeast: 3)

        // Assert
        #expect(before == [PresentationStore.alice])
        #expect(model.typing.isEmpty)
        await store.release()
    }

    /// A store with the room, Alice and Bob joined.
    static func prepared() async throws -> PresentationStore {
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Typing", members: [PresentationStore.alice, PresentationStore.bob])
        return store
    }
}

/// Typing maps a test sets by hand, waking its observers like the account's relay.
final class ScriptedEphemeral: EphemeralReading {
    /// The maps.
    private let maps = Mutex(EphemeralMaps())
    /// The observers.
    private let wakes = EphemeralWakes()

    /// Empty maps.
    init() {}

    /// The maps now.
    func snapshot() -> EphemeralMaps {
        maps.withLock { $0 }
    }

    /// A stream of the caller's own.
    func changes() -> AsyncStream<Void> {
        wakes.subscribe()
    }

    /// Replaces `room`'s typing list with `users`, as a response's `m.typing` does, and wakes the observers.
    func setTyping(_ users: [UserId], in room: RoomId) {
        maps.withLock { $0.typing[room] = users }
        wakes.publish()
    }

    /// Empties the maps, as the relay does when the lease ends, and wakes the observers.
    func stopSync() {
        maps.withLock { $0 = EphemeralMaps() }
        wakes.publish()
    }
}
