import FabricAPI
import FabricCore
import FabricTestTime
import Synchronization
import Testing

@testable import FabricAccount
@testable import FabricUI

/// "Forgot Password?" of the sign-in sheet: offered exactly where the reset probe of a page with the password method
/// finds a reset (decision 15, DESIGN 3.22), and `PasswordResetModel` walking from the address to the code or link to the new password, with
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

    /// The methods page of the password server once its probe found a reset by email and phone (and the scripted
    /// registration probe found registration open).
    nonisolated private static let offeredOptions = SignInOptions(passwordServer).applying(.offered(.emailAndPhone), gaveUp: false)
        .applying(registration: .offered(ScriptedSignInBackend.openRegistration), gaveUp: false)

    /// A sign-in sheet on the methods screen of `profile`, over `script`, whose reset probe answers `probe`.
    private static func signIn(
        _ script: ScriptedSignInBackend.Script, profile: HomeserverProfile, probe: ResetProbeAnswer = .offered(.emailAndPhone)
    ) async -> ResetHarness {
        var script = script
        script.discovery = { _ in .ready(profile) }
        script.resetProbe = { _ in probe }
        let backend = ScriptedSignInBackend(script)
        let model = SignInModel(backend: backend, accounts: ScriptedAccountCompletion(.success(account)), deviceName: nil, time: ManualTimeSource().timeSource)
        model.submitServer("example.org")
        await model.settled()
        return ResetHarness(signIn: model, backend: backend)
    }

    /// The reset is offered where a page with the password method (with or without OAuth beside it) has a probe that
    /// found a reset, with the media it found; a probe that found none draws no link, and a page that offers only
    /// single sign-on or only OAuth, or whose `m.login.sso` sets `oauth_aware_preferred` beside `m.login.password` (with
    /// or without the OAuth API), is never probed and has no reset: no model is made there.
    @Test func passwordResetIsOfferedExactlyWhereTheResetProbeFindsOne() async throws {
        // Arrange
        let cases: [(HomeserverProfile, ResetProbeAnswer)] = [
            (Self.passwordServer, .offered(.phone)),
            (try AuthFixtures.oauthProfile(createsAccounts: false, deviceGrant: false, legacy: [LoginFlow(type: .password)]), .offered(.email)),
            (Self.passwordServer, .notOffered),
            (AuthFixtures.legacyProfile([LoginFlow(type: .sso)]), .offered(.email)),
            (try AuthFixtures.oauthProfile(createsAccounts: true, deviceGrant: true), .offered(.email)),
            (AuthFixtures.legacyProfile([LoginFlow(type: .password), AuthFixtures.ssoPreferringOAuth]), .offered(.email)),
            (try AuthFixtures.oauthProfile(createsAccounts: false, deviceGrant: false, legacy: [LoginFlow(type: .password), AuthFixtures.ssoPreferringOAuth]), .offered(.email)),
        ]

        // Act
        var media: [ResetMedia?] = []
        var probes: [Int] = []
        for (profile, probe) in cases {
            let harness = await Self.signIn(ScriptedSignInBackend.Script(), profile: profile, probe: probe)
            media.append(harness.signIn.makePasswordReset()?.media)
            probes.append(harness.backend.calls.filter { $0 == .resetProbe(.failImmediately) }.count)
        }

        // Assert
        #expect(media == [.phone, .email, nil, nil, nil, nil, nil])
        #expect(probes == [1, 1, 1, 0, 0, 0, 0])
        #expect(Self.offeredOptions.passwordReset.offer?.hosts == ValidationHosts(Self.passwordServer))
    }

    /// The reset page asks only for the media the server resets by: on an email-only server a phone request is
    /// never sent, and on a phone-only server an email request is never sent.
    @Test func resetRequestsOnlyTheMediaTheServerResetsBy() async throws {
        // Arrange
        var script = ScriptedSignInBackend.Script()
        script.resetRequest = { contact, hosts in
            .sent(PasswordResetSession(contact: contact, validation: Self.linkValidation, hosts: hosts, interactiveSession: nil))
        }
        let emailOnly = await Self.signIn(script, profile: Self.passwordServer, probe: .offered(.email))
        let phoneOnly = await Self.signIn(script, profile: Self.passwordServer, probe: .offered(.phone))
        let byEmail = try #require(emailOnly.signIn.makePasswordReset())
        let byPhone = try #require(phoneOnly.signIn.makePasswordReset())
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
        #expect(emailOnly.backend.calls.dropFirst(2) == [.resetRequest(.email("alice@example.org"))])
        #expect(phoneOnly.backend.calls.dropFirst(2) == [.resetRequest(.phone(number))])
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
        #expect(following == .followingLink(Self.session(Self.linkValidation)))
        #expect(resetBeforeContinuing == following)
        #expect(choosing == .choosingPassword(Self.session(Self.linkValidation), nil))
        #expect(finished == .changed)
        #expect(backend.calls.dropFirst(2) == [.resetRequest(.email("alice@example.org")), .reset("New-secret-1", .signOut)])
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
        #expect(backend.calls.dropFirst(2).count == 3)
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
        let harness = await Self.signIn(script, profile: Self.passwordServer, probe: .offered(.phone))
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
        #expect(callsBefore == 2)
        #expect(harness.backend.calls.dropFirst(2) == [.resetRequest(.phone(number))])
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
