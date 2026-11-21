import FabricAPI
import FabricCore
import FabricPresentation
import FabricTestTime
import Synchronization
import Testing

@testable import FabricAccount
@testable import FabricUI

/// "Forgot Password?" of the sign-in sheet: offered exactly where a page has the password method, without asking the
/// server anything (decision 15, DESIGN 3.22), and `PasswordResetModel` walking from the address to the code or link to the new password, with
/// every way a step can end.
@MainActor
struct PasswordResetModelTests {
    /// The account the scripted completion would create; a reset never asks for it.
    private static let account = try! AccountKey("0123456789abcdef0123456789abcdef")
    /// A server that takes passwords.
    nonisolated private static let passwordServer = AuthFixtures.legacyProfile([LoginFlow(type: .password)])
    /// A validation without `submit_url`: the user follows a link.
    nonisolated private static let linkValidation = ThreePidValidation(sid: "sid-1", clientSecret: "secret", submitURL: nil)
    /// A validation with a `submit_url`: the user types a code.
    nonisolated private static let codeValidation = ThreePidValidation(
        sid: "sid-2", clientSecret: "secret", submitURL: try! EndpointURL("https://example.org/submit_token"))

    /// A session of `validation` for alice's address.
    nonisolated private static func session(_ validation: ThreePidValidation) -> PasswordResetSession {
        PasswordResetSession(
            contact: .email("alice@example.org"), validation: validation, hosts: ValidationHosts(passwordServer), interactiveSession: nil)
    }

    /// The methods page of the password server once the scripted registration probe found registration open.
    nonisolated private static let offeredOptions = SignInOptions(passwordServer)
        .applying(registration: .offered(ScriptedSignInBackend.openRegistration), gaveUp: false)

    /// A sign-in sheet on the methods screen of `profile`, over `script`.
    private static func signIn(_ script: ScriptedSignInBackend.Script, profile: HomeserverProfile) async -> ResetHarness {
        var script = script
        script.discovery = { _ in .ready(profile) }
        let backend = ScriptedSignInBackend(script)
        let model = SignInModel(backend: backend, accounts: ScriptedAccountCompletion(.success(account)), deviceName: nil, time: ManualTimeSource().timeSource)
        model.submitServer("example.org")
        await model.settled()
        return ResetHarness(signIn: model, backend: backend)
    }

    /// The reset is offered wherever a page has the password method (with or without OAuth beside it), for an email
    /// address or a phone number, and the server is asked nothing to decide it; a page that offers only single
    /// sign-on or only OAuth, or whose `m.login.sso` sets `oauth_aware_preferred` beside `m.login.password` (with or
    /// without the OAuth API), has no reset: no model is made there.
    @Test func passwordResetIsOfferedExactlyWhereThePasswordMethodIs() async throws {
        // Arrange
        let profiles: [HomeserverProfile] = [
            Self.passwordServer,
            try AuthFixtures.oauthProfile(createsAccounts: false, deviceGrant: false, legacy: [LoginFlow(type: .password)]),
            AuthFixtures.legacyProfile([LoginFlow(type: .sso)]),
            try AuthFixtures.oauthProfile(createsAccounts: true, deviceGrant: true),
            AuthFixtures.legacyProfile([LoginFlow(type: .password), AuthFixtures.ssoPreferringOAuth]),
            try AuthFixtures.oauthProfile(createsAccounts: false, deviceGrant: false, legacy: [LoginFlow(type: .password), AuthFixtures.ssoPreferringOAuth]),
        ]

        // Act
        var media: [ResetMedia?] = []
        var calls: [[BackendCall]] = []
        for profile in profiles {
            let harness = await Self.signIn(ScriptedSignInBackend.Script(), profile: profile)
            media.append(harness.signIn.makePasswordReset()?.media)
            calls.append(harness.backend.calls)
        }

        // Assert
        let lookUp = BackendCall.discover(.serverName(try ServerName("example.org")))
        #expect(media == [.emailAndPhone, .emailAndPhone, nil, nil, nil, nil])
        #expect(calls.allSatisfy { $0 == [lookUp] })
        #expect(Self.offeredOptions.passwordReset.offer?.hosts == ValidationHosts(Self.passwordServer))
    }

