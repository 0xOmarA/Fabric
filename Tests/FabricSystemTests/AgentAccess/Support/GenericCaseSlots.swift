import FabricTestHarness
import Testing

/// How many generic cases share the farm's one tuwunel at once (agent access 17.5, CR-W12-113): each case of a suite
/// that carries `.genericCaseSlot` (every generated suite of `Generic/Generated/`, `ListingGenericTests` and
/// `GenericKitTests`) runs while it holds one of `width` slots of the process's pool, taken in arrival order, and gives
/// it back when it ends. The bodies of `Generic/` and the listing test refuse to run without one (`required()`), so a
/// suite that calls them without the trait fails at once instead of adding scenarios to the farm.
///
/// Before the generic tests were split into one suite per body file and scenario file, they were four `.serialized`
/// suites (`AnnotationsGenericTests`, `ArgumentsGenericTests`, `ListingGenericTests` and `GenericKitTests`), so at most
/// four generic scenarios ran at once. Split, every case was free to start: the first full `system` run started every
/// generic case together and failed or hung tests of other suites, and `.serialized` inside each generated suite still
/// let one case of each of 52 suites run at once. The pool holds them to four across every suite, so the split adds no
/// scenario to what the farm carried before; the suites still run side by side, a scenario file's suites are still
/// admitted alone, and no suite needs `.serialized`.
///
/// ```swift
/// @Suite(.scratchDirectory, .genericCaseSlot)
/// struct FixtureNumbersToolTestsArgumentsGenericTests { ... }
/// ```
enum GenericCaseSlots {
    /// How many generic cases run at once in one test process. Four while every case built a world of its own (the most
    /// the four `.serialized` generic suites ran at once); eight since the cases lease started worlds (`GenericWorlds`),
    /// so a case adds clients and calls to the farm's tuwunel but no world, and four held the system suite to the slots'
    /// queue with most of the Mac idle.
    static let width = 8

    /// The pool of this test process.
    static let pool = HarnessPool(capacity: width, environment: .current)

    /// Whether the current task runs inside `run(in:_:)`.
    @TaskLocal static var holdsSlot = false

    /// Runs `body` while it holds a slot of `pool`, waiting in arrival order while every slot is held (a pending wait
    /// of the test, so a hang report names it); the slot goes back when `body` returns or throws.
    static func run<Value: Sendable>(in pool: HarnessPool = Self.pool, _ body: () async throws -> Value) async throws -> Value {
        let slot = await PendingWaits.shared.awaiting("one of the generic case slots") { await pool.acquire() }
        do {
            let value = try await $holdsSlot.withValue(true) { () async throws -> Value in try await body() }
            await slot.release()
            return value
        } catch {
            await slot.release()
            throw error
        }
    }

    /// Throws `GenericCaseSlotFailure.notHeld` unless the current task holds a slot: the first line of every generic
    /// body.
    static func required() throws(GenericCaseSlotFailure) {
        guard holdsSlot else {
            throw .notHeld
        }
    }
}

/// Why a generic body refused to run.
enum GenericCaseSlotFailure: Error, Equatable {
    /// It ran outside `GenericCaseSlots.run(in:_:)`: its suite lacks `.genericCaseSlot`.
    case notHeld
}

/// Runs every test case it applies to inside `GenericCaseSlots.run(in:_:)`; on a suite it reaches every test case of
/// the suite and of its nested suites, never the suite as a whole.
struct GenericCaseSlotTrait: TestTrait, SuiteTrait, TestScoping {
    /// A suite's trait reaches every test inside it.
    var isRecursive: Bool { true }

    /// Scopes each test case; a suite or a test function as a whole holds no slot.
    func scopeProvider(for test: Test, testCase: Test.Case?) -> GenericCaseSlotTrait? {
        testCase == nil ? nil : self
    }

    /// Runs the test case while it holds a slot, rethrowing the case's own error unchanged.
    @concurrent func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @concurrent @Sendable () async throws -> Void
    ) async throws {
        try await GenericCaseSlots.run { try await function() }
    }
}

/// The `.genericCaseSlot` spelling of the trait at call sites.
extension Trait where Self == GenericCaseSlotTrait {
    /// A generic case slot for every test case the trait applies to (`GenericCaseSlotTrait`).
    static var genericCaseSlot: Self { GenericCaseSlotTrait() }
}
