import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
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
    /// exactly the next generation, all in one settle. The agent's first long poll waits on its listener's clock before
    /// it is forwarded (a request delay of the poll's own 30 s), so only that clock ends it: a virtual long poll asks
    /// tuwunel for Alice's news, and anything written for her (her own device-list changes after the sign-in, which
    /// tuwunel may answer later than the settle that followed their write) would answer it at whatever moment the server
    /// got to it. The listener still holds the cancelled poll open and parked; it counts it abandoned, so the timeline
    /// does not wait for an exchange the agent no longer has.
    @Test func runningAgentHandsItsAccountOverWhileItsCancelledPollIsStillParked() async throws {
        try await ProcessRig.with { rig in
            // Arrange
            let agent = try await rig.launch(.agent)
            _ = try await agent.listener.addRule(SystemSync.longPoll, .delay(.seconds(30), at: .request), times: 1)
            let account = try await rig.signIn("alice", through: agent)
            let first = try await agent.waitForOwning(account.key)
            try await rig.settle()
            let polling = try await agent.listener.pending()

            // Act
            let app = try await rig.launch(.app)
            try await rig.settle()
            let next = try await app.waitForOwning(account.key, after: first)
            let left = try await agent.listener.pending()
            let held = try await agent.listener.log().filter { $0.path == SystemSync.path && $0.progress == .inFlight }

            // Assert
            #expect(polling.inFlight == 1)
            #expect(polling.abandoned == 0)
            #expect(next == first + 1)
            #expect(left.inFlight == 1)
            #expect(left.parked == 1)
            #expect(left.abandoned == 1)
            #expect(held.map(\.faults) == [["delay"]])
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

    /// The host limit counts the hosts running at once: the agent owns, and three apps launch one after another, each
    /// owning with the next generation and quitting, the agent owning again with the next one after each. The third app
    /// is the rig's fourth launch, which a limit of three on launches would refuse, while never more than two hosts run.
    @Test func hostsThatQuitNoLongerCountTowardsTheRunningLimit() async throws {
        try await ProcessRig.with { rig in
            // Arrange
            let agent = try await rig.launch(.agent)
            let account = try await rig.signIn("alice", through: agent)
            var generations = [try await agent.waitForOwning(account.key)]
            try await rig.settle()

            // Act
            for _ in 0..<3 {
                let app = try await rig.launch(.app)
                try await rig.settle()
                generations.append(try await app.waitForOwning(account.key, after: generations.last))
                try await app.quit()
                generations.append(try await agent.waitForOwning(account.key, after: generations.last))
                try await rig.settle()
            }
            let first = try #require(generations.first)

            // Assert
            #expect(rig.launched.count == 4)
            #expect(rig.launched.filter { !$0.system.hasExited }.count == 1)
            #expect(generations == Array(first...(first + 6)))
        }
    }

    /// A rig over a server of its own takes only a configuration the farm refuses to share: asked for the standard
    /// configuration it throws `shareableConfiguration` and never runs its body, so a test that a tenant serves cannot
    /// start a server of its own through it.
    @Test func ownedServerRigRefusesAConfigurationTheFarmShares() async {
        // Arrange
        let variant = InstanceVariant(suite: "system", configuration: .standard)
        let ran = Mutex(false)

        // Act
        let failure = await #expect(throws: ProcessRigFailure.self) {
            try await OwnedServerProcessRig.with(variant: variant) { _ in
                ran.withLock { $0 = true }
            }
        }

        // Assert
        #expect(failure == .shareableConfiguration)
        #expect(!ran.withLock { $0 })
    }

    /// A rig over a server of its own, of a configuration the farm refuses to share (the real media rate limit), runs
    /// its hosts as a tenant's rig does: the agent signs in a user of that server, owns, and settles with its long poll
    /// parked at its listener; a message bob sends there reaches the agent, and once the rig settled the agent's store
    /// holds the message once.
    ///
    /// The rig moves 60 s, two long polls' time, before it reads the store. tuwunel may answer the parked poll with an
    /// answer it built before the message (Alice's own device-list changes from her sign-in), and its answer to the
    /// next poll may still be on its way when a settle ends, since a virtual long poll counts as parked while it waits
    /// for tuwunel. Every poll ends at its listener's deadline at the latest, with an ask from its own token that holds
    /// all that came before; and after the one answer tuwunel built before the send, every answer holds the message. So
    /// the poll parked at the send has ended by 30 s and the poll after it by 60 s.
    @Test func ownedServerRigBringsAMessageSentAtItsServerIntoTheAgentsStoreOnce() async throws {
        try await OwnedServerProcessRig.with(variant: InstanceVariant(suite: "system", media: .createRateLimited)) { rig in
            // Arrange
            let bob = try await rig.instance.registerUser(prefix: "bob")
            let alice = try await rig.instance.registerUser(prefix: "alice")
            let room = try await OwnedRigRooms.room(createdBy: bob, joinedBy: alice, on: rig)
            let agent = try await rig.launch(.agent)
            let account = try await rig.signIn(alice, through: agent)
            _ = try await agent.waitForOwning(account.key)
            try await rig.settle()
            let poll = try await agent.parkedPoll()

            // Act
            let message = try await rig.send("m.room.message", ["msgtype": "m.text", "body": "owned"], to: room, as: bob)
            try await rig.advance(by: .seconds(60))
            let answered = try await agent.listener.finishedLog(since: poll) { $0.index == poll }
            try await rig.settle()
            let stored = try await agent.eventStates([message], account: account.key)

            // Assert
            #expect(answered.map(\.status) == [200])
            #expect(stored.map(\.event) == [message.rawValue])
            #expect(stored.map(\.placements) == [1])
        }
    }
}

/// Rooms the owned-server rig's check makes directly at its server.
private enum OwnedRigRooms {
    /// A room `creator` creates on `rig`'s server with `member` invited, and `member` joins.
    static func room(createdBy creator: TestAccount, joinedBy member: TestAccount, on rig: OwnedServerProcessRig) async throws -> RoomId {
        let created = try await rig.instance.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/createRoom", body: ["name": "Owned", "invite": [.string(member.userID.rawValue)]]),
            as: creator
        ).requiring(status: 200..<300, path: "createRoom")
        let room = try created.document().root.decode(RoomId.self, at: "room_id")
        _ = try await rig.instance.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/join/\(room.rawValue)", body: [:]), as: member)
            .requiring(status: 200..<300, path: "join")
        return room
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
