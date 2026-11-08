import FabricCore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// Typing and presence from `/sync` responses in the engine's in-memory maps (DC 6.4 "Ephemeral"; spec
/// `typing_notifications.md`, `presence.md`), one gated response at a time: the test reads the maps after each response
/// before the next one exists, so every assertion is about exactly one response.
@Suite(.scratchDirectory)
struct EphemeralTypingTests {
    /// Room A.
    static let roomA = "!a:example.org"
    /// Room B.
    static let roomB = "!b:example.org"
    /// Alice's avatar.
    static let avatar = "mxc://example.org/alice"

    /// The spec's REPLACE rule: each response's `m.typing` list replaces the room's whole list (Alice is gone once a list
    /// without her arrives), an empty list clears it, a response without `m.typing` for the room changes nothing, and
    /// another room's list is untouched. The change count moves once per response that carried typing.
    @Test func typingListOfEachResponseReplacesTheRoomsWholeList() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let server = GatedSyncServer()
        let time = ManualTimeSource().timeSource
        let at = time.continuousNow
        let ephemeral = EphemeralState()
        let stop = SyncStopSwitch()
        let engine = SyncEngine(parts: local.parts(sender: server, time: time, ephemeral: ephemeral), stop: stop)
        let a = try RoomId(Self.roomA)
        let b = try RoomId(Self.roomB)
        let alice = try UserId("@alice:example.org")
        let bob = try UserId("@bob:example.org")
        let carol = try UserId("@carol:example.org")
        let running = Task { try await engine.run() }

        // Act
        server.release(Self.first(typingA: ["@alice:example.org", "@bob:example.org"], typingB: ["@carol:example.org"]), receivedAt: at)
        await server.requests(atLeast: 2)
        let afterFirst = ephemeral.snapshot()
        server.release(Self.typing(in: Self.roomA, ["@bob:example.org"], next: "s2"), receivedAt: at)
        await server.requests(atLeast: 3)
        let afterSecond = ephemeral.snapshot()
        server.release(Self.typing(in: Self.roomA, [], next: "s3"), receivedAt: at)
        await server.requests(atLeast: 4)
        let afterThird = ephemeral.snapshot()
        server.release(SyntheticSync.response(nextBatch: "s4"), receivedAt: at)
        await server.requests(atLeast: 5)
        let afterFourth = ephemeral.snapshot()
        stop.request(.terminating)
        _ = await running.result

