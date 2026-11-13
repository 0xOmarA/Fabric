import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricPresentation
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The details in the production window (DESIGN.md 3.13.1): View › Show Details (⌥⌘I) opens the shown conversation's
/// details in their form and closes them when open.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DetailsCompositionTests {
    /// A room opens the details sheet (580 pt wide, with About and Members), a one-to-one conversation the profile panel
    /// in the right card naming the other person, a space its sheet from Space Details… with no Members tab, and with no
    /// conversation shown nothing opens; ⌥⌘I again closes what is open.
    @Test func detailsOpenInTheirFormPerKind() async throws {
        // Arrange
        let carol = try UserId("@carol:fabric.test")
        let direct = try RoomId("!carol-direct:fabric.test")
        let space = try RoomId("!space:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1, space: "Work", spaceChildren: [0]) { scene, _ in
            scene.transport.answer(.get, RoomLinksCompositionTests.syncPath, status: 200, body: RoomLinksCompositionTests.directChatResponse(direct, with: carol))
        }
        await open.scene.settle { open.session.listModel.content.items.contains { $0.id == direct && $0.directness == .direct } }
        let window = open.window

        // Act
        try await open.show(open.rooms[0])
        await open.scene.settle { window.headerFacts != nil }
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let roomForm = window.details.form
        let roomTabs = window.details.sheet?.content.tabs
        let roomWidth = window.details.sheetWindow?.contentLayoutRect.width
        window.perform(.toggleInspector)
        let closedRoom = window.details.form
        try await open.show(direct)
        await open.scene.settle { window.headerFacts?.joinedMembers.count == 2 }
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let directForm = window.details.form
        let directInspector = window.inspector.content
        let rightCardShown = window.split.isRightCardShown
        window.perform(.toggleInspector)
        let closedDirect = window.details.form
        let rightCardAfter = window.split.isRightCardShown
        window.showSpaceDetails(space)
        await open.commandsSettled()
        let spaceForm = window.details.form
        let spaceTabs = window.details.sheet?.content.tabs
        window.perform(.toggleInspector)
        open.session.showNoRoom()
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let nothingShown = window.details.form
        await open.close()

        // Assert
        #expect(roomForm == .sheet)
        #expect(roomTabs?.prefix(2) == [.about, .members])
        #expect(roomWidth == 580)
        #expect(closedRoom == DetailsForm.none)
        #expect(directForm == .panel)
        #expect(directInspector == .profile(carol))
        #expect(rightCardShown)
        #expect(closedDirect == DetailsForm.none)
        #expect(!rightCardAfter)
        #expect(spaceForm == .sheet)
        #expect(spaceTabs?.contains(.members) == false)
        #expect(nothingShown == DetailsForm.none)
    }

    /// The space whose sheet Space Details… opens.
    nonisolated static let space = try! RoomId("!space:fabric.test")
    /// Alice, joined to every scene room.
    nonisolated static let alice = try! UserId("@alice:fabric.test")

    /// Leave Space… in a space's sheet asks once and leaves that space, not the conversation on screen: the leave goes
    /// to the space's `/leave` (refused here, so the scene ends) and none to the shown room's; the sheet closes.
    @Test func leaveSpaceLeavesTheSpaceItsSheetShows() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, space: "Work", spaceChildren: [0])
        let transport = open.scene.transport
        let spaceLeave = "/_matrix/client/v3/rooms/!space:fabric.test/leave"
        transport.answer(.post, spaceLeave, status: 403, body: #"{"errcode":"M_CANNOT_LEAVE_SERVER_NOTICE_ROOM","error":"You cannot leave this room"}"#)
        transport.answer(.get, "/_matrix/client/v3/rooms/!space:fabric.test/state/m.room.member/@me:fabric.test", status: 200, body: #"{"membership":"join"}"#)
        let window = open.window
        try await open.show(open.rooms[0])
        window.showSpaceDetails(Self.space)
        await open.commandsSettled()
        let sheet = try #require(window.details.sheet)

        // Act
        sheet.handle(.leaveSpace)
        await open.commandsSettled()
        let asked = open.scene.prompts.confirmations.count
        let spaceLeaves = transport.count(.post, spaceLeave)
        let roomLeaves = transport.count(.post, "/_matrix/client/v3/rooms/!room0:fabric.test/leave")
        let form = window.details.form
        await open.close()

        // Assert
        #expect(asked == 1)
        #expect(spaceLeaves == 1)
        #expect(roomLeaves == 0)
        #expect(form == DetailsForm.none)
    }

    /// A second ⌥⌘I while the first open still reads the store closes it before anything shows, so no sheet opens (none
    /// queued behind another); Space Details… while a conversation's details read leaves the space's sheet alone.
    @Test func aSecondOpenWhileTheFirstReadsShowsOnlyTheLatest() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, space: "Work", spaceChildren: [0])
        let window = open.window
        try await open.show(open.rooms[0])
        await open.scene.settle { window.headerFacts != nil }

        // Act
        window.perform(.toggleInspector)
        let reading = window.details.opening
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let twice = window.details.form
        let stillReading = window.details.opening
        window.perform(.toggleInspector)
        window.showSpaceDetails(Self.space)
        await open.commandsSettled()
        let latest = window.details.room
        let latestTabs = window.details.sheet?.content.tabs
        await open.close()

        // Assert
        #expect(reading == open.rooms[0])
        #expect(twice == DetailsForm.none)
        #expect(stillReading == nil)
        #expect(latest == Self.space)
        #expect(latestTabs?.contains(.members) == false)
    }

    /// A conversation's sheet closes when another conversation is selected; a space's sheet stays; the profile panel
    /// gives up the right card's header slot and its details when the card takes other content (View › Members).
    @Test func detailsCloseWithTheirConversationAndThePanelGivesUpTheCard() async throws {
        // Arrange
        let carol = try UserId("@carol:fabric.test")
        let direct = try RoomId("!carol-direct:fabric.test")
        let open = try await OpenWindow.launch(rooms: 2, space: "Work", spaceChildren: [0]) { scene, _ in
            scene.transport.answer(.get, RoomLinksCompositionTests.syncPath, status: 200, body: RoomLinksCompositionTests.directChatResponse(direct, with: carol))
        }
        await open.scene.settle { open.session.listModel.content.items.contains { $0.id == direct && $0.directness == .direct } }
        let window = open.window
        try await open.show(open.rooms[0])
        await open.scene.settle { window.headerFacts != nil }
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let opened = window.details.form

        // Act
        try await open.show(open.rooms[1])
        let afterSelection = window.details.form
        window.showSpaceDetails(Self.space)
        await open.commandsSettled()
        try await open.show(open.rooms[0])
        let spaceAfterSelection = window.details.room
        window.perform(.toggleInspector)
        try await open.show(direct)
        await open.scene.settle { window.headerFacts?.joinedMembers.count == 2 }
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let panelSlot = window.sideCard.slots.controller(in: .header) === window.details.panel?.headerController
        window.perform(.members)
        let afterMembers = (form: window.details.form, room: window.details.room, slot: window.sideCard.slots.controller(in: .header))
        let inspector = window.inspector.content
        await open.close()

        // Assert
        #expect(opened == .sheet)
        #expect(afterSelection == DetailsForm.none)
        #expect(spaceAfterSelection == Self.space)
        #expect(panelSlot)
        #expect(afterMembers.form == DetailsForm.none)
        #expect(afterMembers.room == nil)
        #expect(afterMembers.slot == nil)
        #expect(inspector == .members(direct))
    }

    /// Hide Alerts chosen from the sheet's notification pill writes the room's override rule (one `PUT`, no room rule),
    /// and once the server's rules come back through sync the pill reads Alerts Hidden and its menu's checkmark sits on
    /// Hide Alerts, whose subtitle says nothing from the conversation notifies.
    @Test func notificationPillMovesOnTheEcho() async throws {
        // Arrange
        let rules = RoomNotificationsCompositionTests.self
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            rules.script(scene.transport, before: rules.ruleset(), after: rules.ruleset(override: [rules.muteRule]), put: rules.overridePath)
        }
        await open.waitUntilOwned()
        await rules.untilStored(rules.ruleset(), in: open)
        let window = open.window
        try await open.show(open.rooms[0])
        await open.scene.settle { window.headerFacts != nil }
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let sheet = try #require(window.details.sheet)
        let before = sheet.content.notifications

        // Act
        sheet.handle(.notificationLevel(.hidden))
        await open.scene.settle { sheet.content.notifications == .hidden }
        let after = sheet.content.notifications
        let pill = sheet.header.notifications.label
        let hide = sheet.header.notificationMenu?.items.first { $0.title == L10n.detailsHideAlerts() }
        let overrides = open.scene.transport.count(.put, rules.overridePath)
        let roomRules = open.scene.transport.count(.put, rules.roomRulePath)
        await open.close()

        // Assert
        #expect(before == .defaultLevel(.everyMessage))
        #expect(after == .hidden)
        #expect(pill == L10n.detailsLevelHidden())
        #expect(hide?.state == .on)
        #expect(hide?.subtitle == L10n.detailsHideAlertsNothingSubtitle())
        #expect(overrides == 1)
        #expect(roomRules == 0)
    }

    /// The favourite pill follows the room's tags while the sheet is open: a sync that tags the conversation
    /// `m.favourite` (from another device, here) fills its star.
    @Test func favouritePillFollowsTheTagsEcho() async throws {
        // Arrange
        let echo =
            #"{"next_batch":"s2","rooms":{"join":{"!room0:fabric.test":{"account_data":{"events":[{"type":"m.tag","content":{"tags":{"m.favourite":{"order":0.5}}}}]}}}}}"#
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let window = open.window
        try await open.show(open.rooms[0])
        await open.scene.settle { window.headerFacts != nil }
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let sheet = try #require(window.details.sheet)
        let before = sheet.content.star

        // Act
        open.scene.transport.answer(.get, RoomLinksCompositionTests.syncPath, status: 200, body: echo)
        await open.scene.settle { sheet.content.star == .on }
        let after = sheet.content.star
        let symbol = sheet.header.favourite.symbol
        await open.close()

        // Assert
        #expect(before == .off)
        #expect(after == .on)
        #expect(symbol == .starFill)
    }
}

