import AppKit
import FabricAppRole
import FabricCore
import FabricStrings
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Answering a request to join through the app as it ships (`client-server-api` knocking): Bob's nio client knocks on
/// Alice's room; the details' Members tab lists him under Asked to Join with Approve and Decline. Approve invites him
/// (tuwunel holds his `invite` from Alice, and nio's Bob is invited); Decline asks for a reason and removes his request
/// (tuwunel holds his `leave` from Alice with the reason, and Carol's nio client sees it). Where Alice may not invite or
/// remove, the row shows only what she may do.
///
/// Breakage (recorded 2026-11-12): the Asked to Join rows without their buttons, as they were before these tests (the
/// only answer was `/invite` typed by hand): the app comes to rest before the row offers Approve.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct JoinRequestCapabilityTests {
    /// Alice approves Bob's request: tuwunel holds Bob's invite from her, and nio's Bob is invited.
    @Test func approveOnAnAskedToJoinRowInvitesThePerson() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await scenario.server.createRoom(as: alice, CapabilityRoomSetup(name: "Plans", joinRule: .knock))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await scenario.server.knock(bob.account, on: room, reason: "I'm on the team")

            // Act
            let buttons = try await app.requestButtons(of: bob.user, offering: .approve)
            await app.act { CapabilityApp.press(buttons.approve) }
            try await app.settle("Bob invited at tuwunel", untilAsync: {
                (try? await scenario.server.membership(of: bob.user, in: room, as: alice))?.string("membership") == "invite"
            })

            // Assert
            let member = try #require(try await scenario.server.membership(of: bob.user, in: room, as: alice))
            #expect(member.sender == alice.userID)
            #expect(try await bob.invitedRooms().contains(room.rawValue))
        }
    }

    /// Alice declines Bob's request with a reason: the question was the destructive Decline question, tuwunel holds Bob's
    /// `leave` from her with the reason, and Carol's nio client sees it.
    @Test func declineOnAnAskedToJoinRowRemovesTheRequest() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let carol = try await scenario.server.counterpart(prefix: "carol")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await scenario.server.createRoom(as: alice, CapabilityRoomSetup(name: "Plans", joinRule: .knock, members: [carol.account]))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await scenario.server.knock(bob.account, on: room, reason: "Let me in")
            app.prompts.reasonAnswer = .confirmed(reason: "Team only")

            // Act
            let buttons = try await app.requestButtons(of: bob.user, offering: .decline)
            await app.act { CapabilityApp.press(buttons.decline) }
            try await app.settle("Bob's request removed at tuwunel", untilAsync: {
                (try? await scenario.server.membership(of: bob.user, in: room, as: alice))?.string("membership") == "leave"
            })

            // Assert
            let member = try #require(try await scenario.server.membership(of: bob.user, in: room, as: alice))
            let atNio = try await carol.memberEvents(of: bob.user, in: room)
            #expect(member.sender == alice.userID)
            #expect(member.string("reason") == "Team only")
            #expect(atNio.map(\.membership).suffix(2) == ["knock", "leave"])
            #expect(app.prompts.reasonQuestions.map(\.destructive) == [true])
        }
    }

    /// In Bob's room, which takes requests, Alice has the default level: the room lets everyone invite (`invite` 0) but
    /// removing needs `kick` 50, so Dave's request under Asked to Join offers Approve and no Decline.
    @Test func askedToJoinRowsOfferOnlyWhatTheLevelsAllow() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let dave = try await scenario.server.registerUser(prefix: "dave")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await scenario.server.createRoom(as: bob.account, CapabilityRoomSetup(name: "Plans", joinRule: .knock, members: [alice]))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await scenario.server.knock(dave, on: room, reason: "Hello")

            // Act
            let window = try app.window
            await app.act { window.openConversationDetails(tab: .members) }
            try await app.settle("Dave listed under Asked to Join") {
                window.details.sheet?.members.rows.contains { row in
                    if case .member(let member) = row { member.id == dave.userID } else { false }
                } == true
            }
            let row = window.details.sheet?.members.rows.compactMap { row -> DetailsMember? in
                if case .member(let member) = row, member.id == dave.userID { member } else { nil }
            }.first

            // Assert
            #expect(row?.answers.approve == true)
            #expect(row?.answers.decline == false)
        }
    }
}

/// An answer to a request to join.
enum RequestAnswer {
    /// Approve.
    case approve
    /// Decline.
    case decline
}

extension CapabilityApp {
    /// Opens the shown room's details on the Members tab and returns the Approve and Decline of `user`'s Asked to Join
    /// row once it offers `answer`.
    func requestButtons(of user: UserId, offering answer: RequestAnswer) async throws -> DetailsRequestButtons {
        let window = try window
        await act { window.openConversationDetails(tab: .members) }
        var found: DetailsRequestButtons?
        try await settle("\(user.rawValue)'s request offering \(answer)") {
            guard let members = window.details.sheet?.members else {
                return false
            }
            members.layoutSubtreeIfNeeded()
            members.table.layoutSubtreeIfNeeded()
            let label = L10n.detailsApproveRequestOf(name: UserText(Self.shownName(of: user, in: members)))
            found = members.descendants(of: DetailsRequestButtons.self).first { $0.approve.accessibilityLabel() == label }
            switch answer {
            case .approve: return found.map { !$0.approve.isHidden } == true
            case .decline: return found.map { !$0.decline.isHidden } == true
            }
        }
        guard let found else {
            throw CapabilityFailure.noForm("the request's buttons")
        }
        return found
    }

    /// The name the Members tab's row of `user` shows.
    static func shownName(of user: UserId, in members: DetailsMembersView) -> String {
        members.rows.compactMap { row -> String? in
            if case .member(let member) = row, member.id == user { member.name } else { nil }
        }.first ?? user.rawValue
    }
}
