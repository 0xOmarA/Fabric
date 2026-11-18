package import FabricRuntime
internal import FabricCore
package import Foundation
internal import os

/// Which background item runs the agent of a bundle (PN 1.2.3).
///
/// The shipping app always registers the bundle's own item through Service Management (`ServiceManagementRegistration`),
/// whose label `<bundle id>.agent` every copy of a channel shares. A bundle assembled for a test suite started with
/// `FABRIC_AGENT_LABEL=<label>` on a data root of its own (`FABRIC_DATA_ROOT`) runs its agent as a launchd job of that
/// label instead (`LaunchdJobRegistration`), so several runs on one Mac each have their own agent on their own root and
/// none touches the Login Items of the person at the Mac.
///
/// ```swift
/// let choice = AgentJobChoice.suite(environment: ProcessInfo.processInfo.environment, root: folder)
/// let registration = choice.registration(bundle: .main, environment: ProcessInfo.processInfo.environment)
/// ```
package enum AgentJobChoice: Sendable, Equatable {
    /// The bundle's own item, registered through Service Management.
    case bundleItem
    /// A launchd job of `label`, whose plist is written into the data root `root`.
    case launchdJob(label: String, root: URL)

    /// The environment variable that names the job's label.
    package static let variable = "FABRIC_AGENT_LABEL"

    /// The choice of a suite bundle started with `environment` on the data root `root` (`nil` for the channel's root): a
    /// launchd job when the variable names a label of letters, digits, dots and hyphens and the root is a folder of the
    /// run's, otherwise the bundle's own item.
    package static func suite(environment: [String: String], root: URL?) -> AgentJobChoice {
        guard let root, let label = environment[variable], isLabel(label) else {
            return .bundleItem
        }
        return .launchdJob(label: label, root: root)
    }

    /// The registration of this choice for the agent of `bundle`, whose job carries the suite settings of `environment`.
    package func registration(bundle: Bundle, environment: [String: String]) -> any AgentRegistration {
        switch self {
        case .bundleItem:
            return ServiceManagementRegistration()
        case .launchdJob(let label, let root):
            return LaunchdJobRegistration(label: label, root: root, bundle: bundle, forwarded: LaunchdJobRegistration.forwarded(from: environment))
        }
    }

    /// Whether `text` is a launchd label this choice accepts.
    private static func isLabel(_ text: String) -> Bool {
        guard let first = text.unicodeScalars.first, CharacterSet.alphanumerics.contains(first), text.unicodeScalars.count <= 200 else {
            return false
        }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
        return text.unicodeScalars.allSatisfy { allowed.contains($0) }
    }
}

/// How a wait for launchd to stop listing a job ended (`LaunchdJobRegistration.waitUntilRemoved`).
package enum RemovalWait: Sendable, Equatable {
    /// launchd lists it no more, at this check.
    case removed(checks: Int)
    /// It was still listed when the wait's limit passed.
    case stillListed(checks: Int)
    /// The calling task was cancelled first.
    case cancelled(checks: Int)
}

