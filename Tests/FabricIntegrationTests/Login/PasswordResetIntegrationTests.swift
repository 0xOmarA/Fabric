import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricTestHarness
import FabricUI
import Foundation
import Observation
import Synchronization
import Testing

/// "Forgot Password?" through the production sign-in composition (EI 1.34, ES 1.4.3; `password_management.yaml`,
/// `request_token_response.yaml`): the sign-in sheet's `SignInModel` over the real `SignInFlows`, coordinator and
/// URLSession transport. tuwunel sends no mail or text and does not serve the unauthenticated password change, so the
/// fault proxy plays that part of the server for alice (`ThreepidResetEmulation`): the token request, the
/// `submit_url`, and the identity stage, after which it changes the password on tuwunel. The old password then really
/// fails and the new one really signs in. The last test runs against plain tuwunel.
@Suite(.reservedServerSlots(1), .timeLimit(.minutes(3)))
struct PasswordResetIntegrationTests {
    /// The address the emulation knows alice by.
    private static let address = "alice@example.org"
    /// The number the emulation knows alice by.
    private static let number = "07700900000"

    /// The reset by email, from the methods screen of the server the user typed: the page's reset probe (a
    /// `new_password` alone) finds the email stage, the link counts as followed, the reset changes the password
    /// without an access token and without signing in, then the old password is wrong and the new one signs alice in.
    @Test func passwordResetByEmailChangesThePasswordWithoutSigningIn() async throws {
        try await LoginEnvironment.with(variant: InstanceVariant(suite: "a17-reset-email")) { env in
            // Arrange
            try await env.proxy.emulateThreepidReset(
                ThreepidResetEmulation(medium: .email, address: Self.address, account: env.alice, link: .followed))
            let sheet = await ResetSheet.open(on: env)
            let localpart = Self.localpart(of: env.alice)

            // Act
            let finished = await sheet.resetByEmail(Self.address, newPassword: "reset-by-email")
            let afterReset = try await env.proxy.log()
            let old = await Self.signInFailure(env, user: localpart, password: env.alice.password)
            let renewed = try await env.flows.signIn(user: .user(localpart), password: Passphrase("reset-by-email"), on: env.homeserver)

            // Assert
            let changes = afterReset.filter { $0.method == "POST" && $0.path == "/_matrix/client/v3/account/password" }
            let observed = try await env.proxy.threepidObservations()
            #expect(finished == .changed)
            #expect(await sheet.resetMedia == .email)
            #expect(changes.count == 3)
            #expect(changes.allSatisfy { $0.accessToken == nil })
            #expect(observed.withoutAuth == [["new_password"], ["logout_devices", "new_password"]])
            #expect(observed.changes == [200])
            #expect(!afterReset.contains { $0.path == "/_matrix/client/v3/login" && $0.method == "POST" })
            #expect(await sheet.completedSessions == 0)
            #expect(old == .wrongCredentials)
            #expect(renewed.userId == env.alice.userID)
        }
    }

    /// The reset by phone: the token answer names a `submit_url` on the homeserver's own address, the sheet asks for
    /// the code, a wrong code is reported, the right one is submitted exactly as typed with no access token, and the
    /// reset then changes the password.
    @Test func passwordResetByPhoneSubmitsTheCodeThenResets() async throws {
        try await LoginEnvironment.with(variant: InstanceVariant(suite: "a17-reset-phone")) { env in
            // Arrange
            try await env.proxy.emulateThreepidReset(
                ThreepidResetEmulation(medium: .msisdn, address: Self.number, account: env.alice, link: .pending, code: "24 68 10"))
            let sheet = await ResetSheet.open(on: env)
            let localpart = Self.localpart(of: env.alice)

            // Act
            let steps = await sheet.resetByPhone(Self.number, codes: ["24 68 11", "24 68 10"], newPassword: "reset-by-phone")
            let renewed = try await env.flows.signIn(user: .user(localpart), password: Passphrase("reset-by-phone"), on: env.homeserver)

            // Assert
            let observed = try await env.proxy.threepidObservations()
            let submissions = try await env.proxy.log().filter { $0.path == "/_fabric/threepid/submit_token" }
            #expect(await sheet.resetMedia == .phone)
            #expect(steps == [.wrongCode, .validated, .changed])
            #expect(observed.submissions.map(\.token) == ["24 68 11", "24 68 10"])
            #expect(observed.submissions.allSatisfy { !$0.authorized && $0.keys == ["client_secret", "sid", "token"] })
            #expect(submissions.count == 2)
            #expect(submissions.allSatisfy { $0.accessToken == nil })
            #expect(observed.changes == [200])
            #expect(renewed.userId == env.alice.userID)
        }
    }

