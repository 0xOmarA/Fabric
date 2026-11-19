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

/// The owner's own case: a server that asks the person to confirm it is them before the first cross-signing upload (a
/// password, or a single sign-on for an SSO account). The identity's setup that starts by itself after sign-in parks
/// there, waiting for an answer nobody was asked for: the window said nothing, every Settings edit of the account's
/// security lane waited behind it, and Create Identity waited 60 seconds and refused. Now the window's foot and Settings'
/// This Mac row say the encryption setup needs the person, with Continue…, which asks for the password through the same
/// sheet Settings uses everywhere else and lets the setup finish; Create Identity answers it the same way. tuwunel asks
/// for nothing before the first upload, so the proxy answers that upload once with a password challenge.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct IdentitySetupWaitsForYouCapabilityTests {
    /// The cross-signing upload.
    static let upload = "/_matrix/client/v3/keys/device_signing/upload"

    /// The server's answer to the first upload: confirm it is you with your password (Matrix's interactive
    /// authentication, one flow of one stage).
    static let passwordChallenge = ReplacementResponse(
        status: 401, body: .json(["flows": [["stages": ["m.login.password"]]], "params": [:], "session": "capability-identity-setup"]))

    /// The setup parked for the password shows in the window's foot and in This Mac's row, each with Continue…; the foot's
    /// Continue… asks for the password, and once it is given the setup finishes: the identity is published, this Mac is
    /// verified by it, no browser page was opened, and the reminder goes.
    @Test func theWaitingSetupSaysSoAndContinueAsksForThePasswordAndFinishesIt() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.listener.addRule(.exactPath(Self.upload, method: .post), .replace(Self.passwordChallenge, forward: .never), times: 1)
            let mark = try await app.listener.logMark()
            _ = try await app.signIn(alice)
            try await app.settle("the identity setup waits for the password") {
                ((try? app.securityOverview()) ?? nil)?.identityPublishing == .waitingForYou(answerable: true)
            }
            try await app.settle("the foot says the setup needs Alice") { app.footBanner?.content.fix == .continueIdentitySetup }
            let row = CreateIdentityWaitsCapabilityTests.row(app)
            let banner = try #require(app.footBanner)
            let sentence = banner.content.sentence
            let actions = try app.session.settings.securityActions

            // Act
            await app.act { banner.link.performClick(nil) }
            try await app.answerPasswordStage(with: alice.password)
            try await app.settle("Continue… ending") { if case .finished = actions.state { true } else { false } }
            try await app.settle(identity: "this Mac verified by the identity it published") { $0 == .verified }
            try await app.settle("no reminder once the setup finished") { app.footBanner?.content.fix != .continueIdentitySetup }
            let uploads = try await app.listener.log(since: mark).filter { $0.method == "POST" && $0.path == Self.upload }
            let published = try await scenario.server.publishedKeys(of: alice.userID, device: try app.device, as: alice).master

            // Assert
            #expect(row.line == PrivacyCopy.identitySetupNeedsYou, "\(row)")
            #expect(row.button == .action(PrivacyCopy.continueIdentitySetup, .bootstrapCrossSigning), "\(row)")
            #expect(sentence == L10n.bannerIdentitySetupNeedsYou())
            #expect(actions.state == .finished(.bootstrapCrossSigning, .completed(.done)), "\(actions.state)")
            #expect(uploads.count == 2, "\(uploads.map(\.path))")
            #expect(published != nil)
            #expect(app.openedInBrowser.isEmpty, "\(app.openedInBrowser)")
        }
    }

    /// Create Identity pressed while the setup waits for the password asks for it at once, rather than waiting for the
    /// setup and giving up after `SecurityGateway.identityWait`, and the setup it answers is the one that publishes the
    /// identity: one identity, two uploads (the challenged one and the answered one), no second setup.
    @Test func createIdentityAnswersTheWaitingSetupInsteadOfWaiting() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.listener.addRule(.exactPath(Self.upload, method: .post), .replace(Self.passwordChallenge, forward: .never), times: 1)
            let mark = try await app.listener.logMark()
            _ = try await app.signIn(alice)
            try await app.settle("the identity setup waits for the password") {
                ((try? app.securityOverview()) ?? nil)?.identityPublishing == .waitingForYou(answerable: true)
            }
            let actions = try app.session.settings.securityActions

            // Act
            await app.act { actions.begin(.bootstrapCrossSigning) }
            try await app.answerPasswordStage(with: alice.password)
            try await app.settle("Create Identity ending") { if case .finished = actions.state { true } else { false } }
            try await app.settle(identity: "this Mac verified by the identity it published") { $0 == .verified }
            let uploads = try await app.listener.log(since: mark).filter { $0.method == "POST" && $0.path == Self.upload }

            // Assert
            #expect(actions.state == .finished(.bootstrapCrossSigning, .completed(.done)), "\(actions.state)")
            #expect(uploads.count == 2, "\(uploads.map(\.path))")
            #expect(try await scenario.server.publishedKeys(of: alice.userID, device: try app.device, as: alice).master != nil)
        }
    }
}
