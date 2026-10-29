import FabricAPI
import FabricCore
import Synchronization
import Testing

@testable import FabricAccount
@testable import FabricUI

/// The reset probe of the sign-in sheet's methods page (DESIGN 3.22's probe rule, decision 15): sent once the server
/// is discovered and only for a page with the password method, waited for in step 1, bounded to 5 s, retried after a
/// temporary answer on its schedule while the link waits disabled, and kept for the server once definitive. The clock
/// is the test's, so every deadline passes exactly when the test advances it: each test waits for the sleeps it expects
/// to park or drop (`sleepers(_:)`) and for the calls it expects (`untilCalls(_:)`), reads the delay each sleep parked
/// with (`pendingDelays`), and advances by it, so a wrong delay fails an assertion instead of leaving a wait open. A
/// probe bounded by the 5 s limit answers only once that limit's sleep parked, so every bounded probe parks exactly one
/// sleep before its retry's delay and `parks(_:)` names the sleep a test reads.
@MainActor
struct ResetProbeTests {
    /// The account the scripted completion would create.
    private static let account = try! AccountKey("0123456789abcdef0123456789abcdef")
    /// A server that takes passwords.
    nonisolated private static let passwordServer = AuthFixtures.legacyProfile([LoginFlow(type: .password)])
    /// A server that offers single sign-on only.
    nonisolated private static let ssoServer = AuthFixtures.legacyProfile([LoginFlow(type: .sso)])

    /// A sheet over a backend whose discovery finds `profile`, whose probe answers through `probe` and whose password
    /// sign-in answers through `password`, timed on `clock`.
    private static func sheet(
        profile: HomeserverProfile, clock: ManualTestClock,
        password: @escaping @Sendable () async throws(SignInFailure) -> SignedInSession = { throw .wrongCredentials },
        probe: @escaping @Sendable (OfflineBehavior) async -> ResetProbeAnswer
    ) -> ProbeHarness {
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in .ready(profile) }
        script.resetProbe = probe
        script.password = password
        let backend = ScriptedSignInBackend(script)
        let model = SignInModel(backend: backend, accounts: ScriptedAccountCompletion(.success(account)), deviceName: nil, clock: clock)
        return ProbeHarness(model: model, backend: backend)
    }

    /// The methods page of the password server with the reset as `answer` left it.
    nonisolated private static func page(_ answer: ResetProbeAnswer, gaveUp: Bool = false) -> SignInOptions {
        SignInOptions(passwordServer).applying(answer, gaveUp: gaveUp)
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
        let clock = ManualTestClock()
        let answer = Gate()
        let arrived = Gate()
        let harness = Self.sheet(profile: Self.passwordServer, clock: clock) { _ in
            await arrived.open()
            await answer.wait()
            return .offered(.phone)
        }
        let ssoOnly = Self.sheet(profile: Self.ssoServer, clock: clock) { _ in .offered(.email) }
        let model = harness.model

        // Act
        model.submitServer("example.org")
        await arrived.wait()
        let waiting = model.state
        await answer.open()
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
        let clock = ManualTestClock()
        let never = ManualTestClock()
        let harness = Self.sheet(profile: Self.passwordServer, clock: clock) { _ in
            try? await never.sleep(for: .seconds(1))
            return .offered(.email)
        }
        let model = harness.model
        model.submitServer("example.org")
        await never.sleepers(1)
        await clock.sleepers(1)
        let limit = clock.pendingDelays

        // Act
        clock.advance(by: (limit.first ?? .zero) - .milliseconds(1))
        let beforeTheLimit = model.state
        clock.advance(by: .milliseconds(1))
        let timedOut = await awaitState(of: model) { if case .choosing = $0 { true } else { false } }
        await never.sleepers(0)
        await clock.sleepers(1)
        let retry = clock.pendingDelays
        clock.advance(by: retry.first ?? .zero)
        await harness.backend.untilCalls(3)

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
        let clock = ManualTestClock()
        let harness = Self.sheet(profile: Self.passwordServer, clock: clock) { _ in
            await clock.sleepers(1)
            return .temporary(.unavailable)
        }
        let model = harness.model
        model.submitServer("example.org")
        _ = await awaitState(of: model) { if case .choosing = $0 { true } else { false } }

        // Act
        var delays: [[Duration]] = []
        for sent in 0..<3 {
            await clock.parks(2 * sent + 2)
            let pending = clock.pendingDelays
            delays.append(pending)
            clock.advance(by: pending.first ?? .zero)
            await harness.backend.untilCalls(sent + 3)
        }
        let gaveUp = await awaitState(of: model) { if case .choosing(let options, _) = $0 { !options.passwordReset.isChecking } else { false } }
        let runningAfterGivingUp = model.runningTasks
        let pendingAfterGivingUp = clock.pendingDelays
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
        let clock = ManualTestClock()
        let refusal = Gate()
        let answers = ProbeScript([.temporary(.rateLimited(retryAfter: .seconds(30))), .temporary(.offline), .offered(.email)])
        let harness = Self.sheet(
            profile: Self.passwordServer, clock: clock,
            password: { () async throws(SignInFailure) -> SignedInSession in
                await refusal.wait()
                throw .wrongCredentials
            },
            probe: { whenOffline in
                if whenOffline == .failImmediately {
                    await clock.sleepers(1)
                }
                return answers.next()
            })
        let model = harness.model
        model.submitServer("example.org")
        _ = await awaitState(of: model) { if case .choosing = $0 { true } else { false } }
        await clock.parks(2)
        let scheduled = clock.pendingDelays
        model.signIn(user: "ada", password: "pw")
        await harness.backend.untilCalls(3)

        // Act
        clock.advance(by: (scheduled.first ?? .zero) - .seconds(1))
        let remaining = clock.pendingDelays
        clock.advance(by: .seconds(1))
        let enabledWhileWorking = await awaitState(of: model) { $0 == .working(Self.page(.offered(.email)), .password) }
        await refusal.open()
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
