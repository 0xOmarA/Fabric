import AppKit
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricStrings
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The owner's own case, as tonight's build shows it to him: he signs in through Google on his company's server and has
/// no password, and the identity setup that starts by itself after sign-in waits for him when the server asks him to
/// confirm it is him before the first cross-signing upload. The window's foot then says the encryption setup needs him,
/// with Continue…; for his account that Continue… must lead through the server's single sign-on page, never a password.
///
/// tuwunel with the stand-in Google and no password login (`SingleSignOnAccount`), Ada signed in through Google. tuwunel
/// asks nothing before a first upload, so the proxy answers the app's first upload with Ada's own single sign-on
/// challenge as tuwunel writes it (one flow, `m.login.sso`, a session tuwunel can complete); the page Continue in
/// Browser hands the browser is recorded by the test copy and opens nothing; the stand-in browser finishes it as Ada at
/// tuwunel and Google; Done sends the upload again, which tuwunel takes: the one accepted upload is the one after Done.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct IdentitySetupThroughSingleSignOnCapabilityTests {
    /// The cross-signing upload.
    static let upload = "/_matrix/client/v3/keys/device_signing/upload"

    /// Whether Continue… ended as a press that worked: the followed setup's success, or the identity found published.
    static func succeeded(_ state: SecurityActionState) -> Bool {
        guard case .finished(.bootstrapCrossSigning, let result) = state else {
            return false
        }
        return result == .identityOperationEnded(.succeeded) || result == .completed(.done)
    }

    /// The setup parked for Ada's single sign-on shows Continue… in the window's foot, answerable; Continue… asks through
    /// the sheet's single sign-on step (no password), the page is tuwunel's fallback page handed to the browser and opened
    /// nowhere, it completes at tuwunel through Google, and after Done the setup finishes: the identity is published, this
    /// Mac is verified by it, and the reminder goes.
    @Test func theWaitingEncryptionSetupsContinueCompletesThroughSingleSignOn() async throws {
        let google = try await StandInIdentityProvider.shared()
        try await CapabilityScenario.run(configuration: try await SingleSignOnAccount.configuration(google)) { scenario in
            // Arrange
            let ada = try await SingleSignOnAccount.person(google, on: scenario)
            let phone = try await SingleSignOnAccount.signInElsewhere(ada, on: scenario)
            let challenge = try await SingleSignOnAccount.challenge(of: phone, on: scenario)
            let sheet = TestSheet()
            let app = try await scenario.launchApp(sheet: sheet)
            _ = try await app.listener.addRule(.exactPath(Self.upload, method: .post), .replace(challenge, forward: .never), times: 1)
            let mark = try await app.listener.logMark()
            _ = try await app.signInThroughGoogle(ada, sheet: sheet)
            try await app.settle("the identity setup waits for Ada") {
                ((try? app.securityOverview()) ?? nil)?.identityPublishing == .waitingForYou(answerable: true)
            }
            try await app.settle("the foot says the setup needs Ada") { app.footBanner?.content.fix == .continueIdentitySetup }
            let banner = try #require(app.footBanner)
            let actions = try app.session.settings.securityActions

            // Act
            await app.act { banner.link.performClick(nil) }
            let confirmed = try await app.confirmThroughSingleSignOn(as: ada)
            try await app.settle("Continue… ending") { if case .finished = actions.state { true } else { false } }
            try await app.settle(identity: "this Mac verified by the identity it published") { $0 == .verified }
            try await app.settle("no reminder once the setup finished") { app.footBanner?.content.fix != .continueIdentitySetup }
            let uploads = try await app.listener.log(since: mark).filter { $0.method == "POST" && $0.path == Self.upload }
            let afterDone = try await app.listener.log(since: confirmed.doneMark).filter { $0.method == "POST" && $0.path == Self.upload }
            let published = try await scenario.server.publishedKeys(of: phone.userID, device: try app.device, as: phone).master

            // Assert
            confirmed.expectCompletedThroughTheFallbackPage()
            #expect(Self.succeeded(actions.state), "\(actions.state)")
            #expect(uploads.count == 2, "\(uploads.map(\.path))")
            #expect(afterDone.map(\.status) == [200], "the upload tuwunel took is the one Done sent: \(afterDone.map(\.status))")
            #expect(published != nil)
        }
    }
}
