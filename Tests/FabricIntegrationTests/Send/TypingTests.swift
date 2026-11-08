import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Typing notifications against tuwunel (DC 12.1 `sync.typing`, `typing.yaml`, `typing_notifications.md`): the oracle
/// is nio, whose own sync parses the room's `m.typing` events, and the proxy, which counts the `PUT`s Fabric sent.
@Suite(.scratchDirectory)
struct TypingTests {
    /// Alice's typing command, imported as the owner does, reaches Bob: nio's sync shows her among the room's typers;
    /// her stop then clears her from the list. The proxy saw exactly two typing `PUT`s, both answered 200 (one per
    /// command: the stop is Fabric's request, not only the server's 10 s timeout).
    ///
    /// nio's wait for a typing state has no end of its own, so each command's intent settles and its `PUT` is required
    /// finished with 200 before nio waits. With sync off the wait for a settlement fails at once at idle when the intent
    /// is stuck or sleeps a retry. An intent that failed for good settles as gone too (`PublishTypingKind.failing` drops
    /// it, as a sent one is dropped), so the count of finished `PUT`s is what tells a sent state from a dropped one.
    @Test
    func typingBehavesAgainstTuwunel() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let bob = try await fixture.keyPeer("bob")
            let room = try await fixture.createRoom(name: "Typing", invite: [bob.account.userID])
            try await bob.join(room)
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.awaitJoin(room)
            let logStart = (try await fixture.net.proxy.log().last?.index ?? -1) + 1
            let alice = fixture.alice
            let alicesTyping = SetTyping(userId: alice, roomId: room, request: SetTypingRequest(typing: false)).path.encoded
            let proxy = fixture.net.proxy

            // Act
            let observed = try await owner.running(sync: .off) { _ in
                let start = try await owner.submit(SetTypingCommand(room: room, typing: .typing), lane: .independent)
                _ = try await owner.settled(start, "the typing start settles")
                let started = try await proxy.finishedLog(since: logStart) { $0.method == "PUT" && $0.path.contains("/typing/") }
                try #require(started.count == 1)
                try #require(started.allSatisfy { $0.path == alicesTyping && $0.progress == .finished && $0.status == 200 })
                let typing = try await bob.waitForTyping(of: alice, in: room, typing: true)
                let stop = try await owner.submit(SetTypingCommand(room: room, typing: .stopped), lane: .independent)
                _ = try await owner.settled(stop, "the typing stop settles")
                let both = try await proxy.finishedLog(since: logStart) { $0.method == "PUT" && $0.path.contains("/typing/") }
                try #require(both.count == 2)
                try #require(both.allSatisfy { $0.path == alicesTyping && $0.progress == .finished && $0.status == 200 })
                let stopped = try await bob.waitForTyping(of: alice, in: room, typing: false)
                return ObservedTyping(typing: typing, stopped: stopped)
            }
            await owner.release()
            let puts = try await proxy.finishedLog(since: logStart) { $0.method == "PUT" && $0.path.contains("/typing/") }
            await bob.stop()

            // Assert
            #expect(observed.typing.matched)
            #expect(observed.typing.users.contains(alice.rawValue))
            #expect(observed.stopped.matched)
            #expect(!observed.stopped.users.contains(alice.rawValue))
            #expect(puts.count == 2)
            #expect(puts.allSatisfy { $0.progress == .finished && $0.status == 200 })
        }
    }
}

/// What Bob's nio saw after each of Alice's commands.
private struct ObservedTyping: Sendable {
    /// After the start.
    let typing: TypingObservation
    /// After the stop.
    let stopped: TypingObservation
}

/// The typers nio held when a wait for a typing state ended.
struct TypingObservation: Sendable, Equatable {
    /// Whether the awaited state was seen (the wait ends only when it is).
    let matched: Bool
    /// The users of the last typing notice nio applied.
    let users: [String]
}

/// The typing command of `ext_sync_typing.py`.
extension NioPeer {
    /// Syncs until `room`'s typers include `user` (`typing`) or not: nio long-polls the server for the room's typing
    /// notices, with no deadline of its own.
    func waitForTyping(of user: UserId, in room: RoomId, typing: Bool) async throws -> TypingObservation {
        let result = try await peer.send(
            "ext_sync_wait_typing", ["room": .string(room.rawValue), "user_id": .string(user.rawValue), "typing": .bool(typing)])
        return TypingObservation(matched: try result.decode(Bool.self, at: "matched"), users: try result.decode([String].self, at: "users"))
    }
}
