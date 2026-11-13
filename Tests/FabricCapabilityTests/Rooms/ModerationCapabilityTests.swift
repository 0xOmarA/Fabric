import AppKit
import FabricAppRole
import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Remove, Ban and Unban on a person through the app as it ships (`client-server-api` room membership, kick, ban,
/// unban): Alice, the room's admin, opens Bob's page from the details' member list and takes Remove from Conversation…
/// or Ban from Conversation… in its ⋯ menu; the question asks for a reason; tuwunel holds Bob's membership as `leave` or
/// `ban` from Alice with that reason, and nio's Bob sees it. Unban lifts the ban. Where Alice's level is below Bob's,
/// the menu offers none of them.
///
/// Breakage (recorded 2026-11-12): the ⋯ menu without its moderation items, as it was before these tests (moderation
/// only by `/kick`, `/ban`, `/unban`): the app comes to rest before the menu offers them.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ModerationCapabilityTests {
    /// Alice removes Bob with a reason: tuwunel holds Bob's `leave` from her with the reason, Carol's nio client sees Bob
    /// leave, and the question was the destructive Remove question.
    @Test func removeFromThePersonMenuReachesTuwunelAndNio() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let carol = try await scenario.server.counterpart(prefix: "carol")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await scenario.server.createRoom(as: alice, CapabilityRoomSetup(name: "Plans", members: [bob.account, carol.account]))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            app.prompts.reasonAnswer = .confirmed(reason: "Off topic")

            // Act
            let menu = try await app.personMenu(of: bob.user, offering: Self.remove)
            await app.act { Self.choose(Self.remove, in: menu) }
            try await app.settle("Bob removed at tuwunel", untilAsync: {
                (try? await scenario.server.membership(of: bob.user, in: room, as: alice))?.string("membership") == "leave"
            })

            // Assert
            let member = try #require(try await scenario.server.membership(of: bob.user, in: room, as: alice))
            let atNio = try await carol.memberEvents(of: bob.user, in: room)
            #expect(member.sender == alice.userID)
            #expect(member.string("reason") == "Off topic")
            #expect(atNio.last?.membership == "leave")
            #expect(app.prompts.reasonQuestions.map(\.destructive) == [true])
            #expect(app.prompts.reasonQuestions.map(\.confirmTitle) == ["Remove"])
        }
    }

    /// Alice bans Bob with a reason, then the menu offers Unban in place of Remove and Ban, and Unban lifts the ban:
    /// tuwunel holds `ban` from her with the reason, then `leave`.
    @Test func banThenUnbanFromThePersonMenuReachTuwunel() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await scenario.server.createRoom(as: alice, CapabilityRoomSetup(name: "Plans", members: [bob.account]))
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            app.prompts.reasonAnswer = .confirmed(reason: "Spam")

            // Act
            let menu = try await app.personMenu(of: bob.user, offering: Self.ban)
            await app.act { Self.choose(Self.ban, in: menu) }
            try await app.settle("Bob banned at tuwunel", untilAsync: {
                (try? await scenario.server.membership(of: bob.user, in: room, as: alice))?.string("membership") == "ban"
            })
            let banned = try #require(try await scenario.server.membership(of: bob.user, in: room, as: alice))
            let unbanMenu = try await app.personMenu(of: bob.user, offering: Self.unban)
            let offeredWhileBanned = unbanMenu.items.map(\.title)
            app.prompts.reasonAnswer = .confirmed(reason: "")
            await app.act { Self.choose(Self.unban, in: unbanMenu) }
            try await app.settle("Bob unbanned at tuwunel", untilAsync: {
                (try? await scenario.server.membership(of: bob.user, in: room, as: alice))?.string("membership") == "leave"
            })

            // Assert
            #expect(banned.sender == alice.userID)
            #expect(banned.string("reason") == "Spam")
            #expect(!offeredWhileBanned.contains(Self.remove))
            #expect(!offeredWhileBanned.contains(Self.ban))
            #expect(try await scenario.server.membership(of: bob.user, in: room, as: alice)?.sender == alice.userID)
            #expect(app.prompts.reasonQuestions.map(\.confirmTitle) == ["Ban", "Unban"])
        }
    }

    /// In Bob's room Alice has the default level and Bob is its admin: Bob's ⋯ menu offers no Remove, Ban or Unban.
    @Test func personMenuOffersNoModerationBelowThePersonsLevel() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let carol = try await scenario.server.counterpart(prefix: "carol")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice, carol.account])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)

            // Act
            let bobsMenu = try await app.personMenu(of: bob.user, offering: "Copy user ID")
            let carolsMenu = try await app.personMenu(of: carol.user, offering: "Copy user ID")

            // Assert
            let titles = bobsMenu.items.map(\.title) + carolsMenu.items.map(\.title)
            #expect(!titles.contains(Self.remove))
            #expect(!titles.contains(Self.ban))
            #expect(!titles.contains(Self.unban))
        }
    }

    /// The menu items' titles.
    static let remove = "Remove from Conversation…"
    static let ban = "Ban from Conversation…"
    static let unban = "Unban…"

    /// Chooses the item titled `title` in `menu`, as a click on it does.
    static func choose(_ title: String, in menu: NSMenu) {
        guard let index = menu.items.firstIndex(where: { $0.title == title }) else {
            Issue.record("no \(title) in \(menu.items.map(\.title))")
            return
        }
        menu.performActionForItem(at: index)
    }
}

extension CapabilityApp {
    /// Opens the shown room's details on the Members tab's `user`, their person page, and returns its ⋯ menu once it
    /// offers `title` (the person's membership and the room's rules are read as the page opens).
    func personMenu(of user: UserId, offering title: String) async throws -> NSMenu {
        let window = try window
        await act { window.openConversationDetails() }
        try await settle("the details sheet") { window.details.sheet != nil }
        guard let details = window.details.sheet else {
            throw CapabilityFailure.noForm("the details sheet")
        }
        await act { details.handle(.member(user)) }
        var menu: NSMenu?
        try await settle("the person page's menu offering \(title)") {
            let pages = details.view.descendants(of: ProfileBodyView.self)
            menu = pages.last?.overflowMenu?()
            return menu?.items.contains { $0.title == title } == true
        }
        guard let menu else {
            throw CapabilityFailure.noForm("the person page's menu")
        }
        return menu
    }
}
