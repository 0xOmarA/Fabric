import AppKit
import FabricAPI
import FabricAccount
@testable import FabricAppRole
import FabricCore
import FabricPlatform
import FabricJSON
import FabricPresentation
import FabricRuntime
import FabricSearch
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricTextLayout
import FabricUI
import FabricWork
import Foundation
import FabricTestTime
import Testing

/// The main window's menu commands composed over the production composition (ES 1.8.8): each command is enabled when it
/// can act on what the window shows and carries out its effect through the shown account, whose commands reach the store
/// as intents the owner imported (read back from the store, never from a mock).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct WindowCommandsTests {
    /// Go › Back and Forward retrace the rooms the window showed, in order, and are disabled at the ends of the history.
    @Test func backAndForwardRetraceTheRoomsTheWindowShowed() async throws {
        let open = try await OpenWindow.launch(rooms: 3)
        open.session.open(open.rooms[0], origin: .keyboard)
        open.session.open(open.rooms[1], origin: .keyboard)
        open.session.open(open.rooms[2], origin: .keyboard)
        let forwardAtEnd = open.window.canPerform(.forward)

        open.window.perform(.back)
        let afterOneBack = open.session.shownRoom
        open.window.perform(.back)
        let afterTwoBacks = open.session.shownRoom
        let backAtStart = open.window.canPerform(.back)
        open.window.perform(.forward)
        let afterForward = open.session.shownRoom
        await open.close()

        #expect(forwardAtEnd == false)
        #expect(afterOneBack == open.rooms[1])
        #expect(afterTwoBacks == open.rooms[0])
        #expect(backAtStart == false)
        #expect(afterForward == open.rooms[1])
    }

    /// Go › Next Room and Previous Room move through the list as drawn, from no room starting at the top, and stop at the
    /// last room instead of wrapping.
    @Test func nextAndPreviousRoomFollowTheListWithoutWrapping() async throws {
        let open = try await OpenWindow.launch(rooms: 3)
        await open.commandsSettled()
        open.session.showNoRoom()
        let listed = open.session.list.displayed.map(\.id)

        open.window.perform(.nextRoom)
        let first = open.session.shownRoom
        open.window.perform(.nextRoom)
        open.window.perform(.nextRoom)
        let last = open.session.shownRoom
        let nextAtEnd = open.window.canPerform(.nextRoom)
        open.window.perform(.previousRoom)
        let previous = open.session.shownRoom
        await open.close()

        #expect(first == listed.first)
        #expect(last == listed.last)
        #expect(nextAtEnd == false)
        #expect(previous == listed[1])
    }

    /// Go › Next Room steps through the rows the list draws, not the stored order: it never lands on the joined space
    /// the Home list leaves out, and once the Rooms section is collapsed around the shown room no other room lies above.
    @Test func nextRoomFollowsTheDrawnRowsNotTheStoredOrder() async throws {
        let open = try await OpenWindow.launch(rooms: 3, space: "Club", spaceChildren: [0])
        await open.commandsSettled()
        open.session.showNoRoom()
        let space = try RoomId("!space:fabric.test")
        let stored = open.session.list.displayed.map(\.id)
        let drawn = open.session.list.rows.compactMap { $0.item?.id }

        var visited: [RoomId] = []
        while open.window.canPerform(.nextRoom), visited.count < 6 {
            open.window.perform(.nextRoom)
            visited += open.session.shownRoom.map { [$0] } ?? []
        }
        open.session.list.toggle(.rooms)
        let aboveWhileCollapsed = open.window.canPerform(.previousRoom)
        await open.close()

        #expect(stored.contains(space))
        #expect(!drawn.contains(space))
        #expect(visited == drawn)
        #expect(Set(visited) == Set(open.rooms))
        #expect(aboveWhileCollapsed == false)
    }

    /// A room listed in two sections is a row in each, and Go › Next Room selects every drawn row once, each copy at its
    /// place: with Favourites [Room 0, Room 1] and work [Room 0], the step from Room 1 selects work's copy of Room 0, not
    /// the Favourites copy one row up, and goes on to the Rooms section instead of cycling between Room 1 and Room 0.
    /// Previous Room walks the same rows back.
    @Test func nextRoomReachesEachCopyOfARoomListedTwice() async throws {
        let open = try await OpenWindow.launch(rooms: 4) { scene, account in
            try await scene.syncRoomAccountData(
                try RoomId("!room0:fabric.test"), type: "m.tag", content: #"{"tags":{"m.favourite":{"order":0.1},"u.work":{}}}"#, in: account.key)
            try await scene.syncRoomAccountData(try RoomId("!room1:fabric.test"), type: "m.tag", content: #"{"tags":{"m.favourite":{"order":0.2}}}"#, in: account.key)
        }
        await open.commandsSettled()
        open.session.showNoRoom()
        let list = open.session.list
        await open.scene.settle { list.rows.contains { $0.id == .header(.userTag("work")) } && list.rows.filter { $0.item != nil }.count == 5 }
        let drawn: [SidebarRowID?] = list.rows.filter { $0.item != nil }.map(\.id)
        let selected = { list.rows.indices.contains(list.table.selectedRow) ? list.rows[list.table.selectedRow].id : nil }

        var down: [SidebarRowID?] = []
        while open.window.canPerform(.nextRoom), down.count < 8 {
            open.window.perform(.nextRoom)
            down.append(selected())
        }
        var up: [SidebarRowID?] = []
        while open.window.canPerform(.previousRoom), up.count < 8 {
            open.window.perform(.previousRoom)
            up.append(selected())
        }
        let shown = open.session.shownRoom
        await open.close()

        #expect(drawn.count == 5)
        #expect(drawn.prefix(3) == [.room(open.rooms[0], .favourites), .room(open.rooms[1], .favourites), .room(open.rooms[0], .userTag("work"))])
        #expect(down == drawn)
        #expect(up == Array(drawn.reversed().dropFirst()))
        #expect(shown == open.rooms[0])
    }

    /// Go › Next Unread skips the rooms with nothing unread and lands on the one whose badge claims unread messages;
    /// from there no unread room lies further down.
    @Test func nextUnreadSkipsRoomsWithNothingUnread() async throws {
        let open = try await OpenWindow.launch(rooms: 3, messages: 0, unreadIn: [1])
        let unread = open.session.list.displayed.filter { $0.id == open.rooms[1] }.map(\.badge)

        open.window.perform(.nextUnread)
        let landed = open.session.shownRoom
        let furtherDown = open.window.canPerform(.nextUnread)
        await open.close()

        #expect(unread.count == 1)
        #expect(landed == open.rooms[1])
        #expect(furtherDown == false)
    }

    /// Go › Next Unread stops at a room the user marked unread (`m.marked_unread` synced true) though it holds no
    /// message, whose row reads the marked badge, and from there no unread room lies further down.
    @Test func nextUnreadStopsAtAMarkedUnreadRoom() async throws {
        let open = try await Self.launchMarkingSecondRoomUnread()
        let badge = { open.session.list.displayed.first { $0.id == open.rooms[1] }?.badge }
        await open.scene.settle { badge() == .markedUnread }
        let marked = badge()

        open.window.perform(.nextUnread)
        let landed = open.session.shownRoom
        let furtherDown = open.window.canPerform(.nextUnread)
        await open.close()

        #expect(marked == .markedUnread)
        #expect(landed == open.rooms[1])
        #expect(furtherDown == false)
    }

    /// Opening a room the user marked unread resets the flag (`read_markers.md`, DC 11.3; GateSubmission queues the
    /// reset), so its badge then reads nothing. The scene's window stays off screen, so the test reports it key and
    /// visible as AppKit would for the window in front of the user (the receipt gate resets the flag only for a room
    /// opened in front of the user, PN 1.11.3).
    @Test func openingAMarkedUnreadRoomResetsItsBadge() async throws {
        let open = try await Self.launchMarkingSecondRoomUnread()
        let badge = { open.session.list.displayed.first { $0.id == open.rooms[1] }?.badge }
        await open.scene.settle { badge() == .markedUnread }
        open.window.publisher.windowChanged(.keyAndVisible)

        open.session.open(open.rooms[1], origin: .keyboard)
        await open.scene.settle { badge() == RoomBadge.none }
        let afterOpening = badge()
        let markers = try await RoomActionsCompositionTests.markerTargets(open)
        await open.close()

        #expect(afterOpening == RoomBadge.none)
        #expect(markers == ["\(open.rooms[1].rawValue)|markedUnread"])
    }

    /// Launches over three rooms with no message, the second one's `m.marked_unread` synced true.
    static func launchMarkingSecondRoomUnread() async throws -> OpenWindow {
        try await OpenWindow.launch(rooms: 3, messages: 0) { scene, account in
            try await scene.syncRoomAccountData(try RoomId("!room1:fabric.test"), type: "m.marked_unread", content: #"{"unread":true}"#, in: account.key)
        }
    }

    /// View › the first space filters the list to the rooms of the rail's first space; Space 2 is disabled while the rail has one.
    @Test func spaceOneFiltersTheListToTheFirstSpace() async throws {
        let open = try await OpenWindow.launch(rooms: 2, space: "Work", spaceChildren: [0])
        await open.scene.settle { open.session.rail.displayed.count == 1 }
        let secondSlot = open.window.canPerform(.space(.two))

        open.window.perform(.space(.one))
        await open.scene.settle { open.session.list.displayed.map(\.id) == [open.rooms[0]] }
        let filter = open.session.listModel.filter
        await open.close()

        #expect(secondSlot == false)
        #expect(filter == .space(try RoomId("!space:fabric.test")))
        #expect(open.session.list.displayed.map(\.id) == [open.rooms[0]])
    }

    /// A leave the server refuses (`server_notices.md`: 403 `M_CANNOT_LEAVE_SERVER_NOTICE_ROOM`, the member event read
    /// back still `join`) keeps the account joined, the room listed and shown, and a sheet says why; the refused leave no
    /// longer holds the room's lane.
    @Test func refusedLeaveKeepsTheConversationAndExplains() async throws {
        let open = try await OpenWindow.launch(rooms: 2)
        let transport = open.scene.transport
        transport.answer(
            .post, "/_matrix/client/v3/rooms/!room0:fabric.test/leave", status: 403,
            body: #"{"errcode":"M_CANNOT_LEAVE_SERVER_NOTICE_ROOM","error":"You cannot leave this room"}"#)
        transport.answer(.get, "/_matrix/client/v3/rooms/!room0:fabric.test/state/m.room.member/@me:fabric.test", status: 200, body: #"{"membership":"join"}"#)
        open.session.open(open.rooms[0], origin: .keyboard)
        let room = open.rooms[0]

        open.window.perform(.leaveRoom)
        await open.commandsSettled()
        let told = open.scene.prompts.informations
        let shown = open.session.shownRoom
        let listed = open.session.list.displayed.map(\.id)
        let membership = try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) in
            try RoomFacts(account: AppScene.me).ownMembership(of: room, in: snapshot)
        }
        let leaves = transport.count(.post, "/_matrix/client/v3/rooms/!room0:fabric.test/leave")
        let memberships = try await open.scene.intentStates("sync.membership", of: open.account.key)
        await open.close()

        #expect(told == [AppCopy.departureRefused(.serverNoticeRoom, of: .leave)])
        #expect(told == ["You can't leave this room. Your server uses this conversation for notices about your account."])
        #expect(shown == room)
        #expect(listed.contains(room))
        #expect(membership == .known(.joined))
        #expect(leaves == 1)
        #expect(memberships == [])
    }

    /// Declining an invite the server refuses (the server notices room: 403 `M_CANNOT_LEAVE_SERVER_NOTICE_ROOM`, the
    /// member event read back still `invite`) keeps the invite and its bar, and a sheet says why; the refused decline no
    /// longer holds the room's lane. The test waits for the bar's decline to end (`standingActionsSettled()`), however it
    /// ends, so a decline that ends without the sheet fails the test at once.
    @Test func refusedDeclineKeepsTheInviteAndExplains() async throws {
        let invited = try RoomId("!notices:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.invite(to: invited, name: "Server Notices", in: account.key)
        }
        let transport = open.scene.transport
        transport.answer(
            .post, "/_matrix/client/v3/rooms/!notices:fabric.test/leave", status: 403,
            body: #"{"errcode":"M_CANNOT_LEAVE_SERVER_NOTICE_ROOM","error":"You cannot reject this invite"}"#)
        transport.answer(
            .get, "/_matrix/client/v3/rooms/!notices:fabric.test/state/m.room.member/@me:fabric.test", status: 200, body: #"{"membership":"invite"}"#)
        open.session.show(invited, anchor: .liveEnd, thread: .main)
        await open.scene.settle { open.window.pane.standingBar?.shown.buttons.isSuperset(of: [.accept, .decline]) == true }

        open.window.pane.standingBar?.decline(nil)
        await open.scene.settled { await open.session.standingActionsSettled() }
        let told = open.scene.prompts.informations
        let bar = open.window.pane.standingBar?.shown
        let membership = try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) in
            try RoomFacts(account: AppScene.me).ownMembership(of: invited, in: snapshot)
        }
        let memberships = try await open.scene.intentStates("sync.membership", of: open.account.key)
        await open.close()

        #expect(told == ["You can't decline this invitation. Your server uses this conversation for notices about your account."])
        #expect(bar?.buttons == [.accept, .decline, .block])
        #expect(memberships == [])
        guard case .known(.invited) = membership else {
            Issue.record("the account is no longer invited: \(membership)")
            return
        }
    }

    /// Room › Reply starts the composer's reply to the selected message.
    @Test func replyStartsTheComposerReplyToTheSelectedMessage() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 2)
        try await open.showRoomWithRows(open.rooms[0])
        open.selectFirstMessage()

        open.window.perform(.reply)
        let reply = open.window.pane.composer?.replyState
        await open.close()

        #expect(reply == .replyingOrEditing)
    }

    /// Room › Leave asks first. A cancelled question sends nothing and keeps the room shown, with the composition at rest
    /// afterwards, so nothing was still on its way; a confirmed one sends exactly one leave, and once the server took it
    /// the window stops showing the room. The succeeded intent is deleted at once, so the requests the wire saw are what
    /// counts.
    @Test func leaveSendsNothingWhenCancelledAndExactlyOneLeaveWhenConfirmed() async throws {
        let path = "/_matrix/client/v3/rooms/!room0:fabric.test/leave"
        let open = try await OpenWindow.launch(rooms: 2)
        open.scene.transport.answer(.post, path, status: 200, body: "{}")
        open.session.open(open.rooms[0], origin: .keyboard)
        open.scene.prompts.confirmation = .cancelled
        open.window.perform(.leaveRoom)
        let restAfterCancel = await open.scene.rest()
        let shownAfterCancel = open.session.shownRoom
        let leavesAfterCancel = open.scene.transport.count(.post, path)
        let membershipsAfterCancel = try await open.scene.intentStates(MembershipKind.id.rawValue, of: open.account.key)

        open.scene.prompts.confirmation = .confirmed
        open.window.perform(.leaveRoom)
        await open.scene.settle { open.session.shownRoom == nil }
        let restAfterConfirm = await open.scene.rest()
        let leavesAfterConfirm = open.scene.transport.count(.post, path)
        let shownAfterConfirm = open.session.shownRoom
        await open.close()

        #expect(open.scene.prompts.confirmations.map(\.confirmTitle) == [AppCopy.leaveConfirm, AppCopy.leaveConfirm])
        #expect(restAfterCancel == .resting)
        #expect(shownAfterCancel == open.rooms[0])
        #expect(leavesAfterCancel == 0)
        #expect(membershipsAfterCancel == [])
        #expect(restAfterConfirm == .resting)
        #expect(leavesAfterConfirm == 1)
        #expect(shownAfterConfirm == nil)
    }

    /// Conversation › Mark as Read is offered only while a joined conversation is shown, and over an unread one records
    /// exactly one mark of it as read (`sync.markRoomRead`, which the owner imports as the marker it publishes).
    @Test func markAsReadIsOfferedOnlyWithARoomShownAndRecordsOneMarkOfThatRoom() async throws {
        let bench = try await WindowBench.launch(rooms: 2, messages: 1)
        await bench.open.commandsSettled()
        bench.open.session.showNoRoom()
        let enabledWithoutRoom = bench.window.canPerform(.markAsRead)
        try await bench.open.show(bench.open.rooms[0])
        let enabledWithRoom = bench.window.canPerform(.markAsRead)
        let before = try await bench.commandKinds()

        bench.window.perform(.markAsRead)
        let rest = await bench.scene.rest()
        let kinds = try await bench.commandKinds()
        let marks = try await bench.commands(of: MarkRoomReadCommand.self)
        await bench.close()

        #expect(enabledWithoutRoom == false)
        #expect(enabledWithRoom)
        #expect(rest == .resting)
        #expect(kinds == before + [MarkRoomReadCommand.kind.rawValue])
        #expect(marks.map(\.room) == [bench.open.rooms[0]])
    }

    /// A picker can stay open across an edit or withdrawal. Return must not react to different words or a missing row.
    @Test(arguments: [true, false])
    func aChangedMessageInvalidatesItsOpenReactionChoice(removed: Bool) async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let event = SendQueueCompositionTests.received
        let prompts = open.scene.prompts
        prompts.holds = true
        prompts.reaction = .chosen("🥳")
        await open.scene.settled { open.window.perform(.react) }
        let picker = try #require(prompts.held.last)
        let edit = """
            {"event_id":"$changed:fabric.test","type":"m.room.message","sender":"@alice:fabric.test","origin_server_ts":1700000500000,
            "content":{"msgtype":"m.text","body":"* Cancelled","m.new_content":{"msgtype":"m.text","body":"Cancelled"},
            "m.relates_to":{"rel_type":"m.replace","event_id":"\(event.rawValue)"}}}
            """
        PinsTabCompositionTests.sync([removed ? PinsTabCompositionTests.redaction(of: event.rawValue) : edit], in: open)
        await open.scene.settle {
            guard let row = TimelineItem.row(.item(.event(event)), in: open.window.timeline.displayed) else { return removed }
            return TimelineRowHeader.header(of: row.content)?.edit == .edited
        }
        prompts.holds = false
        await open.scene.settled { picker.answer(.confirmed) }
        let outgoing = try await SendQueueCompositionTests.reactions(in: open)
        let requests = open.scene.transport.requests(.put, under: SendQueueCompositionTests.reactionPrefix)
        let notice = open.window.toasts.showing?.toast
        await open.close()

        #expect(outgoing.isEmpty && requests.isEmpty)
        #expect(notice == (removed ? .reactionTargetGone : .reactionTargetChanged))
    }

    /// Conversation › Add Reaction acts on the selected message, or on the last one while none is selected (DESIGN.md
    /// 3.29.4): with no conversation shown it is disabled; with one shown and nothing selected it is enabled and reacts
    /// to the last message; with the first message selected it reacts to that one. Each time the picker offers the
    /// window's recent reactions, the account's stored `m.recent_emoji` then Slack's defaults (C50), and each choice is
    /// recorded as exactly one `m.reaction` annotation with that key.
    @Test func reactActsOnTheSelectedMessageOrTheLastOneAndRecordsOneAnnotationEach() async throws {
        let bench = try await WindowBench.launch(rooms: 1, messages: 2)
        await bench.open.commandsSettled()
        bench.open.session.showNoRoom()
        let enabledWithoutRoom = bench.window.canPerform(.react)
        try await bench.open.showRoomWithRows(bench.open.rooms[0])
        let enabledWithoutSelection = bench.window.canPerform(.react)
        bench.scene.prompts.reaction = .chosen("🎉")
        let before = try await bench.commandKinds()

        let readers = bench.open.session.surface.readers
        let storedBefore = try await readers.read { snapshot throws(StoreFailure) in try RecentEmojiOrder.read(in: snapshot).recent }.value
        bench.window.perform(.react)
        _ = await bench.scene.rest()
        let storedBetween = try await readers.read { snapshot throws(StoreFailure) in try RecentEmojiOrder.read(in: snapshot).recent }.value
        bench.open.selectFirstMessage()
        let enabledWithSelection = bench.window.canPerform(.react)
        bench.window.perform(.react)
        let rest = await bench.scene.rest()
        let kinds = try await bench.commandKinds()
        let sends = try await bench.commands(of: SendRoomEventCommand.self)
        await bench.close()

        #expect(enabledWithoutRoom == false)
        #expect(enabledWithoutSelection)
        #expect(enabledWithSelection)
        #expect(bench.scene.prompts.reactionChoices == [RecentReactions.list(of: storedBefore), RecentReactions.list(of: storedBetween)])
        #expect(bench.scene.prompts.reactionChoices.first.map { Array($0.suffix(RecentReactions.defaults.count)) } == RecentReactions.list(of: []))
        #expect(rest == .resting)
        #expect(kinds == before + [SendRoomEventCommand.kind.rawValue, SendRoomEventCommand.kind.rawValue])
        #expect(sends.map(\.room) == [bench.open.rooms[0], bench.open.rooms[0]])
        #expect(sends.map(\.eventType.rawValue) == ["m.reaction", "m.reaction"])
        let key = JSONValue.string(ReactionKey.outgoing("🎉"))
        #expect(
            sends.map { $0.content["m.relates_to"] } == [
                ["rel_type": "m.annotation", "event_id": "$m0-1:fabric.test", "key": key],
                ["rel_type": "m.annotation", "event_id": "$m0-0:fabric.test", "key": key],
            ])
    }

    /// File › New Room shows the create-room form once; submitting it moves the form to creating and records exactly one
    /// creation of the private, encrypted room named as typed. Nothing imports it here, so the form stays creating.
    @Test func newRoomFormRecordsOnePrivateEncryptedCreationNamedAsTyped() async throws {
        let bench = try await WindowBench.launch(rooms: 1)
        await bench.scene.settled { bench.window.perform(.newRoom) }
        guard case .createRoom(let model) = bench.window.form?.kind else {
            Issue.record("the create-room form is not shown")
            await bench.close()
            return
        }
        let before = try await bench.commandKinds()

        await bench.scene.settled {
            model.create(name: "Plans", topic: "", visibility: .privateRoom, encrypted: true, address: "", invitees: "", isSpace: false)
        }
        let rest = await bench.scene.rest()
        let state = model.state
        let kinds = try await bench.commandKinds()
        let creations = try await bench.commands(of: CreateRoomCommand.self)
        await bench.close()

        #expect(bench.window.statistics.formsPresented == 1)
        #expect(rest == .resting)
        #expect(state == .creating)
        #expect(kinds == before + [CreateRoomCommand.kind.rawValue])
        let creation = try #require(creations.first)
        #expect(creations.count == 1)
        #expect(creation.request.name == "Plans")
        #expect(creation.request.preset == .privateChat)
        #expect(creation.request.initialState?.map(\.type) == ["m.room.encryption"])
    }

    /// A search of the window opens the results card in the split view, before the conversation card, and its query
    /// lists the one local hit, which stays the only one once the composition is at rest.
    @Test func searchOpensTheResultsCardWhoseQueryListsTheOneLocalHit() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let pane = try #require(open.window.search)

        await open.scene.settled { pane.search(for: "message") }
        await open.scene.settle { !pane.page.cards.isEmpty }
        let rest = await open.scene.rest()
        let hits = pane.page.cards.map(\.result.record.event)
        let items = open.window.split.splitViewItems.map(\.viewController)
        await open.close()

        #expect(items.count == 4)
        #expect(items.dropFirst().first === pane.presenter.host)
        #expect(items.dropFirst(2).first === open.window.split.conversationItem.viewController)
        #expect(rest == .resting)
        #expect(hits == [try EventId("$m0-0:fabric.test")])
    }

    /// New Message opened for Alice (a profile's Message) shows her chip in "To:" and, with no chat with her yet, a
    /// composer for one under the pane, having queued nothing.
    @Test func newMessageToAPersonStartsWithTheirChip() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        try #require(open.window.canPerform(.findInConversation))

        open.window.showNewMessage(to: [AppScene.alice], in: open.session)
        await open.scene.settle { open.window.pane.newConversationComposer != nil }
        #expect(!open.window.canPerform(.findInConversation))
        #expect(!open.window.canPerform(.roomInfo))
        let people = open.window.newMessage?.pane.people
        await open.close()

        #expect(people == [AppScene.alice])
    }

    /// File › New Message shows the To pane; Alice's Matrix ID typed there and Return makes her chip, and the card shows
    /// a composer for a chat with her that does not exist yet; the first message typed there and Return queues the
    /// direct chat with that message only after the confirmation is accepted.
    @Test func newMessageQueuesADirectChatWithItsFirstMessage() async throws {
        let open = try await OpenWindow.launch(rooms: 1)
        open.window.perform(.newMessage)
        let pane = try #require(open.window.newMessage?.pane)
        pane.field.text = AppScene.alice.rawValue
        pane.field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: pane.field.input))
        _ = pane.field.control(pane.field.input, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        await open.scene.settle { open.window.pane.newConversationComposer != nil }
        let composer = try #require(open.window.pane.newConversationComposer)
        open.scene.prompts.holds = true

        composer.textView.insertText("Hello Alice", replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let first = try #require(open.scene.prompts.held.last)
        let stillInDraft = composer.textView.string
        let before = try await open.scene.intentKinds(of: open.account.key)
        first.answer(.cancelled)
        let afterCancel = composer.textView.string
        composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let next = try #require(open.scene.prompts.held.last)
        next.answer(.confirmed)
        let kinds = try await open.intentKinds(holding: "sync.openDM", orOnceEnded: { await open.commandsSettled() })
        await open.close()

        #expect(pane.people == [AppScene.alice])
        #expect(first !== next)
        #expect(stillInDraft == "Hello Alice" && afterCancel == stillInDraft)
        #expect(!before.contains("sync.openDM"))
        #expect(kinds.contains("sync.openDM"))
    }

    /// File › Join Room shows the directory, which lists the server's rooms as it opens; joining a room from it queues
    /// the join on the room's lane.
    @Test func joinRoomFormQueuesTheJoin() async throws {
        let open = try await OpenWindow.launch(rooms: 1)
        open.scene.transport.answer(.get, "/_matrix/client/v3/publicRooms", status: 200, body: #"{"chunk":[]}"#)
        open.window.perform(.joinRoom)
        guard let model = open.window.directoryPage?.model else {
            Issue.record("the directory is not shown")
            return
        }
        await open.scene.settle { model.state.query != nil && model.state.activity == .idle }
        let room = RoomPreviewSummary(id: try RoomId("!public:fabric.test"), name: nil, topic: nil, alias: nil, joinedMembers: 3, worldReadable: true, joinRule: nil)

        model.join(room)
        let kinds = try await open.intentKinds(holding: "sync.membership", orOnceEnded: { await model.settled() })
        await open.close()

        #expect(open.window.statistics.formsPresented == 0)
        #expect(kinds.contains("sync.membership"))
    }

    /// The live settings page starts with the stored values and queues a topic edit.
    @Test func roomSettingsReadTheRoomAndQueueAChange() async throws {
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [.roomAdmin]])
        open.scene.transport.answer(.put, pathPrefix: "/_matrix/client/v3/rooms/", status: 200, body: #"{"event_id":"$state:fabric.test"}"#)
        let sheet = try await open.roomDetails(.settings)
        let settings = try #require(sheet.settings as? RoomSettingsTabController)
        let initial = settings.model.state

        settings.model.save(RoomSettings(name: "Room 0", topic: "Plans for the week", joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed))
        let kinds = try await open.intentKinds(holding: "sync.setState", orOnceEnded: { await settings.model.settled() })
        await open.close()

        #expect(initial == .editing(RoomSettings(name: "Room 0", topic: "", joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed)))
        #expect(kinds.contains("sync.setState"))
    }

    @Test func threadsActsOnTheVisibleActivityFeedWithoutExposingTheRoomUnderneath() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let controller = open.window
        controller.perform(.activityInbox)
        await open.scene.settle { controller.showsActivityFeedOnly }
        let enabled = controller.canPerform(.threads)
        let roomAction = controller.canPerform(.leaveRoom)
        controller.perform(.threads)
        let inbox = controller.activityInbox
        let selected = inbox?.selected
        let focus = inbox?.ownsKeyboardFocus
        let remained = controller.showsActivityFeedOnly && controller.threadsTab == nil
        await open.close()

        #expect(enabled && !roomAction)
        #expect(remained && selected == "threads" && focus == true)
    }

    /// The members command fills the inspector with the shown room's members and shows it; Threads leaves it as it is
    /// and chooses the header's Threads tab in the conversation card (DESIGN.md 3.7.3). (⌥⌘I is View › Show Details
    /// since revision 3, DESIGN.md 3.13.1: `DetailsCompositionTests` covers it.)
    @Test func membersDriveTheInspectorAndThreadsTheTab() async throws {
        let open = try await OpenWindow.launch(rooms: 1)
        open.session.open(open.rooms[0], origin: .keyboard)
        await open.scene.settle { open.window.shownFacts?.room == open.rooms[0] }

        open.window.perform(.members)
        let collapsedAfterMembers = open.window.inspectorItem.isCollapsed
        let members = open.window.inspector.shown as? MemberListViewController
        await open.scene.settle { members?.displayed.count == 2 }
        let membersContent = open.window.inspector.content
        open.window.perform(.threads)
        let threadsContent = open.window.inspector.content
        let collapsedAfterThreads = open.window.inspectorItem.isCollapsed
        let tab = open.window.shownTab
        let list = open.window.threadsTab?.model?.room
        await open.close()

        #expect(collapsedAfterMembers == false)
        #expect(membersContent == .members(open.rooms[0]))
        #expect(Set(members?.displayed.map(\.id) ?? []) == [AppScene.me, AppScene.alice])
        #expect(threadsContent == .members(open.rooms[0]))
        #expect(collapsedAfterThreads == false)
        #expect(tab == .threads)
        #expect(list == open.rooms[0])
    }

    /// View › Bigger, Smaller and Actual Size step the timeline's text size, keep it in the window's preferences, and
    /// disable themselves at the limits.
    @Test func textSizeCommandsStepTheSizeAndKeepIt() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let composer = try #require(open.window.pane.composer?.textView)
        open.window.window?.makeFirstResponder(composer)
        let items = try #require(open.window.menuBar.menu(.view)?.items)
        let increase = try #require(items.first { $0.action == FabricMenuAction.makeTextBigger.selector })
        let reset = try #require(items.first { $0.action == FabricMenuAction.makeTextActualSize.selector })
        let actualSizeAtLaunch = open.window.router.validateMenuItem(reset)

        #expect(open.window.router.validateMenuItem(increase))
        #expect(composer.tryToPerform(FabricMenuAction.makeTextBigger.selector, with: increase))
        let bigger = open.scene.preferences.textSize.points
        #expect(composer.tryToPerform(FabricMenuAction.makeTextActualSize.selector, with: reset))
        let actual = open.window.textLayout.style.textSize.points
        for _ in 0..<10 {
            open.window.perform(.smaller)
        }
        let smallest = open.window.textLayout.style.textSize.points
        let smallerAtLimit = open.window.canPerform(.smaller)
        await open.close()

        #expect(actualSizeAtLaunch == false)
        #expect(bigger == 16)
        #expect(actual == 15)
        #expect(smallest == 9)
        #expect(smallerAtLimit == false)
    }

    /// A text size step never clears the mounted transcript or moves the first fully visible message.
    @Test func aTextSizeStepKeepsTheReadingRowVisible() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 60)
        try await open.showRoomWithRows(open.rooms[0])
        let transcript = open.window.timeline
        let table = transcript.table
        let clip = transcript.scrollView.contentView
        open.window.window?.layoutIfNeeded()
        let index = try #require(transcript.displayed.indices.dropFirst(transcript.displayed.count / 3).first { index in
            if case .message = transcript.displayed[index].content { return true }
            return false
        })
        let anchor = transcript.displayed[index]
        clip.scroll(to: CGPoint(x: 0, y: max(table.rect(ofRow: index).minY - 12, 0)))
        transcript.scrollView.reflectScrolledClipView(clip)
        let top = { () -> CGFloat? in
            guard let row = transcript.displayed.firstIndex(where: { $0.id == anchor.id }) else { return nil }
            let visible = clip.documentVisibleRect
            let frame = table.rect(ofRow: row)
            return visible.intersects(frame) ? frame.minY - visible.minY : nil
        }
        let before = try #require(top())

        open.window.perform(.bigger)
        var frames = [top()]
        let rested = await open.scene.settleEnding {
            frames.append(top())
            return false
        }
        let prepared = if let width = transcript.layoutWidth, let key = transcript.model?.key {
            open.window.textLayout.preparedText(of: anchor, in: key, width: width) != nil
        } else { false }
        let points = open.window.textLayout.style.textSize.points
        await open.close()

        #expect(rested == .resting && points == 16 && prepared)
        #expect(frames.allSatisfy { $0.map { abs($0 - before) <= 1 } ?? false }, "The reading offset began at \(before), then read \(frames)")
    }

    /// Go › Jump to First Unread shows the shown room's first event after the read position (no receipt: its first
    /// message).
    @Test func jumpToFirstUnreadShowsTheFirstEventAfterTheReadPosition() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 3)
        open.session.open(open.rooms[0], origin: .keyboard)
        let first = try EventId("$m0-0:fabric.test")

        open.window.perform(.jumpToFirstUnread)
        await open.commandsSettled()
        await open.close()

        #expect(open.scene.milestones.milestones.contains(.navigated(.event(open.account.key, open.rooms[0], first))))
    }

    /// Edit › Search All Rooms focuses the toolbar's field, unscoped, and leaves the inspector alone; a search lists the
    /// local hit.
    @Test func searchAllRoomsFocusesTheFieldAndASearchListsTheLocalHit() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        open.window.perform(.searchAllRooms)
        let focused = open.window.window?.firstResponder === open.window.searchField.field
            || (open.window.window?.firstResponder as? NSTextView)?.delegate === open.window.searchField.field
        let pane = open.window.search

        pane?.search(for: "message")
        await open.scene.settle { pane?.page.cards.isEmpty == false }
        let hits = pane?.page.cards.map(\.result.record.event) ?? []
        await open.close()

        #expect(focused)
        #expect(open.window.inspector.content == .empty)
        #expect(hits == [try EventId("$m0-0:fabric.test")])
    }

    /// Help › Fabric Help docks Slack's Keyboard Shortcuts pane in the right card under its title, its search field
    /// focused, and Help again closes it, as Slack's ⌘/ toggles its pane.
    @Test func helpDocksTheShortcutsPaneAndTogglesIt() async throws {
        let open = try await OpenWindow.launch(rooms: 1)
        try await open.show(open.rooms[0])

        open.window.perform(.help)
        let content = open.window.inspector.content
        let shown = open.window.split.isRightCardShown
        let title = open.window.sideCard.header.title
        let panel = open.window.inspector.shown as? ShortcutPanelController
        panel?.view.layoutSubtreeIfNeeded()
        let focused = panel.map { open.window.window?.firstResponder === $0.field.currentEditor() || open.window.window?.firstResponder === $0.field } ?? false
        open.window.perform(.help)
        let closed = !open.window.split.isRightCardShown
        await open.close()

        #expect(content == .shortcuts && shown && title == "Keyboard Shortcuts")
        #expect(panel != nil && focused)
        #expect(closed && open.window.statistics.helpOpened == 1)
    }

    /// Rebinding Help changes the menu path that opens the real shortcut panel.
    @Test func helpFollowsItsAssignedAndRestoredKeys() async throws {
        let open = try await OpenWindow.launch(rooms: 1)
        let command = WindowShortcuts.fabricHelp
        let bindings = ShortcutBindings.shared
        let saved = bindings.keys(for: command)
        defer { bindings.set(saved, for: command) }
        let defaultKey = try #require(command.defaultKeys.first)
        let changed = MenuKeyEquivalent("h", [.command, .control, .option, .shift])

        let assigned = bindings.set([changed], for: command)
        let stale = try SearchCallShortcutTests.press(defaultKey, in: open.window)
        let before = open.window.statistics.helpOpened
        let rebound = try SearchCallShortcutTests.press(changed, in: open.window)
        let after = open.window.statistics.helpOpened
        let shown = open.window.inspector.content == .shortcuts ? open.window.sideCard.header.title : nil
        open.window.closeRightCard()
        bindings.set([], for: command)
        let cleared = try SearchCallShortcutTests.press(changed, in: open.window)
        let afterClear = open.window.statistics.helpOpened
        bindings.set(command.defaultKeys, for: command)
        let restored = try SearchCallShortcutTests.press(defaultKey, in: open.window)
        let afterReset = open.window.statistics.helpOpened
        await open.close()

        #expect(assigned == .available)
        #expect(!stale && before == 0)
        #expect(rebound && after == 1 && shown == "Keyboard Shortcuts")
        #expect(!cleared && afterClear == 1)
        #expect(restored && afterReset == 2)
    }

    /// View › Show Sidebar ⌃⌘S works with focus in the list. AppKit sends the item's action up the responder chain from
    /// the focused room list, then to the window's delegate, and validates the item by the object that answers it:
    /// that object is the window's menu router, which enables the item, and the item collapses the list pane as the
    /// person's own collapse, then brings it back. The list pane is a plain split item, so nothing in the window
    /// answers the standard `toggleSidebar:` for it, and an item sending that action was drawn disabled.
    @Test func showSidebarTogglesTheListPaneWithFocusInTheList() async throws {
        let open = try await OpenWindow.launch(rooms: 2)
        let window = try #require(open.window.window)
        let split = open.window.split
        let router = open.window.router
        let item = try #require(
            open.window.menuBar.menu(.view)?.items.first { MenuKeyEquivalent(of: $0) == MenuKeyEquivalent("s", [.command, .control]) })
        let action = try #require(item.action)
        let list = open.session.list.table
        window.makeFirstResponder(list)
        let focused = window.firstResponder === list
        let shownBefore = split.listItem.isCollapsed == false

        let enabled = router.validateMenuItem(item)
        let answered = list.tryToPerform(action, with: item)
        let collapsed = (pane: split.listItem.isCollapsed, by: split.listCollapse)
        let enabledWhileCollapsed = router.validateMenuItem(item)
        let answeredAgain = list.tryToPerform(action, with: item)
        let reopened = (pane: split.listItem.isCollapsed, by: split.listCollapse)
        await open.close()

        #expect(item.title == "Show Sidebar")
        #expect(focused)
        #expect(shownBefore)
        #expect(answered)
        #expect(enabled)
        #expect(collapsed.pane)
        #expect(collapsed.by == .byPerson)
        #expect(answeredAgain)
        #expect(enabledWhileCollapsed)
        #expect(reopened.pane == false)
        #expect(reopened.by == .shown)
    }

    /// View › Show Sidebar and Show Details keep one item each and take their titles from the window as the View menu
    /// opens (DESIGN.md 3.29.2): Hide Sidebar while the list pane shows and Show Sidebar once the person collapsed it;
    /// Show Details while nothing is open and Hide Details while the shown room's details sheet is.
    @Test func viewMenuTitlesFollowTheListPaneAndTheDetails() async throws {
        let open = try await OpenWindow.launch(rooms: 1)
        let window = open.window
        let view = try #require(window.menuBar.menu(.view))
        let sidebar = try #require(view.items.first { $0.action == FabricMenuAction.toggleListPane.selector })
        let details = try #require(view.items.first { $0.action == FabricMenuAction.toggleDetails.selector })
        let titles = { () -> [String] in
            view.delegate?.menuNeedsUpdate?(view)
            return [sidebar.title, details.title]
        }
        try await open.show(open.rooms[0])
        await open.scene.settle { window.headerFacts != nil }

        let initial = titles()
        window.perform(.toggleSidebar)
        let collapsed = titles()
        window.perform(.toggleSidebar)
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let form = window.details.form
        let detailsOpen = titles()
        window.perform(.toggleInspector)
        let closed = titles()
        await open.close()

        #expect(initial == [L10n.menuHideSidebar(), L10n.menuShowDetails()])
        #expect(collapsed == [L10n.menuShowSidebar(), L10n.menuShowDetails()])
        #expect(form == .sheet)
        #expect(detailsOpen == [L10n.menuHideSidebar(), L10n.menuHideDetails()])
        #expect(closed == [L10n.menuHideSidebar(), L10n.menuShowDetails()])
    }

    /// Without an account (the sign-in shows) the commands that act on an account are disabled.
    @Test func accountCommandsAreDisabledWithoutAnAccount() async throws {
        let scene = try AppScene()
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()

        let enabled = [MenuCommand.newMessage, .newRoom, .joinRoom, .searchAllRooms, .search, .members, .markAsRead, .back, .togglePin, .toggleLowPriority]
            .filter { composition.window?.canPerform($0) == true }
        let end = await scene.quit(composition, run: run)

        #expect(enabled.isEmpty)
        #expect(end == .quit)
    }

    /// While the sign-in page covers the window (no account on the Mac), View › Show Sidebar reads Show Sidebar and is
    /// disabled (DESIGN.md 3.29.2): the list is hidden with the shell, although its split item is not collapsed, so a
    /// press would only fold away the list the account will show.
    @Test func sidebarItemWaitsUnderTheSignInPage() async throws {
        let scene = try AppScene()
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        let window = try #require(composition.window)
        let view = try #require(window.menuBar.menu(.view))
        let sidebar = try #require(view.items.first { $0.action == FabricMenuAction.toggleListPane.selector })

        view.delegate?.menuNeedsUpdate?(view)
        let covered = (page: window.signInPage != nil, collapsed: window.split.listItem.isCollapsed)
        let title = sidebar.title
        let enabled = window.canPerform(.toggleSidebar)
        let end = await scene.quit(composition, run: run)

        #expect(covered.page && !covered.collapsed)
        #expect(title == L10n.menuShowSidebar())
        #expect(!enabled)
        #expect(end == .quit)
    }
}

