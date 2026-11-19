import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricPresentation
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// The menu bar's items the shell answers over features the window already has (DESIGN.md 3.29), each performed as
/// AppKit performs it: the item of the production window's menu bar, sent through the window's menu router, read back
/// from what the person sees or what the window recorded. View › Unread and Show Joins and Leaves flip their switch
/// and their checkmark; Conversation › Mark as Read or Unread follows the read state; Edit Last Message edits in
/// place; Copy Link to Conversation copies the link by alias or by ID; Go to Pinned n and First Unpinned open their
/// rows; Verify… asks to verify the person.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MenuItemsCompositionTests {
    /// Over a read conversation the item reads Mark as Unread and records one `m.marked_unread` flag set on it; over an
    /// unread one it reads Mark as Read and records one mark of it as read. Nothing else is recorded.
    @Test func markAsReadOrUnreadFollowsTheReadState() async throws {
        // Arrange
        let unread = SceneMessage.text("$unread:fabric.test", in: try RoomId("!room1:fabric.test"), body: "news", at: 1_700_000_100_000)
        let bench = try await WindowBench.launch(rooms: 2, extra: [unread])
        let open = bench.open
        try await open.show(open.rooms[0])
        await open.scene.settle { (try? Self.entry(.toggleRead, in: open).item.title) == L10n.menuMarkAsUnread() }
        let before = try await bench.commandKinds()

        // Act
        let unreadItem = try Self.entry(.toggleRead, in: open)
        let first = open.window.router.perform(.toggleRead, sender: unreadItem.item)
        let firstRest = await open.scene.rest()
        let afterFirst = try await bench.commandKinds()
        try await open.show(open.rooms[1])
        await open.scene.settle { (try? Self.entry(.toggleRead, in: open).item.title) == L10n.menuMarkAsRead() }
        let readItem = try Self.entry(.toggleRead, in: open)
        let second = open.window.router.perform(.toggleRead, sender: readItem.item)
        let secondRest = await open.scene.rest()
        let afterSecond = try await bench.commandKinds()
        let flags = try await bench.commands(of: SetMarkedUnreadCommand.self)
        let marks = try await bench.commands(of: MarkRoomReadCommand.self)
        await bench.close()

        // Assert
        #expect(unreadItem.enabled && readItem.enabled)
        #expect(first == .delivered && second == .delivered)
        #expect(firstRest == .resting && secondRest == .resting)
        #expect(afterFirst == before + [SetMarkedUnreadCommand.kind.rawValue])
        #expect(afterSecond == afterFirst + [MarkRoomReadCommand.kind.rawValue])
        #expect(flags == [SetMarkedUnreadCommand(room: open.rooms[0], flag: .yes)])
        #expect(marks.map(\.room) == [open.rooms[1]])
    }

    /// View › Unread turns the list's Unread switch on and off, its checkmark following; View › Show Joins and Leaves
    /// turns Settings' choice for people joining and leaving to hide and back to show (DESIGN 3.8.8.4), the open
    /// conversation following at once from the recorded edits, the checkmark with them, and the write on its way. The
    /// write is held: the scene's sync never echoes account data, so a write taken at once would leave the store
    /// without the server's copy, while the app's sync brings it.
    @Test func unreadAndJoinsAndLeavesFlipTheirSwitchesAndCheckmarks() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1) { scene, _ in
            scene.transport.keepAccountData(.read, pathPrefix: Self.accountData)
            scene.transport.keepAccountData(.write, pathPrefix: Self.accountData)
            scene.transport.hold(.put, Self.settingsDocument)
        }
        await open.waitUntilOwned()
        try await open.show(open.rooms[0])
        let room = open.rooms[0]
        let hidesJoins = { open.session.activityLines.settingsHide(.joinsAndLeaves) && open.session.activityLines.visibility(of: room).hidden.contains(.joinsAndLeaves) }
        let read = { () throws -> (unread: Bool, hidesJoins: Bool, unreadMark: NSControl.StateValue, joinsMark: NSControl.StateValue) in
            (
                open.session.list.filter.unread, hidesJoins(),
                try Self.entry(.showUnread, in: open).item.state, try Self.entry(.toggleJoinsAndLeaves, in: open).item.state
            )
        }
        let initially = try read()

        // Act
        let unreadItem = try Self.entry(.showUnread, in: open)
        let joinsItem = try Self.entry(.toggleJoinsAndLeaves, in: open)
        open.window.router.perform(.showUnread, sender: unreadItem.item)
        open.window.router.perform(.toggleJoinsAndLeaves, sender: joinsItem.item)
        await open.scene.settle { hidesJoins() }
        let turned = try read()
        let intents = await open.scene.intentReport(of: open.account.key)
        let wire = open.scene.transport.paths(.put, prefix: Self.accountData) + open.scene.transport.paths(.get, prefix: Self.accountData)
        open.window.router.perform(.showUnread, sender: unreadItem.item)
        open.window.router.perform(.toggleJoinsAndLeaves, sender: joinsItem.item)
        await open.scene.settle { !hidesJoins() }
        let back = try read()
        let writes = open.scene.transport.paths(.put, prefix: Self.settingsDocument).count
        await open.close()

        // Assert
        #expect(unreadItem.enabled && joinsItem.enabled)
        #expect(initially.unread == false)
        #expect(initially.hidesJoins == false)
        #expect(initially.unreadMark == .off)
        #expect(initially.joinsMark == .on)
        #expect(turned.unread)
        #expect(turned.hidesJoins, "intents: \(intents); account data on the wire: \(wire)")
        #expect(turned.unreadMark == .on)
        #expect(turned.joinsMark == .off)
        #expect(back.unread == false)
        #expect(back.hidesJoins == false)
        #expect(back.unreadMark == .off)
        #expect(back.joinsMark == .on)
        #expect(writes == 1, "the first edit's write is held, the second waits behind it on the document's lane")
    }

    /// Every account-data path of the account.
    nonisolated static let accountData = "/_matrix/client/v3/user/@me:fabric.test/"

    /// The path of Settings' activity line document.
    nonisolated static let settingsDocument = accountData + "account_data/app.fabric.activity_lines"

    /// Copy Link to Conversation puts the conversation's `matrix.to` link on the window's pasteboard: by its canonical
    /// alias when it has one, else by its ID with the servers that route to it.
    @Test func copyLinkToConversationCopiesTheAliasLinkOrTheIdWithItsServers() async throws {
        // Arrange
        let alias = SceneState(type: "m.room.canonical_alias", content: ##"{"alias":"#design:fabric.test"}"##)
        let open = try await OpenWindow.launch(rooms: 2, state: [0: [alias]])
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("fabric-test-\(UUID().uuidString)"))
        open.window.pane.pasteboard = pasteboard
        try await open.show(open.rooms[0])
        let item = try Self.entry(.copyConversationLink, in: open)

        // Act
        open.window.router.perform(.copyConversationLink, sender: item.item)
        await open.scene.settle { pasteboard.string(forType: .string) != nil }
        let byAlias = pasteboard.string(forType: .string)
        pasteboard.clearContents()
        try await open.show(open.rooms[1])
        open.window.router.perform(.copyConversationLink, sender: try Self.entry(.copyConversationLink, in: open).item)
        await open.scene.settle { pasteboard.string(forType: .string) != nil }
        let byId = pasteboard.string(forType: .string)
        let copied = open.window.statistics.conversationLinksCopied
        pasteboard.releaseGlobally()
        await open.close()

        // Assert
        #expect(item.enabled)
        #expect(byAlias == "https://matrix.to/#/%23design:fabric.test")
        #expect(byId == "https://matrix.to/#/!room1:fabric.test?via=fabric.test")
        #expect(copied == 2)
    }

    /// With two favourites, a conversation and a Low Priority one listed (its section collapsed, as it starts), Go to
    /// Pinned 2 opens the second favourite the list draws and Go to Pinned 1 the first, each selected in Favourites; the
    /// third item is not shown, the section holding two (3.29.3); First Unpinned opens the first conversation after the
    /// favourites, selected in its own section.
    @Test func goToPinnedAndFirstUnpinnedOpenTheirRows() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 4) { scene, account in
            try await scene.tag(try RoomId("!room1:fabric.test"), ["m.favourite"], in: account.key)
            try await scene.tag(try RoomId("!room2:fabric.test"), ["m.favourite"], in: account.key)
            try await scene.tag(try RoomId("!room3:fabric.test"), ["m.lowpriority"], in: account.key)
        }
        let list = open.session.list
        let favourites = {
            list.rows.compactMap { row -> RoomId? in
                if case .room(let item, .favourites) = row { item.id } else { nil }
            }
        }
        await open.scene.settle { favourites().count == 2 && list.rows.contains { $0.id == .header(.lowPriority) } }
        let drawn = favourites()
        let pinned = try Self.entries(.goToPinned, in: open)
        let second = try #require(pinned.first { $0.item.tag == 2 })
        let first = try #require(pinned.first { $0.item.tag == 1 })
        let unpinned = try Self.entry(.goToFirstUnpinned, in: open)

        // Act
        open.window.router.perform(.goToPinned, sender: second.item)
        let afterSecond = (shown: open.session.shownRoom, selected: list.selectedRoom, section: list.selectedSection)
        open.window.router.perform(.goToPinned, sender: first.item)
        let afterFirst = (shown: open.session.shownRoom, selected: list.selectedRoom, section: list.selectedSection)
        open.window.router.perform(.goToFirstUnpinned, sender: unpinned.item)
        let afterUnpinned = (shown: open.session.shownRoom, selected: list.selectedRoom, section: list.selectedSection)
        await open.close()

        // Assert
        #expect(Set(drawn) == [open.rooms[1], open.rooms[2]])
        #expect(second.enabled && first.enabled && unpinned.enabled)
        #expect(!pinned.contains { $0.item.tag == 3 })
        #expect(pinned.count == 2)
        #expect(afterSecond.shown == drawn[1] && afterSecond.selected == drawn[1] && afterSecond.section == .favourites)
        #expect(afterFirst.shown == drawn[0] && afterFirst.selected == drawn[0] && afterFirst.section == .favourites)
        #expect(afterUnpinned.shown == open.rooms[0] && afterUnpinned.selected == open.rooms[0] && afterUnpinned.section == .rooms)
    }

    /// Edit Last Message opens edit in place on the account's last own message, with focus in its editor.
    @Test func editLastMessageEditsTheOwnMessageInPlace() async throws {
        // Arrange
        let own = try EventId("$own:fabric.test")
        let bench = try await WindowBench.launch(
            rooms: 1, messages: 1, extra: [TimelineActionsTests.own(own.rawValue, body: "see you at nine", at: 1_700_000_200_000)])
        try await bench.open.showRoomWithRows(bench.open.rooms[0])
        let pane = bench.window.pane
        let item = try Self.entry(.editLastMessage, in: bench.open)
        let editingBefore = pane.inlineEditor?.message.event

        // Act
        let delivery = bench.window.router.perform(.editLastMessage, sender: item.item)
        let editing = pane.inlineEditor?.message.event
        let focused = pane.inlineEditor.map { bench.window.window?.firstResponder === $0.composer.textView } ?? false
        await bench.close()

        // Assert
        #expect(item.enabled)
        #expect(delivery == .delivered)
        #expect(editingBefore == nil)
        #expect(editing == own)
        #expect(focused)
    }

    /// In a one-to-one conversation with Alice, Verify Alice… records one request to verify her, and nothing else.
    @Test func verifyAsksToVerifyTheOneToOnePerson() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let bench = try await WindowBench.launch(rooms: 1) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"\#(AppScene.alice.rawValue)":["\#(room.rawValue)"]}"#, in: account.key)
            try await scene.name(AppScene.alice, "Alice", in: room, of: account.key)
        }
        let open = bench.open
        try await open.show(room)
        await open.scene.settle { open.window.verifiablePerson != nil }
        let item = try Self.entry(.verifyPerson, in: open)
        let before = try await bench.commandKinds()

        // Act
        open.window.router.perform(.verifyPerson, sender: item.item)
        await open.scene.settle(untilAsync: { ((try? await bench.commands(of: VerificationCommand.self)) ?? []).isEmpty == false })
        let requests = try await bench.commands(of: VerificationCommand.self)
        let kinds = try await bench.commandKinds()
        await bench.close()

        // Assert
        #expect(item.item.title == L10n.menuVerifyPerson(name: UserText("Alice")))
        #expect(item.hidden == false && item.enabled)
        #expect(requests == [.start(.userInChat(AppScene.alice, room))])
        #expect(kinds == before + [VerificationCommand.kind.rawValue])
    }

    /// A read conversation the list's scope does not list (the list filtered to a space without it) still reads Mark as
    /// Unread, on the store's read state rather than the list's rows, and records one `m.marked_unread` flag set on it;
    /// an unread one there reads Mark as Read (3.29.3).
    @Test func markAsReadOrUnreadFollowsTheStoreWhereTheListDoesNotShowTheConversation() async throws {
        // Arrange
        let unread = SceneMessage.text("$unread:fabric.test", in: try RoomId("!room1:fabric.test"), body: "news", at: 1_700_000_100_000)
        let bench = try await WindowBench.launch(rooms: 3, space: "Work", spaceChildren: [2], extra: [unread])
        let open = bench.open
        open.window.perform(.space(.one))
        await open.scene.settle { open.session.list.displayed.map(\.id) == [open.rooms[2]] }
        try await open.show(open.rooms[0])
        await open.scene.settle { open.window.shownReadState != .unknown }
        let listed = open.session.list.displayed.map(\.id)
        let readTitle = try Self.entry(.toggleRead, in: open).item.title
        let before = try await bench.commandKinds()

        // Act
        let item = try Self.entry(.toggleRead, in: open)
        open.window.router.perform(.toggleRead, sender: item.item)
        _ = await open.scene.rest()
        let flags = try await bench.commands(of: SetMarkedUnreadCommand.self)
        let afterFirst = try await bench.commandKinds()
        try await open.show(open.rooms[1])
        await open.scene.settle { open.window.shownReadState == .unread }
        let unreadTitle = try Self.entry(.toggleRead, in: open).item.title
        await bench.close()

        // Assert
        #expect(!listed.contains(open.rooms[0]))
        #expect(readTitle == L10n.menuMarkAsUnread())
        #expect(afterFirst == before + [SetMarkedUnreadCommand.kind.rawValue])
        #expect(flags == [SetMarkedUnreadCommand(room: open.rooms[0], flag: .yes)])
        #expect(unreadTitle == L10n.menuMarkAsRead())
    }

    /// In a one-to-one conversation with Alice once the user verified her (her master key pinned and verified), Verify
    /// Alice… is offered neither in the Conversation menu nor in the header's ⋯ menu that borrows it ([S14], 3.13).
    @Test func verifyIsNotOfferedForAVerifiedPerson() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let master = try HeldMessageCompositionTests.masterKey(of: AppScene.alice)
        let bench = try await WindowBench.launch(rooms: 1) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"\#(AppScene.alice.rawValue)":["\#(room.rawValue)"]}"#, in: account.key)
            try await scene.name(AppScene.alice, "Alice", in: room, of: account.key)
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                let nid = try txn.intern(AppScene.alice)
                try CrossSigningKeys.store(ListedCrossSigningKeys(master: master, selfSigning: nil, userSigning: nil), of: AppScene.alice, nid: nid, in: &txn)
                _ = try IdentityPins.observe(AppScene.alice, nid: nid, in: &txn)
                if case .found(let pin) = try IdentityPins.pin(of: nid, in: txn) {
                    _ = try IdentityPins.adoptVerified(AppScene.alice, master: pin.masterKey, in: &txn)
                }
            }
        }
        let open = bench.open

        // Act
        try await open.show(room)
        await open.scene.settle { open.window.shownFacts?.room == room && open.window.shownFacts?.peerIdentity != nil }
        let identity = open.window.shownFacts?.peerIdentity
        let person = open.window.verifiablePerson
        let shown = try Self.entries(.verifyPerson, in: open)
        let header = open.window.headerMenu()?.items.filter { $0.action == FabricMenuAction.verifyPerson.selector && !$0.isHidden } ?? []
        let enabled = open.window.canPerform(.verifyPerson)
        await bench.close()

        // Assert
        #expect(identity == .verified)
        #expect(person == nil)
        #expect(shown.isEmpty)
        #expect(header.isEmpty)
        #expect(enabled == false)
    }

    /// The shown item of `action` in the window's menu bar, updated as AppKit updates it from the window's first
    /// responder: its title, its checkmark and whether the router enables it.
    static func entry(_ action: FabricMenuAction, in open: OpenWindow) throws -> MenuSweep.Entry {
        try #require(try entries(action, in: open).first)
    }

    /// Every shown item of `action` in the window's menu bar, updated as `entry(_:in:)` updates them.
    static func entries(_ action: FabricMenuAction, in open: OpenWindow) throws -> [MenuSweep.Entry] {
        let window = try #require(open.window.window)
        return MenuSweep(window: open.window).entries(from: window.firstResponder).filter { $0.action == action && !$0.hidden }
    }
}
