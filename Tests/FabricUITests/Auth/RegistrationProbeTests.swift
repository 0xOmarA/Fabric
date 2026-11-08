import FabricAPI
import FabricCore
import FabricTestTime
import Synchronization
import Testing

@testable import FabricAccount
@testable import FabricUI

/// The registration probe of the sign-in sheet's methods page (DESIGN 3.22.5, route 3 of Create Account…): sent only
/// where the legacy form is the page's way to create an account, beside the reset probe and under the same probe rule
/// (waited for in step 1, bounded to 5 s, retried after 5, 15 and 45 s or the server's delay, given up after three,
/// kept for the server once definitive), and the one "Checking with example.org…" line when both probes wait. Time is
/// the test's `ManualTimeSource`, whose sleepers each test reads and advances past, as `ResetProbeTests` does.
@MainActor
struct RegistrationProbeTests {
    /// The account the scripted completion would create.
    private static let account = try! AccountKey("0123456789abcdef0123456789abcdef")
    /// A legacy server that takes passwords: its way to create an account is the legacy form.
    nonisolated private static let passwordServer = AuthFixtures.legacyProfile([LoginFlow(type: .password)])
    /// The flows an open registration lists.
    nonisolated private static let openFlows = RegistrationOffer(flows: [UIAFlow(stages: [.registrationToken]), UIAFlow(stages: [.dummy])])

    /// A sheet over a backend whose discovery finds `profile` and whose probes answer through `reset` and
    /// `registration`, timed on `time`.
    private static func sheet(
        profile: HomeserverProfile, time: ManualTimeSource,
        reset: @escaping @Sendable (OfflineBehavior) async -> ResetProbeAnswer = { _ in .notOffered },
        registration: @escaping @Sendable (OfflineBehavior) async -> RegistrationProbeAnswer
    ) -> RegistrationProbeHarness {
        var script = ScriptedSignInBackend.Script()
        script.discovery = { _ in .ready(profile) }
        script.resetProbe = reset
        script.registrationProbe = registration
        let backend = ScriptedSignInBackend(script)
        let model = SignInModel(backend: backend, accounts: ScriptedAccountCompletion(.success(account)), deviceName: nil, time: time.timeSource)
        return RegistrationProbeHarness(model: model, backend: backend)
    }

    /// The methods page of the password server with no reset and the registration as `answer` left it.
    nonisolated private static func page(_ answer: RegistrationProbeAnswer, gaveUp: Bool = false) -> SignInOptions {
        SignInOptions(passwordServer).applying(.notOffered, gaveUp: false).applying(registration: answer, gaveUp: gaveUp)
    }

    /// How far each sleep parked on `time`'s continuous clock lies ahead, shortest first.
    private static func pending(on time: ManualTimeSource) -> [Duration] {
        let now = time.continuous.now.offset
        return time.continuous.sleepers.map { $0.deadline - now }.sorted()
    }

    /// The methods shown in `state`, if any.
    private static func options(of state: SignInState) -> SignInOptions? {
        if case .choosing(let options, _) = state {
            return options
        }
        return nil
    }

    /// The probe goes only to a page whose way to create an account is the legacy form: a legacy password server and a
    /// server with OAuth but no `create` beside a password flow are probed; an OAuth server with `create`, a server whose
    /// `m.login.sso` prefers OAuth (EI S14), and a server with single sign-on only are not, and offer no legacy
    /// Create Account….
    @Test func onlyAPageWhoseRouteIsTheLegacyFormSendsTheRegistrationProbe() async throws {
        // Arrange
        let password = [LoginFlow(type: .password)]
        let profiles: [HomeserverProfile] = [
            Self.passwordServer,
            try AuthFixtures.oauthProfile(createsAccounts: false, deviceGrant: false, legacy: password),
            try AuthFixtures.oauthProfile(createsAccounts: true, deviceGrant: false, legacy: password),
            AuthFixtures.legacyProfile([LoginFlow(type: .password), AuthFixtures.ssoPreferringOAuth]),
            AuthFixtures.legacyProfile([LoginFlow(type: .sso)]),
        ]
        let time = ManualTimeSource()
        let harnesses = profiles.map { Self.sheet(profile: $0, time: time) { _ in .offered(Self.openFlows) } }

        // Act
        for harness in harnesses {
            harness.model.submitServer("example.org")
            await harness.model.settled()
        }

        // Assert
        let probes = harnesses.map(\.backend.registrationProbes.count)
        let registrations = harnesses.map { Self.options(of: $0.model.state)?.registration }
        let legacyControls = harnesses.map { Self.options(of: $0.model.state)?.controls.contains(.legacyRegistration) }
        #expect(probes == [1, 1, 0, 0, 0])
        #expect(harnesses.first?.backend.registrationProbes == [.failImmediately])
        #expect(registrations == [.offered(Self.openFlows), .offered(Self.openFlows), .notOffered, .notOffered, .notOffered])
        #expect(legacyControls == [true, true, false, false, false])
    }