/// The agent of a suite bundle as a launchd job of its own label in the user's GUI domain (`AgentJobChoice.launchdJob`):
/// `register()` writes the job's plist into the data root and loads it with `launchctl bootstrap`, `unregister()` removes
/// it with `launchctl bootout` (launchd sends the agent `SIGTERM`) and returns once launchd no longer lists the label (or
/// after 25 s, or at once when its task is cancelled: `waitUntilRemoved`), since `bootout` returns while the agent is
/// still exiting and a `bootstrap` meanwhile would find the old job, and `status()`
/// is `enabled` while launchd knows the label. Like Service Management's, both are idempotent: registering a
/// loaded job and removing an absent one succeed, so two reconciles that overlap never fail each other.
///
/// The plist is the bundle's own launch-agent plist (`Contents/Library/LaunchAgents/<bundle id>.agent.plist`) with the
/// job's label, the executable's absolute path in `ProgramArguments` (only Service Management resolves `BundleProgram`),
/// the agent-access Mach service of the copy's own identifier (`machService(of:)`) and the suite settings of the launch
/// (`forwarded(from:)`) added to its `EnvironmentVariables`, since launchd passes on none of the starting process's
/// environment. Every call runs off the main thread (PN Law 12).
///
/// ```swift
/// let registration = LaunchdJobRegistration(label: "app.fabric.acceptance.3.agent", root: root, bundle: .main, forwarded: [:])
/// try await registration.register()
/// ```
package struct LaunchdJobRegistration: AgentRegistration {
    /// The suite settings the job's agent needs from the launch that registers it.
    package static let forwardedVariables = [
        "FABRIC_DATA_ROOT", "FABRIC_KEYCHAIN_RUN", AgentJobChoice.variable, WindowScreenRequest.variable, LaunchctlExecutor.variable,
        SuiteSystemEvents.variable, searchEngineVariable,
    ]
    /// The message search switch's variable (`SearchEngineChoice.variable` in FabricSearch, which this target does not
    /// import), so the agent's message search is the engine of the app that registered it.
    package static let searchEngineVariable = "FABRIC_SUITE_SEARCH_ENGINE"

    /// The job's label.
    package let label: String
    /// The job's plist, in the data root.
    package let plist: URL
    /// The bundle whose executable the job runs.
    private let bundle: URL
    /// The suite settings added to the job's environment.
    private let forwarded: [String: String]
    /// Who executes the job's `launchctl` commands: the acceptance runner when the launch named its socket, so the job
    /// is not tied to this process and the copy's quit never makes macOS show it as an app running in the background
    /// (`LaunchctlExecutor`); otherwise this process.
    package let executor: LaunchctlExecutor
    /// How a command reaches the runner: `LaunchctlRunner.request`, or a test's stand-in.
    private let ask: LaunchctlRunner.Ask

    /// The job `label` of the agent of `bundle`, its plist in `root`, with `forwarded` added to its environment; `ask`
    /// carries a command to the runner when `forwarded` names one.
    package init(label: String, root: URL, bundle: Bundle, forwarded: [String: String], ask: @escaping LaunchctlRunner.Ask = LaunchctlRunner.request) {
        self.label = label
        plist = root.appending(path: label + ".plist", directoryHint: .notDirectory)
        self.bundle = bundle.bundleURL
        self.forwarded = forwarded
        executor = .suite(forwarded: forwarded, root: root)
        self.ask = ask
    }

    /// The values of `forwardedVariables` in `environment`.
    package static func forwarded(from environment: [String: String]) -> [String: String] {
        environment.filter { forwardedVariables.contains($0.key) }
    }

    /// The job's plist: the bundle's launch-agent plist `template` with `label`, `executable` as its program, the Mach
    /// service of the bundle's `identifier` when it is the copy's own (`machService(of:)`) and none otherwise, and
    /// `forwarded` added to its environment.
    package static func job(
        template: [String: Any], label: String, executable: URL, identifier: String, forwarded: [String: String]
    ) -> [String: Any] {
        var job = template
        job["Label"] = label
        job.removeValue(forKey: "BundleProgram")
        job.removeValue(forKey: "MachServices")
        if let service = machService(of: identifier) {
            job["MachServices"] = [service: true]
        }
        job.removeValue(forKey: "AssociatedBundleIdentifiers")
        let arguments = (template["ProgramArguments"] as? [String] ?? []).dropFirst()
        job["ProgramArguments"] = [executable.path(percentEncoded: false)] + (arguments.isEmpty ? [LaunchRole.agentArgument] : Array(arguments))
        let environment = (template["EnvironmentVariables"] as? [String: String] ?? [:]).merging(forwarded) { _, added in added }
        job["EnvironmentVariables"] = environment
        return job
    }

    /// The agent-access Mach service a suite job carries for a copy whose bundle identifier is `identifier`
    /// (`<identifier>.mcp`, the name its agent listens on and its bridge connects to, agent access 3.2): the copy's own
    /// only when `identifier` is not a real channel's. A suite run gives each instance a bundle identifier of its own
    /// (the acceptance runner's `app.fabric.mac.acceptance.<n>`), so each instance's agent serves its own name, and
    /// agent access works on every instance at once. A copy under a real channel's identifier gets none: that channel's
    /// login item owns `<channel>.mcp` in the same launchd domain, and a test job must never take it from the person's
    /// own agent, whichever channel the person runs.
    package static func machService(of identifier: String) -> String? {
        Channel.real.contains { $0.bundleIdentifier == identifier } ? nil : identifier + ".mcp"
    }

    /// `enabled` while launchd knows the label, otherwise `notRegistered`.
    @concurrent package func status() async -> AgentRegistrationStatus {
        execute(.print) == 0 ? .enabled : .notRegistered
    }

    /// Writes the plist and loads the job; launchd starts the agent at once (`RunAtLoad`).
    @concurrent package func register() async throws(AgentRegistrationError) {
        let template = bundle.appending(path: "Contents/Library/LaunchAgents", directoryHint: .isDirectory)
        let identifier = Bundle(url: bundle)?.bundleIdentifier ?? BuildIdentity.bundleIdentifier
        let executable = Bundle(url: bundle)?.executableURL ?? bundle.appending(path: "Contents/MacOS/Fabric")
        do {
            guard let source = try NSDictionary(contentsOf: template.appending(path: identifier + ".agent.plist"), error: ()) as? [String: Any] else {
                throw CocoaError(.propertyListReadCorrupt)
            }
            let job = Self.job(template: source, label: label, executable: executable, identifier: identifier, forwarded: forwarded)
            try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0).write(to: plist, options: .atomic)
        } catch {
            let code = (error as NSError).code
            Log.platform.error("writing the agent job's plist failed: code \(code, privacy: .public)")
            throw .failed(code: code)
        }
        let status = execute(.bootstrap)
        guard status == 0 || execute(.print) == 0 else {
            Log.platform.error("loading the agent job \(label, privacy: .public) failed: launchctl status \(status, privacy: .public)")
            throw .failed(code: Int(status))
        }
        Log.platform.notice("loaded the agent job \(label, privacy: .public)")
    }

    /// Removes the job; launchd stops the agent (`SIGTERM`). A label launchd does not know is already removed.
    @concurrent package func unregister() async throws(AgentRegistrationError) {
        let status = execute(.bootout)
        guard status == 0 || status == Self.noSuchService else {
            Log.platform.error("removing the agent job \(label, privacy: .public) failed: launchctl status \(status, privacy: .public)")
            throw .failed(code: Int(status))
        }
        let label = label
        let wait = await Self.waitUntilRemoved(clock: ContinuousClock()) { Self.launchctl(["print", "\(Self.domain)/\(label)"]) == 0 }
        try? FileManager.default.removeItem(at: plist)
        switch wait {
        case .removed(let checks):
            Log.platform.notice("removed the agent job \(label, privacy: .public) after \(checks, privacy: .public) checks")
        case .stillListed(let checks):
            Log.platform.error("launchd still lists the agent job \(label, privacy: .public) after \(checks, privacy: .public) checks")
        case .cancelled(let checks):
            Log.platform.notice("stopped waiting for launchd to remove the agent job \(label, privacy: .public) after \(checks, privacy: .public) checks")
        }
    }

    /// Asks `listed` whether launchd still lists the job every `pause` until it does not, for at most `limit` (launchd
    /// gives an agent 20 s to exit after its `SIGTERM`), and stops at once when the calling task is cancelled (the app
    /// quits): the removal goes on in launchd whether anyone waits for it, so no quit waits on it. Each answer costs a
    /// `launchctl` process, which is why the asking is paced rather than repeated as fast as the processes start.
    package static func waitUntilRemoved<WaitClock: Clock<Duration>>(
        limit: Duration = .seconds(25), pause: Duration = .milliseconds(50), clock: WaitClock, listed: () -> Bool
    ) async -> RemovalWait {
        let start = clock.now
        var checks = 0
        while true {
            guard !Task.isCancelled else {
                return .cancelled(checks: checks)
            }
            checks += 1
            guard listed() else {
                return .removed(checks: checks)
            }
            guard start.duration(to: clock.now) < limit else {
                return .stillListed(checks: checks)
            }
            do {
                try await clock.sleep(for: pause)
            } catch {
                return .cancelled(checks: checks)
            }
        }
    }

    /// A launchd job has no Login Items entry to approve.
    @concurrent package func openLoginItemsSettings() async {
        Log.platform.notice("the agent job \(label, privacy: .public) has no Login Items entry")
    }

    /// The user's GUI domain.
    private static var domain: String {
        "gui/\(getuid())"
    }


    /// `launchctl bootout`'s status for a label launchd does not know (`ESRCH`).
    private static let noSuchService: Int32 = 3

    /// Runs `/bin/launchctl` with `arguments` and returns its exit status (`-1` when it could not be started).
    private static func launchctl(_ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/launchctl")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return -1
        }
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// Runs `command` for this job and returns its exit status: through `executor`, with the job's own label and plist.
    private func execute(_ command: LaunchctlCommand) -> Int32 {
        switch executor {
        case .direct:
            switch command {
            case .bootstrap: Self.launchctl(["bootstrap", Self.domain, plist.path(percentEncoded: false)])
            case .bootout: Self.launchctl(["bootout", "\(Self.domain)/\(label)"])
            case .print: Self.launchctl(["print", "\(Self.domain)/\(label)"])
            }
        case .runner(let socket):
            ask(command, label, plist, socket)
        case .refused:
            LaunchctlRunner.unanswered
        }
    }
}
