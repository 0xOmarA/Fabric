import AppKit
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricPresentation
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Later on Keep Your Messages Safe never loses the recovery key (A9). Before, Later while "Making your recovery key…"
/// showed moved the page on while the action ran; the key that came back was dropped and cleared, recovery stayed set up
/// at the server with a key nobody had seen, and the reminders stopped. Now the store keeps a made key sealed until the
/// person confirms they saved it: the reminder says the key is not saved, Show Recovery Key shows the very key the
/// server's secret storage opens with, and only the confirmation ends the reminder.
///
/// The key arrives at each point around the press of Later, the order forced at the proxy: before (shown, then Later),
/// during (the server already holds the new default key, its answer is held while Later is pressed), and after (first
/// run has closed before the answer is let through, so no page is left to show it).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RecoveryKeyLaterCapabilityTests {
    /// The account-data write that makes the new key the default: once the server answered it, recovery is set up there.
    static let defaultKeyWrite = ProxyMatch(method: .put, path: "/account_data/m\\.secret_storage\\.default_key$")

    /// Before: the key is shown, Alice presses Later without typing its last group and finishes first run. The reminder
    /// says the key is not saved; its link shows the same key in Settings, which opens the server's secret storage; the
    /// confirmation there ends the reminder.
    @Test func aKeyShownAndLeftWithLaterIsOfferedAgainUntilConfirmed() async throws {
        try await SecurityPeers.run { scenario, _ in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            let pages = try await Self.keepSafe(app, alice)
            await app.act { pages.perform(.makeRecoveryKey) }
            try await app.settle("the key shown") { EncryptionRemindersCapabilityTests.key(on: pages.page) != nil }
            let shown = try #require(EncryptionRemindersCapabilityTests.key(on: pages.page))

            // Act
            await app.act { pages.perform(.skipStep) }
            try await Self.finishFirstRun(app, pages)
            try await app.settle("the reminder that the key is not saved") { app.footBanner?.content.fix == .showRecoveryKey }
            let banner = try #require(app.footBanner)
            let actions = try app.session.settings.securityActions
            await app.act { banner.link.performClick(nil) }
            try await app.settle("Settings shows the kept key") { if case .finished = actions.state { true } else { false } }
            let offered = actions.state
            let verdict = try await SecretStorageChecker.with(alice, on: scenario.server) { checker in
                try await checker.check(key: try #require(RecoveryKeyBytes.base64(of: shown)))
            }
            await app.act { actions.dismiss() }
            let confirmed = try await app.perform(.confirmRecoveryKeySaved(RecoveryKeyText(shown)))
            try await app.settle("no reminder once the key is confirmed") { app.footBanner == nil }

            // Assert
            guard case .finished(.showKeptRecoveryKey, .completed(.keptRecoveryKey(let kept))) = offered else {
                Issue.record("Show Recovery Key ended \(offered)")
                return
            }
            #expect(kept.revealForRecovery() == shown)
            #expect(verdict.consistent)
            #expect(confirmed == .completed(.recoveryKeyConfirmed))
            #expect(try app.securityOverview()?.recoveryKeyNotSaved == false)
        }
    }

    /// During: the server has stored the new default key, its answer is held, and Alice presses Later while "Making your
    /// recovery key…" shows. Once the answer is let through the key arrives with no page to show it: it is kept, the
    /// reminder says so, and the kept key opens the server's secret storage.
    @Test func aKeyArrivingWhileLaterIsPressedIsKept() async throws {
        try await SecurityPeers.run { scenario, _ in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            let pages = try await Self.keepSafe(app, alice)
            let mark = try await app.listener.logMark()
            _ = try await app.listener.addRule(Self.defaultKeyWrite, .hold(name: "default", until: .release))
            await app.act { pages.perform(.makeRecoveryKey) }
            try await Self.settleWritten(app, since: mark)

            // Act
            let making = pages.stage
            await app.act { pages.perform(.skipStep) }
            let left = pages.step
            _ = try await app.listener.release(name: "default")
            let (kept, verdict) = try await Self.keptKeyOpensStorage(app, alice, scenario)

            // Assert
            #expect(making == .makingKey)
            #expect(left == .notify)
            #expect(kept != nil)
            #expect(verdict == true)
            #expect(app.footBanner?.content.fix == .showRecoveryKey)
        }
    }

    /// After: Later is pressed while the answer is held, and first run is finished and closed before it is let through.
    /// The key is kept all the same and the reminder offers it.
    @Test func aKeyArrivingAfterFirstRunClosedIsKept() async throws {
        try await SecurityPeers.run { scenario, _ in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            let pages = try await Self.keepSafe(app, alice)
            let firstRun = try #require(try app.window.firstRun)
            let mark = try await app.listener.logMark()
            _ = try await app.listener.addRule(Self.defaultKeyWrite, .hold(name: "default", until: .release))
            await app.act { pages.perform(.makeRecoveryKey) }
            try await Self.settleWritten(app, since: mark)

            // Act
            await app.act { pages.perform(.skipStep) }
            try await Self.finishFirstRun(app, pages)
            let closed = firstRun.ended
            let letGo = try app.window.firstRun == nil
            _ = try await app.listener.release(name: "default")
            let (kept, verdict) = try await Self.keptKeyOpensStorage(app, alice, scenario)

            // Assert
            #expect(closed)
            #expect(letGo, "the window let first run go once it ended")
            #expect(kept != nil)
            #expect(verdict == true)
            #expect(app.footBanner?.content.fix == .showRecoveryKey)
        }
    }

    /// Save to File… on the key: the panel opens on the window that shows first run, which covers the account's window
    /// after a first sign-in; the page says the key was saved only once the file holds it, flushed and read back; a place that
    /// cannot be written says so and leaves the key on the page, and Continue stays off until the last group is typed.
    @Test func saveToFileSaysWhetherTheFileHoldsTheKey() async throws {
        try await SecurityPeers.run { scenario, _ in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            let pages = try await Self.keepSafe(app, alice)
            await app.act { pages.perform(.makeRecoveryKey) }
            try await app.settle("the key shown") { EncryptionRemindersCapabilityTests.key(on: pages.page) != nil }
            let shown = try #require(EncryptionRemindersCapabilityTests.key(on: pages.page))
            let folder = try TestScratch.newFolder(named: "recovery-key-file")
            let good = folder.appending(path: "Fabric Recovery Key.txt")
            let bad = folder.appending(path: "missing folder").appending(path: "Fabric Recovery Key.txt")

            // Act
            app.files.destination = bad
            await app.act { pages.perform(.saveRecoveryKey) }
            let failed = Self.notice(on: pages.page)
            let keyAfterFailure = EncryptionRemindersCapabilityTests.key(on: pages.page)
            let continueAfterFailure = pages.page.footer.trailing?.isEnabled
            app.files.destination = good
            await app.act { pages.perform(.saveRecoveryKey) }
            let saved = Self.notice(on: pages.page)
            let written = try String(contentsOf: good, encoding: .utf8)
            let panelWindows = app.files.exportWindows
            let accountWindow = try app.window.window

            // Assert
            #expect(failed == .refusal(SetupCopy.recoveryKeyNotSaved(to: "Fabric Recovery Key.txt")))
            #expect(keyAfterFailure == shown)
            #expect(continueAfterFailure == false)
            #expect(saved == .done(SetupCopy.recoveryKeySaved(to: "Fabric Recovery Key.txt")))
            #expect(written == shown + "\n")
            #expect(panelWindows.count == 2)
            #expect(panelWindows.allSatisfy { $0 != nil && $0 === accountWindow }, "the save panel was not asked on the window that shows first run")
        }
    }

    /// The notice a page shows, if any.
    static func notice(on page: SetupPage) -> SetupNotice? {
        page.parts.lazy.compactMap { part -> SetupNotice? in if case .notice(let notice) = part { notice } else { nil } }.first
    }

    /// Signs Alice in on a new account and settles on Keep Your Messages Safe; its pages.
    static func keepSafe(_ app: CapabilityApp, _ alice: TestAccount) async throws -> FirstRunController {
        _ = try await app.signIn(alice, keepingFirstRun: true)
        let window = try app.window
        try await app.settle("Keep Your Messages Safe offered") { window.firstRun?.controller?.step == .keepSafe }
        return try #require(window.firstRun?.controller)
    }

    /// Skips Get Notified's two halves and presses Done.
    static func finishFirstRun(_ app: CapabilityApp, _ pages: FirstRunController) async throws {
        try await app.settle("Get Notified shown") { pages.step == .notify }
        await app.act { pages.perform(.skipStep) }
        await app.act { pages.perform(.skipStep) }
        await app.act { pages.perform(.finish) }
    }

    /// Settles until the default-key write reached the server, whose answer the proxy holds.
    static func settleWritten(_ app: CapabilityApp, since mark: Int) async throws {
        try await app.settle("the default key written, its answer held", untilAsync: {
            ((try? await app.listener.log(since: mark)) ?? []).contains { $0.method == "PUT" && $0.path.hasSuffix("/account_data/m.secret_storage.default_key") }
        })
    }

    /// Settles until the overview says the key is not saved and the reminder offers it; then the kept key, and whether it
    /// opens the secret storage tuwunel holds.
    static func keptKeyOpensStorage(_ app: CapabilityApp, _ alice: TestAccount, _ scenario: CapabilityScenario) async throws -> (String?, Bool?) {
        // A sync that backed off while requests were held waits on the app's clock: moved to each next deadline, a
        // bounded virtual ten minutes in all, until the synced default key lets the overview offer the kept key.
        let waited = try await app.advanceUntil(.seconds(600), clock: WallVirtual(app: app)) {
            (try? app.securityOverview())??.recoveryKeyNotSaved == true && app.footBanner?.content.fix == .showRecoveryKey
        }
        guard waited != nil else {
            let overview = try? app.securityOverview()
            Issue.record("never offered: recovery \(String(describing: overview?.recovery)), not saved \(String(describing: overview?.recoveryKeyNotSaved)), banner \(String(describing: app.footBanner?.content.fix))")
            return (nil, nil)
        }
        let shown = try await app.perform(.showKeptRecoveryKey)
        guard case .completed(.keptRecoveryKey(let kept)) = shown else {
            Issue.record("Show Recovery Key ended \(shown)")
            return (nil, nil)
        }
        let text = kept.revealForRecovery()
        let raw = try #require(RecoveryKeyBytes.base64(of: text))
        let verdict = try await SecretStorageChecker.with(alice, on: scenario.server) { checker in try await checker.check(key: raw) }
        return (text, verdict.consistent)
    }
}
