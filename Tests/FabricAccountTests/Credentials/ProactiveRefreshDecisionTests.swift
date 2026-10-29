import FabricAccount
import FabricCore
import Testing

/// `ProactiveRefreshTimer.decide(_:now:phase:)`, the timer's whole decision as a pure function (EI 1.10's quiet-moment
/// rule): asleep it always waits for a change, a pause holds until its end, and a due token waits for the first segment
/// and for 5 s after a path change while an expired one is refreshed at once. Every row is an exact expected decision.
struct ProactiveRefreshDecisionTests {
    /// Between `willSleep` and the next wake nothing is refreshed, whatever the token's phase, the segment, the path or a
    /// pause say.
    @Test(arguments: [TokenPhase.unscheduled, .notYetDue(remaining: .seconds(30)), .due, .expired])
    func asleepTheTimerWaitsForAChangeInEveryPhase(_ phase: TokenPhase) {
        // Arrange
        let inputs = RefreshTimerInputs(segment: .committed, power: .asleep, path: .noChangeSeen, pause: .none)

        // Act
        let decision = ProactiveRefreshTimer.decide(inputs, now: Self.now, phase: phase)

        // Assert
        #expect(decision == .waitForChange)
    }

    /// Awake, every combination of pause, phase, segment and path change gives the decision EI 1.10 names.
    @Test(arguments: DecisionRow.table)
    func awakeTheDecisionFollowsThePausePhaseSegmentAndPath(_ row: DecisionRow) {
        // Arrange
        let inputs = RefreshTimerInputs(segment: row.segment, power: .awake, path: row.path, pause: row.pause)

        // Act
        let decision = ProactiveRefreshTimer.decide(inputs, now: Self.now, phase: row.phase)

        // Assert
        #expect(decision == row.decision, "\(row.name)")
    }

    /// The reading every row decides at: 100 s into the timer's clock.
    static let now = ClockReading(sinceOrigin: .seconds(100))
}

/// One awake row of the decision table.
struct DecisionRow: Sendable, CustomTestStringConvertible {
    /// What the row checks.
    let name: String
    /// The first segment.
    let segment: RefreshSegment
    /// The last path change.
    let path: RefreshPathHistory
    /// The pause after a failure.
    let pause: RefreshPause
    /// The token's phase.
    let phase: TokenPhase
    /// The decision EI 1.10 asks for.
    let decision: RefreshTimerDecision

    /// The row's name in the test report.
    var testDescription: String { name }

    /// A reading `seconds` into the timer's clock.
    private static func at(_ seconds: Int64) -> ClockReading {
        ClockReading(sinceOrigin: .seconds(seconds))
    }

    /// The awake rows; `now` is 100 s.
    static let table: [DecisionRow] = [
        DecisionRow(
            name: "a pause that has not ended holds even an expired token until its end", segment: .committed, path: .noChangeSeen,
            pause: .until(at(130), attempt: .first), phase: .expired, decision: .waitUntil(at(130))),
        DecisionRow(
            name: "a pause that ended lets a due token through", segment: .committed, path: .noChangeSeen,
            pause: .until(at(100), attempt: .first), phase: .due, decision: .refreshNow),
        DecisionRow(
            name: "a pause until the next moment waits for a change", segment: .committed, path: .noChangeSeen, pause: .untilNextMoment,
            phase: .expired, decision: .waitForChange),
        DecisionRow(
            name: "an unscheduled token waits for a change", segment: .committed, path: .noChangeSeen, pause: .none, phase: .unscheduled,
            decision: .waitForChange),
        DecisionRow(
            name: "a token not yet due waits until its due instant", segment: .committed, path: .noChangeSeen, pause: .none,
            phase: .notYetDue(remaining: .seconds(25)), decision: .waitUntil(at(125))),
        DecisionRow(
            name: "an expired token is refreshed before the first segment", segment: .awaitingFirstSegment, path: .changed(at: at(99)),
            pause: .none, phase: .expired, decision: .refreshNow),
        DecisionRow(
            name: "a due token waits for the first segment", segment: .awaitingFirstSegment, path: .noChangeSeen, pause: .none,
            phase: .due, decision: .waitForChange),
        DecisionRow(
            name: "a due token after the first segment with no path change is refreshed", segment: .committed, path: .noChangeSeen,
            pause: .none, phase: .due, decision: .refreshNow),
        DecisionRow(
            name: "a due token within 5 s of a path change waits until 5 s after it", segment: .committed, path: .changed(at: at(96)),
            pause: .none, phase: .due, decision: .waitUntil(at(101))),
        DecisionRow(
            name: "a due token exactly 5 s after a path change is refreshed", segment: .committed, path: .changed(at: at(95)),
            pause: .none, phase: .due, decision: .refreshNow),
    ]
}