    /// A reset page that asks for one medium only never sends a request by the other: by email, a phone request is
    /// never sent, and by phone, an email request is never sent.
    @Test func resetRequestsOnlyTheMediaThePageAsksFor() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.resetRequest = { contact, hosts in
            .sent(PasswordResetSession(contact: contact, validation: Self.linkValidation, hosts: hosts, interactiveSession: nil))
        }
        let emailBackend = ScriptedSignInBackend(script)
        let phoneBackend = ScriptedSignInBackend(script)
        let hosts = ValidationHosts(Self.passwordServer)
        let byEmail = PasswordResetModel(backend: emailBackend, offer: PasswordResetOffer(hosts: hosts, media: .email))
        let byPhone = PasswordResetModel(backend: phoneBackend, offer: PasswordResetOffer(hosts: hosts, media: .phone))
        let number = try PhoneNumber(country: "GB", number: "07700900000")

        // Act
        byEmail.request(phone: "07700900000", country: "GB")
        byPhone.request(email: "alice@example.org")
        let untouched = [byEmail.state, byPhone.state]
        byEmail.request(email: "alice@example.org")
        byPhone.request(phone: "07700900000", country: "GB")
        await byEmail.settled()
        await byPhone.settled()

        // Assert
        #expect(untouched == [.askingContact(nil), .askingContact(nil)])
        #expect(emailBackend.calls == [.resetRequest(.email("alice@example.org"))])
        #expect(phoneBackend.calls == [.resetRequest(.phone(number))])
    }

    /// Resend Email asks for another message of the session on screen (audit once-and-order-3, N-2): the backend is asked to
    /// resend that session, no new request with a fresh secret goes out, and the page comes back with the session the
    /// server answered, so the first email's link stays good.
    @Test func resendKeepsTheSessionOnScreen() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.resetRequest = { contact, hosts in
            .sent(PasswordResetSession(contact: contact, validation: Self.linkValidation, hosts: hosts, interactiveSession: nil))
        }
        let harness = await Self.signIn(script, profile: Self.passwordServer)
        let reset = try #require(harness.signIn.makePasswordReset())
        reset.request(email: "alice@example.org")
        await reset.settled()
        let first = reset.state

        // Act
        reset.resend()
        await reset.settled()

        // Assert
        guard case .followingLink(let session, nil) = first else {
            Issue.record("no link page: \(first)")
            return
        }
        #expect(reset.state == .followingLink(session, nil))
        #expect(harness.backend.calls.dropFirst(1) == [.resetRequest(.email("alice@example.org")), .resetResend(.email("alice@example.org"))])
        #expect(harness.backend.resetSends.count == 1)
    }

    /// The request's answer is lost (outcome unknown); Try Again (Continue with the same address) sends the same client
    /// secret and the same attempt, a retry the server answers without a second email; a request after a sent one for the
    /// same address, after Change, sends the same secret with the next attempt, keeping the session.
    @Test func tryAgainAndTheSameAddressAgainKeepTheSecret() async throws {
        // Arrange
        let answers = AnswerQueue([false, true, true])
        var script = ScriptedSignInBackend.Script()
        script.resetRequest = { contact, hosts async throws(NetworkFailure) -> PasswordResetRequest in
            guard await answers.next() else {
                throw .outcomeUnknown(.connectionLostAfterSend)
            }
            return .sent(PasswordResetSession(contact: contact, validation: Self.linkValidation, hosts: hosts, interactiveSession: nil))
        }
        let harness = await Self.signIn(script, profile: Self.passwordServer)
        let reset = try #require(harness.signIn.makePasswordReset())

        // Act
        reset.request(email: "alice@example.org")
        await reset.settled()
        let lost = reset.state
        reset.request(email: "alice@example.org")
        await reset.settled()
        reset.startOver()
        reset.request(email: "alice@example.org")
        await reset.settled()
        let again = reset.state

        // Assert
        let sends = harness.backend.resetSends
        #expect(lost == .askingContact(.connection(.noAnswer)))
        #expect(sends.count == 3)
        #expect(Set(sends.map(\.clientSecret)).count == 1)
        #expect(sends.map(\.attempt) == [1, 1, 2])
        guard case .followingLink(_, nil) = again else {
            Issue.record("the same address again said something: \(again)")
            return
        }
    }

    /// After an email was sent to one address, a request for another address must open a new session: its page says the
    /// email sent earlier no longer works, and the new request carries a fresh secret.
    @Test func anotherAddressSaysTheEarlierEmailNoLongerWorks() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.resetRequest = { contact, hosts in
            .sent(PasswordResetSession(contact: contact, validation: Self.linkValidation, hosts: hosts, interactiveSession: nil))
        }
        let harness = await Self.signIn(script, profile: Self.passwordServer)
        let reset = try #require(harness.signIn.makePasswordReset())
        reset.request(email: "alice@example.org")
        await reset.settled()

        // Act
        reset.startOver()
        reset.request(email: "alice@work.example")
        await reset.settled()
        let page = SetupResetPages.page(
            reset.state, media: .email, server: SetupServer(name: "example.org"), context: SetupContext(serverName: "example.org", values: [:]), mismatch: false)
        let lines = page.parts.compactMap { part -> String? in
            if case .notice(.weather(let line, _)) = part { line } else { nil }
        }

        // Assert
        let sends = harness.backend.resetSends
        guard case .followingLink(_, .earlierNoLongerWorks?) = reset.state else {
            Issue.record("the new address's page did not say the earlier email no longer works: \(reset.state)")
            return
        }
        #expect(lines == ["An email sent earlier no longer works. Use the newest one."])
        try #require(sends.count == 2)
        #expect(sends[0].clientSecret != sends[1].clientSecret)
    }

    /// The reset sheet is closed after an email was sent and Forgot Password? is pressed again for the same address (review
    /// of build 11, finding 3): the second sheet's request carries the same client secret with the next attempt, so the
    /// session is the one the first email's link validates, and its page says nothing about an earlier email.
    @Test func forgotPasswordPressedAgainForTheSameAddressKeepsTheSession() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.resetRequest = { contact, hosts in
            .sent(PasswordResetSession(contact: contact, validation: Self.linkValidation, hosts: hosts, interactiveSession: nil))
        }
        let harness = await Self.signIn(script, profile: Self.passwordServer)
        let first = try #require(harness.signIn.makePasswordReset())
        first.request(email: "alice@example.org")
        await first.settled()

        // Act
        let second = try #require(harness.signIn.makePasswordReset())
        second.request(email: "alice@example.org")
        await second.settled()

        // Assert
        let sends = harness.backend.resetSends
        #expect(sends.count == 2)
        #expect(Set(sends.map(\.clientSecret)).count == 1)
        #expect(sends.map(\.attempt) == [1, 2])
        guard case .followingLink(_, nil) = second.state else {
            Issue.record("the same address from a second sheet said something: \(second.state)")
            return
        }
    }

    /// The reset sheet is closed after an email was sent to one address, and Forgot Password? is pressed again for another
    /// one: the second sheet's request opens a new session with a fresh secret, and its page says the email sent earlier
    /// no longer works, as it does within one sheet.
    @Test func forgotPasswordPressedAgainForAnotherAddressSaysTheEarlierEmailNoLongerWorks() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.resetRequest = { contact, hosts in
            .sent(PasswordResetSession(contact: contact, validation: Self.linkValidation, hosts: hosts, interactiveSession: nil))
        }
        let harness = await Self.signIn(script, profile: Self.passwordServer)
        let first = try #require(harness.signIn.makePasswordReset())
        first.request(email: "alice@example.org")
        await first.settled()

        // Act
        let second = try #require(harness.signIn.makePasswordReset())
        second.request(email: "alice@work.example")
        await second.settled()

        // Assert
        let sends = harness.backend.resetSends
        try #require(sends.count == 2)
        #expect(sends[0].clientSecret != sends[1].clientSecret)
        guard case .followingLink(_, .earlierNoLongerWorks?) = second.state else {
            Issue.record("the second sheet's page did not say the earlier email no longer works: \(second.state)")
            return
        }
    }

    /// The answer to the password change is lost after it left (audit once-and-order-3, N-3): the page says the password
    /// may already be changed and offers to sign in with the new one, instead of reading as if nothing changed.
    @Test func aLostResetAnswerSaysThePasswordMayAlreadyBeChanged() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.resetRequest = { contact, hosts in
            .sent(PasswordResetSession(contact: contact, validation: Self.linkValidation, hosts: hosts, interactiveSession: nil))
        }
        script.reset = { _ async throws(NetworkFailure) -> PasswordResetOutcome in throw .outcomeUnknown(.timedOutAfterSend) }
        let harness = await Self.signIn(script, profile: Self.passwordServer)
        let reset = try #require(harness.signIn.makePasswordReset())
        reset.request(email: "alice@example.org")
        await reset.settled()
        reset.continueAfterLink()

        // Act
        reset.reset(newPassword: "New-secret-1")
        await reset.settled()
        var context = SetupContext(serverName: "example.org", values: [:])
        context.signsOutOtherDevices = true
        let page = SetupResetPages.page(reset.state, media: .email, server: SetupServer(name: "example.org"), context: context, mismatch: false)
        let weather = page.parts.compactMap { part -> (String, [SetupLink])? in
            if case .notice(.weather(let line, let links)) = part { (line, links) } else { nil }
        }

        // Assert
        guard case .choosingPassword(_, .answerLost?) = reset.state else {
            Issue.record("a lost answer read as something else: \(reset.state)")
            return
        }
        #expect(weather.map(\.0) == [SetupCopy.resetAnswerLost])
        #expect(weather.first?.1.map(\.action) == [.signInAfterReset])
        #expect(!SetupCopy.resetAnswerLost.contains("didn't change"))
    }

    /// Without a `submit_url` the sheet goes from the address to "Check Your Email", where it waits until the user says
    /// they followed the link; then to the new password, and the reset changes the password, signing the other sessions
    /// out by default; nothing signs in. Continuing anywhere else does nothing.
    @Test func linkResetGoesFromTheAddressToTheNewPasswordToChanged() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.resetRequest = { contact, hosts in
            .sent(PasswordResetSession(contact: contact, validation: Self.linkValidation, hosts: hosts, interactiveSession: nil))
        }
        script.reset = { _ in .changed }
        let harness = await Self.signIn(script, profile: Self.passwordServer)
        let signIn = harness.signIn
        let backend = harness.backend
        let reset = try #require(signIn.makePasswordReset())

        // Act
        reset.continueAfterLink()
        let beforeRequest = reset.state
        reset.request(email: "alice@example.org")
        await reset.settled()
        let following = reset.state
        reset.reset(newPassword: "New-secret-1")
        let resetBeforeContinuing = reset.state
        reset.continueAfterLink()
        let choosing = reset.state
        reset.reset(newPassword: "New-secret-1")
        await reset.settled()
        let finished = reset.state

        // Assert
        #expect(beforeRequest == .askingContact(nil))
        #expect(following == .followingLink(Self.session(Self.linkValidation), nil))
        #expect(resetBeforeContinuing == following)
        #expect(choosing == .choosingPassword(Self.session(Self.linkValidation), nil))
        #expect(finished == .changed)
        #expect(backend.calls.dropFirst(1) == [.resetRequest(.email("alice@example.org")), .reset("New-secret-1", .signOut)])
        #expect(signIn.state == .choosing(Self.offeredOptions, nil))
    }

    /// With a `submit_url` the sheet asks for the code, submits it exactly as typed, and only an accepted code leads to
    /// the new password; a wrong code stays on the code screen with its notice.
    @Test func codeResetSubmitsTheCodeAsTypedBeforeTheNewPassword() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.resetRequest = { contact, hosts in
            .sent(PasswordResetSession(contact: contact, validation: Self.codeValidation, hosts: hosts, interactiveSession: nil))
        }
        let submissions = Counter()
        script.resetCode = { _ in submissions.next() == 0 ? .wrongCode : .validated }
        let harness = await Self.signIn(script, profile: Self.passwordServer)
        let signIn = harness.signIn
        let backend = harness.backend
        let reset = try #require(signIn.makePasswordReset())
        reset.request(phone: "07700900000", country: "GB")
        await reset.settled()

        // Act
        reset.submit(code: "1234")
        await reset.settled()
        let wrong = reset.state
        reset.submit(code: " 12 34 ")
        await reset.settled()
        let accepted = reset.state

        // Assert
        let session = try PasswordResetSession(
            contact: .phone(PhoneNumber(country: "GB", number: "07700900000")), validation: Self.codeValidation,
            hosts: ValidationHosts(Self.passwordServer), interactiveSession: nil)
        #expect(wrong == .enteringCode(session, .wrongCode))
        #expect(accepted == .choosingPassword(session, nil))
        #expect(backend.calls.suffix(2) == [.resetCode("1234"), .resetCode(" 12 34 ")])
    }

    /// A reset before the link was followed stays on the new-password screen asking to follow it, with the kept
    /// session, so the next attempt needs no new link.
    @Test func resetBeforeTheLinkIsFollowedAsksToFollowItAndKeepsTheSession() async throws {
        // Arrange
        let kept = PasswordResetSession(
            contact: .email("alice@example.org"), validation: Self.linkValidation, hosts: ValidationHosts(Self.passwordServer),
            interactiveSession: try UIASessionID("uia-1"))
        var script = ScriptedSignInBackend.Script()
        script.resetRequest = { contact, hosts in
            .sent(PasswordResetSession(contact: contact, validation: Self.linkValidation, hosts: hosts, interactiveSession: nil))
        }
        script.reset = { session in session.interactiveSession == nil ? .awaitingValidation(kept) : .changed }
        let harness = await Self.signIn(script, profile: Self.passwordServer)
        let signIn = harness.signIn
        let backend = harness.backend
        let reset = try #require(signIn.makePasswordReset())
        reset.request(email: "alice@example.org")
        await reset.settled()
        reset.continueAfterLink()

        // Act
        reset.reset(newPassword: "New-secret-1")
        await reset.settled()
        let early = reset.state
        reset.reset(newPassword: "New-secret-1", otherSessions: .keep)
        await reset.settled()
        let finished = reset.state

        // Assert
        #expect(early == .choosingPassword(kept, .followTheLinkFirst))
        #expect(finished == .changed)
        #expect(backend.calls.filter { if case .resetRequest = $0 { true } else { false } }.count == 1)
    }

    /// Local problems never reach the server: an empty field, and a new password that misses the strength rule, which
    /// names exactly what it misses; the server's refusals land on the screen they concern, its own weak-password
    /// refusal of a password that met the rule included.
    @Test func emptyFieldsAndRefusalsLandOnTheirScreens() async throws {
        // Arrange
        let missing = try #require(PasswordShortfall([.minimumLength, .lowercaseLetter, .uppercaseLetter, .symbol]))
        var script = ScriptedSignInBackend.Script()
        let requests = Counter()
        script.resetRequest = { contact, hosts in
            requests.next() == 0
                ? .contactNotFound : .sent(PasswordResetSession(contact: contact, validation: Self.linkValidation, hosts: hosts, interactiveSession: nil))
        }
        script.reset = { _ in .weakPassword }
        let harness = await Self.signIn(script, profile: Self.passwordServer)
        let signIn = harness.signIn
        let backend = harness.backend
        let reset = try #require(signIn.makePasswordReset())

        // Act
        reset.request(email: "")
        let empty = reset.state
        reset.request(email: "nobody@example.org")
        await reset.settled()
        let unknown = reset.state
        reset.request(email: "alice@example.org")
        await reset.settled()
        reset.continueAfterLink()
        reset.reset(newPassword: "")
        let noPassword = reset.state
        reset.reset(newPassword: "1")
        let tooWeak = reset.state
        reset.reset(newPassword: "Server-says-weak-1")
        await reset.settled()
        let weak = reset.state

        // Assert
        #expect(empty == .askingContact(.contactEmpty))
        #expect(unknown == .askingContact(.contactNotFound))
        #expect(noPassword == .choosingPassword(Self.session(Self.linkValidation), .passwordEmpty))
        #expect(tooWeak == .choosingPassword(Self.session(Self.linkValidation), .passwordWeak(missing)))
        #expect(weak == .choosingPassword(Self.session(Self.linkValidation), .weakPassword))
        #expect(backend.calls.dropFirst(1).count == 3)
    }

    /// A phone number is read by the one `PhoneNumber` rule: an empty number is the empty field, a country that is not
    /// two letters is named, and neither sends a request; a number with a lower-case country and spaces around it is
    /// sent as `PhoneNumber` reads it (the country upper-cased, the spaces trimmed).
    @Test func resetPhoneNumberIsCheckedBeforeAnyRequest() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.resetRequest = { contact, hosts in
            .sent(PasswordResetSession(contact: contact, validation: Self.codeValidation, hosts: hosts, interactiveSession: nil))
        }
        let harness = await Self.signIn(script, profile: Self.passwordServer)
        let reset = try #require(harness.signIn.makePasswordReset())
        let number = try PhoneNumber(country: "GB", number: "07700900000")

        // Act
        reset.request(phone: "  ", country: "GB")
        let empty = reset.state
        reset.request(phone: "07700900000", country: "United Kingdom")
        let country = reset.state
        let callsBefore = harness.backend.calls.count
        reset.request(phone: " 07700900000 ", country: "gb")
        await reset.settled()

        // Assert
        #expect(empty == .askingContact(.contactEmpty))
        #expect(country == .askingContact(.countryUnusable))
        #expect(callsBefore == 1)
        #expect(harness.backend.calls.dropFirst(1) == [.resetRequest(.phone(number))])
        let session = PasswordResetSession(
            contact: .phone(number), validation: Self.codeValidation, hosts: ValidationHosts(Self.passwordServer), interactiveSession: nil)
        #expect(reset.state == .enteringCode(session, nil))
    }
}

/// A sign-in sheet on its methods screen and the backend it was given.
@MainActor
private struct ResetHarness {
    /// The sheet.
    let signIn: SignInModel
    /// The scripted backend.
    let backend: ScriptedSignInBackend
}

/// A thread-safe counter of calls.
private final class Counter: Sendable {
    /// The count.
    private let value = Mutex(0)

    /// Returns the count so far, then increments it.
    func next() -> Int {
        value.withLock { count in
            defer { count += 1 }
            return count
        }
    }
}

/// Answers handed out in order, one per call; `true` once they run out.
final class AnswerQueue: Sendable {
    /// The answers left.
    private let left: Mutex<[Bool]>

    /// A queue of `answers`.
    init(_ answers: [Bool]) {
        left = Mutex(answers)
    }

    /// The next answer.
    func next() async -> Bool {
        left.withLock { $0.isEmpty ? true : $0.removeFirst() }
    }
}
