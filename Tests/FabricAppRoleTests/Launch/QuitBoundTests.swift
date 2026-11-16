import AppKit
import FabricAppRole
import FabricCore
import FabricPlatform
import FabricRuntime
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Synchronization
import Testing

/// Quit always ends (2026-11-16: a test copy with a connected program, asked to quit, answered AppKit "terminate later"
/// and never ended): AppKit is answered once the accounts yielded, or `QuitReply.bound` after the quit was decided,
/// whichever comes first; and the quit question's facts are read for at most `AppComposition.quitQuestionReadBound`,
/// after which the app quits without asking. Only the person's answer to a question shown is waited for without a bound.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct QuitBoundTests {
    /// The accounts never yield: nothing is answered before the bound, AppKit is told to terminate at it, once, and the
    /// composition's late answer adds nothing.
    @Test func aQuitWhoseAccountsNeverYieldEndsAtTheBound() async {
        // Arrange
        let time = ManualTimeSource()
        let application = RecordedReplies()
        let reply = QuitReply(application: application, time: time.timeSource)

        // Act
        reply.armDeadline()
        await time.advance(by: QuitReply.bound - .milliseconds(1))
        let beforeTheBound = application.replies
        await time.advance(by: .milliseconds(1))
        let atTheBound = application.replies
        reply.reply(toApplicationShouldTerminate: true)

        // Assert
        #expect(beforeTheBound.isEmpty)
        #expect(atTheBound == [true])
        #expect(application.replies == [true])
    }

    /// The accounts yield in time: AppKit is answered then, and the bound passing later answers nothing more.
    @Test func aQuitWhoseAccountsYieldIsAnsweredOnceWhenTheyDo() async {
        // Arrange
        let time = ManualTimeSource()
        let application = RecordedReplies()
        let reply = QuitReply(application: application, time: time.timeSource)

        // Act
        reply.armDeadline()
        await time.advance(by: .seconds(1))
        reply.reply(toApplicationShouldTerminate: true)
        await time.advance(by: QuitReply.bound)

        // Assert
        #expect(application.replies == [true])
    }

    /// The quit question's facts never come (the silenced reasons' store does not answer, as a read held behind an
    /// account changing hands): with a reason to ask about, the app quits without asking once the read's bound passed,
    /// and no question shows.
    @Test func aQuitQuestionWhoseFactsNeverComeQuitsWithoutAsking() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        try #require(open.composition.agentStatus).record(.needsApproval)
        let stuck = UnansweredSuppression()
        open.scene.preferences.quitSuppression = stuck

        // Act
        let asking = open.scene.begin("test.confirmQuit") { await open.composition.confirmQuit(.quitFabric) }
        await open.scene.run(until: { asking.value != nil }, passingAtMost: 50)
        let decision = asking.value
        let sheets = open.window.statistics.quitSheets
        stuck.answerAll()
        await open.close()

        // Assert
        #expect(decision == .quit)
        #expect(sheets == 0)
        #expect(stuck.asked >= 1)
    }
}

/// AppKit's side of the answers, recorded.
@MainActor
private final class RecordedReplies: TerminationReplying {
    /// The answers, in order.
    private(set) var replies: [Bool] = []

    /// Records an answer.
    func reply(toApplicationShouldTerminate shouldTerminate: Bool) {
        replies.append(shouldTerminate)
    }
}

/// A silenced-reasons store whose read never answers until the test lets it.
private final class UnansweredSuppression: QuitPromptSuppression {
    /// The reads waiting, and how many were made.
    private let state = Mutex<(asked: Int, waiting: [TrackedResumer<Set<String>, Never>])>((0, []))

    /// The reads made.
    var asked: Int {
        state.withLock { $0.asked }
    }

    /// Waits until `answerAll()`.
    func suppressedCodes() async -> Set<String> {
        await TrackedContinuation.wait { (resumer: TrackedResumer<Set<String>, Never>) in
            state.withLock { state in
                state.asked += 1
                state.waiting.append(resumer)
            }
        }
    }

    /// Nothing is silenced.
    func suppress(_ codes: Set<String>) async {}

    /// Answers every read waiting: nothing silenced.
    func answerAll() {
        let waiting = state.withLock { state in
            defer { state.waiting = [] }
            return state.waiting
        }
        waiting.forEach { $0.resume(returning: []) }
    }
}