    /// A reset tried before the link was followed asks to follow it and keeps the session: nothing changes on the
    /// server, and once the link is followed the next attempt changes the password with the same validation, no
    /// second mail.
    @Test func passwordResetBeforeTheLinkIsFollowedAsksToOpenItAndKeepsTheSession() async throws {
        try await LoginEnvironment.with(variant: InstanceVariant(suite: "a17-reset-pending")) { env in
            // Arrange
            try await env.proxy.emulateThreepidReset(
                ThreepidResetEmulation(medium: .email, address: Self.address, account: env.alice, link: .pending))
            let sheet = await ResetSheet.open(on: env)

            // Act
            let early = await sheet.resetBeforeTheLink(Self.address, newPassword: "reset-after-link")
            let changesBefore = try await env.proxy.threepidObservations().changes
            try await env.proxy.followThreepidLink()
            let later = await sheet.retry(newPassword: "reset-after-link")

            // Assert
            let observed = try await env.proxy.threepidObservations()
            let requests = try await env.proxy.log().filter { $0.path == "/_matrix/client/v3/account/password/email/requestToken" }
            #expect(early == .followTheLinkFirst)
            #expect(changesBefore.isEmpty)
            #expect(later == .changed)
            #expect(observed.sessions == 1)
            #expect(requests.count == 1)
            #expect(observed.changes == [200])
        }
    }

