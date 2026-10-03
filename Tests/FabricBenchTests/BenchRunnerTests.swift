import FabricBench
import Foundation
import Synchronization
import Testing

/// `BenchRunner`: preparation, warm-ups, measured runs and teardown, in that order.
struct BenchRunnerTests {
    /// Prepare runs once, then every warm-up and measured run iterates, then teardown runs once; only the
    /// measured runs are summarised.
    @Test func runnerPreparesWarmsUpMeasuresAndTearsDownInOrder() async throws {
        // Arrange
        let scenario = try RecordingScenario(plan: MeasurementPlan(warmups: 2, measuredRuns: 5), failure: .none)

        // Act
        let report = try await BenchRunner().measure(scenario)

        // Assert
        #expect(
            scenario.events == [
                "prepare", "iterate", "iterate", "iterate", "iterate", "iterate", "iterate", "iterate", "teardown",
            ])
        #expect(report.scenario == "tests.recording")
        #expect(report.runs == 5)
    }

    /// A failing run fails the whole measurement and still tears the scenario down.
    @Test func failingRunFailsTheMeasurementAndStillTearsDown() async throws {
        // Arrange
        let scenario = try RecordingScenario(
            plan: MeasurementPlan(warmups: 0, measuredRuns: 3), failure: .iteration(number: 2))

        // Act
        let failure = await #expect(throws: BenchFailure.self) { try await BenchRunner().measure(scenario) }

        // Assert
        #expect(failure == .iteration("run 2 failed"))
        #expect(scenario.events == ["prepare", "iterate", "iterate", "teardown"])
    }

    /// A scenario whose preparation fails never iterates and is not torn down, because nothing was built.
    @Test func failingPreparationSkipsEveryRun() async throws {
        // Arrange
        let scenario = try RecordingScenario(plan: .standard, failure: .preparation)

        // Act
        let failure = await #expect(throws: BenchFailure.self) { try await BenchRunner().measure(scenario) }

        // Assert
        #expect(failure == .preparation("cannot seed"))
        #expect(scenario.events == ["prepare"])
    }

    /// Plans refuse negative warm-ups and zero measured runs.
    @Test func measurementPlanRefusesNegativeWarmupsAndZeroRuns() {
        // Arrange
        let warmups = -1

        // Act
        let negative = #expect(throws: MeasurementPlanError.self) {
            try MeasurementPlan(warmups: warmups, measuredRuns: 1)
        }
        let none = #expect(throws: MeasurementPlanError.self) { try MeasurementPlan(warmups: 0, measuredRuns: 0) }

        // Assert
        #expect(negative == .negativeWarmups(-1))
        #expect(none == .noMeasuredRuns)
    }

    /// Scenario names are dotted ASCII words: empty segments and other characters are refused.
    @Test func scenarioNamesAreDottedAsciiWords() throws {
        // Arrange
        let valid = "app.coldLaunch"

        // Act
        let accepted = try ScenarioName(valid)
        let doubled = #expect(throws: ScenarioNameError.self) { try ScenarioName("store..fence") }
        let trailing = #expect(throws: ScenarioNameError.self) { try ScenarioName("store.") }
        let spaced = #expect(throws: ScenarioNameError.self) { try ScenarioName("store fence") }
        let empty = #expect(throws: ScenarioNameError.self) { try ScenarioName("") }

        // Assert
        #expect(accepted.rawValue == "app.coldLaunch")
        #expect(doubled == .emptySegment("store..fence"))
        #expect(trailing == .emptySegment("store."))
        #expect(spaced == .forbiddenCharacter("store fence"))
        #expect(empty == .emptySegment(""))
    }
}

/// A scenario that records the calls the runner makes and can fail on demand.
private final class RecordingScenario: BenchScenario {
    /// `tests.recording`.
    let name: ScenarioName
    /// The plan the runner follows.
    let plan: MeasurementPlan
    /// Where this scenario fails.
    private let failure: PlannedFailure
    /// The calls received so far, by name.
    private let log = Mutex<[String]>([])

    /// A scenario with `plan` and a planned failure.
    init(plan: MeasurementPlan, failure: PlannedFailure) throws {
        name = try ScenarioName("tests.recording")
        self.plan = plan
        self.failure = failure
    }

    /// The calls received, in order.
    var events: [String] { log.withLock { $0 } }

    /// Records the call, failing when planned.
    func prepare() async throws(BenchFailure) {
        log.withLock { $0.append("prepare") }
        if case .preparation = failure {
            throw .preparation("cannot seed")
        }
    }

    /// Records the call, failing on the planned run.
    func iterate() async throws(BenchFailure) {
        let count = log.withLock { events -> Int in
            events.append("iterate")
            return events.filter { $0 == "iterate" }.count
        }
        if case .iteration(let number) = failure, number == count {
            throw .iteration("run \(number) failed")
        }
    }

    /// Records the call.
    func teardown() async {
        log.withLock { $0.append("teardown") }
    }
}

/// Where a `RecordingScenario` fails.
private enum PlannedFailure {
    /// Never.
    case none
    /// In `prepare`.
    case preparation
    /// In the `number`-th call of `iterate`, counting from one.
    case iteration(number: Int)
}
