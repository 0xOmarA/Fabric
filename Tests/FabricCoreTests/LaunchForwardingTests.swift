import FabricCore
import Testing

/// `LaunchForwarding`: what a process LaunchServices or launchd starts is given of the run's settings, which it would
/// otherwise not inherit.
@Suite
struct LaunchForwardingTests {
    /// The window-screen request and the signpost switch go on as variables and as `open --env` in name order; nothing
    /// else of the environment goes with them.
    @Test func bothSettingsArePassedOnAndNothingElse() {
        let environment = ["FABRIC_WINDOW_SCREEN": "builtin", "FABRIC_SIGNPOSTS": "off", "HOME": "/Users/someone"]

        let variables = LaunchForwarding.variables(from: environment)
        let arguments = LaunchForwarding.openArguments(from: environment)

        #expect(variables == ["FABRIC_WINDOW_SCREEN": "builtin", "FABRIC_SIGNPOSTS": "off"])
        #expect(arguments == ["--env", "FABRIC_SIGNPOSTS=off", "--env", "FABRIC_WINDOW_SCREEN=builtin"])
    }

    /// Each setting goes on by itself when the other is unset.
    @Test func eachSettingIsPassedOnWithoutTheOther() {
        let signpostsOnly = ["FABRIC_SIGNPOSTS": "off"]
        let screenOnly = ["FABRIC_WINDOW_SCREEN": "builtin"]

        let signposts = LaunchForwarding.openArguments(from: signpostsOnly)
        let screen = LaunchForwarding.openArguments(from: screenOnly)

        #expect(signposts == ["--env", "FABRIC_SIGNPOSTS=off"])
        #expect(screen == ["--env", "FABRIC_WINDOW_SCREEN=builtin"])
    }

    /// Without either setting nothing is passed on.
    @Test func unsetSettingsPassNothingOn() {
        let environment = ["HOME": "/Users/someone"]

        let variables = LaunchForwarding.variables(from: environment)
        let arguments = LaunchForwarding.openArguments(from: environment)

        #expect(variables.isEmpty)
        #expect(arguments.isEmpty)
    }

    /// A run leaves both settings in files for a process launchd starts (the platform probe's agent), each under its
    /// own name, and nothing else of the environment.
    @Test func bothSettingsAreStoredForAProcessLaunchdStarts() {
        let environment = ["FABRIC_WINDOW_SCREEN": "builtin", "FABRIC_SIGNPOSTS": "off", "HOME": "/Users/someone"]

        let stored = LaunchForwarding.storedSettings(of: environment)
        let unset = LaunchForwarding.storedSettings(of: ["HOME": "/Users/someone"])

        #expect(stored == ["window-screen-request": "builtin", "signpost-switch": "off"])
        #expect(unset.isEmpty)
    }

    /// A process started without the run's environment takes both settings on from their files, trimmed, so the
    /// agent launchd starts and the UI roles it launches signpost no more than the run does.
    @Test func aProcessStartedWithoutTheSettingsTakesBothOnFromTheirFiles() {
        let files = ["window-screen-request": "builtin\n", "signpost-switch": "off\n"]
        let bare = ["HOME": "/Users/someone"]

        let adopted = LaunchForwarding.adopting({ files[$0] }, into: bare)

        #expect(adopted == ["HOME": "/Users/someone", "FABRIC_WINDOW_SCREEN": "builtin", "FABRIC_SIGNPOSTS": "off"])
        #expect(LaunchForwarding.variables(from: adopted) == ["FABRIC_WINDOW_SCREEN": "builtin", "FABRIC_SIGNPOSTS": "off"])
    }

    /// A setting the process was started with wins over its file, and an empty or missing file adds nothing.
    @Test func aSettingTheProcessWasStartedWithWinsAndEmptyFilesAddNothing() {
        let started = ["FABRIC_SIGNPOSTS": "on"]
        let files = ["window-screen-request": " \n", "signpost-switch": "off"]

        let kept = LaunchForwarding.adopting({ files[$0] }, into: started)
        let missing = LaunchForwarding.adopting({ _ in nil }, into: started)

        #expect(kept == ["FABRIC_SIGNPOSTS": "on"])
        #expect(missing == ["FABRIC_SIGNPOSTS": "on"])
    }

    /// What a run stores is exactly what a process started without it takes on: the round trip loses no setting.
    @Test func storedSettingsRoundTripIntoAProcessStartedWithoutThem() {
        let run = ["FABRIC_WINDOW_SCREEN": "builtin", "FABRIC_SIGNPOSTS": "off", "PATH": "/usr/bin"]
        let stored = LaunchForwarding.storedSettings(of: run)

        let adopted = LaunchForwarding.adopting({ stored[$0] }, into: [:])

        #expect(adopted == LaunchForwarding.variables(from: run))
    }
}