/// A launched window over a signed-in account of seeded rooms, with the runtime started.
@MainActor
struct OpenWindow {
    let scene: AppScene
    let composition: AppComposition
    let run: Task<AppRunEnd, Never>
    let account: RegisteredAccount
    /// The rooms, in seeding order.
    let rooms: [RoomId]

    var window: MainWindowController {
        composition.window!
    }

    /// Opens the first room through the window. Use the sheet's own actions to reach its forms.
    func roomDetails(_ tab: DetailsTab = .about) async throws -> DetailsSheetController {
        let room = try #require(rooms.first)
        if session.shownRoom != room { try await show(room) }
        window.openConversationDetails(tab: tab)
        await scene.settle { window.details.room == room && window.details.sheet != nil }
        return try #require(window.details.sheet)
    }

    /// A space opens from its tile even while a different conversation is selected.
    func spaceDetails(_ space: RoomId) async throws -> DetailsSheetController {
        await scene.settle { session.rail.tiles.contains { $0.kind == .space(space) } }
        let menu = try #require(session.rail.tiles.first { $0.kind == .space(space) }?.menu)
        menu.performActionForItem(at: try #require(menu.items.firstIndex { $0.title == L10n.cardSpaceDetails() }))
        await scene.settle { window.details.room == space && window.details.sheet != nil }
        return try #require(window.details.sheet)
    }

    /// Use the displayed rows. Construct each form inside a tracked scene task so its work can be awaited.
    func roomForm(_ command: DetailsCommand) async throws -> PresentedFormKind? {
        let sheet = try await roomDetails(command == .invitePeople ? .members : .about)
        let host = try #require(window.details.sheetWindow)
        host.layoutIfNeeded()
        if command == .invitePeople {
            let row = try #require(sheet.members.rows.firstIndex(of: .addPeople))
            let key = try #require(WindowFocusOrderTests.key(.carriageReturn, in: host))
            sheet.members.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            await scene.settled { sheet.members.table.keyDown(with: key) }
        } else {
            try #require(sheet.aboutCards.flatMap(\.rowViews).contains { $0.rowCommand == command })
            await scene.settled { sheet.handle(command) }
        }
        return window.form?.kind
    }

    var session: AccountSession {
        composition.window!.session!
    }

    /// Launches over `rooms` rooms named "Room n" joined by the account's user and Alice (and Carol in the rooms of
    /// `crowdedIn`), each with `messages` text messages from Alice (at least one in the rooms of `unreadIn`) and the
    /// `extra` events, plus the space `space` of the rooms at `spaceChildren` when named, then lets `prepare` write what else
    /// the store should hold after seeding any supplied server facts, launches and waits until the runtime started. The account is a guest when `access` says so,
    /// its tokens issued through `api`; the process runs on the clocks of `time` (a source the test keeps when it passes
    /// one, else the scene's own; only the test moves either), its sync engines backing off with `syncJitter`.
    /// `attention` can make the input idle source stand in for a person who has stopped typing.
    static func launch(
        rooms count: Int, messages: Int = 0, unreadIn: Set<Int> = [], space: String? = nil, spaceChildren: [Int] = [], crowdedIn: Set<Int> = [],
        extra: [SceneMessage] = [], access: TokenAccess = .member, api: CredentialAPI = .legacy, refresh: RefreshTokenGrant = .notIssued,
        state: [Int: [SceneState]] = [:], serverFacts: ServerFacts? = nil,
        time: ManualTimeSource? = nil, syncJitter: SyncJitter = .none, systemEvents: any SystemEvents = NoSystemEvents(),
        registration: RegistrationSetup = .skipped, location: any LocationSource = FixedLocationSource(.refused(.restricted)),
        search: SearchFileConfiguration? = nil, attention: AttentionReading = .observed,
        prepare: (AppScene, RegisteredAccount) async throws -> Void = { _, _ in }
    ) async throws -> OpenWindow {
        let scene = try AppScene(
            time: time, syncJitter: syncJitter, systemEvents: systemEvents, location: location, registration: registration, attention: attention, search: search)
        let account = try await scene.signIn(access: access, api: api, refresh: refresh)
        let rooms = try (0..<count).map { try RoomId("!room\($0):fabric.test") }
        let carol = try UserId("@carol:fabric.test")
        var joined = rooms.enumerated().map {
            SceneRoom(room: $0.element, name: "Room \($0.offset)", others: crowdedIn.contains($0.offset) ? [carol] : [], state: state[$0.offset] ?? [])
        }
        if let space {
            joined.append(SceneRoom(room: try RoomId("!space:fabric.test"), name: space, children: spaceChildren.map { rooms[$0] }))
        }
        try await scene.join(joined, in: account.key)
        let texts = rooms.enumerated().flatMap { index, room in
            (0..<(unreadIn.contains(index) ? max(messages, 1) : messages)).map { message in
                SceneMessage.text("$m\(index)-\(message):fabric.test", in: room, body: "message \(message)", at: 1_700_000_100_000 + Int64(message) * 1_000)
            }
        }
        if !texts.isEmpty || !extra.isEmpty {
            try await scene.sync(texts + extra, in: account.key)
        }
        if let serverFacts {
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ServerFactsRecord.record(serverFacts, in: &txn)
            }
        }
        try await prepare(scene, account)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        guard composition.window?.session != nil else {
            throw AppSceneError.noSession
        }
        return OpenWindow(scene: scene, composition: composition, run: run, account: account, rooms: rooms)
    }

