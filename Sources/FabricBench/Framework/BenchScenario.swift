/// One measurable operation (BB 9.1, DC 17): what to set up, what to time, and what to clean up.
///
/// Each owner folder under `Sources/FabricBench/` declares its scenarios as values of types conforming to this
/// protocol and lists them in a catalog that `BenchCatalog` includes. The runner calls `prepare` once, then
/// `iterate` for every warm-up and every measured run, then `teardown`; only `iterate` is timed, so seeding a
/// store belongs in `prepare`.
///
/// ```swift
/// struct FenceCheck: BenchScenario {
///     let name: ScenarioName
///     init() throws(BenchCatalogError) { name = try ScenarioName.declared("store.fence") }
///     func iterate() async throws(BenchFailure) { try await writer.checkFence() }
/// }
/// ```
package protocol BenchScenario: Sendable {
    /// The scenario's dotted name, its key in a release report.
    var name: ScenarioName { get }
    /// Warm-ups and measured runs.
    var plan: MeasurementPlan { get }
    /// The BB 9.1 target its figure is reported against, `nil` for a row that states no time (a count row or the
    /// framework's own cost). No figure ever fails a run (TESTING rule 4); only `iterate`'s checks do.
    var budget: Budget? { get }
    /// Builds what `iterate` needs; not timed.
    func prepare() async throws(BenchFailure)
    /// The timed operation.
    func iterate() async throws(BenchFailure)
    /// Removes what `prepare` built; runs even when a run failed.
    func teardown() async
}

extension BenchScenario {
    /// Scenarios measure with the standard plan unless they say otherwise.
    package var plan: MeasurementPlan { .standard }

    /// Scenarios state no target unless they declare one.
    package var budget: Budget? { nil }

    /// Most scenarios need no setup.
    package func prepare() async throws(BenchFailure) {}

    /// Most scenarios leave nothing behind.
    package func teardown() async {}
}

/// The dotted name of a scenario, such as `store.fence` or `app.coldLaunch`.
///
/// Names key the release reports and the command line, so they are restricted to ASCII letters, digits and
/// single dots between non-empty segments: a name can be written into a path, a JSON key and a shell word
/// without quoting.
package struct ScenarioName: Sendable, Hashable, CustomStringConvertible {
    /// The name text.
    package let rawValue: String

    /// Validates `rawValue`.
    package init(_ rawValue: String) throws(ScenarioNameError) {
        let segments = rawValue.split(separator: ".", omittingEmptySubsequences: false)
        guard !rawValue.isEmpty, segments.allSatisfy({ !$0.isEmpty }) else {
            throw .emptySegment(rawValue)
        }
        guard rawValue.utf8.allSatisfy(Self.isNameByte) else {
            throw .forbiddenCharacter(rawValue)
        }
        self.rawValue = rawValue
    }

    /// The name a catalog declares for its scenario; a malformed one is the catalog's bug, reported as such.
    package static func declared(_ text: String) throws(BenchCatalogError) -> ScenarioName {
        do {
            return try ScenarioName(text)
        } catch {
            throw .invalidName(error)
        }
    }

    /// The name itself.
    package var description: String { rawValue }

    /// Whether a byte may appear in a name.
    private static func isNameByte(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
            UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "."):
            true
        default:
            false
        }
    }
}

/// How many times a scenario runs before and while it is measured (ES 1.10: three warm-ups).
package struct MeasurementPlan: Sendable, Hashable {
    /// Runs that are executed and thrown away.
    package let warmups: Int
    /// Runs whose duration is recorded, at least one.
    package let measuredRuns: Int

    /// Validates a plan with no negative warm-ups and at least one measured run.
    package init(warmups: Int, measuredRuns: Int) throws(MeasurementPlanError) {
        guard warmups >= 0 else {
            throw .negativeWarmups(warmups)
        }
        guard measuredRuns >= 1 else {
            throw .noMeasuredRuns
        }
        self.warmups = warmups
        self.measuredRuns = measuredRuns
    }

    /// Three warm-ups and twenty measured runs.
    package static let standard = MeasurementPlan(validWarmups: 3, validRuns: 20)

    /// Wraps counts known to be valid.
    private init(validWarmups: Int, validRuns: Int) {
        warmups = validWarmups
        measuredRuns = validRuns
    }
}

/// Why a scenario name was refused.
package enum ScenarioNameError: Error, Sendable, Equatable {
    /// The name is empty or has an empty segment (leading, trailing or doubled dot).
    case emptySegment(String)
    /// The name has a character other than an ASCII letter, digit or dot.
    case forbiddenCharacter(String)
}

/// Why a measurement plan was refused.
package enum MeasurementPlanError: Error, Sendable, Equatable {
    /// Warm-ups are not negative.
    case negativeWarmups(Int)
    /// A scenario is measured at least once.
    case noMeasuredRuns
}
