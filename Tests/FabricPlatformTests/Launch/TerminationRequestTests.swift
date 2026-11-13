import CoreServices
import FabricPlatform
import Testing

/// The reason of a quit Apple event (PN 1.2.4): loginwindow's six codes are the end of the session; no reason (the Dock,
/// a script, Activity Monitor; the Quit menu item sends no event) and any other code are a request to quit Fabric.
struct TerminationRequestTests {
    /// Each of log out, the log-out dialog, restart, its dialog, shut down and its dialog ends the session; anything
    /// else, absent included, asks to quit Fabric.
    @Test func loginwindowsReasonsEndTheSessionAndEverythingElseAsksToQuit() {
        // Arrange
        let sessionEnds: [OSType] = [kAELogOut, kAEReallyLogOut, kAEShowRestartDialog, kAEShowShutdownDialog, kAERestart, kAEShutDown]
        let others: [OSType?] = [nil, OSType(kAEQuitApplication), OSType(kAEOpenApplication), 0]

        // Act
        let ended = sessionEnds.map { TerminationRequest.of(reason: $0) }
        let asked = others.map { TerminationRequest.of(reason: $0) }

        // Assert
        #expect(ended == Array(repeating: .sessionEnds, count: 6))
        #expect(asked == Array(repeating: .quitFabric, count: 4))
    }
}
