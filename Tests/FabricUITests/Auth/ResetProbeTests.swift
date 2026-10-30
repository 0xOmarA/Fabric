import FabricAPI
import FabricCore
import FabricTestTime
import Synchronization
import Testing

@testable import FabricAccount
@testable import FabricUI

/// The reset probe of the sign-in sheet's methods page (DESIGN 3.22's probe rule, decision 15): sent once the server
/// is discovered and only for a page with the password method, waited for in step 1, bounded to 5 s, retried after a
/// temporary answer on its schedule while the link waits disabled, and kept for the server once definitive. Time is the
/// test's `ManualTimeSource`: the probe and its retries are tracked tasks of its activity, so after `settle()` every
/// sleep the probe means to take has parked and after `advance(by:)` the woken probe has answered and parked its next
/// sleep. Each test reads the delay a sleep parked with (`pending(on:)`) and advances by it, so a wrong delay fails an
/// assertion instead of leaving a wait open; doubles that hold a probe wait on latches, which are tracked waits too.
@MainActor
struct ResetProbeTests {
    /// The account the scripted completion would create.
    private static let account = try! AccountKey("0123456789abcdef0123456789abcdef")
    /// A server that takes passwords.
    nonisolated private static let passwordServer = AuthFixtures.legacyProfile([LoginFlow(type: .password)])
    /// A server that offers single sign-on only.
    nonisolated private static let ssoServer = AuthFixtures.legacyProfile([LoginFlow(type: .sso)])

