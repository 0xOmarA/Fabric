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
/// test runs its cases `.serialized`.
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

extension Trait where Self == ReservedServerSlots {
    /// Reserves `count` server slots for each test function it reaches, before its time limit starts.
    static func reservedServerSlots(_ count: Int) -> Self {
        ReservedServerSlots(count: count)
    }
}
