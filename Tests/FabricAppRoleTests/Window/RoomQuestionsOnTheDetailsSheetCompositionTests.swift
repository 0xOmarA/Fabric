import AppKit
import FabricAPI
import FabricAccount
@testable import FabricAppRole
import FabricCore
import FabricStrings
import FabricTestScratchTesting
@testable import FabricUI
import Foundation
import Testing

/// Room Settings' questions open on the details sheet they belong to (row B11, 2026-11-17): a sheet begun on the main
/// window while the details sheet is attached to it waits in AppKit's queue behind the details and comes up only after
/// they close, one question after another. Each question of the window's cards (Permissions' Edit, Roles' Add, the
/// published address's Edit, an alternative's Remove, Block a Server… and its confirmation, an allowed server's Remove,
/// Remove Policy Server…, Upgrade, the member menu's Remove and Ban, and Server Administration's Suspend on its own sheet
/// over the details) is asked on the details sheet, or on the sheet on top of it. Unblock asks nothing (it writes at
/// once), and Set… opens a sheet of its own over the details (`openPolicyServerSheet`). Each check counts the questions
/// a press asked, so a press that asked nothing fails rather than passing on the question before it.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomQuestionsOnTheDetailsSheetCompositionTests {
    @Test func editLinksInAboutOpenTheirEditorsInOnePress() async throws {
        let levels = ServerACLCardsCompositionTests.levels(#"{"@me:fabric.test":100}"#)
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [levels]])
        let room = open.rooms[0]
        try await open.showRoomWithRows(room)
        open.window.openConversationDetails()
        await open.scene.settle { open.window.details.sheet != nil }
        let sheet = try #require(open.window.details.sheet)
        let tab = try #require(sheet.settings as? RoomSettingsTabController)
        for action in [DetailsCommand.editTopic, .editName] {
            sheet.select(.about)
            open.window.handleDetails(action, room: room)
            let edit = try #require(tab.editSheet as? SettingsEditSheet)
            #expect(sheet.selectedTab == .about)
            #expect(edit.kind == (action == .editName ? .name : .topic))
            open.window.handleDetails(action, room: room)
            #expect(tab.editSheet === edit)
            edit.onCancel?()
            #expect(tab.editSheet == nil)
            #expect(sheet.selectedTab == .about)
        }
        await open.close()
    }

    /// Whether `press` asked at least one question and every question it asked was begun on the details sheet of `open`:
    /// false for a press that asked nothing, so a question that went missing never passes on the one asked before it.
    static func asksOnTheDetails(_ open: OpenWindow, _ press: () throws -> Void) rethrows -> Bool {
        let before = open.scene.prompts.askedOn.count
        try press()
        let asked = open.scene.prompts.askedOn.dropFirst(before)
        guard let details = open.window.details.sheetWindow, !asked.isEmpty else {
            return false
        }
        return asked.allSatisfy { $0 === details }
    }

    /// Presses the button titled `title` of the card titled `card` in `tab`.
    static func press(_ title: String, in card: String, of tab: RoomSettingsTabController) throws {
        let found = try #require(ServerACLCardsCompositionTests.card(card, in: tab), "no card \(card)")
        let button = try #require(ServerACLCardsCompositionTests.button(title, in: found), "no \(title) in \(card)")
        button.performClick(nil)
    }

    /// Permissions' Edit, Roles' Add, the published address's Edit and an alternative's Remove each ask on the details
    /// sheet while it is open. Each card loads on its own, so the test waits for all three.
    @Test func thePermissionsRolesAndAddressesQuestionsAskOnTheDetails() async throws {
        // Arrange
        let alias = SceneState(type: "m.room.canonical_alias", content: ##"{"alias":"#main:fabric.test","alt_aliases":["#other:fabric.test"]}"##)
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [ServerACLCardsCompositionTests.levels(#"{"@me:fabric.test":100}"#), alias]])
        let tab = try await ServerACLCardsCompositionTests.openSettings(of: open, until: L10n.roomAdminAddressesTitle())
        await open.scene.settle {
            [L10n.roomAdminPermissionsTitle(), L10n.roomAdminRolesTitle()].allSatisfy { ServerACLCardsCompositionTests.card($0, in: tab) != nil }
        }
        open.scene.prompts.confirmation = .cancelled

        // Act
        var asked: [String: Bool] = [:]
        asked["permission"] = try Self.asksOnTheDetails(open) { try Self.press(FormsCopy.editPermissions, in: L10n.roomAdminPermissionsTitle(), of: tab) }
        asked["role"] = try Self.asksOnTheDetails(open) { try Self.press(L10n.roomAdminAddRole(), in: L10n.roomAdminRolesTitle(), of: tab) }
        asked["address"] = try Self.asksOnTheDetails(open) { try Self.press(FormsCopy.edit, in: L10n.roomAdminAddressesTitle(), of: tab) }
        asked["alternative"] = try Self.asksOnTheDetails(open) { try Self.press(L10n.roomAdminRemove(), in: L10n.roomAdminAddressesTitle(), of: tab) }
        let detailsOpen = open.window.details.sheetWindow != nil
        await open.close()

        // Assert
        #expect(detailsOpen)
        #expect(asked == ["permission": true, "role": true, "address": true, "alternative": true], "\(asked)")
    }

    /// All ten policies share a compact card with one Edit Permissions… action, its last row, under the section's heading
    /// as every administration card stands (N28L-28: the heading was drawn inside this card alone), and the two levels
    /// remain in the Mixed row's help.
    @Test func permissionOverviewShowsTenMeasuredPoliciesAndOneEdit() async throws {
        // Arrange
        let levels = SceneState(
            type: "m.room.power_levels",
            content: #"{"users":{"@me:fabric.test":100},"events":{"m.room.name":50,"m.room.avatar":0}}"#)
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [levels]])
        let tab = try await ServerACLCardsCompositionTests.openSettings(of: open, until: L10n.roomAdminPermissionsTitle())
        let card = try #require(ServerACLCardsCompositionTests.card(L10n.roomAdminPermissionsTitle(), in: tab))

        // Act
        tab.view.layoutSubtreeIfNeeded()
        let list = try #require(card.subviews.compactMap { $0 as? NSStackView }.first)
        let rows = list.arrangedSubviews.filter { $0.accessibilityLabel()?.isEmpty == false && $0.accessibilityLabel() != FormsCopy.editPermissions }
        let inCard = ServerACLCardsCompositionTests.words(in: card)
        let section = tab.appendix.flatMap { [$0] + ServerACLCardsCompositionTests.descendants(of: $0) }.compactMap { $0 as? NSStackView }
            .first { $0.arrangedSubviews.contains { $0 === card } }
        let aboveCard = section.map { stack in
            stack.arrangedSubviews.filter { $0 !== card }.flatMap { [($0 as? NSTextField)?.stringValue].compactMap(\.self) + ServerACLCardsCompositionTests.words(in: $0) }
        } ?? []
        let mixed = rows.first { $0.accessibilityLabel()?.hasPrefix(FormsCopy.permissionNameAndPhoto) == true }
        let edits = MemberMenuCompositionTests.descendants(of: card).compactMap { $0 as? NSButton }.filter { $0.title == FormsCopy.editPermissions }
        let startsOnDetails = Self.asksOnTheDetails(open) { edits.first?.performClick(nil) }
        let offered = open.scene.prompts.optionQuestions.last
        await open.close()

        // Assert
        #expect(rows.count == 10 && rows.allSatisfy { $0.frame.height == 28 })
        #expect(rows.contains { $0.accessibilityLabel()?.hasPrefix(FormsCopy.permissionDefaultRole) == true })
        #expect(mixed?.accessibilityLabel()?.contains("Mixed") == true)
        #expect(mixed?.toolTip?.contains("Name:") == true && mixed?.toolTip?.contains("Photo:") == true)
        #expect(edits.count == 1 && startsOnDetails)
        #expect(!inCard.contains(L10n.roomAdminPermissionsTitle()), "the card draws its heading inside: \(inCard)")
        #expect(aboveCard.contains(L10n.roomAdminPermissionsTitle()), "no heading above the card")
        #expect(offered?.question.chooserWidth == 520 && offered?.options.contains(L10n.roomAdminSendMessages()) == true)
    }

    /// A room search offers joined members who can receive a new role and retains full IDs for look-alikes.
    @Test func roleSearchUsesTheCurrentRoomAndEligibility() async throws {
        // Arrange
        let me = AppScene.me
        let alex = try UserId("@alex:example.org")
        let other = try UserId("@alex:example.net")
        let invited = try UserId("@invite:example.org")
        let elevated = try UserId("@already:example.org")
        let levels = SceneState(
            type: "m.room.power_levels", content: #"{"users":{"@me:fabric.test":100,"@already:example.org":50}}"#)
        let scene = [
            levels, Self.namedMember(alex, called: "Sam"), Self.namedMember(other, called: "Sam"),
            Self.namedMember(invited, called: "Sam", membership: "invite"), Self.namedMember(elevated, called: "Sam"),
        ]
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: scene])
        let room = try #require(open.rooms.first)
        let readers = open.session.surface.readers

        // Act
        let names = await MainWindowController.roleMemberMatches("Sam", room: room, account: me, readers: readers)
        let exact = await MainWindowController.roleMemberMatches(other.rawValue, room: room, account: me, readers: readers)
        await open.close()

        // Assert
        #expect(Set(names?.map(\.user) ?? []) == [alex, other])
        #expect(names?.allSatisfy { $0.name == "Sam" && $0.showsUserID } == true, "\(names?.map { "\($0.name ?? "nil") \($0.showsUserID)" } ?? [])")
        #expect(exact?.map(\.user) == [other])
    }

    /// A member's saved name and state in the test room.
    private static func namedMember(_ id: UserId, called name: String, membership: String = "join") -> SceneState {
        SceneState(type: "m.room.member", content: #"{"membership":"\#(membership)","displayname":"\#(name)"}"#, sender: id, stateKey: id.rawValue)
    }

    /// Block a Server…'s name question and its confirmation, an allowed server's Remove, and Remove Policy Server… each
    /// ask on the details sheet while it is open.
    @Test func theServerListAndPolicyQuestionsAskOnTheDetails() async throws {
        // Arrange
        let bot = try UserId("@bot:policy.example")
        let joined = SceneState(type: "m.room.member", content: #"{"membership":"join"}"#, sender: bot, stateKey: bot.rawValue)
        let acl = SceneState(type: "m.room.server_acl", content: #"{"allow":["*","other.example"],"deny":[]}"#)
        let policy = SceneState(type: "m.room.policy", content: #"{"via":"policy.example","public_keys":{"ed25519":"KEY"}}"#)
        let open = try await OpenWindow.launch(
            rooms: 1, messages: 1, state: [0: [ServerACLCardsCompositionTests.levels(#"{"@me:fabric.test":100}"#), joined, acl, policy]]
        ) { scene, account in
            try await scene.recordFacts(versions: ["v1.18"], capabilities: #"{"capabilities":{}}"#, of: account.key)
        }
        let tab = try await ServerACLCardsCompositionTests.openSettings(of: open, until: L10n.roomAdminPolicyTitle())
        await open.scene.settle { ServerACLCardsCompositionTests.card(L10n.roomAdminBlockedServersTitle(), in: tab) != nil }
        open.scene.prompts.confirmation = .cancelled
        open.scene.prompts.textAnswer = "evil.example"

        // Act
        let before = open.scene.prompts.askedOn.count
        try Self.press(L10n.roomAdminBlockServer(), in: L10n.roomAdminBlockedServersTitle(), of: tab)
        let blockQuestions = open.scene.prompts.askedOn.dropFirst(before).map { $0 === open.window.details.sheetWindow }
        let blockAsked = open.scene.prompts.confirmations.last?.message
        let allowedRows = try #require(ServerACLCardsCompositionTests.card(L10n.roomAdminBlockedServersTitle(), in: tab))
        let removes = MemberMenuCompositionTests.descendants(of: allowedRows).compactMap { $0 as? NSButton }.filter { $0.title == L10n.roomAdminRemove() }
        let allowedAsked = Self.asksOnTheDetails(open) { removes.last?.performClick(nil) }
        let policyAsked = try Self.asksOnTheDetails(open) { try Self.press(L10n.roomAdminPolicyRemove(), in: L10n.roomAdminPolicyTitle(), of: tab) }
        await open.close()

        // Assert
        #expect(blockQuestions == [true, true], "\(blockQuestions)")
        #expect(blockAsked == L10n.roomAdminBlockQuestion(server: "evil.example"))
        #expect(removes.count == 2)
        #expect(allowedAsked)
        #expect(policyAsked)
    }

    /// Unblock asks nothing (it writes at once), and Set… opens its sheet on the details sheet, where it is seen at once.
    @Test func unblockAsksNothingAndSetOpensItsSheetOnTheDetails() async throws {
        // Arrange
        let bot = try UserId("@bot:policy.example")
        let joined = SceneState(type: "m.room.member", content: #"{"membership":"join"}"#, sender: bot, stateKey: bot.rawValue)
        let acl = SceneState(type: "m.room.server_acl", content: #"{"allow":["*"],"deny":["bad.example"]}"#)
        let open = try await OpenWindow.launch(
            rooms: 1, messages: 1, state: [0: [ServerACLCardsCompositionTests.levels(#"{"@me:fabric.test":100}"#), joined, acl]]
        ) { scene, account in
            try await scene.recordFacts(versions: ["v1.18"], capabilities: #"{"capabilities":{}}"#, of: account.key)
        }
        let tab = try await ServerACLCardsCompositionTests.openSettings(of: open, until: L10n.roomAdminPolicyTitle())
        await open.scene.settle { ServerACLCardsCompositionTests.card(L10n.roomAdminBlockedServersTitle(), in: tab) != nil }
        let before = open.scene.prompts.askedOn.count
        let parentsBefore = open.session.ui.sheetParents.count

        // Act
        try Self.press(L10n.roomAdminUnblock(), in: L10n.roomAdminBlockedServersTitle(), of: tab)
        let askedByUnblock = open.scene.prompts.askedOn.count - before
        try Self.press(L10n.roomAdminPolicySet(), in: L10n.roomAdminPolicyTitle(), of: tab)
        let opened = open.window.details.policySheet != nil
        let parents = Array(open.session.ui.sheetParents.dropFirst(parentsBefore))
        let details = open.window.details.sheetWindow
        await open.close()

        // Assert
        #expect(askedByUnblock == 0)
        #expect(opened)
        #expect(parents.count == 1 && parents.first === details, "Set…'s sheet is not on the details sheet")
    }

    /// Upgrade Conversation… asks on the details sheet while it is open.
    @Test func theUpgradeQuestionAsksOnTheDetails() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [RoomAdminCardsReleaseCompositionTests.admin]]) { scene, account in
            try await scene.recordFacts(versions: ["v1.15"], capabilities: RoomAdminCardsReleaseCompositionTests.capabilities, of: account.key)
        }
        let tab = try await ServerACLCardsCompositionTests.openSettings(of: open, until: L10n.roomUpgradeTitle())
        await open.scene.settle {
            ServerACLCardsCompositionTests.card(L10n.roomUpgradeTitle(), in: tab).flatMap { ServerACLCardsCompositionTests.button(L10n.roomUpgradeAction(), in: $0) } != nil
        }
        open.scene.prompts.confirmation = .cancelled

        // Act
        let asked = try Self.asksOnTheDetails(open) { try Self.press(L10n.roomUpgradeAction(), in: L10n.roomUpgradeTitle(), of: tab) }
        let question = open.scene.prompts.confirmations.last?.message
        await open.close()

        // Assert
        #expect(asked)
        #expect(question == L10n.roomUpgradeQuestion())
    }

    /// A confirmed upgrade the server has not answered yet says so in Upgrade Conversation, with no Upgrade to press again
    /// (C-208).
    @Test func aConfirmedUpgradeSaysItWaitsAndOffersNothingMore() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [RoomAdminCardsReleaseCompositionTests.admin]]) { scene, account in
            try await scene.recordFacts(versions: ["v1.15"], capabilities: RoomAdminCardsReleaseCompositionTests.capabilities, of: account.key)
        }
        let tab = try await ServerACLCardsCompositionTests.openSettings(of: open, until: L10n.roomUpgradeTitle())
        await open.scene.settle {
            ServerACLCardsCompositionTests.card(L10n.roomUpgradeTitle(), in: tab).flatMap { ServerACLCardsCompositionTests.button(L10n.roomUpgradeAction(), in: $0) } != nil
        }
        open.scene.prompts.confirmation = .confirmed

        // Act
        try Self.press(L10n.roomUpgradeAction(), in: L10n.roomUpgradeTitle(), of: tab)
        await open.scene.settle {
            ServerACLCardsCompositionTests.card(L10n.roomUpgradeTitle(), in: tab).map { ServerACLCardsCompositionTests.words(in: $0).contains(FormsCopy.upgradePending) } == true
        }
        let card = ServerACLCardsCompositionTests.card(L10n.roomUpgradeTitle(), in: tab)
        let words = card.map { ServerACLCardsCompositionTests.words(in: $0) } ?? []
        let again = card.flatMap { ServerACLCardsCompositionTests.button(L10n.roomUpgradeAction(), in: $0) }
        await open.close()

        // Assert
        #expect(words.contains(FormsCopy.upgradePending), "\(words)")
        #expect(again == nil)
    }

    /// The member menu's Remove and Ban, chosen in the details' Members tab, ask on the details sheet while it is open.
    @Test func theMemberMenusRemoveAndBanAskOnTheDetails() async throws {
        // Arrange
        let open = try await OpenWindow.launch(
            rooms: 1, messages: 1, state: [0: [MemberMenuCompositionTests.levels(#"{"@me:fabric.test":100,"@alice:fabric.test":0}"#)]])
        let sheet = try await MemberMenuCompositionTests.openMembers(of: open)
        let window = try #require(open.window.details.sheetWindow)
        open.scene.prompts.confirmation = .cancelled
        let menu = try #require(try MemberMenuCompositionTests.rightClickMenu(on: AppScene.alice, in: sheet, window: window))
        func choose(_ title: String) {
            guard let index = menu.items.firstIndex(where: { $0.title == title }) else {
                Issue.record("no \(title) in \(MemberMenuCompositionTests.titles(menu))")
                return
            }
            menu.performActionForItem(at: index)
        }

        // Act
        let remove = Self.asksOnTheDetails(open) { choose(L10n.detailsRemovePerson()) }
        let ban = Self.asksOnTheDetails(open) { choose(L10n.detailsBanPerson()) }
        await open.close()

        // Assert
        #expect(remove)
        #expect(ban)
    }

    /// Suspend Account asks on Server Administration's sheet, which is on the details sheet, never on the main window.
    @Test func theServerAdministrationQuestionAsksOnItsSheet() async throws {
        // Arrange
        let open = try await ServerAdministrationCompositionTests.launch()
        let sheet = try await ServerAdministrationCompositionTests.openAdministration(of: open)
        open.scene.prompts.confirmation = .cancelled
        let box = try #require(ServerAdministrationCompositionTests.box(L10n.serverAdminSuspend(), in: sheet))

        // Act
        box.performClick(nil)
        let asked = open.scene.prompts.askedOn.last ?? nil
        let main = open.window.window
        let details = open.window.details.sheetWindow
        await open.close()

        // Assert
        #expect(asked != nil && asked !== main, "the question was begun on the main window")
        #expect(asked === details || asked?.sheetParent === details, "the question was not on the details or the sheet over them")
    }

    /// A question's sheet has one Cancel for assistive tools: its close × is Close.
    @Test func aQuestionSheetHasOneCancel() {
        // Arrange
        let sheet = SheetPrompts.sheet(asking: Confirmation(message: "Block evil.example?", detail: "", confirmTitle: "Block", destructive: true))

        // Act
        let labels = MemberMenuCompositionTests.descendants(of: sheet.view).compactMap { $0 as? NSButton }.map { $0.accessibilityLabel() ?? $0.title }

        // Assert
        #expect(labels.filter { $0 == AppCopy.cancel }.count == 1, "\(labels)")
        #expect(labels.contains(FormsCopy.close), "\(labels)")
    }

    /// The room photo's Edit gives Choose Photo… to an outside client through its cell, as VoiceOver reaches a button.
    @Test func theRoomPhotosEditOffersChoosePhotoThroughItsCell() {
        // Arrange
        let button = RoomPhotoEditButton.make()
        var chosen = 0
        button.choosePhoto = { chosen += 1 }

        // Act
        let cell = button.cell
        let names = cell?.accessibilityCustomActions()?.map(\.name)
        let pressed = cell?.accessibilityCustomActions()?.first?.handler?()

        // Assert
        #expect(cell is RoomPhotoEditCell)
        #expect(names == [FormsCopy.choosePhoto], "\(String(describing: names))")
        #expect(pressed == true)
        #expect(chosen == 1)
    }
}
