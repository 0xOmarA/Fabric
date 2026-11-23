import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The alert of an account suspended or locked through the app as it ships (DESIGN 3.24.8; client-server-api "Account
/// locking"): when tuwunel's administrator locks the account, the app's next request is refused with `M_USER_LOCKED`
/// and the window says so once in Slack's one-button alert, with Contact Server Support… before OK only when the
/// homeserver publishes where support is (`/.well-known/matrix/support`), which opens the server support sheet.
///
/// Oracles: tuwunel's own lock (its admin API) and its refusal of the account's requests, the strong ones; the support
/// document is the identity server stand-in's (`IdentityServerStandIn`, the weaker oracle), since the test's server name
/// has no host of its own.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AccountRestrictionCapabilityTests {
    /// Locked on a server that publishes a support page: the alert names the lock and offers Contact Server Support…,
    /// which offers the page as a choice in the sheet. The page opens only after that choice.
    @Test func lockedAccountAlertOffersTheServersSupportPage() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let page = "https://help.capability.test/support"
            let (app, _) = try await scenario.launchAppWithIdentityServer(for: alice, supportPage: page)
            _ = try await app.signIn(alice)
            app.prompts.alertAnswer = .contactServerSupport

            // Act
            try await scenario.lock(alice)
            try await app.settle("the restriction alert") { !app.prompts.alerts.isEmpty }
            try await app.settle("the support sheet has the offered page") {
                guard case .serverSupport(let model)? = (try? app.window)?.form?.kind else {
                    return false
                }
                return model.listing?.pageURL?.absoluteString == page
            }
            let openedBeforeChoice = app.openedInBrowser
            let form = try #require(try app.window.form)
            if case .serverSupport(let model) = form.kind {
                model.openPage()
            }
            let alerts = app.prompts.alerts

            // Assert
            #expect(alerts.map(\.title) == ["Account Locked"])
            #expect(alerts.first?.buttons == [.contactServerSupport, .ok])
            #expect(alerts.first?.message.contains(alice.userID.rawValue) == true)
            #expect(openedBeforeChoice.isEmpty)
            #expect(app.openedInBrowser.map(\.absoluteString) == [page])
        }
    }

    /// Locked on a server that publishes no support document: the alert has OK alone, since Contact Server Support…
    /// would lead nowhere.
    @Test func lockedAccountAlertHasOKAloneWithoutASupportDocument() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let (app, _) = try await scenario.launchAppWithIdentityServer(for: alice, suggested: true)
            _ = try await app.signIn(alice)

            // Act
            try await scenario.lock(alice)
            try await app.settle("the restriction alert") { !app.prompts.alerts.isEmpty }
            let alerts = app.prompts.alerts

            // Assert
            #expect(alerts.map(\.title) == ["Account Locked"])
            #expect(alerts.first?.buttons == [.ok])
            #expect(app.openedInBrowser.isEmpty)
        }
    }
}
