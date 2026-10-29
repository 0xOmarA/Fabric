import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricRuntime
import FabricTestScratchTesting
import FabricWork
import Testing

/// Binding an email address or phone number at the account's identity server (identity-service-api.md "Establishing
/// associations"; `administrative_contact.yaml` `bind3PID`, `unbind3pidFromAccount`; EI 1.37): validated at the identity
/// server through the account's identity session, then bound through the homeserver by the `account.administrativeContact`
/// intent, which takes the identity server and its token from the session. Over the production session, the owner's
/// account-operation kinds and the intent engine on a manual clock, with an identity server double.
@Suite(.scratchDirectory)
struct ThreePidBindingTests {
    /// The email's validation session is opened at the identity server with the session's token; the bind sent through
    /// the homeserver carries that server's sid, the client secret, the server's name and its token, which the intent's
    /// payload never holds.
    @Test func bindingAnEmailValidatesWithTheIdentityServerThenBindsThroughTheHomeserver() async throws {
        // Arrange
        let unit = try await IdentitySessionUnit.make()
        try await unit.setGlobal("m.identity_server", content: "{\"base_url\":\"https://id.example.org\"}")
        let validation = IdentityValidation(identity: unit.session)
        let opened = try await validation.requestEmail("alice@example.org", interaction: .none, trace: TraceID.random())
        let confirmed = try await validation.submit(IdentityServerDouble.validationCode, for: opened, interaction: .none, trace: TraceID.random())

        // Act
        let intent = try await unit.runContactOperation(.bind(opened.binding))
        let reason = try await unit.terminalReason(of: intent)

        // Assert
        let request = try #require(unit.server.requests.first { $0.operation == .identityEmailRequestTokenV2 })
        let bind = try #require(unit.server.requests.first { $0.operation == .bind3PID })
        let body = try Bind3PIDRequest(json: try JSONDocument.parse(Array(bind.body.utf8)).root)
        #expect(confirmed)
        #expect(request.credential == .token(IdentityAccessToken("id-token-1")))
        #expect(try JSONDocument.parse(Array(request.body.utf8)).root.decode(String.self, at: "email") == "alice@example.org")
        #expect(opened.server == (try IdentityServerURL(validating: "https://id.example.org")))
        #expect(body.sid == "is-sid-1")
        #expect(body.clientSecret == opened.contact.clientSecret)
        #expect(body.idServer == "id.example.org")
        #expect(body.idAccessToken == IdentityAccessToken("id-token-1"))
        #expect(reason == nil)
        #expect(!String(decoding: AdministrativeContactOperation.bind(opened.binding).jsonValue().encoded(), as: UTF8.self).contains("id-token"))
    }

    /// A phone number's code is submitted to the identity server exactly as the user typed it, spaces and dash included,
    /// and a code the server does not accept reads as not confirmed.
    @Test func bindingAPhoneSubmitsTheCodeUnchanged() async throws {
        // Arrange
        let unit = try await IdentitySessionUnit.make()
        try await unit.setGlobal("m.identity_server", content: "{\"base_url\":\"https://id.example.org\"}")
        let validation = IdentityValidation(identity: unit.session)
        let opened = try await validation.requestPhone(PhoneNumber(country: "GB", number: "07700 900000"), interaction: .none, trace: TraceID.random())

        // Act
        let wrong = try await validation.submit("0042-a", for: opened, interaction: .none, trace: TraceID.random())
        let right = try await validation.submit(IdentityServerDouble.validationCode, for: opened, interaction: .none, trace: TraceID.random())

        // Assert
        let submits = unit.server.requests.filter { $0.operation == .identityMsisdnSubmitTokenPostV2 }
        let codes = try submits.map { try JSONDocument.parse(Array($0.body.utf8)).root.decode(String.self, at: "token") }
        let request = try #require(unit.server.requests.first { $0.operation == .identityMsisdnRequestTokenV2 })
        #expect(!wrong)
        #expect(right)
        #expect(codes == ["0042-a", IdentityServerDouble.validationCode])
        #expect(try JSONDocument.parse(Array(request.body.utf8)).root.decode(String.self, at: "phone_number") == "07700 900000")
        #expect(opened.medium == .msisdn)
    }

