import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricPresentation
import FabricTestHarness
import FabricTestTime
import FabricUI
import Foundation
import Synchronization
import Testing

/// "Forgot Password?" through the production sign-in composition (EI 1.34, ES 1.4.3; `password_management.yaml`,
/// `request_token_response.yaml`): the sign-in sheet's `SignInModel` over the real `SignInFlows`, coordinator and
/// URLSession transport. tuwunel sends no mail or text and does not serve the unauthenticated password change, so the
/// fault proxy plays that part of the server for alice (`ThreepidResetEmulation`): the token request, the
/// `submit_url`, and the identity stage, after which it changes the password on tuwunel. The old password then really
/// fails and the new one really signs in. The last two tests run against plain tuwunel.
///
/// Every step waits on an event that is sure to come (docs/TESTING.md 2, "Waiting"): the sheets' own state changes,
/// which the answers to their requests bring, and the proxy's finished requests. The sign-in sheet measures its
/// registration probe's 5 s on a manual clock that never moves, so the page waits for the probe's real answer however
/// slowly tuwunel gives it; no step polls or keeps a deadline, and the runner's watchdog is the only hang guard.
@Suite
struct PasswordResetIntegrationTests {
    /// The address the emulation knows alice by.
    private static let address = "alice@example.org"
    /// The number the emulation knows alice by.
    private static let number = "07700900000"

