import FabricAPI
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// DC 9.7's `RoomCapabilities` through the production composition against tuwunel (owner decision 15; the W2.6
/// repair): two accounts signed in through the production sign-in sheet and owned by one production `ProcessRuntime`,
/// the live per-room read over the owner's store, the power change written through the shared-document editor
/// (DC 13), and the server's own answers to the membership intent as the agreement check that keeps the mirror and the
/// server from diverging.
///
/// Every step waits on an event that is sure to come (docs/TESTING.md 2, "Waiting"): the sheet's state changes, the
/// coordinator's ownership changes, and commits of the accounts' own stores, read until the store holds the synced fact
/// or the intent's end whatever the capabilities answer, so a wrong answer fails an assertion instead of hanging a
/// wait. The live models are read against a fresh store snapshot taken while they are at rest, never against one older
/// than they render. No step polls or keeps a deadline; the runner's watchdog is the only hang guard, and every wait on
/// a store commit or a frame request is registered (`PendingWaits`), so a hang report names it.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomCapabilitiesIntegrationTests {
    /// Alice creates a version 12 and a version 10 room listing a moderator at 50 and invites Bob and Carol, who join.
    /// Bob's live read, once his store holds the rooms, says he may send but not kick, ban or remove others' messages.
    /// Alice raises Bob to 50 through the shared-document editor: once Bob's store holds the new level, his read allows
    /// kicking Carol (0) and still denies kicking Alice (the creator, above every level in 12, at 100 in 10) and the
    /// other moderator (50). tuwunel agrees: Bob's kick of Carol is accepted, and his kick of Alice, sent through the
    /// membership intent without asking the read, is refused with `M_FORBIDDEN` in both rooms.
    @Test func promotionFlipsTheLiveReadAndTheServerAgreesOnTheKicks() async throws {
        try await GuestScenario.with(InstanceVariant(suite: "capabilities")) { @MainActor scenario in
            // Arrange
            let alice = try await scenario.instance.registerUser(prefix: "alice")
            let bob = try await scenario.instance.registerUser(prefix: "bob")
            let carol = try await scenario.instance.registerUser(prefix: "carol")
            let moderator = try UserId("@moderator:\(alice.userID.server.rawValue)")
            let twelve = try await CapabilityRooms.create(version: "12", by: alice, inviting: [bob, carol], moderator: moderator, in: scenario)
            let ten = try await CapabilityRooms.create(version: "10", by: alice, inviting: [bob, carol], moderator: moderator, in: scenario)
            let rooms = [twelve, ten]
            for room in rooms {
                try await CapabilityRooms.join(room, as: bob, in: scenario)
                try await CapabilityRooms.join(room, as: carol, in: scenario)
            }
            let runtime = try scenario.processRuntime()
            let running = Task { await runtime.run() }
            let bobAccount = try CapabilityRooms.account(of: await scenario.signInOnTheSheet(user: bob.userID.rawValue, password: bob.password))
            let aliceAccount = try CapabilityRooms.account(of: await scenario.signInOnTheSheet(user: alice.userID.rawValue, password: alice.password))
            let bobOwner = try await scenario.acquired(bobAccount, in: runtime)
            let aliceOwner = try await scenario.acquired(aliceAccount, in: runtime)
            let frames = CapabilityFrames()
            let models = rooms.map {
                RoomCapabilitiesModel(room: $0, own: bob.userID, reader: bobOwner.readers, feed: bobOwner.feed, scheduler: frames)
            }
            let joinedState = { @Sendable (snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [RoomCapabilities]? in
                try CapabilityStore.capabilities(of: bob.userID, in: rooms, in: snapshot) { room, snapshot throws(StoreFailure) in
                    try CapabilityStore.holdsJoinedPowerState(of: room, readBy: bob.userID, in: snapshot)
                }
            }
            _ = try await CapabilityStore.held("Bob's store to hold both rooms' power state", in: bobOwner, joinedState)
            let joined = try await frames.settle(models, matching: "Bob's joined power state", in: bobOwner, joinedState)
            let before = joined.map { CapabilityAnswers($0, carol: carol.userID, alice: alice.userID, moderator: moderator) }

            // Act
            var raising: [IntentInRoom] = []
            for room in rooms {
                raising.append(IntentInRoom(intent: try await CapabilityRooms.raise(bob.userID, to: 50, in: room, through: aliceOwner), room: room))
            }
            let raises = raising
            let raised = try await CapabilityStore.held("Alice's raises of Bob to end", in: aliceOwner) { snapshot throws(StoreFailure) in
                try CapabilityStore.ends(of: raises, in: snapshot) { room, snapshot throws(StoreFailure) in
                    try CapabilityStore.level(of: bob.userID, in: room, readBy: alice.userID, in: snapshot) == 50
                }
            }
            let promotedState = { @Sendable (snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [RoomCapabilities]? in
                try CapabilityStore.capabilities(of: bob.userID, in: rooms, in: snapshot) { room, snapshot throws(StoreFailure) in
                    try CapabilityStore.level(of: bob.userID, in: room, readBy: bob.userID, in: snapshot) == 50
                }
            }
            _ = try await CapabilityStore.held("Bob's store to hold his level 50 in both rooms", in: bobOwner, promotedState)
            let promoted = try await frames.settle(models, matching: "Bob's promoted power state", in: bobOwner, promotedState)
            let after = promoted.map { CapabilityAnswers($0, carol: carol.userID, alice: alice.userID, moderator: moderator) }
            let carolKick = IntentInRoom(intent: try await CapabilityRooms.kick(carol.userID, in: twelve, through: bobOwner), room: twelve)
            let carolEnd = try await CapabilityStore.held("Bob's kick of Carol to end", in: bobOwner) { snapshot throws(StoreFailure) in
                try CapabilityStore.ends(of: [carolKick], in: snapshot) { room, snapshot throws(StoreFailure) in
                    try CapabilityStore.membership(of: carol.userID, in: room, readBy: bob.userID, in: snapshot) == .leave
                }
            }
            let carolOnServer = try await GuestRooms.membership(of: carol.userID, in: twelve, as: alice, scenario: scenario)
            var kicking: [IntentInRoom] = []
            for room in rooms {
                kicking.append(IntentInRoom(intent: try await CapabilityRooms.kick(alice.userID, in: room, through: bobOwner), room: room))
            }
            let aliceKicks = kicking
            let aliceEnds = try await CapabilityStore.held("Bob's kicks of Alice to end", in: bobOwner) { snapshot throws(StoreFailure) in
                try CapabilityStore.ends(of: aliceKicks, in: snapshot) { room, snapshot throws(StoreFailure) in
                    try CapabilityStore.membership(of: alice.userID, in: room, readBy: bob.userID, in: snapshot) == .leave
                }
            }
            var aliceOnServer: [String] = []
            for room in rooms {
                aliceOnServer.append(try await GuestRooms.membership(of: alice.userID, in: room, as: alice, scenario: scenario))
            }
            await runtime.quit(.terminating)
            await running.value

            // Assert
            for answers in before {
                #expect(answers.kickCarol == .denied(.belowLevel(RequiredLevel(source: .kick, level: 50))))
                #expect(answers.banCarol == .denied(.belowLevel(RequiredLevel(source: .ban, level: 50))))
                #expect(answers.redactOthers == .denied(.belowLevel(RequiredLevel(source: .redact, level: 50))))
                #expect(answers.sendMessage == .allowed)
            }
            #expect(raised == [.applied, .applied])
            #expect(after.map(\.kickCarol) == [.allowed, .allowed])
            #expect(after.map(\.kickAlice) == [.denied(.targetNotOutranked(.creator)), .denied(.targetNotOutranked(.level(100)))])
            #expect(after.map(\.kickModerator) == [.denied(.targetNotOutranked(.level(50))), .denied(.targetNotOutranked(.level(50)))])
            #expect(after.map(\.aliceRole) == [.known(.creator), .known(.admin)])
            #expect(carolEnd == [.applied])
            #expect(carolOnServer == "leave")
            let forbidden = IntentEnd.failed(.known(.rejected(try ErrorCode("M_FORBIDDEN"))))
            #expect(aliceEnds == [forbidden, forbidden])
            #expect(aliceOnServer == ["join", "join"])
        }
    }
}

/// What Bob's capabilities answer at one moment.
struct CapabilityAnswers: Sendable {
    /// Kicking Carol, at 0.
    let kickCarol: CapabilityVerdict
    /// Banning Carol.
    let banCarol: CapabilityVerdict
    /// Kicking Alice, the creator.
    let kickAlice: CapabilityVerdict
    /// Kicking the other moderator, at 50.
    let kickModerator: CapabilityVerdict
    /// Removing another member's message.
    let redactOthers: CapabilityVerdict
    /// Sending a message.
    let sendMessage: CapabilityVerdict
    /// Alice's role.
    let aliceRole: Knowledge<RoomRole>

    /// The type of a text message.
    static let message = try! EventType("m.room.message")

    /// The answers of `capabilities`.
    init(_ capabilities: RoomCapabilities, carol: UserId, alice: UserId, moderator: UserId) {
        kickCarol = capabilities.kick(carol)
        banCarol = capabilities.ban(carol)
        kickAlice = capabilities.kick(alice)
        kickModerator = capabilities.kick(moderator)
        redactOthers = capabilities.redact(.others)
        sendMessage = capabilities.send(Self.message)
        aliceRole = capabilities.role(of: alice)
    }
}

/// The rooms, power changes and membership requests of the capabilities test.
enum CapabilityRooms {
    /// A private room of `version` created by `creator`, inviting `invited`, with `moderator` at 50 (and, before version
    /// 12, the creator at 100, since `users` replaces the server's default list).
    static func create(version: String, by creator: TestAccount, inviting invited: [TestAccount], moderator: UserId, in scenario: GuestScenario)
        async throws -> RoomId
    {
        var users: [JSONObject.Member] = [JSONObject.Member(key: JSONKey(moderator.rawValue), value: 50)]
        if version != "12" {
            users.append(JSONObject.Member(key: JSONKey(creator.userID.rawValue), value: 100))
        }
        let body: JSONValue = [
            "room_version": .string(version), "invite": .array(invited.map { .string($0.userID.rawValue) }),
            "power_level_content_override": ["users": .object(JSONObject(members: users))],
        ]
        let text = try await scenario.instance.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: body), as: creator)
            .requiring(status: 200..<300, path: "createRoom").document().root.decode(String.self, at: "room_id")
        return try RoomId(text)
    }

    /// The account a sign-in through the sheet created; anything but `signedIn` fails the test's step.
    static func account(of state: SignInState) throws -> AccountKey {
        guard case .signedIn(let created) = state else {
            throw CapabilityWaitFailure.notSignedIn(String(describing: state))
        }
        return created
    }

    /// `account` joins `room` from its own first device.
    static func join(_ room: RoomId, as account: TestAccount, in scenario: GuestScenario) async throws {
        _ = try await scenario.instance.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/rooms/\(GuestRooms.encoded(room.rawValue))/join", body: [:]), as: account
        ).requiring(status: 200..<300, path: "join")
    }

    /// Raises `user` to `level` in `room` through the shared-document editor of `owner`'s account, as Room Settings
    /// does; the intent's ID.
    static func raise(_ user: UserId, to level: Int64, in room: RoomId, through owner: AccountRuntime) async throws -> IntentID {
        let keyed = try KeyedDocumentEdit(.powerLevels(room, .setUser(user, try PowerLevel(level)), .none))
        let command = try Command(EditSharedDocumentCommand(keyed), lane: keyed.lane, origin: .ui)
        _ = try await owner.submitter.submit(command)
        return IntentID(command.id)
    }

    /// Submits the kick of `target` from `room` through the membership intent of `owner`'s account, without asking the
    /// capabilities; the intent's ID.
    static func kick(_ target: UserId, in room: RoomId, through owner: AccountRuntime) async throws -> IntentID {
        let command = try Command(MembershipCommand(room: room, action: .kick(target)), lane: .serial(.room(room)), origin: .ui)
        _ = try await owner.submitter.submit(command)
        return IntentID(command.id)
    }
}

