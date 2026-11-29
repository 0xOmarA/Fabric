import FabricCore
import FabricE2EE
import FabricPresentation
import FabricRuntime
import FabricTestTime
import Testing

/// The one banner (ES 1.8.11): the most severe problem with its one action; catching up is never a banner, and the
/// offline banner waits 3 s.
@Suite
struct HealthBannerTests {
    /// With a soft logout, an agent needing approval and the network gone for 10 s, the session banner shows with
    /// re-authentication; without the soft logout the agent's banner opens the notifications pane; without both, the
    /// offline banner shows only once 3 s have passed; catching up alone shows nothing.
    @Test func mostSevereProblemWinsAndCatchingUpIsNoBanner() {
        // Arrange
        let now = ManualClock().continuousInstant
        let offline = ConnectivityFact.offline(since: now.advanced(by: .seconds(-10)))
        let justOffline = ConnectivityFact.offline(since: now.advanced(by: .seconds(-1)))
        let approval = DeliveryHealth.degraded(.loginItemNeedsApproval)

        // Act
        let all = HealthBanner.select(BannerFacts(session: .softLoggedOut(.serverRequested), delivery: approval, connectivity: offline, identity: .verified, now: now))
        let agent = HealthBanner.select(BannerFacts(session: .active, delivery: approval, connectivity: offline, identity: .verified, now: now))
        let late = HealthBanner.select(BannerFacts(session: .active, delivery: .healthy, connectivity: offline, identity: .verified, now: now))
        let early = HealthBanner.select(BannerFacts(session: .active, delivery: .healthy, connectivity: justOffline, identity: .verified, now: now))
        let catchingUp = HealthBanner.select(
            BannerFacts(session: .active, delivery: .catchingUp(.serverPreparing), connectivity: .online, identity: .verified, now: now))
        let waiting = HealthBanner.select(
            BannerFacts(session: .credentialsUnavailable(.locked), delivery: .healthy, connectivity: .online, identity: .verified, now: now))

        // Assert
        #expect(all == .banner(.session(.softLoggedOut(.serverRequested))))
        #expect(HealthBanner.session(.softLoggedOut(.serverRequested)).action == .reauthenticate)
        #expect(agent == .banner(.delivery(.loginItemNeedsApproval)))
        #expect(HealthBanner.delivery(.loginItemNeedsApproval).action == .openSettings(.notifications))
        #expect(late == .banner(.offline))
        #expect(early == .none)
        #expect(catchingUp == .none)
        #expect(waiting == .banner(.sealingKeyWaiting(.locked)))
        #expect(HealthBanner.sealingKeyWaiting(.locked).action == .none)
    }

    /// A store that is only busy while the account opens (a lock held a few seconds at launch) is the opening wait's,
    /// not the storage line's: "Fabric is opening this account." shows, never "cannot write to its storage" for a lock
    /// that clears in seconds; once the opening wait ends the storage line shows, and a full disk shows at once (N28L-26).
    @Test func aBusyStoreWhileTheAccountOpensIsTheOpeningWait() {
        // Arrange
        let now = ManualClock().continuousInstant
        let notOpened = SessionPresentation.credentialsUnavailable(.interactionRequired)
        let facts = { (opening: Bool, problem: StorageProblem) in
            BannerFacts(
                session: notOpened, delivery: .healthy, connectivity: .online, identity: .verified, now: now, problems: [.storageUnavailable(problem)],
                opening: opening)
        }

        // Act
        let whileOpening = HealthBanner.select(facts(true, .unavailable))
        let linesWhileOpening = HealthBanner.tiers(facts(true, .unavailable)).lines
        let afterOpening = HealthBanner.select(facts(false, .unavailable))
        let fullWhileOpening = HealthBanner.select(facts(true, .full))

        // Assert
        #expect(whileOpening == .banner(.openingAccount), "\(whileOpening)")
        #expect(!linesWhileOpening.contains(.storage(.unavailable(.unavailable))), "\(linesWhileOpening)")
        #expect(afterOpening == .banner(.storage(.unavailable(.unavailable))), "\(afterOpening)")
        #expect(fullWhileOpening == .banner(.storage(.unavailable(.full))), "\(fullWhileOpening)")
    }

    /// A session read of `interactionRequired` with no Keychain problem from custody (an account this process has not
    /// opened yet, as right after sign-in) is the opening wait: once the window shows it, it is "opening the account" as a
    /// waiting line, never the Keychain, and before that nothing. The same reason reported by custody shows the Keychain
    /// wait, and so does a locked or refused Keychain the session read alone.
    @Test func accountStillOpeningShowsItsOpeningStatus() {
        // Arrange
        let now = ManualClock().continuousInstant
        let notOpened = SessionPresentation.credentialsUnavailable(.interactionRequired)

        // Act
        let waits = HealthBanner.waitsForOpening(notOpened)
        let notYetShown = HealthBanner.select(BannerFacts(session: notOpened, delivery: .healthy, connectivity: .online, identity: .verified, now: now))
        let openingFacts = BannerFacts(session: notOpened, delivery: .healthy, connectivity: .online, identity: .verified, now: now, opening: waits)
        let custodyFacts = BannerFacts(
            session: notOpened, delivery: .healthy, connectivity: .online, identity: .verified, now: now,
            problems: [.sealingKeyUnavailable(.interactionRequired)], opening: waits)
        let opening = HealthBanner.select(openingFacts)
        let openingTiers = HealthBanner.tiers(openingFacts)
        let custody = HealthBanner.select(custodyFacts)
        let custodyTiers = HealthBanner.tiers(custodyFacts)
        let locked = HealthBanner.select(
            BannerFacts(session: .credentialsUnavailable(.locked), delivery: .healthy, connectivity: .online, identity: .verified, now: now))
        let denied = HealthBanner.select(
            BannerFacts(session: .credentialsUnavailable(.denied), delivery: .healthy, connectivity: .online, identity: .verified, now: now))

        // Assert
        #expect(waits)
        #expect(!HealthBanner.waitsForOpening(.credentialsUnavailable(.locked)) && !HealthBanner.waitsForOpening(.active))
        #expect(notYetShown == .none)
        #expect(opening == .banner(.openingAccount))
        #expect(openingTiers.lines == [.openingAccount] && openingTiers.card == nil)
        #expect(custodyTiers.lines == [.sealingKeyWaiting(.interactionRequired)])
        #expect(custody == .banner(.sealingKeyWaiting(.interactionRequired)))
        #expect(locked == .banner(.sealingKeyWaiting(.locked)))
        #expect(denied == .banner(.sealingKeyWaiting(.denied)))
    }
}
