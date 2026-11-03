import FabricCore
import FabricTestHarness
import Synchronization
import Testing

/// `RigSettle`'s fixpoint over scripted participants (docs/TESTING.md 2 "Processes"; BB CR-W13-107): a pass repeats
/// exactly when a participant moved or became active after its own check in that pass (the work the server's route
/// hands a member settled before it), a quiet rig settles in one pass, and a cancelled participant settle ends it.
struct RigSettleTests {
    /// The participant listed second hands the one listed first work during its own settle, after the first one was
    /// checked: the fixpoint takes a second pass, settling each participant twice, and ends with both settled.
    @Test(arguments: ScriptedHandOff.allCases)
    func workHandedToAnEarlierParticipantAfterItsCheckTakesASecondPass(_ handOff: ScriptedHandOff) async throws {
        // Arrange
        let first = ScriptedParticipant()
        let second = ScriptedParticipant(handing: handOff, to: first)

        // Act
        let passes = try await RigSettle.fixpoint([first, second], what: "scripted")

        // Assert
        #expect(passes == 2)
        #expect(first.settles == 2)
        #expect(second.settles == 2)
        #expect(first.reading.state == .settled)
    }

    /// Participants that do nothing while they are settled take exactly one pass, each settled once.
    @Test func quietParticipantsSettleInOnePass() async throws {
        // Arrange
        let first = ScriptedParticipant()
        let second = ScriptedParticipant()

        // Act
        let passes = try await RigSettle.fixpoint([first, second], what: "scripted")

        // Assert
        #expect(passes == 1)
        #expect(first.settles == 1)
        #expect(second.settles == 1)
    }

    /// A participant whose settle ends because the calling task was cancelled ends the fixpoint with
    /// `HarnessFailure.cancelled` naming what was awaited, and the participants after it are not settled.
    @Test func aCancelledParticipantSettleEndsTheFixpoint() async {
        // Arrange
        let first = ScriptedParticipant(ending: .cancelled)
        let second = ScriptedParticipant()

        // Act
        let outcome: Result<Int, HarnessFailure>
        do {
            outcome = .success(try await RigSettle.fixpoint([first, second], what: "scripted"))
        } catch {
            outcome = .failure(error)
        }

        // Assert
        #expect(outcome == .failure(.cancelled(what: "scripted")))
        #expect(second.settles == 0)
    }
}

/// What a scripted participant does to the one it hands work to, during its own first settle.
enum ScriptedHandOff: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// A task of the other one ran and ended: its quiescence count moved.
    case ranAfterItsCheck
    /// A task of the other one is busy until the other one's next settle.
    case busyAfterItsCheck

    /// The case, as the test list shows it.
    var testDescription: String {
        rawValue
    }
}

/// A participant whose readings a test scripts: its settle counts itself, ends a busy task it was given, and on its
/// first call hands the scripted work to another participant.
private final class ScriptedParticipant: RigSettleParticipant {
    /// Its readings, its settles and its hand-off.
    private let state: Mutex<ScriptedState>
    /// The participant it hands work to.
    private let target: ScriptedParticipant?

    /// A participant that hands `handOff` to `target` during its first settle, or nothing, and whose settles end as
    /// `end` says.
    init(handing handOff: ScriptedHandOff? = nil, to target: ScriptedParticipant? = nil, ending end: ActivityWaitEnd = .reached) {
        state = Mutex(ScriptedState(handOff: handOff, end: end))
        self.target = target
    }

    /// How many times it was settled.
    var settles: Int {
        state.withLock { $0.settles }
    }

    /// Settles it: a busy task ends (one more quiescence), and the first call hands its work to the target.
    func settleAlone() async -> ActivityWaitEnd {
        let step = state.withLock { state -> ScriptedStep in
            state.settles += 1
            if state.state == .active {
                state.state = .settled
                state.quiescences += 1
            }
            defer { state.handOff = nil }
            return ScriptedStep(handOff: state.handOff, end: state.end)
        }
        if let handOff = step.handOff {
            target?.receive(handOff)
        }
        return step.end
    }

    /// Its reading now.
    var reading: RigSettleReading {
        state.withLock { RigSettleReading(quiescences: $0.quiescences, state: $0.state) }
    }

    /// Takes the work another participant handed it.
    private func receive(_ handOff: ScriptedHandOff) {
        state.withLock { state in
            switch handOff {
            case .ranAfterItsCheck: state.quiescences += 1
            case .busyAfterItsCheck: state.state = .active
            }
        }
    }
}

/// A scripted participant's state.
private struct ScriptedState {
    /// The work it hands on at its next settle; absent once handed.
    var handOff: ScriptedHandOff?
    /// How each of its settles ends.
    let end: ActivityWaitEnd
    /// Its settles so far.
    var settles = 0
    /// Its quiescence count.
    var quiescences = 0
    /// Whether it is settled.
    var state = RigParticipantState.settled
}

/// What one settle of a scripted participant does after its own bookkeeping.
private struct ScriptedStep {
    /// The work to hand on, if any.
    let handOff: ScriptedHandOff?
    /// How the settle ends.
    let end: ActivityWaitEnd
}
