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
        await open.scene.settle { window.shownFacts?.room == WindowAccountSwitchTests.others[0] }
        try await Self.showSource(in: WindowAccountSwitchTests.others[1], of: AppScene.secondAccount, open: open)
        window.navigate(to: .room(open.account.key, .room(open.rooms[0]), via: []))
        await open.scene.settle { window.session?.surface.key == open.account.key && window.shownFacts?.room == open.rooms[0] }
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
    /// window closes for good and the call is hung up, its View Source window, its Join Room form and its verification
    /// window close, and the sign-in shows with an empty inspector, not the profile it showed. Its helpers stop and its
    /// surface closes.
    @Test func theLastAccountLeavingEndsItsCallAndLeavesNothingOfItOnScreen() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, crowdedIn: [1]) { scene, account in
            try await VerificationCompositionTests.placeRequest(in: scene, account: account)
        }
        let window = open.window
        let calls = open.session.calls
        let room = open.rooms[0]
        let census = try #require(open.composition.process?.environment.resources)
        await open.waitUntilOwned()
        await open.scene.settle { window.verificationSheet.model != nil }
        open.scene.transport.answer(.get, "/_matrix/client/v3/publicRooms", status: 200, body: #"{"chunk":[]}"#)
        await open.scene.settled { window.perform(.joinRoom) }
        guard let directory = window.directoryPage?.model else {
            Issue.record("the directory is not shown")
            return
        }
        await open.scene.settle { directory.state.query != nil && directory.state.activity == .idle }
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
        let sheets = (window.form == nil, window.verificationSheet.model == nil)
        await open.close()

        // Assert
        #expect(surfaces.0.isEmpty)
        #expect(surfaces.1.isEmpty)
        #expect(surfaces.2)
        #expect(shown.0)
        #expect(shown.1 == .empty)
        #expect(shown.2)
        #expect(sheets.0)
        #expect(sheets.1)
    }

    /// An old Not Delivered item and an account switcher opened before removal must both refuse the departed account.
    @Test func theDockAndAStaleAccountMenuRefuseARemovedAccount() async throws {
        // Arrange
        let open = try await Self.launchWithSecretMessage()
        let window = open.window
        let rows = window.signedInAccounts
        try await Self.retireTheSecondAccount(in: open)
        let switches = window.statistics.accountSwitches
        let tab = window.shell.rail.chosenTab

        // Act
        window.showUndelivered(WindowAccountSwitchTests.others[0], of: AppScene.secondAccount, message: nil, navigation: window.startNavigation())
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
        #expect(shown.1 == tab)
        #expect(shown.2 == switches)
        #expect(open.scene.prompts.informations == [AppCopy.accountNotSignedIn, AppCopy.accountNotSignedIn])
    }

    /// A room, profile or undelivered event cannot open on an account the window still shows after its removal.
    /// Wait for the profile refusal before opening the Dock item, which supersedes any lookup still in flight.
    @Test func theShownAccountIsRefusedOnceTheWindowHeardItLeave() async throws {
        // Arrange
        let open = try await Self.launchWithSecretMessage()
        let window = open.window
        let second = AppScene.secondAccount
        let first = try #require(window.signedInAccounts.first { $0.key == open.account.key })
        window.navigate(to: .room(second, .room(WindowAccountSwitchTests.others[0]), via: []))
        await open.scene.settle { window.session?.surface.key == second && window.shownFacts?.room == WindowAccountSwitchTests.others[0] }
        let tab = window.shell.rail.chosenTab

        // Act
        window.signedInAccounts = [first]
        window.navigate(to: .room(second, .room(WindowAccountSwitchTests.others[1]), via: []))
        window.navigate(to: .user(second, AppScene.alice))
        await open.scene.settle { window.statistics.signedOutRefusals == 2 }
        let failed = DockUndeliveredMessage(target: .event(try EventId("$failed:fabric.test")), thread: .main)
        window.showUndelivered(WindowAccountSwitchTests.others[1], of: second, message: failed, navigation: window.startNavigation())
        await open.scene.settle { window.statistics.signedOutRefusals == 3 }
        await open.commandsSettled()
        let shown = (window.session?.surface.key, window.session?.shownRoom, window.inspector.content, window.shell.rail.chosenTab)
        await open.close()

        // Assert
        #expect(shown.0 == second)
        #expect(shown.1 == WindowAccountSwitchTests.others[0])
        #expect(shown.2 != .profile(AppScene.alice))
        #expect(shown.3 == tab)
        #expect(open.scene.prompts.informations == Array(repeating: AppCopy.accountNotSignedIn, count: 3))
    }

    /// A removed account's Quick Look windows close (they show its files, decrypted ones of an encrypted room), and its
    /// file whose download finishes after it left opens no window and says nothing; the first account's Quick Look window
    /// stays open.
    @Test func aRemovedAccountsViewersCloseAndItsLateFileOpensNone() async throws {
        // Arrange
        let others = WindowAccountSwitchTests.others
        let kept = Self.file("$kept:fabric.test", media: "kept", in: try RoomId("!room0:fabric.test"))
        let open = try await OpenWindow.launch(rooms: 2, extra: [kept]) { scene, _ in
            let second = try await scene.signInSecondAccount()
            try await scene.join(others.enumerated().map { SceneRoom(room: $0.element, name: "Other \($0.offset)") }, in: second.key)
            try await scene.sync(
                [Self.file("$shown:fabric.test", media: "shown", in: others[0]), Self.file("$late:fabric.test", media: "late", in: others[0])], in: second.key)
            Self.answerDownloads(of: "kept", on: scene.transport)
            Self.answerDownloads(of: "shown", on: scene.transport)
        }
        let window = open.window
        let first = open.session
        try await open.showRoomWithRows(open.rooms[0])
        window.pane.openRow(try Self.mediaRow("$kept:fabric.test", in: window), in: TimelineKey(account: open.account.key, room: open.rooms[0], thread: .main))
        await open.scene.settle { window.statistics.mediaFilesOpened == 1 }
        window.navigate(to: .room(AppScene.secondAccount, .room(others[0]), via: []))
        await open.scene.settle {
            window.session?.surface.key == AppScene.secondAccount && window.session?.shownRoom == others[0] && Self.shownMediaRow("$late:fabric.test", in: window) != nil
        }
        let second = try #require(window.session)
        let key = TimelineKey(account: AppScene.secondAccount, room: others[0], thread: .main)
        window.pane.openRow(try Self.mediaRow("$shown:fabric.test", in: window), in: key)
        await open.scene.settle { window.statistics.mediaFilesOpened == 2 }
        window.pane.openRow(try Self.mediaRow("$late:fabric.test", in: window), in: key)
        await open.scene.settle { open.scene.transport.paths.contains { $0.contains("/download/fabric.test/late") } }
        window.navigate(to: .room(open.account.key, .room(open.rooms[0]), via: []))
        await open.scene.settle { window.session?.surface.key == open.account.key && window.shownFacts?.room == open.rooms[0] }
        let before = (first.viewing.quickLookWindows, second.viewing.quickLookWindows)

        // Act
        try await Self.retireTheSecondAccount(in: open)
        await open.scene.settle { second.viewing.quickLookWindows == 0 }
        Self.answerDownloads(of: "late", on: open.scene.transport)
        await open.commandsSettled()
        let after = (first.viewing.quickLookWindows, second.viewing.quickLookWindows, second.viewing.playerWindows, window.statistics.mediaFilesOpened)
        await open.close()

        // Assert
        #expect(before.0 == 1)
        #expect(before.1 == 1)
        #expect(after.0 == 1)
        #expect(after.1 == 0)
        #expect(after.2 == 0)
        #expect(after.3 == 2)
        #expect(open.scene.prompts.informations.isEmpty)
    }

    /// A registry that cannot be read at launch is said in place of an account, never taken for "no account is signed
    /// in": no sign-in shows. Once it can be read again (here at the app's next activation), the window shows the
    /// signed-in account.
    @Test func anUnreadableRegistryAtLaunchShowsNoSignInAndTheAccountOnceItReads() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn()
        try await scene.join([SceneRoom(room: try RoomId("!room0:fabric.test"), name: "Room 0")], in: account.key)
        try UnreadableRegistry.make(under: scene.paths)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let window = try #require(composition.window)
        let waiting = (window.pane.content.statusText, composition.signIn == nil, window.session == nil, window.signedInAccounts.isEmpty)

        // Act
        try UnreadableRegistry.restore(under: scene.paths)
        await composition.activated()
        await scene.settle { window.session != nil }
        let shown = (window.session?.surface.key, window.signedInAccounts.map(\.key), composition.signIn == nil)
        _ = await scene.quit(composition, run: run)

        // Assert
        #expect(waiting.0 == AppCopy.accountsListUnreadable)
        #expect(waiting.1)
        #expect(waiting.2)
        #expect(waiting.3)
        #expect(shown.0 == account.key)
        #expect(shown.1 == [account.key])
        #expect(shown.2)
        #expect(composition.unreadableRegistryReads == 1)
    }

    /// A registry that cannot be read right after a sign-in is said in place of the new account (not as a store that
    /// cannot be read); once the registry changes and reads again, the window shows the new account.
    @Test func aRegistryUnreadableAfterASignInShowsTheNewAccountOnceItReads() async throws {
        // Arrange
        let scene = try AppScene()
        SignInCompositionTests.scriptHomeserver(on: scene.transport, flows: #"[{"type":"m.login.password"}]"#)
        let composition = scene.composition()
        let paths = scene.paths
        composition.signInFinished = { _ in
            try? UnreadableRegistry.make(under: paths)
        }
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let window = try #require(composition.window)
        let process = try #require(composition.process)
        let signIn = try #require(composition.signIn)
        signIn.model.submitServer(SignInCompositionTests.server)
        await scene.settle { if case .discovering = signIn.model.state { false } else { true } }

        // Act
        signIn.model.signIn(user: "me", password: "secret")
        await scene.settle { window.pane.content.statusText == AppCopy.accountsListUnreadable || SignInCompositionTests.hasStopped(signIn.model.state) }
        let waiting = (window.pane.content.statusText, window.session == nil, composition.signIn == nil, scene.milestones.index(of: "signedIn") == nil)
        try UnreadableRegistry.restore(under: paths)
        process.signals.post(.accountsChanged)
        await scene.settle { window.session != nil }
        let shown = window.session?.surface.account
        _ = await scene.quit(composition, run: run)

        // Assert
        #expect(waiting.0 == AppCopy.accountsListUnreadable)
        #expect(waiting.1)
        #expect(waiting.2)
        #expect(waiting.3)
        #expect(shown?.userId == AppScene.me)
        #expect(scene.milestones.index(of: "signedIn") != nil)
    }

    /// Settings opening the panes of an account the window does not show gets that account's open session while the
    /// registry cannot be read, and nothing is dropped: an unreadable registry never takes a session away.
    @Test func settingsKeepsAnOpenSessionWhileTheRegistryCannotBeRead() async throws {
        // Arrange
        let open = try await Self.launchWithSecretMessage()
        let window = open.window
        try await Self.openAndLeaveTheSecondAccount(in: open)
        let parts = try #require(window.processParts)

        // Act
        try UnreadableRegistry.make(under: open.scene.paths)
        let opened = await parts.openSession(AppScene.secondAccount)
        let sessions = Set(window.openedSessions().map(\.surface.key))
        let reads = open.composition.unreadableRegistryReads
        try UnreadableRegistry.restore(under: open.scene.paths)
        await open.close()

        // Assert
        #expect(opened?.surface.key == AppScene.secondAccount)
        #expect(sessions == [open.account.key, AppScene.secondAccount])
        #expect(reads == 1)
    }

    /// Settings reads an unreadable registry as unreadable, never as no account (3.24): the pane list keeps both
    /// account rows, the second account's pane stays chosen, and a line under the rows says the list can't be read;
    /// once the registry reads again the line goes.
    @Test func settingsKeepsItsAccountRowsWhileTheRegistryCannotBeRead() async throws {
        // Arrange
        let open = try await Self.launchWithSecretMessage()
        let window = open.window
        try await Self.openAndLeaveTheSecondAccount(in: open)
        window.openSettings(.account(AppScene.secondAccount, tab: .accountInformation))
        let model = window.settingsModel
        let list = try #require(window.settings?.columns.list)
        await open.scene.settle { model.accounts.count == 2 }
        await open.commandsSettled()

        // Act
        try UnreadableRegistry.make(under: open.scene.paths)
        window.settings?.showAccounts()
        await open.scene.settle { !model.accountsReadable }
        list.refresh()
        let unreadable = (model.accounts.map(\.key), model.pane, list.rows.contains(.accountsUnreadable))
        try UnreadableRegistry.restore(under: open.scene.paths)
        window.settings?.showAccounts()
        await open.scene.settle { model.accountsReadable }
        list.refresh()
        let readable = (model.accounts.map(\.key), list.rows.contains(.accountsUnreadable))
        await open.close()

        // Assert
        #expect(unreadable.0 == [open.account.key, AppScene.secondAccount])
        #expect(unreadable.1 == .account(AppScene.secondAccount, tab: .accountInformation))
        #expect(unreadable.2)
        #expect(readable.0 == [open.account.key, AppScene.secondAccount])
        #expect(readable.1 == false)
    }

    /// The Dock reads an unreadable registry as unreadable (3.28): its badge keeps the second account's invite, the menu
    /// keeps both accounts and its first line says the list can't be read.
    @Test func theDockKeepsItsAccountsAndBadgeWhileTheRegistryCannotBeRead() async throws {
        // Arrange
        let invited = try RoomId("!invited:fabric.test")
        let open = try await WindowAccountSwitchTests.launch { scene, second in
            try await scene.invite(to: invited, name: "Invited", in: second.key)
        }
        let dock = try #require(open.composition.dock)
        await open.scene.settle { dock.accounts.count == 2 && dock.badge == .count(1) }
        await open.commandsSettled()
        let reads = dock.reads

        // Act
        try UnreadableRegistry.make(under: open.scene.paths)
        dock.refresh()
        await open.scene.settle { dock.reads > reads && !dock.accountsReadable }
        let unreadable = (dock.accounts.map(\.key), dock.badge, dock.menu().items.first?.title, dock.menu().items.first?.isEnabled)
        try UnreadableRegistry.restore(under: open.scene.paths)
        await open.close()

        // Assert
        #expect(unreadable.0 == [open.account.key, AppScene.secondAccount])
        #expect(unreadable.1 == .count(1))
        #expect(unreadable.2 == AppCopy.dockAccountsUnreadable)
        #expect(unreadable.3 == false)
    }

    /// The quit sheet reads an unreadable registry as unreadable (PN 1.10.4): it still asks about the account whose
    /// notifications would stop, which the window read last, and says the list can't be read.
    @Test func theQuitSheetAsksAboutTheLastAccountsReadWhileTheRegistryCannotBeRead() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        try #require(open.composition.agentStatus).record(.needsApproval)
        try UnreadableRegistry.make(under: open.scene.paths)

        // Act
        let asking = open.scene.begin("test.confirmQuit") { await open.composition.confirmQuit() }
        await open.scene.settle { open.window.quitSheet != nil }
        let content: QuitSheetContent? = if case .asking(let content) = open.window.quitSheet?.state { content } else { nil }
        let informative = open.window.quitAlert?.informativeText
        open.window.quitSheet?.cancel()
        let decision = await open.scene.result(of: asking)
        try UnreadableRegistry.restore(under: open.scene.paths)
        await open.close()

        // Assert
        #expect(content?.reasons.flatMap(\.accounts).map(\.account) == [open.account.key])
        #expect(content?.accountsUnreadable == true)
        #expect(informative?.hasSuffix(BannerCopy.quitAccountsUnreadable) == true)
        #expect(decision == .stay)
    }

    /// A plain file message `id` of alice's in `room`, whose original is `mxc://fabric.test/<media>`: a file opens in its
    /// own Quick Look window, which the account's departure closes (images open in the window's media viewer, C71).
    static func file(_ id: String, media: String, in room: RoomId) -> SceneMessage {
        SceneMessage(
            room: room, id: id, type: "m.room.message",
            content: #"{"msgtype":"m.file","body":"\#(media).txt","url":"mxc://fabric.test/\#(media)","info":{"mimetype":"text/plain"}}"#,
            timestamp: 1_700_000_300_000)
    }

    /// Answers the download of `mxc://fabric.test/<media>` with its bytes, at the authenticated and the legacy endpoint.
    static func answerDownloads(of media: String, on transport: CountingTransport) {
        transport.answer(.get, pathPrefix: "/_matrix/client/v1/media/download/fabric.test/\(media)", status: 200, body: #"{"file":"\#(media)"}"#)
        transport.answer(.get, pathPrefix: "/_matrix/media/v3/download/fabric.test/\(media)", status: 200, body: #"{"file":"\#(media)"}"#)
    }

    /// The media row of `event` in the window's timeline.
    static func mediaRow(_ event: String, in window: MainWindowController) throws -> TimelineItem {
        try #require(shownMediaRow(event, in: window))
    }

    /// The media row of `event` in the window's timeline, if it shows.
    static func shownMediaRow(_ event: String, in window: MainWindowController) -> TimelineItem? {
        window.timeline.displayed.first { if case .media(let media) = $0.content { media.header.event.rawValue == event } else { false } }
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
        await open.scene.settle { window.session?.surface.key == AppScene.secondAccount && window.shownFacts?.room == WindowAccountSwitchTests.others[0] }
        window.navigate(to: .room(open.account.key, .room(open.rooms[0]), via: []))
        await open.scene.settle { window.session?.surface.key == open.account.key && window.shownFacts?.room == open.rooms[0] }
    }

    /// Removes the second account from the registry, as a removal does, and waits until the window heard it.
    static func retireTheSecondAccount(in open: OpenWindow) async throws {
        let registry = try #require(open.composition.process?.registry)
        let row = try #require(try await registry.accounts().first { $0.key == AppScene.secondAccount })
        _ = try await registry.transition(AppScene.secondAccount, from: row.sequence, to: .retired(.sealingKeyLost))
        await open.scene.settle { open.window.signedInAccounts.map(\.key) == [open.account.key] }
    }
}