    /// Returns once this process owns the account (the launch only waits for the runtime to start), so owner work the
    /// test drives (history, the thread list) is work this process does rather than a `notOwned` answer that depends on
    /// how fast the lease is acquired. The wait settles the scene, so ownership that never comes fails at rest.
    func waitUntilOwned(sourceLocation: SourceLocation = #_sourceLocation) async {
        guard let coordinator = composition.process?.runtime.coordinator else {
            Issue.record("the composition has no process", sourceLocation: sourceLocation)
            return
        }
        let account = account.key
        await scene.settle(untilAsync: { await coordinator.runtime(of: account) != nil }, sourceLocation: sourceLocation)
    }

    /// Returns once every task the window's commands started has returned (`ModelTasks.settled()`, the ones they start
    /// meanwhile included): the commands' outcomes, whichever they were, so a test reads what the window did once
    /// instead of waiting for the one effect it expects. Only for a test whose commands all end without a further
    /// stimulus; one that follows a request the scene never answers never settles.
    func commandsSettled() async {
        await scene.settled { await self.window.tasks.settled() }
    }

    /// Returns once the window's command work ended: every task its commands started (`commandsSettled()`) and every
    /// moderation the composer handed it (`moderations`, which runs them in the order they were typed). Only for a
    /// race with the commit that answers (`recorded(_:until:orOnceEnded:)`): a command that follows a request the scene
    /// never answers never ends.
    func commandWorkEnded() async {
        await commandsSettled()
        await scene.settle { window.moderations.isIdle }
    }

