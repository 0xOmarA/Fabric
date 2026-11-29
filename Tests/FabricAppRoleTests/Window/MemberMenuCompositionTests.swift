import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRichText
import FabricRuntime
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import FabricWork
import Foundation
import Testing

/// The member menu in the production window (DESIGN.md 3.13.5, `channel-management/026`, the audit's batch B15): a
/// right-click on a member of the details sheet's Members tab, found by the sheet window's own hit test, and the member's
/// ⋯ open the same menu for that member. It offers Message and Verify… for another person and the person page's menu
/// after them; Remove and Ban only where the room's power levels let the account do them to that member, never on the
/// user's own row; building it sends nothing; and its items do what the person page's do.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MemberMenuCompositionTests {
    /// The server state for a named invitation awaiting a recipient.
    private static let pendingInvitation = #"{"display_name":"Mara Avery","key_validity_url":"https://id.example.org/valid","public_key":"c3RhbmQ"}"#

    /// The power levels whose `users` are `users` (JSON object text).
    static func levels(_ users: String) -> SceneState {
        SceneState(type: "m.room.power_levels", content: #"{"users":\#(users)}"#)
    }

    /// Opens a room's Members tab once its power levels are read and the requested person is listed.
    static func openMembers(of open: OpenWindow, room: RoomId? = nil, waitingFor user: UserId = AppScene.alice) async throws -> DetailsSheetController {
        let room = try #require(room ?? open.rooms.first)
        try await open.showRoomWithRows(room)
        let window = open.window
        window.openConversationDetails(tab: .members)
        await open.scene.settle {
            guard let reading = window.details.facts?.capabilities.powerReading, case .known = reading else {
                return false
            }
            return window.details.feed?.shown?.groups.flatMap(\.members).contains { $0.id == user } == true
        }
        let sheet = try #require(window.details.sheet)
        window.details.sheetWindow?.layoutIfNeeded()
        sheet.members.table.layoutSubtreeIfNeeded()
        return sheet
    }

    /// The row of `user` in the Members tab.
    static func row(of user: UserId, in sheet: DetailsSheetController) throws -> Int {
        try #require(sheet.members.rows.firstIndex { if case .member(let member) = $0 { member.id == user } else { false } })
    }

    /// Cancelling an invitation by email asks the question an invitation to a Matrix ID asks, under that name (N28M-26:
    /// it was Revoke and asked nothing); a refusal restores the row's × and says why on the Members sheet.
    @Test func refusedInvitationRevocationRestoresTheRowAndUsesItsSheet() async throws {
        // Arrange
        let token = "pending-invitation"
        let invite = SceneState(
            type: "m.room.third_party_invite",
            content: Self.pendingInvitation,
            sender: AppScene.me, stateKey: token)
        let admin = Self.levels(#"{"@me:fabric.test":100}"#)
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, crowdedIn: [0], state: [0: [admin, invite]])
        await open.waitUntilOwned()
        let room = try #require(open.rooms.first)
        let path = "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.third_party_invite/\(token)"
        open.scene.transport.hold(.put, path)
        let sheet = try await Self.openMembers(of: open, waitingFor: Self.carol)
        let members = sheet.members
        await open.scene.settle { members.rows.contains {
            if case .pendingInvite(let item) = $0 { return item.id == token }
            return false
        } }
        let row = try #require(members.rows.firstIndex {
            if case .pendingInvite(let item) = $0 { return item.id == token }
            return false
        })
        members.table.scrollRowToVisible(row)
        members.table.layoutSubtreeIfNeeded()
        let cell = try #require(members.table.view(atColumn: 0, row: row, makeIfNecessary: true))
        let button = try #require(Self.descendants(of: cell).compactMap { $0 as? DetailsPillButton }.first)
        let host = try #require(open.window.details.sheetWindow)

        let startedFocused = host.makeFirstResponder(button) && host.firstResponder === button

        // Act
        button.performClick(nil)
        await open.scene.settle { open.scene.transport.count(.put, path) == 1 }
        let held = !button.isEnabled && button.label == L10n.detailsRevokingInvitation()
        let movedFocus = host.firstResponder !== button
        button.performClick(nil)
        open.scene.transport.answerOnce(.put, path, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"refused"}"#)
        await open.scene.settle { !open.scene.prompts.informations.isEmpty }
        let restored = button.isEnabled && button.label == nil && button.accessibilityLabel() == L10n.detailsRevokeInviteOf(name: "Mara Avery")
        let asked = open.scene.prompts.confirmations.map(\.message)
        let requests = open.scene.transport.count(.put, path)
        let information = open.scene.prompts.titledInformations.last
        let informedOn = open.scene.prompts.informedWindows.compactMap { $0 }.last
        await open.close()

        // Assert
        #expect(held && restored && requests == 1)
        #expect(startedFocused && movedFocus)
        #expect(asked.count == 1 && asked.first?.hasPrefix(L10n.moderationCancelInvitationQuestion(name: UserText("Mara Avery"), room: UserText("")).components(separatedBy: " to ").first ?? "") == true, "\(asked)")
        #expect(information?.first == L10n.moderationRefusedCancelInvitation(name: UserText("Mara Avery")), "\(String(describing: information))")
        #expect(information?.last?.isEmpty == false, "the refusal says no reason")
        #expect(informedOn == ObjectIdentifier(host))
    }

    /// The menu a right-click on `user`'s row opens: the sheet window's hit test at the row's middle, then the first view
    /// from it outward whose `menu(for:)` answers one, as the right mouse-down travels the responder chain.
    static func rightClickMenu(on user: UserId, in sheet: DetailsSheetController, window: NSWindow) throws -> NSMenu? {
        let table = sheet.members.table
        let rect = table.rect(ofRow: try row(of: user, in: sheet))
        let point = table.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
        let content = try #require(window.contentView)
        let hit = try #require(content.hitTest(point))
        #expect(hit.isDescendant(of: table), "the hit test at \(user)'s row reached \(hit)")
        let event = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 1))
        let chain = ([content] + descendants(of: content)).filter { hit.isDescendant(of: $0) }
        let outward = chain.sorted { inner, outer in inner.isDescendant(of: outer) && inner !== outer }
        for view in outward {
            if let menu = view.menu(for: event) {
                return menu
            }
        }
        return nil
    }

    /// Every view under `view`.
    static func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    /// The writes the account sent so far: every request that is not a read.
    static func writes(_ open: OpenWindow) -> Int {
        [HTTPMethod.post, .put, .delete].map { open.scene.transport.paths($0, prefix: "").count }.reduce(0, +)
    }

    /// The titles of `menu`'s items, a separator as "—".
    static func titles(_ menu: NSMenu?) -> [String] {
        menu?.items.map { $0.isSeparatorItem ? "—" : $0.title } ?? []
    }

    /// Chooses the current menu's named item through AppKit.
    static func choose(_ title: String, in menu: NSMenu) throws {
        let index = try #require(menu.items.firstIndex { $0.title == title })
        menu.performActionForItem(at: index)
    }

    /// An admin (100) over Alice (0): Alice's menu, by right-click and by her ⋯, starts with Message, holds Copy User ID
    /// and Block…, and ends with Remove and Ban; the user's own row offers neither Message nor Remove nor Ban; opening the
    /// menus sends nothing. Copy User ID puts Alice's ID on the window's pasteboard, Block… asks the person page's
    /// question, and Message closes the details for the conversation with her.
    @Test func anAdminsMenuOnAMemberOffersRemoveAndBanAndItsItemsAct() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [Self.levels(#"{"@me:fabric.test":100,"@alice:fabric.test":0}"#)]])
        let sheet = try await Self.openMembers(of: open)
        let window = try #require(open.window.details.sheetWindow)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("fabric-test-\(UUID().uuidString)"))
        open.window.pane.pasteboard = pasteboard
        open.scene.prompts.confirmation = .cancelled
        var presented: [(menu: NSMenu, view: NSView)] = []
        sheet.members.present = { menu, _, view in presented.append((menu, view)) }
        let writesBefore = Self.writes(open)
        let name = open.window.details.feed?.shown?.groups.flatMap(\.members).first { $0.id == AppScene.alice }?.name ?? ""

        // Act
        let alices = try Self.rightClickMenu(on: AppScene.alice, in: sheet, window: window)
        let own = try Self.rightClickMenu(on: AppScene.me, in: sheet, window: window)
        let row = try Self.row(of: AppScene.alice, in: sheet)
        sheet.members.showHover(atRow: row)
        let cell = try #require(sheet.members.table.view(atColumn: 0, row: row, makeIfNecessary: false))
        cell.layoutSubtreeIfNeeded()
        let more = try #require(Self.descendants(of: cell).compactMap { $0 as? DetailsPillButton }.first)
        let moreHit = window.contentView?.hitTest(more.convert(CGPoint(x: more.bounds.midX, y: more.bounds.midY), to: nil))
        (moreHit as? NSButton)?.performClick(nil)
        let writesAfterMenus = Self.writes(open)
        let menu = try #require(alices)
        func choose(_ title: String) {
            guard let index = menu.items.firstIndex(where: { $0.title == title }) else {
                Issue.record("no \(title) in \(Self.titles(menu))")
                return
            }
            menu.performActionForItem(at: index)
        }
        choose(L10n.detailsCopyUserID())
        await open.scene.settle { pasteboard.string(forType: .string) != nil }
        let copied = pasteboard.string(forType: .string)
        choose(L10n.detailsBlockPerson(name: UserText(name)))
        await open.scene.settle { !open.scene.prompts.confirmations.isEmpty }
        let asked = open.scene.prompts.confirmations.map(\.message)
        choose(L10n.detailsMessage())
        await open.commandsSettled()
        let sheetAfterMessage = open.window.details.sheet
        pasteboard.releaseGlobally()
        await open.close()

        // Assert
        let titles = Self.titles(alices)
        #expect(titles.first == L10n.detailsMessage(), "\(titles)")
        #expect(titles.contains(L10n.detailsCopyUserID()) && titles.contains(L10n.detailsBlockPerson(name: UserText(name))), "\(titles)")
        #expect(Array(titles.suffix(2)) == [L10n.detailsRemovePerson(), L10n.detailsBanPerson()], "\(titles)")
        #expect(moreHit === more)
        #expect(presented.map { Self.titles($0.menu) } == [titles])
        #expect(presented.first?.view === more)
        let ownTitles = Self.titles(own)
        #expect(ownTitles.contains(L10n.detailsCopyUserID()), "\(ownTitles)")
        #expect(!ownTitles.contains(L10n.detailsMessage()) && !ownTitles.contains(L10n.detailsRemovePerson()) && !ownTitles.contains(L10n.detailsBanPerson()))
        #expect(writesAfterMenus == writesBefore, "opening the menus sent \(writesAfterMenus - writesBefore) writes")
        #expect(copied == AppScene.alice.rawValue)
        #expect(!name.isEmpty)
        #expect(asked.last == L10n.detailsBlockQuestion(name: UserText(name)), "\(asked)")
        #expect(sheetAfterMessage == nil)
    }

    /// A moderator (50) over an admin Alice (100): her menu keeps Message and Copy User ID and offers no Remove and no
    /// Ban, which the room would refuse.
    @Test func aMemberAboveTheUserIsOfferedNoRemoveOrBan() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [Self.levels(#"{"@me:fabric.test":50,"@alice:fabric.test":100}"#)]])
        let sheet = try await Self.openMembers(of: open)
        let window = try #require(open.window.details.sheetWindow)

        // Act
        let titles = Self.titles(try Self.rightClickMenu(on: AppScene.alice, in: sheet, window: window))
        await open.close()

        // Assert
        #expect(titles.first == L10n.detailsMessage(), "\(titles)")
        #expect(titles.contains(L10n.detailsCopyUserID()), "\(titles)")
        #expect(!titles.contains(L10n.detailsRemovePerson()) && !titles.contains(L10n.detailsBanPerson()), "\(titles)")
        #expect(!titles.contains(L10n.detailsRoleMenu()), "no role change on a member above the user: \(titles)")
    }

    /// The titles of the Role submenu of `menu`, the checked one marked "✓".
    static func roles(_ menu: NSMenu?) -> [String]? {
        menu?.items.first { $0.title == L10n.detailsRoleMenu() }?.submenu?.items.map { $0.title + ($0.state == .on ? " ✓" : "") }
    }

    /// An admin over Alice (0): her menu offers Mention and Role › Admin, Moderator and Member (checked); the same items
    /// reach VoiceOver as her row's actions and the keyboard's Control-Return on her row; choosing Role › Moderator queues
    /// the room's power levels for the server, and Mention closes the details and puts her mention in the message box,
    /// sending no message.
    @Test func roleAndMentionRouteToTheirActsAndTheKeyboardAndVoiceOverReachTheMenu() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [Self.levels(#"{"@me:fabric.test":100,"@alice:fabric.test":0}"#)]])
        let sheet = try await Self.openMembers(of: open)
        let window = try #require(open.window.details.sheetWindow)
        var presented: [NSMenu] = []
        sheet.members.present = { menu, _, _ in presented.append(menu) }
        let row = try Self.row(of: AppScene.alice, in: sheet)

        // Act
        let menu = try #require(try Self.rightClickMenu(on: AppScene.alice, in: sheet, window: window))
        let cell = try #require(sheet.members.table.view(atColumn: 0, row: row, makeIfNecessary: true))
        let actions = cell.subviews.compactMap { $0 as? RowPressTarget }.first?.accessibilityCustomActions()?.map(\.name) ?? []
        sheet.members.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        sheet.members.table.rowView(atRow: row, makeIfNecessary: false)?.isEmphasized = true
        let key = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.control], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        sheet.members.table.keyDown(with: key)
        let roles = try #require(menu.items.first { $0.title == L10n.detailsRoleMenu() }?.submenu)
        let moderator = try #require(roles.items.firstIndex { $0.title == L10n.roomAdminRoleModerator() })
        roles.performActionForItem(at: moderator)
        try await open.scene.waitForIntent(SharedDocumentEditKind<UserDocuments>.id.rawValue, of: open.account.key, feed: open.session.surface.feed)
        let levelEdits = try await open.recordedPayloads(of: SharedDocumentEditKind<UserDocuments>.self).map(\.edit.edit)
        let told = open.scene.prompts.informations
        let questions = open.scene.prompts.confirmations.map(\.message)
        let mention = try #require(menu.items.firstIndex { $0.title == L10n.detailsMentionPerson() })
        menu.performActionForItem(at: mention)
        await open.scene.settle { open.window.details.sheet == nil }
        let mentioned = open.window.pane.composer.map { MentionExtractor.mentions(in: $0.textView.document).users }
        let sheetAfter = open.window.details.sheet
        let sends = open.scene.transport.paths(.put, prefix: "").filter { $0.contains("/send/") }
        await open.close()

        // Assert
        let titles = Self.titles(menu)
        #expect(titles.first == L10n.detailsMessage(), "\(titles)")
        let mentionAt = titles.firstIndex(of: L10n.detailsMentionPerson()) ?? .max
        let copyAt = titles.firstIndex(of: L10n.detailsCopyUserID()) ?? .min
        #expect(mentionAt + 1 == copyAt, "Mention comes just before Copy user ID: \(titles)")
        #expect(titles.firstIndex(of: L10n.detailsRoleMenu()) == copyAt + 2, "Role follows Copy user ID after a separator: \(titles)")
        #expect(Self.roles(menu) == [L10n.roomAdminRoleAdmin(), L10n.roomAdminRoleModerator(), L10n.roomAdminRoleMember() + " ✓"])
        #expect(actions.contains(L10n.detailsMentionPerson()) && actions.contains("\(L10n.detailsRoleMenu()), \(L10n.roomAdminRoleModerator())"), "\(actions)")
        #expect(actions.contains(L10n.detailsRemovePerson()) && !actions.contains(L10n.detailsRoleMenu()), "\(actions)")
        #expect(presented.map(Self.titles) == [titles])
        #expect(levelEdits == [.powerLevels(open.rooms[0], .setUser(AppScene.alice, try PowerLevel(50)), .none)], "\(levelEdits)")
        #expect(told.isEmpty, "\(told)")
        #expect(questions.isEmpty, "Moderator, below the user's own level, was asked about: \(questions)")
        #expect(mentioned == [AppScene.alice])
        #expect(sheetAfter == nil)
        #expect(sends.isEmpty, "\(sends)")
    }

    /// A moderator (50) over Alice (0): Role offers Moderator and Member, never Admin above the user's own power.
    @Test func aModeratorIsOfferedNoRoleAboveItsOwn() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [Self.levels(#"{"@me:fabric.test":50,"@alice:fabric.test":0}"#)]])
        let sheet = try await Self.openMembers(of: open)
        let window = try #require(open.window.details.sheetWindow)

        // Act
        let menu = try Self.rightClickMenu(on: AppScene.alice, in: sheet, window: window)
        await open.close()

        // Assert
        #expect(Self.roles(menu) == [L10n.roomAdminRoleModerator(), L10n.roomAdminRoleMember() + " ✓"], "\(Self.titles(menu))")
    }

    /// Carol invited by an admin: her menu offers Cancel Invitation… in place of Remove from Conversation…, and Ban….
    @Test func anInvitedPersonIsOfferedCancelInvitationInPlaceOfRemove() async throws {
        // Arrange
        let invited = SceneState(type: "m.room.member", content: #"{"membership":"invite"}"#, sender: AppScene.me, stateKey: Self.carol.rawValue)
        let open = try await OpenWindow.launch(
            rooms: 1, messages: 1, crowdedIn: [0], state: [0: [Self.levels(#"{"@me:fabric.test":100}"#), invited]])
        let sheet = try await Self.openMembers(of: open)
        let window = try #require(open.window.details.sheetWindow)
        await open.scene.settle {
            open.window.details.feed?.shown?.groups.first { $0.kind == .invited }?.members.contains { $0.id == Self.carol } == true
        }
        sheet.members.table.layoutSubtreeIfNeeded()

        // Act
        let titles = Self.titles(try Self.rightClickMenu(on: Self.carol, in: sheet, window: window))
        await open.close()

        // Assert
        #expect(titles.contains(L10n.detailsCancelInvitation()), "\(titles)")
        #expect(!titles.contains(L10n.detailsRemovePerson()), "\(titles)")
        #expect(titles.last == L10n.detailsBanPerson(), "\(titles)")
    }

    /// An invitation in one room does not turn the same person's joined row into an invitation in another room.
    /// Each destructive question names the room of the menu the user chose it from. Cancel Invitation's question carries
    /// the Reason field's line as Remove's does, and dismisses with Keep Invitation, never a second Cancel (C-324).
    @Test func moderationUsesTheMembershipAndNameOfTheMenusRoom() async throws {
        // Arrange
        let invited = SceneState(type: "m.room.member", content: #"{"membership":"invite"}"#, sender: AppScene.me, stateKey: Self.carol.rawValue)
        let admin = Self.levels(#"{"@me:fabric.test":100}"#)
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, crowdedIn: [0, 1], state: [0: [admin, invited], 1: [admin]])
        let room = try #require(open.rooms.last)
        let invitedSheet = try await Self.openMembers(of: open, waitingFor: Self.carol)
        let invitedMenu = try #require(invitedSheet.members.memberMenu?(Self.carol))
        open.scene.prompts.confirmation = .cancelled

        // Act
        try Self.choose(L10n.detailsCancelInvitation(), in: invitedMenu)
        let joinedSheet = try await Self.openMembers(of: open, room: room, waitingFor: Self.carol)
        let joinedMenu = try #require(joinedSheet.members.memberMenu?(Self.carol))
        let joinedTitles = Self.titles(joinedMenu)
        if joinedTitles.contains(L10n.detailsRemovePerson()) {
            try Self.choose(L10n.detailsRemovePerson(), in: joinedMenu)
        }
        try Self.choose(L10n.detailsBanPerson(), in: joinedMenu)
        let asked = open.scene.prompts.confirmations
        let questions = asked.map(\.message)
        await open.close()

        // Assert
        #expect(joinedTitles.contains(L10n.detailsRemovePerson()) && !joinedTitles.contains(L10n.detailsCancelInvitation()))
        #expect(questions.count == 3)
        #expect(questions.first?.contains("Room 0") == true)
        #expect(questions.dropFirst().count == 2 && questions.dropFirst().allSatisfy { $0.contains("Room 1") })
        #expect(asked.first?.cancelTitle == L10n.moderationKeepInvitation())
        #expect(asked.dropFirst().allSatisfy { $0.cancelTitle == nil })
    }

    /// In a conversation that may be encrypted, Cancel Invitation's Reason field says the reason is not encrypted, as
    /// Remove's and Ban's do (C-324).
    @Test func cancelInvitationSaysTheReasonIsNotEncrypted() {
        // Arrange
        let line = MainWindowController.reasonLine(nil)

        // Act
        let invitation = MainWindowController.question(.kick, name: UserText("Carol"), room: UserText("Room 0"), invitation: true, reasonLine: line)
        let removal = MainWindowController.question(.kick, name: UserText("Carol"), room: UserText("Room 0"), invitation: false, reasonLine: line)

        // Assert
        #expect(!line.isEmpty)
        #expect(invitation.fieldLine == line && removal.fieldLine == line)
        #expect(invitation.cancelTitle == L10n.moderationKeepInvitation())
        #expect(invitation.confirmTitle == L10n.moderationCancelInvitationConfirm())
    }

    /// Carol, whom the crowded scene room holds.
    static let carol = try! UserId("@carol:fabric.test")

    /// A held Ban removes moderation commands until the server answers. Refusal restores the joined row's actions. The
    /// test awaits the ban's request and the window's message themselves, never a scene at rest (UNSTABLE-2: the scene
    /// could rest with the held request out).
    /// A failure names every intent at the scene's rest with its step, attempts and last failure (N28L-36: after the
    /// refusal the scene once came to rest with a 2 s retry pending and no message).
    @Test func refusedBanKeepsTheMembersActualStanding() async throws {
        // Arrange
        let admin = Self.levels(#"{"@me:fabric.test":100}"#)
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, crowdedIn: [0], state: [0: [admin]])
        await open.waitUntilOwned()
        let room = try #require(open.rooms.first)
        let path = "/_matrix/client/v3/rooms/\(room.rawValue)/ban"
        open.scene.transport.hold(.post, path)
        let memberPath = "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.member/\(Self.carol.rawValue)"
        open.scene.transport.answer(.get, memberPath, status: 200, body: #"{"membership":"join"}"#)
        let sheet = try await Self.openMembers(of: open, waitingFor: Self.carol)
        let menu = try #require(sheet.members.memberMenu?(Self.carol))

        // Act
        try Self.choose(L10n.detailsBanPerson(), in: menu)
        _ = await open.scene.transport.firstWrite(under: path)
        let whilePending = Self.titles(sheet.members.memberMenu?(Self.carol))
        open.scene.transport.answerOnce(.post, path, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"refused"}"#)
        await open.scene.prompts.informations(atLeast: 1)
        let afterRefusal = Self.titles(sheet.members.memberMenu?(Self.carol))
        let intents = await open.scene.intentReport(of: open.account.key)
        await open.close()

        // Assert
        #expect(!whilePending.contains(L10n.detailsBanPerson()) && !whilePending.contains(L10n.detailsUnbanPerson()))
        #expect(afterRefusal.contains(L10n.detailsBanPerson()) && afterRefusal.contains(L10n.detailsRemovePerson()), "intents at rest: \(intents)")
        #expect(!afterRefusal.contains(L10n.detailsUnbanPerson()))
    }
}
