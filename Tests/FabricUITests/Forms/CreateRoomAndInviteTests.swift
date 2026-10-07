import FabricAPI
import FabricCore
import Testing

@testable import FabricUI

/// The create-room and invite forms: validation, every outcome, and the deadline.
@MainActor
struct CreateRoomAndInviteTests {
    /// A room of the scenarios.
    nonisolated private static let room = try! RoomId("!lobby:example.org")

    /// A user of the scenarios.
    nonisolated private static func user(_ name: String) -> UserId {
        try! UserId("@\(name):example.org")
    }

    /// The fields of a valid private room.
    private static func create(on model: CreateRoomModel, name: String = "Plans", visibility: RoomVisibility = .privateRoom, address: String = "", invitees: String = "") {
        model.create(name: name, topic: " Weekly ", visibility: visibility, encrypted: true, address: address, invitees: invitees, isSpace: false)
    }

    /// A valid form builds the spec with trimmed text and the invited people.
    @Test func validFormBuildsTheSpecWithTrimmedTextAndTheInvitedPeople() throws {
        // Arrange
        let invitees = "@bob:example.org, @cy:example.org  @bob:example.org"

        // Act
        let result = CreateRoomModel.spec(
            name: "  Plans ", topic: " Weekly ", visibility: .publicRoom, encrypted: false, address: " plans ", invitees: invitees, isSpace: true)

        // Assert
        #expect(
            try result.get()
                == CreateRoomSpec(
                    name: "Plans", topic: "Weekly", visibility: .publicRoom, encrypted: false, addressLocalPart: "plans",
                    invitees: [Self.user("bob"), Self.user("cy"), Self.user("bob")], isSpace: true))
    }

    /// Every mistake of the form is named at once, in the order of the fields.
    @Test func everyMistakeIsNamedAtOnceInTheOrderOfTheFields() {
        // Arrange
        let invitees = "@bob:example.org nobody @cy"

        // Act
        let failure = CreateRoomModel.spec(
            name: "   ", topic: "", visibility: .publicRoom, encrypted: true, address: "", invitees: invitees, isSpace: false)
        let badAddress = CreateRoomModel.spec(
            name: "x", topic: "", visibility: .privateRoom, encrypted: true, address: "a:b #c", invitees: "", isSpace: false)

        // Assert
        guard case .failure(let all) = failure, case .failure(let address) = badAddress else {
            Issue.record("both forms are wrong")
            return
        }
        #expect(all.problems == [.nameEmpty, .addressMissing, .inviteeInvalid("nobody"), .inviteeInvalid("@cy")])
        #expect(address.problems == [.addressInvalid])
    }

    /// Creating a room sends the spec and ends in the room's identity.
    @Test(.timeLimit(.minutes(1))) func createdRoomEndsInItsIdentity() async {
        // Arrange
        var script = ScriptedRoomGateways.Script()
        script.create = { _ in .created(Self.room) }
        let gateways = ScriptedRoomGateways(script)
        let model = CreateRoomModel(creator: gateways)

        // Act
        Self.create(on: model, invitees: "@bob:example.org")
        let state = await awaitState(of: model) { if case .created = $0 { true } else { false } }

        // Assert
        #expect(state == .created(Self.room))
        #expect(gateways.asked == ["create Plans"])
    }

    /// A refused creation goes back to the form with the server's reason, and nothing is stuck.
    @Test(.timeLimit(.minutes(1))) func refusedCreationReturnsToTheFormWithTheServersReason() async {
        // Arrange
        var script = ScriptedRoomGateways.Script()
        script.create = { _ in .failed(.connection(.refused(.roomInUse))) }
        let model = CreateRoomModel(creator: ScriptedRoomGateways(script))

        // Act
        Self.create(on: model, visibility: .publicRoom, address: "plans")
        let state = await awaitState(of: model) { if case .editing = $0 { $0 != .editing([], nil) } else { false } }

        // Assert
        #expect(state == .editing([], .connection(.refused(.roomInUse))))
        #expect(RoomAdminCopy.failure(.connection(.refused(.roomInUse))) == "That address is already taken.")
    }

    /// A creation nobody answers ends as timed out, and the form can be reset.
    @Test(.timeLimit(.minutes(1))) func silentCreationTimesOutAndCanBeReset() async {
        // Arrange
        let release = Gate()
        let clock = ManualTestClock()
        var script = ScriptedRoomGateways.Script()
        script.create = { _ in
            await release.wait()
            return .created(Self.room)
        }
        let gateways = ScriptedRoomGateways(script)
        let model = CreateRoomModel(creator: gateways, clock: clock)
        Self.create(on: model)
        await gateways.waitForCalls(1)
        while clock.sleeperCount == 0 {
            await Task.yield()
        }

        // Act
        clock.advance(by: CreateRoomModel.limit)
        let timedOut = await awaitState(of: model) { $0 == .timedOut }
        await release.open()
        while model.discardedResults < 1 {
            await Task.yield()
        }
        let afterLate = model.state
        model.reset()

        // Assert
        #expect(timedOut == .timedOut)
        #expect(afterLate == .timedOut)
        #expect(model.state == .editing([], nil))
    }

    /// Every person gets a result: one refusal never hides the others.
    @Test(.timeLimit(.minutes(1))) func everyPersonGetsAResultAndOneRefusalHidesNoOther() async {
        // Arrange
        var script = ScriptedRoomGateways.Script()
        script.invite = { user in
            switch user.rawValue {
            case "@bob:example.org": .invited
            case "@cy:example.org": .alreadyMember
            default: .failed(.connection(.refused(.inviteBlocked)))
            }
        }
        let gateways = ScriptedRoomGateways(script)
        let model = InviteModel(room: Self.room, inviter: gateways)

        // Act
        model.invite("@bob:example.org, @cy:example.org @dee:example.org")
        let state = await awaitState(of: model) { if case .finished = $0 { true } else { false } }

        // Assert
        #expect(
            state
                == .finished([
                    InviteResult(user: Self.user("bob"), outcome: .invited),
                    InviteResult(user: Self.user("cy"), outcome: .alreadyMember),
                    InviteResult(user: Self.user("dee"), outcome: .failed(.connection(.refused(.inviteBlocked)))),
                ]))
        #expect(gateways.asked == ["invite @bob:example.org", "invite @cy:example.org", "invite @dee:example.org"])
    }

    /// An empty list and a bad entry are named without any request.
    @Test func emptyListAndBadEntriesAreNamedWithoutARequest() {
        // Arrange
        let gateways = ScriptedRoomGateways()
        let empty = InviteModel(room: Self.room, inviter: gateways)
        let bad = InviteModel(room: Self.room, inviter: gateways)

        // Act
        empty.invite("  ,  ")
        bad.invite("@bob:example.org alice")

        // Assert
        #expect(empty.state == .editing([.nobody]))
        #expect(bad.state == .editing([.invalid("alice")]))
        #expect(gateways.asked.isEmpty)
    }

    /// An invitation that never answers is reported as unfinished, and the others still run.
    @Test(.timeLimit(.minutes(1))) func silentInvitationIsReportedUnfinishedAndTheOthersStillRun() async {
        // Arrange
        let release = Gate()
        let clock = ManualTestClock()
        var script = ScriptedRoomGateways.Script()
        script.invite = { user in
            if user.rawValue == "@bob:example.org" {
                await release.wait()
            }
            return .invited
        }
        let gateways = ScriptedRoomGateways(script)
        let model = InviteModel(room: Self.room, inviter: gateways, clock: clock)
        model.invite("@bob:example.org @cy:example.org")
        await gateways.waitForCalls(1)
        while clock.sleeperCount == 0 {
            await Task.yield()
        }

        // Act
        clock.advance(by: InviteModel.limit)
        let state = await awaitState(of: model) { if case .finished = $0 { true } else { false } }
        await release.open()

        // Assert
        #expect(
            state
                == .finished([
                    InviteResult(user: Self.user("bob"), outcome: nil),
                    InviteResult(user: Self.user("cy"), outcome: .invited),
                ]))
    }

    /// Every failure the server can give a room form has a sentence, and the sentence of each refusal differs.
    @Test func everyRoomFormFailureHasItsSentence() {
        // Arrange
        let failures: [RoomAdminFailure] = [
            .storage, .connection(.offline), .connection(.refused(.forbidden)), .connection(.refused(.roomInUse)),
            .connection(.refused(.badAlias)), .connection(.refused(.inviteBlocked)), .connection(.refused(.notFound)),
            .connection(.refused(.tooLarge)), .connection(.refused(.limitExceeded(retryAfter: RetryDelay.notGiven))),
            .connection(.refused(.userDeactivated)), .connection(.refused(.badJson)),
        ]

        // Act
        let sentences = failures.map { RoomAdminCopy.failure($0) }

        // Assert
        #expect(sentences.allSatisfy { !$0.isEmpty })
        #expect(Set(sentences).count == failures.count)
    }
}
