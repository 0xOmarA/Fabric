import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricStrings
import FabricTestScratchTesting
@testable import FabricUI
import Testing

/// A role change the account could not undo itself is asked about first (DESIGN.md 3.13.5), in the production window:
/// giving a person the account's own level (they can then never be lowered by it) from the member menu's Role › and from
/// Room Settings' Roles card, and lowering the account's own level through its own row. Cancel sends the server nothing; the confirming button, named after the role,
/// writes the room's power levels once. Any other role is set without a question.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct OwnLevelQuestionCompositionTests {
    /// The path of the first room's power levels.
    static let levelsPath = "/_matrix/client/v3/rooms/!room0:fabric.test/state/m.room.power_levels/"

    /// A window whose first room's power levels name `users` (JSON object text), the server answering the levels' read
    /// and write.
    static func launch(users: String) async throws -> OpenWindow {
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [MemberMenuCompositionTests.levels(users)]])
        open.scene.transport.answer(.get, levelsPath, status: 200, body: #"{"users":\#(users)}"#)
        open.scene.transport.answer(.put, levelsPath, status: 200, body: #"{"event_id":"$levels-written:fabric.test"}"#)
        return open
    }

    /// The writes of the room's power levels the server received.
    static func levelWrites(_ open: OpenWindow) -> Int {
        open.scene.transport.paths(.put, prefix: levelsPath).count
    }

    /// The questions about the account's own level asked so far.
    static func ownLevelQuestions(_ open: OpenWindow) -> [FabricAppRole.Confirmation] {
        open.scene.prompts.confirmations.filter {
            [L10n.roomAdminSameLevelQuestion(), L10n.roomAdminLowerOwnQuestion()].contains($0.message)
        }
    }

    /// An admin (100) over Alice (0): Role › Admin, the account's own level, asks "You won't be able to undo this." with
    /// Alice's name and Make Admin; Cancel sends the server nothing, Make Admin writes the levels with Alice at 100. (Role ›
    /// Moderator asks nothing: `MemberMenuCompositionTests`.) A write is sent again until its echo arrives, which this
    /// scene's sync never brings, so the first write is the one read.
    @Test func memberMenuAsksBeforeGivingTheAccountsOwnLevel() async throws {
        // Arrange
        let open = try await Self.launch(users: #"{"@me:fabric.test":100,"@alice:fabric.test":0}"#)
        let sheet = try await MemberMenuCompositionTests.openMembers(of: open)
        let window = try #require(open.window.details.sheetWindow)
        let name = open.window.details.feed?.shown?.groups.flatMap(\.members).first { $0.id == AppScene.alice }?.name ?? ""
        let menu = try #require(try MemberMenuCompositionTests.rightClickMenu(on: AppScene.alice, in: sheet, window: window))
        let roles = try #require(menu.items.first { $0.title == L10n.detailsRoleMenu() }?.submenu)
        let admin = try #require(roles.items.firstIndex { $0.title == L10n.roomAdminRoleAdmin() })

        // Act
        open.scene.prompts.confirmation = .cancelled
        roles.performActionForItem(at: admin)
        _ = await open.scene.rest()
        let asked = Self.ownLevelQuestions(open)
        let writesAfterCancel = Self.levelWrites(open)
        open.scene.prompts.confirmation = .confirmed
        roles.performActionForItem(at: admin)
        await open.scene.settle { Self.levelWrites(open) > 0 }
        let writesAfterConfirm = Self.levelWrites(open)
        let bodies = open.scene.transport.requests(.put, under: Self.levelsPath).map { String(decoding: $0.body, as: UTF8.self) }
        await open.close()

        // Assert
        #expect(asked.count == 1, "\(open.scene.prompts.confirmations.map(\.message))")
        #expect(asked.first?.detail == L10n.roomAdminSameLevelDetail(name: UserText(name)))
        #expect(asked.first?.confirmTitle == L10n.roomAdminSameLevelConfirm(role: L10n.roomAdminRoleAdmin()))
        #expect(!name.isEmpty)
        #expect(writesAfterCancel == 0, "Cancel sent \(writesAfterCancel) writes of the power levels")
        #expect(writesAfterConfirm > 0)
        #expect(bodies.first?.contains(#""@alice:fabric.test":100"#) == true, "\(bodies)")
    }

    /// An admin (100) with Alice a moderator (50): the Roles card's Change on Alice, answered Admin, asks the same question;
    /// Cancel sends the server nothing, Make Admin writes the levels with Alice at 100. The card may draw its rows again
    /// after the cancelled question, so Alice's Change is found again before the second press, which then reaches the
    /// button the card shows (UNSTABLE.txt 02:10: the second press wrote nothing once).
    @Test func rolesCardAsksBeforeGivingTheAccountsOwnLevel() async throws {
        // Arrange
        let open = try await Self.launch(users: #"{"@me:fabric.test":100,"@alice:fabric.test":50}"#)
        let tab = try await ServerACLCardsCompositionTests.openSettings(of: open, until: L10n.roomAdminRolesTitle())
        let roles = try #require(ServerACLCardsCompositionTests.card(L10n.roomAdminRolesTitle(), in: tab))
        let alices = try #require(BannedPeopleCompositionTests.rows(of: roles).first { $0.user == AppScene.alice.rawValue })
        let change = try #require(alices.button)
        open.scene.prompts.optionChoice = L10n.roomAdminRoleAdmin()

        // Act
        open.scene.prompts.confirmation = .cancelled
        change.performClick(nil)
        _ = await open.scene.rest()
        let asked = Self.ownLevelQuestions(open)
        let offered = open.scene.prompts.optionQuestions.last?.options ?? []
        let writesAfterCancel = Self.levelWrites(open)
        open.scene.prompts.confirmation = .confirmed
        let again = try #require(ServerACLCardsCompositionTests.card(L10n.roomAdminRolesTitle(), in: tab))
        let current = try #require(BannedPeopleCompositionTests.rows(of: again).first { $0.user == AppScene.alice.rawValue }?.button)
        current.performClick(nil)
        await open.scene.settle { Self.levelWrites(open) > 0 }
        let writesAfterConfirm = Self.levelWrites(open)
        let bodies = open.scene.transport.requests(.put, under: Self.levelsPath).map { String(decoding: $0.body, as: UTF8.self) }
        await open.close()

        // Assert
        #expect(offered.contains(L10n.roomAdminRoleAdmin()), "\(offered)")
        #expect(asked.map(\.message) == [L10n.roomAdminSameLevelQuestion()], "\(open.scene.prompts.confirmations.map(\.message))")
        #expect(asked.first?.confirmTitle == L10n.roomAdminSameLevelConfirm(role: L10n.roomAdminRoleAdmin()))
        #expect(writesAfterCancel == 0, "Cancel sent \(writesAfterCancel) writes of the power levels")
        #expect(writesAfterConfirm > 0)
        #expect(bodies.first?.contains(#""@alice:fabric.test":100"#) == true, "\(bodies)")
    }

    /// An admin (100) lowering their own row to Moderator sees the warning. Cancel sends nothing.
    @Test func rolesCardAsksBeforeTheAccountLowersItsOwnLevel() async throws {
        // Arrange
        let open = try await Self.launch(users: #"{"@me:fabric.test":100,"@alice:fabric.test":50}"#)
        let tab = try await ServerACLCardsCompositionTests.openSettings(of: open, until: L10n.roomAdminRolesTitle())
        let roles = try #require(ServerACLCardsCompositionTests.card(L10n.roomAdminRolesTitle(), in: tab))
        let own = try #require(BannedPeopleCompositionTests.rows(of: roles).first { $0.user == AppScene.me.rawValue })
        let change = try #require(own.button)
        open.scene.prompts.optionChoice = L10n.roomAdminRoleModerator()
        open.scene.prompts.confirmation = .cancelled

        // Act
        change.performClick(nil)
        _ = await open.scene.rest()
        let asked = Self.ownLevelQuestions(open)
        let writes = Self.levelWrites(open)
        await open.close()

        // Assert
        #expect(asked.map(\.message) == [L10n.roomAdminLowerOwnQuestion()], "\(open.scene.prompts.confirmations.map(\.message))")
        #expect(asked.first?.detail == L10n.roomAdminLowerOwnDetail(role: L10n.roomAdminRoleModerator()))
        #expect(writes == 0)
    }

    /// The Roles card's button titled `title` in the first room's Settings tab, in the details sheet.
    static func rolesCardButton(_ title: String, in open: OpenWindow) async throws -> NSButton {
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        window.openConversationDetails(tab: .settings)
        func found() -> NSButton? {
            (window.details.sheet?.settings as? RoomSettingsTabController)?.appendix.flatMap { buttons(in: $0) }
                .first { $0.title == title || $0.accessibilityLabel() == title }
        }
        await open.scene.settle { found() != nil }
        window.details.sheetWindow?.layoutIfNeeded()
        return try #require(found(), "no \(title) on the Roles card")
    }

    /// Every button under `view`, itself included.
    static func buttons(in view: NSView) -> [NSButton] {
        ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap { buttons(in: $0) }
    }
}
