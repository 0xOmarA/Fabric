/// The identity of this build (backbone 1.4, 7.1; PN 1.2.1).
///
/// These are the checked-in defaults: the release channel, build number 1, benchmarks excluded. The bundle
/// assembly (`scripts/bundle.sh`, PLAN W0.7) generates this file from `Packaging/Identity.plist` for the
/// channel and build it assembles. Being a constant rather than `Bundle.main`, the subsystem is the same
/// for the app, the agent, the test host and unit tests.
package enum BuildIdentity {
    /// The channel this build belongs to.
    package static let channel: Channel = .release
    /// The bundle identifier, which is also the logging subsystem.
    package static let bundleIdentifier: String = channel.bundleIdentifier
    /// The build number compared with `min_reader_build` and `min_writer_build` (backbone 3.8).
    package static let buildNumber = BuildNumber.initial
    /// Whether the debug-only benchmark arguments are compiled in (ES 1.10).
    package static let benchmarks: BenchmarkSupport = .excluded
}

/// A release channel: it selects the bundle identifier, the launchd label, the Keychain service prefix
/// and the data root, so two channels never share stores, Keychain items or notifications (backbone 1.4).
package enum Channel: Sendable, Hashable, CaseIterable {
    /// `app.fabric.mac`, data root `Fabric`.
    case release
    /// `app.fabric.mac.dev`, data root `Fabric Dev`.
    case development

    /// The bundle identifier.
    package var bundleIdentifier: String {
        switch self {
        case .release: "app.fabric.mac"
        case .development: "app.fabric.mac.dev"
        }
    }

    /// The launchd label of the agent job (PN 1.2.1).
    package var agentLabel: String { bundleIdentifier + ".agent" }

    /// The prefix of every Keychain service name.
    package var keychainServicePrefix: String { bundleIdentifier }

    /// The folder name of the data root under Application Support and of the cache root under Caches.
    package var dataRootName: String {
        switch self {
        case .release: "Fabric"
        case .development: "Fabric Dev"
        }
    }
}

/// A build number: a positive integer that only grows.
package struct BuildNumber: Sendable, Hashable, Comparable {
    /// The number.
    package let value: Int64

    /// Validates a positive build number; zero and below throw `CounterError.notPositive`.
    package init(_ value: Int64) throws(CounterError) {
        guard value > 0 else {
            throw .notPositive(value)
        }
        self.value = value
    }

    /// Orders by number.
    package static func < (lhs: BuildNumber, rhs: BuildNumber) -> Bool { lhs.value < rhs.value }

    /// The first build.
    package static let initial = BuildNumber(validated: 1)

    /// Wraps a number known to be valid.
    private init(validated value: Int64) {
        self.value = value
    }
}

/// Whether a build carries the benchmark arguments.
package enum BenchmarkSupport: Sendable, Equatable {
    /// `--perf-scenario` and `--perf-root` are honoured (bench builds).
    case included
    /// They are ignored.
    case excluded
}
