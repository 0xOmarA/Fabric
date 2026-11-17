import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// A new account is the app's to own and sync at once (ES 1.4.3, EI 1.9). A password sign-in in the composed app is
/// followed by this process owning the account and sending its first `/sync`, within the scene's patience of one second
/// on its own clock, even while the launch's sweep of ended processes' decrypted files has not finished. That sweep
/// lists the whole temporary folder, which took 0.3 to 1.9 seconds on a busy Mac (and 50 seconds once). It ran in front
/// of the account loop, so a sign-in made during it left the account unowned, and its window saying "Waiting for the
/// Keychain…", until the sweep ended.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SignInOwnershipTimingTests {
    /// The first sync's path.
    static let sync = "/_matrix/client/v3/sync"

    /// With the sweep held open from launch until after the check, a sign-in made once the app has settled is owned and
    /// sends its first `/sync` with at most one second of the scene's clock passed. The scene rests before the sign-in, as
    /// in the app, where a person types for seconds: everything the launch started has run or parked before the account
    /// exists.
    @Test func newAccountIsOwnedAndSyncsWithinASecondWhileThePlaintextSweepRuns() async throws {
        // Arrange
        let release = WakeSignal()
        let scene = try AppScene(plaintextSweep: .after(release))
        SignInCompositionTests.scriptHomeserver(on: scene.transport, flows: #"[{"type":"m.login.password"}]"#)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let signIn = try #require(composition.signIn)
        signIn.model.submitServer(SignInCompositionTests.server)
        await scene.settle { if case .discovering = signIn.model.state { false } else { true } }
        let restedBeforeSignIn = await scene.rest()
        signIn.model.signIn(user: "me", password: "secret")
        await scene.settle { composition.window?.session != nil }
        let account = try #require(composition.window?.session?.surface.account.key)
        let coordinator = try #require(composition.process?.runtime.coordinator)
        let signedIn = scene.time.continuous.now

        // Act
        await scene.settle(untilAsync: {
            await coordinator.runtime(of: account) != nil && scene.transport.paths.contains(Self.sync)
        })
        let owned = await coordinator.runtime(of: account) != nil
        let synced = scene.transport.paths.contains(Self.sync)
        let elapsed = signedIn.duration(to: scene.time.continuous.now)
        release.notify()
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(restedBeforeSignIn == .resting)
        #expect(scene.milestones.index(of: "signedIn") != nil)
        #expect(owned, "this process does not own the new account")
        #expect(synced, "the new account's first /sync was not sent")
        #expect(elapsed <= .seconds(1), "the new account was owned and synced \(elapsed) after sign-in")
        #expect(end == .quit)
    }
}
