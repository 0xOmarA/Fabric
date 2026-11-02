import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The password page's name field through the production executor (`SignInModel` over `SignInFlows`, the request
/// coordinator and the URLSession transport, tuwunel behind the fault proxy; DESIGN 3.22.5 "Account field",
/// `user_identifier.yaml`). tuwunel keeps no third-party identifiers, so the spec's 403 for an unknown address or
/// number is the proxy's (weaker oracle, ES 4.2), while what Fabric put on the wire is read from the transport.
///
/// Every wait is on the sheet's own state changes, which the server's answers bring (docs/TESTING.md 2, "Waiting").
@Suite(.reservedServerSlots(1))
@MainActor
struct PhoneSignInIntegrationTests {
    /// The path of the sign-in endpoint.
    private static let login = "/_matrix/client/v3/login"

    /// Signs in with `user` and `password`, the proxy refusing the attempt with the spec's 403, and returns the notice.
    private static func refusedSignIn(_ model: SignInModel, user: String, password: String, proxy: FaultProxy) async throws -> SignInNotice? {
        try await proxy.addRule(
            .exactPath(login, method: .post),
            .replace(ReplacementResponse(status: 403, body: .json(["errcode": "M_FORBIDDEN", "error": "Invalid credentials"])), forward: .never),
            times: 1)
        model.signIn(user: user, password: password)
        let end = await untilState(of: model) { if case .working = $0 { false } else { true } }
        guard case .choosing(_, let notice) = end else {
            return nil
        }
        return notice
    }

    /// On a Mac set to the United States an email address sends `m.id.thirdparty`, a national number `m.id.phone` with
    /// country "US" and, once the pop-up says France, "FR"; "+44 7700 900123" sends country "US" and the number as typed;
    /// "12345" sends `m.id.phone` and its refusal carries the user-name hint, while "@12345:example.org" sends `m.id.user`.
    @Test func eachEntryOfThePasswordPageSendsItsIdentifierAndTheDigitsOnlyRefusalCarriesTheHint() async throws {
        try await LoginEnvironment.with(variant: InstanceVariant(suite: "n10-phone")) { @MainActor env in
            // Arrange
            let model = SignInModel(
                backend: env.flows, accounts: NoSessionCompletion(), deviceName: nil, time: ManualTimeSource().timeSource,
                region: PhoneRegion(code: "US"))
            model.submitServer(env.homeserver.baseText)
            _ = await untilState(of: model) { if case .discovering = $0 { false } else { true } }
            let serverName = try #require(env.homeserver.url.host()).appending(env.homeserver.url.port.map { ":\($0)" } ?? "")
            var notices: [SignInNotice?] = []

            // Act
            for entry in ["alice@example.org", "07700 900123", "+44 7700 900123", "12345", "@12345:example.org"] {
                notices.append(try await Self.refusedSignIn(model, user: entry, password: "wrong", proxy: env.proxy))
            }
            model.phoneRegion = PhoneRegion(code: "FR")
            notices.append(try await Self.refusedSignIn(model, user: "07700 900123", password: "wrong", proxy: env.proxy))

            // Assert
            let bodies = try env.sent.bodies(.post, path: Self.login).map { try JSONDocument.parse($0).root }
            let identifiers = try bodies.map { try $0.decode(UserIdentifier.self, at: "identifier") }
            let wire = try bodies.map { try $0.member("identifier").decode(String.self, at: "type") }
            #expect(
                identifiers == [
                    .thirdParty(medium: "email", address: "alice@example.org", extensions: JSONObject()),
                    .phone(country: "US", phone: "07700 900123", extensions: JSONObject()),
                    .phone(country: "US", phone: "+44 7700 900123", extensions: JSONObject()),
                    .phone(country: "US", phone: "12345", extensions: JSONObject()),
                    .user("@12345:example.org"),
                    .phone(country: "FR", phone: "07700 900123", extensions: JSONObject()),
                ])
            #expect(wire == ["m.id.thirdparty", "m.id.phone", "m.id.phone", "m.id.phone", "m.id.user", "m.id.phone"])
            #expect(
                notices == [
                    .wrongCredentials, .wrongCredentials, .wrongCredentials,
                    .wrongCredentialsForNumber(UserNameHint(entry: "12345", serverName: serverName)), .wrongCredentials, .wrongCredentials,
                ])
        }
    }
}

/// An account completion the scenarios never reach: no session is issued.
private struct NoSessionCompletion: AccountCompleting {
    /// Records the unexpected session and refuses it.
    func complete(_ grant: AccountGrant) async throws(AccountCreationFailure) -> AccountKey {
        Issue.record("a session was issued: \(grant)")
        throw .identifiers
    }
}
