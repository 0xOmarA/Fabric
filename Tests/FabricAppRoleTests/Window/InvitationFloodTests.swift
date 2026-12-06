import AppKit
import FabricAPI
@testable import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// A flood of invitations has a way out (hostile-input B17), in the composed window: the invitation bar offers Block…,
/// which asks, then puts the inviter on the account's ignore list (hiding every invitation they send) and declines this
/// one; an invitation row's menu offers Decline, Block… and, while the list holds more than one invitation, Decline All
/// Invitations…, which asks with the count and declines each; a guest, who cannot ignore anyone, is offered no Block….
@MainActor
@Suite(.serialized, .scratchDirectory)
struct InvitationFloodTests {
    /// The account's ignore list's path.
    static let ignoreList = "/_matrix/client/v3/user/@me:fabric.test/account_data/m.ignored_user_list"

    /// The invitation's stripped state from `inviter`.
    static func stripped(from inviter: String, name: String) -> [String] {
        [
            #"{"type":"m.room.name","state_key":"","sender":"\#(inviter)","content":{"name":"\#(name)"}}"#,
            #"{"type":"m.room.member","state_key":"\#(AppScene.me.rawValue)","sender":"\#(inviter)","content":{"membership":"invite"}}"#,
        ]
    }

    /// Block… on the bar, confirmed: the inviter's ID is in the question, the ignore list written holds them, and the
    /// invitation is declined; the bar offers Decline, Block… and Accept in that order. Once the server takes the
    /// decline, the former conversation and its visit are restored.
    @Test func blockOnTheBarIgnoresTheInviterAndDeclines() async throws {
        // Arrange
        let room = try RoomId("!flood:evil.test")
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.invite(to: room, stripped: Self.stripped(from: "@mallory:evil.test", name: "Free stuff"), in: account.key)
        }
        let transport = open.scene.transport
        transport.answer(.get, Self.ignoreList, status: 200, body: #"{"ignored_users":{}}"#)
        transport.answer(.get, Self.ignoreList, status: 200, body: #"{"ignored_users":{"@mallory:evil.test":{}}}"#,
                         onceStarted: .put, Self.ignoreList)
        transport.answer(.put, Self.ignoreList, status: 200, body: "{}")
        transport.answer(.post, "/_matrix/client/v3/rooms/!flood:evil.test/leave", status: 200, body: "{}")
        await open.waitUntilOwned()
        let previous = try #require(open.rooms.first)
        await open.openRoom(previous)
        await open.scene.settle { open.window.history.current?.room == previous }
        await open.openRoom(room)
        await open.scene.settle { open.window.history.current?.room == room && open.window.pane.standingBar?.shown.buttons.contains(.block) == true }
        let bar = try #require(open.window.pane.standingBar)
        bar.layoutSubtreeIfNeeded()
        let buttons: [NSButton] = [bar.declineButton, bar.blockButton, bar.acceptButton]
        let order = buttons.map { $0.frame.minX }

        // Act
        bar.block(nil)
        await open.scene.settle { transport.count(.post, "/_matrix/client/v3/rooms/!flood:evil.test/leave") == 1 }
        await open.scene.settle { open.session.shownRoom == previous }
        let question = open.scene.prompts.confirmations.last
        let ignored = transport.requests(.put, Self.ignoreList).last.map { String(decoding: $0.body, as: UTF8.self) }
        let history = open.window.history
        let confirmation = open.window.toasts.showing?.label.stringValue
        await open.close()

        // Assert
        #expect(order == order.sorted())
        #expect(question?.message.contains("@mallory:evil.test") == true, "\(String(describing: question))")
        #expect(ignored?.contains("@mallory:evil.test") == true, "\(ignored ?? "")")
        #expect(transport.count(.post, "/_matrix/client/v3/rooms/!flood:evil.test/leave") == 1)
        #expect(history.current?.room == previous && !history.entries.contains { $0.room == room })
        #expect(confirmation == "Invitation declined")
    }

