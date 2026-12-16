import FabricTestHarness
import Testing

/// Limit cases across suites because they all share the same local server.
struct GenericCaseSlotTrait: TestTrait, SuiteTrait, TestScoping {
    /// A suite's trait reaches every test inside it.
    private static let pool = HarnessPool(capacity: 8, environment: .current)

    var isRecursive: Bool { true }

    /// Scopes each test case; a suite or a test function as a whole holds no slot.
    func scopeProvider(for test: Test, testCase: Test.Case?) -> GenericCaseSlotTrait? {
        testCase == nil ? nil : self
    }

    /// Runs the test case while it holds a slot, rethrowing the case's own error unchanged.
    @concurrent func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @concurrent @Sendable () async throws -> Void
    ) async throws {
        let slot = await PendingWaits.shared.awaiting("one of the generic case slots") { await Self.pool.acquire() }
        do {
            try await function()
        } catch {
            await slot.release()
            throw error
        }
        await slot.release()
    }
}

/// The `.genericCaseSlot` spelling of the trait at call sites.
extension Trait where Self == GenericCaseSlotTrait {
    /// A generic case slot for every test case the trait applies to (`GenericCaseSlotTrait`).
    static var genericCaseSlot: Self { GenericCaseSlotTrait() }
}
