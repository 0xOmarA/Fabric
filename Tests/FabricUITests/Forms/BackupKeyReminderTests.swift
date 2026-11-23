import FabricCore
import FabricE2EE
import FabricPresentation
import FabricRuntime
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The one account notice for messages this Mac cannot read yet (the owner's report of 2026-11-17 and the lead's decision):
/// a verified Mac of an account with key storage that does not hold the key backup's key says so once, along the window's
/// foot, with Restore from Recovery Key…, beside the existing "This Mac isn't verified" line; either can be closed, and a
/// closed one stays closed across launches until its state changes.
@MainActor
struct BackupKeyReminderTests {
    /// The facts of an account whose identity reads `identity` and whose keys read `keys`, recovery set up.
    static func facts(_ identity: OwnIdentityState = .verified, keys: CryptoConfigurationVerdict?) -> BannerFacts {
        BannerFacts(
            session: .active, delivery: .healthy, connectivity: .online, identity: identity, now: .now,
            encryption: keys.map { EncryptionSetup(recovery: .loaded(.configured), keys: $0) })
    }

    /// Only a verified Mac that lacks the backup's key shows the line, with its words and its one fix; a Mac that holds
    /// its keys, an unverified one (which shows "This Mac isn't verified") and an account still loading show none.
    @Test func aMacWithoutTheBackupsKeyShowsOneLineThatRestoresFromTheRecoveryKey() throws {
        // Arrange
        let options = VerificationOptions(verifiers: [try DeviceId("PHONE")], recovery: .configured)

        // Act
        let lacking = HealthBanner.tiers(Self.facts(keys: .backupKeyNotHeld)).lines
        let holding = HealthBanner.tiers(Self.facts(keys: .consistent)).lines
        let unverified = HealthBanner.tiers(Self.facts(.thisDeviceUnverified(options), keys: .backupKeyNotHeld)).lines
        let loading = HealthBanner.tiers(Self.facts(keys: nil)).lines
        let line = HealthLine.of(.backupKeyNotHere, wording: HealthWording(server: "example.org", user: "@you:example.org"))
        let banner = try #require(NotificationsBannerContent.of(.backupKeyNotHere))

        // Assert
        #expect(lacking == [.backupKeyNotHere])
        #expect(holding.isEmpty)
        #expect(unverified == [.thisMacUnverified])
        #expect(loading.isEmpty)
        #expect(line.text == "Your key backup may have the keys to messages this Mac can't read yet.")
        #expect(line.button?.title == "Restore from Recovery Key…")
        #expect(line.dismissal == .backupKeyNotHere)
        #expect(banner.fix == .restoreFromRecoveryKey)
        #expect(BannerContent(.backupKeyNotHere).button == .restoreFromRecoveryKey)
    }

    /// The person closes the line; the app is quit and opened again over the same preferences, and the line stays closed
    /// while this Mac still lacks the key, also while the account's state is still loading. Once the key came here the
    /// close is forgotten, so when this Mac lacks the key again (a new backup) the line shows again. Another account's close
    /// is its own. ("This Mac isn't verified" is closed for the launch only: the next test.)
    @Test func aClosedReminderStaysClosedAcrossLaunchesUntilItsStateChanges() throws {
        // Arrange
        let kept = MemoryClosedReminders()
        let first = HealthBannerModel(time: ManualTimeSource().timeSource, reminders: kept, account: "a")
        first.update(Self.facts(keys: .backupKeyNotHeld))
        let shownAtFirst = first.tiers.lines

        // Act
        first.dismiss(.backupKeyNotHere)
        let afterClose = first.tiers.lines
        let relaunched = HealthBannerModel(time: ManualTimeSource().timeSource, reminders: kept, account: "a")
        relaunched.update(Self.facts(keys: nil))
        relaunched.update(Self.facts(keys: .backupKeyNotHeld))
        let afterRelaunch = relaunched.tiers.lines
        let other = HealthBannerModel(time: ManualTimeSource().timeSource, reminders: kept, account: "b")
        other.update(Self.facts(keys: .backupKeyNotHeld))
        let otherAccount = other.tiers.lines
        relaunched.update(Self.facts(keys: .consistent))
        let forgotten = kept.closed(of: "a")
        relaunched.update(Self.facts(keys: .backupKeyNotHeld))
        let afterChange = relaunched.tiers.lines

        // Assert
        #expect(shownAtFirst == [.backupKeyNotHere])
        #expect(afterClose.isEmpty)
        #expect(afterRelaunch.isEmpty, "the closed line came back after a relaunch")
        #expect(otherAccount == [.backupKeyNotHere])
        #expect(forgotten.isEmpty, "the close was kept after the state changed")
        #expect(afterChange == [.backupKeyNotHere], "the line did not come back once the state changed again")
    }

