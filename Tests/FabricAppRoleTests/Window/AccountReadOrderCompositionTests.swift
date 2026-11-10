import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Registry reads that end out of order, through the production composition (DESIGN.md 3.19): the read an opening makes
/// to confirm an account, the launch's read and the sign-in's read, each overtaken by a newer read that applied first.
/// The oracles are the window's sessions, scopes and content, the surfaces' census and the Dock's accounts.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AccountReadOrderCompositionTests {
    /// A navigation opens the second account. Once its surface opened, the read of the registry that confirms it is
    /// still signed in has read the registry, still listing it, when the account is removed and Settings' refresh reads
    /// the registry again and applies the departure. The confirming read is older than the rows the window took, so the
    /// open keeps nothing: its surface closes, no session of the second account is kept or shown, it has no live scope,
    /// and the navigation says it is not signed in. Taking the confirming read's rows would give the departed account a
    /// session and a live scope again.
    @Test func anOpenWhoseConfirmingReadADepartureOvertookKeepsNoSession() async throws {
        // Arrange
        let open = try await WindowAccountSwitchTests.launch()
        let window = open.window
        let parts = try #require(window.processParts)
        let surfaces = try #require(open.composition.process?.environment.resources).counter(AccountSurface.liveSurfaces)
        let steps = OpenSteps()
        open.composition.surfaceOpened = { account in
            if account == AppScene.secondAccount {
                steps.surfaceOpened = true
            }
        }
        open.composition.accountListed = { account in
            guard account == AppScene.secondAccount, steps.surfaceOpened, steps.refresh == nil else {
                return
            }
            try? await AccountLeavingCompositionTests.retireQuietly(AppScene.secondAccount, in: open)
            steps.refresh = await parts.refreshAccounts()
        }

        // Act
        window.navigate(to: .room(AppScene.secondAccount, .room(WindowAccountSwitchTests.others[0]), via: []))
        await open.scene.settle {
            steps.refresh != nil && (window.statistics.signedOutRefusals == 1 || window.session?.surface.key == AppScene.secondAccount)
        }
        await open.commandsSettled()
        let after = (
            window.openedSessions().map(\.surface.key), window.scopes.admits(AppScene.secondAccount), window.accountScope(of: AppScene.secondAccount).isLive,
            window.session?.surface.key, surfaces.current, open.scene.prompts.informations
        )
        await open.close()

        // Assert
        #expect(steps.refresh == .read)
        #expect(after.0 == [open.account.key])
        #expect(after.1 == false)
        #expect(after.2 == false)
        #expect(after.3 == open.account.key)
        #expect(after.4 == 1)
        #expect(after.5 == [AppCopy.accountNotSignedIn])
    }

    /// Settings' refresh reads the registry once the process is open, while the launch's own read has read it and shown
    /// nothing yet: the refresh's read applies first, and the launch's read is then older than the rows the window took.
    /// The launch still shows the account, from the window's rows; a launch that gave up with its read would leave the
    /// window showing nothing, since applying the refresh's rows shows no account of its own.
    @Test func aLaunchWhoseReadSettingsRefreshOvertookStillShowsTheAccount() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn()
        try await scene.join([SceneRoom(room: try RoomId("!room0:fabric.test"), name: "Room 0")], in: account.key)
        let composition = scene.composition()
        let steps = OpenSteps()
        composition.launchAccountsRead = { [weak composition] in
            steps.refresh = await composition?.window?.processParts?.refreshAccounts()
        }

        // Act
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let window = try #require(composition.window)
        let shown = (window.session?.surface.key, window.signedInAccounts.map(\.key), composition.signIn == nil)
        _ = await scene.quit(composition, run: run)

        // Assert
        #expect(steps.refresh == .read)
        #expect(shown.0 == account.key)
        #expect(shown.1 == [account.key])
        #expect(shown.2)
    }

    /// On an empty Mac, Settings' refresh has read the registry (no account) and is held when the sign-in creates the
    /// account; the Dock's own read lists it, and the read of the change the sign-in signalled is held too. The refresh's
    /// rows then apply, which drops the new account from the Dock, and the sign-in's own read, newer than both, applies
    /// next: the Dock lists the new account again at once (read before the held change read, the only other read that
    /// would list it, may run). A sign-in that took its rows without telling the Dock would leave the account out of the
    /// Dock until the registry next changed.
    @Test func aSignInsReadThatAppliesListsTheNewAccountInTheDockAgain() async throws {
        // Arrange
        let scene = try AppScene()
        SignInCompositionTests.scriptHomeserver(on: scene.transport, flows: #"[{"type":"m.login.password"}]"#)
        let composition = scene.composition()
        let older = HeldGate()
        let later = HeldGate()
        let signing = HeldGate()
        scene.waitEndedOnlyByTheTest(HeldGate.wait)
        composition.signInFinished = { _ in
            await signing.pass()
        }
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let window = try #require(composition.window)
        let dock = try #require(composition.dock)
        let parts = try #require(window.processParts)
        let signIn = try #require(composition.signIn)
        let reads = OpenSteps()
        composition.accountsRead = {
            reads.count += 1
            await (reads.count == 1 ? older : later).pass()
        }
        let refresh = scene.begin("test.refresh") { await parts.refreshAccounts() }
        await scene.settle { older.waiting == 1 }
        signIn.model.submitServer(SignInCompositionTests.server)
        await scene.settle { if case .discovering = signIn.model.state { false } else { true } }
        signIn.model.signIn(user: "me", password: "secret")
        await scene.settle { signing.waiting == 1 && dock.accounts.count == 1 }
        let listedOnceCreated = dock.accounts.map(\.key)

        // Act
        older.release()
        await scene.settle { dock.accounts.isEmpty }
        signing.release()
        await scene.settle { window.session != nil }
        _ = await scene.rest()
        let afterTheSignIn = (dock.accounts.map(\.key), window.signedInAccounts.map(\.key), window.session?.surface.key)
        later.release()
        let refreshed = await scene.result(of: refresh)
        _ = await scene.quit(composition, run: run)

        // Assert
        #expect(listedOnceCreated.count == 1)
        #expect(afterTheSignIn.0 == listedOnceCreated)
        #expect(afterTheSignIn.1 == listedOnceCreated)
        #expect(afterTheSignIn.2 == listedOnceCreated.first)
        #expect(refreshed == .read)
    }
}

