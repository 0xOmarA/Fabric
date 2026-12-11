import AppKit
import FabricAppRole
import FabricPlatform
import Testing

/// The window-less quit question's app-modal session begins on a run-loop turn of its own, never inside the task that
/// asks (`QuitModalStart`): run in place it kept every other main-actor job from running until the person answered,
/// taking the question down when an account left included. A session withdrawn before its turn never begins.
@MainActor
struct QuitModalStartTests {
    /// The session is handed to the turn, not run in place; when the turn runs, it begins once.
    @Test func theSessionBeginsOnItsOwnTurnOnce() {
        // Arrange
        let turn = HeldTurns()
        let modal = QuitModalStart()
        var sessions = 0

        // Act
        modal.begin(on: turn) { sessions += 1 }
        let inPlace = sessions
        turn.runAll()

        // Assert
        #expect(inPlace == 0)
        #expect(turn.started == 1)
        #expect(sessions == 1)
    }

    /// Withdrawn before its turn comes (an account it names left, or the answer came another way): nothing begins.
    @Test func aSessionWithdrawnBeforeItsTurnNeverBegins() {
        // Arrange
        let turn = HeldTurns()
        let modal = QuitModalStart()
        var sessions = 0

        // Act
        modal.begin(on: turn) { sessions += 1 }
        modal.withdraw()
        turn.runAll()

        // Assert
        #expect(sessions == 0)
    }

    @Test func permittingTheUpdatePaneStillFindsConfirmationsOnAnyWindow() {
        let main = TestSheetWindow()
        let settings = TestSheetWindow()
        let confirmation = TestSheetWindow()
        let other = TestSheetWindow()
        main.testSheet = settings
        #expect(SheetsAtQuit.innermostAttached(in: [main]) === settings)
        #expect(SheetsAtQuit.innermostAttached(in: [main], ignoring: settings) == nil)

        settings.testSheet = confirmation
        #expect(SheetsAtQuit.innermostAttached(in: [main], ignoring: settings) === confirmation)
        settings.testSheet = nil
        other.testSheet = confirmation
        #expect(SheetsAtQuit.innermostAttached(in: [main, other], ignoring: settings) === confirmation)

        main.testSheet = confirmation
        confirmation.testSheet = settings
        #expect(SheetsAtQuit.innermostAttached(in: [main], ignoring: settings) === settings)
    }
}

@MainActor
private final class TestSheetWindow: NSWindow {
    var testSheet: NSWindow?
    override var attachedSheet: NSWindow? { testSheet }
}

/// A turn that keeps what it is handed until the test runs it.
@MainActor
private final class HeldTurns: QuitStarting {
    /// The blocks handed over and not run yet.
    private var waiting: [@MainActor () -> Void] = []
    /// How many were handed over.
    private(set) var started = 0

    /// Keeps `quit`.
    nonisolated func start(_ quit: @escaping @MainActor () -> Void) {
        MainActor.assumeIsolated {
            started += 1
            waiting.append(quit)
        }
    }

    /// Runs what was handed over.
    func runAll() {
        let blocks = waiting
        waiting = []
        blocks.forEach { $0() }
    }
}
