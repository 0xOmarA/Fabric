import FabricCore
import FabricPlatform
import Foundation
import Synchronization
import Testing

/// The agent's background item in a suite bundle that names a launchd label of its own (`FABRIC_AGENT_LABEL`), and the
/// signal namespace of a suite's own data root: what lets several runs of the acceptance runner each have their own
/// agent and never wake each other on one Mac. No test loads a job: the acceptance runner's rows run the real one.
struct AgentJobChoiceTests {
    /// A label of letters, digits, dots and hyphens on a run's own data root is a launchd job of that label; without a
    /// root of the run's, without the variable, or with a label launchd could misread, it is the bundle's own item.
    @Test func aSuiteRunOnItsOwnRootNamesItsJobAndEverythingElseKeepsTheBundleItem() {
        // Arrange
        let root = URL(filePath: "/Volumes/Scratch/acceptance/3/root", directoryHint: .isDirectory)
        let label = "app.fabric.acceptance.3.agent"

        // Act
        let job = AgentJobChoice.suite(environment: [AgentJobChoice.variable: label], root: root)
        let channelRoot = AgentJobChoice.suite(environment: [AgentJobChoice.variable: label], root: nil)
        let unset = AgentJobChoice.suite(environment: [:], root: root)
        let refused = ["", "app fabric", "-leading", "app.fabric/../x", "app.fabric.\u{e9}"].map {
            AgentJobChoice.suite(environment: [AgentJobChoice.variable: $0], root: root)
        }

        // Assert
        #expect(job == .launchdJob(label: label, root: root))
        #expect(channelRoot == .bundleItem)
        #expect(unset == .bundleItem)
        #expect(refused.allSatisfy { $0 == .bundleItem })
        #expect(AgentJobChoice.variable == "FABRIC_AGENT_LABEL")
    }

