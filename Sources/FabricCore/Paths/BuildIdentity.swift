/// The identity of this build (backbone 1.4, 7.1; PN 1.2.1).
///
/// A build is the tests channel, build number 1, benchmarks excluded, unless its compiler settings say otherwise, so
/// every test executable and every suite bundle is compiled under names neither real identity uses. The settings come
/// from `Package.swift`, which reads them from the environment of the build: `scripts/bundle.sh` sets
/// `FABRIC_BUILD_CHANNEL` to release or development only for the `swift build` of a real bundle of that channel (one
/// without `--suite`), and `FABRIC_BUILD_BENCHMARKS=included` only for the bench suite's. No script ever rewrites this
/// file, so a build that is stopped leaves nothing behind for the next one. Being a constant rather than
/// `Bundle.main`, the subsystem is the same for the app, the agent, the test host and unit tests.
package enum BuildIdentity {
    #if FABRIC_CHANNEL_RELEASE
    /// The channel this build belongs to: a real bundle of the release channel.
    package static let channel: Channel = .release
    #elseif FABRIC_CHANNEL_DEVELOPMENT
    /// The channel this build belongs to: a real bundle of the development channel.
    package static let channel: Channel = .development
    #else
    /// The channel this build belongs to: every test executable and suite bundle.
    package static let channel: Channel = .tests
    #endif
    /// The bundle identifier, which is also the logging subsystem.
    package static let bundleIdentifier: String = channel.bundleIdentifier
    /// The build number compared with `min_reader_build` and `min_writer_build` (backbone 3.8).
    package static let buildNumber = BuildNumber.initial
    #if FABRIC_BENCHMARKS_INCLUDED
    /// Whether the debug-only benchmark arguments are compiled in (ES 1.10): the bench suite's bundle.
    package static let benchmarks: BenchmarkSupport = .included
    #else
    /// Whether the debug-only benchmark arguments are compiled in (ES 1.10).
    package static let benchmarks: BenchmarkSupport = .excluded
    #endif
}

/// A channel: it selects the bundle identifier (which is also the log and signpost subsystem, the sign-in redirect
/// scheme and the prefix of the process-signal names), the launchd label, the Keychain service prefix and the data and
/// cache roots, so two channels never share stores, Keychain items, logs, signals or notifications (backbone 1.4).
///
/// `release` and `development` are the two real identities, the ones a person runs. `tests` is what every test
/// executable and suite bundle is compiled as: its names start with `app.fabric.mac` (the reverse DNS of the OAuth
/// `client_uri` host, which the redirect scheme must start with, E13) and not with `app.fabric.test.`, the prefix
/// that marks one test run's Keychain namespace (`KeychainNamespace.testRun`).
package enum Channel: Sendable, Hashable, CaseIterable {
    /// `app.fabric.mac`, data root `Fabric`.
    case release
    /// `app.fabric.mac.dev`, data root `Fabric Dev`.
    case development
    /// `app.fabric.mac.tests`, data root `Fabric Tests`: tests only, never a bundle a person runs.
    case tests

    /// The channels a person runs, whose names a test must never take.
    package static let real: [Channel] = allCases.filter(\.isReal)

    /// Whether this is one of the `real` channels.
    package var isReal: Bool {
        switch self {
        case .release, .development: true
        case .tests: false
        }
    }

    /// The bundle identifier.
    package var bundleIdentifier: String {
        switch self {
        case .release: "app.fabric.mac"
        case .development: "app.fabric.mac.dev"
        case .tests: "app.fabric.mac.tests"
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
        case .tests: "Fabric Tests"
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
