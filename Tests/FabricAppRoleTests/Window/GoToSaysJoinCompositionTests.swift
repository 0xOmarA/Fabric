import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The two controls that follow a room upgrade say Join when a press would join (the lead's rule of 2026-11-13: nothing
/// another person sees happens without an act whose meaning is plain; the audit of what reaches others, rows 6 and 13):
/// the details' Join Earlier Conversation and the standing bar's Join New Room read so where the account is not in the
/// other room, their tooltip and VoiceOver help say the people there will see the join, and one press sends one join;
/// Go to Earlier Conversation and Go to New Room, shown where the account is in it, send nothing, also when pressed
/// where the account is not in it; a room the account cannot join is not offered as a join; a refused join says why.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct GoToSaysJoinCompositionTests {
    /// The older room on another server, which the scene's first room continues.
    nonisolated static let earlier = try! RoomId("!old:elsewhere.example")
    /// Its join.
    nonisolated static let earlierJoin = "/_matrix/client/v3/join/!old:elsewhere.example"
    /// Its summary.
    nonisolated static let earlierSummary = "/_matrix/client/v1/room_summary/!old:elsewhere.example"
    /// The newer room on another server, which replaced the scene's first room.
    nonisolated static let successor = try! RoomId("!new:elsewhere.example")
    /// Its join.
    nonisolated static let successorJoin = "/_matrix/client/v3/join/!new:elsewhere.example"
    /// Its summary.
    nonisolated static let successorSummary = "/_matrix/client/v1/room_summary/!new:elsewhere.example"
    /// Bob, who upgraded, on that server.
    nonisolated static let bob = try! UserId("@bob:elsewhere.example")
    /// The scene's first room's create event, naming the older room.
    nonisolated static let create = SceneState(
        type: "m.room.create", content: #"{"room_version":"11","predecessor":{"room_id":"!old:elsewhere.example"}}"#, sender: bob)
    /// The scene's first room's tombstone, naming the newer room.
    nonisolated static let tombstone = SceneState(
        type: "m.room.tombstone", content: #"{"body":"This room has moved","replacement_room":"!new:elsewhere.example"}"#, sender: bob)
    /// The server's room versions.
    nonisolated static let capabilities = #"{"capabilities":{"m.room_versions":{"default":"11","available":{"10":"stable","11":"stable"}}}}"#

    /// A summary of `room` under `rule`.
    static func summary(of room: RoomId, rule: String) -> String {
        #"{"room_id":"\#(room.rawValue)","num_joined_members":3,"world_readable":false,"guest_can_join":false,"join_rule":"\#(rule)","room_version":"11"}"#
    }

    /// The answer to the read of the account's own member event in a room it is not in, which follows a refused join.
    nonisolated static let notMember = #"{"errcode":"M_NOT_FOUND","error":"Event not found."}"#
    /// A refusal of a join.
    nonisolated static let refusal = #"{"errcode":"M_FORBIDDEN","error":"You are not invited to this room."}"#

    /// The rows of the earlier-conversation card of the open details, once it holds more than its sentence.
    static func earlierRows(of open: OpenWindow) async -> [DetailsRow] {
        let window = open.window
        await open.scene.settle {
            Self.earlierCard(of: window).map { $0.count > 1 } == true
        }
        return Self.earlierCard(of: window) ?? []
    }

    /// The earlier-conversation card of the open sheet.
    static func earlierCard(of window: MainWindowController) -> [DetailsRow]? {
        window.details.sheet?.content.about.first { $0.rows.first == .note(L10n.detailsContinuesEarlier()) }?.rows
    }

    /// The row of the open sheet's About tab doing `command`, as drawn.
    static func rowView(doing command: DetailsCommand, in window: MainWindowController) -> DetailsRowView? {
        guard let view = window.details.sheet?.view else {
            return nil
        }
        view.layoutSubtreeIfNeeded()
        return descendants(of: view).compactMap { $0 as? DetailsRowView }.first { $0.rowCommand == command }
    }

    /// Every view under `view`.
    static func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    /// Opens the details of the scene's first room.
    static func openDetails(of open: OpenWindow) async throws {
        try await open.show(open.rooms[0])
        await open.scene.settle { open.window.headerFacts != nil }
        open.window.perform(.toggleInspector)
        await open.commandsSettled()
    }

    /// Not in the older room, which anyone may join: the details offer Join Earlier Conversation, its tooltip and help
    /// saying the people there will see the join; a press of Go to Earlier Conversation (the label it had) sends nothing;
    /// one press of Join sends one join and opens the older room.
    @Test func notInTheEarlierRoomTheDetailsSayJoinAndOnePressJoinsOnce() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [Self.create]]) { scene, account in
            scene.transport.answer(.get, Self.earlierSummary, status: 200, body: Self.summary(of: Self.earlier, rule: "public"))
            scene.transport.answer(.post, Self.earlierJoin, status: 200, body: #"{"room_id":"!old:elsewhere.example"}"#)
            try await scene.recordFacts(versions: ["v1.15"], capabilities: Self.capabilities, of: account.key)
        }
        await open.waitUntilOwned()
        try await Self.openDetails(of: open)
        let window = open.window

        // Act
        let rows = await Self.earlierRows(of: open)
        let row = Self.rowView(doing: .joinEarlierConversation, in: window)
        let drawn = (tooltip: row?.toolTip, help: row?.accessibilityHelp(), label: row?.accessibilityLabel())
        window.details.sheet?.handle(.goToEarlierConversation)
        await open.commandsSettled()
        await open.scene.settle { Self.earlierCard(of: window).map { $0.count > 1 } == true }
        let joinsAfterGoTo = open.scene.transport.requests(.post, Self.earlierJoin).count
        window.details.sheet?.handle(.joinEarlierConversation)
        await open.scene.settle { open.session.shownRoom == Self.earlier }
        let joins = open.scene.transport.requests(.post, Self.earlierJoin).count
        let shown = open.session.shownRoom
        await open.close()

        // Assert
        #expect(rows.last == .action(title: L10n.detailsJoinEarlierConversation(), symbol: nil, isDestructive: false, command: .joinEarlierConversation))
        #expect(drawn.tooltip == L10n.detailsJoinEarlierConversationHelp())
        #expect(drawn.help == L10n.detailsJoinEarlierConversationHelp())
        #expect(drawn.label == "Join Earlier Conversation")
        #expect(joinsAfterGoTo == 0)
        #expect(joins == 1)
        #expect(shown == Self.earlier)
    }

    /// In the older room already: the details offer Go to Earlier Conversation, with no join help, and a press opens
    /// the older room and sends nothing.
    @Test func inTheEarlierRoomTheDetailsSayGoToAndSendNothing() async throws {
        // Arrange
        let moved = SceneState(type: "m.room.tombstone", content: #"{"body":"moved","replacement_room":"!room1:fabric.test"}"#)
        let create = SceneState(type: "m.room.create", content: #"{"room_version":"11","predecessor":{"room_id":"!room0:fabric.test"}}"#)
        let open = try await OpenWindow.launch(rooms: 2, state: [0: [moved], 1: [create]])
        await open.waitUntilOwned()
        try await open.show(open.rooms[1])
        await open.scene.settle { open.window.headerFacts != nil }
        open.window.perform(.toggleInspector)
        await open.commandsSettled()
        let window = open.window

        // Act
        let rows = await Self.earlierRows(of: open)
        let row = Self.rowView(doing: .goToEarlierConversation, in: window)
        let help = row?.accessibilityHelp()
        window.details.sheet?.handle(.goToEarlierConversation)
        await open.scene.settle { open.session.shownRoom == open.rooms[0] }
        let joins = open.scene.transport.paths(.post, prefix: "/_matrix/client/v3/join/")
        let shown = open.session.shownRoom
        await open.close()

        // Assert
        #expect(rows.last == .action(title: L10n.detailsGoToEarlierConversation(), symbol: nil, isDestructive: false, command: .goToEarlierConversation))
        #expect(help == nil)
        #expect(joins.isEmpty)
        #expect(shown == open.rooms[0])
    }

    /// An older room that needs an invitation, or that the server answers it has no such room, is not offered as a
    /// join: the card says why and holds no control, and nothing is sent.
    @Test(arguments: [(200, "invite"), (404, "")])
    func anEarlierRoomThatCannotBeJoinedIsNotOfferedAsAJoin(status: Int, rule: String) async throws {
        // Arrange
        let body = status == 200 ? Self.summary(of: Self.earlier, rule: rule) : #"{"errcode":"M_NOT_FOUND","error":"Room not found"}"#
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [Self.create]]) { scene, account in
            scene.transport.answer(.get, Self.earlierSummary, status: status, body: body)
            try await scene.recordFacts(versions: ["v1.15"], capabilities: Self.capabilities, of: account.key)
        }
        await open.waitUntilOwned()
        try await Self.openDetails(of: open)

        // Act
        let rows = await Self.earlierRows(of: open)
        let joins = open.scene.transport.paths(.post, prefix: "/_matrix/client/v3/join/")
        await open.close()

        // Assert
        let reason = status == 200 ? L10n.detailsEarlierNeedsInvitation() : L10n.detailsEarlierUnreachable()
        #expect(rows == [.note(L10n.detailsContinuesEarlier()), .note(reason)])
        #expect(joins.isEmpty)
    }

    /// Join Earlier Conversation that the server refuses says why in a message, and the window stays where it was.
    @Test func aRefusedEarlierJoinSaysWhy() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [Self.create]]) { scene, account in
            scene.transport.answer(.get, Self.earlierSummary, status: 200, body: Self.summary(of: Self.earlier, rule: "public"))
            scene.transport.answer(.post, Self.earlierJoin, status: 403, body: Self.refusal)
            scene.transport.answer(.get, "/_matrix/client/v3/rooms/!old:elsewhere.example/state/m.room.member/@me:fabric.test", status: 404, body: Self.notMember)
            try await scene.recordFacts(versions: ["v1.15"], capabilities: Self.capabilities, of: account.key)
        }
        await open.waitUntilOwned()
        try await Self.openDetails(of: open)
        _ = await Self.earlierRows(of: open)

        // Act
        open.window.details.sheet?.handle(.joinEarlierConversation)
        await open.scene.settle { !open.scene.prompts.informations.isEmpty }
        let told = open.scene.prompts.informations
        let joins = open.scene.transport.requests(.post, Self.earlierJoin).count
        let shown = open.session.shownRoom
        await open.close()

        // Assert
        #expect(told.count == 1 && told.first?.isEmpty == false, "\(told)")
        #expect(joins == 1)
        #expect(shown == open.rooms[0])
    }

    /// The standing bar of a replaced room whose new room the account is not in, and may join: Join New Room, its
    /// tooltip and help saying the people there will see the join; a press of Go to New Room (the label it had) sends
    /// nothing; one press of Join sends one join and opens the new room.
    @Test func notInTheNewRoomTheBarSaysJoinAndOnePressJoinsOnce() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [Self.tombstone]]) { scene, account in
            scene.transport.answer(.get, Self.successorSummary, status: 200, body: Self.summary(of: Self.successor, rule: "public"))
            scene.transport.answer(.post, Self.successorJoin, status: 200, body: #"{"room_id":"!new:elsewhere.example"}"#)
            try await scene.recordFacts(versions: ["v1.15"], capabilities: Self.capabilities, of: account.key)
        }
        await open.waitUntilOwned()
        try await open.show(open.rooms[0])
        await open.scene.settle { open.window.pane.standingBar?.shown.buttons.isEmpty == false }
        let bar = try #require(open.window.pane.standingBar)

        // Act
        let offered = bar.shown.buttons
        let drawn = (title: bar.joinNewRoomButton.title, tooltip: bar.joinNewRoomButton.toolTip, help: bar.joinNewRoomButton.accessibilityHelp())
        bar.goToNewRoom(nil)
        await open.scene.settled { await open.session.standingActionsSettled() }
        await open.scene.settle { open.window.pane.standingBar?.shown.buttons.isEmpty == false }
        let joinsAfterGoTo = open.scene.transport.requests(.post, Self.successorJoin).count
        bar.joinNewRoom(nil)
        await open.scene.settle { open.session.shownRoom == Self.successor }
        let joins = open.scene.transport.requests(.post, Self.successorJoin).count
        await open.close()

        // Assert
        #expect(offered == [.joinNewRoom])
        #expect(drawn.title == "Join New Room")
        #expect(drawn.tooltip == L10n.standingJoinNewRoomHelp())
        #expect(drawn.help == L10n.standingJoinNewRoomHelp())
        #expect(joinsAfterGoTo == 0)
        #expect(joins == 1)
    }

    /// The standing bar of a replaced room whose new room the account is in: Go to New Room, and a press opens the new
    /// room and sends nothing.
    @Test func inTheNewRoomTheBarSaysGoToAndSendsNothing() async throws {
        // Arrange
        let moved = SceneState(type: "m.room.tombstone", content: #"{"body":"moved","replacement_room":"!room1:fabric.test"}"#)
        let create = SceneState(type: "m.room.create", content: #"{"room_version":"11","predecessor":{"room_id":"!room0:fabric.test"}}"#)
        let open = try await OpenWindow.launch(rooms: 2, state: [0: [moved], 1: [create]])
        await open.waitUntilOwned()
        try await open.show(open.rooms[0])
        await open.scene.settle { open.window.pane.standingBar?.shown.buttons.isEmpty == false }
        let bar = try #require(open.window.pane.standingBar)

        // Act
        let offered = bar.shown.buttons
        bar.goToNewRoom(nil)
        await open.scene.settle { open.session.shownRoom == open.rooms[1] }
        let joins = open.scene.transport.paths(.post, prefix: "/_matrix/client/v3/join/")
        let shown = open.session.shownRoom
        await open.close()

        // Assert
        #expect(offered == [.goToNewRoom])
        #expect(joins.isEmpty)
        #expect(shown == open.rooms[1])
    }

    /// Join New Room that the server refuses says why in a message, and the window stays on the old room.
    @Test func aRefusedNewRoomJoinSaysWhy() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [Self.tombstone]]) { scene, account in
            scene.transport.answer(.get, Self.successorSummary, status: 200, body: Self.summary(of: Self.successor, rule: "public"))
            scene.transport.answer(.post, Self.successorJoin, status: 403, body: Self.refusal)
            scene.transport.answer(.get, "/_matrix/client/v3/rooms/!new:elsewhere.example/state/m.room.member/@me:fabric.test", status: 404, body: Self.notMember)
            try await scene.recordFacts(versions: ["v1.15"], capabilities: Self.capabilities, of: account.key)
        }
        await open.waitUntilOwned()
        try await open.show(open.rooms[0])
        await open.scene.settle { open.window.pane.standingBar?.shown.buttons == [.joinNewRoom] }
        let bar = try #require(open.window.pane.standingBar)

        // Act
        bar.joinNewRoom(nil)
        await open.scene.settled { await open.session.standingActionsSettled() }
        let told = open.scene.prompts.informations
        let shown = open.session.shownRoom
        await open.close()

        // Assert
        #expect(told.count == 1 && told.first?.isEmpty == false, "\(told)")
        #expect(shown == open.rooms[0])
    }
}
