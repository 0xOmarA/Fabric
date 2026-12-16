import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPlatform
import FabricPresentation
import FabricProtocol
import FabricRuntime
import FabricSearch
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import FabricTestTime
import FabricTestViews
import Testing

/// The room forms Room Info and a profile open (ES 1.8.1): Invite queues `sync.membership` invites, answers once the
/// server did and suggests people through DC 14.6's people search, a profile names the user by the profile lookup,
/// Report queues `sync.roomAdmin` reports and answers once the server did, and the space explorer lists a space's
/// children from `/hierarchy` (read back from the store and from the requests the wire saw).
///
/// Each form opens from its button inside a scene operation (`form(in:pressing:)`), as the click runs inside the app: a
/// form's model counts its tasks in the activity of the task that built it, so a form opened from the test's own task
/// would run its work untracked and the scene could rest before that work ran.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomFormsCompositionTests {
    /// Room Info's Invite People opens the invite form, titled with the room's name and glyph and naming the account's
    /// server (DESIGN.md 3.17.3); inviting someone queues their invitation on the room's lane and reads "invited" once
    /// the server took it, and someone already joined is answered as a member at once. The kind
    /// deletes its succeeded row, so the one request the server got is what shows the invitation was sent. The launch
    /// rests before the invitation, so the invitation runs alone from a defined state.
    @Test func inviteFormQueuesTheInvitationAndKnowsMembers() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let invitePath = "/_matrix/client/v3/rooms/!room0:fabric.test/invite"
        open.scene.transport.answer(.post, invitePath, status: 200, body: "{}")
        open.session.open(open.rooms[0], origin: .keyboard)
        open.window.showRoomInfo()
        await open.commandsSettled()
        let form = await Self.form(in: open) { ($0.inspector.shown as? RoomInfoController)?.invite(nil) }
        let rested = await open.scene.rest()
        guard case .invite(let model) = form else {
            Issue.record("the invite form is not shown")
            return
        }
        let sheet = open.window.form?.window.contentViewController as? InviteSheetController

        // Act
        model.invite("@bob:fabric.test, @alice:fabric.test")
        await open.scene.settled { await model.settled() }
        let state = model.state
        let invitations = open.scene.transport.requests(.post, invitePath).map(\.json)
        await open.close()

        // Assert
        #expect(rested == .resting)
        #expect(sheet?.roomTitle == InviteTitle(name: "Room 0", glyph: .lock))
        #expect(sheet?.server == "fabric.test")
        guard case .finished(let results) = state else {
            Issue.record("the invitations did not finish")
            return
        }
        #expect(results.map(\.user) == [try UserId("@bob:fabric.test"), AppScene.alice])
        #expect(results.map(\.outcome) == [.invited, .alreadyMember])
        #expect(invitations == [["user_id": "@bob:fabric.test"]])
    }

    /// Inviting someone who blocks invitations (`invite_permission.md`): the server answers 403 `M_INVITE_BLOCKED`, the
    /// member event read back shows no invitation, and the form ends with that person refused by the code, worded as
    /// such, instead of "invited"; the refused invitation no longer holds the room's lane. The launch rests before the
    /// invitation, so the invitation runs alone from a defined state.
    @Test func inviteBlockedIsReportedNotInvited() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let transport = open.scene.transport
        transport.answer(
            .post, "/_matrix/client/v3/rooms/!room0:fabric.test/invite", status: 403, body: #"{"errcode":"M_INVITE_BLOCKED","error":"blocked"}"#)
        transport.answer(
            .get, "/_matrix/client/v3/rooms/!room0:fabric.test/state/m.room.member/@bob:fabric.test", status: 404,
            body: #"{"errcode":"M_NOT_FOUND","error":"none"}"#)
        open.session.open(open.rooms[0], origin: .keyboard)
        open.window.showRoomInfo()
        await open.commandsSettled()
        let form = await Self.form(in: open) { ($0.inspector.shown as? RoomInfoController)?.invite(nil) }
        let rested = await open.scene.rest()
        guard case .invite(let model) = form else {
            Issue.record("the invite form is not shown")
            return
        }

        // Act
        model.invite("@bob:fabric.test")
        await open.scene.settled { await model.settled() }
        let state = model.state
        let invitations = transport.count(.post, "/_matrix/client/v3/rooms/!room0:fabric.test/invite")
        let memberships = try await open.scene.intentStates("sync.membership", of: open.account.key)
        await open.close()

        // Assert
        #expect(rested == .resting)
        guard case .finished(let results) = state else {
            Issue.record("the invitation did not finish")
            return
        }
        #expect(results.map(\.user) == [try UserId("@bob:fabric.test")])
        #expect(results.map(\.outcome) == [.failed(.connection(.refused(.inviteBlocked)))])
        #expect(results.map(RoomCopy.result) == ["@bob:fabric.test: That person does not accept invitations from you."])
        #expect(invitations == 1)
        #expect(memberships == [])
    }

    /// Every report target sends its own request with the body `report_content.yaml` asks for, through the window's
    /// reporter (`sync.roomAdmin` intents): a room's and a user's always carry `reason`, blank or not, and an event's
    /// carries it only when the user gave one. Each report runs as a scene operation (`settled(_:)`), so a report whose
    /// follow never sees its intent end (a succeeded row deleted instead of kept) fails the test once the scene rests.
    @Test func reportEachTargetSendsItsBody() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let transport = open.scene.transport
        let event = try EventId("$m0-0:fabric.test")
        let roomPath = "/_matrix/client/v3/rooms/!room0:fabric.test/report"
        let eventPath = "/_matrix/client/v3/rooms/!room0:fabric.test/report/$m0-0:fabric.test"
        let userPath = "/_matrix/client/v3/users/@alice:fabric.test/report"
        for path in [roomPath, eventPath, userPath] {
            transport.answer(.post, path, status: 200, body: "{}")
        }
        let reporter = open.session.surface.admin.reporter
        let reports: [ReportTarget] = [.room(open.rooms[0]), .event(open.rooms[0], event), .user(AppScene.alice)]

        // Act
        var outcomes: [ReportOutcome] = []
        for target in reports {
            for reason in ["", "Spam"] {
                outcomes.append(await open.scene.settled { await reporter.report(target, reason: reason) })
            }
        }
        let rooms = transport.requests(.post, roomPath).map(\.json)
        let events = transport.requests(.post, eventPath).map(\.json)
        let users = transport.requests(.post, userPath).map(\.json)
        await open.close()

        // Assert
        #expect(outcomes == Array(repeating: .sent, count: 6))
        #expect(rooms == [["reason": ""], ["reason": "Spam"]])
        #expect(events == [[:], ["reason": "Spam"]])
        #expect(users == [["reason": ""], ["reason": "Spam"]])
    }

    /// Room Info of a space offers Explore Space, whose explorer, titled with the space's name (DESIGN.md 3.16.3), once
    /// the app owns the account, lists the space's children from exactly one `/hierarchy` request and marks the ones the
    /// account joined.
    @Test func spaceExplorerOfAnOwnedAccountListsTheChildrenFromOneHierarchyRequest() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, space: "Work", spaceChildren: [0])
        await open.waitUntilOwned()
        let space = try RoomId("!space:fabric.test")
        let path = "/_matrix/client/v1/rooms/!space:fabric.test/hierarchy"
        open.scene.transport.answer(
            .get, path, status: 200,
            body: #"{"rooms":[{"room_id":"!space:fabric.test","num_joined_members":2,"world_readable":false,"guest_can_join":false,"children_state":[],"room_type":"m.space"},{"room_id":"!room0:fabric.test","name":"Room 0","num_joined_members":2,"world_readable":false,"guest_can_join":false,"children_state":[]},{"room_id":"!other:fabric.test","name":"Other","num_joined_members":5,"world_readable":true,"guest_can_join":false,"children_state":[]}]}"#)
        open.session.show(space, anchor: .liveEnd, thread: .main)
        open.window.showRoomInfo()
        await open.scene.settle { open.window.inspector.shown is RoomInfoController }
        let info = try #require(open.window.inspector.shown as? RoomInfoController)

        // Act
        await open.scene.settled { info.explore(nil) }
        guard let page = open.window.spaceBrowserPage else {
            Issue.record("the space explorer is not shown")
            await open.close()
            return
        }
        let model = page.model
        await open.scene.settle { model.state.activity == .idle && (!model.state.children.isEmpty || model.state.notice != nil) }
        let rest = await open.scene.rest()
        let state = model.state
        let requests = open.scene.transport.count(.get, path)
        let spaceName = page.spaceName
        let inCard = page.view.isDescendant(of: open.window.conversationCard.view) && open.window.form == nil
        await open.close()

        // Assert
        #expect(info.buttons.contains(.explore))
        #expect(inCard)
        #expect(spaceName == "Work")
        #expect(rest == .resting)
        #expect(state.notice == nil)
        #expect(state.children.map(\.id) == [open.rooms[0], try RoomId("!other:fabric.test")])
        #expect(state.children.map(\.joined) == [true, false])
        #expect(requests == 1)
    }

    /// Browse Conversations opens in the conversation card, not a sheet (A101), and Escape returns the card to the
    /// conversation it showed before, with nothing joined.
    @Test func spaceBrowserOpensInTheCardAndEscapeReturnsToTheConversation() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, space: "Work", spaceChildren: [0])
        await open.waitUntilOwned()
        let space = try RoomId("!space:fabric.test")
        open.scene.transport.answer(
            .get, "/_matrix/client/v1/rooms/!space:fabric.test/hierarchy", status: 200,
            body: #"{"rooms":[{"room_id":"!space:fabric.test","num_joined_members":2,"world_readable":false,"guest_can_join":false,"children_state":[],"room_type":"m.space"},{"room_id":"!other:fabric.test","name":"Other","num_joined_members":5,"world_readable":true,"guest_can_join":false,"children_state":[]}]}"#)
        await open.openRoom(open.rooms[0])
        let window = try #require(open.window.window)
        open.session.show(space, anchor: .liveEnd, thread: .main)
        open.window.showRoomInfo()
        await open.scene.settle { open.window.inspector.shown is RoomInfoController }
        let info = try #require(open.window.inspector.shown as? RoomInfoController)

        // Act
        await open.scene.settled { info.explore(nil) }
        let page = try #require(open.window.spaceBrowserPage)
        await open.scene.settle { page.model.state.activity == .idle && !page.model.state.children.isEmpty }
        let inCard = page.view.isDescendant(of: open.window.conversationCard.view)
        let noSheet = open.window.form == nil && window.attachedSheet == nil
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)
        if let event { window.sendEvent(event) }
        let closed = open.window.spaceBrowserPage == nil
        let shown = open.session.shownRoom
        let joins = open.scene.transport.count(.post, "/_matrix/client/v3/join/!other:fabric.test")
        await open.close()

        // Assert
        #expect(inCard)
        #expect(noSheet)
        #expect(closed)
        #expect(shown == space)
        #expect(joins == 0)
    }

    /// Browse Conversations from the rail's Space menu, while another conversation is shown, names the space's topic in
    /// the browser's second header row, as the list's header does (A102).
    @Test func spaceBrowserFromTheRailShowsTheSpacesTopic() async throws {
        // Arrange
        let space = try RoomId("!space:fabric.test")
        let topic = "Compare the first print corrections"
        let open = try await OpenWindow.launch(rooms: 1, space: "Work", spaceChildren: [0]) { scene, account in
            let topicState = SceneState(type: "m.room.topic", content: #"{"topic":"\#(topic)\nSecond line"}"#)
            try await scene.join([SceneRoom(room: space, name: "Work", children: [try RoomId("!room0:fabric.test")], state: [topicState])], in: account.key)
        }
        await open.waitUntilOwned()
        open.scene.transport.answer(.get, "/_matrix/client/v1/rooms/!space:fabric.test/hierarchy", status: 200, body: #"{"rooms":[]}"#)
        await open.openRoom(open.rooms[0])
        _ = open.session.selectSpace(try #require(SpaceSlot(rawValue: 1)))
        await open.scene.settle {
            if case .space(space, _, let shown) = open.session.list.scope { return shown != nil }
            return false
        }
        let menu = open.window.spaceMenu(of: space)
        let browse = try #require(menu.items.firstIndex { $0.title == L10n.cardBrowseConversations() })

        // Act
        await open.scene.settled { menu.performActionForItem(at: browse) }
        let page = try #require(open.window.spaceBrowserPage)
        page.view.layoutSubtreeIfNeeded()
        let texts = TestViews.all(NSTextField.self, in: page.view).map(\.stringValue)
        await open.close()

        // Assert
        #expect(page.topic == topic)
        #expect(texts.contains(topic))
    }

    /// The space browser over the wire (DESIGN.md 3.16.3): the `/hierarchy` chunks' `join_rule` and `allowed_room_ids`
    /// reach the rows, a restricted child that allows a room the account is in is marked so, the space's own
    /// `canonical_alias` is the header's second row when it has no topic, and Ask to Join sends `POST /knock` for the
    /// child with the person's message as its reason.
    @Test func spaceBrowserReadsJoinRulesAllowedRoomsAndAddressAndKnocksOverTheWire() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, space: "Work", spaceChildren: [0])
        await open.waitUntilOwned()
        let space = try RoomId("!space:fabric.test")
        let asking = try RoomId("!asking:fabric.test")
        let knockPath = "/_matrix/client/v3/knock/!asking:fabric.test"
        open.scene.transport.answer(
            .get, "/_matrix/client/v1/rooms/!space:fabric.test/hierarchy", status: 200,
            body: ##"{"rooms":[{"room_id":"!space:fabric.test","canonical_alias":"#work:fabric.test","num_joined_members":2,"world_readable":false,"guest_can_join":false,"children_state":[],"room_type":"m.space"},{"room_id":"!members:fabric.test","name":"Members","num_joined_members":3,"world_readable":false,"guest_can_join":false,"join_rule":"restricted","allowed_room_ids":["!room0:fabric.test"],"children_state":[]},{"room_id":"!asking:fabric.test","name":"Asking","num_joined_members":4,"world_readable":false,"guest_can_join":false,"join_rule":"knock","children_state":[]}]}"##)
        open.scene.transport.answer(.post, knockPath, status: 200, body: #"{"room_id":"!asking:fabric.test"}"#)
        open.session.show(space, anchor: .liveEnd, thread: .main)
        open.window.showRoomInfo()
        await open.scene.settle { open.window.inspector.shown is RoomInfoController }
        let info = try #require(open.window.inspector.shown as? RoomInfoController)
        await open.scene.settled { info.explore(nil) }
        guard let model = open.window.spaceBrowserPage?.model else {
            Issue.record("the space explorer is not shown")
            await open.close()
            return
        }
        await open.scene.settle { model.state.activity == .idle && (!model.state.children.isEmpty || model.state.notice != nil) }
        let children = model.state.children
        let address = model.spaceAddress

        // Act
        let child = try #require(children.first { $0.id == asking })
        await open.scene.settled { model.knock(child, message: "I work on this") }
        await open.scene.settle { open.scene.transport.count(.post, knockPath) == 1 }
        let knocks = open.scene.transport.requests(.post, knockPath)
        let reason: JSONValue? = if case .object(let body)? = knocks.first?.json { body["reason"] } else { nil }
        await open.close()

        // Assert
        #expect(children.map(\.id) == [try RoomId("!members:fabric.test"), asking])
        #expect(children.map(\.joinRule) == [.restricted, .knock])
        #expect(children.map(\.inAllowedRoom) == [true, false])
        #expect(address == "#work:fabric.test")
        #expect(knocks.count == 1)
        #expect(reason == .string("I work on this"))
    }

    /// A room address typed in Directories' Rooms field opens on Return through the window's link path (DESIGN.md 3.16.1).
    @Test func directoryOpenClosesItAndShowsTheRoomItNames() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2)
        await open.waitUntilOwned()
        await open.openRoom(open.rooms[1])
        open.scene.transport.answer(.get, "/_matrix/client/v3/publicRooms", status: 200, body: #"{"chunk":[]}"#)
        await open.scene.settled { open.window.perform(.joinRoom) }
        let page = try #require(open.window.directoryPage)

        // Act
        await open.scene.settled {
            page.roomsField.text = open.rooms[0].rawValue
            page.roomsField.onReturn?()
        }
        await open.scene.settle { open.window.timeline.model?.room == open.rooms[0] }
        let form = open.window.form
        let shown = open.window.timeline.model?.room
        await open.close()

        // Assert
        #expect(form == nil)
        #expect(shown == open.rooms[0])
    }

    /// A request to join that someone refused shows in File › Join Room's directory from the account's store (DESIGN.md
    /// 3.16.2, [C60]): a room whose stored state holds the account's knock and then Alice's leave over it (its
    /// `unsigned.prev_content` a `knock`) reads "Your request to join wasn't accepted", while a room whose
    /// knock the account withdrew itself reads as available to ask again. Both open the preview. The store, the account's directory backend and the
    /// page's rows are the production ones; only the server's list is scripted.
    @Test func directoryRowOfARefusedRequestShowsItsStanding() async throws {
        // Arrange
        let refused = try RoomId("!refused:fabric.test")
        let withdrawn = try RoomId("!withdrawn:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            for room in [refused, withdrawn] {
                try await scene.knock(on: room, in: account.key)
            }
            try await scene.leave(refused, sender: AppScene.alice, reason: nil, over: "knock", in: account.key)
            try await scene.leave(withdrawn, sender: AppScene.me, reason: nil, over: "knock", in: account.key)
        }
        let chunk = [refused, withdrawn].map { room in
            #"{"room_id":"\#(room.rawValue)","name":"\#(room.rawValue.dropFirst().prefix { $0 != ":" })","num_joined_members":3,"world_readable":false,"guest_can_join":false,"join_rule":"knock"}"#
        }
        let list = #"{"chunk":[\#(chunk.joined(separator: ","))]}"#
        open.scene.transport.answer(.get, "/_matrix/client/v3/publicRooms", status: 200, body: list)
        open.scene.transport.answer(.post, "/_matrix/client/v3/publicRooms", status: 200, body: list)
        await open.waitUntilOwned()

        // Act
        await open.scene.settled { open.window.perform(.joinRoom) }
        guard let model = open.window.directoryPage?.model else {
            Issue.record("the directory is not shown")
            await open.close()
            return
        }
        await open.scene.settle { model.state.rooms.count == 2 && model.state.activity == .idle && model.isSettled }
        let page = try #require(open.window.directoryPage)
        page.view.updateConstraintsForSubtreeIfNeeded()
        let rooms = model.state.rooms.sorted { $0.id.rawValue < $1.id.rawValue }
        let offers = rooms.map(model.offer(for:))
        let captions = offers.map(DirectoryRowsText.caption)
        let rows = rooms.map { room in page.rooms.rows.first { $0.id == room.id.rawValue } }
        let standing = model.state.standing
        await open.close()

        // Assert
        #expect(rooms.map(\.id) == [refused, withdrawn])
        #expect(standing[refused] == .requestRefused)
        #expect(standing[withdrawn] == nil)
        #expect(offers == [.requestNotAccepted, .askToJoin])
        #expect(captions == ["Your request to join wasn't accepted", nil])
        #expect(rows.map { $0?.action } == [.view, .view])
        #expect(rows.map { $0?.detail.hasPrefix("Your request to join wasn't accepted") } == [true, false])
    }

    /// Cancel Request removes the pending visit after success and returns with a short confirmation.
    /// The withdrawal arrives as the server reports it in a sync: the app owns the store then, so the scene cannot
    /// write it directly.
    @Test func withdrawingARequestReturnsToThePreviousConversation() async throws {
        // Arrange
        let pending = try RoomId("!requested:example.org")
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.knock(on: pending, in: account.key)
        }
        await open.waitUntilOwned()
        let active = try #require(open.rooms.first)
        let window = open.window
        let path = "/_matrix/client/v3/rooms/\(pending.rawValue)/leave"
        open.scene.transport.hold(.post, path)
        open.session.open(active, origin: .keyboard)
        await open.scene.settle { window.history.current?.room == active }
        open.session.open(pending, origin: .keyboard)
        await open.scene.settle {
            open.session.shownRoom == pending
                && window.history.current?.room == pending
                && window.pane.standingBar?.shown.buttons == [.cancelRequest]
                && open.session.listModel.content.items.contains { $0.id == pending } && !window.paneCurtainShows
        }

        // Act
        window.pane.standingBar?.cancelRequestButton.performClick(nil)
        await open.scene.settle { open.scene.transport.count(.post, path) == 1 }
        let stayedWhileWaiting = open.session.shownRoom == pending && window.toasts.showing == nil
        open.scene.transport.answerOnce(.post, path, status: 200, body: "{}")
        let left = #"{"type":"m.room.member","state_key":"@me:fabric.test","sender":"@me:fabric.test","content":{"membership":"leave"},"event_id":"$withdrawn:fabric.test","origin_server_ts":1700000400000,"unsigned":{"prev_content":{"membership":"knock"}}}"#
        open.scene.transport.answerOnce(
            .get, "/_matrix/client/v3/sync", status: 200,
            body: #"{"next_batch":"s-withdrawn","rooms":{"leave":{"\#(pending.rawValue)":{"timeline":{"events":[\#(left)]}}}}}"#)
        await open.scene.settle {
            open.session.shownRoom == active
                && window.header.content?.name == "Room 0"
                && !open.session.listModel.content.items.contains { $0.id == pending }
        }
        let room = open.session.shownRoom
        let name = window.header.content?.name
        let confirmation = window.toasts.showing?.label.stringValue
        let history = window.history
        let rowGone = !open.session.listModel.content.items.contains { $0.id == pending }
        await open.close()

        // Assert
        #expect(stayedWhileWaiting)
        #expect(room == active && name == "Room 0" && rowGone)
        #expect(confirmation == "Join request withdrawn")
        #expect(history.current?.room == active && !history.entries.contains { $0.room == pending })
    }

    /// Decline on an invitation's bar leaves the declined room once the server took it: the window returns to the
    /// conversation shown before, the invitation's visit leaves the history and a toast confirms it, so the room is
    /// never left on screen under its ID (A79).
    @Test func decliningAnInvitationReturnsToThePreviousConversation() async throws {
        // Arrange
        let invited = try RoomId("!declined:example.org")
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.invite(to: invited, name: "Paper exchange", in: account.key)
        }
        await open.waitUntilOwned()
        let active = try #require(open.rooms.first)
        let window = open.window
        let path = "/_matrix/client/v3/rooms/\(invited.rawValue)/leave"
        open.scene.transport.hold(.post, path)
        open.session.open(active, origin: .keyboard)
        await open.scene.settle { window.history.current?.room == active }
        open.session.open(invited, origin: .keyboard)
        await open.scene.settle {
            open.session.shownRoom == invited
                && window.history.current?.room == invited
                && window.pane.standingBar?.shown.buttons.contains(.decline) == true
        }

        // Act
        window.pane.standingBar?.decline(nil)
        await open.scene.settle { open.scene.transport.count(.post, path) == 1 }
        let stayedWhileWaiting = open.session.shownRoom == invited && window.toasts.showing == nil
        open.scene.transport.answerOnce(.post, path, status: 200, body: "{}")
        await open.scene.settle { open.session.shownRoom == active && window.header.content?.name == "Room 0" }
        let room = open.session.shownRoom
        let name = window.header.content?.name
        let confirmation = window.toasts.showing?.label.stringValue
        let history = window.history
        await open.close()

        // Assert
        #expect(stayedWhileWaiting)
        #expect(room == active && name == "Room 0")
        #expect(confirmation == "Invitation declined")
        #expect(history.current?.room == active && !history.entries.contains { $0.room == invited })
    }

    /// A link to a room whose request to join someone refused opens that room with no join sheet, and the bar in the
    /// composer's place says so ([C60], DESIGN 3.15.3's link table): "Your request to join wasn't accepted" with Ask
    /// Again while the knock conditions hold (here the store knows no join rule, which is trusted), and the caption alone
    /// for a room the store knows is invite-only. Ask Again opens the request popover; Send Request knocks through the
    /// refuser's server with the typed message. A request the account withdrew itself, opened from the list, reads as
    /// leaving.
    @Test func refusedRequestShowsInTheBarWithAskAgain() async throws {
        // Arrange
        let refused = try RoomId("!refused:fabric.test")
        let inviteOnly = try RoomId("!inviteonly:fabric.test")
        let withdrawn = try RoomId("!withdrawn:fabric.test")
        let closed = [
            SceneState(type: "m.room.create", content: #"{"room_version":"11"}"#),
            SceneState(type: "m.room.join_rules", content: #"{"join_rule":"invite"}"#),
        ]
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            for room in [refused, inviteOnly, withdrawn] {
                try await scene.knock(on: room, in: account.key)
            }
            try await scene.leave(refused, sender: AppScene.alice, reason: nil, over: "knock", in: account.key)
            try await scene.leave(inviteOnly, sender: AppScene.alice, reason: nil, state: closed, over: "knock", in: account.key)
            try await scene.leave(withdrawn, sender: AppScene.me, reason: nil, over: "knock", in: account.key)
        }
        open.scene.transport.answer(.post, "/_matrix/client/v3/knock/!refused:fabric.test", status: 200, body: #"{"room_id":"!refused:fabric.test"}"#)
        await open.waitUntilOwned()
        let window = open.window
        let key = open.account.key
        var anchors: [NSView] = []
        open.session.showAsk = { _, anchor in anchors.append(anchor) }

        // Act
        var bars: [StandingBarContent?] = []
        for room in [refused, inviteOnly] {
            await open.scene.settled { window.navigate(to: .link(key, RoomLink(room: .room(room), event: nil, via: [], intent: .open))) }
            await open.scene.settle { open.session.shownRoom == room && window.pane.standingBar?.shown.line.isEmpty == false }
            bars.append(window.pane.standingBar?.shown)
        }
        let asked = open.scene.prompts.confirmations.count
        open.session.open(withdrawn, origin: .keyboard)
        await open.scene.settle { open.session.shownRoom == withdrawn && window.pane.standingBar?.shown.line.isEmpty == false }
        bars.append(window.pane.standingBar?.shown)
        await open.scene.settled { window.navigate(to: .link(key, RoomLink(room: .room(refused), event: nil, via: [], intent: .open))) }
        await open.scene.settle { window.pane.standingBar?.shown.buttons == [.askAgain] }
        let askAgainShown = window.pane.standingBar.map { !$0.askAgainButton.isHidden } ?? false
        window.pane.standingBar?.askAgain(nil)
        if let popover = open.session.askAgainShown {
            popover.messageBox.text = "Hello again"
            popover.sendRequest()
            await open.scene.settle { !open.scene.transport.requests(.post, "/_matrix/client/v3/knock/!refused:fabric.test").isEmpty }
        }
        let knocks = open.scene.transport.requests(.post, "/_matrix/client/v3/knock/!refused:fabric.test")
        await open.close()

        // Assert
        #expect(bars[0] == StandingBarContent(line: "Your request to join wasn't accepted", buttons: [.askAgain]))
        #expect(bars[1] == StandingBarContent(line: "Your request to join wasn't accepted", buttons: []))
        #expect(bars[2] == StandingBarContent(line: "You left this conversation.", buttons: []))
        #expect(askAgainShown)
        #expect(anchors.count == 1)
        #expect(asked == 0)
        #expect(knocks.count == 1)
        let reason: JSONValue? = if case .object(let body)? = knocks.first?.json { body["reason"] } else { nil }
        #expect((knocks.first?.query("via") ?? knocks.first?.query("server_name")) == "fabric.test")
        #expect(reason == .string("Hello again"))
    }

    /// File › New Group or Room opens the stepped sheet with the people search behind its People step and the account's
    /// server named (DESIGN.md 3.17.2): suggestions come from DC 14.6's search, not only typed Matrix IDs.
    @Test func newGroupSheetSuggestsPeopleFromTheAccountsSearch() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()

        // Act
        _ = await Self.form(in: open, pressing: { $0.perform(.newRoom) })
        let sheet = open.window.form?.window.contentViewController as? CreateRoomSheetController
        let suggests = sheet?.suggestsPeople
        let server = sheet?.context.server
        await open.close()

        // Assert
        #expect(suggests == true)
        #expect(server == open.account.userId.server.rawValue)
    }

    /// File › New Group or Room's step 3, as the window shows it, holds one People field: the field Create reads. A sheet
    /// that kept earlier step 3s in its tree had an assistive application fill a field Create never read.
    @Test func newGroupStepThreeHoldsOnePeopleField() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        _ = await Self.form(in: open, pressing: { $0.perform(.newRoom) })
        let sheet = try #require(open.window.form?.window.contentViewController as? CreateRoomSheetController)
        let window = open.window.form?.window

        // Act
        sheet.next()
        _ = await open.scene.rest()
        sheet.next()
        _ = await open.scene.rest()
        window?.layoutIfNeeded()
        let fields = AccessibilityAudit.audit(window?.contentView).elements.filter { $0.label == FormsCopy.peoplePlaceholder }
        let live = sheet.picker?.field.input
        await open.close()

        // Assert
        #expect(sheet.stepShown == 3)
        #expect(fields.count == 1, "\(fields.map(\.path))")
        #expect(fields.first.map { ($0.element as AnyObject) === live || ($0.element as AnyObject) === live?.cell } == true)
    }

    /// Room Info's Report Room whose first answer is lost: the report intent sends it again, and the form reads sent once
    /// the second request is answered.
    @Test func reportWithALostResponseIsSentAgainThroughTheApp() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let transport = open.scene.transport
        let path = "/_matrix/client/v3/rooms/!room0:fabric.test/report"
        transport.answer(.post, path, status: 200, body: "{}")
        transport.loseAnswers(.post, path, times: 1)
        open.session.open(open.rooms[0], origin: .keyboard)
        open.window.showRoomInfo()
        await open.commandsSettled()
        let form = await Self.form(in: open) { ($0.inspector.shown as? RoomInfoController)?.report(nil) }
        guard case .report(let model) = form else {
            Issue.record("the report form is not shown")
            return
        }

        // Act
        model.send(reason: "Spam")
        await open.scene.run(until: { transport.count(.post, path) == 2 }, passingAtMost: Self.deadlinesBeforeTheRetry)
        await open.scene.settle { model.state != .sending }
        let state = model.state
        let bodies = transport.requests(.post, path).map(\.json)
        await open.close()

        // Assert
        #expect(state == .sent)
        #expect(bodies == [["reason": "Spam"], ["reason": "Spam"]])
    }

    /// The most clock deadlines the scene passes, in order, before the report's retry after its lost answer goes out:
    /// the retry's own and the background retries due before it.
    static let deadlinesBeforeTheRetry = 10

    /// A report made while the server cannot be reached stays queued across a relaunch (a `userVisible` intent, DC 12.1):
    /// the next launch sends it again once the server answers, and its intent ends succeeded. The first launch's report runs
    /// as a scene operation, so the scene rests at its held request; the user then leaves the report's wait.
    @Test func aReportMadeOfflineIsSentAfterRelaunch() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let transport = open.scene.transport
        let path = "/_matrix/client/v3/users/@alice:fabric.test/report"
        let reporter = open.session.surface.admin.reporter
        let offline = open.scene.begin("test.offlineReport") { await reporter.report(.user(AppScene.alice), reason: "Spam") }
        await open.scene.settle { transport.count(.post, path) >= 1 }
        offline.cancel()
        let waited = await open.scene.result(of: offline)
        await open.close()
        open.composition.window?.close()
        transport.answer(.post, path, status: 200, body: "{}")
        let milestones = RecordedMilestones()
        let relaunched = open.scene.composition(recording: milestones)

        // Act
        let run = open.scene.launch(relaunched)
        await open.scene.settle { milestones.index(of: "firstFrame") != nil }
        await milestones.waitFor("runtimeStarted")
        let feed = try #require(relaunched.window?.session?.surface.feed)
        let states = try await open.scene.waitForIntentStates("sync.roomAdmin", of: open.account.key, feed: feed) { states in
            !states.contains(IntentState.pending.rawValue) && !states.contains(IntentState.awaitingObservation.rawValue)
        }
        let sent = transport.count(.post, path)
        let body = transport.requests(.post, path).last?.json
        _ = await open.scene.quit(relaunched, run: run)

        // Assert
        #expect(waited == .failed(.connection(.cancelled)))
        #expect(states == [IntentState.succeeded.rawValue])
        #expect(sent == 2)
        #expect(body == ["reason": "Spam"])
    }

    /// The invite form's suggestions run the account's people search over the server: a pasted user ID nobody shares a
    /// room with is looked up with `GET /profile/{userId}` after the user directory found nobody, and is suggested with
    /// the display name the server gave.
    @Test func inviteFormSuggestsAPastedUserIdThroughTheProfileLookup() async throws {
        // Arrange
        let stranger = try UserId("@stranger:remote.test")
        let open = try await OpenWindow.launch(rooms: 1)
        open.scene.transport.answer(.post, "/_matrix/client/v3/user_directory/search", status: 200, body: #"{"limited":false,"results":[]}"#)
        open.scene.transport.answer(.get, "/_matrix/client/v3/profile/@stranger:remote.test", status: 200, body: #"{"displayname":"Stranger"}"#)
        open.session.open(open.rooms[0], origin: .keyboard)
        open.window.showRoomInfo()
        await open.commandsSettled()
        let form = await Self.form(in: open) { ($0.inspector.shown as? RoomInfoController)?.invite(nil) }
        guard case .invite(let model) = form else {
            Issue.record("the invite form is not shown")
            return
        }

        // Act
        model.suggestions.search(InviteModel.lastEntry(in: "@bob:fabric.test @stranger:remote.test"))
        await open.scene.settled { await model.suggestions.settled() }
        let state = model.suggestions.state
        let paths = open.scene.transport.paths
        await open.close()

        // Assert
        #expect(state == .found(people: [PersonResult(user: stranger, displayName: UserText("Stranger"), source: .profile)], serverFailure: nil))
        #expect(paths.contains("/_matrix/client/v3/user_directory/search"))
        #expect(paths.contains("/_matrix/client/v3/profile/@stranger:remote.test"))
    }

    /// A user link's person page in the profile panel opens with the user's ID and then names the user by the display name
    /// the profile lookup found, the ID under it.
    @Test func profileNamesTheUserByTheLookedUpDisplayName() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.scene.transport.answer(.get, "/_matrix/client/v3/profile/@alice:fabric.test", status: 200, body: #"{"displayname":"Alice Liddell"}"#)

        // Act
        open.window.navigate(to: .user(open.account.key, AppScene.alice))
        await open.commandsSettled()
        let page = PersonPanelProbe.content(in: open.window)
        let name = page?.name
        let id = page?.userID
        await open.close()

        // Assert
        #expect(name == "Alice Liddell")
        #expect(id == AppScene.alice.rawValue)
    }

    /// A person page's Report… (on a server known to reach v1.14, which defines reporting a user) sends the server's
    /// report request for that user and ends `sent` when the server takes it.
    @Test func reportUserSendsTheReportRequest() async throws {
        // Arrange
        let facts = try MediaEndpointCompositionTests.facts(versions: ["v1.14"])
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ServerFactsRecord.record(facts, in: &txn)
            }
        }
        await open.scene.settle { open.session.capabilities.current.versions == facts.versions }
        open.scene.transport.answer(.post, "/_matrix/client/v3/users/@alice:fabric.test/report", status: 200, body: "{}")
        open.window.navigate(to: .user(open.account.key, AppScene.alice))
        await open.commandsSettled()
        let form = await Self.form(in: open) { PersonPanelProbe.choose(L10n.detailsReportPerson(), in: $0) }
        guard case .report(let model) = form else {
            Issue.record("the report form is not shown")
            return
        }

        // Act
        model.send(reason: "Spam")
        await open.scene.settle { model.state != .sending }
        await open.close()

        // Assert
        #expect(model.state == .sent)
        #expect(open.scene.transport.paths.contains("/_matrix/client/v3/users/@alice:fabric.test/report"))
    }

    /// Once a person report is sent, the sheet offers Block beside Done; pressing it closes the report and asks the
    /// details' Block question, and a Cancel there blocks no one (C-162).
    @Test func aSentPersonReportOffersBlock() async throws {
        // Arrange
        let facts = try MediaEndpointCompositionTests.facts(versions: ["v1.14"])
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ServerFactsRecord.record(facts, in: &txn)
            }
        }
        await open.scene.settle { open.session.capabilities.current.versions == facts.versions }
        open.scene.transport.answer(.post, "/_matrix/client/v3/users/@alice:fabric.test/report", status: 200, body: "{}")
        open.window.navigate(to: .user(open.account.key, AppScene.alice))
        await open.commandsSettled()
        let form = await Self.form(in: open) { PersonPanelProbe.choose(L10n.detailsReportPerson(), in: $0) }
        guard case .report(let model) = form else {
            Issue.record("the report form is not shown")
            return
        }
        _ = AssistiveClient.announce()
        defer { AssistiveClient.withdraw() }
        open.scene.prompts.confirmation = .cancelled
        model.send(reason: "Spam")
        await open.scene.settle { model.state != .sending }
        let sheet = try #require(open.window.form?.window)
        let asked = open.scene.prompts.confirmations.count
        let block = await Self.button(titledFrom: "Block ", in: sheet)

        // Act
        let pressed = block?.perform("AXPress") == true
        await open.commandsSettled()
        let question = open.scene.prompts.confirmations.dropFirst(asked).first
        let closed = open.window.form == nil
        let blockedPaths = open.scene.transport.paths.filter { $0.contains("account_data/m.ignored_user_list") }
        await open.close()

        // Assert
        #expect(model.state == .sent)
        #expect(block != nil && pressed, "the sent report offers no Block")
        #expect(closed)
        #expect(question?.confirmTitle == L10n.detailsBlockConfirm(), "\(String(describing: question))")
        #expect(blockedPaths.isEmpty)
    }

    /// The button of `window` whose name starts with `prefix`, as VoiceOver finds it, once SwiftUI has drawn it (at most
    /// 200 main-queue turns).
    static func button(titledFrom prefix: String, in window: NSWindow) async -> AccessibilityElement? {
        for _ in 0..<200 {
            window.contentView?.layoutSubtreeIfNeeded()
            var found: AccessibilityElement?
            if let root = AccessibilityElement(window) {
                SuiteDriverCommands.walk([root], depth: 40) { node in
                    if node.element.role == "AXButton", node.element.labels.contains(where: { $0.hasPrefix(prefix) }) {
                        found = node.element
                    }
                    return found == nil
                }
            }
            if let found {
                return found
            }
            await withCheckedContinuation { (turn: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { turn.resume() } }
        }
        return nil
    }

    /// Add People follows the room's rules while it shows (C-87): power levels that raise the invite level above the
    /// account turn Add off and say why, without anyone pressing Add, and Add invites no one; levels that lower it again
    /// put the form back as it was.
    @Test func addPeopleFollowsTheRoomsInviteRule() async throws {
        // Arrange
        let mine = #"{"users":{"@me:fabric.test":50},"invite":0}"#
        let power = SceneState(type: "m.room.power_levels", content: mine)
        let sync = TimelineActionsTests.syncPath
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [power]]) { scene, _ in
            scene.transport.answer(.get, sync, status: 200, body: #"{"next_batch":"s1"}"#)
        }
        open.session.open(open.rooms[0], origin: .keyboard)
        open.window.showRoomInfo()
        await open.commandsSettled()
        let form = await Self.form(in: open) { ($0.inspector.shown as? RoomInfoController)?.invite(nil) }
        guard case .invite(let model) = form else {
            Issue.record("the invite form is not shown")
            return
        }
        await open.scene.settle { open.scene.transport.requests(.get, sync).contains { $0.query("since") == "s1" } }
        let before = (model.mayInvite, model.state)

        // Act
        open.scene.transport.answer(
            .get, sync, status: 200, body: TimelineActionsTests.powerLevelsResponse(#"{"users":{"@me:fabric.test":50},"invite":100}"#, in: open.rooms[0]))
        await open.scene.settle { !model.mayInvite }
        let refused = (model.mayInvite, model.state)
        model.invite("@bob:fabric.test")
        let afterPress = model.state
        await open.close()

        // Assert
        #expect(before.0 && before.1 == .editing([]))
        #expect(!refused.0 && refused.1 == .editing([.notAllowed]), "\(refused)")
        #expect(afterPress == .editing([.notAllowed]))
        #expect(open.scene.transport.count(.post, "/_matrix/client/v3/rooms/!room0:fabric.test/invite") == 0)
    }

    /// Room Info's settings read guest access from the room's `m.room.guest_access` (only `can_join` lets guests in), and
    /// saving the guest-access switch queues the `m.room.guest_access` state event on the room's lane (`guest_access.md`).
    @Test func roomSettingsReadGuestAccessAndQueueItsChange() async throws {
        // Arrange
        let guestRoom = try RoomId("!guests:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.join(
                [SceneRoom(room: guestRoom, name: "Guests", state: [SceneState(type: "m.room.guest_access", content: #"{"guest_access":"can_join"}"#)])],
                in: account.key)
        }
        open.scene.transport.answer(.put, pathPrefix: "/_matrix/client/v3/rooms/", status: 200, body: #"{"event_id":"$state:fabric.test"}"#)
        let forms = open.session.surface.forms

        // Act
        let allowingRoom = await forms.currentSettings(of: guestRoom)
        let closedRoom = await forms.currentSettings(of: open.rooms[0])
        let outcome = await open.scene.settled { await forms.settings.apply(.guests(.notAllowed), in: guestRoom) }
        try await open.untilEveryRecordedCommandIsImported()
        let commands = try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) -> [SetStateCommand] in
            var found: [SetStateCommand] = []
            for id in try snapshot.query(SetStateIntents.all, NoBindings()).compactMap({ try? IntentID(bytes: $0) }) {
                if case .found(let payload) = try IntentRecords.payload(of: id, as: SetStateKind.self, in: snapshot) {
                    found.append(payload.command)
                }
            }
            return found
        }
        await open.close()

        // Assert
        guard case .settings(let allowing) = allowingRoom, case .settings(let refusing) = closedRoom else {
            Issue.record("the settings were not read")
            return
        }
        #expect(allowing.guests == .allowed)
        #expect(refusing.guests == .notAllowed)
        #expect(outcome == .applied)
        #expect(commands.map(\.room) == [guestRoom])
        #expect(commands.map(\.eventType.rawValue) == ["m.room.guest_access"])
        #expect(commands.map(\.content) == [JSONObject(members: [JSONObject.Member(key: "guest_access", value: "forbidden")])])
    }

    /// The form `press` (a Room Info or profile button's action on the window) shows, the button pressed inside a scene
    /// operation: a form's model counts its tasks in the activity of the task that built it (`ModelTasks`), so a form
    /// built there does its work as tracked tasks of the scene, and a wait for that work rests only where it waits on the
    /// test.
    static func form(in open: OpenWindow, pressing press: @escaping @MainActor (MainWindowController) -> Void) async -> PresentedFormKind? {
        let window = open.window
        await open.scene.settled { press(window) }
        return window.form?.kind
    }
}

/// The queued `sync.setState` intents, in creation order.
private enum SetStateIntents: StoreQuery {
    /// Every one.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The intent ID bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT intent_id FROM intent WHERE kind = 'sync.setState' ORDER BY created_commit" }
    /// `work`.
    var module: SchemaModuleID { SchemaModuleID("work") }
}
