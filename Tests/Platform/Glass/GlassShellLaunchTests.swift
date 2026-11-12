import AppKit
import Foundation
import Testing

/// The open configuration of the glass shell (`GlassProbeShell.openConfiguration`): LaunchServices starts the shell
/// outside the run's environment, so the run's window-screen request and signpost switch go with the open, and nothing
/// else of the environment. Pure: nothing is opened, so the suite needs no opt-in, and no check here names the glass-shell
/// probe (`GlassProbeShell.open` adds it), which would make it one that takes focus.
@Suite
struct GlassShellLaunchTests {
    /// A quiet run on the built-in display opens the shell with both settings, so the shell, which links FabricStore,
    /// FabricRuntime and FabricUI, makes no signposts and shows its window on the built-in display.
    @Test func shellOpensWithTheRunsSignpostSwitchAndWindowScreen() {
        // Arrange
        let environment = ["FABRIC_SIGNPOSTS": "off", "FABRIC_WINDOW_SCREEN": "builtin", "HOME": "/Users/someone"]

        // Act
        let configuration = GlassProbeShell.openConfiguration(environment: environment)

        // Assert
        #expect(configuration.environment == ["FABRIC_SIGNPOSTS": "off", "FABRIC_WINDOW_SCREEN": "builtin"])
        #expect(configuration.createsNewApplicationInstance)
        #expect(!configuration.activates)
    }

    /// The switch goes on by itself when the run asks for no display.
    @Test func shellOpensWithTheSignpostSwitchAlone() {
        // Arrange
        let environment = ["FABRIC_SIGNPOSTS": "off", "HOME": "/Users/someone"]

        // Act
        let configuration = GlassProbeShell.openConfiguration(environment: environment)

        // Assert
        #expect(configuration.environment == ["FABRIC_SIGNPOSTS": "off"])
        #expect(configuration.activates)
    }
}
