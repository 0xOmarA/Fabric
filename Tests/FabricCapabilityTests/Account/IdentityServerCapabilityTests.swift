import FabricAppRole
import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The identity server through the app as it ships (requirement 6; DESIGN 3.24.4; client-server-api "Identity server
/// account data"; identity-service-api.md): Settings › Accounts › Server Settings shows the account's identity server
/// from its account data and its homeserver's suggestion, checks a server before using it, writes the choice to
/// `m.identity_server` and follows a choice made in another client.
///
/// Oracles: tuwunel's account data for the choice (the strong one), and `IdentityServerStandIn` for what reached the
/// identity server (the weaker one: written beside the code from the same specification, so it can share a
/// misreading). The stand-in asks tuwunel whose OpenID token a registration carries, so a registration it accepted was
/// made with a token tuwunel issued to the account. tuwunel's `m.3pid_changes` is rewritten to enabled on the app's
/// listener where a test needs the row (`launchAppWithIdentityServer`), and left as tuwunel sends it where a test shows
/// the row withheld.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct IdentityServerCapabilityTests {
    /// Alice's Server Settings show Ask when needed with the suggested server, and nothing is sent to the identity
    /// server for showing it. Other… refuses a plain http address without sending anything, then checks the stand-in
    /// (status, registration with an OpenID token tuwunel issued, `/hash_details`) and only then writes it to
    /// `m.identity_server` on tuwunel. None writes `"base_url": null`, and a server chosen in another client shows.
    @Test func serverSettingsChooseCheckAndTurnOffTheIdentityServerInAccountData() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let (app, identity) = try await scenario.launchAppWithIdentityServer(for: alice, suggested: true)
            _ = try await app.signIn(alice)
            let form = try await app.openServerSettings()
            try await app.settle("the identity server section") { form.facts.identityServer != nil }
            let shown = form.facts.identityServer
            let sentForShowing = identity.requests

            // Act
            await app.perform(.identityServer(.choose(.other)), on: form)
            let sheet = form.identityServerSheet
            await app.perform(.identityServer(.use("http://id.capability.test")), on: form)
            try await app.settle("the https refusal") { form.identityServerSheet != .checking }
            let refused = form.identityServerSheet
            let sentForRefusal = identity.requests
            await app.perform(.identityServer(.use(identity.base.absoluteString)), on: form)
            try await app.settle("the checked server in use") { form.facts.identityServer?.current == .server("id.capability.test") }
            let sheetAfterUse = form.identityServerSheet
            let written = try await scenario.accountData("m.identity_server", of: alice)
            await app.perform(.identityServer(.choose(.none)), on: form)
            try await app.settle("None") { form.facts.identityServer?.current == IdentityServerShown.none }
            let turnedOff = try await scenario.accountData("m.identity_server", of: alice)
            try await scenario.setAccountData("m.identity_server", to: ["base_url": .string("https://id.capability.test")], of: alice)
            try await app.settle("the server another client chose") { form.facts.identityServer?.current == .server("id.capability.test") }

            // Assert
            #expect(shown == IdentityServerFacts(current: .askWhenNeeded, suggestion: IdentityServerSuggestion(server: "id.capability.test", by: alice.userID.server.hostname)))
            #expect(sentForShowing.isEmpty)
            #expect(sheet == .entering(problem: nil))
            #expect(refused == .entering(problem: "Identity servers must use https."))
            #expect(sentForRefusal.isEmpty)
            #expect(sheetAfterUse == nil)
            #expect(Array(identity.requests.prefix(3)) == ["GET /_matrix/identity/v2", "POST /_matrix/identity/v2/account/register", "GET /_matrix/identity/v2/hash_details"])
            #expect(written == ["base_url": .string("https://id.capability.test")])
            #expect(turnedOff == ["base_url": .null])
        }
    }

    /// On tuwunel's own answer, which disables `m.3pid_changes` (its email sender is not configured), the account can
    /// neither be found by address nor have addresses bound, so Server Settings draw no identity server section, and
    /// nothing reaches any identity server.
    @Test func serverSettingsLeaveTheIdentityServerOutWhereTheServerForbidsAddressChanges() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let (app, identity) = try await scenario.launchAppWithIdentityServer(for: alice, suggested: true, threePidChanges: false)
            _ = try await app.signIn(alice)

            // Act
            let form = try await app.openServerSettings()
            let row = try app.session.settings.identityServer
            try await app.settle("the server's facts read") { row.offer != .unknown }

            // Assert
            #expect(row.offer == .notOffered)
            #expect(form.facts.identityServer == nil)
            #expect(identity.requests.isEmpty)
        }
    }
}
