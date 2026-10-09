import AppKit
import FabricAppRole
import FabricPlatform
import FabricTestScratchTesting
import Foundation
import Testing

/// A start whose operating-system parts cannot be described (`AppSystem.production` throws: not an assembled bundle,
/// no data root) never runs the composition; the window says so and Quit still ends the app.
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(1)))
struct StartupFailureTests {
    /// The role marks the composition failed before AppKit runs, so `applicationShouldTerminate` answers
    /// `terminateNow`: no `terminate` event goes to a role task that was never started, and Quit never hangs.
    @Test func startupFailureBeforeCompositionLetsQuitTerminateAtOnce() async throws {
        // Arrange
        let scene = try AppScene()
        let composition = scene.composition()
        let events = AppEvents()
        let delegate = AppDelegate(composition: composition, events: events)
        composition.prepareWindow()

        // Act
        composition.failBeforeComposing(.notAnAssembledBundle(.absent))
        let reply = delegate.applicationShouldTerminate(NSApplication.shared)

        // Assert
        #expect(reply == .terminateNow)
        #expect(composition.phase == .failed)
        #expect(composition.window?.pane.content.statusText == AppCopy.startupFailed)
    }
}

extension PaneContent {
    /// The status line shown, when the pane shows one.
    var statusText: String? {
        guard case .status(let text) = self else {
            return nil
        }
        return text
    }
}
