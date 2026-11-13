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
        let all = HealthBanner.select(BannerFacts(session: .softLoggedOut, delivery: approval, connectivity: offline, identity: .verified, now: now))
        let agent = HealthBanner.select(BannerFacts(session: .active, delivery: approval, connectivity: offline, identity: .verified, now: now))
        let late = HealthBanner.select(BannerFacts(session: .active, delivery: .healthy, connectivity: offline, identity: .verified, now: now))
        let early = HealthBanner.select(BannerFacts(session: .active, delivery: .healthy, connectivity: justOffline, identity: .verified, now: now))
        let catchingUp = HealthBanner.select(
            BannerFacts(session: .active, delivery: .catchingUp(.serverPreparing), connectivity: .online, identity: .verified, now: now))
        let waiting = HealthBanner.select(
            BannerFacts(session: .credentialsUnavailable(.locked), delivery: .healthy, connectivity: .online, identity: .verified, now: now))

        // Assert
        #expect(all == .banner(.session(.softLoggedOut)))
        #expect(HealthBanner.session(.softLoggedOut).action == .reauthenticate)
        #expect(agent == .banner(.delivery(.loginItemNeedsApproval)))
        #expect(HealthBanner.delivery(.loginItemNeedsApproval).action == .openSettings(.notifications))
        #expect(late == .banner(.offline))
        #expect(early == .none)
        #expect(catchingUp == .none)
        #expect(waiting == .banner(.sealingKeyWaiting(.locked)))
        #expect(HealthBanner.sealingKeyWaiting(.locked).action == .none)
    }

    /// A session read of `interactionRequired` with no Keychain problem from custody (an account this process has not
    /// opened yet, as right after sign-in) shows no Keychain banner; the same reason reported by custody does, and so
    /// does a locked Keychain the session read alone.
    @Test func keychainBannerOnlyForAKeychainWait() {
        // Arrange
        let now = ManualClock().continuousInstant
        let notOpened = SessionPresentation.credentialsUnavailable(.interactionRequired)

        // Act
        let opening = HealthBanner.select(BannerFacts(session: notOpened, delivery: .healthy, connectivity: .online, identity: .verified, now: now))
        let custody = HealthBanner.select(
            BannerFacts(
                session: notOpened, delivery: .healthy, connectivity: .online, identity: .verified, now: now,
                problems: [.sealingKeyUnavailable(.interactionRequired)]))
        let locked = HealthBanner.select(
            BannerFacts(session: .credentialsUnavailable(.locked), delivery: .healthy, connectivity: .online, identity: .verified, now: now))
        let denied = HealthBanner.select(
            BannerFacts(session: .credentialsUnavailable(.denied), delivery: .healthy, connectivity: .online, identity: .verified, now: now))

        // Assert
        #expect(opening == .none)
        #expect(custody == .banner(.sealingKeyWaiting(.interactionRequired)))
        #expect(locked == .banner(.sealingKeyWaiting(.locked)))
        #expect(denied == .banner(.sealingKeyWaiting(.denied)))
    }
}
