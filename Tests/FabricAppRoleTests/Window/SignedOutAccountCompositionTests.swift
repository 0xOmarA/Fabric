import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricNotify
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricUI
import FabricVoIP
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

    /// A registry that cannot be read decides nothing (3.19): its change signal drops no session and leaves the
    /// window's accounts as they were, and a link to the second account is refused with the plain reason, the accounts
    /// cannot be read, never "no longer signed in". The window stays on the first account, and no sign-in shows.
    @Test func anUnreadableRegistryDropsNoSessionAndSaysSo() async throws {
        // Arrange
        let open = try await Self.launchWithSecretMessage()
        let window = open.window
        let composition = open.composition
        let process = try #require(composition.process)
        try await Self.openAndLeaveTheSecondAccount(in: open)

        // Act
        await process.registry.close()
        process.signals.post(.accountsChanged)
        await open.scene.settle { composition.unreadableRegistryReads == 1 }
        window.navigate(to: .room(AppScene.secondAccount, .room(WindowAccountSwitchTests.others[0]), via: []))
        await open.scene.settle { window.statistics.unreadableAccountRefusals == 1 }
        await open.commandsSettled()
        let sessions = Set(window.openedSessions().map(\.surface.key))
        let listed = window.signedInAccounts.map(\.key)
        let shown = (window.session?.surface.key, window.session?.shownRoom, composition.signIn == nil)
        await open.close()

        // Assert
        #expect(sessions == [open.account.key, AppScene.secondAccount])
        #expect(listed == [open.account.key, AppScene.secondAccount])
        #expect(shown.0 == open.account.key)
        #expect(shown.1 == open.rooms[0])
        #expect(shown.2)
        #expect(window.statistics.signedOutRefusals == 0)
        #expect(open.scene.prompts.informations == [AppCopy.accountsUnreadable])
    }

    /// A removed account's helpers stop and its surface closes (3.19): the relay, call work and media the second
    /// account's session started run until it is dropped, and then only the first account's run, so opening the second
    /// account again could never run two of each beside each other.
    @Test func aRemovedAccountsHelpersStopAndItsSurfaceCloses() async throws {
        // Arrange
        let open = try await Self.launchWithSecretMessage()
        let census = try #require(open.composition.process?.environment.resources)
        let helpers = census.counter(AppComposition.liveHelpers)
        let surfaces = census.counter(AccountSurface.liveSurfaces)
        try await Self.openAndLeaveTheSecondAccount(in: open)
        await open.scene.settle { helpers.current == 2 }
        let opened = (helpers.current, surfaces.current)

        // Act
        try await Self.retireTheSecondAccount(in: open)
        await open.scene.settle { helpers.current == 1 && surfaces.current == 1 }
        let left = (helpers.current, surfaces.current, helpers.imbalances + surfaces.imbalances)
        await open.close()

        // Assert
        #expect(opened.0 == 2)
        #expect(opened.1 == 2)
        #expect(left.0 == 1)
        #expect(left.1 == 1)
        #expect(left.2 == 0)
    }

    /// An account that leaves while its session opens (after its surface opened, before the session is kept) gets no
    /// session: the open is refused as not signed in, and the surface it opened is closed, so only the first account's
    /// surface and helpers remain.
    @Test func anAccountThatLeavesWhileItsSessionOpensKeepsNoSurface() async throws {
        // Arrange
        let open = try await Self.launchWithSecretMessage()
        let window = open.window
        let census = try #require(open.composition.process?.environment.resources)
        let registry = try #require(open.composition.process?.registry)
        open.composition.surfaceOpened = { account in
            guard account == AppScene.secondAccount, let row = try? await registry.accounts().first(where: { $0.key == account }) else {
                return
            }
            _ = try? await registry.transition(account, from: row.sequence, to: .retired(.sealingKeyLost))
        }

        // Act
        window.navigate(to: .room(AppScene.secondAccount, .room(WindowAccountSwitchTests.others[0]), via: []))
        await open.scene.settle { window.statistics.signedOutRefusals == 1 && window.signedInAccounts.map(\.key) == [open.account.key] }
        await open.commandsSettled()
        let sessions = window.openedSessions().map(\.surface.key)
        let live = (census.counter(AccountSurface.liveSurfaces).current, census.counter(AppComposition.liveHelpers).current)
        await open.close()

        // Assert
        #expect(sessions == [open.account.key])
        #expect(live.0 == 1)
        #expect(live.1 == 1)
        #expect(window.session?.surface.key == open.account.key)
        #expect(open.scene.prompts.informations == [AppCopy.accountNotSignedIn])
    }

    /// A removed account's View Source windows close (they can show its decrypted events) and its Back and Forward
    /// history goes; the first account's source window and history stay.
    @Test func aRemovedAccountsSourceWindowsCloseAndItsHistoryGoes() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1) { scene, _ in
            let second = try await scene.signInSecondAccount()
            try await scene.join(WindowAccountSwitchTests.others.enumerated().map { SceneRoom(room: $0.element, name: "Other \($0.offset)") }, in: second.key)
            try await scene.sync(
                [.text(Self.secret.rawValue, in: WindowAccountSwitchTests.others[1], body: "for the second account", at: 1_700_000_200_000)], in: second.key)
        }
        let window = open.window
        try await Self.showSource(in: open.rooms[0], of: open.account.key, open: open)
        window.navigate(to: .room(AppScene.secondAccount, .room(WindowAccountSwitchTests.others[0]), via: []))
        await open.scene.settle { window.header.content?.conversation == WindowAccountSwitchTests.others[0].rawValue }
        try await Self.showSource(in: WindowAccountSwitchTests.others[1], of: AppScene.secondAccount, open: open)
        window.navigate(to: .room(open.account.key, .room(open.rooms[0]), via: []))
        await open.scene.settle { window.session?.surface.key == open.account.key && window.header.content?.conversation == open.rooms[0].rawValue }
        let before = (window.sources.map(\.account), window.histories[AppScene.secondAccount]?.entries.count ?? 0)

        // Act
        try await Self.retireTheSecondAccount(in: open)
        await open.scene.settle { window.sources.count == 1 }
        let after = (window.sources.map(\.account), window.histories[AppScene.secondAccount] == nil, window.histories[open.account.key]?.entries.isEmpty)
        await open.close()

        // Assert
        #expect(before.0 == [open.account.key, AppScene.secondAccount])
        #expect(before.1 > 0)
        #expect(after.0 == [open.account.key])
        #expect(after.1)
        #expect(after.2 == false)
    }

    /// When the last account leaves during a call, the call ends and nothing of the account stays on screen: the call
    /// window closes for good and the call is hung up, its View Source window closes, and the sign-in shows with an
    /// empty inspector, not the profile it showed. Its helpers stop and its surface closes.
    @Test func theLastAccountLeavingEndsItsCallAndLeavesNothingOfItOnScreen() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, crowdedIn: [1])
        let window = open.window
        let calls = open.session.calls
        let room = open.rooms[0]
        let census = try #require(open.composition.process?.environment.resources)
        try await Self.showSource(in: room, of: open.account.key, open: open)
        await open.scene.settle { open.session.callPeer == .known(room, .user(AppScene.alice)) && window.conversation != .none }
        window.navigate(to: .user(open.account.key, AppScene.alice))
        await open.scene.settle { window.inspector.content == .profile(AppScene.alice) }
        window.perform(.startVoiceCall)
        try await open.scene.waitForIntent("sync.sendRoomEvent", of: open.account.key, feed: open.session.surface.feed)
        await open.scene.settle { calls.live[room] != nil && calls.coordinator.windowRooms == [room] }
        let registry = try #require(open.composition.process?.registry)
        let row = try #require(try await registry.accounts().first { $0.key == open.account.key })

        // Act
        _ = try await registry.transition(open.account.key, from: row.sequence, to: .retired(.sealingKeyLost))
        await open.scene.settle { open.composition.signIn != nil }
        await open.scene.settle(untilAsync: { await calls.registry.sessions().isEmpty })
        await open.scene.settle { census.counter(AppComposition.liveHelpers).current == 0 && census.counter(AccountSurface.liveSurfaces).current == 0 }
        let surfaces = (calls.coordinator.windowRooms, calls.coordinator.ringRooms, calls.coordinator.isShutDown)
        let shown = (window.sources.isEmpty, window.inspector.content, window.session == nil)
        await open.close()

        // Assert
        #expect(surfaces.0.isEmpty)
        #expect(surfaces.1.isEmpty)
        #expect(surfaces.2)
        #expect(shown.0)
        #expect(shown.1 == .empty)
        #expect(shown.2)
    }

    /// The Dock's Show All Mentions and an account menu that still lists a removed account (it was built before the
    /// window heard the removal) are refused for it and said: the window stays on the first account, Mentions is not
    /// chosen, and the refused menu choice counts as no account switch.
    @Test func theDockAndAStaleAccountMenuRefuseARemovedAccount() async throws {
        // Arrange
        let open = try await Self.launchWithSecretMessage()
        let window = open.window
        let rows = window.signedInAccounts
        try await Self.retireTheSecondAccount(in: open)
        let switches = window.statistics.accountSwitches

        // Act
        window.showMentions(of: AppScene.secondAccount)
        await open.scene.settle { window.statistics.signedOutRefusals == 1 }
        window.signedInAccounts = rows
        let item = try #require(window.accountMenu().items.first { $0.representedObject as? String == AppScene.secondAccount.rawValue })
        _ = NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item)
        await open.scene.settle { window.statistics.signedOutRefusals == 2 }
        await open.commandsSettled()
        let shown = (window.session?.surface.key, window.shell.rail.chosenTab, window.statistics.accountSwitches)
        await open.close()

        // Assert
        #expect(shown.0 == open.account.key)
        #expect(shown.1 != .mentions)
        #expect(shown.2 == switches)
        #expect(open.scene.prompts.informations == [AppCopy.accountNotSignedIn, AppCopy.accountNotSignedIn])
    }

    /// While the window still shows an account it has heard leave (before it moves to the next one), a room, a profile
    /// and Show All Mentions of that account are refused and said, and none of them changes the window: its room stays,
    /// the inspector shows no profile and Mentions is not chosen.
    @Test func theShownAccountIsRefusedOnceTheWindowHeardItLeave() async throws {
        // Arrange
        let open = try await Self.launchWithSecretMessage()
        let window = open.window
        let second = AppScene.secondAccount
        let first = try #require(window.signedInAccounts.first { $0.key == open.account.key })
        window.navigate(to: .room(second, .room(WindowAccountSwitchTests.others[0]), via: []))
        await open.scene.settle { window.session?.surface.key == second && window.header.content?.conversation == WindowAccountSwitchTests.others[0].rawValue }

        // Act
        window.signedInAccounts = [first]
        window.navigate(to: .room(second, .room(WindowAccountSwitchTests.others[1]), via: []))
        window.navigate(to: .user(second, AppScene.alice))
        window.showMentions(of: second)
        await open.scene.settle { window.statistics.signedOutRefusals == 3 }
        await open.commandsSettled()
        let shown = (window.session?.surface.key, window.session?.shownRoom, window.inspector.content, window.shell.rail.chosenTab)
        await open.close()

        // Assert
        #expect(shown.0 == second)
        #expect(shown.1 == WindowAccountSwitchTests.others[0])
        #expect(shown.2 != .profile(AppScene.alice))
        #expect(shown.3 != .mentions)
        #expect(open.scene.prompts.informations == Array(repeating: AppCopy.accountNotSignedIn, count: 3))
    }

    /// Shows `room` of `account` with its rows and opens the View Source window of its first message.
    static func showSource(in room: RoomId, of account: AccountKey, open: OpenWindow) async throws {
        let window = open.window
        if window.session?.surface.key == account {
            try await open.showRoomWithRows(room)
        } else {
            window.navigate(to: .room(account, .room(room), via: []))
        }
        await open.scene.settle {
            window.session?.shownRoom == room && window.timeline.displayed.contains { if case .message = $0.content { true } else { false } }
        }
        let row = try #require(window.timeline.displayed.first { if case .message = $0.content { true } else { false } })
        let shown = window.sources.count
        window.pane.perform(.viewSource, on: row, in: TimelineKey(account: account, room: room, thread: .main))
        await open.scene.settle { window.sources.count == shown + 1 }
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
