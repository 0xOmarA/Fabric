import FabricTestHarness
import Testing

/// Reserves a design test's tuwunel server slots before its time limit starts (ES 1.13.1), as the integration suite's
/// trait of the same name does, so the limit measures only the test's own work: the trait builds the design variant's
/// template and takes the slots in the scope Swift Testing runs once per test function, outside the limits of its
/// cases, and every instance the test starts borrows from the reservation.
struct ReservedServerSlots: TestTrait, SuiteTrait, TestScoping {
    /// How many servers the test runs at once.
    let count: Int

    /// On a suite, the trait reaches every test function in it.
    var isRecursive: Bool { true }

    /// The scope of a test function as a whole; a suite and a single case get none.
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
        try await TuwunelInstance.prepareTemplate(for: DesignScene.variant)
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
