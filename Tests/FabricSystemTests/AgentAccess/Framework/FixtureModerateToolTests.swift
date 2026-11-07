import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `fixture_moderate` (agent access 7.4, 4.2 rule 4) through the production composition serving the fixture catalog:
/// each `moderation` value of `sync.membership` waits for its Fabric-side step, and once the app's writer allows it the
/// person's membership at the server changes once to the value's state and `get_operation` reads the kind's
/// `{room, person, membership}` success; a value whose state already holds answers `alreadyDone` with the membership
/// that holds, no step and no request; absence from a lazy-loaded member list decides nothing; and a value the
/// account lacks the power for is refused with the fact of its own power key, before anything is stored.
///
/// Every call passes `wait_seconds: 0`, and the kit fails as soon as a settle shows no accepted request, so a fault ends
/// a test at once rather than at the MCP peer's read timeout.
@Suite(.scratchDirectory, .serialized)
struct FixtureModerateToolTests {
    /// In a scratch room alice created, each value waits for its one step, whose sheet shows the value's own Fabric line
    /// and change; after the Allow the person's membership at the server is the value's state, with exactly one new
    /// member event of theirs, the operation reads `succeeded` with that membership, and the same call again answers
    /// `already_done` with it, posting no step and sending nothing.
    @Test(arguments: ModerationRun.allCases)
    func allowedValueChangesTheMembershipOnceThenIsAlreadyDone(run: ModerationRun) async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let room = try kit.scratchRoom()
            let person = run.person(in: kit.world)
            if run.needsBanFirst {
                try await kit.banAtServer(person, in: room)
            }
            let before = try await kit.memberEvents(of: person, in: room)
            let arguments = Self.arguments(room: room, person: person, action: run.action)

