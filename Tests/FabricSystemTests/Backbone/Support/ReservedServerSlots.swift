import FabricTestHarness
import Testing

/// Reserves a test's tuwunel server slots before its time limit starts (ES 1.13.1), so the limit measures only
/// the test's own work.
///
/// Swift Testing runs a test case's whole body, and every per-case trait scope, inside the case's `.timeLimit`.
/// A `TuwunelInstance.start` there waits for one of the pool's `FABRIC_MAX_SERVERS` slots while other tests'
/// servers run, and on a loaded machine that wait alone outlasted one-minute limits. This trait does the
/// waiting in the scope Swift Testing runs once per test function, outside the limits of its cases: it builds
/// the run's template database (the other shared work a first server start would do on the test's clock), takes
/// the slots together with `HarnessPool.reserve(_:)` and runs the test function with them as its
/// `SlotReservation`, which every instance the test starts borrows from without waiting.
///
/// Every test that starts a server and has a time limit carries the trait beside the limit, on the test or on
/// its suite (where it reaches each test function of the suite, never the suite as a whole):
///
/// ```swift
/// @Test(.reservedServerSlots(1), .timeLimit(.minutes(1)))
/// func uploadedMediaIsServedBackByteExactWithProgress() async throws { ... }
/// ```
///
/// The count is how many servers the test runs at once; a server started beyond it fails with
/// `HarnessFailure.reservationExhausted`. The cases of a parameterized test share one reservation, so such a
/// test runs its cases `.serialized`. A scenario fixture of a timed test that lacks the trait fails at once
/// with `ServerSlotFailure.unreservedTimedTest` (`requireReservationWhenTimed()`) instead of waiting for a slot
/// inside the limit.
struct ReservedServerSlots: TestTrait, SuiteTrait, TestScoping {
    /// How many servers the test runs at once.
    let count: Int

    /// On a suite, the trait reaches every test function in it.
    var isRecursive: Bool { true }

    /// The scope of a test function as a whole (`testCase` is `nil`): only that scope runs outside the time limits
    /// of the function's cases. A suite gets none, since a suite-wide reservation would hold slots for tests
    /// still waiting their turn, and neither does a single case, whose scope runs inside its limit.
    func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? {
        switch (test.isSuite, testCase) {
        case (false, .none):
            self
        case (true, _), (false, .some):
            nil
        }
    }

    /// Builds the template, takes the slots and runs the test function with them as its reservation.
    @concurrent func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @concurrent @Sendable () async throws -> Void
    ) async throws {
        try await TuwunelInstance.prepareTemplate(for: InstanceVariant())
        let reservation = try await HarnessPool.shared.reserve(count)
        try await reservation.run { try await function() }
    }
}

extension ReservedServerSlots {
    /// Fails at once when the running test has a time limit (its own or its suite's) but no reservation, so a
    /// scenario fixture never waits for other tests' servers inside that limit; an untimed test, or one that holds
    /// its reservation, passes.
    ///
    /// The harness cannot ask Swift Testing (lint L1 keeps `Testing` out of test-support targets), so the scenario
    /// fixtures every timed server test goes through call this before they start their server.
    static func requireReservationWhenTimed() throws(ServerSlotFailure) {
        guard let test = Test.current, test.timeLimit != nil, SlotReservation.current == nil else {
            return
        }
        throw .unreservedTimedTest(name: test.name)
    }
}

/// Why a scenario refused to start a server.
enum ServerSlotFailure: Error, Equatable {
    /// The named test has a time limit but no `reservedServerSlots` trait: its server would wait for a pool slot
    /// inside that limit.
    case unreservedTimedTest(name: String)
}

extension Trait where Self == ReservedServerSlots {
    /// Reserves `count` server slots for each test function it reaches, before its time limit starts.
    static func reservedServerSlots(_ count: Int) -> Self {
        ReservedServerSlots(count: count)
    }
}