        // Assert
        #expect(afterFirst.typing == [a: [alice, bob], b: [carol]])
        #expect(afterSecond.typing == [a: [bob], b: [carol]])
        #expect(afterThird.typing == [a: [], b: [carol]])
        #expect(afterFourth.typing == [a: [], b: [carol]])
        #expect([afterFirst.revision, afterSecond.revision, afterThird.revision, afterFourth.revision] == [1, 2, 3, 3])
    }

    /// Every observer of the maps gets its own wakeup for one response's typing: the room's typing line and the sidebar
    /// both refresh (a single shared stream, or a publish that wakes only one subscriber, leaves the other with nothing
    /// buffered). Each stream is read once the engine has asked for the next response, so the response is recorded, and
    /// the read ends the stream: a buffered wakeup is delivered, a missing one reads as the stream's end.
    @Test func typingFanOutBuffersAWakeupForEveryObserver() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let server = GatedSyncServer()
        let time = ManualTimeSource().timeSource
        let ephemeral = EphemeralState()
        let stop = SyncStopSwitch()
        let engine = SyncEngine(parts: local.parts(sender: server, time: time, ephemeral: ephemeral), stop: stop)
        let first = ephemeral.changes()
        let second = ephemeral.changes()
        let running = Task { try await engine.run() }

        // Act
        server.release(Self.first(typingA: ["@alice:example.org"], typingB: []), receivedAt: time.continuousNow)
        await server.requests(atLeast: 2)
        stop.request(.terminating)
        _ = await running.result
        let firstWoke = await Self.bufferedWakeup(in: first)
        let secondWoke = await Self.bufferedWakeup(in: second)
        let typing = ephemeral.snapshot().typing[try RoomId(Self.roomA)]

        // Assert
        #expect(firstWoke)
        #expect(secondWoke)
        #expect(typing == [try UserId("@alice:example.org")])
    }

    /// Whether `stream` holds a wakeup, read without waiting: the read runs in a cancelled task, which ends the stream,
    /// and an ended `TrackedStream` still hands out what it buffered before it reports its end.
    static func bufferedWakeup(in stream: TrackedStream<Void>) async -> Bool {
        let read = Task {
            var wakeups = stream.makeAsyncIterator()
            return await wakeups.next() != nil
        }
        read.cancel()
        return await read.value
    }

    /// Each user's newest report wins whole (Alice's `currently_active` goes with her older report), Bob keeps his, a
    /// field of the wrong JSON type is absent while the user is still listed, an event without a sender is not recorded,
    /// and a report keeps every field `presence.md` defines: the last-active instant (arrival minus `last_active_ago`),
    /// the status message, the name and the avatar.
    @Test func presenceReportKeepsEveryFieldWithTheNewestReportWinning() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let server = GatedSyncServer()
        let time = ManualTimeSource().timeSource
        let arrival = time.continuousNow
        let later = arrival.advanced(by: .seconds(30))
        let ephemeral = EphemeralState()
        let stop = SyncStopSwitch()
        let engine = SyncEngine(parts: local.parts(sender: server, time: time, ephemeral: ephemeral), stop: stop)
        let first = [
            SyntheticSync.presence(
                sender: "@alice:example.org",
                content: #"{"presence":"unavailable","currently_active":false,"last_active_ago":120000,"status_msg":"in a meeting","displayname":"Alice","avatar_url":"\#(Self.avatar)"}"#),
            SyntheticSync.presence(sender: "@bob:example.org", content: #"{"presence":"online","currently_active":true,"status_msg":""}"#),
            SyntheticSync.presence(sender: "@carol:example.org", content: #"{"presence":5,"currently_active":"yes","last_active_ago":"long","status_msg":7}"#),
            #"{"type":"m.presence","content":{"presence":"online"}}"#,
        ]
        let second = [SyntheticSync.presence(sender: "@alice:example.org", content: #"{"presence":"offline","last_active_ago":1000}"#)]
        let alice = try UserId("@alice:example.org")
        let bob = try UserId("@bob:example.org")
        let carol = try UserId("@carol:example.org")
        let running = Task { try await engine.run() }

        // Act
        server.release(SyntheticSync.response(nextBatch: "s1", presence: first), receivedAt: arrival)
        await server.requests(atLeast: 2)
        let afterFirst = ephemeral.snapshot().presence
        server.release(SyntheticSync.response(nextBatch: "s2", presence: second), receivedAt: later)
        await server.requests(atLeast: 3)
        let afterSecond = ephemeral.snapshot().presence
        stop.request(.terminating)
        _ = await running.result

        // Assert
        #expect(afterFirst[alice]?.lastActive == .at(arrival.advanced(by: .seconds(-120))))
        #expect(afterFirst[alice]?.statusMessage == "in a meeting")
        #expect(afterFirst[alice]?.displayName == "Alice")
        #expect(afterFirst[alice]?.avatarURL == (try MxcUri(Self.avatar)))
        #expect(afterFirst[alice]?.received == arrival)
        #expect(afterFirst[bob]?.statusMessage == nil)
        #expect(afterFirst[bob]?.lastActive == .notReported)
        #expect(Set(afterSecond.keys) == [alice, bob, carol])
        #expect(afterSecond[alice]?.state == "offline")
        #expect(afterSecond[alice]?.currentlyActive == nil)
        #expect(afterSecond[alice]?.statusMessage == nil)
        #expect(afterSecond[alice]?.lastActive == .at(later.advanced(by: .seconds(-1))))
        #expect(afterSecond[bob]?.state == "online")
        #expect(afterSecond[bob]?.currentlyActive == true)
        #expect(afterSecond[carol].map { $0.state == nil && $0.currentlyActive == nil && $0.lastActive == .notReported && $0.statusMessage == nil } == true)
    }

    /// The first response: both rooms joined with their base state, each with its typing list.
    static func first(typingA: [String], typingB: [String]) -> [UInt8] {
        SyntheticSync.response(nextBatch: "s1", joined: [room(Self.roomA, typing: typingA), room(Self.roomB, typing: typingB)])
    }

    /// A response carrying only `room`'s typing list.
    static func typing(in room: String, _ users: [String], next: String) -> [UInt8] {
        SyntheticSync.response(nextBatch: next, joined: [#""\#(room)":{"ephemeral":{"events":[\#(event(users))]}}"#])
    }

    /// A joined room with its base state, the own join and a typing list.
    static func room(_ id: String, typing users: [String]) -> String {
        let state = SyntheticSync.baseState(room: id, creator: "@alice:example.org", encrypted: false) + [SyntheticSync.ownJoin(of: id, user: LocalEngine.me.rawValue)]
        return #""\#(id)":{"state_after":{"events":[\#(state.joined(separator: ","))]},"timeline":{"events":[],"limited":false,"prev_batch":"p_\#(id)"},"ephemeral":{"events":[\#(event(users))]}}"#
    }

    /// An `m.typing` event listing `users`.
    static func event(_ users: [String]) -> String {
        #"{"type":"m.typing","content":{"user_ids":[\#(users.map { "\"\($0)\"" }.joined(separator: ","))]}}"#
    }
}
