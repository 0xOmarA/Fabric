import AppKit
import FabricPlatform
import FabricRuntime
import FabricTestTime
import ServiceManagement
import Testing

/// The launch of a fresh UI-role instance and the background item (PN 1.2.3, 1.8.7): the activation argument round
/// trips and refuses malformed forms, a cold launch always asks for a new, activated instance, and the registration
/// maps ServiceManagement's statuses. No test launches an application or registers an item: those run in the opt-in
/// platform suite.
struct LaunchAndRegistrationTests {
    /// A request's sequence becomes `--activation <seq>` and parses back; no argument is the last state.
    @Test func activationArgumentRoundTrips() throws {
        // Arrange
        let launches: [ActivationLaunch] = [.request(ActivationSequence(value: 7)), .lastState]

        // Act
        let arguments = launches.map(ActivationArgument.arguments(for:))
        let parsed = try arguments.map { try ActivationArgument.parse(["/Applications/Fabric.app/Contents/MacOS/Fabric"] + $0) }

        // Assert
        #expect(arguments == [["--activation", "7"], []])
        #expect(parsed == launches)
    }

    /// A repeated option, a missing or non-positive sequence are refused.
    @Test func malformedActivationArgumentsAreRefused() {
        // Arrange
        let executable = "/Applications/Fabric.app/Contents/MacOS/Fabric"
        let malformed = [[executable, "--activation"], [executable, "--activation", "0"], [executable, "--activation", "x"], [executable, "--activation", "1", "--activation", "2"]]

        // Act
        let errors = malformed.map { arguments -> ActivationArgumentError? in
            do throws(ActivationArgumentError) {
                _ = try ActivationArgument.parse(arguments)
                return nil
            } catch {
                return error
            }
        }

        // Assert
        #expect(errors == [.missingSequence, .missingSequence, .missingSequence, .repeated])
    }

    /// The open configuration of a cold launch creates a new instance, activates it and carries the argument.
    @Test func coldLaunchCreatesANewActivatedInstanceWithTheArgument() {
        // Arrange
        let configuration = LaunchConfiguration(.request(ActivationSequence(value: 12)))

        // Act
        let open = configuration.openConfiguration()

        // Assert
        #expect(open.createsNewApplicationInstance)
        #expect(open.activates)
        #expect(open.arguments == ["--activation", "12"])
    }

    /// A cold launch from a process with the window-screen request sets it, and only it, in the launched UI role,
    /// which LaunchServices would otherwise start without it.
    @Test func coldLaunchPassesTheWindowScreenRequestOn() {
        // Arrange
        let environment = ["FABRIC_WINDOW_SCREEN": "builtin", "HOME": "/Users/someone"]
        let configuration = LaunchConfiguration(.request(ActivationSequence(value: 3)), environment: environment)

        // Act
        let open = configuration.openConfiguration()

        // Assert
        #expect(open.environment == ["FABRIC_WINDOW_SCREEN": "builtin"])
    }

    /// A cold launch from a quiet test run (`FABRIC_SIGNPOSTS=off`) passes the switch on with the request, so the UI
    /// role the headless role starts through LaunchServices does not signpost either.
    @Test func coldLaunchPassesTheSignpostSwitchOn() {
        // Arrange
        let environment = ["FABRIC_SIGNPOSTS": "off", "FABRIC_WINDOW_SCREEN": "builtin", "HOME": "/Users/someone"]
        let configuration = LaunchConfiguration(.request(ActivationSequence(value: 3)), environment: environment)

        // Act
        let open = configuration.openConfiguration()

        // Assert
        #expect(open.environment == ["FABRIC_SIGNPOSTS": "off", "FABRIC_WINDOW_SCREEN": "builtin"])
    }

    /// Without the request a cold launch sets no variable.
    @Test func coldLaunchWithoutTheRequestSetsNoVariable() {
        // Arrange
        let configuration = LaunchConfiguration(.request(ActivationSequence(value: 3)), environment: ["HOME": "/Users/someone"])

        // Act
        let open = configuration.openConfiguration()

        // Assert
        #expect(open.environment.isEmpty)
    }

    /// The headless role's launcher opens a UI role with the window-screen request of the environment it was built over
    /// (the process's, which launchd gives the agent's job), so the UI role it starts through LaunchServices still
    /// opens its windows on the built-in display; a launcher over an environment without the request sets nothing.
    @MainActor
    @Test func launcherPassesOnTheRequestOfItsEnvironment() {
        // Arrange
        let time = ManualTimeSource().timeSource
        let asking = ApplicationLauncher(time: time, environment: ["FABRIC_WINDOW_SCREEN": "builtin", "HOME": "/Users/someone"])
        let bare = ApplicationLauncher(time: time, environment: ["HOME": "/Users/someone"])
        let activation = ActivationLaunch.request(ActivationSequence(value: 4))

        // Act
        let asked = asking.configuration(for: activation).openConfiguration()
        let unasked = bare.configuration(for: activation).openConfiguration()

        // Assert
        #expect(asked.environment == ["FABRIC_WINDOW_SCREEN": "builtin"])
        #expect(asked.arguments == ["--activation", "4"])
        #expect(unasked.environment.isEmpty)
    }

    /// Each ServiceManagement status maps to the registrar's, and the item is the channel's agent plist.
    @Test func registrationStatusesMapAndNameTheAgentPlist() {
        // Arrange
        let statuses: [SMAppService.Status] = [.notRegistered, .enabled, .requiresApproval, .notFound]

        // Act
        let mapped = statuses.map(RegistrationStatusMapping.status)
        let registration = ServiceManagementRegistration(bundleIdentifier: "app.fabric.mac.dev")

        // Assert
        #expect(mapped == [.notRegistered, .enabled, .requiresApproval, .notFound])
        #expect(registration.plistName == "app.fabric.mac.dev.agent.plist")
    }

    /// The status of an item the running bundle does not contain reads `notFound` (a read, which registers nothing
    /// and shows nothing).
    @Test func statusOfAnItemTheBundleLacksIsNotFound() async {
        // Arrange
        let registration = ServiceManagementRegistration(bundleIdentifier: "app.fabric.test.absent")

        // Act
        let status = await registration.status()

        // Assert
        #expect(status == .notFound)
    }
}
