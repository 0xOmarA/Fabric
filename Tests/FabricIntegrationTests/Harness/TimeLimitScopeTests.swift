import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// What a test's time limit measures (ES 1.13.1): only the test's own run. The shared waits a test makes before its
/// work (a server slot of the pool, the engine gate that crash tests hold for minutes) happen in the scope Swift
/// Testing runs once per test function, outside the limit of each case, through the `reservedServerSlots` and
/// `engineGate` traits; a timed scenario that lacks them fails at once with a failure that says so, instead of
/// waiting inside its limit until the limit runs out.
@Suite(.scratchDirectory)
struct TimeLimitScopeTests {
    /// Both traits scope the test function as a whole and never a single case: Swift Testing runs a case's scope
    /// inside the case's time limit, so a wait there would count against it. (The test carries the gate trait,
    /// whose scope serves only functions that declare it.)
    @Test(.engineGate(.shared)) func slotAndGateTraitsScopeTheTestFunctionAndNeverACase() throws {
        // Arrange
        let test = try #require(Test.current)
        let testCase = try #require(Test.Case.current)
        let slots = ReservedServerSlots(count: 1)
        let gate = EngineGateTrait(mode: .shared)

        // Act
        let slotScopes = ScopeView(function: slots.scopeProvider(for: test, testCase: nil) != nil, testCase: slots.scopeProvider(for: test, testCase: testCase) != nil)
        let gateScopes = ScopeView(function: gate.scopeProvider(for: test, testCase: nil) != nil, testCase: gate.scopeProvider(for: test, testCase: testCase) != nil)

        // Assert
        #expect(slotScopes == ScopeView(function: true, testCase: false))
        #expect(gateScopes == ScopeView(function: true, testCase: false))
    }

    /// A function that gets the gate trait from its suite and from itself takes the gate once, in the strongest mode
    /// asked for: an exclusive hold nested in a shared one would wait for its own shared hold.
    @Test func gateIsTakenInTheStrongestModeTheTraitsAskFor() {
        // Arrange
        let sharedOnly: [any Trait] = [.engineGate(.shared), .engineGate(.shared)]
        let mixed: [any Trait] = [.engineGate(.shared), .reservedServerSlots(1), .engineGate(.exclusive)]
        let none: [any Trait] = [.reservedServerSlots(1)]

        // Act
        let modes = [EngineGateTrait.strongestMode(in: sharedOnly), EngineGateTrait.strongestMode(in: mixed), EngineGateTrait.strongestMode(in: none)]

        // Assert
        #expect(modes == [.shared, .exclusive, nil])
    }

    /// A test with a time limit but no reservation is refused before its scenario starts a server, naming the test,
    /// instead of waiting for a pool slot inside the limit.
    @Test(.timeLimit(.minutes(1))) func timedScenarioWithoutAReservationIsRefusedBeforeItsServerStarts() async throws {
        // Arrange
        let name = try #require(Test.current).name
        let bodyRan = Flag()

        // Act
        let failure = await #expect(throws: ServerSlotFailure.self) {
            try await NetFixture.with(variant: InstanceVariant(suite: "unreserved-timed")) { _ in bodyRan.raise() }
        }