    /// A refused block keeps the invitation, and the actions after each stage issue only the chosen command.
    @Test(arguments: [false, true])
    func refusedBlockDoesNotDeclineTheInvitation(retryBlock: Bool) async throws {
        // Arrange
        let inviter = "@river:example.org"
        let room = try RoomId("!blocked-invite:example.org")
        let declinePath = "/_matrix/client/v3/rooms/\(room.rawValue)/leave"
        let refusal = #"{"errcode":"M_FORBIDDEN","error":"No permission"}"#
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.invite(to: room, stripped: Self.stripped(from: inviter, name: "Garden Club"), in: account.key)
        }
        let transport = open.scene.transport
        transport.answer(.get, Self.ignoreList, status: 200, body: #"{"ignored_users":{}}"#)
        transport.answer(.put, Self.ignoreList, status: 403, body: refusal)
        transport.answer(.post, declinePath, status: retryBlock ? 403 : 200, body: retryBlock ? refusal : "{}")
        Self.answerInvitationMembership(in: transport, room: room)
        await open.waitUntilOwned()
        await open.openRoom(room)
        await open.scene.settle { open.window.pane.standingBar?.shown.buttons.contains(.block) == true }
        let bar = try #require(open.window.pane.standingBar)

        // Act
        bar.block(nil)
        await open.scene.settle { bar.shown.buttons.contains(.declineWithoutBlocking) }
        let beforeChoice = (transport.count(.put, Self.ignoreList), transport.count(.post, declinePath))
        let blockRefusal = bar.shown
        let keepsInvitation = open.session.list.displayed.contains { $0.id == room && $0.section == .invites }
        let footerRepeatedTheRefusal = open.session.health.tiers.lines.contains {
            if case .changeNotSaved(let change) = $0 { return change.setting == .blockedPeople }
            return false
        }
        let title = retryBlock ? "Try Again" : "Decline Without Blocking"
        let action = try #require(bar.subviews.compactMap { $0 as? NSButton }.first { !$0.isHidden && $0.title == title })
        var declineRefusal: StandingBarContent?
        if retryBlock {
            transport.answer(.get, Self.ignoreList, status: 200, body: #"{"ignored_users":{"\#(inviter)":{}}}"#,
                             onceStarted: .put, Self.ignoreList)
            transport.answer(.put, Self.ignoreList, status: 200, body: "{}")
        }
        action.performClick(nil)
        await open.scene.settle { transport.count(.post, declinePath) == 1 }
        if retryBlock {
            await open.scene.settle { bar.shown.buttons == [.retryDecline] }
            declineRefusal = bar.shown
            transport.answer(.post, declinePath, status: 200, body: "{}")
            let retry = try #require(bar.subviews.compactMap { $0 as? NSButton }.first { !$0.isHidden && $0.title == "Retry Decline" })
            retry.performClick(nil)
            await open.scene.settle { transport.count(.post, declinePath) == 2 }
        }
        let afterChoice = (transport.count(.put, Self.ignoreList), transport.count(.post, declinePath))
        await open.close()

        // Assert
        #expect(beforeChoice == (1, 0) && keepsInvitation)
        #expect(blockRefusal.buttons == [.retryBlock, .declineWithoutBlocking] && blockRefusal.line.contains(inviter))
        #expect(!footerRepeatedTheRefusal)
        if retryBlock {
            #expect(declineRefusal?.buttons == [.retryDecline] && declineRefusal?.line.contains("Blocked \(inviter)") == true)
            #expect(afterChoice == (2, 2))
        } else {
            #expect(afterChoice == (1, 1))
        }
    }

    /// A block the server keeps failing (500 each time, which the queue sends again) says after a while that it is taking
    /// longer and that Fabric keeps trying, never that the server has not answered, since it answered with an error each
    /// time (N28M-10), and offers Decline Without Blocking,
    /// which declines alone (V3N-9: "Blocking @moss…" stayed with its clock and nothing to do after 23 attempts in 20 s).
    @Test func aBlockTheServerDoesNotAnswerOffersToDeclineWithoutIt() async throws {
        // Arrange
        let inviter = "@moss:example.org"
        let room = try RoomId("!slow-block:example.org")
        let declinePath = "/_matrix/client/v3/rooms/\(room.rawValue)/leave"
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.invite(to: room, stripped: Self.stripped(from: inviter, name: "Garden Club"), in: account.key)
        }
        let transport = open.scene.transport
        transport.answer(.get, Self.ignoreList, status: 200, body: #"{"ignored_users":{}}"#)
        transport.answer(.put, Self.ignoreList, status: 500, body: #"{"errcode":"M_UNKNOWN","error":"Internal server error"}"#)
        transport.answer(.post, declinePath, status: 200, body: "{}")
        Self.answerInvitationMembership(in: transport, room: room)
        await open.waitUntilOwned()
        await open.openRoom(room)
        await open.scene.settle { open.window.pane.standingBar?.shown.buttons.contains(.block) == true }
        let bar = try #require(open.window.pane.standingBar)

        // Act
        bar.block(nil)
        await open.scene.settle { transport.count(.put, Self.ignoreList) >= 1 }
        let early = bar.shown
        await open.scene.time.advance(by: .seconds(9))
        await open.scene.settle { bar.shown.buttons.contains(.declineWithoutBlocking) }
        let slow = bar.shown
        let action = try #require(bar.subviews.compactMap { $0 as? NSButton }.first { !$0.isHidden && $0.title == "Decline Without Blocking" })
        action.performClick(nil)
        await open.scene.settle { transport.count(.post, declinePath) == 1 }
        let declines = transport.count(.post, declinePath)
        await open.close()

        // Assert
        #expect(early.buttons.isEmpty && early.pending, "\(early)")
        #expect(slow.buttons == [.declineWithoutBlocking] && slow.line.contains(inviter) && slow.line.contains("Fabric keeps trying")
                && !slow.line.contains("hasn’t answered"), "\(slow)")
        #expect(declines == 1)
    }