            // Act
            let call = try await client.callTool("fixture_moderate", arguments: arguments)
            try await kit.settle()
            let steps = try kit.postedSteps()
            let sheets = try await kit.stepSheets()
            for step in steps {
                try await kit.answerStepAndReadItsNews(step)
            }
            let operation = try call.member("structured").decode(String.self, at: "operation")
            let report = try await client.callTool("get_operation", arguments: ["operation": .string(operation)]).member("structured")
            let membership = try await kit.membership(of: person, in: room)
            let after = try await kit.memberEvents(of: person, in: room)
            let mark = try await kit.requestMark()
            let again = try await client.callTool("fixture_moderate", arguments: arguments).member("structured")
            try await kit.settle()
            let stepsAfter = try kit.postedSteps()
            let requests = try await kit.stateChangingRequests(since: mark)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try call.member("structured").decode(String.self, at: "state") == "waiting")
            #expect(steps.count == 1)
            #expect(sheets == steps.map { StepSheetReading(step: $0, stepLine: run.line, rows: run.sheetRows(room: room, person: person)) })
            #expect(try report.decode(String.self, at: "state") == "succeeded")
            #expect(try report.member("outcome").decode(String.self, at: "person") == person.rawValue)
            #expect(try report.member("outcome").decode(String.self, at: "membership") == run.state)
            #expect(membership == run.state)
            #expect(after == before + [run.state])
            #expect(try again.decode(Bool.self, at: "already_done"))
            #expect(try again.member("outcome").decode(String.self, at: "membership") == run.state)
            #expect(stepsAfter == steps)
            #expect(requests.isEmpty)
        }
    }

    /// Where the member list shows the value's state already holding, the call answers `succeeded` with `already_done`,
    /// no handle and the membership that holds (an unban or invite of a joined person is `join`, a kick of a banned one
    /// `ban`); no step is posted, no state-changing request is sent and alice's store holds no agent operation.
    @Test(arguments: HeldModeration.allCases)
    func heldStateIsAlreadyDoneWithTheMembershipThatHolds(held: HeldModeration) async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let room = try kit.scratchRoom()
            let bob = kit.world.bob.userID
            try await held.prepare(bob, in: room, kit)
            let mark = try await kit.requestMark()

            // Act
            let report = try await client.callTool("fixture_moderate", arguments: Self.arguments(room: room, person: bob, action: held.action))
                .member("structured")
            try await kit.settle()
            let steps = try kit.postedSteps()
            let requests = try await kit.stateChangingRequests(since: mark)
            let operations = try await kit.agentOperationTools()
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try report.decode(String.self, at: "state") == "succeeded")
            #expect(try report.decode(Bool.self, at: "already_done"))
            #expect((try? report.decode(String.self, at: "operation")) == nil)
            #expect(try report.member("outcome").decode(String.self, at: "membership") == held.holding)
            #expect(steps.isEmpty)
            #expect(requests.isEmpty)
            #expect(operations.isEmpty)
        }
    }

    /// Carol was never in the scratch room, so alice's lazy-loaded member list (partial) has no record of her: the kick
    /// is not concluded done from her absence, it waits for its step; declining the step leaves nothing at the server.
    @Test func kickOfSomeoneMissingFromAPartialListWaitsForTheStep() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let room = try kit.scratchRoom()
            let carol = kit.world.carol.userID
            let complete = try await kit.memberListIsComplete(in: room)
            let mark = try await kit.requestMark()

            // Act
            let call = try await client.callTool("fixture_moderate", arguments: Self.arguments(room: room, person: carol, action: "kick"))
                .member("structured")
            try await kit.settle()
            let steps = try kit.postedSteps()
            for step in steps {
                try await kit.answerStep(step, allow: false)
            }
            let requests = try await kit.stateChangingRequests(since: mark)
            let membership = try await kit.membership(of: carol, in: room)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(!complete)
            #expect(try call.decode(String.self, at: "state") == "waiting")
            #expect((try? call.decode(Bool.self, at: "already_done")) != true)
            #expect(steps.count == 1)
            #expect(requests.isEmpty)
            #expect(membership == nil)
        }
    }

    /// In the plain room bob created, where alice's level is 0 and kick and ban need 50, a kick, a ban and an unban of
    /// bob are each refused as `not_permitted_in_conversation` with the fact of the power they need (an unban needs the
    /// ban power), before any step; bob is still joined.
    @Test func valuesWithoutThePowerAreRefusedWithTheirOwnFact() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let room = kit.world.plainRoom
            let bob = kit.world.bob.userID

            // Act
            var refusals: [ToolCallRefusal?] = []
            for action in ["kick", "ban", "unban"] {
                refusals.append(ToolCallRefusal(try await client.callTool("fixture_moderate", arguments: Self.arguments(room: room, person: bob, action: action))))
            }
            try await kit.settle()
            let steps = try kit.postedSteps()
            let members = try await kit.joinedMembers(of: room)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(
                refusals == [
                    ToolCallRefusal(code: "not_permitted_in_conversation", fact: "power:kick:50/0"),
                    ToolCallRefusal(code: "not_permitted_in_conversation", fact: "power:ban:50/0"),
                    ToolCallRefusal(code: "not_permitted_in_conversation", fact: "power:ban:50/0"),
                ])
            #expect(steps.isEmpty)
            #expect(members.contains(bob.rawValue))
        }
    }

    /// In the separated room, where alice's 50 meets the kick level and not the ban level of 75, a kick of carol waits
    /// for its step and, allowed, removes her, while a ban and an unban of carol are refused with `power:ban:75/50`: each
    /// value is gated by its own power key.
    @Test func eachValueIsGatedByItsOwnPowerInTheSeparatedRoom() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.readAndSend)
            let room = kit.world.separatedRoom
            let carol = kit.world.carol.userID
            let refusal = ToolCallRefusal(code: "not_permitted_in_conversation", fact: "power:ban:\(SeparatedPowers.ban)/\(SeparatedPowers.alice)")

            // Act
            let ban = ToolCallRefusal(try await client.callTool("fixture_moderate", arguments: Self.arguments(room: room, person: carol, action: "ban")))
            let unban = ToolCallRefusal(try await client.callTool("fixture_moderate", arguments: Self.arguments(room: room, person: carol, action: "unban")))
            let kick = try await client.callTool("fixture_moderate", arguments: Self.arguments(room: room, person: carol, action: "kick")).member("structured")
            try await kit.settle()
            let steps = try kit.postedSteps()
            for step in steps {
                try await kit.answerStepAndReadItsNews(step)
            }
            let membership = try await kit.membership(of: carol, in: room)
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect([ban, unban] == [refusal, refusal])
            #expect(try kick.decode(String.self, at: "state") == "waiting")
            #expect(steps.count == 1)
            #expect(membership == "leave")
        }
    }

    /// The arguments of a call over `room`, `person` and `action` that returns at once (`wait_seconds: 0`).
    private static func arguments(room: RoomId, person: UserId, action: String) -> JSONObject {
        ["conversation": .string(room.rawValue), "person": .string(person.rawValue), "action": .string(action), "wait_seconds": 0]
    }
}