    /// The sheet's Resend asks the identity server again with the same client secret and a `send_attempt` one higher,
    /// so the server keeps one session and sends one more message; the session it answers is the one the bind uses.
    @Test func resendKeepsTheClientSecretAndRaisesTheAttempt() async throws {
        // Arrange
        let unit = try await IdentitySessionUnit.make()
        try await unit.setGlobal("m.identity_server", content: "{\"base_url\":\"https://id.example.org\"}")
        let validation = IdentityValidation(identity: unit.session)
        let opened = try await validation.requestEmail("alice@example.org", interaction: .none, trace: TraceID.random())

        // Act
        let resent = try await validation.resend(opened, interaction: .none, trace: TraceID.random())
        let again = try await validation.resend(resent, interaction: .none, trace: TraceID.random())

        // Assert
        let bodies = try unit.server.requests.filter { $0.operation == .identityEmailRequestTokenV2 }.map {
            try IdentityRequestEmailValidation(json: try JSONDocument.parse(Array($0.body.utf8)).root)
        }
        #expect(bodies.map(\.sendAttempt) == [1, 2, 3])
        #expect(Set(bodies.map(\.clientSecret)) == [opened.contact.clientSecret])
        #expect(bodies.map(\.email) == ["alice@example.org", "alice@example.org", "alice@example.org"])
        #expect(again.contact.clientSecret == opened.contact.clientSecret)
        #expect(again.sendAttempt == 3)
        #expect(again.target == .email("alice@example.org"))
    }

    /// With the identity server turned off, or moved to another server after the address was validated, the bind sends
    /// nothing to the homeserver and ends with the refusal's code.
    @Test func bindIsRefusedWhenIdentityServerDisabledOrChanged() async throws {
        // Arrange
        let disabled = try await IdentitySessionUnit.make()
        let moved = try await IdentitySessionUnit.make()
        let validated = IdentityServerBinding(
            contact: ValidatedContact(sid: "is-sid-9", clientSecret: "secret"), server: try IdentityServerURL(validating: "https://id.example.org"))
        try await disabled.setGlobal("m.identity_server", content: #"{"base_url":null}"#)
        try await moved.setGlobal("m.identity_server", content: "{\"base_url\":\"https://other.example.org\"}")

        // Act
        let off = try await disabled.terminalReason(of: try await disabled.runContactOperation(.bind(validated)))
        let changed = try await moved.terminalReason(of: try await moved.runContactOperation(.bind(validated)))

        // Assert
        #expect(off == .rejected(try ErrorCode(IdentityRefusal.identityServerOff)))
        #expect(changed == .rejected(try ErrorCode(IdentityRefusal.identityServerChanged)))
        #expect(!disabled.server.requests.contains { $0.operation == .bind3PID })
        #expect(!moved.server.requests.contains { $0.operation == .bind3PID })
        #expect(disabled.server.requests.isEmpty)
    }

    /// An unbind names the identity server it is given in `id_server` and needs no identity session, so it works with
    /// the identity server turned off; without a server it leaves `id_server` out for the homeserver to choose.
    @Test func unbindSendsTheIdServer() async throws {
        // Arrange
        let unit = try await IdentitySessionUnit.make()
        try await unit.setGlobal("m.identity_server", content: #"{"base_url":null}"#)

        // Act
        _ = try await unit.runContactOperation(.unbind(medium: .email, address: "alice@example.org", identityServer: .named("id.example.org")))
        _ = try await unit.runContactOperation(.unbind(medium: .msisdn, address: "447700900000", identityServer: .remembered))

        // Assert
        let bodies = try unit.server.requests.filter { $0.operation == .unbind3pidFromAccount }.map {
            try Unbind3pidFromAccountRequest(json: try JSONDocument.parse(Array($0.body.utf8)).root)
        }
        #expect(
            bodies == [
                Unbind3pidFromAccountRequest(idServer: "id.example.org", medium: .email, address: "alice@example.org"),
                Unbind3pidFromAccountRequest(medium: .msisdn, address: "447700900000"),
            ])
        #expect(unit.server.requests.allSatisfy { $0.server == "homeserver" })
    }
}
