internal import Foundation
package import os
internal import Synchronization

/// Whether this process emits Fabric's signposts (backbone 7.5): `FABRIC_SIGNPOSTS=off` turns every signposter
/// `Signposts` makes into `OSSignposter.disabled`; unset or any other value leaves them as they are, so the shipping
/// app always signposts.
///
/// The machine queue sets `off` for every build, test and lint job. A test run writes a store transaction, a request
/// and a frame application thousands of times a second across its processes, and each interval is two signposts in
/// the unified log; the system's signpost reader (PerfPowerServicesSignpostReader) holds what it reads in memory and
/// grew to 21 GB in four hours of test load (2026-11-11). The variable is read once per process (`process`), when the
/// first signposter is made, from the process environment, or from the environment the process gave
/// `adoptForProcess(_:)` before then. Child processes inherit it: those started with `Process` (the harness's
/// `ManagedProcess`, so every `FabricHost`) get the whole environment, those LaunchServices or launchd start with a job
/// of the run get it through `LaunchForwarding.variables(from:)`, and an agent launchd starts from a signed bundle's
/// registration takes it on from `fileName` in the folder the run leaves it in (`LaunchForwarding.adopting(_:into:)`,
/// then `adoptForProcess(_:)`; the platform probe's results folder).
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

    /// The file a run leaves the switch in for a process launchd starts, holding the variable's value
    /// (`LaunchForwarding.storedFiles`).
    package static let fileName = "signpost-switch"

    /// The switch of this process, read once (`SignpostSwitchReading.settle()`): from the environment given to
    /// `adoptForProcess(_:)` before the first read, otherwise from the process environment.
    package static var process: SignpostSwitch {
        processReading.settle()
    }

    /// Reads this process's switch from `environment` instead of the process environment, when no signposter was
    /// made yet: a process launchd starts without the run's environment calls it first thing, with the settings it took
    /// on from the run's files (`LaunchForwarding.adopting(_:into:)`). Whether it was in time; when it was not, the
    /// switch already read stays.
    @discardableResult
    package static func adoptForProcess(_ environment: [String: String]) -> Bool {
        processReading.adopt(environment)
    }

    /// The reading of this process's switch.
    private static let processReading = SignpostSwitchReading { ProcessInfo.processInfo.environment }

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

/// One process's reading of its `SignpostSwitch`: settled at the first `settle()` and never changed after, from the
/// environment `adopt(_:)` gave before then, otherwise from `fallback`.
///
/// ```swift
/// let reading = SignpostSwitchReading { ProcessInfo.processInfo.environment }
/// reading.adopt(storedEnvironment)
/// let setting = reading.settle()
/// ```
nonisolated package final class SignpostSwitchReading: Sendable {
    /// What was adopted, and the switch once it is settled.
    private struct State {
        /// The environment given to `adopt(_:)` before the switch settled.
        var adopted: [String: String]?
        /// The settled switch.
        var settled: SignpostSwitch?
    }

    /// The environment read when nothing was adopted.
    private let fallback: @Sendable () -> [String: String]
    /// The reading's state.
    private let state = Mutex(State())

    /// A reading that falls back to `fallback`.
    package init(fallback: @escaping @Sendable () -> [String: String]) {
        self.fallback = fallback
    }

    /// Reads the switch from `environment` at the first `settle()`; false, changing nothing, once it settled.
    @discardableResult
    package func adopt(_ environment: [String: String]) -> Bool {
        state.withLock { state in
            guard state.settled == nil else {
                return false
            }
            state.adopted = environment
            return true
        }
    }

    /// The switch: read at the first call, the same at every later one.
    package func settle() -> SignpostSwitch {
        state.withLock { state in
            if let settled = state.settled {
                return settled
            }
            let settled = SignpostSwitch.read(state.adopted ?? fallback())
            state.settled = settled
            return settled
        }
    }
}
