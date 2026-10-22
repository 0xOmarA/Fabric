import FabricAPI
import FabricCore
import Synchronization
import Testing

@testable import FabricAccount
@testable import FabricUI

/// "Forgot Password?" of the sign-in sheet: offered exactly where the server takes passwords on the legacy API
/// (decision 15), and `PasswordResetModel` walking from the address to the code or link to the new password, with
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

    /// A sign-in sheet on the methods screen of `profile`, over `script`.
    private static func signIn(_ script: ScriptedSignInBackend.Script, profile: HomeserverProfile) async -> ResetHarness {
        var script = script
        script.discovery = { _ in .ready(profile) }
        let backend = ScriptedSignInBackend(script)
        let model = SignInModel(backend: backend, accounts: ScriptedAccountCompletion(.success(account)), deviceName: nil)
        model.submitServer("example.org")
        _ = await awaitState(of: model) { if case .choosing = $0 { true } else { false } }
        return ResetHarness(signIn: model, backend: backend)
    }

    /// The reset is offered on a server that takes passwords, with or without OAuth beside it, and not on one that
    /// offers only single sign-on or only OAuth: there the methods carry no reset and no model is made.
    @Test(.timeLimit(.minutes(1))) func passwordResetIsOfferedExactlyWhereTheServerTakesPasswords() async throws {
        // Arrange
        let profiles = [
            Self.passwordServer,
            try AuthFixtures.oauthProfile(createsAccounts: false, deviceGrant: false, legacy: [LoginFlow(type: .password)]),
            AuthFixtures.legacyProfile([LoginFlow(type: .sso)]),
            try AuthFixtures.oauthProfile(createsAccounts: true, deviceGrant: true),
        ]

        // Act
        var offered: [Bool] = []
        for profile in profiles {
            let harness = await Self.signIn(ScriptedSignInBackend.Script(), profile: profile)
            offered.append(harness.signIn.makePasswordReset() != nil)
        }
        let options = profiles.map { SignInOptions($0).passwordReset }

        // Assert
        #expect(offered == [true, true, false, false])
        #expect(options.map { $0 != nil } == [true, true, false, false])
        #expect(options.first??.hosts == ValidationHosts(Self.passwordServer))
    }

    /// Without a `submit_url` the sheet goes from the address straight to the new password (the user follows the
    /// link), and the reset changes the password, signing the other sessions out by default; nothing signs in.
    @Test(.timeLimit(.minutes(1))) func linkResetGoesFromTheAddressToTheNewPasswordToChanged() async throws {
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
        reset.request(email: "alice@example.org")
        let choosing = await awaitState(of: reset) { if case .choosingPassword = $0 { true } else { false } }
        reset.reset(newPassword: "new-secret")
        let finished = await awaitState(of: reset) { $0 == .changed }

        // Assert
        #expect(choosing == .choosingPassword(Self.session(Self.linkValidation), nil))
        #expect(finished == .changed)
        #expect(backend.calls.dropFirst() == [.resetRequest(.email("alice@example.org")), .reset("new-secret", .signOut)])
        #expect(signIn.state == .choosing(SignInOptions(Self.passwordServer), nil))
    }

    /// With a `submit_url` the sheet asks for the code, submits it exactly as typed, and only an accepted code leads to
    /// the new password; a wrong code stays on the code screen with its notice.
    @Test(.timeLimit(.minutes(1))) func codeResetSubmitsTheCodeAsTypedBeforeTheNewPassword() async throws {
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
        _ = await awaitState(of: reset) { if case .enteringCode = $0 { true } else { false } }

        // Act
        reset.submit(code: "1234")
        let wrong = await awaitState(of: reset) { if case .enteringCode(_, .some) = $0 { true } else { false } }
        reset.submit(code: " 12 34 ")
        let accepted = await awaitState(of: reset) { if case .choosingPassword = $0 { true } else { false } }

        // Assert
        let session = PasswordResetSession(
            contact: .phone(PhoneNumber(country: "GB", number: "07700900000")), validation: Self.codeValidation,
            hosts: ValidationHosts(Self.passwordServer), interactiveSession: nil)
        #expect(wrong == .enteringCode(session, .wrongCode))
        #expect(accepted == .choosingPassword(session, nil))
        #expect(backend.calls.suffix(2) == [.resetCode("1234"), .resetCode(" 12 34 ")])
    }

    /// A reset before the link was followed stays on the new-password screen asking to follow it, with the kept
    /// session, so the next attempt needs no new link.
    @Test(.timeLimit(.minutes(1))) func resetBeforeTheLinkIsFollowedAsksToFollowItAndKeepsTheSession() async throws {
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
        _ = await awaitState(of: reset) { if case .choosingPassword = $0 { true } else { false } }

        // Act
        reset.reset(newPassword: "new-secret")
        let early = await awaitState(of: reset) { if case .choosingPassword(_, .some) = $0 { true } else { false } }
        reset.reset(newPassword: "new-secret", otherSessions: .keep)
        let finished = await awaitState(of: reset) { $0 == .changed }

        // Assert
        #expect(early == .choosingPassword(kept, .followTheLinkFirst))
        #expect(finished == .changed)
        #expect(backend.calls.filter { if case .resetRequest = $0 { true } else { false } }.count == 1)
    }

    /// Local problems never reach the server; the server's refusals land on the screen they concern.
    @Test(.timeLimit(.minutes(1))) func emptyFieldsAndRefusalsLandOnTheirScreens() async throws {
        // Arrange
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
        let unknown = await awaitState(of: reset) { $0 == .askingContact(.contactNotFound) }
        reset.request(email: "alice@example.org")
        _ = await awaitState(of: reset) { if case .choosingPassword = $0 { true } else { false } }
        reset.reset(newPassword: "")
        let noPassword = reset.state
        reset.reset(newPassword: "1")
        let weak = await awaitState(of: reset) { if case .choosingPassword(_, .weakPassword) = $0 { true } else { false } }

        // Assert
        #expect(empty == .askingContact(.contactEmpty))
        #expect(unknown == .askingContact(.contactNotFound))
        #expect(noPassword == .choosingPassword(Self.session(Self.linkValidation), .passwordEmpty))
        #expect(weak == .choosingPassword(Self.session(Self.linkValidation), .weakPassword))
        #expect(backend.calls.dropFirst().count == 3)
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