    /// Shows `room` and runs frames until its timeline shows rows. The room opens inside a scene operation: its
    /// composer's task root keeps the activity of the task that built it (`ModelTasks`), so a send the test starts from
    /// that composer runs as tracked work of the scene, and the scene rests only once the send has ended.
    func showRoomWithRows(_ room: RoomId) async throws {
        await openRoom(room)
        await scene.settle {
            window.timeline.model?.room == room && !window.timeline.displayed.isEmpty && Self.powerRulesRead(window.timeline.shownRoomCapabilities)
                && !window.paneCurtainShows
        }
        #expect(
            window.timeline.model?.room == room && !window.timeline.displayed.isEmpty,
            "the transcript shows \(String(describing: window.timeline.model?.room)) with \(window.timeline.displayed.count) rows, the session \(String(describing: session.shownRoom))")
    }

    /// Opens `room` as the keyboard does, inside a scene operation, so its composer's sends are tracked work of the scene
    /// and a test can await them inside the scene (`settled(_:)`), where a send that never ends fails at rest.
    func openRoom(_ room: RoomId) async {
        let session = session
        await scene.settled { session.open(room, origin: .keyboard) }
    }

    /// Whether the rows were configured with the room's power rules read (DC 9.7), which the actions they decide wait
    /// for; every scene room has complete state, so its rules are always known once read.
    private static func powerRulesRead(_ room: RowRoomCapabilities) -> Bool {
        guard case .read(let capabilities) = room, case .known(_) = capabilities.powerReading else {
            return false
        }
        return true
    }

    /// Selects the first message row of the timeline, as the keyboard does.
    func selectFirstMessage() {
        guard let row = window.timeline.displayed.firstIndex(where: { if case .message = $0.content { true } else { false } }) else {
            return
        }
        window.timeline.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    }

    /// Quits the app and waits for its run to end, and fails the test when the window's transcript raised an alarm
    /// (`TranscriptAlarm`): a guard repairs or stops a fault the app should never have, and must never hide it from the
    /// tests. A test that expects one names it in `expecting`.
    func close(expecting expected: Set<TranscriptAlarm> = [], sourceLocation: SourceLocation = #_sourceLocation) async {
        let unexpected = composition.window.map { $0.timeline.alarms.filter { !expected.contains($0) } } ?? []
        if !unexpected.isEmpty {
            Issue.record("the transcript's guards fired: \(unexpected)", sourceLocation: sourceLocation)
        }
        _ = await scene.quit(composition, run: run)
    }
}
