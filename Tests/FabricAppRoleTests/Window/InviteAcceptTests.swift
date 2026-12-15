import AppKit
import FabricAPI
@testable import FabricAppRole
import FabricCore
import FabricNotify
import FabricPlatform
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import FabricWork
import Testing

/// Accept on an invitation never ends without a word (silent presses, finding 6): the press shows at once that it works
/// ("Joining…", Accept disabled, which a second press cannot repeat), the join is followed until it is decided, a join
/// the server refuses ends the waiting with the refusal's sentence in the bar, and a join the inbox refuses is said
/// ("Fabric could not save this on your Mac.", as Decline says it). The inbox's refusal goes through `PressRecording`,
/// the one place a press says it.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct InviteAcceptTests {
    /// Every way the inbox refuses a write is logged and said once in the storage sentence, and the press gets no value;
    /// a recorded write is said nothing and gives its value.
    @Test(arguments: [
        CommandSubmitFailure.diskFull, .sealingKeyUnavailable(.locked), .storage(.busy), .storage(.diskFull),
    ])
    func aRefusedWriteIsSaidOnceAndARecordedOneNot(failure: CommandSubmitFailure) async {
        // Arrange
        var said: [String] = []

        // Act
        let refused: Int? = await PressRecording.record(.acceptInvite, inform: { said.append($0) }) { () throws(CommandSubmitFailure) -> Int in
            throw failure
        }
        let saidForRefusal = said
        said = []
        let recorded: Int? = await PressRecording.record(.acceptInvite, inform: { said.append($0) }) { () throws(CommandSubmitFailure) -> Int in 7 }

        // Assert
        #expect(refused == nil)
        #expect(saidForRefusal == ["Fabric could not save this on your Mac."])
        #expect(PressRecording.refusal == RoomAdminCopy.failure(.storage))
        #expect(recorded == 7)
        #expect(said.isEmpty)
    }

    /// The acceptance: a join the inbox refuses is said and never followed; a recorded one is followed with its intent;
    /// either way the waiting ends exactly once, after the follow when there is one; a refused join says nothing more
    /// (the bar shows it from the standing).
    @Test func acceptanceSaysARefusedWriteFollowsARecordedJoinAndEndsOnce() async {
        // Arrange
        let intent = IntentID.random()
        var log: [String] = []

        // Act
        await InviteAcceptance.run(
            submit: { () throws(CommandSubmitFailure) -> IntentID in throw .storage(.busy) }, follow: { _ in log.append("followed"); return .joined },
            inform: { log.append("said: \($0)") }, ended: { log.append("ended") })
        let refusedWrite = log
        log = []
        await InviteAcceptance.run(
            submit: { () throws(CommandSubmitFailure) -> IntentID in intent },
            follow: { followed in
                log.append(followed == intent ? "followed" : "followed another")
                return .refused(JoinRefusal(intent: followed, reason: .gaveUp, guest: .notGuestSpecific))
            }, inform: { log.append("said: \($0)") }, ended: { log.append("ended") })
        let refusedJoin = log

        // Assert
        #expect(refusedWrite == ["said: Fabric could not save this on your Mac.", "ended"])
        #expect(refusedJoin == ["followed", "ended"])
    }

    /// A selected invitation the store holds no history of opens on its intro (DESIGN 3.15.2, A80): the intro row alone,
    /// naming the room and Alice as the inviter, with no "Older messages" or "Newer messages" row, where the pane was
    /// empty but for a Show Newer Messages pill.
    @Test func aSelectedInvitationShowsItsIntroInsteadOfAnEmptyPane() async throws {
        // Arrange
        let invited = try RoomId("!paper:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.invite(to: invited, name: "Paper exchange", in: account.key)
        }
        await open.waitUntilOwned()
        let timeline = open.window.timeline

        // Act
        open.session.show(invited, anchor: .liveEnd, thread: .main)
        await open.scene.settle { timeline.displayed.contains { $0.id == .invitationStart } }
        let rows = timeline.displayed
        let intro = timeline.model?.intro?.state
        await open.close()

        // Assert
        #expect(rows.first?.id == .invitationStart && rows.first?.content == .boundary(.roomStart))
        #expect(!rows.contains { if case .windowEdge = $0.content { true } else { false } })
        guard case .known(let facts)? = intro else {
            Issue.record("the intro was not read: \(String(describing: intro))")
            return
        }
        #expect(facts.invitation?.user == AppScene.alice)
        #expect(facts.title == .plain(UserText("Paper exchange")))
    }

    /// The bar: pressing Accept says "Joining…" at once, disables Accept (Decline stays) and starts the action once,
    /// however often it is pressed; the standing shown again while the join runs keeps "Joining…"; a standing that no
    /// longer offers Accept, or the action's end, shows the standing's own line again.
    @Test func barSaysJoiningFromThePressUntilTheJoinEnds() {
        // Arrange
        var presses = 0
        var end: (@MainActor () -> Void)?
        var declined = 0
        var blocked = 0
        let bar = RoomStandingBar(actions: RoomStandingActions(accept: { ended in presses += 1; end = ended }, decline: { declined += 1 }, block: { blocked += 1 }))
        let invited = StandingBarContent(line: AppCopy.invitedLine, buttons: [.accept, .decline, .block])
        bar.show(invited)

        // Act
        bar.accept(nil)
        bar.accept(nil)
        bar.decline(nil)
        bar.block(nil)
        let pressed = (line: bar.line.stringValue, accept: bar.acceptButton.isEnabled, decline: bar.declineButton.isEnabled,
                       block: bar.blockButton.isEnabled, voiceOver: bar.accessibilityLabel())
        bar.show(invited)
        let reshown = bar.line.stringValue
        end?()
        let ended = (line: bar.line.stringValue, accept: bar.acceptButton.isEnabled, decline: bar.declineButton.isEnabled,
                     block: bar.blockButton.isEnabled, accepting: bar.isAccepting)
        bar.accept(nil)
        bar.show(StandingBarContent(line: "This room doesn't allow guests.", buttons: [.decline]))
        let refused = (line: bar.line.stringValue, accepting: bar.isAccepting)

        // Assert
        #expect(presses == 2)
        #expect(pressed.line == L10n.timelineWaitingJoin())
        #expect(!pressed.accept && !pressed.decline && !pressed.block)
        #expect(declined == 0 && blocked == 0)
        #expect(pressed.voiceOver == L10n.timelineWaitingJoin())
        #expect(reshown == L10n.timelineWaitingJoin())
        #expect(ended.line == AppCopy.invitedLine && ended.accept && ended.decline && ended.block && !ended.accepting)
        #expect(refused.line == "This room doesn't allow guests." && !refused.accepting)
    }

    /// In the composed window, with the server holding the join: the press shows "Joining…" with Accept disabled while
    /// the join waits; once the server refuses it, the bar shows the refusal's sentence with Decline only, and the
    /// waiting has ended.
    @Test func heldThenRefusedJoinShowsJoiningThenTheRefusal() async throws {
        // Arrange
        let invited = try RoomId("!inv:fabric.test")
        let joins = ["/_matrix/client/v3/rooms/!inv:fabric.test/join", "/_matrix/client/v3/join/!inv:fabric.test"]
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.invite(to: invited, name: "Members only", in: account.key)
        }
        let transport = open.scene.transport
        joins.forEach { transport.hold(.post, $0) }
        transport.answer(.get, "/_matrix/client/v3/rooms/!inv:fabric.test/state/m.room.member/@me:fabric.test", status: 404, body: #"{"errcode":"M_NOT_FOUND","error":"none"}"#)
        await open.waitUntilOwned()
        open.session.show(invited, anchor: .liveEnd, thread: .main)
        await open.scene.settle { open.window.pane.standingBar?.shown.buttons.isSuperset(of: [.accept, .decline]) == true }

        // Act
        open.window.pane.standingBar?.accept(nil)
        await open.scene.settle { joins.contains { open.scene.transport.count(.post, $0) == 1 } }
        let join = joins.first { open.scene.transport.count(.post, $0) == 1 } ?? joins[0]
        let posts = transport.paths(.post, prefix: "/_matrix/client/v3/")
        let waiting = open.window.pane.standingBar.map { (line: $0.line.stringValue, accept: $0.acceptButton.isEnabled, accepting: $0.isAccepting) }
        transport.answerOnce(.post, join, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"You are not invited to this room."}"#)
        await open.scene.settled { await open.session.standingActionsSettled() }
        await open.scene.settle { open.window.pane.standingBar?.shown.buttons == [.decline] }
        let refused = open.window.pane.standingBar.map { (line: $0.line.stringValue, shown: $0.shown.line, accepting: $0.isAccepting) }
        await open.close()

        // Assert
        #expect(posts.contains(join), "\(posts)")
        #expect(waiting?.line == L10n.timelineWaitingJoin())
        #expect(waiting?.accept == false && waiting?.accepting == true)
        #expect(refused?.accepting == false)
        #expect(refused?.line == refused?.shown)
        #expect(refused.map { $0.line != AppCopy.invitedLine && $0.line != L10n.timelineWaitingJoin() && !$0.line.isEmpty } == true)
    }

    /// A successful join can precede the next /sync by several seconds. During that time
    /// the person can already send, and their first message must appear in the conversation.
    @Test func aMessageSentAfterJoiningShowsBeforeTheNextSync() async throws {
        // Arrange
        let room = try RoomId("!paper:fabric.test")
        let photo = try MxcUri("mxc://fabric.test/press")
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.name(AppScene.me, "Noor", avatar: photo.rawValue, in: try RoomId("!room0:fabric.test"), of: account.key)
            try await scene.invite(to: room, name: "Paper exchange", in: account.key)
        }
        let transport = open.scene.transport
        let joins = ["/_matrix/client/v3/rooms/\(room.rawValue)/join", "/_matrix/client/v3/join/\(room.rawValue)"]
        joins.forEach { transport.hold(.post, $0) }
        await open.waitUntilOwned()
        open.session.open(room, origin: .pointer)
        let timeline = open.window.timeline
        await open.scene.settle {
            open.window.pane.standingBar?.shown.buttons.contains(.accept) == true && timeline.displayed.first?.id == .invitationStart
        }

        // Act
        let bar = try #require(open.window.pane.standingBar)
        bar.accept(nil)
        await open.scene.settle { joins.contains { transport.count(.post, $0) == 1 } }
        let path = try #require(joins.first { transport.count(.post, $0) == 1 })
        transport.answerOnce(.post, path, status: 200, body: #"{"room_id":"!paper:fabric.test"}"#)
        await open.scene.settled { await open.session.standingActionsSettled() }
        await open.scene.settle { bar.isHidden && open.window.pane.composer != nil && timeline.displayed.isEmpty }
        await open.scene.time.advance(by: .seconds(1))
        await open.scene.settle { timeline.drawsLoading }
        let composer = try #require(open.window.pane.composer)
        composer.textView.insertText("First proof", replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.send()
        await open.scene.settle {
            timeline.displayed.contains { if case .outgoing = $0.content { true } else { false } }
        }
        let rows = timeline.displayed
        let sender = rows.last?.placement.ownSender
        let loadingAfterSend = timeline.drawsLoading
        await open.close()

        // Assert
        #expect(sender?.label == .named(UserText("Noor")))
        #expect(sender?.avatar == photo)
        #expect(!loadingAfterSend)
        #expect(!rows.contains { $0.id == .invitationStart })
        #expect(rows.count(where: { if case .outgoing = $0.content { true } else { false } }) == 1)
    }

    /// Selecting an invitation keeps Search closed; accepting puts the keyboard in the joined conversation.
    /// The join arrives as the server reports it: the app owns the store now, so the scene cannot write it directly.
    /// A click on the invitation's row gives the list the keyboard before the row opens, as the table takes a click.
    @Test func selectingAndAcceptingAnInvitationKeepsFocusInTheConversation() async throws {
        // Arrange
        let invited = try RoomId("!sidebar-invite:example.org")
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.invite(to: invited, name: "Members only", in: account.key)
        }
        let transport = open.scene.transport
        let joins = ["/_matrix/client/v3/rooms/\(invited.rawValue)/join", "/_matrix/client/v3/join/\(invited.rawValue)"]
        joins.forEach { transport.hold(.post, $0) }
        await open.waitUntilOwned()
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        await open.scene.settle { !open.window.paneCurtainShows }
        let window = try #require(open.window.window as? ShellWindow)
        window.keyboardNavigation = { true }
        let oldComposer = try #require(open.window.pane.composer?.textView)
        try #require(window.makeFirstResponder(oldComposer))

        // Act
        window.makeFirstResponder(open.session.list.table)
        open.session.open(invited, origin: .pointer)
        await open.scene.settle { open.window.pane.standingBar?.shown.buttons.contains(.accept) == true }
        let pendingFocus = window.firstResponder === open.session.list.table
        let pendingResponder = (window.firstResponder.map { "\(type(of: $0))" } ?? "nil")
            + " old composer \(window.firstResponder === oldComposer), pane composer \(window.firstResponder === open.window.pane.composer?.textView)"
        let pendingSearch = open.window.searchField.focused || !open.window.searchField.driver.panel.isHidden
        let bar = try #require(open.window.pane.standingBar)
        try #require(window.makeFirstResponder(bar.acceptButton))
        bar.accept(nil)
        let waitingFocus = window.firstResponder === open.session.list.table
        await open.scene.settle { joins.contains { transport.count(.post, $0) == 1 } }
        let join = joins.first { transport.count(.post, $0) == 1 } ?? joins[0]
        transport.answerOnce(.post, join, status: 200, body: #"{"room_id":"!sidebar-invite:example.org"}"#)
        let member = #"{"type":"m.room.member","state_key":"@me:fabric.test","sender":"@me:fabric.test","content":{"membership":"join"},"event_id":"$joined-me:example.org","origin_server_ts":1700000300000}"#
        transport.answerOnce(
            .get, "/_matrix/client/v3/sync", status: 200,
            body: #"{"next_batch":"s-joined","rooms":{"join":{"\#(invited.rawValue)":{"state":{"events":[\#(member)]},"timeline":{"events":[]}}}}}"#)
        await open.scene.settled { await open.session.standingActionsSettled() }
        await open.scene.settle { open.window.pane.standingBar?.isHidden == true }
        let composer = open.window.pane.composer?.textView
        let acceptedFocus = composer != nil && window.firstResponder === composer
        let acceptedResponder = (window.firstResponder.map { "\(type(of: $0))" } ?? "nil")
            + "; composer \(composer == nil ? "missing" : composer!.isHiddenOrHasHiddenAncestor ? "hidden" : "drawn")"
            + ", pane standing \(open.window.pane.standing)"
        let acceptedSearch = open.window.searchField.focused || !open.window.searchField.driver.panel.isHidden
        await open.close()

        // Assert
        #expect(pendingFocus && waitingFocus, "the keyboard was in \(pendingResponder)")
        #expect(acceptedFocus, "after the join the keyboard was in \(acceptedResponder)")
        #expect(!pendingSearch && !acceptedSearch)
    }

    /// The rail shows the space only after acceptance. Closing Browse must never expose a chat with the space.
    @Test func acceptingASpaceChoosesItsListWithoutOpeningAComposer() async throws {
        let space = try RoomId("!field-trips:fabric.test")
        let create = #"{"type":"m.room.create","state_key":"","sender":"@alice:fabric.test","content":{"type":"m.space"}}"#
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.invite(to: space, name: "Field trips", extra: [create], in: account.key)
        }
        let transport = open.scene.transport
        let paths = ["/_matrix/client/v3/rooms/\(space.rawValue)/join", "/_matrix/client/v3/join/\(space.rawValue)"]
        paths.forEach { transport.hold(.post, $0) }
        await open.waitUntilOwned()
        open.session.open(space, origin: .pointer)
        await open.scene.settle { open.window.pane.standingBar?.shown.buttons.contains(.accept) == true }
        let pending = open.session.rail.displayed.contains { $0.id == space }
        open.window.pane.standingBar?.accept(nil)
        await open.scene.settle { paths.contains { transport.count(.post, $0) == 1 } }
        let join = paths.first { transport.count(.post, $0) == 1 } ?? paths[0]
        transport.answerOnce(.post, join, status: 200, body: #"{"room_id":"!field-trips:fabric.test"}"#)
        let joined = #"{"type":"m.room.member","state_key":"@me:fabric.test","sender":"@me:fabric.test","content":{"membership":"join"},"event_id":"$join:fabric.test","origin_server_ts":1700000300000}"#
        let created = #"{"type":"m.room.create","state_key":"","sender":"@alice:fabric.test","content":{"type":"m.space"},"event_id":"$create:fabric.test","origin_server_ts":1700000200000}"#
        transport.answerOnce(
            .get, "/_matrix/client/v3/sync", status: 200,
            body: #"{"next_batch":"s-joined","rooms":{"join":{"\#(space.rawValue)":{"state":{"events":[\#(created),\#(joined)]},"timeline":{"events":[]}}}}}"#)
        await open.scene.settled { await open.session.standingActionsSettled() }
        await open.scene.settle { open.session.rail.displayed.contains { $0.id == space } }
        let chosen = open.session.listModel.filter
        let shown = open.session.shownRoom
        let offered = open.session.rail.displayed.contains { $0.id == space }
        await open.close()
        #expect(!pending && offered)
        #expect(chosen == .space(space))
        #expect(shown != space)
    }

    /// The notification's Accept opens its room from a different space and keeps it selected beyond the first page.
    @Test func notificationAcceptOpensAndListsTheJoinedChannel() async throws {
        // Arrange
        let invited = try RoomId("!late-invitation:fabric.test")
        let space = try RoomId("!space:fabric.test")
        let open = try await OpenWindow.launch(rooms: 65, space: "Project", spaceChildren: [0]) { scene, account in
            try await scene.invite(to: invited, name: "Zebra", in: account.key)
        }
        let nids = try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) -> (RoomNid, Int64)? in
            guard case .interned(let nid) = try snapshot.lookup(invited), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: snapshot) else {
                return nil
            }
            return (nid, meta.membershipEpoch.value)
        }
        let (nid, epoch) = try #require(nids)
        let key = open.account.key
        let identifier = try NotificationIdentifier.ledger(account: key, storeTag: StoreTag("a1b2c3d4"), subject: .invite(room: nid, membershipEpoch: epoch))
        let activation = ActivationURL(.notification(NotificationDestination(account: key, target: .room(nid))))
        let fields = ResponseFields(identifier: identifier.rawValue, category: NotificationCategory.invite.rawValue,
                                    action: NotificationAction.accept.rawValue, reply: .none, activation: .present(activation.text))
        let join = #"/_matrix/client/v3/join/\#(invited.rawValue)"#
        let joinByID = #"/_matrix/client/v3/rooms/\#(invited.rawValue)/join"#
        for path in [join, joinByID] {
            open.scene.transport.answer(.post, path, status: 200, body: #"{"room_id":"!late-invitation:fabric.test"}"#)
        }
        await open.waitUntilOwned()
        open.session.chooseScope(.space(space))
        await open.scene.settle { open.session.list.scope.matches(.space(space)) && open.session.list.row(of: invited) != nil }
        let wasListedInSpace = open.session.list.row(of: invited) != nil

        // Act
        let outcome = await NotificationResponseDelegate(router: open.composition.router).respond(to: fields)
        await open.scene.settle {
            open.session.shownRoom == invited && open.session.list.filter.tag == nil
                && open.window.pane.standing == .composer
                && open.session.list.displayed.contains { $0.id == invited && $0.section != .invites }
        }
        let listed = open.session.list.displayed.first { $0.id == invited }
        let selected = open.session.shownRoom
        let scope = open.session.listModel.filter
        let sends = open.scene.transport.count(.post, join) + open.scene.transport.count(.post, joinByID)
        await open.close()

        // Assert
        #expect(wasListedInSpace)
        #expect(outcome == .submittedThenActivated(MembershipCommand.kind, .url(ActivationURL(.invitation(key, nid)))))
        #expect(selected == invited && scope == .all && sends == 1)
        #expect(listed?.title == .plain(UserText("Zebra")) && listed?.unreadBeyondPage == true)
    }

}