/// One allowed moderation value: who it targets in a scratch room and the membership it leads to.
enum ModerationRun: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// Invite carol, who was never in the room.
    case invite
    /// Remove bob.
    case kick
    /// Ban bob.
    case ban
    /// Lift bob's ban, which alice set at the server first.
    case unban

    /// The wire value.
    var action: String {
        rawValue
    }

    /// The person the value targets.
    func person(in world: StandardWorld) -> UserId {
        switch self {
        case .invite: world.carol.userID
        case .kick, .ban, .unban: world.bob.userID
        }
    }

    /// Whether the person is banned at the server before the call.
    var needsBanFirst: Bool {
        self == .unban
    }

    /// The Fabric line the value's step sheet shows (the kind's preview, 4.2 rule 4).
    var line: String {
        switch self {
        case .invite: "This invites someone to a conversation."
        case .kick: "This removes someone from a conversation."
        case .ban: "This bans someone from a conversation."
        case .unban: "This lets a banned person join a conversation again."
        }
    }

    /// The prepared command's rows the sheet shows: the conversation, the person and the value's change.
    func sheetRows(room: RoomId, person: UserId) -> [String: String] {
        let change =
            switch self {
            case .invite: "Invite"
            case .kick: "Remove"
            case .ban: "Ban"
            case .unban: "Lift the ban"
            }
        return ["Conversation": room.rawValue, "Person": person.rawValue, "Change": change]
    }

    /// The `m.room.member` membership the value leads to.
    var state: String {
        switch self {
        case .invite: "invite"
        case .kick, .unban: "leave"
        case .ban: "ban"
        }
    }

    /// The case's name in the test report.
    var testDescription: String {
        rawValue
    }
}

/// A moderation value whose state already holds for bob in a scratch room, with the membership that holds.
enum HeldModeration: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// Invite bob, who is joined.
    case inviteOfJoined
    /// Unban bob, who is joined.
    case unbanOfJoined
    /// Kick bob, who left the room at the server first.
    case kickOfLeft
    /// Kick bob, whom alice banned at the server first.
    case kickOfBanned
    /// Ban bob, whom alice banned at the server first.
    case banOfBanned

    /// The wire value.
    var action: String {
        switch self {
        case .inviteOfJoined: "invite"
        case .unbanOfJoined: "unban"
        case .kickOfLeft, .kickOfBanned: "kick"
        case .banOfBanned: "ban"
        }
    }

    /// The membership that holds, which the outcome reports.
    var holding: String {
        switch self {
        case .inviteOfJoined, .unbanOfJoined: "join"
        case .kickOfLeft: "leave"
        case .kickOfBanned, .banOfBanned: "ban"
        }
    }

    /// Brings bob to the held state at the server and lets the app read its news.
    func prepare(_ bob: UserId, in room: RoomId, _ kit: MCPScenario) async throws {
        switch self {
        case .inviteOfJoined, .unbanOfJoined: return
        case .kickOfLeft: try await kit.leaveAtServer(kit.world.bob, room: room)
        case .kickOfBanned, .banOfBanned: try await kit.banAtServer(bob, in: room)
        }
    }

    /// The case's name in the test report.
    var testDescription: String {
        rawValue
    }
}

extension MCPScenario {
    /// Alice bans `user` from `room` at the server, as another of her clients would, and the app reads the news.
    fileprivate func banAtServer(_ user: UserId, in room: RoomId) async throws {
        try await atServer {
            _ = try await rig.tenant.request(
                RawAdminRequest(method: .post, path: "/_matrix/client/v3/rooms/\(room.rawValue)/ban", body: ["user_id": .string(user.rawValue)]),
                as: world.alice.user
            ).requiring(status: 200..<300, path: "ban")
        }
    }

    /// `member` leaves `room` at the server, and the app reads the news.
    fileprivate func leaveAtServer(_ member: TestAccount, room: RoomId) async throws {
        try await atServer {
            _ = try await rig.tenant.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/rooms/\(room.rawValue)/leave", body: [:]), as: member)
                .requiring(status: 200..<300, path: "leave")
        }
    }
}

/// What the generic tests need to call `fixture_moderate` (agent access 17.4, AA-G23): one case per moderation value
/// over a scratch room alice created with bob joined, each with a member event as its effect; the unban's setup bans
/// bob first, so every value acts.
extension FixtureModerateToolTests: ToolCaseProvider {
    /// The kick of bob.
    static let toolCase = ToolCase(
        "fixture_moderate", arguments: ["conversation": .room(.scratch), "person": .person(.bob), "action": .literal("kick")],
        effect: .stateEvent("m.room.member", in: .scratch))

    /// The kick, then an invite of carol, a ban of bob and an unban of bob after a ban at the server.
    static let toolCases = [
        toolCase,
        ToolCase(
            "fixture_moderate", arguments: ["conversation": .room(.scratch), "person": .person(.carol), "action": .literal("invite")],
            effect: .stateEvent("m.room.member", in: .scratch)),
        ToolCase(
            "fixture_moderate", arguments: ["conversation": .room(.scratch), "person": .person(.bob), "action": .literal("ban")],
            effect: .stateEvent("m.room.member", in: .scratch)),
        ToolCase(
            "fixture_moderate", arguments: ["conversation": .room(.scratch), "person": .person(.bob), "action": .literal("unban")],
            effect: .stateEvent("m.room.member", in: .scratch),
            setup: { kit, rooms in try await kit.banAtServer(kit.world.bob.userID, in: try rooms.room(.scratch)) }),
    ]
}
