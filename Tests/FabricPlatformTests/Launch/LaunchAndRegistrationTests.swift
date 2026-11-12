import AppKit
import FabricPlatform
import FabricRuntime
import FabricTestTime
import ServiceManagement
import Synchronization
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
        let configuration = LaunchConfiguration(.request(ActivationSequence(value: 12)), environment: ["HOME": "/Users/someone"])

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

    /// A cold launch from a suite run's agent (its job carries the run's data root, Keychain run and agent job) passes
    /// those on, so the UI role it starts for a notification click stays on the run's data root, Keychain file and job
    /// instead of the channel's own folder, Keychain items and login item; the rest of the environment stays behind.
    @Test func coldLaunchKeepsTheSuiteRunsDataRootAndAgentJob() {
        // Arrange
        let environment = [
            "FABRIC_DATA_ROOT": "/Users/someone/run/root", "FABRIC_KEYCHAIN_RUN": "run-1", "FABRIC_AGENT_LABEL": "app.fabric.acceptance.1.agent",
            "FABRIC_WINDOW_SCREEN": "builtin", "HOME": "/Users/someone",
        ]
        let configuration = LaunchConfiguration(.request(ActivationSequence(value: 3)), environment: environment)

        // Act
        let open = configuration.openConfiguration()

        // Assert
        #expect(
            open.environment == [
                "FABRIC_DATA_ROOT": "/Users/someone/run/root", "FABRIC_KEYCHAIN_RUN": "run-1", "FABRIC_AGENT_LABEL": "app.fabric.acceptance.1.agent",
                "FABRIC_WINDOW_SCREEN": "builtin",
            ])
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

    /// A cold launch opens the bundle with the configuration the launcher builds over its own environment
    /// (`configuration(for:)`), never over this process's: a launcher over an environment with the window-screen request
    /// opens the UI role with it, one over an environment without it opens it with none, whatever the test process's own
    /// environment says. The opener answers with a failure, which the launch reports, so no hand-over starts.
    @MainActor
    @Test func coldLaunchOpensTheBundleWithTheLaunchersConfiguration() async {
        // Arrange
        let time = ManualTimeSource().timeSource
        let bundle = URL(filePath: "/Applications/Fabric Launch Test.app", directoryHint: .isDirectory)
        let opener = RecordingOpener(answer: .failed(code: 7))
        let asking = ApplicationLauncher(
            time: time, bundle: bundle, environment: ["FABRIC_WINDOW_SCREEN": "builtin", "HOME": "/Users/someone"], opener: opener)
        let bare = ApplicationLauncher(time: time, bundle: bundle, environment: ["HOME": "/Users/someone"], opener: opener)

        // Act
        let askingOutcome = await asking.openFreshInstance(.request(ActivationSequence(value: 5)))
        let bareOutcome = await bare.openFreshInstance(.lastState)

        // Assert
        #expect(askingOutcome == .failed(code: 7))
        #expect(bareOutcome == .failed(code: 7))
        #expect(opener.opened.map(\.bundle) == [bundle, bundle])
        #expect(opener.opened.map(\.configuration.environment) == [["FABRIC_WINDOW_SCREEN": "builtin"], [:]])
        #expect(opener.opened.map(\.configuration.arguments) == [["--activation", "5"], []])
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

/// An opener that records each bundle and configuration it is asked to open, opens nothing, and answers `answer`.
private final class RecordingOpener: ApplicationOpening {
    /// One open asked for.
    struct Opened: Sendable {
        /// The bundle.
        let bundle: URL
        /// The configuration.
        let configuration: LaunchConfiguration
    }

    /// What every open answers.
    private let answer: OpenedApplication
    /// The opens asked for, oldest first.
    private let recorded = Mutex<[Opened]>([])

    /// An opener answering `answer`.
    init(answer: OpenedApplication) {
        self.answer = answer
    }

    /// The opens asked for, oldest first.
    var opened: [Opened] {
        recorded.withLock { $0 }
    }

    /// Records the open and answers at once.
    func open(_ bundle: URL, with configuration: LaunchConfiguration) async -> OpenedApplication {
        recorded.withLock { $0.append(Opened(bundle: bundle, configuration: configuration)) }
        return answer
    }
}
