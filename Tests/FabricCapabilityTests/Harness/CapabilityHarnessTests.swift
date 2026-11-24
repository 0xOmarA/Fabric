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
/// keeps moving fails its settle instead of hopping for ever, the app holds its Mac's `app.lock` from launch to quit, two
/// apps on one scenario each settle through a listener of their own, and the app draws with the display settings the test
/// fixed, never the Mac's.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CapabilityHarnessTests {
    /// Signed in and at rest, the members still have deadlines (the app's sync, its listener's long poll): a wait for a
    /// condition that never comes moves the timeline through them up to the ceiling and no further, then fails naming
    /// every member's next deadline and the clock's report.
    @Test func settleFailsAtTheCeilingNamingEveryMembersNextDeadline() async throws {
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
            let pending = try #require(await scenario.server.timeline.nextDue)

            // Assert
            guard case .rested(let what, let report) = failure else {
                Issue.record("the wait did not fail at rest: \(String(describing: failure))")
                return
            }
            #expect(what == "a condition that never holds")
            #expect(report.contains("sleepers:"))
            #expect(report.contains("next due: "), "\(report)")
            #expect(moved > .seconds(1), "the wait stopped at the old one-second patience: \(moved)")
            #expect(moved <= CapabilityApp.restCeiling)
            #expect(moved + pending.after > CapabilityApp.restCeiling)
        }
    }

    /// A condition only another member's deadline brings: Alice's message is held 10 s on her listener's clock, a deadline
    /// of the listener and not of the app. The wait moves the whole timeline to it and the send is answered. Before
    /// 2026-11-18 the wait moved only the app's own clock and one second in all, and declared the app at rest there: the
    /// shape of the launch ring test (the background part's hand-over) and of the both-start verification test.
    @Test func settleMovesToAnotherMembersDeadlineToReachItsCondition() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Held", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            _ = try await app.listener.addRule(ProxyMatch(method: .put, path: "/send/m.room.message/"), .delay(.seconds(10), at: .request))
            let before = await scenario.server.timeline.now

            // Act
            try await app.send("held ten seconds at the listener")
            try await app.settle("the held message answered", untilAsync: {
                try await app.listener.log().contains { $0.method == "PUT" && $0.path.contains("/send/m.room.message/") && $0.status == 200 }
            })
            let moved = await scenario.server.timeline.now - before

            // Assert
            #expect(moved >= .seconds(10), "the send was answered after \(moved)")
            #expect(moved <= CapabilityApp.restCeiling)
        }
    }

    /// Fabric › Quit asks the quit question, which no one answers: the quit fails with the clock's report, which names
    /// the wait for the user's decision, and replies nothing to AppKit, instead of waiting for the app's task for ever.
    @Test func quitFailsWithTheClockReportWhenTheAppCannotEnd() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try #require(app.composition.agentStatus).record(.needsApproval)
            try await app.settle("the background item reported switched off under Login Items") { true }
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

    /// The app holds its Mac's `app.lock` from its launch until it quits, as the UI role holds it for its process's life:
    /// the Mac's agent reads the app as running from that lock, so it steps aside at its next boundary and does not take
    /// the account back while the app waits for it. The harness once never took the lock, the agent read the app as quit,
    /// and on a busy Mac it took the store back right after yielding it; the relaunched app waited for good (whole check,
    /// 22 November 21:48, CallsLaunchRingCapabilityTests).
    @Test func theAppHoldsAppLockFromItsLaunchUntilItQuits() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let app = try await scenario.launchApp()
            try await app.settle("the app launched") { true }

            // Act
            let whileRunning = RoleLock.isAppRunning(app.mac.paths)
            try await app.quit()
            let afterQuit = RoleLock.isAppRunning(app.mac.paths)

            // Assert
            #expect(whileRunning == .running)
            #expect(afterQuit == .notRunning)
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
    /// fixed ones, and reads them back from what the window built: the sign-in page's motion (its refused field's
    /// shake and its spinners), the shell's source, the search results card's, and the settings the conversation's row
    /// of a search result flashed under. A launch that fixes none has every setting off.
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

            // Act
            let standardSignIn = try await standard.signInPage().motion
            let signIn = try await app.signInPage().motion
            let session = try await app.signIn(alice)
            try await app.settle("the room in the list") { session.listModel.content.items.contains { $0.id == room } }
            try await app.searchMessages(for: "ferry")
            let row = try await app.openSearchResult(message)
            let window = try app.window
            let shell = window.shell.options
            let card = window.search?.presenter.host.card.options

            // Assert
            #expect(standard.parts.displayOptions !== DisplayOptionsSource.shared)
            #expect(standard.parts.displayOptions.options == .standard)
            #expect(standardSignIn == .standard)
            #expect(signIn == fixed.motion, "this Mac's settings: \(mac)")
            #expect(shell === app.parts.displayOptions)
            #expect(shell.options == fixed)
            #expect(card === app.parts.displayOptions)
            #expect(row.jumpFlash != nil)
            #expect(row.jumpOptions == fixed, "this Mac's settings: \(mac)")
        }
    }

    /// Main-queue work that queues more work at every turn keeps the composition moving: the host's settle fails at the
    /// hop past its limit, with the clock's report, while the work still had turns to run. The test stands in for the main
    /// queue, so each hop finds exactly three turns of the work, whatever the Mac's load: the bound is reached after
    /// eleven hops and thirty-three turns, every time. The work stops by itself after sixty turns, so a settle without
    /// the bound returns at the twenty-first hop instead of hanging.
    @Test func hostSettleFailsWhenTheMainQueueKeepsMovingTheComposition() async throws {
        // Arrange
        let time = ManualTimeSource()
        let census = ResourceCensus(activity: time.activity)
        let queue = ChurningMainQueue(activity: time.activity, turns: 60, turnsPerHop: 3)
        let host = ComposedAppHost(
            name: "churning", root: try TestScratch.newFolder(named: "churn"), time: time, exchanges: census.counter(CensusName("net.inFlight")),
            frames: HandFrames(), churnLimit: 10, mainQueueHop: { await queue.hop() })

        // Act
        let failure: HarnessFailure?
        do throws(HarnessFailure) {
            _ = try await host.settle()
            failure = nil
        } catch {
            failure = error
        }

        // Assert
        guard case .malformed(let what, let reason) = failure else {
            Issue.record("the settle did not fail: \(String(describing: failure)), after \(queue.hops) hops")
            return
        }
        #expect(what == "churning settle")
        #expect(reason.contains("moved the composition 10 times"))
        #expect(reason.contains("sleepers:"))
        #expect(queue.hops == 11)
        #expect(queue.remaining == 60 - 11 * 3)
    }
}

/// The main queue of a churn test: work that queues itself again at every turn, each turn starting a tracked task, for a
/// number of turns. Each hop of the host's settle runs the same number of turns, so how often the settle sees the
/// composition move depends on the counts alone, never on how fast the Mac schedules threads.
@MainActor
final class ChurningMainQueue {
    /// The activity each turn's task is tracked in.
    private let activity: Activity
    /// The turns each hop runs while turns are left.
    private let turnsPerHop: Int
    /// The turns still to run.
    private(set) var remaining: Int
    /// The hops made so far.
    private(set) var hops = 0

    /// Work of `turns` turns in `activity`, `turnsPerHop` of them run at each hop.
    init(activity: Activity, turns: Int, turnsPerHop: Int) {
        self.activity = activity
        self.turnsPerHop = turnsPerHop
        remaining = turns
    }

    /// One hop to the end of the queue: the turns queued before it run, each starting a tracked task and queuing the
    /// next, up to `turnsPerHop` of them.
    func hop() {
        hops += 1
        for _ in 0..<min(turnsPerHop, remaining) {
            remaining -= 1
            let turn: @MainActor () -> Void = {}
            _ = activity.root("churn.turn", operation: turn)
        }
    }
}