    /// "This Mac isn't verified" closes for this launch only (the lead's decision of 2026-11-22, the owner's report 9): until
    /// the Mac is verified some people may not see what is sent from it, so after a relaunch the line is back, with words
    /// that say both what it cannot read and what others may not see; and nothing is written to keep it closed.
    @Test func aClosedUnverifiedMacLineComesBackAtTheNextLaunch() throws {
        // Arrange
        let kept = MemoryClosedReminders()
        let options = VerificationOptions(verifiers: [try DeviceId("PHONE")], recovery: .configured)
        let unverified = Self.facts(.thisDeviceUnverified(options), keys: .backupKeyNotHeld)
        let first = HealthBannerModel(time: ManualTimeSource().timeSource, reminders: kept, account: "a")
        first.update(unverified)

        // Act
        first.dismiss(.thisMacUnverified)
        let afterClose = first.tiers.lines
        let relaunched = HealthBannerModel(time: ManualTimeSource().timeSource, reminders: kept, account: "a")
        relaunched.update(unverified)
        let afterRelaunch = relaunched.tiers.lines
        let line = HealthLine.of(.thisMacUnverified, wording: HealthWording(server: "example.org", user: "@you:example.org"))

        // Assert
        #expect(afterClose.isEmpty)
        #expect(afterRelaunch == [.thisMacUnverified], "the closed line stayed closed after a relaunch")
        #expect(kept.closed(of: "a").isEmpty)
        #expect(line.text == "This Mac isn't verified, so it can't read your earlier encrypted messages, and some people won't see what you send from it.")
        #expect(line.wrapsFullText, "the foot gives both halves of the sentence room (the critic's A129)")
    }

    /// An account without key storage keeps one reminder at the foot, the existing one (Set Up Recovery… on a verified
    /// Mac, "This Mac isn't verified" on an unverified one): the offer of Import Keys… stands where the unreadable messages
    /// are, in the conversation's line and Why? (the lead's decision of 2026-11-18), and nothing at the foot offers the
    /// recovery key, which would restore from nothing.
    @Test func anAccountWithoutKeyStorageKeepsOneReminderAtTheFoot() throws {
        // Arrange
        let options = VerificationOptions(verifiers: [try DeviceId("PHONE")], recovery: .notConfigured)
        let none = EncryptionSetup(recovery: .loaded(.notConfigured))
        let verified = BannerFacts(session: .active, delivery: .healthy, connectivity: .online, identity: .verified, now: .now, encryption: none)
        let unverified = BannerFacts(
            session: .active, delivery: .healthy, connectivity: .online, identity: .thisDeviceUnverified(options), now: .now, encryption: none)

        // Act
        let verifiedLines = HealthBanner.tiers(verified).lines
        let unverifiedLines = HealthBanner.tiers(unverified).lines

        // Assert
        #expect(verifiedLines == [.recoveryNotSetUp])
        #expect(unverifiedLines == [.thisMacUnverified])
    }
}