    /// The reset by email, from the methods screen of the server the user typed: the page offers it because the server
    /// takes passwords, the link counts as followed, the reset changes the password without an access token and
    /// without signing in, then the old password is wrong and the new one signs alice in.
    @Test func passwordResetByEmailChangesThePasswordWithoutSigningIn() async throws {
        try await LoginEnvironment.with { env in
            // Arrange
            try await env.proxy.emulateThreepidReset(
                ThreepidResetEmulation(medium: .email, address: Self.address, account: env.alice, link: .followed))
            let sheet = await ResetSheet.open(on: env)
            let localpart = Self.localpart(of: env.alice)

            // Act
            let finished = await sheet.resetByEmail(Self.address, newPassword: "Reset-by-email-1")
            let afterReset = try await env.proxy.log()
            let old = await Self.signInFailure(env, user: localpart, password: env.alice.password)
            let renewed = try await env.flows.signIn(user: .user(localpart), password: Passphrase("Reset-by-email-1"), on: env.homeserver)

            // Assert
            let changes = afterReset.filter { $0.method == "POST" && $0.path == "/_matrix/client/v3/account/password" }
            let observed = try await env.proxy.threepidObservations()
            #expect(finished == .changed)
            #expect(await sheet.resetMedia == .emailAndPhone)
            #expect(changes.count == 2)
            #expect(changes.allSatisfy { $0.accessToken == nil })
            #expect(observed.withoutAuth == [["logout_devices", "new_password"]])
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
        try await LoginEnvironment.with { env in
            // Arrange
            try await env.proxy.emulateThreepidReset(
                ThreepidResetEmulation(medium: .msisdn, address: Self.number, account: env.alice, link: .pending, code: "24 68 10"))
            let sheet = await ResetSheet.open(on: env)
            let localpart = Self.localpart(of: env.alice)

            // Act
            let steps = await sheet.resetByPhone(Self.number, codes: ["24 68 11", "24 68 10"], newPassword: "Reset-by-phone-2")
            let renewed = try await env.flows.signIn(user: .user(localpart), password: Passphrase("Reset-by-phone-2"), on: env.homeserver)

            // Assert
            let observed = try await env.proxy.threepidObservations()
            let submissions = try await env.proxy.log().filter { $0.path == "/_fabric/threepid/submit_token" }
            #expect(await sheet.resetMedia == .emailAndPhone)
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
        try await LoginEnvironment.with { env in
            // Arrange
            try await env.proxy.emulateThreepidReset(
                ThreepidResetEmulation(medium: .email, address: Self.address, account: env.alice, link: .pending))
            let sheet = await ResetSheet.open(on: env)

            // Act
            let early = await sheet.resetBeforeTheLink(Self.address, newPassword: "Reset-after-link-3")
            let changesBefore = try await env.proxy.threepidObservations().changes
            try await env.proxy.followThreepidLink()
            let later = await sheet.retry(newPassword: "Reset-after-link-3")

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

    /// Resend Email keeps the session (audit once-and-order-3, N-2): the person asks for the email, presses Resend Email,
    /// then opens the FIRST email's link (only the first message's session is validated) and sets the new password. The
    /// emulation, which keeps one session per client secret and sends again only for a higher `send_attempt`, as a real
    /// server does, saw one session sent twice; the password changes, the old one fails and the new one signs alice in.
    @Test func resendThenTheFirstEmailsLinkStillResets() async throws {
        try await LoginEnvironment.with { env in
            // Arrange
            try await env.proxy.emulateThreepidReset(
                ThreepidResetEmulation(medium: .email, address: Self.address, account: env.alice, link: .pending))
            let sheet = await ResetSheet.open(on: env)
            let localpart = Self.localpart(of: env.alice)

            // Act
            let finished = try await sheet.resendThenReset(Self.address, newPassword: "Reset-after-resend-5") {
                try await env.proxy.followThreepidLink(onlyTheFirst: true)
            }
            let old = await Self.signInFailure(env, user: localpart, password: env.alice.password)
            let renewed = try await env.flows.signIn(user: .user(localpart), password: Passphrase("Reset-after-resend-5"), on: env.homeserver)

            // Assert
            let observed = try await env.proxy.threepidObservations()
            #expect(finished == .changed)
            #expect(observed.sessions == 1)
            #expect(observed.sends == [0, 0])
            #expect(observed.changes == [200])
            #expect(old == .wrongCredentials)
            #expect(renewed.userId == env.alice.userID)
        }
    }

    /// Against plain tuwunel, the reset's unauthenticated `POST /account/password` with the email identity stage of
    /// an unknown validation reaches the server without a token, and tuwunel, which serves the password change only
    /// to a signed-in user, answers it with its typed refusal: the reset reports that the server does not offer it.
    @Test func unauthenticatedChangePasswordReachesTheServerWithTheIdentityStage() async throws {
        try await LoginEnvironment.with { env in
            // Arrange
            let session = PasswordResetSession(
                contact: .email(Self.address), validation: ThreePidValidation(sid: "no-such-session", clientSecret: "secret123", submitURL: nil),
                hosts: ValidationHosts(homeserver: env.homeserver, identityServer: nil, issuer: nil),
                interactiveSession: try UIASessionID("no-such-uia"))
            try await env.proxy.addRule(.exactPath("/_matrix/client/v3/account/password", method: .post), .record)
            let mark = try await env.proxy.logMark()

            // Act
            let outcome = try await env.flows.resetPassword(session, to: try StrongPassword("Never-set-4"), otherSessions: .signOut)
            let changes = try await env.proxy.log(since: mark).filter { $0.path == "/_matrix/client/v3/account/password" }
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

    /// Typing tuwunel's address and signing in with the password sends no password change at all, and nothing before
    /// `POST /login` that could change anything: every earlier request is a read, apart from the registration probe,
    /// an anonymous `POST /register` with `{}`, which the UIA API must answer with a 401 (`_index.md`, "User-interactive
    /// authentication API": servers "must still give a 401 response to requests with no auth data"). "Forgot
    /// Password?" is still offered, for an email address or a phone number, because the server takes passwords.
    @Test func typingTheAddressAndSigningInSendsNoPasswordChangeAndNoWriteBeforeLogin() async throws {
        try await LoginEnvironment.with { env in
            // Arrange
            let mark = try await env.proxy.logMark()
            let sheet = await ResetSheet.open(on: env)

            // Act
            let sessions = await sheet.signIn(user: Self.localpart(of: env.alice), password: env.alice.password)
            let log = try await env.proxy.finishedLog(since: mark)

            // Assert
            let logins = log.filter { $0.method == "POST" && $0.path == "/_matrix/client/v3/login" }
            let login = try #require(logins.first)
            let writesBeforeLogin = log.filter { $0.index < login.index && $0.method != "GET" }
            let registrations = env.sent.bodies(.post, path: "/_matrix/client/v3/register").map { String(decoding: $0, as: UTF8.self) }
            #expect(!log.contains { $0.path.hasPrefix("/_matrix/client/v3/account/password") })
            #expect(writesBeforeLogin.map { "\($0.method) \($0.path)" } == ["POST /_matrix/client/v3/register"])
            #expect(writesBeforeLogin.allSatisfy { $0.accessToken == nil && $0.query.isEmpty && $0.status == 401 })
            #expect(registrations == ["{}"])
            #expect(login.status == 200)
            #expect(sessions == 1)
            #expect(await sheet.resetMedia == .emailAndPhone)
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

    /// Types the proxy's address into a new sign-in sheet, waits until the look-up and its registration probe have
    /// ended and takes the reset the methods page offers.
    static func open(on env: LoginEnvironment) async -> ResetSheet {
        let completion = RecordingCompletion()
        let signIn = SignInModel(backend: env.flows, accounts: completion, deviceName: nil, time: ManualTimeSource().timeSource)
        signIn.submitServer(env.homeserver.baseText)
        _ = await untilState(of: signIn) { if case .discovering = $0 { false } else { true } }
        return ResetSheet(signIn: signIn, completion: completion, reset: signIn.makePasswordReset())
    }

    /// The media the reset sheet accepts, `nil` when the page offers no reset.
    var resetMedia: ResetMedia? {
        reset?.media
    }

    /// How many sessions reached account creation.
    var completedSessions: Int {
        completion.count
    }

    /// Signs in on the methods page with `user` and `password`; returns how many sessions reached account creation
    /// once the attempt ended.
    func signIn(user: String, password: String) async -> Int {
        signIn.signIn(user: user, password: password)
        _ = await untilState(of: signIn) { if case .working = $0 { false } else { true } }
        return completion.count
    }

    /// Asks for a link to `address` and sets `newPassword`; returns where the sheet ended.
    func resetByEmail(_ address: String, newPassword: String) async -> PasswordResetState? {
        guard let reset else {
            return nil
        }
        reset.request(email: address)
        guard case .followingLink = await Self.waitingForTheUser(reset) else {
            return reset.state
        }
        reset.continueAfterLink()
        reset.reset(newPassword: newPassword)
        return await Self.waitingForTheUser(reset)
    }

    /// Asks for a link to `address`, presses Resend Email, runs `follow` (the person opening a link), then continues and
    /// sets `newPassword`; returns where the sheet ended.
    func resendThenReset(_ address: String, newPassword: String, follow: () async throws -> Void) async throws -> PasswordResetState? {
        guard let reset else {
            return nil
        }
        reset.request(email: address)
        guard case .followingLink = await Self.waitingForTheUser(reset) else {
            return reset.state
        }
        reset.resend()
        guard case .followingLink = await Self.waitingForTheUser(reset) else {
            return reset.state
        }
        try await follow()
        reset.continueAfterLink()
        reset.reset(newPassword: newPassword)
        return await Self.waitingForTheUser(reset)
    }

    /// Asks for a code to `number`, submits `codes` in order and sets `newPassword`; returns what each step gave.
    func resetByPhone(_ number: String, codes: [String], newPassword: String) async -> [ResetStep] {
        guard let reset else {
            return []
        }
        reset.request(phone: number, country: "GB")
        guard case .enteringCode = await Self.waitingForTheUser(reset) else {
            return [.other]
        }
        var steps: [ResetStep] = []
        for code in codes {
            reset.submit(code: code)
            switch await Self.waitingForTheUser(reset) {
            case .enteringCode(_, .wrongCode): steps.append(.wrongCode)
            case .choosingPassword: steps.append(.validated)
            default: return steps + [.other]
            }
        }
        reset.reset(newPassword: newPassword)
        let last = await Self.waitingForTheUser(reset)
        steps.append(last == .changed ? .changed : .other)
        return steps
    }

    /// Asks for a link to `address` and tries `newPassword` at once; returns the notice the sheet shows.
    func resetBeforeTheLink(_ address: String, newPassword: String) async -> PasswordResetNotice? {
        guard let reset else {
            return nil
        }
        reset.request(email: address)
        guard case .followingLink = await Self.waitingForTheUser(reset) else {
            return nil
        }
        reset.continueAfterLink()
        reset.reset(newPassword: newPassword)
        guard case .choosingPassword(_, let notice) = await Self.waitingForTheUser(reset) else {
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
        return await Self.waitingForTheUser(reset)
    }

    /// The reset sheet's state once its running step has ended, whatever it ended with, so a wrong answer fails an
    /// assertion instead of leaving a wait for a state that never comes.
    private static func waitingForTheUser(_ reset: PasswordResetModel) async -> PasswordResetState {
        await untilState(of: reset) { state in
            switch state {
            case .requesting, .submittingCode, .resetting: false
            case .askingContact, .followingLink, .enteringCode, .choosingPassword, .changed: true
            }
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
    func complete(_ grant: AccountGrant) async throws(AccountCreationFailure) -> AccountKey {
        arrivals.withLock { $0 += 1 }
        throw .identifiers
    }
}
