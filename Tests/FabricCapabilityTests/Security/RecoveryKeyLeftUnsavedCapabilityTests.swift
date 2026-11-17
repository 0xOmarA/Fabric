import AppKit
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A recovery key Settings shows leaves the window and memory when the person leaves it unconfirmed, and is never
/// counted as saved (the lead's decision of 2026-11-16), through the app as it ships against a real server: choosing
/// another pane, or closing Settings, while the key shows asks nothing, drops the key's text, leaves the reminder that
/// the key is not saved, and Show Recovery Key… brings the same key back.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RecoveryKeyLeftUnsavedCapabilityTests {
    /// Alice sets up recovery in Settings › Privacy & Security and the key shows. Choosing Notifications shows that pane
    /// and drops the key; the overview still says it is not saved. Back in Privacy & Security, Show Recovery Key… shows
    /// the same key; closing the window drops it again, and still nothing counts it saved.
    @Test func leavingWhileTheKeyShowsDropsItsTextAndShowRecoveryKeyBringsItBack() async throws {
        try await SecurityPeers.run { scenario, _ in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settle(identity: "This Mac verified by its own identity") { $0 == .verified }
            let window = try app.window
            await app.act { window.openSettings(.privacyAndSecurity) }
            let settings = try #require(window.settings)
            let actions = try app.session.settings.securityActions
            await app.act { actions.begin(.setUpRecovery(.randomKey)) }
            try await app.settle("the recovery key shown") { (try? app.session.settings.showsRecoveryKey) == true }
            guard case .finished(_, .completed(.recoveryKeyCreated(let made?))) = actions.state else {
                Issue.record("Set Up Recovery ended \(actions.state)")
                return
            }

            // Act
            await app.act { settings.model.select(.notifications) }
            let paneAfterLeaving = settings.model.pane
            let stateAfterLeaving = actions.state
            try await app.settle("the reminder that the key is not saved") { (try? app.securityOverview()?.recoveryKeyNotSaved) == true }
            await app.act { settings.model.select(.privacyAndSecurity) }
            await app.act { actions.begin(.showKeptRecoveryKey) }
            try await app.settle("the kept key shown") { if case .finished = actions.state { true } else { false } }
            let shownAgain = actions.state
            await app.act { settings.window?.performClose(nil) }
            let presenceAfterClose = settings.model.presence
            let stateAfterClose = actions.state
            let notSavedAfterClose = try app.securityOverview()?.recoveryKeyNotSaved
            let asked = app.prompts.confirmations

            // Assert
            #expect(paneAfterLeaving == .notifications)
            #expect(stateAfterLeaving == .idle)
            guard case .finished(.showKeptRecoveryKey, .completed(.keptRecoveryKey(let kept))) = shownAgain else {
                Issue.record("Show Recovery Key ended \(shownAgain)")
                return
            }
            #expect(kept.revealForRecovery() == made.revealForRecovery())
            #expect(presenceAfterClose == .closed)
            #expect(stateAfterClose == .idle)
            #expect(notSavedAfterClose == true)
            #expect(asked.isEmpty)
        }
    }
}
