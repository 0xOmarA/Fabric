import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricNotify
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// An account that is no longer signed in on this Mac (signed out or removed, DESIGN.md 3.19) shows nothing of itself
/// through the production composition, whatever names it: its session, opened while it was signed in, is dropped when it
/// leaves, and a notification's click or a link for it is refused and said, with the window left on the account it
/// shows. The oracles are the window's session and room, the sessions the composition holds, the inspector and the
/// prompts the scene saw.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SignedOutAccountCompositionTests {
    /// The second account's message, in its second room, which a notification names.
    static let secret = try! EventId("$secret:fabric.test")

    /// A notification click for an event of the second account, delivered after that account was removed, opens nothing:
    /// the window stays on the first account's room, says the account is no longer signed in, and the second account's
    /// session, opened while it was signed in, was already dropped when it left.
    @Test func notificationForASignedOutAccountIsRefusedAndShowsNothing() async throws {
        // Arrange
        let open = try await Self.launchWithSecretMessage()
        let window = open.window
        let url = try await open.scene.activationURL(of: Self.secret, in: WindowAccountSwitchTests.others[1], account: AppScene.secondAccount)
        try await Self.openAndLeaveTheSecondAccount(in: open)
        try await Self.retireTheSecondAccount(in: open)
        let sessionsAfterLeaving = window.openedSessions().map(\.surface.key)

        // Act
        await open.composition.queue.open(urls: [url.text])
        await open.scene.settle { window.statistics.signedOutRefusals == 1 }
        await open.commandsSettled()
        let shown = (window.session?.surface.key, window.session?.shownRoom, window.timeline.model?.room)
        await open.close()

        // Assert
        #expect(sessionsAfterLeaving == [open.account.key])
        #expect(shown.0 == open.account.key)
        #expect(shown.1 == open.rooms[0])
        #expect(shown.2 == open.rooms[0])
        #expect(open.scene.prompts.informations == [AppCopy.accountNotSignedIn])
        #expect(!open.scene.milestones.milestones.contains(.eventShown(room: WindowAccountSwitchTests.others[1], event: Self.secret)))
    }

    /// A room link and a user link for the removed account (the link and profile paths a click inside Fabric or a
    /// `matrix:` URI take) are refused the same way: each is said, nothing of the account opens, and the inspector shows
    /// no profile.
    @Test func linksForASignedOutAccountAreRefusedAndShowNothing() async throws {
        // Arrange
        let open = try await Self.launchWithSecretMessage()
        let window = open.window
        try await Self.openAndLeaveTheSecondAccount(in: open)
        try await Self.retireTheSecondAccount(in: open)
        let link = RoomLink(room: .room(WindowAccountSwitchTests.others[0]), event: nil, via: [], intent: .open)

        // Act
        window.navigate(to: .link(AppScene.secondAccount, link))
        window.navigate(to: .user(AppScene.secondAccount, AppScene.alice))
        await open.scene.settle { window.statistics.signedOutRefusals == 2 }
        await open.commandsSettled()
        let shown = (window.session?.surface.key, window.session?.shownRoom, window.inspector.content)
        await open.close()

        // Assert
        #expect(shown.0 == open.account.key)
        #expect(shown.1 == open.rooms[0])
        #expect(shown.2 != .profile(AppScene.alice))
        #expect(open.scene.prompts.informations == [AppCopy.accountNotSignedIn, AppCopy.accountNotSignedIn])
    }

    /// Launches over the first account's two rooms and the second account's rooms, its second room holding Alice's
    /// message `secret`.
    static func launchWithSecretMessage() async throws -> OpenWindow {
        try await WindowAccountSwitchTests.launch { scene, second in
            try await scene.sync([.text(Self.secret.rawValue, in: WindowAccountSwitchTests.others[1], body: "for the second account", at: 1_700_000_200_000)], in: second.key)
        }
    }

    /// Shows the second account's room (so its session is opened and cached), then goes back to the first account's
    /// first room.
    static func openAndLeaveTheSecondAccount(in open: OpenWindow) async throws {
        let window = open.window
        window.navigate(to: .room(AppScene.secondAccount, .room(WindowAccountSwitchTests.others[0]), via: []))
        await open.scene.settle { window.session?.surface.key == AppScene.secondAccount && window.header.content?.conversation == WindowAccountSwitchTests.others[0].rawValue }
        window.navigate(to: .room(open.account.key, .room(open.rooms[0]), via: []))
        await open.scene.settle { window.session?.surface.key == open.account.key && window.header.content?.conversation == open.rooms[0].rawValue }
    }

    /// Removes the second account from the registry, as a removal does, and waits until the window heard it.
    static func retireTheSecondAccount(in open: OpenWindow) async throws {
        let registry = try #require(open.composition.process?.registry)
        let row = try #require(try await registry.accounts().first { $0.key == AppScene.secondAccount })
        _ = try await registry.transition(AppScene.secondAccount, from: row.sequence, to: .retired(.sealingKeyLost))
        await open.scene.settle { open.window.signedInAccounts.map(\.key) == [open.account.key] }
    }
}