    /// The job is the bundle's launch-agent plist with the run's label, the executable's absolute path before the
    /// template's agent argument, the Mach service of the copy's own identifier (`machService(of:)`), and the template's
    /// environment plus exactly the suite settings the agent needs from the launch.
    @Test func theJobIsTheBundlesPlistUnderTheRunsLabelWithTheSuiteSettings() throws {
        // Arrange
        let template: [String: Any] = [
            "Label": Channel.tests.agentLabel, "BundleProgram": "Contents/MacOS/Fabric",
            "ProgramArguments": ["Contents/MacOS/Fabric", LaunchRole.agentArgument], "AssociatedBundleIdentifiers": [Channel.tests.bundleIdentifier],
            "EnvironmentVariables": ["TemplateSetting": "kept"], "RunAtLoad": true, "KeepAlive": true,
            "MachServices": [Channel.tests.bundleIdentifier + ".mcp": true], "ProcessType": "Standard", "LimitLoadToSessionType": "Aqua",
        ]
        let launch = [
            "FABRIC_DATA_ROOT": "/Volumes/Scratch/acceptance/3/root", "FABRIC_KEYCHAIN_RUN": "acceptance-3", AgentJobChoice.variable: "app.fabric.x.3",
            WindowScreenRequest.variable: WindowScreenRequest.builtin, "FABRIC_APP_REPORT": "/Volumes/Scratch/report", "HOME": "/Users/someone",
        ]
        let executable = URL(filePath: "/Volumes/Scratch/acceptance/3/Fabric.app/Contents/MacOS/Fabric")

        // Act
        let job = LaunchdJobRegistration.job(
            template: template, label: "app.fabric.x.3", executable: executable, identifier: "app.fabric.mac.acceptance.3",
            forwarded: LaunchdJobRegistration.forwarded(from: launch))

        // Assert
        #expect(job["Label"] as? String == "app.fabric.x.3")
        #expect(job["ProgramArguments"] as? [String] == [executable.path(percentEncoded: false), LaunchRole.agentArgument])
        #expect(job["BundleProgram"] == nil)
        #expect(job["MachServices"] as? [String: Bool] == ["app.fabric.mac.acceptance.3.mcp": true])
        #expect(job["AssociatedBundleIdentifiers"] == nil)
        #expect(
            job["EnvironmentVariables"] as? [String: String] == [
                "TemplateSetting": "kept", "FABRIC_DATA_ROOT": "/Volumes/Scratch/acceptance/3/root", "FABRIC_KEYCHAIN_RUN": "acceptance-3",
                AgentJobChoice.variable: "app.fabric.x.3", WindowScreenRequest.variable: WindowScreenRequest.builtin,
            ])
        #expect(job["RunAtLoad"] as? Bool == true)
        #expect(job["KeepAlive"] as? Bool == true)
        #expect(job["LimitLoadToSessionType"] as? String == "Aqua")
    }

    /// Agent access follows the instance (agent access 3.2): a suite copy under an identifier of its own (each acceptance
    /// instance's) serves `<identifier>.mcp`, so every instance's agent and bridge meet on a name no other instance and
    /// no channel uses; a copy under a real channel's identifier carries no Mach service, whose name that channel's own
    /// login item holds in the same launchd domain, whichever channel this build is compiled as. The tests channel has no
    /// login item, so a copy under its identifier serves its own name.
    @Test func theJobsMachServiceFollowsTheInstanceAndNeverTakesTheChannels() {
        // Arrange
        let template: [String: Any] = [
            "Label": Channel.tests.agentLabel, "ProgramArguments": ["Contents/MacOS/Fabric", LaunchRole.agentArgument],
            "MachServices": [Channel.tests.bundleIdentifier + ".mcp": true],
        ]
        let executable = URL(filePath: "/Volumes/Scratch/acceptance/7/Fabric.app/Contents/MacOS/Fabric")
        let job = { (identifier: String) in
            LaunchdJobRegistration.job(template: template, label: "app.fabric.acceptance.7.agent", executable: executable, identifier: identifier, forwarded: [:])
        }

        // Act
        let seventh = job("app.fabric.mac.acceptance.7")["MachServices"] as? [String: Bool]
        let eighth = job("app.fabric.mac.acceptance.8")["MachServices"] as? [String: Bool]
        let notifying = job("app.fabric.mac.notifytest")["MachServices"] as? [String: Bool]
        let real = Channel.real.map { job($0.bundleIdentifier)["MachServices"] as? [String: Bool] }
        let tests = job(Channel.tests.bundleIdentifier)["MachServices"] as? [String: Bool]

        // Assert
        #expect(seventh == ["app.fabric.mac.acceptance.7.mcp": true])
        #expect(eighth == ["app.fabric.mac.acceptance.8.mcp": true])
        #expect(notifying == ["app.fabric.mac.notifytest.mcp": true])
        #expect(real == [nil, nil])
        #expect(tests == [Channel.tests.bundleIdentifier + ".mcp": true])
        #expect(LaunchdJobRegistration.machService(of: "app.fabric.mac.acceptance.7") == XPCAccessListener.serviceName(bundleIdentifier: "app.fabric.mac.acceptance.7"))
    }

    /// A suite job's removal (`unregister()`) waits for launchd to stop listing the label, paced, and never longer than its
    /// limit; a cancelled wait (the app quits) stops at once, since launchd goes on removing the job whoever waits. A
    /// quit that once waited on 2,000 back-to-back `launchctl print` processes, because another registration had loaded
    /// the job again meanwhile, waits on none.
    @Test func theRemovalWaitEndsWhenTheJobGoesAtItsLimitAndAtOnceWhenCancelled() async {
        // Arrange
        let answers = Mutex([true, true, false])
        let listed = { () -> Bool in answers.withLock { $0.isEmpty ? false : $0.removeFirst() } }

        // Act
        let removed = await LaunchdJobRegistration.waitUntilRemoved(clock: SteppedClock(step: .seconds(1)), listed: listed)
        let stillListed = await LaunchdJobRegistration.waitUntilRemoved(clock: SteppedClock(step: .seconds(10))) { true }
        let cancelled = await LaunchdJobRegistration.waitUntilRemoved(clock: SteppedClock(step: .seconds(1), cancelsSleep: true)) { true }

        // Assert
        #expect(removed == .removed(checks: 3))
        #expect(stillListed == .stillListed(checks: 4))
        #expect(cancelled == .cancelled(checks: 1))
    }

    /// The channel's roles keep the channel's namespace; each suite root has a namespace of its own, the same for every
    /// role on that root and for every spelling of its path.
    @Test func eachSuiteRootHasASignalNamespaceOfItsOwn() {
        // Arrange
        let first = URL(filePath: "/Volumes/Scratch/acceptance/1/root", directoryHint: .isDirectory)
        let second = URL(filePath: "/Volumes/Scratch/acceptance/2/root", directoryHint: .isDirectory)
        let firstAgain = URL(filePath: "/Volumes/Scratch/acceptance/1/x/../root/", directoryHint: .isDirectory)

        // Act
        let channel = DistributedProcessSignals.namespace(root: nil)
        let one = DistributedProcessSignals.namespace(root: first)
        let two = DistributedProcessSignals.namespace(root: second)
        let oneAgain = DistributedProcessSignals.namespace(root: firstAgain)

        // Assert
        #expect(channel == BuildIdentity.bundleIdentifier)
        #expect(one != two)
        #expect(one == oneAgain)
        #expect(one.hasPrefix(BuildIdentity.bundleIdentifier + ".root."))
        #expect(one.count == BuildIdentity.bundleIdentifier.count + ".root.".count + 16)
    }
}

/// A clock that moves by `step` at each sleep and never waits, or whose sleep is cancelled at once.
private final class SteppedClock: Clock, Sendable {
    /// A point on the clock.
    struct Instant: InstantProtocol {
        /// The time since the clock's start.
        let offset: Duration

        func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Duration { other.offset - offset }
        static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
    }

    /// Where the clock reads.
    private let position = Mutex(Duration.zero)
    /// How far each sleep moves it.
    private let step: Duration
    /// Whether each sleep throws `CancellationError` instead.
    private let cancelsSleep: Bool

    /// A clock at zero moving by `step` per sleep, or cancelling each sleep.
    init(step: Duration, cancelsSleep: Bool = false) {
        self.step = step
        self.cancelsSleep = cancelsSleep
    }

    var now: Instant { Instant(offset: position.withLock { $0 }) }
    var minimumResolution: Duration { .nanoseconds(1) }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        if cancelsSleep {
            throw CancellationError()
        }
        position.withLock { $0 += step }
    }
}