        // Assert
        #expect(failure == .unreservedTimedTest(name: name))
        #expect(bodyRan.isRaised == false)
    }

    /// A timed test that holds its reservation, and a test without a time limit, pass the check.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(1))) func reservedTimedTestPassesTheReservationCheck() async {
        // Arrange
        let check = { () throws(ServerSlotFailure) in try ReservedServerSlots.requireReservationWhenTimed() }

        // Act
        let outcome = Result(catching: check)

        // Assert
        #expect(throws: Never.self) { try outcome.get() }
        #expect(SlotReservation.current?.size == 1)
    }

    /// Without a time limit nothing is counted against one, so an unreserved test may wait for the pool.
    @Test func untimedTestPassesTheReservationCheck() async {
        // Arrange
        let check = { () throws(ServerSlotFailure) in try ReservedServerSlots.requireReservationWhenTimed() }

        // Act
        let outcome = Result(catching: check)

        // Assert
        #expect(throws: Never.self) { try outcome.get() }
        #expect(SlotReservation.current == nil)
    }

    /// An engine scenario in a test without the gate trait fails at once, before any server starts, rather than
    /// waiting for the gate inside the test's limit while a crash test holds it.
    @Test func engineScenarioWithoutTheGateIsRefusedAtOnce() async {
        // Arrange
        let bodyRan = Flag()

        // Act
        let failure = await #expect(throws: EngineGateFailure.self) {
            try await EngineFixture.with(suite: "ungated") { _ in bodyRan.raise() }
        }

        // Assert
        #expect(failure == .notHeld(needed: .shared))
        #expect(bodyRan.isRaised == false)
    }

    /// A runtime scenario runs production sync engines, so a test without the gate trait is refused at once, before
    /// any server starts: otherwise its engines would run while a crash test's points are armed, and a skeleton failed
    /// by an injected fault would leave its scenario waiting for a request that never comes.
    @Test func runtimeScenarioWithoutTheGateIsRefusedAtOnce() async {
        // Arrange
        let bodyRan = Flag()

        // Act
        let failure = await #expect(throws: EngineGateFailure.self) {
            try await RuntimeScenario.with(time: .system) { _ in bodyRan.raise() }
        }

        // Assert
        #expect(failure == .notHeld(needed: .shared))
        #expect(bodyRan.isRaised == false)
    }

    /// A crash scenario (it arms process-wide crash points) in a test that holds the gate only shared is refused:
    /// other engines would run while its points are armed.
    @Test(.engineGate(.shared)) func exclusiveScenarioUnderASharedGateIsRefused() async {
        // Arrange
        let bodyRan = Flag()

        // Act
        let failure = await #expect(throws: EngineGateFailure.self) {
            try await EngineFixture.with(suite: "ungated-crash", gate: .exclusive) { _ in bodyRan.raise() }
        }

        // Assert
        #expect(failure == .heldTooWeakly(held: .shared, needed: .exclusive))
        #expect(bodyRan.isRaised == false)
    }

    /// Under the trait the test function runs as a holder of the gate in the trait's mode.
    @Test(.engineGate(.shared)) func gateTraitRunsTheTestAsASharedHolder() {
        // Arrange
        let check = { () throws(EngineGateFailure) in try EngineTestGate.require(.shared) }

        // Act
        let outcome = Result(catching: check)

        // Assert
        #expect(EngineTestGate.held == .shared)
        #expect(throws: Never.self) { try outcome.get() }
    }

    /// `hold` makes the gate the task's held one while its body runs and only then, and a shared request that
    /// arrives while an exclusive holder runs waits until that holder leaves.
    @Test func holdMarksTheTaskAsHolderAndSharedWaitsBehindExclusive() async throws {
        // Arrange
        let gate = EngineTestGate()
        let exclusiveIn = Flag()
        let sharedIn = Flag()
        let leave = AsyncStream<Void>.makeStream()

        // Act
        async let exclusiveSaw: GateMode? = gate.hold(.exclusive) { () async -> GateMode? in
            exclusiveIn.raise()
            for await _ in leave.stream {}
            return EngineTestGate.held
        }
        try await eventually("the exclusive holder is in") { exclusiveIn.isRaised }
        async let sharedSaw: GateMode? = gate.hold(.shared) { () async -> GateMode? in
            sharedIn.raise()
            return EngineTestGate.held
        }
        try await eventually("the shared request waits") { gate.waitingCallers == 1 }
        let sharedInWhileExclusive = sharedIn.isRaised
        leave.continuation.finish()
        let held = try await [exclusiveSaw, sharedSaw]

        // Assert
        #expect(sharedInWhileExclusive == false)
        #expect(held == [.exclusive, .shared])
        #expect(EngineTestGate.held == nil)
        #expect(gate.waitingCallers == 0)
    }
}

/// Whether a trait scopes the test function and a single case of it.
private struct ScopeView: Equatable {
    /// It provides a scope for the test function as a whole.
    let function: Bool
    /// It provides a scope for one case.
    let testCase: Bool
}