/// An intent the test submitted for one room.
struct IntentInRoom: Sendable {
    /// The intent.
    let intent: IntentID
    /// The room its effect shows in.
    let room: RoomId
}

/// How an intent the test submitted ended, as the submitting account's store shows it.
enum IntentEnd: Sendable, Equatable {
    /// Its effect is in the store, synced back from the server (a membership or power intent deletes its row when it
    /// succeeds, so the effect, not the row, says it succeeded).
    case applied
    /// It failed for good, with its stored reason.
    case failed(ReasonColumn<TerminalReason>)
    /// It waits for the user or for repair, with its stored reason.
    case parked(ReasonColumn<ParkReason>)
    /// It was cancelled.
    case cancelled
}

/// Why a step of the capabilities test ended without its answer.
enum CapabilityWaitFailure: Error {
    /// The account's commit feed ended, or the test was cancelled, first.
    case feedEnded
    /// The sign-in sheet settled somewhere other than signed in.
    case notSignedIn(String)
}

/// Reads of an account's store the test waits on, each read once now and again at every commit of the account's feed
/// (`CommitWait`), never on a clock.
enum CapabilityStore {
    /// The first non-nil value of `read` over `owner`'s store, read now and after each of its commits; a store failure
    /// ends the wait with that failure. The wait is registered as waiting for `what` (`PendingWaits`), so a hang names it.
    static func held<Value: Sendable>(
        _ what: String, in owner: AccountRuntime, _ read: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value?
    ) async throws -> Value {
        let readers = owner.readers
        let found = await PendingWaits.shared.awaiting(what) {
            await CommitWait.until(feed: owner.feed) { () async -> Result<Value, StoreFailure>? in
                do throws(StoreFailure) {
                    return try await readers.read { snapshot throws(StoreFailure) in try read(snapshot) }.value.map { .success($0) }
                } catch {
                    return .failure(error)
                }
            }
        }
        guard let found else {
            throw CapabilityWaitFailure.feedEnded
        }
        return try found.get()
    }

