import FabricCore
import FabricE2EE
import FabricPresentation
import FabricRuntime
import FabricStrings
import FabricUI
import Foundation
import Testing

/// Which encryption reminder the window's foot shows after first run (owner decision: a quiet reminder): Verify…
/// while this Mac is unverified, Set Up Recovery… once it is verified and recovery is missing, never for a guest, never
/// without an identity (the server or account has no cross-signing), never while unknown, and not again this launch once
/// closed.
struct EncryptionRemindersTests {
    /// The facts of an account whose identity reads `identity`, with `encryption` as the reminders read it.
    static func facts(_ identity: OwnIdentityState, _ encryption: EncryptionSetup?) -> BannerFacts {
        BannerFacts(session: .active, delivery: .healthy, connectivity: .online, identity: identity, now: .now, encryption: encryption)
    }

    /// The reminder each state calls for.
    @Test func eachStateCallsForItsReminderOrNone() throws {
        // Arrange
        let options = VerificationOptions(verifiers: [try DeviceId("PHONE")], recovery: .configured)
        let missing = EncryptionSetup(recovery: .loaded(.notConfigured))
        let configured = EncryptionSetup(recovery: .loaded(.configured))
        let cases: [(BannerFacts, HealthBanner?)] = [
            (Self.facts(.thisDeviceUnverified(options), configured), .thisMacUnverified),
            (Self.facts(.thisDeviceUnverified(options), missing), .thisMacUnverified),
            (Self.facts(.verified, missing), .recoveryNotSetUp),
            (Self.facts(.verified, configured), nil),
            (Self.facts(.verified, EncryptionSetup(recovery: .notLoaded)), nil),
            (Self.facts(.noIdentity, missing), nil),
            (Self.facts(.loading, missing), nil),
            (Self.facts(.thisDeviceUnverified(options), nil), nil),
            (Self.facts(.verified, nil), nil),
        ]

        for (facts, expected) in cases {
            // Act
            let lines = HealthBanner.tiers(facts).lines.filter { $0 == .thisMacUnverified || $0 == .recoveryNotSetUp }

            // Assert
            #expect(lines == [expected].compactMap { $0 }, "\(facts.identity) \(String(describing: facts.encryption))")
        }
    }

    /// A closed reminder stays closed while its fact holds, and each draws as the explained banner with its own words,
    /// a lock and its one fix, naming no secret.
    @Test func aReminderDrawsAsTheExplainedBannerAndStaysClosedOnceClosed() throws {
        // Arrange
        let facts = Self.facts(.verified, EncryptionSetup(recovery: .loaded(.notConfigured)))

        // Act
        let closed = HealthBanner.tiers(facts, dismissed: [.recoveryNotSetUp]).lines
        let recovery = try #require(NotificationsBannerContent.of(.recoveryNotSetUp))
        let verify = try #require(NotificationsBannerContent.of(.thisMacUnverified))

        // Assert
        #expect(!closed.contains(.recoveryNotSetUp))
        #expect(recovery.fix == .setUpRecovery)
        #expect(recovery.link == "Set Up Recovery…")
        #expect(verify.fix == .verifyThisMac)
        #expect(verify.link == "Verify…")
        #expect(verify.glyph == "\u{1F512}")
        #expect(BannerContent(.thisMacUnverified).button == .verifyThisMac)
        #expect(BannerContent(.recoveryNotSetUp).button == .setUpRecovery)
    }

    /// The identity's setup after sign-in waiting for the person's password or single sign-on, which Fabric can answer:
    /// the foot says so before any other encryption reminder, with Continue…, which answers it; Settings' This Mac row says
    /// the same with Continue…, Create Identity's action, which follows the waiting setup. When Fabric cannot answer
    /// what the server asks, the row says so with no button, and the foot shows no reminder that would only open it.
    @Test @MainActor func anIdentitySetupWaitingForThePersonSaysSoWithContinueOnlyWhenItCanBeAnswered() throws {
        // Arrange
        let waiting = EncryptionSetup(recovery: .loaded(.notConfigured), identitySetupWaitsForYou: true)
        let overview = { (answerable: Bool) in
            SecurityOverview(
                identity: .noIdentity, recovery: .loaded(.notConfigured), keyStorage: .noSecretStorage, flows: [],
                identityPublishing: .waitingForYou(answerable: answerable))
        }

        // Act
        let tiers = HealthBanner.tiers(Self.facts(.noIdentity, waiting))
        let foot = NotificationsBannerContent.of(.identitySetupNeedsYou)
        let answerable = EncryptionRows.thisMac(overview(true))
        let unanswerable = EncryptionRows.thisMac(overview(false))

        // Assert
        #expect(tiers.lines.first == .identitySetupNeedsYou, "\(tiers.lines)")
        #expect(HealthBanner.tiers(Self.facts(.noIdentity, EncryptionSetup(recovery: .loaded(.notConfigured)))).lines.isEmpty)
        #expect(foot?.fix == .continueIdentitySetup)
        #expect(foot?.sentence == L10n.bannerIdentitySetupNeedsYou())
        #expect(BannerContent(.identitySetupNeedsYou).button == .continueIdentitySetup)
        #expect(answerable == EncryptionRow(line: PrivacyCopy.identitySetupNeedsYou, button: .action(PrivacyCopy.continueIdentitySetup, .bootstrapCrossSigning)))
        #expect(unanswerable == EncryptionRow(line: PrivacyCopy.identitySetupNeedsUnsupported))
    }
}