    /// Against plain tuwunel, the reset's unauthenticated `POST /account/password` with the email identity stage of
    /// an unknown validation reaches the server without a token, and tuwunel, which serves the password change only
    /// to a signed-in user, answers it with its typed refusal: the reset reports that the server does not offer it.
    @Test func unauthenticatedChangePasswordReachesTheServerWithTheIdentityStage() async throws {
        try await LoginEnvironment.with(variant: InstanceVariant(suite: "a17-reset-tuwunel")) { env in
            // Arrange
            let session = PasswordResetSession(
                contact: .email(Self.address), validation: ThreePidValidation(sid: "no-such-session", clientSecret: "secret123", submitURL: nil),
                hosts: ValidationHosts(homeserver: env.homeserver, identityServer: nil, issuer: nil),
                interactiveSession: try UIASessionID("no-such-uia"))
            try await env.proxy.addRule(.exactPath("/_matrix/client/v3/account/password", method: .post), .record)
            let mark = try await env.proxy.logMark()

            // Act
            let outcome = try await env.flows.resetPassword(session, to: Passphrase("never-set"), otherSessions: .signOut)
            let changes = try await env.proxy.finishedLog(since: mark) { $0.path == "/_matrix/client/v3/account/password" }
            let answers = try await env.proxy.recordedResponses()

            // Assert
            let answer = try JSONDocument.parse(Array(try #require(answers.first).body.utf8)).root
            #expect(outcome == .notOffered)
            #expect(changes.count == 1)
            #expect(changes.allSatisfy { $0.accessToken == nil && $0.method == "POST" })
            #expect(answers.map(\.status) == [403])
            #expect(try answer.decode(String.self, at: "errcode") == "M_FORBIDDEN")
        }
    }

    /// Against plain tuwunel, the methods page's reset probe reaches the server without a token, and tuwunel, which
    /// serves the password change only to a signed-in user, answers it with a 401 `M_MISSING_TOKEN` without flows:
    /// the page draws no "Forgot Password?" and no reset can be started.
    @Test func resetProbeOnTuwunelDrawsNoForgotPasswordLink() async throws {
        try await LoginEnvironment.with(variant: InstanceVariant(suite: "a17-probe-tuwunel")) { env in
            // Arrange
            try await env.proxy.addRule(.exactPath("/_matrix/client/v3/account/password", method: .post), .record)
            let mark = try await env.proxy.logMark()

            // Act
            let sheet = await ResetSheet.open(on: env)
            let probes = try await env.proxy.finishedLog(since: mark) { $0.path == "/_matrix/client/v3/account/password" }
            let answers = try await env.proxy.recordedResponses()

            // Assert
            let answer = try JSONDocument.parse(Array(try #require(answers.first).body.utf8)).root
            #expect(await sheet.passwordReset == .notOffered)
            #expect(await sheet.resetMedia == nil)
            #expect(probes.count == 1)
            #expect(probes.allSatisfy { $0.accessToken == nil && $0.method == "POST" })
            #expect(answers.map(\.status) == [401])
            #expect(try answer.decode(String.self, at: "errcode") == "M_MISSING_TOKEN")
            #expect(answer["flows"] == nil)
        }
    }

    /// The localpart of `account`.
    private static func localpart(of account: TestAccount) -> String {
        String(account.userID.rawValue.dropFirst().prefix { $0 != ":" })
    }

    /// The failure of signing in as `user` with `password`, `nil` when it signs in.
    private static func signInFailure(_ env: LoginEnvironment, user: String, password: String) async -> SignInFailure? {
        do throws(SignInFailure) {
            _ = try await env.flows.signIn(user: .user(user), password: Passphrase(password), on: env.homeserver)
            return nil
        } catch {
            return error
        }
    }
}

/// The sign-in sheet as the app composes it (`SignInModel` over the environment's `SignInFlows`), on the methods
/// screen of the server the user typed, with its "Forgot Password?" model.
@MainActor
private final class ResetSheet {
    /// The sign-in sheet.
    let signIn: SignInModel
    /// The account completion, which a reset must never reach.
    let completion: RecordingCompletion
    /// The reset sheet the methods screen offered.
    let reset: PasswordResetModel?

    /// A sheet over `signIn`.
    private init(signIn: SignInModel, completion: RecordingCompletion, reset: PasswordResetModel?) {
        self.signIn = signIn
        self.completion = completion
        self.reset = reset
    }

    /// Types the proxy's address into a new sign-in sheet, waits for the methods and takes the reset it offers.
    static func open(on env: LoginEnvironment) async -> ResetSheet {
        let completion = RecordingCompletion()
        let signIn = SignInModel(backend: env.flows, accounts: completion, deviceName: nil)
        signIn.submitServer(env.homeserver.baseText)
        _ = await settled(signIn) { if case .choosing = $0 { true } else { false } }
        return ResetSheet(signIn: signIn, completion: completion, reset: signIn.makePasswordReset())
    }

    /// What the methods page shows for "Forgot Password?".
    var passwordReset: PasswordResetAvailability? {
        if case .choosing(let options, _) = signIn.state {
            return options.passwordReset
        }
        return nil
    }

    /// The media the reset sheet accepts, `nil` when the page offers no reset.
    var resetMedia: ResetMedia? {
        reset?.media
    }

    /// How many sessions reached account creation.
    var completedSessions: Int {
        completion.count
    }

    /// Asks for a link to `address` and sets `newPassword`; returns where the sheet ended.
    func resetByEmail(_ address: String, newPassword: String) async -> PasswordResetState? {
        guard let reset else {
            return nil
        }
        reset.request(email: address)
        _ = await settled(reset) { if case .choosingPassword = $0 { true } else { false } }
        reset.reset(newPassword: newPassword)
        return await settled(reset) { $0 == .changed || Self.hasNotice($0) }
    }

    /// Asks for a code to `number`, submits `codes` in order and sets `newPassword`; returns what each step gave.
    func resetByPhone(_ number: String, codes: [String], newPassword: String) async -> [ResetStep] {
        guard let reset else {
            return []
        }
        reset.request(phone: number, country: "GB")
        _ = await settled(reset) { if case .enteringCode = $0 { true } else { false } }
        var steps: [ResetStep] = []
        for code in codes {
            reset.submit(code: code)
            let after = await settled(reset) {
                if case .enteringCode(_, .some) = $0 { true } else if case .choosingPassword = $0 { true } else { false }
            }
            switch after {
            case .enteringCode(_, .wrongCode): steps.append(.wrongCode)
            case .choosingPassword: steps.append(.validated)
            default: steps.append(.other)
            }
        }
        reset.reset(newPassword: newPassword)
        let last = await settled(reset) { $0 == .changed || Self.hasNotice($0) }
        steps.append(last == .changed ? .changed : .other)
        return steps
    }

    /// Asks for a link to `address` and tries `newPassword` at once; returns the notice the sheet shows.
    func resetBeforeTheLink(_ address: String, newPassword: String) async -> PasswordResetNotice? {
        guard let reset else {
            return nil
        }
        reset.request(email: address)
        _ = await settled(reset) { if case .choosingPassword = $0 { true } else { false } }
        reset.reset(newPassword: newPassword)
        guard case .choosingPassword(_, let notice) = await settled(reset, where: Self.hasNotice) else {
            return nil
        }
        return notice
    }

    /// Tries `newPassword` again on the new-password screen; returns where the sheet ended.
    func retry(newPassword: String) async -> PasswordResetState? {
        guard let reset else {
            return nil
        }
        reset.reset(newPassword: newPassword)
        return await settled(reset) { $0 == .changed || Self.hasNotice($0) }
    }

    /// Whether `state` waits for the user with a notice.
    private static func hasNotice(_ state: PasswordResetState) -> Bool {
        switch state {
        case .askingContact(.some), .enteringCode(_, .some), .choosingPassword(_, .some): true
        default: false
        }
    }
}

/// What one step of a phone reset gave.
private enum ResetStep: Equatable {
    /// The code was refused as wrong.
    case wrongCode
    /// The code was accepted.
    case validated
    /// The password changed.
    case changed
    /// Anything else.
    case other
}

/// An account completion that only counts what reaches it.
private final class RecordingCompletion: AccountCompleting {
    /// How many sessions arrived.
    private let arrivals = Mutex(0)

    /// How many sessions arrived.
    var count: Int {
        arrivals.withLock { $0 }
    }

    /// Counts the session and refuses to create an account.
    func complete(_ session: SignedInSession) async throws(AccountCreationFailure) -> AccountKey {
        arrivals.withLock { $0 += 1 }
        throw .identifiers
    }
}

/// Waits, through the model's observation and without polling, until `model`'s state satisfies `predicate`, and
/// returns it; ends with the current state when the test's time limit cancels the task.
@MainActor
private func settled<State: Equatable>(_ model: StateModel<State>, where predicate: (State) -> Bool) async -> State {
    while true {
        let current = model.state
        if predicate(current) || Task.isCancelled {
            return current
        }
        let wake = Wake()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                withObservationTracking {
                    _ = model.state
                } onChange: {
                    wake.fire()
                }
                wake.park(continuation)
            }
        } onCancel: {
            wake.fire()
        }
    }
}

/// One wake-up of `settled`, raised by a change or a cancellation in either order relative to the park; it resumes
/// the wait exactly once.
private final class Wake: Sendable {
    /// Nothing yet, a parked wait, or fired.
    private let stage = Mutex<WakeStage>(.idle)

    /// Raises the wake-up.
    func fire() {
        let waiting = stage.withLock { stage -> CheckedContinuation<Void, Never>? in
            defer { stage = .fired }
            if case .parked(let continuation) = stage {
                return continuation
            }
            return nil
        }
        waiting?.resume()
    }

    /// Parks `continuation`, or resumes it at once when the wake-up came first.
    func park(_ continuation: CheckedContinuation<Void, Never>) {
        let fired = stage.withLock { stage -> Bool in
            if case .fired = stage {
                return true
            }
            stage = .parked(continuation)
            return false
        }
        if fired {
            continuation.resume()
        }
    }
}

/// Where a wake-up stands.
private enum WakeStage {
    /// Nothing happened yet.
    case idle
    /// The wait is parked.
    case parked(CheckedContinuation<Void, Never>)
    /// Woken.
    case fired
}
