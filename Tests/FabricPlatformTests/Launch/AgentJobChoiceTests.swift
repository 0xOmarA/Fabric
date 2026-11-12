import FabricCore
import FabricPlatform
import Foundation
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
        let label = "app.fabric.mac.dev.acceptance.3"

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
    /// template's agent argument, no Mach service (its name is the bundle identifier's, which every copy shares), and
    /// the template's environment plus exactly the suite settings the agent needs from the launch.
    @Test func theJobIsTheBundlesPlistUnderTheRunsLabelWithTheSuiteSettings() throws {
        // Arrange
        let template: [String: Any] = [
            "Label": "app.fabric.mac.dev.agent", "BundleProgram": "Contents/MacOS/Fabric",
            "ProgramArguments": ["Contents/MacOS/Fabric", LaunchRole.agentArgument], "AssociatedBundleIdentifiers": ["app.fabric.mac.dev"],
            "EnvironmentVariables": ["TemplateSetting": "kept"], "RunAtLoad": true, "KeepAlive": true,
            "MachServices": ["app.fabric.mac.dev.mcp": true], "ProcessType": "Standard", "LimitLoadToSessionType": "Aqua",
        ]
        let launch = [
            "FABRIC_DATA_ROOT": "/Volumes/Scratch/acceptance/3/root", "FABRIC_KEYCHAIN_RUN": "acceptance-3", AgentJobChoice.variable: "app.fabric.x.3",
            WindowScreenRequest.variable: WindowScreenRequest.builtin, "FABRIC_APP_REPORT": "/Volumes/Scratch/report", "HOME": "/Users/someone",
        ]
        let executable = URL(filePath: "/Volumes/Scratch/acceptance/3/Fabric.app/Contents/MacOS/Fabric")

        // Act
        let job = LaunchdJobRegistration.job(
            template: template, label: "app.fabric.x.3", executable: executable, forwarded: LaunchdJobRegistration.forwarded(from: launch))

        // Assert
        #expect(job["Label"] as? String == "app.fabric.x.3")
        #expect(job["ProgramArguments"] as? [String] == [executable.path(percentEncoded: false), LaunchRole.agentArgument])
        #expect(job["BundleProgram"] == nil)
        #expect(job["MachServices"] == nil)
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
