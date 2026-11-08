import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricNotify
import FabricPresentation
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The details' form and gates in the production window (DESIGN.md 3.13): a conversation's form follows the server's
/// member count while its member list is lazily loaded, the profile panel's call split button is the header's in the
/// header's state, and Send Read Receipts and the typing notifications it covers read the same choice.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DetailsFormAndGatesCompositionTests {
    /// Carol, who spoke in the group.
    nonisolated static let carol = try! UserId("@carol:fabric.test")
    /// Dave, whose member event the store never received.
    nonisolated static let dave = try! UserId("@dave:fabric.test")
    /// A direct group of the user, Carol and Dave.
    nonisolated static let trio = try! RoomId("!trio:fabric.test")
    /// The one-to-one conversation with Dave.
    nonisolated static let daveDirect = try! RoomId("!dave-direct:fabric.test")

    /// A lazily loaded sync: the group, of which the store holds the user's and Carol's member events while the server
    /// counts three joined; the one-to-one conversation with Dave, of which it holds only the user's while the server
    /// counts two and names Dave its hero. Both are direct chats in `m.direct`.
    nonisolated static func partialMembersSync() -> String {
        let me = AppScene.me.rawValue
        let event = { (id: String, type: String, key: String, sender: String, content: String) in
            #"{"event_id":"$\#(id):fabric.test","type":"\#(type)","state_key":"\#(key)","sender":"\#(sender)","origin_server_ts":1700000500000,"content":\#(content)}"#
        }
        let create = #"{"creator":"\#(me)","room_version":"10"}"#
        let join = #"{"membership":"join"}"#
        let trioState = [
            event("trio-create", "m.room.create", "", me, create), event("trio-me", "m.room.member", me, me, join),
            event("trio-carol", "m.room.member", carol.rawValue, carol.rawValue, join),
        ].joined(separator: ",")
        let daveState = [event("dd-create", "m.room.create", "", me, create), event("dd-me", "m.room.member", me, me, join)].joined(separator: ",")
        let directs = #"{"type":"m.direct","content":{"\#(carol.rawValue)":["\#(trio.rawValue)"],"\#(dave.rawValue)":["\#(daveDirect.rawValue)"]}}"#
        let trioRoom =
            #""\#(trio.rawValue)":{"summary":{"m.joined_member_count":3,"m.heroes":["\#(carol.rawValue)","\#(dave.rawValue)"]},"state":{"events":[\#(trioState)]},"timeline":{"events":[],"limited":false}}"#
        let daveRoom =
            #""\#(daveDirect.rawValue)":{"summary":{"m.joined_member_count":2,"m.heroes":["\#(dave.rawValue)"]},"state":{"events":[\#(daveState)]},"timeline":{"events":[],"limited":false}}"#
        return #"{"next_batch":"s1","account_data":{"events":[\#(directs)]},"rooms":{"join":{\#(trioRoom),\#(daveRoom)}}}"#
    }

    /// With the member list partly loaded, the direct group whose store holds one other member opens the details sheet,
    /// since the server counts three joined; the one-to-one conversation whose store holds no member event of Dave's
    /// opens Dave's profile panel, since the server counts two and names Dave.
    @Test func detailsFormFollowsTheServersCountWhileMembersArePartial() async throws {
        // Arrange
        let members = [AppScene.me, Self.carol, Self.dave].enumerated().map { index, user in
            #"{"event_id":"$trio-all-\#(index):fabric.test","room_id":"\#(Self.trio.rawValue)","type":"m.room.member","state_key":"\#(user.rawValue)","sender":"\#(user.rawValue)","origin_server_ts":1700000500000,"content":{"membership":"join"}}"#
        }
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, RoomLinksCompositionTests.syncPath, status: 200, body: Self.partialMembersSync())
            scene.transport.answer(
                .get, "/_matrix/client/v3/rooms/\(Self.trio.rawValue)/members", status: 200, body: #"{"chunk":[\#(members.joined(separator: ","))]}"#)
        }
        await open.scene.settle {
            let items = open.session.listModel.content.items
            return [Self.trio, Self.daveDirect].allSatisfy { room in items.contains { $0.id == room && $0.directness == .direct } }
        }
        let window = open.window

        // Act
        try await open.show(Self.trio)
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let group = (form: window.details.form, inspector: window.inspector.content)
        window.perform(.toggleInspector)
        try await open.show(Self.daveDirect)
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let direct = (form: window.details.form, inspector: window.inspector.content)
        await open.close()

        // Assert
        #expect(group.form == .sheet)
        #expect(group.inspector != .profile(Self.carol))
        #expect(direct.form == .panel)
        #expect(direct.inspector == .profile(Self.dave))
    }

    /// The profile panel's call split button is the header's: ready while a call can be placed, its chevron's menu the
    /// header's call menu; once a power change refuses the user the call invite, the header's call button goes and the
    /// panel's goes with it.
    @Test func profileCallFollowsTheHeadersCallState() async throws {
        // Arrange
        let direct = DetailsActionsCompositionTests.direct
        let me = AppScene.me.rawValue
        let power =
            #"{"event_id":"$dn-power:fabric.test","type":"m.room.power_levels","state_key":"","sender":"\#(me)","origin_server_ts":1700000600000,"content":{"users":{"\#(me)":0,"\#(Self.carol.rawValue)":100},"users_default":0,"events":{"m.call.invite":100},"events_default":0,"state_default":50}}"#
        let echo = #"{"next_batch":"s2","rooms":{"join":{"\#(direct.rawValue)":{"timeline":{"events":[\#(power)],"limited":false}}}}}"#
        let open = try await DetailsActionsCompositionTests.launchWithDirectChat()
        let window = open.window
        try await open.show(direct)
        await open.scene.settle { window.menuRules.callItem == .menu(.enabled) }
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let panel = try #require(window.details.panel)
        let before = panel.content.call
        let split = panel.body.callSplit
        let panelMenu = panel.body.callMenu?()?.items.map(\.title)
        let headerMenu = window.callMenu().items.map(\.title)

        // Act
        open.scene.transport.answer(.get, RoomLinksCompositionTests.syncPath, status: 200, body: echo)
        await open.scene.settle { window.menuRules.callItem == .hidden }
        await open.scene.settle { panel.content.call == .hidden }
        let after = (buttons: panel.content.buttons, split: panel.body.callSplit)
        await open.close()

        // Assert
        #expect(before == .menu(.enabled))
        #expect(split?.chevron.isHidden == false)
        #expect(panelMenu == headerMenu)
        #expect(after.buttons == [.overflow])
        #expect(after.split == nil)
    }

    /// The profile panel's call segment does what the header's does: it places a voice call to Carol, whose invite is
    /// sent; the call that starts gives the header its in-call state, and the panel's split button takes the same.
    @Test func profileCallPlacesTheCallAndTakesTheInCallState() async throws {
        // Arrange
        let direct = DetailsActionsCompositionTests.direct
        let open = try await DetailsActionsCompositionTests.launchWithDirectChat()
        let window = open.window
        let session = open.session
        try await open.show(direct)
        await open.scene.settle { session.callPeer == .known(direct, .user(Self.carol)) && window.menuRules.callItem == .menu(.enabled) }
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let panel = try #require(window.details.panel)
        let split = try #require(panel.body.callSplit)

        // Act
        split.call.performClick(nil)
        try await open.scene.waitForIntent("sync.sendRoomEvent", of: open.account.key, feed: session.surface.feed)
        await open.scene.settle { session.calls.live[direct] != nil }
        await open.scene.settle { panel.content.call == window.menuRules.callItem }
        let header = window.menuRules.callItem
        let shown = panel.content.call
        let chevronHidden = panel.body.callSplit?.chevron.isHidden
        await open.close()

        // Assert
        #expect(header != .menu(.enabled))
        #expect(header != .hidden)
        #expect(shown == header)
        #expect(chevronHidden == true)
    }

    /// The profile panel takes the thread card's slot (3.13.3): opened on its own in a window narrower than 1100 pt it
    /// collapses the list pane, which its close brings back; opened over an open thread it fills the right card and its
    /// header slot, the thread card lets go of the thread and the list pane stays collapsed; the draft typed in the
    /// thread's message box is kept, so the thread opened again shows it; opening the thread closes the panel; and the
    /// panel closes when another conversation is selected.
    @Test func profilePanelTakesTheThreadSlot() async throws {
        // Arrange
        let threads = ThreadCardCompositionTests.self
        let room = try RoomId("!room0:fabric.test")
        let thread = [SceneMessage.text(threads.root.rawValue, in: room, body: "where should we meet?", at: 1_700_000_100_000)] + [
            SceneMessage(
                room: room, id: threads.reply.rawValue, type: "m.room.message",
                content: #"{"msgtype":"m.text","body":"reply 0","m.relates_to":{"rel_type":"m.thread","event_id":"\#(threads.root.rawValue)","is_falling_back":true,"m.in_reply_to":{"event_id":"\#(threads.root.rawValue)"}}}"#,
                timestamp: 1_700_000_200_000)
        ]
        let open = try await OpenWindow.launch(rooms: 2, extra: thread) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["!room0:fabric.test"]}"#, in: account.key)
            let batch = ThreadLiveBatch(room: room, nextBatch: try SyncToken("s1"), liveGapSequence: 0)
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ThreadOrder.appendLive([ThreadLiveReply(event: threads.reply, root: threads.root)], batch: batch, in: &txn)
            }
        }
        let window = open.window
        let shown = try #require(window.window)
        shown.setFrame(NSRect(x: 0, y: 0, width: 1_000, height: 800), display: false)
        shown.layoutIfNeeded()
        try await open.showRoomWithRows(room)
        let listBefore = window.split.listCollapse
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let alone = (form: window.details.form, thread: threads.cardIsOpen(open), list: window.split.listCollapse)
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let listAfterClose = window.split.listCollapse
        try await threads.openFromRepliesBar(open)
        let threadOpen = threads.cardIsOpen(open)
        let draft = "Meet at the station"
        try #require(window.threadCard.composer).textView.insertText(draft, replacementRange: NSRange(location: NSNotFound, length: 0))

        // Act
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let panel = (
            form: window.details.form, inspector: window.inspector.content,
            slot: window.sideCard.slots.controller(in: .header) === window.details.panel?.headerController, threadLetGo: window.threadCard.composer == nil,
            list: window.split.listCollapse
        )
        window.perform(.toggleInspector)
        await open.commandsSettled()
        try await threads.openFromRepliesBar(open)
        await open.scene.settle { window.threadCard.composer?.textView.string == draft }
        let reopened = (form: window.details.form, card: threads.cardIsOpen(open), draft: window.threadCard.composer?.textView.string)
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let panelAgain = window.details.form
        await open.openRoom(open.rooms[1])
        let afterSelection = (form: window.details.form, inspector: window.inspector.content)
        await open.close()

        // Assert
        #expect(listBefore == .shown)
        #expect(alone.form == .panel)
        #expect(!alone.thread)
        #expect(alone.list == .automatic)
        #expect(listAfterClose == .shown)
        #expect(threadOpen)
        #expect(panel.form == .panel)
        #expect(panel.inspector == .profile(AppScene.alice))
        #expect(panel.slot)
        #expect(panel.threadLetGo)
        #expect(panel.list == .automatic)
        #expect(reopened.form == DetailsForm.none)
        #expect(reopened.card)
        #expect(reopened.draft == draft)
        #expect(panelAgain == .panel)
        #expect(afterSelection.form == DetailsForm.none)
        #expect(afterSelection.inspector != .profile(AppScene.alice))
    }

    /// Switching to another account that shows a conversation of the same ID (both accounts in one room) closes the
    /// first account's profile panel: the right card and its header slot let go of it, and in the other account the
    /// header's title opens that account's details with one click.
    @Test func switchingAccountsClosesTheProfilePanelOfTheSameRoom() async throws {
        // Arrange
        let shared = try RoomId("!room0:fabric.test")
        let open = try await OpenWindow.launch(rooms: 2) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["!room0:fabric.test"]}"#, in: account.key)
            let second = try await scene.signInSecondAccount()
            try await scene.join([SceneRoom(room: shared, name: "Room 0")], in: second.key)
        }
        let window = open.window
        let second = AppScene.secondAccount
        try await WindowAccountSwitchTests.choose(second, in: open)
        try await open.showHeader(of: shared)
        try await WindowAccountSwitchTests.choose(open.account.key, in: open)
        try await open.showHeader(of: shared)
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let panelOpened = window.details.form

        // Act
        try await WindowAccountSwitchTests.choose(second, in: open)
        await open.scene.settle { open.session.shownRoom == shared && window.headerFacts != nil && window.conversation != .none }
        let afterSwitch = (form: window.details.form, slot: window.sideCard.slots.controller(in: .header) == nil, inspector: window.inspector.content)
        window.header.onDetails()
        await open.commandsSettled()
        let oneClick = window.details.form
        await open.close()

        // Assert
        #expect(panelOpened == .panel)
        #expect(afterSwitch.form == DetailsForm.none)
        #expect(afterSwitch.slot)
        #expect(afterSwitch.inspector != .profile(AppScene.alice))
        #expect(oneClick == .sheet)
    }

    /// Where the account sends private receipts, a conversation never switched sends no typing notification and its
    /// Send Read Receipts reads off; while the account sends public ones, it sends them; turning the switch on sends
    /// them whatever the account chose.
    @Test func typingFollowsTheAccountsReceiptChoiceWhereNeverSwitched() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2)
        await open.waitUntilOwned()
        let session = open.session
        let window = open.window
        let room = open.rooms[0]
        await open.scene.settle { session.receiptChoice.sendsPublic == true }
        let typingWhilePublic = session.composing.sendsTyping(room)

        // Act
        try await session.surface.owner.write { txn throws(StoreFailure) in try LedgerPreferences.setReceiptVisibility(.privateReceipt, in: &txn) }
        await open.scene.settle { session.receiptChoice.sendsPublic == false }
        let typingWhilePrivate = session.composing.sendsTyping(room)
        try await open.show(room)
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let sheet = try #require(window.details.sheet)
        let switchWhilePrivate = DetailsActionsCompositionTests.switches(in: sheet.content.about).first
        sheet.handle(.toggle(.readReceipts, true))
        let typingSwitchedOn = session.composing.sendsTyping(room)
        let otherRoom = session.composing.sendsTyping(open.rooms[1])
        await open.close()

        // Assert
        #expect(typingWhilePublic)
        #expect(!typingWhilePrivate)
        #expect(switchWhilePrivate == false)
        #expect(typingSwitchedOn)
        #expect(!otherRoom)
    }
}