    /// A 401 with flows offers Create Account… with those flows and hands over to the form; a definitive refusal
    /// removes it and the form is never handed over.
    @Test func openRegistrationOffersCreateAccountAndAClosedOneRemovesIt() async throws {
        // Arrange
        let time = ManualTimeSource()
        let open = Self.sheet(profile: Self.passwordServer, time: time) { _ in .offered(Self.openFlows) }
        let closed = Self.sheet(profile: Self.passwordServer, time: time) { _ in .notOffered }
        open.model.submitServer("example.org")
        closed.model.submitServer("example.org")
        await open.model.settled()
        await closed.model.settled()
        let closedMethods = closed.model.state

        // Act
        open.model.requestRegistration()
        closed.model.requestRegistration()

        // Assert
        #expect(open.model.state == .registrationRequested(Self.page(.offered(Self.openFlows))))
        #expect(Self.page(.offered(Self.openFlows)).registration.offer == Self.openFlows)
        #expect(closedMethods == .choosing(Self.page(.notOffered), nil))
        #expect(closed.model.state == closedMethods)
        #expect(Self.page(.notOffered).controls == [.passwordFields])
        #expect(Self.page(.offered(Self.openFlows)).controls == [.passwordFields, .legacyRegistration])
    }

    /// Step 1 keeps "Looking up…" until both probes answered, so the page is drawn once and complete: with the reset
    /// probe answered and the registration probe still out, the sheet is still discovering.
    @Test func stepOneWaitsForTheRegistrationProbeBesideTheResetProbe() async throws {
        // Arrange
        let time = ManualTimeSource()
        let answer = EventLatch()
        let arrived = EventLatch()
        let harness = Self.sheet(profile: Self.passwordServer, time: time) { _ in
            arrived.open()
            _ = await answer.wait()
            return .offered(Self.openFlows)
        }
        let model = harness.model

        // Act
        model.submitServer("example.org")
        _ = await arrived.wait()
        await model.awaitArrival({ await harness.backend.untilCalls(2) }, "the reset probe")
        await time.settle()
        let waiting = model.state
        answer.open()
        await model.settled()

        // Assert
        #expect(waiting == .discovering)
        #expect(harness.backend.calls == [.discover(.serverName(try ServerName("example.org"))), .resetProbe(.failImmediately)])
        #expect(model.state == .choosing(Self.page(.offered(Self.openFlows)), nil))
    }

    /// A definitive answer is kept for the server: going back and continuing with the same server sends no second
    /// registration probe and shows the same page.
    @Test func definitiveRegistrationAnswerIsKeptSoBackAndContinueSendsNoSecondProbe() async throws {
        // Arrange
        let time = ManualTimeSource()
        let harness = Self.sheet(profile: Self.passwordServer, time: time) { _ in .offered(Self.openFlows) }
        let model = harness.model
        model.submitServer("example.org")
        await model.settled()
        let first = model.state

        // Act
        model.chooseAnotherServer()
        model.submitServer("example.org")
        await model.settled()

        // Assert
        #expect(first == .choosing(Self.page(.offered(Self.openFlows)), nil))
        #expect(model.state == first)
        #expect(harness.backend.registrationProbes.count == 1)
    }

    /// A probe without an answer 5 s after it was sent is a timeout: the page is drawn with Create Account… disabled
    /// (`.checking`), the form cannot be handed over, and temporary answers are retried after 5, 15 and 45 s; when the
    /// third retry is temporary too the link gives up (`.didNotAnswer`) and nothing more is sent.
    @Test func unansweredRegistrationProbeWaitsThenRetriesAfter5And15And45SecondsAndGivesUp() async throws {
        // Arrange
        let time = ManualTimeSource()
        let never = EventLatch()
        let answers = Mutex(0)
        let harness = Self.sheet(profile: Self.passwordServer, time: time) { _ in
            let number = answers.withLock { count in
                count += 1
                return count
            }
            guard number > 1 else {
                _ = await never.wait()
                return .offered(Self.openFlows)
            }
            return .temporary(.unavailable)
        }
        let model = harness.model
        model.submitServer("example.org")
        await model.awaitArrival({ await harness.backend.untilCalls(2) }, "the reset probe beside it")
        await time.settle()
        let limit = Self.pending(on: time)

        // Act
        await time.advance(by: limit.first ?? .zero)
        let timedOut = model.state
        model.requestRegistration()
        let afterRequest = model.state
        var delays: [[Duration]] = []
        for _ in 0..<3 {
            let pending = Self.pending(on: time)
            delays.append(pending)
            await time.advance(by: pending.first ?? .zero)
        }
        let gaveUp = model.state
        let pendingAfterGivingUp = Self.pending(on: time)

        // Assert
        #expect(limit == [.seconds(5)])
        #expect(timedOut == .choosing(Self.page(.temporary(.unavailable)), nil))
        #expect(afterRequest == timedOut)
        #expect(Self.page(.temporary(.unavailable)).registration == .checking)
        #expect(Self.page(.temporary(.unavailable)).controls == [.passwordFields, .legacyRegistration])
        #expect(delays == [[.seconds(5)], [.seconds(15)], [.seconds(45)]])
        #expect(gaveUp == .choosing(Self.page(.temporary(.unavailable), gaveUp: true), nil))
        #expect(Self.page(.temporary(.unavailable), gaveUp: true).registration == .didNotAnswer)
        #expect(pendingAfterGivingUp.isEmpty)
        #expect(harness.backend.registrationProbes.count == 4)
        never.open()
    }