    /// `user`'s capabilities in each of `rooms`, once `ready` holds for every room in this snapshot; nil before.
    static func capabilities(
        of user: UserId, in rooms: [RoomId], in snapshot: borrowing ReadTransaction,
        when ready: (RoomId, borrowing ReadTransaction) throws(StoreFailure) -> Bool
    ) throws(StoreFailure) -> [RoomCapabilities]? {
        var read: [RoomCapabilities] = []
        for room in rooms {
            guard try ready(room, snapshot) else {
                return nil
            }
            read.append(try RoomFacts(account: user).capabilities(of: room, in: snapshot))
        }
        return read
    }

    /// How each of `intents` ended, once every one of them ended in this snapshot; nil before. `applied` says whether
    /// an intent's effect shows in its room.
    static func ends(
        of intents: [IntentInRoom], in snapshot: borrowing ReadTransaction, applied: (RoomId, borrowing ReadTransaction) throws(StoreFailure) -> Bool
    ) throws(StoreFailure) -> [IntentEnd]? {
        var ends: [IntentEnd] = []
        for submitted in intents {
            guard let end = try end(of: submitted.intent, applied: try applied(submitted.room, snapshot), in: snapshot) else {
                return nil
            }
            ends.append(end)
        }
        return ends
    }

    /// How `intent` ended in this snapshot, or nil while it still runs: a kept failed, parked or cancelled row, or its
    /// effect once the row is gone or succeeded.
    static func end(of intent: IntentID, applied: Bool, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> IntentEnd? {
        switch try IntentRecords.header(of: intent, in: snapshot) {
        case .found(let row):
            switch row.state {
            case .failed: return .failed(row.terminalReason)
            case .parked: return .parked(row.parkReason)
            case .cancelled: return .cancelled
            case .succeeded: return applied ? .applied : nil
            case .pending, .awaitingObservation: return nil
            }
        case .noRow:
            return applied ? .applied : nil
        }
    }

    /// Whether `reader`'s store holds `room`'s create event and power levels and the account joined it: the facts the
    /// capabilities read, as synced, whatever they answer.
    static func holdsJoinedPowerState(of room: RoomId, readBy reader: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        let facts = RoomFacts(account: reader)
        guard case .known(.joined) = try facts.ownMembership(of: room, in: snapshot),
            case .content = try facts.state("m.room.create", of: room, in: snapshot),
            case .content = try facts.state("m.room.power_levels", of: room, in: snapshot)
        else {
            return false
        }
        return true
    }

    /// The level `room`'s stored power levels list for `user` in `reader`'s store; nil while it lists none.
    static func level(of user: UserId, in room: RoomId, readBy reader: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Int64? {
        guard case .content(let content) = try RoomFacts(account: reader).state("m.room.power_levels", of: room, in: snapshot),
            let level = content["users"]?[JSONKey(user.rawValue)]
        else {
            return nil
        }
        return try? level.int64()
    }

    /// `user`'s membership in `room` as `reader`'s member index holds it; nil while it holds none.
    static func membership(of user: UserId, in room: RoomId, readBy reader: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> Membership?
    {
        try RoomFacts(account: reader).members(of: room, in: snapshot).members.first { $0.user == user }?.membership
    }
}

/// A frame scheduler the test drives: a frame runs as soon as a client asked for one, so the test waits on the models'
/// own requests, never on a clock, and compares the models with the store only while they are at rest.
@MainActor
final class CapabilityFrames: FrameScheduling {
    /// The clients that asked for the next frame.
    private var pending: [any FrameClient] = []
    /// The number of the last frame.
    private var number: UInt64 = 0
    /// The test waiting for a request.
    private var waiter: CheckedContinuation<Void, Never>?

    /// A scheduler with no requests.
    init() {}

    /// Records the request once per frame and wakes the waiting test.
    func requestFrame(for client: any FrameClient) {
        guard !pending.contains(where: { $0 === client }) else {
            return
        }
        pending.append(client)
        waiter?.resume()
        waiter = nil
    }

    /// The models' capabilities once they show what `read` reads of `owner`'s store, both taken at rest: frames run as
    /// the models ask for them, and whenever none is asked for and every model's read was handed back, the store is read
    /// again and compared with what the models show. Equal, that is the answer. Different, a commit the models have not
    /// applied yet is on its way, and its frame request is waited for (registered as waiting for `what`, so a hang names
    /// it). The models are never compared with a snapshot older than the one they render, so no model that already moved
    /// past a read is waited on for a frame it will never ask for.
    func settle(
        _ models: [RoomCapabilitiesModel], matching what: String, in owner: AccountRuntime,
        _ read: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> [RoomCapabilities]?
    ) async throws -> [RoomCapabilities] {
        let readers = owner.readers
        while !Task.isCancelled {
            runPending()
            for model in models {
                await model.untilRunning(atMost: Self.listenerOnly)
            }
            guard pending.isEmpty else {
                continue
            }
            let stored = try await readers.read { snapshot throws(StoreFailure) in try read(snapshot) }.value
            let shown = models.map(\.current)
            if let stored, stored == shown {
                return shown
            }
            await PendingWaits.shared.awaiting("the capabilities models to ask for a frame showing \(what)") {
                await nextRequest()
            }
        }
        throw CapabilityWaitFailure.feedEnded
    }

    /// The tasks a model's query owns at rest: its listener.
    private static let listenerOnly = 1

    /// Runs one frame for every client that asked for one.
    private func runPending() {
        while !pending.isEmpty {
            number += 1
            let clients = pending
            pending.removeAll()
            for client in clients {
                client.frame(FrameTick(number: number))
            }
        }
    }

    /// Returns once a client asks for a frame, or the test is cancelled.
    private func nextRequest() async {
        guard pending.isEmpty else {
            return
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { waiter = $0 }
        } onCancel: {
            Task { @MainActor in self.wake() }
        }
    }

    /// Wakes the waiting test.
    private func wake() {
        waiter?.resume()
        waiter = nil
    }
}
