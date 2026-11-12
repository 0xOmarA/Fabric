import FabricAppRole
import FabricCore
import FabricJSON
import FabricStrings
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

    /// The privacy policy the terms tests' stand-in asks the user to accept.
    static let privacy = StandInPolicy(id: "privacy_policy", version: "1.0", name: "Privacy Policy", url: "https://id.capability.test/terms/privacy-1.0.html")

    /// A server with terms (identity-service-api.md "Terms of service"): Other…'s check meets `M_TERMS_NOT_SIGNED` and
    /// shows "Terms of id.capability.test" with the policy. Not Now accepts nothing, posts nothing to `/terms` and
    /// writes no `m.identity_server`; Agree posts the policy's URL to the identity server, appends it to
    /// `m.accepted_terms` on tuwunel, and only then is the server used.
    @Test func termsSheetGatesTheIdentityServerUntilTheUserAgrees() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let (app, identity) = try await scenario.launchAppWithIdentityServer(for: alice, policies: [Self.privacy])
            _ = try await app.signIn(alice)
            let form = try await app.openServerSettings()
            try await app.settle("the identity server section") { form.facts.identityServer != nil }

            // Act
            await app.perform(.identityServer(.choose(.other)), on: form)
            await app.perform(.identityServer(.use(identity.base.absoluteString)), on: form)
            try await app.settle("the terms sheet") { form.termsSheet != nil }
            let asked = form.termsSheet
            await app.perform(.identityServer(.declineTerms), on: form)
            try await app.settle("the declined check") { form.identityServerSheet != .checking }
            let declined = form.identityServerSheet
            let choiceAfterDeclining = try await scenario.accountData("m.identity_server", of: alice)
            let termsAfterDeclining = try await scenario.accountData("m.accepted_terms", of: alice)
            let postedAfterDeclining = identity.requests.filter { $0 == "POST /_matrix/identity/v2/terms" }
            await app.perform(.identityServer(.use(identity.base.absoluteString)), on: form)
            try await app.settle("the terms sheet again") { form.termsSheet != nil }
            await app.perform(.identityServer(.agreeTerms), on: form)
            try await app.settle("the server in use") { form.facts.identityServer?.current == .server("id.capability.test") }
            let accepted = try await scenario.accountData("m.accepted_terms", of: alice)
            let chosen = try await scenario.accountData("m.identity_server", of: alice)

            // Assert
            #expect(asked == IdentityTermsShown(server: "id.capability.test", policies: [IdentityTermsPolicyShown(name: "Privacy Policy", url: URL(string: Self.privacy.url))]))
            #expect(declined == .entering(problem: L10n.identityServerTermsNotAccepted(server: "id.capability.test")))
            #expect(choiceAfterDeclining == nil)
            #expect(termsAfterDeclining == nil)
            #expect(postedAfterDeclining.isEmpty)
            #expect(accepted == ["accepted": [.string(Self.privacy.url)]])
            #expect(identity.accepted[alice.userID.rawValue] == [Self.privacy.url])
            #expect(chosen == ["base_url": .string("https://id.capability.test")])
            #expect(form.termsSheet == nil)
            #expect(form.facts.identityServer?.termsMissing == false)
        }
    }

    /// A server chosen in another client whose terms the user never accepted: Server Settings say so and offer Accept
    /// Terms… (reading the server's terms needs no token, so nothing registers for showing it); Agree records the policy
    /// at the identity server and in `m.accepted_terms` on tuwunel, and the line goes.
    @Test func acceptTermsInServerSettingsRecordsTheMissingPolicy() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let (app, identity) = try await scenario.launchAppWithIdentityServer(for: alice, policies: [Self.privacy])
            try await scenario.setAccountData("m.identity_server", to: ["base_url": .string("https://id.capability.test")], of: alice)
            _ = try await app.signIn(alice)
            let form = try await app.openServerSettings()
            try await app.settle("the missing terms") { form.facts.identityServer?.termsMissing == true }
            let sentForShowing = identity.requests

            // Act
            await app.perform(.identityServer(.acceptTerms), on: form)
            try await app.settle("the terms sheet") { form.termsSheet != nil }
            await app.perform(.identityServer(.agreeTerms), on: form)
            try await app.settle("the terms accepted") { form.facts.identityServer?.termsMissing == false }
            let accepted = try await scenario.accountData("m.accepted_terms", of: alice)

            // Assert
            #expect(sentForShowing == ["GET /_matrix/identity/v2/terms"])
            #expect(accepted == ["accepted": [.string(Self.privacy.url)]])
            #expect(identity.accepted[alice.userID.rawValue] == [Self.privacy.url])
        }
    }
}
