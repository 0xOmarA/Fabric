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
    /// Another room, whose join is a membership commit the model wakes on.
    static let other = try! RoomId("!other:example.org")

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

    /// A typing change that arrives while a membership-woken read is in flight is read only after that read is shown:
    /// Bob's list is shown and then the empty list that replaced it, never the other way round. The next snapshot is
    /// taken only once the previous read was applied (two listeners reading at once could apply the older list last and
    /// leave "Bob is typing" on screen with nothing to wake the model again).
    @Test func typingChangeDuringAMembershipReadIsShownAfterIt() async throws {
        // Arrange
        let store = try await Self.prepared()
        let source = ScriptedEphemeral()
        let model = TypingModel(source: source, room: Self.room, account: PresentationStore.me, readers: store.readers, feed: store.feed)
        source.recordAtEverySnapshot { MainActor.assumeIsolated { model.applications } }
        await model.applied(atLeast: 1)
        source.setTyping([PresentationStore.bob], in: Self.room)
        await model.applied(atLeast: 2)
        source.replaceTypingAfterNextSnapshot([], in: Self.room)

        // Act
        try await store.join(Self.other, name: "Other")
        await model.applied(atLeast: 4)
        let applicationsAtSnapshots = source.stopRecording()

        // Assert
        #expect(applicationsAtSnapshots == [0, 1, 2, 3])
        #expect(model.typing.isEmpty)
        #expect(model.applications == 4)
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
    /// The maps and the test's hooks.
    private let state = Mutex(ScriptedEphemeralState())
    /// The observers.
    private let wakes = EphemeralWakes()

    /// Empty maps.
    init() {}

    /// The maps now; a replacement armed with `replaceTypingAfterNextSnapshot` is made right after this snapshot is
    /// taken, and its observers woken, as a response arriving between the snapshot and the read's end would.
    func snapshot() -> EphemeralMaps {
        let taken = state.withLock { state in
            if let probe = state.probe {
                state.recorded.append(probe())
            }
            let maps = state.maps
            guard let replacement = state.replacement else {
                return ScriptedSnapshot(maps: maps, replaced: false)
            }
            state.replacement = nil
            state.maps.typing[replacement.room] = replacement.users
            return ScriptedSnapshot(maps: maps, replaced: true)
        }
        if taken.replaced {
            wakes.publish()
        }
        return taken.maps
    }

    /// A stream of the caller's own.
    func changes() -> TrackedStream<Void> {
        wakes.subscribe()
    }

    /// Replaces `room`'s typing list with `users`, as a response's `m.typing` does, and wakes the observers.
    func setTyping(_ users: [UserId], in room: RoomId) {
        state.withLock { $0.maps.typing[room] = users }
        wakes.publish()
    }

    /// Empties the maps, as the relay does when the lease ends, and wakes the observers.
    func stopSync() {
        state.withLock { $0.maps = EphemeralMaps() }
        wakes.publish()
    }

    /// Arms one replacement of `room`'s list with `users`, made right after the next snapshot.
    func replaceTypingAfterNextSnapshot(_ users: [UserId], in room: RoomId) {
        state.withLock { $0.replacement = ScriptedTypingReplacement(room: room, users: users) }
    }

    /// Calls `probe` at every snapshot from now on and keeps what it returns.
    func recordAtEverySnapshot(_ probe: @escaping @Sendable () -> UInt64) {
        state.withLock { $0.probe = probe }
    }

    /// Stops recording (releasing the probe) and returns what the probe returned at each snapshot, in order.
    func stopRecording() -> [UInt64] {
        state.withLock { state in
            state.probe = nil
            return state.recorded
        }
    }
}

/// What a `ScriptedEphemeral` holds.
private struct ScriptedEphemeralState: Sendable {
    /// The maps.
    var maps = EphemeralMaps()
    /// The replacement to make after the next snapshot.
    var replacement: ScriptedTypingReplacement?
    /// Called at every snapshot while recording.
    var probe: (@Sendable () -> UInt64)?
    /// What the probe returned, one entry per snapshot.
    var recorded: [UInt64] = []
}

/// A typing list to put in place after the next snapshot.
private struct ScriptedTypingReplacement: Sendable {
    /// The room.
    let room: RoomId
    /// Its new list.
    let users: [UserId]
}

/// One snapshot and whether a replacement followed it.
private struct ScriptedSnapshot: Sendable {
    /// The maps as the snapshot saw them.
    let maps: EphemeralMaps
    /// Whether an armed replacement was made after it.
    let replaced: Bool
}