extension AccountReadOrderCompositionTests {
    /// The signed-in account has a conversation switch set and Settings is open. Add Account… signs in a second account,
    /// held once it was created, which the window and Settings then list beside the first. The first account is
    /// removed, and the read of that change has read the registry and is held, so both still list it. The sign-in's
    /// own read then begins, is the newest and applies: the window and Settings list only the new account, and the
    /// removed account's conversation switches went with it, as they go when a change's read sees an account leave. A
    /// sign-in that took only the signed-in rows would keep the switches until the registry next changed; one that did
    /// not list the accounts again would leave Settings naming the removed account.
    @Test func aSignInsReadThatDropsAnAccountListsSettingsAgainAndDropsItsSwitches() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let window = open.window
        let first = open.account.key
        let room = open.rooms[0]
        let switches = window.parts.conversations
        switches.set(.readReceipts, of: room, account: first, to: false)
        SignInCompositionTests.scriptHomeserver(on: open.scene.transport, flows: #"[{"type":"m.login.password"}]"#)
        open.scene.transport.answer(
            .post, "/_matrix/client/v3/login", status: 200,
            body: #"{"user_id":"@noor:fabric.test","access_token":"noor-token","device_id":"NOORDEVICE"}"#)
        window.openSettings(.notifications)
        await open.scene.settle { window.settings?.model.accounts.map(\.key) == [first] }
        let parts = try #require(window.processParts)
        let signing = HeldGate()
        let change = HeldGate()
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        open.composition.signInFinished = { _ in
            await signing.pass()
        }
        // Add Account… as the menu runs it, inside a task of the scene's clock, so the sign-in's model counts its work
        // there (`ModelTasks` takes the activity of the task that builds it) and the scene waits for the account's creation.
        await open.scene.settled { parts.addAccount() }
        let signIn = try #require(open.composition.signIn)
        signIn.model.submitServer(SignInCompositionTests.server)
        await open.scene.settle { if case .discovering = signIn.model.state { false } else { true } }
        signIn.model.signIn(user: "noor", password: "secret")
        await open.scene.settle { signing.waiting == 1 && window.signedInAccounts.count == 2 && window.settings?.model.accounts.count == 2 }
        let created = window.signedInAccounts.map(\.key).filter { $0 != first }
        open.composition.accountsRead = {
            await change.pass()
        }
        try await AccountLeavingCompositionTests.retire(first, in: open)
        await open.scene.settle { change.waiting == 1 }
        let listedWhileHeld = (window.signedInAccounts.map(\.key), window.settings?.model.accounts.map(\.key), switches.value(.readReceipts, of: room, account: first))

        // Act
        signing.release()
        await open.scene.settle { window.session?.surface.key == created.first && window.settings?.model.accounts.map(\.key) == created }
        let after = (
            window.session?.surface.key, window.signedInAccounts.map(\.key), window.settings?.model.accounts.map(\.key),
            switches.value(.readReceipts, of: room, account: first)
        )
        change.release()
        await open.close()

        // Assert
        #expect(created.count == 1)
        #expect(Set(listedWhileHeld.0) == Set([first] + created))
        #expect(Set(listedWhileHeld.1 ?? []) == Set([first] + created))
        #expect(listedWhileHeld.2 == false)
        #expect(after.0 == created.first)
        #expect(after.1 == created)
        #expect(after.2 == created)
        #expect(after.3 == nil)
    }
}

/// What a test's hooks saw of the composition's steps.
@MainActor
private final class OpenSteps {
    /// Whether the second account's surface opened.
    var surfaceOpened = false
    /// How Settings' refresh the test ran ended.
    var refresh: AccountsRefresh?
    /// How many registry reads reached the test's hook.
    var count = 0
}
