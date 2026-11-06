import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// `DesignScene` (DESIGN.md 5.2, 5.4; W14.17): the production app role over the corpus's in-process worlds on one manual
/// clock, signed in through the sign-in form, rendering its own window offscreen. These checks hold for every window
/// wave 14 builds: a scene ends quiescent, renders are sRGB, no window is ever on screen, a render of real data is not
/// blank, and row 19's notification tier is selected from the presenter's answer alone.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DesignSceneTests {
    /// A scene that signed Noor in through the form and synced ends with its app quit, no sleeper on its clock, no
    /// tracked task alive and no file or database connection the app opened still open (lint L24 keeps it from starting
    /// a process at all).
    @Test
    func designSceneEndsQuiescent() async throws {
        // Arrange
        let presenter = DesignScenePresenter.quiet

        // Act
        let run = try await DesignScene.run(presenter: presenter) { scene in
            _ = try await scene.signIn()
            await scene.rest()
        }

        // Assert
        #expect(run.end.launched)
        #expect(run.end.phase == "ended", "\(run.end)")
        #expect(run.end.sleepers.isEmpty, "\(run.end)")
        #expect(run.end.busyTasks == 0 && run.end.liveTasks == 0, "\(run.end)")
        #expect(run.end.openFiles.isEmpty, "\(run.end)")
    }
}
