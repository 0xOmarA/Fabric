import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Joining, leaving, invites and knocks through the app as it ships (PLAN W15.2; trace rows CAP-join, CAP-leave,
/// CAP-invite and CAP-knock): Alice signs in through the window; Bob (and Carol) are nio clients of the same server who
/// own the rooms. Alice's membership is read where the room's members see it (tuwunel's room state as Bob, the room's
/// history as Bob's nio reads it) and, for an invite she sends, where its invitee sees it (Carol's nio); the reverse,
/// an invite Bob sends, is answered from the bar the window shows in the composer's place, and a knock Bob sends shows
/// under Asked to Join in Alice's Members tab. Ask to Join's popover is the composition's own: the offscreen
/// presentation records it (`SurfaceRecorder.askToJoin`) where AppKit would show it, and the test fills and sends it.
///
/// Breakages (recorded 2026-11-09), one per test: Join Room's Open no longer navigating to the address it names, Room ›
/// Leave unwired from the window's commands, Invite People unwired from the details' commands, the standing bar's Accept
/// and Decline doing nothing (Accept serves both invite tests), the directory's knock sent as a join, and the departure
/// line drawn as the composer: each test comes to rest before its effect (the request is refused for the knock).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MembershipCapabilityTests {
    /// Alice types a room's address into Join Room's address band and presses Open, which shows the room's preview with
    /// no question, then presses its Join: tuwunel holds her join, Bob's nio reads it in the room's history, and the
    /// window shows the room.
    @Test(arguments: HomeserverKind.allCases) func joinByAddressFromJoinRoomReachesNioAndTuwunel(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let address = scenario.server.ownName("lounge")
            let alias = "#\(address):\(scenario.server.serverName)"
            let room = try await scenario.server.createRoom(as: bob.account, CapabilityRoomSetup(name: "Lounge", aliasLocalPart: address, joinRule: .publicRoom))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let page = try await app.openDirectory()

            // Act
            await app.openAddress(alias, in: page)
            let preview = try await app.shownPreview(showing: "Join to see messages")
            await app.act { CapabilityApp.press(preview.actionButton) }
            try await app.settle("the joined room shown") { (try? app.session.shownRoom) == room }

            // Assert
            let member = try await scenario.server.membership(of: alice.userID, in: room, as: bob.account)
            let history = try await bob.stateHistory(in: room).all("m.room.member", stateKey: alice.userID.rawValue)
            #expect(member?.string("membership") == "join")
            #expect(member?.sender == alice.userID)
            #expect(history.values("membership") == ["join"])
            #expect(app.prompts.confirmations.isEmpty)
            let listed = try app.session.listModel.content.items.map(\.id)
            #expect(listed.contains(room))
        }
    }

    /// Alice leaves the shown room through Room › Leave and confirms: tuwunel holds her leave, Bob's nio reads it after
    /// her join in the room's history, and the window stops showing and listing the room.
    @Test(arguments: HomeserverKind.allCases) func leaveFromTheRoomMenuReachesNioAndTuwunel(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)

            // Act
            try await app.leaveShownRoom()
            try await app.settle("the left room gone from the list") {
                (try? app.session.listModel.content.items.contains { $0.id == room }) == false
            }

            // Assert
            let member = try await scenario.server.membership(of: alice.userID, in: room, as: bob.account)
            let history = try await bob.stateHistory(in: room).all("m.room.member", stateKey: alice.userID.rawValue)
            #expect(member?.string("membership") == "leave")
            #expect(member?.sender == alice.userID)
            #expect(history.values("membership") == ["invite", "join", "leave"])
            #expect(history.last?.sender == alice.userID)
            #expect(app.prompts.confirmations.count == 1)
            #expect(try app.session.shownRoom == nil)
        }
    }

    /// Alice adds Carol to the shown room through its details' Invite People: tuwunel holds Carol's invite from Alice,
    /// Carol's nio is invited, Bob's nio reads the invite in the room's history, and the sheet says Carol was invited.
    @Test(arguments: HomeserverKind.allCases) func inviteFromAddPeopleReachesNioAndTuwunel(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let carol = try await scenario.server.counterpart(prefix: "carol")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)

            // Act
            let sheet = try await app.invite([carol.user])

            // Assert
            let member = try await scenario.server.membership(of: carol.user, in: room, as: bob.account)
            let invited = try await carol.invitedRooms()
            let history = try await bob.stateHistory(in: room).all("m.room.member", stateKey: carol.user.rawValue)
            #expect(member?.string("membership") == "invite")
            #expect(member?.sender == alice.userID)
            #expect(invited.contains(room.rawValue))
            #expect(history.values("membership") == ["invite"])
            #expect(history.map(\.sender) == [alice.userID])
            guard case .finished(let results) = sheet.model.state else {
                Issue.record("Add People ended \(sheet.model.state)")
                return
            }
            #expect(results.map(\.user) == [carol.user])
            #expect(results.map(\.outcome) == [.invited])
        }
    }

    /// Bob invites Alice from nio: the window lists the invite and, opened, shows Accept and Decline in the composer's
    /// place; Accept joins her at tuwunel, Bob's nio reads her join after his invite, and the composer comes back.
    @Test(arguments: HomeserverKind.allCases) func inviteFromNioAcceptedFromTheStandingBarJoinsAtTuwunel(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await scenario.server.createRoom(as: bob.account, CapabilityRoomSetup(name: "Plans", invite: [alice.userID]))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let bar = try await app.openInvite(room)

            // Act
            await app.act { bar.accept(nil) }
            try await app.settle("the composer in the bar's place") { (try? app.window.pane.standing) == .composer }

            // Assert
            let member = try await scenario.server.membership(of: alice.userID, in: room, as: bob.account)
            let history = try await bob.stateHistory(in: room).all("m.room.member", stateKey: alice.userID.rawValue)
            #expect(member?.string("membership") == "join")
            #expect(member?.sender == alice.userID)
            #expect(history.values("membership") == ["invite", "join"])
            #expect(history.map(\.sender) == [bob.user, alice.userID])
            #expect(try app.session.shownRoom == room)
        }
    }

    /// Bob invites Alice from nio and she declines from the bar: tuwunel holds her rejection (her leave), Bob's nio reads
    /// it after his invite, and the window no longer lists the invite.
    @Test(arguments: HomeserverKind.allCases) func inviteFromNioDeclinedFromTheStandingBarLeavesAtTuwunel(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await scenario.server.createRoom(as: bob.account, CapabilityRoomSetup(name: "Plans", invite: [alice.userID]))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let bar = try await app.openInvite(room)

            // Act
            await app.act { bar.decline(nil) }
            try await app.settle("the declined invite gone from the list") {
                (try? app.session.listModel.content.items.contains { $0.id == room }) == false
            }

            // Assert
            let member = try await scenario.server.membership(of: alice.userID, in: room, as: bob.account)
            let history = try await bob.stateHistory(in: room).all("m.room.member", stateKey: alice.userID.rawValue)
            #expect(member?.string("membership") == "leave")
            #expect(member?.sender == alice.userID)
            #expect(history.values("membership") == ["invite", "leave"])
            #expect(history.last?.sender == alice.userID)
        }
    }

    /// Alice finds Bob's room, which people ask to join, in Join Room's directory and asks with a message: tuwunel holds
    /// her knock with the message as its reason, Bob's nio reads it in the room's history, and the row says the request
    /// was sent.
    @Test(arguments: HomeserverKind.allCases) func knockFromTheDirectoryReachesNioAndTuwunel(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let name = scenario.server.ownName("Book club")
            let room = try await scenario.server.createRoom(as: bob.account, CapabilityRoomSetup(name: name, listed: true, joinRule: .knock))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let page = try await app.openDirectory()
            try await app.search(name, in: page)

            // Act
            try await app.pressRowButton(FormsCopy.askToJoin, ofRoomNamed: name, in: page)
            let shown = app.surfaces.isVisible(.askToJoinPopover)
            guard let popover = app.surfaces.askToJoin else {
                Issue.record("Ask to Join opened no popover")
                return
            }
            await app.act {
                CapabilityApp.type("I'd like to join", into: popover.messageBox)
                popover.sendRequest()
            }
            try await app.settle("the request sent") {
                page.model.state.rooms.first { $0.id == room }.map { page.model.offer(for: $0) } == .requestSent
            }

            // Assert
            let member = try await scenario.server.membership(of: alice.userID, in: room, as: bob.account)
            let history = try await bob.stateHistory(in: room).all("m.room.member", stateKey: alice.userID.rawValue)
            #expect(shown)
            #expect(!app.surfaces.isVisible(.askToJoinPopover))
            #expect(member?.string("membership") == "knock")
            #expect(member?.string("reason") == "I'd like to join")
            #expect(member?.sender == alice.userID)
            #expect(history.values("membership") == ["knock"])
            #expect(history.values("reason") == ["I'd like to join"])
        }
    }

    /// Bob asks from nio to join Alice's room, which people ask to join, with a message: tuwunel holds his knock, and
    /// Alice, the room's admin, sees him under Asked to Join in the details' Members tab, with his name and no presence.
    @Test(arguments: HomeserverKind.allCases) func knockFromNioShowsUnderAskedToJoinInTheMembersTab(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await scenario.server.createRoom(as: alice, CapabilityRoomSetup(name: "Book club", joinRule: .knock))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let window = try app.window
            await app.act { window.openConversationDetails(tab: .members) }
            try await app.settle("the details' Members tab") { window.details.feed?.shown != nil }

            // Act
            try await bob.knock(on: room, reason: "I'd like to join")
            try await app.settle("Bob under Asked to Join") {
                Self.askedToJoin(in: window).map(\.id) == [bob.user]
            }

            // Assert
            let member = try await scenario.server.membership(of: bob.user, in: room, as: alice)
            let asked = Self.askedToJoin(in: window)
            let joined = window.details.feed?.shown?.groups.first { $0.kind == .joined }?.members.map(\.id) ?? []
            #expect(member?.string("membership") == "knock")
            #expect(member?.sender == bob.user)
            #expect(asked.map(\.presence) == [nil])
            #expect(!joined.contains(bob.user))
            #expect(window.details.feed?.shown?.groups.first { $0.kind == .askedToJoin }?.total == 1)
        }
    }

    /// The people the open details' Members tab lists under Asked to Join.
    static func askedToJoin(in window: MainWindowController) -> [DetailsMember] {
        window.details.feed?.shown?.groups.first { $0.kind == .askedToJoin }?.members ?? []
    }

    /// Bob removes Alice from the shown room from nio, stating why: the window puts his line, with the reason, in the
    /// composer's place, with nothing to press, and keeps the room listed as one she was removed from.
    @Test(arguments: HomeserverKind.allCases) func removalFromNioShowsTheDepartureLineAndKeepsTheRoomListed(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)

            // Act
            try await bob.remove(alice.userID, from: room, reason: "Off topic")
            try await app.settle("the departure line in the composer's place") {
                if case .bar = (try? app.window.pane.standing) { true } else { false }
            }

            // Assert
            let standing = try app.window.pane.standing
            let listed = try app.session.listModel.content.items.filter { $0.id == room }.map(\.standing)
            guard case .bar(let content) = standing else {
                Issue.record("the pane shows \(standing)")
                return
            }
            #expect(content.line.hasSuffix(" removed you: Off topic"))
            #expect(content.buttons.isEmpty)
            #expect(listed == [.held(.removed)])
            #expect(try app.session.shownRoom == room)
        }
    }

    /// Alice asked to join Bob's room, and Bob answers with an invite from nio: the window lists the invite and, opened,
    /// offers Accept and Decline; Accept joins her at tuwunel and Bob's nio reads her knock, his invite and her join.
    @Test(arguments: HomeserverKind.allCases) func knockAnsweredWithAnInviteFromNioOffersAcceptAndJoins(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await scenario.server.createRoom(as: bob.account, CapabilityRoomSetup(name: "Book club", joinRule: .knock))
            try await scenario.server.knock(alice, on: room, reason: "I'd like to join")
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settle("the request in the list") {
                (try? app.session.listModel.content.items.filter { $0.id == room }.map(\.standing)) == [.knocked]
            }

            // Act
            try await bob.invite(alice.userID, to: room)
            let bar = try await app.openInvite(room)
            await app.act { bar.accept(nil) }
            try await app.settle("the composer in the bar's place") { (try? app.window.pane.standing) == .composer }

            // Assert
            let member = try await scenario.server.membership(of: alice.userID, in: room, as: bob.account)
            let history = try await bob.stateHistory(in: room).all("m.room.member", stateKey: alice.userID.rawValue)
            #expect(member?.string("membership") == "join")
            #expect(history.values("membership") == ["knock", "invite", "join"])
            #expect(history.map(\.sender) == [alice.userID, bob.user, alice.userID])
        }
    }
}
