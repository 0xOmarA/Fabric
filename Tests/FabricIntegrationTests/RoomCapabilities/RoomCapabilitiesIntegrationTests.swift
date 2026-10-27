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
import FabricWork
import Foundation
import Testing

/// DC 9.7's `RoomCapabilities` through the production composition against tuwunel (owner decision 15; the W2.6
/// repair): two accounts signed in through the production sign-in sheet and owned by one production `ProcessRuntime`,
/// the live per-room read over the owner's store, the power change written through the shared-document editor
/// (DC 13), and the server's own answers to the membership intent as the agreement check that keeps the mirror and the
/// server from diverging.
@MainActor
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1), .timeLimit(.minutes(6)))
struct RoomCapabilitiesIntegrationTests {
    /// Alice creates a version 12 and a version 10 room listing a moderator at 50 and invites Bob and Carol, who join.
    /// Bob's live read says he may send but not kick, ban or remove others' messages. Alice raises Bob to 50 through
    /// the shared-document editor: Bob's read then allows kicking Carol (0) and still denies kicking Alice (the creator,
    /// above every level in 12, at 100 in 10) and the other moderator (50). tuwunel agrees: Bob's kick of Carol is
    /// accepted, and his kick of Alice, sent through the membership intent without asking the read, is refused with
    /// `M_FORBIDDEN` in both rooms.
    @Test func capabilitiesFollowAPromotionAndAgreeWithTheServer() async throws {
        try await GuestScenario.with(InstanceVariant(suite: "capabilities")) { @MainActor scenario in
            // Arrange
            let alice = try await scenario.instance.registerUser(prefix: "alice")
            let bob = try await scenario.instance.registerUser(prefix: "bob")
            let carol = try await scenario.instance.registerUser(prefix: "carol")
            let moderator = try UserId("@moderator:\(alice.userID.server.rawValue)")
            let twelve = try await CapabilityRooms.create(version: "12", by: alice, inviting: [bob, carol], moderator: moderator, in: scenario)
            let ten = try await CapabilityRooms.create(version: "10", by: alice, inviting: [bob, carol], moderator: moderator, in: scenario)
            for room in [twelve, ten] {
                try await CapabilityRooms.join(room, as: bob, in: scenario)
                try await CapabilityRooms.join(room, as: carol, in: scenario)
            }
            let runtime = try scenario.processRuntime()
            let running = Task { await runtime.run() }
            let bobAccount = try MemberRuntime.account(of: try await scenario.signIn(user: bob.userID.rawValue, password: bob.password))
            let aliceAccount = try MemberRuntime.account(of: try await scenario.signIn(user: alice.userID.rawValue, password: alice.password))
            let bobOwner = try await scenario.owner(of: bobAccount, in: runtime)
            let aliceOwner = try await scenario.owner(of: aliceAccount, in: runtime)
            let frames = CapabilityFrames()
            let models = [twelve, ten].map {
                RoomCapabilitiesModel(room: $0, own: bob.userID, reader: bobOwner.readers, feed: bobOwner.feed, scheduler: frames)
            }
            await frames.run { models.allSatisfy { CapabilityRooms.read($0.current) } }
            let before = models.map { CapabilityAnswers($0.current, carol: carol.userID, alice: alice.userID, moderator: moderator) }

            // Act
            for room in [twelve, ten] {
                try await CapabilityRooms.raise(bob.userID, to: 50, in: room, through: aliceOwner)
            }
            await frames.run { models.allSatisfy { $0.current.kick(carol.userID) == .allowed } }
            let after = models.map { CapabilityAnswers($0.current, carol: carol.userID, alice: alice.userID, moderator: moderator) }
            _ = try await CapabilityRooms.kick(carol.userID, in: twelve, through: bobOwner)
            let carolAfterKick = try await CapabilityRooms.waitForMembership(of: carol.userID, in: twelve, toBe: "leave", readBy: alice, in: scenario)
            let refusals = [
                try await CapabilityRooms.kick(alice.userID, in: twelve, through: bobOwner),
                try await CapabilityRooms.kick(alice.userID, in: ten, through: bobOwner),
            ]
            var ends: [TerminalReason?] = []
            for intent in refusals {
                ends.append(try await CapabilityRooms.waitForFailure(of: intent, in: bobOwner))
            }
            let aliceAfterKicks = [
                try await GuestRooms.membership(of: alice.userID, in: twelve, as: alice, scenario: scenario),
                try await GuestRooms.membership(of: alice.userID, in: ten, as: alice, scenario: scenario),
            ]
            await runtime.quit(.terminating)
            await running.value

            // Assert
            for answers in before {
                #expect(answers.kickCarol == .denied(.belowLevel(RequiredLevel(source: .kick, level: 50))))
                #expect(answers.banCarol == .denied(.belowLevel(RequiredLevel(source: .ban, level: 50))))
                #expect(answers.redactOthers == .denied(.belowLevel(RequiredLevel(source: .redact, level: 50))))
                #expect(answers.sendMessage == .allowed)
            }
            #expect(after.map(\.kickCarol) == [.allowed, .allowed])
            #expect(after.map(\.kickAlice) == [.denied(.targetNotOutranked(.creator)), .denied(.targetNotOutranked(.level(100)))])
            #expect(after.map(\.kickModerator) == [.denied(.targetNotOutranked(.level(50))), .denied(.targetNotOutranked(.level(50)))])
            #expect(after.map(\.aliceRole) == [.known(.creator), .known(.admin)])
            #expect(carolAfterKick == "leave")
            #expect(ends == [.rejected(try ErrorCode("M_FORBIDDEN")), .rejected(try ErrorCode("M_FORBIDDEN"))])
            #expect(aliceAfterKicks == ["join", "join"])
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

    /// `account` joins `room` from its own first device.
    static func join(_ room: RoomId, as account: TestAccount, in scenario: GuestScenario) async throws {
        _ = try await scenario.instance.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/rooms/\(GuestRooms.encoded(room.rawValue))/join", body: [:]), as: account
        ).requiring(status: 200..<300, path: "join")
    }

    /// Whether a read knows the room's power inputs and the account is joined.
    static func read(_ capabilities: RoomCapabilities) -> Bool {
        guard case .known(_) = capabilities.powerReading, case .joined = capabilities.membership else {
            return false
        }
        return true
    }

    /// Raises `user` to `level` in `room` through the shared-document editor of `owner`'s account, as Room Settings does.
    static func raise(_ user: UserId, to level: Int64, in room: RoomId, through owner: AccountRuntime) async throws {
        let keyed = try KeyedDocumentEdit(.powerLevels(room, .setUser(user, try PowerLevel(level)), .none))
        _ = try await owner.submitter.submit(try Command(EditSharedDocumentCommand(keyed), lane: keyed.lane, origin: .ui))
    }

    /// Submits the kick of `target` from `room` through the membership intent of `owner`'s account, without asking the
    /// capabilities; the intent's ID.
    static func kick(_ target: UserId, in room: RoomId, through owner: AccountRuntime) async throws -> IntentID {
        let command = try Command(MembershipCommand(room: room, action: .kick(target)), lane: .serial(.room(room)), origin: .ui)
        _ = try await owner.submitter.submit(command)
        return IntentID(command.id)
    }

    /// Waits until `user`'s membership in `room`, as `reader` reads it from the server, is `expected`; the last one read.
    static func waitForMembership(of user: UserId, in room: RoomId, toBe expected: String, readBy reader: TestAccount, in scenario: GuestScenario)
        async throws -> String
    {
        do {
            return try await eventuallyFinds("the membership changed", timeout: .seconds(60)) {
                let membership = try await GuestRooms.membership(of: user, in: room, as: reader, scenario: scenario)
                return membership == expected ? membership : nil
            }
        } catch {
            return try await GuestRooms.membership(of: user, in: room, as: reader, scenario: scenario)
        }
    }

    /// Waits until `intent` failed in `owner`'s store; its terminal reason, or nil when it did not fail within 60 s.
    static func waitForFailure(of intent: IntentID, in owner: AccountRuntime) async throws -> TerminalReason? {
        let readers = owner.readers
        return try? await eventuallyFinds("the kick failed", timeout: .seconds(60)) {
            let header = try await readers.read { snapshot throws(StoreFailure) in try IntentRecords.header(of: intent, in: snapshot) }.value
            guard case .found(let row) = header, row.state == .failed, case .known(let reason) = row.terminalReason else {
                return nil
            }
            return reason
        }
    }
}

/// A frame scheduler the test drives: a frame runs as soon as a client asked for one, so the test waits on the models'
/// own requests, never on a clock.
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

    /// Runs frames as clients ask for them until `done` holds after a frame, or the test is cancelled.
    func run(until done: () -> Bool) async {
        while !done(), !Task.isCancelled {
            if pending.isEmpty {
                await withTaskCancellationHandler {
                    await withCheckedContinuation { waiter = $0 }
                } onCancel: {
                    Task { @MainActor in self.wake() }
                }
            }
            number += 1
            let clients = pending
            pending.removeAll()
            for client in clients {
                client.frame(FrameTick(number: number))
            }
        }
    }

    /// Wakes the waiting test.
    private func wake() {
        waiter?.resume()
        waiter = nil
    }
}
