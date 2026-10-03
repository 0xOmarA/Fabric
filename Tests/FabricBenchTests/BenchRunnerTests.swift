import FabricBench
import FabricTestDoubles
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

    /// The report carries the gate class and budget the scenario declares.
    @Test func reportCarriesTheScenarioGate() async throws {
        // Arrange
        let budget = try Budget(.p99, limit: .milliseconds(5))
        let scenario = try RecordingScenario(
            plan: MeasurementPlan(warmups: 0, measuredRuns: 2), failure: .none, gate: .reporting(budget: budget))

        // Act
        let report = try await BenchRunner().measure(scenario)

        // Assert
        #expect(report.gateClass == .reporting)
        #expect(report.budget == budget)
    }

    /// A failing run fails the whole measurement and still tears the scenario down.
    @Test func failingRunFailsTheMeasurementAndStillTearsDown() async throws {
        // Arrange
        let scenario = try RecordingScenario(
            plan: MeasurementPlan(warmups: 0, measuredRuns: 3), failure: .iteration(number: 2))

        // Act
        let failure = await #expect(throws: BenchFailure.self) { try await BenchRunner().measure(scenario) }

        // Assert
        #expect(failure == .iteration(.unexpectedCount(expected: 3, actual: 2)))
        #expect(scenario.events == ["prepare", "iterate", "iterate", "teardown"])
    }

    /// A scenario whose preparation fails never iterates and is not torn down, because nothing was built.
    @Test func failingPreparationSkipsEveryRun() async throws {
        // Arrange
        let scenario = try RecordingScenario(plan: .standard, failure: .preparation)

        // Act
        let failure = await #expect(throws: BenchFailure.self) { try await BenchRunner().measure(scenario) }

        // Assert
        #expect(failure == .preparation(.workspaceUnavailable(unavailableFolder, unavailableCause)))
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
    /// The gate the report carries.
    let gate: ScenarioGate
    /// Where this scenario fails.
    private let failure: PlannedFailure
    /// The calls received so far, by name.
    private let log = Mutex<[String]>([])

    /// A scenario with `plan` and a planned failure.
    init(plan: MeasurementPlan, failure: PlannedFailure, gate: ScenarioGate = .gating(budget: nil)) throws {
        name = try ScenarioName("tests.recording")
        self.plan = plan
        self.gate = gate
        self.failure = failure
    }

    /// The calls received, in order.
    var events: [String] { log.withLock { $0 } }

    /// Records the call, failing when planned.
    func prepare() async throws(BenchFailure) {
        log.withLock { $0.append("prepare") }
        if case .preparation = failure {
            throw .preparation(.workspaceUnavailable(unavailableFolder, unavailableCause))
        }
    }

    /// Records the call, failing on the planned run.
    func iterate() async throws(BenchFailure) {
        let count = log.withLock { events -> Int in
            events.append("iterate")
            return events.filter { $0 == "iterate" }.count
        }
        if case .iteration(let number) = failure, number == count {
            throw .iteration(.unexpectedCount(expected: 3, actual: number))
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

/// The folder the recording scenario reports it could not create.
private let unavailableFolder = URL(filePath: "/nowhere")

/// The cause the recording scenario reports for its failed preparation.
private let unavailableCause = SystemFailure(domain: "test", code: 1)
