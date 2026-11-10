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

    /// Windows the run cannot place are ruled out when the run asks for the built-in display and a display that is not
    /// the built-in one is attached: beside the built-in display, or alone or with another external one when the lid is
    /// closed, where another app's window would show on the person's external display. Not with the built-in display
    /// alone, with no display, or without the request.
    @Test func unplacedWindowsAreRuledOutWheneverAnExternalDisplayIsAttached() {
        // Arrange
        let asked = ["FABRIC_WINDOW_SCREEN": "builtin"]
        let cases: [([String: String], [Bool])] = [
            (asked, [false, true]), (asked, [true, false, false]), (asked, [false]), (asked, [false, false]), (asked, [true]), (asked, []),
            ([:], [false, true]), (["FABRIC_WINDOW_SCREEN": "main"], [false]),
        ]

        // Act
        let answers = cases.map { WindowScreenRequest.forbidsUnplacedWindows($0.0, displays: $0.1) }

        // Assert
        #expect(answers == [true, true, true, true, false, false, false, false])
    }

    /// A process of the run may activate only while the run does not ask for the built-in display, in any case of the
    /// value; another value or none allows it. The displays play no part: the person's focus is theirs with one display.
    @Test func activationIsAllowedOnlyWithoutTheBuiltInRequest() {
        // Arrange
        let environments: [[String: String]] = [
            ["FABRIC_WINDOW_SCREEN": "builtin"], ["FABRIC_WINDOW_SCREEN": "BUILTIN"], ["FABRIC_WINDOW_SCREEN": "main"], ["HOME": "/Users/someone"],
        ]

        // Act
        let answers = environments.map(WindowScreenRequest.allowsActivation)

        // Assert
        #expect(answers == [false, false, true, true])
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

    /// A process started without the request takes on the stored one, trimmed; one started with a request keeps its
    /// own; an empty or missing file gives nothing.
    @Test func storedRequestIsAdoptedOnlyWithoutOne() {
        // Arrange
        let bare = ["HOME": "/Users/someone"]
        let requested = ["FABRIC_WINDOW_SCREEN": "main"]

        // Act
        let adopted = WindowScreenRequest.adoption(of: "builtin\n", in: bare)
        let kept = WindowScreenRequest.adoption(of: "builtin", in: requested)
        let empty = WindowScreenRequest.adoption(of: " \n", in: bare)
        let missing = WindowScreenRequest.adoption(of: nil, in: bare)

        // Assert
        #expect(adopted == "builtin")
        #expect(kept == nil)
        #expect(empty == nil)
        #expect(missing == nil)
    }

    /// Taking on a stored request adds the variable to the environment and keeps the rest; with nothing stored the
    /// environment is unchanged.
    @Test func adoptingAddsTheStoredRequestToTheEnvironment() {
        // Arrange
        let bare = ["HOME": "/Users/someone"]

        // Act
        let adopted = WindowScreenRequest.adopting("builtin", into: bare)
        let unchanged = WindowScreenRequest.adopting(nil, into: bare)

        // Assert
        #expect(adopted == ["HOME": "/Users/someone", "FABRIC_WINDOW_SCREEN": "builtin"])
        #expect(unchanged == bare)
    }
}