    /// A rate-limited registration probe is sent again after the server's own delay, and its definitive answer then
    /// enables Create Account….
    @Test func rateLimitedRegistrationProbeWaitsTheServersDelay() async throws {
        // Arrange
        let time = ManualTimeSource()
        let answers = Mutex<[RegistrationProbeAnswer]>([.temporary(.rateLimited(retryAfter: .seconds(30))), .offered(Self.openFlows)])
        let harness = Self.sheet(profile: Self.passwordServer, time: time) { _ in
            answers.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] }
        }
        let model = harness.model
        model.submitServer("example.org")
        await model.settled()
        await time.settle()
        let scheduled = Self.pending(on: time)

        // Act
        await time.advance(by: (scheduled.first ?? .zero) - .seconds(1))
        let before = model.state
        await time.advance(by: .seconds(1))

        // Assert
        #expect(scheduled == [.seconds(30)])
        #expect(before == .choosing(Self.page(.temporary(.rateLimited(retryAfter: .seconds(30)))), nil))
        #expect(model.state == .choosing(Self.page(.offered(Self.openFlows)), nil))
        #expect(harness.backend.registrationProbes.count == 2)
    }

    /// When both probes wait, checking or given up, the page has one line, under Create Account…: "Checking with
    /// example.org…" while either still checks, the weather line once both gave up; otherwise the waiting or given-up
    /// probe has its own line under its own link, and an answered probe has none.
    @Test func bothProbesWaitingShareOneCheckingLineUnderCreateAccount() {
        // Arrange
        let base = SignInOptions(Self.passwordServer)
        let temporaryReset = ResetProbeAnswer.temporary(.unavailable)
        let temporaryRegistration = RegistrationProbeAnswer.temporary(.unavailable)

        // Act
        let bothWaiting = base.applying(temporaryReset, gaveUp: false).applying(registration: temporaryRegistration, gaveUp: false)
        let resetWaiting = base.applying(temporaryReset, gaveUp: false).applying(registration: .offered(Self.openFlows), gaveUp: false)
        let registrationWaiting = base.applying(.offered(.email), gaveUp: false).applying(registration: temporaryRegistration, gaveUp: false)
        let resetGaveUp = base.applying(temporaryReset, gaveUp: true).applying(registration: temporaryRegistration, gaveUp: false)
        let bothGaveUp = base.applying(temporaryReset, gaveUp: true).applying(registration: temporaryRegistration, gaveUp: true)
        let onlyResetGaveUp = base.applying(temporaryReset, gaveUp: true).applying(registration: .notOffered, gaveUp: false)
        let bothAnswered = base.applying(.notOffered, gaveUp: false).applying(registration: .notOffered, gaveUp: false)

        // Assert
        #expect(base.probeLines == ProbeLines(underForgotPassword: nil, underCreateAccount: .checking))
        #expect(bothWaiting.probeLines == ProbeLines(underForgotPassword: nil, underCreateAccount: .checking))
        #expect(resetWaiting.probeLines == ProbeLines(underForgotPassword: .checking, underCreateAccount: nil))
        #expect(registrationWaiting.probeLines == ProbeLines(underForgotPassword: nil, underCreateAccount: .checking))
        #expect(resetGaveUp.probeLines == ProbeLines(underForgotPassword: nil, underCreateAccount: .checking))
        #expect(bothGaveUp.probeLines == ProbeLines(underForgotPassword: nil, underCreateAccount: .didNotAnswer))
        #expect(onlyResetGaveUp.probeLines == ProbeLines(underForgotPassword: .didNotAnswer, underCreateAccount: nil))
        #expect(bothAnswered.probeLines == ProbeLines(underForgotPassword: nil, underCreateAccount: nil))
    }
}

/// A sign-in sheet and its scripted backend.
@MainActor
private struct RegistrationProbeHarness {
    /// The sheet.
    let model: SignInModel
    /// The backend.
    let backend: ScriptedSignInBackend
}
