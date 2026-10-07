package import FabricAccount
package import FabricCore
package import Foundation

/// The test-suite settings the agent role honours after dispatch (backbone 1.4.1 "Test-suite arguments"), read only in
/// a bundle that `scripts/bundle.sh` assembled for a test suite (its `Info.plist` carries `FabricTestSuite`); a
/// production bundle ignores every one of them and runs on its channel's data root, Keychain namespace and the system
/// clocks.
///
/// | Environment value | Effect |
/// |-------------------|--------|
/// | `FABRIC_TIMING=accelerated` | the runtime's clocks run 1,000 times faster (PN-S28b: the 5-minute safety pass every 300 ms) |
/// | `FABRIC_DATA_ROOT=<folder>` | the data root and cache root of the run, so a suite never touches the owner's channel root |
/// | `FABRIC_KEYCHAIN_RUN=<id>` | the Keychain namespace `app.fabric.test.<id>` (EI 4.2), so a suite's items never mix with the channel's |
/// | `FABRIC_DATA_JOB=footprint` | every account registers the fixture data migration `SuiteFootprintMigration` (DC `agentRunsDataJobWithinFootprint`) |
///
/// None is role-like, so `LaunchRole.parse` never sees them as a role.
///
/// ```swift
/// let options = AgentLaunchOptions.read(bundle: .main, environment: ProcessInfo.processInfo.environment)
/// let paths = try options.paths()
/// ```
package struct AgentLaunchOptions: Sendable, Equatable {
    /// The `Info.plist` key `bundle.sh --suite` writes.
    package static let suiteKey = "FabricTestSuite"

    /// How the runtime's clocks run.
    package let timing: AgentTiming
    /// Where the data lives.
    package let root: AgentDataRoot
    /// Which Keychain items the agent uses.
    package let keychain: AgentKeychainChoice
    /// Which data migrations the accounts register.
    package let dataJob: AgentDataJob

    /// The production options: system clocks, the channel's root and namespace, this build's data migrations.
    package static let production = AgentLaunchOptions(timing: .production, root: .channel, keychain: .channel, dataJob: .released)

    /// Options from their parts.
    package init(timing: AgentTiming, root: AgentDataRoot, keychain: AgentKeychainChoice, dataJob: AgentDataJob) {
        self.timing = timing
        self.root = root
        self.keychain = keychain
        self.dataJob = dataJob
    }

    /// The options of a process of `bundle` started with `environment`: production unless the bundle was assembled
    /// for a test suite.
    package static func read(bundle: Bundle, environment: [String: String]) -> AgentLaunchOptions {
        guard bundle.object(forInfoDictionaryKey: suiteKey) is String else {
            return .production
        }
        let timing: AgentTiming = environment["FABRIC_TIMING"] == "accelerated" ? .accelerated : .production
        let root: AgentDataRoot =
            switch environment["FABRIC_DATA_ROOT"] {
            case .some(let path) where path.hasPrefix("/"): .folder(URL(filePath: path, directoryHint: .isDirectory))
            case .some, .none: .channel
            }
        let keychain: AgentKeychainChoice =
            switch environment["FABRIC_KEYCHAIN_RUN"] {
            case .some(let run) where !run.isEmpty: .testRun(run)
            case .some, .none: .channel
            }
        let dataJob: AgentDataJob = environment["FABRIC_DATA_JOB"] == "footprint" ? .footprintFixture : .released
        return AgentLaunchOptions(timing: timing, root: root, keychain: keychain, dataJob: dataJob)
    }

    /// The data root's paths.
    package func paths() throws(FabricPathsError) -> FabricPaths {
        switch root {
        case .channel:
            return try FabricPaths.standard(for: BuildIdentity.channel)
        case .folder(let folder):
            return FabricPaths(root: folder, cachesRoot: folder.appending(path: "Caches", directoryHint: .isDirectory))
        }
    }

    /// The Keychain namespace.
    package var namespace: KeychainNamespace {
        switch keychain {
        case .channel: .channel(BuildIdentity.channel)
        case .testRun(let run): .testRun(run)
        }
    }

    /// The runtime's clocks.
    package var time: TimeSource {
        switch timing {
        case .production:
            .system
        case .accelerated:
            TimeSource(
                continuous: AcceleratedClock(base: ContinuousClock(), rate: AcceleratedClock.suiteRate),
                suspending: AcceleratedClock(base: SuspendingClock(), rate: AcceleratedClock.suiteRate))
        }
    }
}

/// Which data migrations the agent's accounts register (DC 2.6).
package enum AgentDataJob: Sendable, Equatable {
    /// The migrations this build releases (`DataMigrationSet.current`).
    case released
    /// The fixture migration `SuiteFootprintMigration` alone (test-suite bundles only).
    case footprintFixture
}

/// How the agent's runtime clocks run.
package enum AgentTiming: Sendable, Equatable {
    /// The system clocks.
    case production
    /// A thousand times faster (test-suite bundles only).
    case accelerated
}

/// Where the agent's data lives.
package enum AgentDataRoot: Sendable, Equatable {
    /// The channel's root under the user's Library.
    case channel
    /// A test suite's folder.
    case folder(URL)
}

/// Which Keychain items the agent uses.
package enum AgentKeychainChoice: Sendable, Equatable {
    /// The channel's namespace.
    case channel
    /// One test run's namespace, `app.fabric.test.<id>`.
    case testRun(String)
}
