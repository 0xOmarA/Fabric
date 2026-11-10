import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// Self-tests of the capability harness's app side (PLAN W15.2; `CapabilityApp`, `CapabilityScenario`,
/// `ComposedAppHost`): a wait that comes to rest short of its condition fails there with the clock's report instead of
/// moving time on, a quit that cannot end fails with the report instead of waiting for ever, a host whose main queue
/// keeps moving fails its settle instead of hopping for ever, two apps on one scenario each settle through a listener of
/// their own, and the app draws with the display settings the test fixed, never the Mac's.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CapabilityHarnessTests {
    /// Signed in and at rest, the app still has deadlines further off than a wait's patience (its sync's): a wait for a
    /// condition that never comes fails with the clock's report, and the time line moved no further than the patience.
    @Test func settleFailsAtRestWithTheClockReportInsteadOfSteppingPastItsPatience() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let before = await scenario.server.timeline.now

            // Act
            let failure: CapabilityFailure?
            do {
                try await app.settle("a condition that never holds") { false }
                failure = nil
            } catch let caught as CapabilityFailure {
                failure = caught
            }
            let moved = await scenario.server.timeline.now - before
            let pending = try #require(app.time.nextDeadline)

            // Assert
            guard case .rested(let what, let report) = failure else {
                Issue.record("the wait did not fail at rest: \(String(describing: failure))")
                return
            }
            #expect(what == "a condition that never holds")
            #expect(report.contains("sleepers:"))
            #expect(moved <= CapabilityApp.restPatience)
            #expect(moved + pending.after > CapabilityApp.restPatience)
        }
    }

    /// Fabric › Quit asks the quit question, which no one answers: the quit fails with the clock's report, which names
    /// the wait for the user's decision, and replies nothing to AppKit, instead of waiting for the app's task for ever.
    @Test func quitFailsWithTheClockReportWhenTheAppCannotEnd() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            let board = try #require(app.composition.process?.environment.board)
            await board.report(.problem(.sessionEnded), from: .session, account: session.surface.account.key)
            try await app.settle("the account's notifications reported worse") { true }
            app.answersQuitSheet = false

            // Act
            let failure: CapabilityFailure?
            do {
                try await app.quit(deadlines: 2)
                failure = nil
            } catch let caught as CapabilityFailure {
                failure = caught
            }

            // Assert
            guard case .notQuit(let why, let phase, let report) = failure else {
                Issue.record("the quit did not fail: \(String(describing: failure))")
                return
            }
            #expect(why == "it rested short of quitting")
            #expect(phase == "running")
            #expect(report.contains("app.quitDecision"))
            #expect(app.termination.replies.isEmpty)
        }
    }

    /// Two apps on one scenario, Alice's and Bob's, each join the time line through a listener of their own, so each
    /// signs in and settles; joining a second host through a listener another host joined through is refused.
    @Test func twoAppsOnOneScenarioEachSettleThroughTheirOwnListener() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let bob = try await scenario.server.registerUser(prefix: "bob")
            let first = try await scenario.launchApp()
            let second = try await scenario.launchApp()

            // Act
            let aliceSession = try await first.signIn(alice)
            let bobSession = try await second.signIn(bob)
            try await first.settle("both apps at rest") { true }
            let shared: CapabilityServerFailure?
            do throws(CapabilityServerFailure) {
                try await scenario.server.join(second.host, through: first.listener)
                shared = nil
            } catch {
                shared = error
            }

            // Assert
            #expect(first.listener.url != second.listener.url)
            #expect(aliceSession.surface.account.userId == alice.userID)
            #expect(bobSession.surface.account.userId == bob.userID)
            #expect(shared == .listenerShared(first.listener.url, joined: "app", joining: "app"))
        }
    }

    /// The app's own drawing reads the accessibility display settings the test fixed, whatever this Mac's are. The test
    /// fixes every setting the other way from this Mac's, so a part that reads the Mac's has other settings than the
    /// fixed ones, and reads them back from what the window built: the shell's source, the search results card's, and
    /// the settings the conversation's row of a search result flashed under. A launch that fixes none has every
    /// setting off.
    @Test func theAppDrawsWithTheDisplaySettingsTheTestFixedNeverTheMacs() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let mac = DisplayOptionsSource.shared.options
            let fixed = DisplayOptions(
                transparency: mac.transparency == .reduced ? .standard : .reduced, contrast: mac.contrast == .increased ? .standard : .increased,
                motion: mac.motion == .reduced ? .standard : .reduced, differentiation: mac.differentiation == .withoutColour ? .colour : .withoutColour)
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Harbour", members: [alice])
            let message = try await bob.sendText("The ferry leaves at nine", to: room)
            let standard = try await scenario.launchApp()
            let app = try await scenario.launchApp(display: fixed)
            let session = try await app.signIn(alice)
            try await app.settle("the room in the list") { session.listModel.content.items.contains { $0.id == room } }

            // Act
            try await app.searchMessages(for: "ferry")
            let row = try await app.openSearchResult(message)
            let window = try app.window
            let shell = window.shell.options
            let card = window.search?.presenter.host.card.options

            // Assert
            #expect(standard.parts.displayOptions !== DisplayOptionsSource.shared)
            #expect(standard.parts.displayOptions.options == .standard)
            #expect(shell === app.parts.displayOptions)
            #expect(shell.options == fixed)
            #expect(card === app.parts.displayOptions)
            #expect(row.jumpFlash != nil)
            #expect(row.jumpOptions == fixed, "this Mac's settings: \(mac)")
        }
    }

    /// Main-queue work that queues more work at every turn keeps the composition moving: the host's settle fails once
    /// it saw the composition move as many times as its limit allows, with the clock's report, while the work still had
    /// turns to run. The work would have stopped by itself later, so a settle without the bound returns instead of hanging.
    /// The main queue runs a few turns per hop, many more while the settle's task waits for a thread on a loaded Mac, so
    /// the limit is small and the work has a hundred thousand turns per hop of it.
    @Test func hostSettleFailsWhenTheMainQueueKeepsMovingTheComposition() async throws {
        // Arrange
        let time = ManualTimeSource()
        let census = ResourceCensus(activity: time.activity)
        let host = ComposedAppHost(
            name: "churning", root: try TestScratch.newFolder(named: "churn"), time: time, exchanges: census.counter(CensusName("net.inFlight")),
            frames: HandFrames(), churnLimit: 10)
        let churn = MainQueueChurn(activity: time.activity, turns: 10 * 100_000)

        // Act
        churn.start()
        let failure: HarnessFailure?
        do throws(HarnessFailure) {
            _ = try await host.settle()
            failure = nil
        } catch {
            failure = error
        }
        let left = churn.remaining
        churn.stop()

        // Assert
        guard case .malformed(let what, let reason) = failure else {
            Issue.record("the settle did not fail: \(String(describing: failure))")
            return
        }
        #expect(what == "churning settle")
        #expect(reason.contains("moved the composition 10 times"))
        #expect(reason.contains("sleepers:"))
        #expect(left > 0)
    }
}

/// Main-queue work that queues itself again at every turn, each turn starting a tracked task, for a number of turns.
@MainActor
final class MainQueueChurn {
    /// The activity each turn's task is tracked in.
    private let activity: Activity
    /// The turns still to run.
    private(set) var remaining: Int

    /// Churn of `turns` turns in `activity`.
    init(activity: Activity, turns: Int) {
        self.activity = activity
        remaining = turns
    }

    /// Queues the first turn.
    func start() {
        queueTurn()
    }

    /// Runs no further turn.
    func stop() {
        remaining = 0
    }

    /// Queues one turn on the main queue: it starts a tracked task and queues the next turn.
    private func queueTurn() {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard self.remaining > 0 else {
                    return
                }
                self.remaining -= 1
                let turn: @MainActor () -> Void = {}
                _ = self.activity.root("churn.turn", operation: turn)
                self.queueTurn()
            }
        }
    }
}