    /// A sheet over a backend whose discovery finds `profile`, whose probe answers through `probe` and whose password
    /// sign-in answers through `password`, timed on `time`.
    private static func sheet(
        profile: HomeserverProfile, time: ManualTimeSource,
        password: @escaping @Sendable () async throws(SignInFailure) -> SignedInSession = { throw .wrongCredentials },
        probe: @escaping @Sendable (OfflineBehavior) async -> ResetProbeAnswer
    ) -> ProbeHarness {
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in .ready(profile) }
        script.resetProbe = probe
        script.password = password
        let backend = ScriptedSignInBackend(script)
        let model = SignInModel(backend: backend, accounts: ScriptedAccountCompletion(.success(account)), deviceName: nil, time: time.timeSource)
        return ProbeHarness(model: model, backend: backend)
    }

    /// The methods page of the password server with the reset as `answer` left it.
    nonisolated private static func page(_ answer: ResetProbeAnswer, gaveUp: Bool = false) -> SignInOptions {
        SignInOptions(passwordServer).applying(answer, gaveUp: gaveUp)
    }

    /// How far each sleep parked on `time`'s continuous clock lies ahead, shortest first.
    private static func pending(on time: ManualTimeSource) -> [Duration] {
        let now = time.continuous.now.offset
        return time.continuous.sleepers.map { $0.deadline - now }.sorted()
    }

    /// How many reset probes `backend` received that fail at once offline.
    private static func immediateProbes(_ backend: ScriptedSignInBackend) -> Int {
        backend.calls.filter { $0 == .resetProbe(.failImmediately) }.count
    }

    /// Only a probe still waiting for a definitive answer leaves the link checking, the waiting state the page's single
    /// "Checking with example.org…" line reads; an offer, a refusal, a give-up and a page with no password method do not.
    @Test func onlyAProbeWithoutADefinitiveAnswerLeavesTheLinkChecking() {
        // Arrange
        let answers: [ResetProbeAnswer] = [.temporary(.unavailable), .temporary(.offline), .offered(.email), .notOffered]

        // Act
        let pages = answers.map { Self.page($0) } + [Self.page(.temporary(.unavailable), gaveUp: true), SignInOptions(Self.ssoServer)]

        // Assert
        #expect(SignInOptions(Self.passwordServer).passwordReset.isChecking)
        #expect(pages.map(\.passwordReset.isChecking) == [true, true, false, false, false, false])
    }

    /// Step 1 waits for the probe, so the methods page is drawn once and complete; a definitive answer is kept for
    /// the server, so going back and continuing with it again sends no second probe; a page without the password
    /// method is never probed and has no reset.
    @Test func probeIsAwaitedOnceAndKeptForTheServer() async throws {
        // Arrange
        let time = ManualTimeSource()
        let answer = EventLatch()
        let arrived = EventLatch()
        let harness = Self.sheet(profile: Self.passwordServer, time: time) { _ in
            arrived.open()
            _ = await answer.wait()
            return .offered(.phone)
        }
        let ssoOnly = Self.sheet(profile: Self.ssoServer, time: time) { _ in .offered(.email) }
        let model = harness.model

        // Act
        model.submitServer("example.org")
        _ = await arrived.wait()
        let waiting = model.state
        answer.open()
        let first = await awaitState(of: model) { if case .choosing = $0 { true } else { false } }
        model.chooseAnotherServer()
        model.submitServer("example.org")
        let second = await awaitState(of: model) { if case .choosing = $0 { true } else { false } }
        ssoOnly.model.submitServer("example.org")
        let withoutPassword = await awaitState(of: ssoOnly.model) { if case .choosing = $0 { true } else { false } }

        // Assert
        #expect(waiting == .discovering)
        #expect(first == .choosing(Self.page(.offered(.phone)), nil))
        #expect(second == first)
        #expect(Self.immediateProbes(harness.backend) == 1)
        #expect(model.makePasswordReset()?.media == .phone)
        #expect(withoutPassword == .choosing(SignInOptions(Self.ssoServer), nil))
        #expect(SignInOptions(Self.ssoServer).passwordReset == .notOffered)
        #expect(ssoOnly.backend.calls.count == 1)
        #expect(ssoOnly.model.makePasswordReset() == nil)
    }

    /// A probe without an answer 5 s after it was sent is a timeout: step 2 is drawn with the link disabled
    /// (`.checking`, "Checking with example.org…"), no reset can be started, and the probe is sent again 5 s later.
    @Test func unansweredProbeCountsAsATimeoutAfterFiveSeconds() async throws {
        // Arrange
        let time = ManualTimeSource()
        let never = EventLatch()
        let harness = Self.sheet(profile: Self.passwordServer, time: time) { _ in
            _ = await never.wait()
            return .offered(.email)
        }
        let model = harness.model
        model.submitServer("example.org")
        await harness.backend.untilCalls(2)
        await time.settle()
        let limit = Self.pending(on: time)

        // Act
        await time.advance(by: (limit.first ?? .zero) - .milliseconds(1))
        let beforeTheLimit = model.state
        await time.advance(by: .milliseconds(1))
        let timedOut = model.state
        let retry = Self.pending(on: time)
        await time.advance(by: retry.first ?? .zero)

        // Assert
        #expect(limit == [.seconds(5)])
        #expect(retry == [.seconds(5)])
        #expect(beforeTheLimit == .discovering)
        #expect(timedOut == .choosing(Self.page(.temporary(.unavailable)), nil))
        #expect(Self.page(.temporary(.unavailable)).passwordReset == .checking)
        #expect(model.makePasswordReset() == nil)
        #expect(Self.immediateProbes(harness.backend) == 2)
    }

    /// Temporary answers are retried after 5, 15 and 45 s; when the third retry is temporary too the link stays
    /// disabled with "didn't answer" and nothing more is sent, and the next look-up of the server probes again.
    @Test func temporaryAnswersAreRetriedAfter5And15And45SecondsThenTheLinkGivesUp() async throws {
        // Arrange
        let time = ManualTimeSource()
        let harness = Self.sheet(profile: Self.passwordServer, time: time) { _ in .temporary(.unavailable) }
        let model = harness.model
        model.submitServer("example.org")
        _ = await awaitState(of: model) { if case .choosing = $0 { true } else { false } }
        await time.settle()

        // Act
        var delays: [[Duration]] = []
        for _ in 0..<3 {
            let pending = Self.pending(on: time)
            delays.append(pending)
            await time.advance(by: pending.first ?? .zero)
        }
        let gaveUp = model.state
        let runningAfterGivingUp = model.runningTasks
        let pendingAfterGivingUp = Self.pending(on: time)
        model.chooseAnotherServer()
        model.submitServer("example.org")
        await harness.backend.untilCalls(7)

        // Assert
        #expect(delays == [[.seconds(5)], [.seconds(15)], [.seconds(45)]])
        #expect(gaveUp == .choosing(Self.page(.temporary(.unavailable), gaveUp: true), nil))
        #expect(Self.page(.temporary(.unavailable), gaveUp: true).passwordReset == .didNotAnswer)
        #expect(runningAfterGivingUp == 0)
        #expect(pendingAfterGivingUp.isEmpty)
        #expect(Self.immediateProbes(harness.backend) == 5)
    }

    /// A rate-limited probe is sent again after the server's own delay, not the fixed schedule; an offline one is sent
    /// again at once, waiting for the network; and its answer enables the link on the page the user is on, even while
    /// a sign-in attempt runs from it.
    @Test func rateLimitedProbeWaitsTheServersDelayAndOfflineWaitsForTheNetwork() async throws {
        // Arrange
        let time = ManualTimeSource()
        let refusal = EventLatch()
        let answers = ProbeScript([.temporary(.rateLimited(retryAfter: .seconds(30))), .temporary(.offline), .offered(.email)])
        let harness = Self.sheet(
            profile: Self.passwordServer, time: time,
            password: { () async throws(SignInFailure) -> SignedInSession in
                _ = await refusal.wait()
                throw .wrongCredentials
            },
            probe: { _ in answers.next() })
        let model = harness.model
        model.submitServer("example.org")
        _ = await awaitState(of: model) { if case .choosing = $0 { true } else { false } }
        await time.settle()
        let scheduled = Self.pending(on: time)
        model.signIn(user: "ada", password: "pw")
        await harness.backend.untilCalls(3)

        // Act
        await time.advance(by: (scheduled.first ?? .zero) - .seconds(1))
        let remaining = Self.pending(on: time)
        await time.advance(by: .seconds(1))
        let enabledWhileWorking = model.state
        refusal.open()
        let refused = await awaitState(of: model) { if case .choosing(_, .some) = $0 { true } else { false } }

        // Assert
        #expect(scheduled == [.seconds(30)])
        #expect(remaining == [.seconds(1)])
        #expect(
            harness.backend.calls.dropFirst() == [
                .resetProbe(.failImmediately), .password(.user("ada")), .resetProbe(.failImmediately), .resetProbe(.waitForPath),
            ])
        #expect(enabledWhileWorking == .working(Self.page(.offered(.email)), .password))
        #expect(refused == .choosing(Self.page(.offered(.email)), .wrongCredentials))
        #expect(model.makePasswordReset()?.media == .email)
    }
}

/// A sign-in sheet and its scripted backend.
@MainActor
private struct ProbeHarness {
    /// The sheet.
    let model: SignInModel
    /// The backend.
    let backend: ScriptedSignInBackend
}

/// Probe answers given out in order, the last one repeated.
private final class ProbeScript: Sendable {
    /// The answers still to give.
    private let answers: Mutex<[ResetProbeAnswer]>

    /// A script of `answers`.
    init(_ answers: [ResetProbeAnswer]) {
        self.answers = Mutex(answers)
    }

    /// The next answer.
    func next() -> ResetProbeAnswer {
        answers.withLock { answers in
            answers.count > 1 ? answers.removeFirst() : answers.first ?? .notOffered
        }
    }
}
