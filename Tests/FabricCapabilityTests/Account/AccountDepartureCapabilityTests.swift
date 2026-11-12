import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Account Information's account-ending buttons and a guest's Create Account… through the app as it ships (DESIGN
/// 3.30.5, 3.22.11): each button is found on the composed form, pressed, its sheet answered as a person answers it, and
/// the effect read at tuwunel, never through Fabric's code.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AccountDepartureCapabilityTests {
    /// Alice has a second session (the device her registration made) besides the app's. Sign Out of All Devices… is
    /// drawn on tuwunel, a legacy server; pressing it opens the consent, and its destructive button signs every session
    /// out: tuwunel refuses the other device's token and every token the app used, the window returns to the sign-in,
    /// and Alice can still sign in with her password, so nothing was deactivated. No question went through the window's
    /// alerts: the sheet is the consent.
    @Test func signOutOfAllDevicesEndsEverySessionAtTuwunel() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let tokens = try await scenario.server.tokensSeen(through: app.listener)
            let otherBefore = try await scenario.server.whoami(token: alice.accessToken)
            let form = try await app.openAccountInformation()
            try await app.settle("Sign Out of All Devices… offered") { form.facts.signOutAll }
            await app.perform(.signOutAll, on: form)
            try await app.settle("the consent") { if case .asking = form.departureSheet { true } else { false } }
            let asked = form.departureSheet

            // Act
            await app.perform(.confirmDeparture(.signOutOfAllDevices, erase: false), on: form)
            let composition = app.composition
            try await app.settle("the sign-in after every session ended") { composition.window?.session == nil && composition.signIn != nil }

            // Assert
            let otherAfter = try await scenario.server.whoami(token: alice.accessToken)
            var standings: [CapabilityTokenStanding] = []
            for token in tokens {
                standings.append(try await scenario.server.whoami(token: token))
            }
            let login = try await scenario.server.passwordLogin(of: alice.userID, password: alice.password)
            guard case .asking(let facts)? = asked else {
                Issue.record("no consent: \(String(describing: asked))")
                return
            }
            #expect(facts.action == .signOutOfAllDevices)
            #expect(facts.user == alice.userID.rawValue)
            #expect(!facts.offersErasure)
            #expect(facts.keysAtRisk == nil)
            #expect(otherBefore == .valid)
            #expect(otherAfter == .refused(status: 401, errcode: "M_UNKNOWN_TOKEN"))
            #expect(!tokens.isEmpty)
            #expect(standings == Array(repeating: .refused(status: 401, errcode: "M_UNKNOWN_TOKEN"), count: tokens.count))
            #expect(login == .valid)
            #expect(app.prompts.confirmations.isEmpty)
        }
    }

    /// Deactivate Account… is drawn on tuwunel; its consent offers "Also erase my messages" only where the server takes
    /// it, and after Deactivate the server's password stage asks on the authentication sheet. Answered with Alice's
    /// password, tuwunel deactivates her: a password login is refused `M_USER_DEACTIVATED`, her other session's token is
    /// refused, Bob (nio) sees her leave the room they share, and the window returns to the sign-in.
    @Test func deactivateAccountAsksThePasswordAndDeactivatesAtTuwunel() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let form = try await app.openAccountInformation()
            try await app.settle("Deactivate Account… offered") { form.facts.deactivate }
            await app.perform(.deactivate, on: form)
            try await app.settle("the consent") { if case .asking = form.departureSheet { true } else { false } }
            guard case .asking(let facts) = form.departureSheet else {
                Issue.record("no consent")
                return
            }

            // Act
            await app.perform(.confirmDeparture(.deactivate, erase: false), on: form)
            try await app.answerPasswordStage(with: alice.password)
            let composition = app.composition
            try await app.settle("the sign-in after the deactivation") { composition.window?.session == nil && composition.signIn != nil }

            // Assert
            let login = try await scenario.server.passwordLogin(of: alice.userID, password: alice.password)
            let other = try await scenario.server.whoami(token: alice.accessToken)
            let membership = try await scenario.server.membership(of: alice.userID, in: room, as: bob.account)
            #expect(facts.action == .deactivate)
            #expect(facts.user == alice.userID.rawValue)
            #expect(login == .refused(status: 403, errcode: "M_USER_DEACTIVATED"))
            #expect(other == .refused(status: 401, errcode: "M_UNKNOWN_TOKEN"))
            #expect(membership?.string("membership") == "leave")
        }
    }

    /// A guest's Account Information draws Create Account…; it opens Create an Account, whose Continue runs the upgrade,
    /// the server's registration-token stage answered on the authentication sheet, and ends "Your account is ready."
    /// with the account a member in place.
    ///
    /// Weaker oracle: tuwunel refuses a guest's upgrade (EI T7), so the test's listener emulates the server's part
    /// (`emulateGuestUpgrade(.inPlace)`: it answers `/register` with the guest's own user and device and sets the
    /// chosen password through tuwunel's operator). What tuwunel then shows is real: the guest's user signs in with the
    /// password chosen in the sheet.
    @Test func createAccountUpgradesTheGuestInPlace() async throws {
        try await CapabilityScenario.run(configuration: ServerConfiguration(guests: .allowedWithOperator)) { scenario in
            // Arrange
            let app = try await scenario.launchApp()
            let session = try await app.signInAsGuest()
            let guest = session.surface.account.userId
            let tenant = scenario.server.tenant
            try await app.listener.emulateGuestUpgrade(
                .inPlace, oldToken: .kept, operator: try tenant.operatorAccount(), registrationToken: tenant.registrationToken)
            let form = try await app.openAccountInformation()
            try await app.settle("Create Account… offered") { form.facts.createAccount }
            let before = try await scenario.server.passwordLogin(of: guest, password: Self.chosen)
            await app.perform(.createAccount, on: form)
            try await app.settle("Create an Account") { form.upgradeSheet == .editing(problem: nil) }

            // Act
            await app.perform(.submitUpgrade(password: Self.chosen), on: form)
            let stages = try app.session.settings.stages
            try await app.settle("the registration token stage") { if case .asking = stages.state { true } else { false } }
            await app.act { stages.submitRegistrationToken(tenant.registrationToken) }
            try await app.settle("the account is ready") { form.upgradeSheet == .ready && !form.facts.account.isGuest }

            // Assert
            let after = try await scenario.server.passwordLogin(of: guest, password: Self.chosen)
            #expect(before != .valid)
            #expect(after == .valid)
            #expect(try app.session.surface.account.userId == guest)
        }
    }

    /// The password the guest chooses: it meets the specification's SHOULD.
    static let chosen = "Chosen-pw-1!"
}

extension CapabilityApp {
    /// Continues as a guest through the window's sign-in form, as its user would: the server's address, then Continue as
    /// Guest… with no name. Returns the shown session once the runtime owns the guest.
    func signInAsGuest() async throws -> AccountSession {
        let composition = composition
        let milestones = milestones
        try await settle("the sign-in form") { milestones.contains("firstFrame") && composition.signIn != nil }
        guard let form = composition.signIn else {
            throw CapabilityFailure.noSignInForm
        }
        let homeserver = listener.url.absoluteString
        await act { form.model.submitServer(homeserver) }
        try await settle("the server's sign-in methods") {
            if case .choosing = form.model.state { true } else { false }
        }
        await act { form.model.continueAsGuest(name: "") }
        try await settle("the guest's session") { composition.window?.session != nil }
        guard let session = composition.window?.session, let coordinator = composition.process?.runtime.coordinator else {
            throw CapabilityFailure.notSignedIn("\(form.model.state)")
        }
        let key = session.surface.account.key
        try await settle("the runtime owns the guest", untilAsync: { await coordinator.runtime(of: key) != nil })
        return session
    }
}
