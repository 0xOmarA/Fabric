import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// `ProcessRig`'s own checks (docs/TESTING.md 2 "Processes"; PN 4.4; ES 1.13.8): real `FabricHost` processes on
/// manual clocks against tuwunel, settled and moved by one timeline. A stopped owner keeps its account through hours of
/// the waiter's time and hands it over once resumed; a non-empty answer tuwunel gives a parked long poll between two
/// advances is consumed before any clock moves, so every outcome is the same on every run and no request outlives its
/// deadline.
@Suite(.scratchDirectory)
struct ProcessRigTests {
    /// BB-A2's stop clause, sketched on the rig: the agent owns an account and is stopped with `SIGSTOP`; an app
    /// launched on the root asks it to yield (the signal waits for the stopped agent) and waits for its `owner.lock`
    /// through two minutes and then two hours of the rig's time without owning; once the agent is resumed, the signal
    /// reaches it, it yields, and the app owns the account with exactly the next generation.
    @Test func stoppedOwnerKeepsItsAccountThroughHoursAndHandsItOverOnceResumed() async throws {
        try await ProcessRig.with { rig in
            // Arrange
            let agent = try await rig.launch(.agent)
            let account = try await rig.signIn("alice", through: agent)
            let first = try await agent.waitForOwning(account.key)
            try await rig.settle()
            try await rig.stop(agent)
            let app = try await rig.launch(.app)
            try await rig.settle()

            // Act
            try await rig.advance(by: .seconds(120))
            let afterMinutes = app.ownership(of: account.key).map(\.state)
            try await rig.advance(by: .seconds(7_200))
            let afterHours = app.ownership(of: account.key).map(\.state)
            try await rig.resume(agent)
            try await rig.settle()
            let next = try await app.waitForOwning(account.key, after: first)

            // Assert
            #expect(!afterMinutes.contains("owning"))
            #expect(!afterHours.contains("owning"))
            #expect(next == first + 1)
            #expect(agent.ownership(of: account.key).compactMap(\.generation) == [first])
        }
    }

    /// The plain handover from a running agent, its long poll parked at its listener: an app launched on the root asks
    /// the agent to yield, the agent cancels the byte-less poll and lets the account go, and the app owns it with
    /// exactly the next generation, all in one settle. The agent's listener still holds the cancelled poll open and
    /// parked until its own timer ends it; it counts it abandoned, so the timeline does not wait for an exchange the
    /// agent no longer has.
    @Test func runningAgentHandsItsAccountOverWhileItsCancelledPollIsStillParked() async throws {
        try await ProcessRig.with { rig in
            // Arrange
            let agent = try await rig.launch(.agent)
            let account = try await rig.signIn("alice", through: agent)
            let first = try await agent.waitForOwning(account.key)
            try await rig.settle()
            let polling = try await agent.listener.pending()

            // Act
            let app = try await rig.launch(.app)
            try await rig.settle()
            let next = try await app.waitForOwning(account.key, after: first)
            let left = try await agent.listener.pending()

            // Assert
            #expect(polling.inFlight == 1)
            #expect(polling.abandoned == 0)
            #expect(next == first + 1)
            #expect(left.inFlight == 1)
            #expect(left.parked == 1)
            #expect(left.abandoned == 1)
            #expect(agent.ownership(of: account.key).compactMap(\.generation) == [first])
        }
    }

    /// The agent's long poll is parked at its listener when a peer sends a message to its room: tuwunel answers the
    /// poll at once, between two advances. The timeline settles the agent with that answer consumed before it moves any
    /// clock, so through the next minute every `/sync` ends at its listener's virtual timeout with a 200 (none is cut by
    /// the host's first-byte deadline, which would end it unanswered and repeat it), one long poll is left parked, and
    /// the message is in the agent's store.
    @Test func answerTuwunelGivesBetweenTwoAdvancesIsConsumedBeforeAnyClockMoves() async throws {
        try await ProcessRig.with { rig in
            // Arrange
            let bob = try await rig.tenant.registerUser(prefix: "bob")
            let alice = try await rig.tenant.registerUser(prefix: "alice")
            let room = try await rig.sharedRoom(createdBy: bob, joinedBy: alice)
            let agent = try await rig.launch(.agent)
            let account = try await rig.signIn(alice, through: agent)
            _ = try await agent.waitForOwning(account.key)
            try await rig.settle()
            try await rig.advance(by: .seconds(10))
            let parked = try await agent.listener.log().filter { $0.path == SystemSync.path && $0.progress == .inFlight }

            // Act
            let message = try await rig.send("between two advances", to: room, as: bob)
            let answered = try await agent.listener.finishedLog(since: parked.first?.index ?? 0) { $0.index == parked.first?.index }
            try await rig.advance(by: .seconds(60))
            let syncs = try await agent.listener.log(since: parked.first?.index ?? 0).filter { $0.path == SystemSync.path }
            let stored = try await agent.timeline(of: room, account: account.key).map(\.event)

            // Assert
            #expect(parked.count == 1)
            #expect(answered.map(\.status) == [200])
            #expect(syncs.map(\.status) == [200, 200, 200, nil])
            #expect(syncs.map(\.progress) == [.finished, .finished, .finished, .inFlight])
            #expect(stored.contains(message.rawValue))
        }
    }
}

extension ProcessRig {
    /// A room `creator` creates at the server with `member` invited, and `member` joins, both directly at tuwunel.
    fileprivate func sharedRoom(createdBy creator: TestAccount, joinedBy member: TestAccount) async throws -> RoomId {
        let created = try await tenant.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/createRoom", body: ["name": "Shared", "invite": [.string(member.userID.rawValue)]]),
            as: creator
        ).requiring(status: 200..<300, path: "createRoom")
        let room = try created.document().root.decode(RoomId.self, at: "room_id")
        _ = try await tenant.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/join/\(room.rawValue)", body: [:]), as: member)
            .requiring(status: 200..<300, path: "join")
        return room
    }

    /// Sends a text message to `room` as `sender` directly at tuwunel; returns its event ID.
    fileprivate func send(_ body: String, to room: RoomId, as sender: TestAccount) async throws -> EventId {
        let response = try await tenant.request(
            RawAdminRequest(
                method: .put, path: "/_matrix/client/v3/rooms/\(room.rawValue)/send/m.room.message/between-two-advances",
                body: ["msgtype": "m.text", "body": .string(body)]),
            as: sender
        ).requiring(status: 200..<300, path: "send")
        return try response.document().root.decode(EventId.self, at: "event_id")
    }
}
