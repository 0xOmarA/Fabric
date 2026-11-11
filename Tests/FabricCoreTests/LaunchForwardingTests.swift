import FabricCore
import Testing

/// `LaunchForwarding`: what a process LaunchServices or launchd starts is given of the run's settings, which it would
/// otherwise not inherit.
@Suite
struct LaunchForwardingTests {
    /// The window-screen request and the signpost switch go on as variables and as `open --env` in name order; nothing
    /// else of the environment goes with them.
    @Test func bothSettingsArePassedOnAndNothingElse() {
        // Arrange
        let environment = ["FABRIC_WINDOW_SCREEN": "builtin", "FABRIC_SIGNPOSTS": "off", "HOME": "/Users/someone"]

        // Act
        let variables = LaunchForwarding.variables(from: environment)
        let arguments = LaunchForwarding.openArguments(from: environment)

        // Assert
        #expect(variables == ["FABRIC_WINDOW_SCREEN": "builtin", "FABRIC_SIGNPOSTS": "off"])
        #expect(arguments == ["--env", "FABRIC_SIGNPOSTS=off", "--env", "FABRIC_WINDOW_SCREEN=builtin"])
    }

    /// Each setting goes on by itself when the other is unset.
    @Test func eachSettingIsPassedOnWithoutTheOther() {
        // Arrange
        let signpostsOnly = ["FABRIC_SIGNPOSTS": "off"]
        let screenOnly = ["FABRIC_WINDOW_SCREEN": "builtin"]

        // Act
        let signposts = LaunchForwarding.openArguments(from: signpostsOnly)
        let screen = LaunchForwarding.openArguments(from: screenOnly)

        // Assert
        #expect(signposts == ["--env", "FABRIC_SIGNPOSTS=off"])
        #expect(screen == ["--env", "FABRIC_WINDOW_SCREEN=builtin"])
    }

    /// Without either setting nothing is passed on.
    @Test func unsetSettingsPassNothingOn() {
        // Arrange
        let environment = ["HOME": "/Users/someone"]

        // Act
        let variables = LaunchForwarding.variables(from: environment)
        let arguments = LaunchForwarding.openArguments(from: environment)

        // Assert
        #expect(variables.isEmpty)
        #expect(arguments.isEmpty)
    }
}
