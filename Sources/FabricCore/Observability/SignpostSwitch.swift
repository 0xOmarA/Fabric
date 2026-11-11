internal import Foundation
package import os

/// Whether this process emits Fabric's signposts (backbone 7.5): `FABRIC_SIGNPOSTS=off` turns every signposter
/// `Signposts` makes into `OSSignposter.disabled`; unset or any other value leaves them as they are, so the shipping
/// app always signposts.
///
/// The machine queue sets `off` for every build, test and lint job. A test run writes a store transaction, a request
/// and a frame application thousands of times a second across its processes, and each interval is two signposts in
/// the unified log; the system's signpost reader (PerfPowerServicesSignpostReader) holds what it reads in memory and
/// grew to 21 GB in four hours of test load (2026-11-11). The variable is read once per process (`process`), when the
/// first signposter is made. Child processes inherit it: those started with `Process` (the harness's `ManagedProcess`,
/// so every `FabricHost`) get the whole environment, and those LaunchServices or launchd start get it through
/// `LaunchForwarding`.
///
/// ```swift
/// let signposter = SignpostSwitch.process.signposter(subsystem: BuildIdentity.bundleIdentifier, category: "store")
/// ```
nonisolated package enum SignpostSwitch: Sendable, Equatable {
    /// Signposts are emitted (the default).
    case on
    /// Every signposter is `OSSignposter.disabled`.
    case off

    /// The environment variable.
    package static let variable = "FABRIC_SIGNPOSTS"
    /// Its value that turns signposts off, compared exactly.
    package static let offValue = "off"

    /// The switch of this process, read from its environment once.
    package static let process = read(ProcessInfo.processInfo.environment)

    /// The switch `environment` sets: `off` exactly when the variable is `off`.
    package static func read(_ environment: [String: String]) -> SignpostSwitch {
        environment[variable] == offValue ? .off : .on
    }

    /// The switch of `environment` as variables for a child process: the variable and its value when it is set,
    /// nothing otherwise.
    package static func forwarded(from environment: [String: String]) -> [String: String] {
        environment[variable].map { [variable: $0] } ?? [:]
    }

    /// The signposter of `category` under `subsystem`, or `OSSignposter.disabled` when the switch is off.
    package func signposter(subsystem: String, category: String) -> OSSignposter {
        switch self {
        case .on: OSSignposter(subsystem: subsystem, category: category)
        case .off: .disabled
        }
    }

    /// The signposter of the well-known `category` (points of interest) under `subsystem`, or
    /// `OSSignposter.disabled` when the switch is off.
    package func signposter(subsystem: String, category: OSLog.Category) -> OSSignposter {
        switch self {
        case .on: OSSignposter(subsystem: subsystem, category: category)
        case .off: .disabled
        }
    }
}