/// The person page pushed from the Members tab over a window whose account another process keeps, so what its buttons
/// record stays in the inbox to be read (`WindowBench`).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DetailsPersonPageTests {
    /// Message on Alice's page in a room's sheet opens the New Message draft with Alice, records nothing and closes the
    /// sheet;
    /// Verify Alice… on her page records a verification request to Alice. Both act on the page's person, not on a peer of
    /// the room, which a room does not have.
    /// After the New Message draft closed, the window still counts the right card as open, so the first toggle only closes
    /// it: a known issue the run shows by name until it is fixed.
    @Test func personPageMessageAndVerifyActOnThePagesPerson() async throws {
        // Arrange
        let alice = DetailsCompositionTests.alice
        let bench = try await WindowBench.launch(rooms: 1)
        let window = bench.window
        bench.session.open(bench.open.rooms[0], origin: .keyboard)
        await bench.scene.settle { window.headerFacts != nil }
        let openPage = { (afterDraft: Bool) async throws -> ProfileBodyView in
            window.perform(.toggleInspector)
            _ = await bench.scene.rest()
            if afterDraft {
                withKnownIssue("Toggle Inspector needs a second press after the New Message draft closes: the window still counts the right card as open") {
                    #expect(window.details.sheet != nil)
                }
            }
            if window.details.sheet == nil {
                window.perform(.toggleInspector)
            }
            await bench.scene.settle { window.details.feed?.shown?.groups.flatMap(\.members).contains { $0.id == alice } == true }
            let sheet = try #require(window.details.sheet)
            sheet.handle(.member(alice))
            return try #require(sheet.pages.last?.profile)
        }

        // Act
        let page = try await openPage(false)
        page.buttons.first?.performClick(nil)
        await bench.scene.settle { window.newMessage?.pane.people == [alice] && window.pane.newConversationComposer != nil }
        let messaged = window.newMessage?.pane.people ?? []
        let chats = try await bench.commands(of: OpenDMCommand.self)
        let afterMessage = window.details.form
        window.newMessage?.pane.onRequest?(.cancel)
        await bench.scene.settle { window.newMessage == nil && window.headerFacts != nil && bench.session.shownRoom == bench.open.rooms[0] }
        let again = try await openPage(true)
        let verify = again.cardViews.flatMap(\.rowViews).first { row in
            guard case .action(_, _, _, .verify) = row.row else {
                return false
            }
            return true
        }
        let pressed = verify?.accessibilityPerformPress()
        await bench.scene.settle(untilAsync: { (try? await bench.commands(of: VerificationCommand.self))?.isEmpty == false })
        let verified: [UserId] = try await bench.commands(of: VerificationCommand.self).compactMap { command in
            guard case .start(.user(let user)) = command else {
                return nil
            }
            return user
        }
        await bench.close()

        // Assert
        #expect(page.buttons.first?.cell?.accessibilityLabel() == L10n.detailsMessage())
        #expect(page.buttons.first?.cell?.accessibilityHelp() == L10n.detailsMessagePerson(name: UserText(page.content.name)))
        #expect(messaged == [alice])
        #expect(chats.isEmpty)
        #expect(afterMessage == DetailsForm.none)
        #expect(pressed == true)
        #expect(verified == [alice])
    }
}
