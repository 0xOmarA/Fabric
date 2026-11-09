import FabricCore
import Testing

/// `WindowScreenRequest`: whether an environment asks for the built-in display, and the request passed on to a process
/// LaunchServices starts, which inherits none of the caller's environment.
@Suite
struct WindowScreenRequestTests {
    /// `builtin`, in any case, asks for the built-in display; another value or none does not.
    @Test func onlyBuiltinAsksForTheBuiltInDisplay() {
        // Arrange
        let environments: [[String: String]] = [
            ["FABRIC_WINDOW_SCREEN": "builtin"], ["FABRIC_WINDOW_SCREEN": "Builtin"], ["FABRIC_WINDOW_SCREEN": "main"], [:],
        ]

        // Act
        let answers = environments.map(WindowScreenRequest.asksForBuiltin)

        // Assert
        #expect(answers == [true, true, false, false])
    }

    /// A set request is passed on as the variable and as `open --env`; nothing else of the environment goes with it.
    @Test func setRequestIsPassedOnAlone() {
        // Arrange
        let environment = ["FABRIC_WINDOW_SCREEN": "builtin", "HOME": "/Users/someone"]

        // Act
        let forwarded = WindowScreenRequest.forwarded(from: environment)
        let arguments = WindowScreenRequest.openArguments(from: environment)

        // Assert
        #expect(forwarded == ["FABRIC_WINDOW_SCREEN": "builtin"])
        #expect(arguments == ["--env", "FABRIC_WINDOW_SCREEN=builtin"])
    }

    /// Without the request nothing is passed on.
    @Test func unsetRequestPassesNothingOn() {
        // Arrange
        let environment = ["HOME": "/Users/someone"]

        // Act
        let forwarded = WindowScreenRequest.forwarded(from: environment)
        let arguments = WindowScreenRequest.openArguments(from: environment)

        // Assert
        #expect(forwarded.isEmpty)
        #expect(arguments.isEmpty)
    }
}
