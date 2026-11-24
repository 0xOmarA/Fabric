import FabricAPI
import FabricCore
import FabricPresentation
import FabricTestTime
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

    /// Every mistake of the form is named at once, in the order of the fields; a blank name is none (DESIGN.md 3.17.2:
    /// the name may stay empty).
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
        #expect(all.problems == [.addressMissing, .inviteeInvalid("nobody"), .inviteeInvalid("@cy")])
        #expect(address.problems == [.addressInvalid])
    }

    /// Creating a room sends the spec and ends in the room's identity; the answer cancels the deadline, so no sleeper
    /// and no task is left behind.
    @Test func createdRoomEndsInItsIdentityAndLeavesNoDeadline() async {
        // Arrange
        let time = ManualTimeSource()
        var script = ScriptedRoomGateways.Script()
        script.create = { _ in .created(Self.room) }
        let gateways = ScriptedRoomGateways(script)
        let model = CreateRoomModel(creator: gateways, time: time.timeSource)

        // Act
        Self.create(on: model, invitees: "@bob:example.org")
        await model.settled()
        await time.settle()

        // Assert
        #expect(model.state == .created(Self.room))
        #expect(gateways.asked == ["create Plans"])
        #expect(time.sleeperCount == 0)
        #expect(model.runningTasks == 0)
    }

    /// A refused creation goes back to the form with the server's reason, and nothing is left running.
    @Test func refusedCreationNamesTheServersReasonAndLeavesNoDeadline() async {
        // Arrange
        let time = ManualTimeSource()
        var script = ScriptedRoomGateways.Script()
        script.create = { _ in .failed(.connection(.refused(.roomInUse))) }
        let model = CreateRoomModel(creator: ScriptedRoomGateways(script), time: time.timeSource)

        // Act
        Self.create(on: model, visibility: .publicRoom, address: "plans")
        await model.settled()
        await time.settle()

        // Assert
        #expect(model.state == .editing([], .connection(.refused(.roomInUse))))
        #expect(RoomAdminCopy.failure(.connection(.refused(.roomInUse))) == "That address is already taken.")
        #expect(time.sleeperCount == 0)
        #expect(model.runningTasks == 0)
    }

    /// A creation nobody answers says so exactly at the limit and goes on waiting: its late answer still ends the form
    /// (C-384), and the form can be reset.
    @Test func silentCreationTimesOutAndCanBeReset() async {
        // Arrange
        let release = Gate()
        let time = ManualTimeSource()
        var script = ScriptedRoomGateways.Script()
        script.create = { _ in
            await release.wait()
            return .created(Self.room)
        }
        let gateways = ScriptedRoomGateways(script)
        let model = CreateRoomModel(creator: gateways, time: time.timeSource)
        Self.create(on: model)
        await model.awaitHeld(at: release)
        await time.settle()

        // Act
        await time.advance(by: CreateRoomModel.limit - .seconds(1))
        let beforeLimit = model.state
        await time.advance(by: .seconds(1))
        let timedOut = model.state
        release.open()
        await model.settled()
        let afterLate = model.state
        model.reset()

        // Assert
        #expect(beforeLimit == .creating)
        #expect(timedOut == .timedOut)
        #expect(afterLate == .created(Self.room))
        #expect(model.discardedResults == 0)
        #expect(time.sleeperCount == 0)
        #expect(model.state == .editing([], nil))
    }

    /// An empty list and a bad entry are named without any request.
    @Test func emptyListAndBadEntriesAreNamedWithoutARequest() async {
        // Arrange
        let gateways = ScriptedRoomGateways()
        let empty = InviteModel(room: Self.room, inviter: gateways, people: gateways, time: ManualTimeSource().timeSource)
        let bad = InviteModel(room: Self.room, inviter: gateways, people: gateways, time: ManualTimeSource().timeSource)

        // Act
        empty.invite("  ,  ")
        bad.invite("@bob:example.org alice")
        await empty.settled()
        await bad.settled()

        // Assert
        #expect(empty.state == .editing([.nobody]))
        #expect(bad.state == .editing([.invalid("alice")]))
        #expect(gateways.asked.isEmpty)
    }

    /// Every person gets a result, one refusal never hides the others, and each answer cancels its deadline.
    @Test func everyInviteeGetsATypedResultOnAManualClock() async {
        // Arrange
        let time = ManualTimeSource()
        var script = ScriptedRoomGateways.Script()
        script.invite = { user in
            switch user.rawValue {
            case "@bob:example.org": .invited
            case "@cy:example.org": .alreadyMember
            default: .failed(.connection(.refused(.inviteBlocked)))
            }
        }
        let gateways = ScriptedRoomGateways(script)
        let model = InviteModel(room: Self.room, inviter: gateways, people: gateways, time: time.timeSource)

        // Act
        model.invite("@bob:example.org, @cy:example.org @dee:example.org")
        await model.settled()
        await time.settle()

        // Assert
        #expect(
            model.state
                == .finished([
                    InviteResult(user: Self.user("bob"), outcome: .invited),
                    InviteResult(user: Self.user("cy"), outcome: .alreadyMember),
                    InviteResult(user: Self.user("dee"), outcome: .failed(.connection(.refused(.inviteBlocked)))),
                ]))
        #expect(gateways.asked == ["invite @bob:example.org", "invite @cy:example.org", "invite @dee:example.org"])
        #expect(time.sleeperCount == 0)
        #expect(model.runningTasks == 0)
    }

    /// An invitation that never answers is reported as unfinished at the limit, the others still run, and its late answer
    /// changes nothing.
    @Test func silentInvitationIsReportedUnfinishedAndTheOthersStillRun() async {
        // Arrange
        let release = Gate()
        let time = ManualTimeSource()
        var script = ScriptedRoomGateways.Script()
        script.invite = { user in
            if user.rawValue == "@bob:example.org" {
                await release.wait()
            }
            return .invited
        }
        let gateways = ScriptedRoomGateways(script)
        let model = InviteModel(room: Self.room, inviter: gateways, people: gateways, time: time.timeSource)
        model.invite("@bob:example.org @cy:example.org")
        await model.awaitHeld(at: release)
        await time.settle()

        // Act
        await time.advance(by: InviteModel.limit)
        release.open()
        await model.settled()
        await time.settle()

        // Assert
        #expect(
            model.state
                == .finished([
                    InviteResult(user: Self.user("bob"), outcome: nil),
                    InviteResult(user: Self.user("cy"), outcome: .invited),
                ]))
        #expect(gateways.asked == ["invite @bob:example.org", "invite @cy:example.org"])
        #expect(time.sleeperCount == 0)
        #expect(model.runningTasks == 0)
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