    /// Block… answered Cancel writes nothing and declines nothing.
    @Test func blockCancelledDoesNothing() async throws {
        // Arrange
        let room = try RoomId("!flood:evil.test")
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.invite(to: room, stripped: Self.stripped(from: "@mallory:evil.test", name: "Free stuff"), in: account.key)
        }
        await open.waitUntilOwned()
        await open.openRoom(room)
        await open.scene.settle { open.window.pane.standingBar?.shown.buttons.contains(.block) == true }
        open.scene.prompts.confirmation = .cancelled

        // Act
        open.window.pane.standingBar?.block(nil)
        await open.scene.settled { await open.session.standingActionsSettled() }
        let rest = await open.scene.rest()
        let writes = open.scene.transport.count(.put, Self.ignoreList) + open.scene.transport.count(.post, "/_matrix/client/v3/rooms/!flood:evil.test/leave")
        await open.close()

        // Assert
        #expect(rest == .resting)
        #expect(writes == 0)
    }

    /// A guest cannot ignore anyone: its invitation bar offers Decline and Accept only.
    @Test func aGuestIsOfferedNoBlock() async throws {
        // Arrange
        let room = try RoomId("!flood:evil.test")
        let open = try await OpenWindow.launch(rooms: 1, access: .guest) { scene, account in
            try await scene.invite(to: room, stripped: Self.stripped(from: "@mallory:evil.test", name: "Free stuff"), in: account.key)
        }
        await open.waitUntilOwned()

        // Act
        await open.openRoom(room)
        await open.scene.settle { open.window.pane.standingBar?.shown.buttons.contains(.accept) == true }
        let buttons = open.window.pane.standingBar?.shown.buttons
        await open.close()

        // Assert
        #expect(buttons == Set<StandingBarButton>([.accept, .decline]))
    }

    /// Three invitations from Mallory, a request to join and an invitation from an ignored user: an invitation row's
    /// menu holds Decline, Block… and Decline All Invitations…, which are also the row's VoiceOver actions; Decline All
    /// asks first with the count of the three listed invitations, and only after Decline All are those three declined:
    /// the request to join and the hidden invitation are never touched. Cancel sends nothing.
    @Test func declineAllDeclinesTheListedInvitationsAndNothingElse() async throws {
        // Arrange
        let rooms = try (0..<3).map { try RoomId("!flood\($0):evil.test") }
        let request = try RoomId("!asked:fabric.test")
        let hidden = try RoomId("!hidden:evil.test")
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            for (index, room) in rooms.enumerated() {
                try await scene.invite(to: room, stripped: Self.stripped(from: "@mallory:evil.test", name: "Free stuff \(index)"), in: account.key)
            }
            try await scene.knock(on: request, in: account.key)
            try await scene.invite(to: hidden, stripped: Self.stripped(from: "@spam:evil.test", name: "Hidden"), in: account.key)
            try await scene.syncGlobalAccountData(type: "m.ignored_user_list", content: #"{"ignored_users":{"@spam:evil.test":{}}}"#, in: account.key)
        }
        let transport = open.scene.transport
        for room in rooms + [request, hidden] {
            transport.answer(.post, "/_matrix/client/v3/rooms/\(room.rawValue)/leave", status: 200, body: "{}")
        }
        await open.waitUntilOwned()
        let list = open.session.list
        await open.scene.settle { list.displayed.filter { $0.section == .invites && $0.standing != .knocked }.count == 3 }
        let item = try #require(list.displayed.first { $0.id == rooms[0] })
        let menu = open.window.sidebarMenu(for: .room(item, in: .invitations))
        let titles = menu?.items.filter { !$0.isSeparatorItem }.map(\.title) ?? []
        let spoken: [String] = RoomListViewController.customActions(of: menu)?.map { $0.name } ?? []
        let declineAll = menu?.items.first { $0.title == L10n.cardDeclineAllInvitations() }
        let leaves = { (room: RoomId) in transport.count(.post, "/_matrix/client/v3/rooms/\(room.rawValue)/leave") }

        // Act
        open.scene.prompts.confirmation = .cancelled
        if let declineAll, let action = declineAll.action {
            NSApp.sendAction(action, to: declineAll.target, from: declineAll)
        }
        await open.scene.settled { await open.session.standingActionsSettled() }
        let afterCancel = (rooms + [request, hidden]).map(leaves)
        open.scene.prompts.confirmation = .confirmed
        if let declineAll, let action = declineAll.action {
            NSApp.sendAction(action, to: declineAll.target, from: declineAll)
        }
        await open.scene.settled { await open.session.standingActionsSettled() }
        await open.scene.settle { rooms.allSatisfy { leaves($0) == 1 } }
        let question = open.scene.prompts.confirmations.last
        let afterConfirm = (rooms + [request, hidden]).map(leaves)
        await open.close()

        // Assert
        #expect(titles == [AppCopy.declineInvite, L10n.invitationBlock(), L10n.cardDeclineAllInvitations()])
        #expect(spoken == titles)
        #expect(afterCancel == [0, 0, 0, 0, 0])
        #expect(question?.message == L10n.invitationsDeclineAllQuestion(count: 3))
        #expect(question?.defaultButton == .cancel)
        #expect(afterConfirm == [1, 1, 1, 0, 0])
    }

    /// A command left in a previously valid menu explains why the smaller current list can no longer use it.
    @Test func declineAllExplainsWhenTheInvitationListShrinksBeforeThePress() async throws {
        // Arrange
        let first = try RoomId("!first-invite:example.org")
        let second = try RoomId("!second-invite:example.org")
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            for room in [first, second] {
                try await scene.invite(to: room, stripped: Self.stripped(from: "@river:example.org", name: "Garden Club"), in: account.key)
            }
        }
        await open.waitUntilOwned()
        await open.scene.settle { open.session.list.displayed.filter { $0.section == .invites }.count == 2 }
        let item = try #require(open.session.list.displayed.first { $0.id == first })
        let menu = try #require(open.window.sidebarMenu(for: .room(item, in: .invitations)))
        let bulk = try #require(menu.items.first { $0.title == L10n.cardDeclineAllInvitations() })
        let action = try #require(bulk.action)

        // Act
        Self.answerInvitationSync(in: open.scene, room: second, stripped: nil)
        await open.scene.settle { open.session.list.displayed.filter { $0.section == .invites }.count == 1 }
        NSApp.sendAction(action, to: bulk.target, from: bulk)
        await open.scene.settled { await open.session.standingActionsSettled() }
        let messages = open.scene.prompts.informations
        let confirmations = open.scene.prompts.confirmations
        let declines = open.scene.transport.count(.post, "/_matrix/client/v3/rooms/\(first.rawValue)/leave")
        await open.close()

        // Assert
        #expect(messages == ["Your invitations changed. Fewer than two remain."])
        #expect(confirmations.isEmpty && declines == 0)
    }

    /// A decline the server refuses for good during Decline All keeps the invitation in the list with its refused mark and
    /// says so once, also when the server then refuses the copy's read of its own membership, as a real server does for
    /// a room the account is only invited to, with 403 or with 404 (N28L-9, C-266: on 404 the invitation vanished with no
    /// mark while the server still held it). The two declines the server accepted leave by sync, as they do on a real server. Fails if the refused
    /// invitation leaves the list, loses its mark, or no summary is said.
    @Test(arguments: [403, 404])
    func aRefusedDeclineKeepsItsInvitationWhenTheMembershipCannotBeRead(readStatus: Int) async throws {
        // Arrange
        let rooms = try (0..<3).map { try RoomId("!kept-decline\($0):example.org") }
        let failed = try checked(1, of: rooms, "the three invitations")
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            for room in rooms {
                try await scene.invite(to: room, stripped: Self.stripped(from: "@river:example.org", name: "Garden Club"), in: account.key)
            }
        }
        let transport = open.scene.transport
        let path = { (room: RoomId) in "/_matrix/client/v3/rooms/\(room.rawValue)/leave" }
        for room in rooms { transport.answer(.post, path(room), status: 200, body: "{}") }
        transport.answer(.post, path(failed), status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"You cannot leave this room."}"#)
        let member = "/_matrix/client/v3/rooms/\(failed.rawValue)/state/m.room.member/\(AppScene.me.rawValue)"
        let refusedRead = readStatus == 404 ? #"{"errcode":"M_NOT_FOUND","error":"Event not found."}"# : #"{"errcode":"M_FORBIDDEN","error":"User not in room."}"#
        transport.answer(.get, member, status: readStatus, body: refusedRead)
        open.scene.prompts.holds = true
        await open.waitUntilOwned()
        await open.scene.settle { open.session.list.displayed.filter { $0.section == .invites }.count == 3 }

        // Act
        open.session.declineAllInvitations()
        let confirmation = L10n.invitationsDeclineAllQuestion(count: 3)
        await open.scene.settle { !open.scene.prompts.open(confirmation).isEmpty }
        try #require(open.scene.prompts.open(confirmation).first).answer(.confirmed)
        let summary = "Fabric couldn’t decline one invitation."
        await open.scene.settle { !open.scene.prompts.open(summary).isEmpty }
        await open.scene.settled { await open.session.standingActionsSettled() }
        for room in rooms where room != failed {
            Self.answerInvitationSync(in: open.scene, room: room, stripped: nil)
        }
        await open.scene.settle { !open.session.list.displayed.contains { $0.section == .invites && $0.id != failed } }
        let listed = open.session.list.displayed.filter { $0.section == .invites }.map(\.id)
        let rowIndex = open.session.list.row(of: failed)
        let row = rowIndex.flatMap { open.session.list.table.rowView(atRow: $0, makeIfNecessary: true) as? RoomListRowView }
        let said = open.scene.prompts.open(summary).count
        let reads = transport.count(.get, member)
        let leaves = rooms.map { transport.count(.post, path($0)) }
        await open.close()

        // Assert
        #expect(listed == [failed], "\(listed); own member reads of the refused room \(reads); leaves sent \(leaves)")
        #expect(row?.invitationDeclineStatus == .refused)
        #expect(said == 1)
    }

    /// The failed member of a batch retains its row and only that invitation is retried.
    @Test(arguments: [false, true])
    func retriesOnlyTheInvitationsThatTheBatchCouldNotDecline(useSummary: Bool) async throws {
        // Arrange
        let rooms = try (0..<3).map { try RoomId("!bulk-decline\($0):example.org") }
        let failed = try checked(1, of: rooms, "the three invitations")
        let new = try RoomId("!new-invite:example.org")
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            for room in rooms {
                try await scene.invite(to: room, stripped: Self.stripped(from: "@river:example.org", name: "Garden Club"), in: account.key)
            }
        }
        let transport = open.scene.transport
        let path = { (room: RoomId) in "/_matrix/client/v3/rooms/\(room.rawValue)/leave" }
        for room in rooms + [new] { transport.answer(.post, path(room), status: 200, body: "{}") }
        transport.answer(.post, path(failed), status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"No permission"}"#)
        Self.answerInvitationMembership(in: transport, room: failed)
        open.scene.prompts.holds = true
        await open.waitUntilOwned()
        let previous = try #require(open.rooms.first)
        let window = open.window
        open.session.open(previous, origin: .keyboard)
        await open.scene.settle { window.history.current?.room == previous }
        open.session.open(failed, origin: .keyboard)
        await open.scene.settle {
            window.history.current?.room == failed && open.session.list.displayed.filter { $0.section == .invites }.count == 3
        }

        // Act
        let confirmation = L10n.invitationsDeclineAllQuestion(count: 3)
        open.session.declineAllInvitations()
        await open.scene.settle { !open.scene.prompts.open(confirmation).isEmpty }
        let confirm = try #require(open.scene.prompts.open(confirmation).first)
        confirm.answer(.confirmed)
        let summary = "Fabric couldn’t decline one invitation."
        await open.scene.settle { !open.scene.prompts.open(summary).isEmpty }
        let retry = try #require(open.scene.prompts.open(summary).first)
        let rowIndex = try #require(open.session.list.row(of: failed))
        let row = try #require(open.session.list.table.rowView(atRow: rowIndex, makeIfNecessary: true) as? RoomListRowView)
        let keptMark = row.invitationDeclineStatus == .refused && row.trailingMarks.contains(.degraded)
        let keptStanding = open.window.pane.standingBar?.shown.refusal == true
        let offers = open.scene.prompts.retryOffers
        let sent = rooms.map { transport.count(.post, path($0)) }
        Self.answerInvitationSync(in: open.scene, room: new, stripped: Self.stripped(from: "@river:example.org", name: "New Garden Club"))
        await open.scene.settle { open.session.list.displayed.contains { $0.id == new && $0.section == .invites } }
        transport.answer(.post, path(failed), status: 200, body: "{}")
        if useSummary {
            retry.answer(.confirmed)
        } else {
            retry.answer(.cancelled)
            window.pane.standingBar?.decline(nil)
        }
        await open.scene.settle { transport.count(.post, path(failed)) == 2 }
        await open.scene.settled { await open.session.standingActionsSettled() }
        await open.scene.settle { open.session.shownRoom == previous }
        let after = (rooms + [new]).map { transport.count(.post, path($0)) }
        let shown = open.session.shownRoom
        let history = open.window.history
        let confirmationAfterRetry = open.window.toasts.showing?.label.stringValue
        await open.close()

        // Assert
        #expect(sent == [1, 1, 1] && keptMark && keptStanding)
        #expect(offers == [summary])
        #expect(after == [1, 2, 1, 0])
        #expect(shown == previous && history.current?.room == previous && !history.entries.contains { $0.room == failed })
        #expect(confirmationAfterRetry == "Invitation declined")
    }

    /// A refusing server still reports the invitation when the membership command verifies its state.
    private static func answerInvitationMembership(in transport: HeldTransport, room: RoomId) {
        let path = "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.member/\(AppScene.me.rawValue)"
        transport.answer(.get, path, status: 200, body: #"{"membership":"invite"}"#)
    }

    /// Sends a live invitation or departure through the owner instead of taking its store lease from the test.
    private static func answerInvitationSync(in scene: AppScene, room: RoomId, stripped: [String]?) {
        let response: String
        if let stripped {
            response = #"{"next_batch":"invite-arrived","rooms":{"invite":{"\#(room.rawValue)":{"invite_state":{"events":[\#(stripped.joined(separator: ","))]}}}}}"#
        } else {
            let user = AppScene.me.rawValue
            let event = #"{"event_id":"$remote-leave:example.org","type":"m.room.member","state_key":"\#(user)","sender":"\#(user)","origin_server_ts":1700000300000,"content":{"membership":"leave"},"unsigned":{"prev_content":{"membership":"invite"}}}"#
            response = #"{"next_batch":"invite-withdrawn","rooms":{"leave":{"\#(room.rawValue)":{"timeline":{"events":[\#(event)],"limited":false}}}}}"#
        }
        scene.transport.answerOnce(.get, "/_matrix/client/v3/sync", status: 200, body: response)
    }

    /// An invitation whose stripped state names no inviter offers nothing to block: its bar has Decline and Accept, and
    /// its row's menu has no Block….
    @Test func anInvitationNamingNoInviterOffersNoBlock() async throws {
        // Arrange
        let room = try RoomId("!nameless:evil.test")
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.invite(
                to: room, stripped: [#"{"type":"m.room.name","state_key":"","sender":"@mallory:evil.test","content":{"name":"No one"}}"#], in: account.key)
        }
        await open.waitUntilOwned()
        let list = open.session.list
        await open.scene.settle { list.displayed.contains { $0.id == room } }

        // Act
        await open.openRoom(room)
        await open.scene.settle { open.window.pane.standingBar?.shown.buttons.contains(.accept) == true }
        let buttons = open.window.pane.standingBar?.shown.buttons
        let item = try #require(list.displayed.first { $0.id == room })
        let titles = open.window.sidebarMenu(for: .room(item, in: .invitations))?.items.map(\.title) ?? []
        await open.close()

        // Assert
        #expect(buttons == Set<StandingBarButton>([.accept, .decline]))
        #expect(!titles.contains(L10n.invitationBlock()))
    }
}
