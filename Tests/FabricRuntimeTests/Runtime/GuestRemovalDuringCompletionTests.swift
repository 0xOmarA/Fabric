import FabricAPI
import FabricAccount
import FabricCore
import FabricRuntime
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// PLAN W12.4 build note (a): `GuestRemoval` never resolves a creation still running in this process, a `replacingGuest`
/// completion that Add Account started included; Remove is unavailable while such a completion runs (EI 1.9, 1.36).
@Suite(.scratchDirectory)
struct GuestRemovalDuringCompletionTests {
    /// A member sign-in of a stored guest's user, completed as `replacingGuest` through the production `GrantCompletion`,
    /// is held in its custody check right after its binding transaction (`creation.afterBinding`): the guest's removal
    /// confirmation and the removal itself answer unavailable, and once the Keychain answers the creation completes, its
    /// row `active` replacing the guest and the guest `retired(.replacedAtUpgrade)`.
    @Test
    func aGuestCannotBeRemovedWhileItsReplacingSignInIsHeldAfterItsBinding() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(time: time.timeSource)
        let creation = AccountCreation(stores: AppStoreCreation(environment: unit.environment), recovery: unit.environment.creationRecovery)
        let guest = try await creation.create(for: .guest(try Self.guestSession(), .serverDefault))
        let completion = GrantCompletion(creation: creation, registry: unit.registry, queue: unit.environment.guestUpgrades)
        let removal = try unit.processRuntime().guestRemoval()
        unit.keychain.holdReads()
        let member = try Self.memberSession()
        let signIn = time.activity.root("test.signIn") { () async -> Result<AccountKey, AccountCreationFailure> in
            do throws(AccountCreationFailure) {
                return .success(try await completion.complete(.member(member)))
            } catch {
                return .failure(error)
            }
        }
        await unit.keychain.waitForHeldRead()

        // Act
        let offered = await removal.confirmation(of: guest)
        let removed = await removal.remove(guest, consent: DestructiveConsent(confirming: .account(guest)), leaveConversations: true)
        unit.keychain.openReads()
        let created = try await signIn.value.get()
        let rows = try await unit.registry.accounts()

        // Assert
        #expect(offered == .unavailable)
        #expect(removed == .unavailable)
        #expect(rows.first { $0.key == created }?.stage == .active)
        #expect(rows.first { $0.key == created }?.replaces == .replacing(guest))
        #expect(rows.first { $0.key == guest }?.stage == .retired(.replacedAtUpgrade))
    }

    /// The homeserver both sessions name.
    private static func homeserver() throws -> HomeserverURL {
        try HomeserverURL(validating: "https://silent.invalid")
    }

    /// The guest's session as `kind=guest` registration issues it.
    private static func guestSession() throws -> GuestSession {
        GuestSession(
            homeserver: try homeserver(), userId: try UserId("@guest42:fabric.test"), deviceId: try DeviceId("GUESTDEV"),
            tokens: IssuedTokens(access: AccessToken("guest-token"), refresh: .notIssued, lifetime: .unstated, issuedAt: .unknown(.notReportedByServer)))
    }

    /// A password sign-in as the guest's user on a new device.
    private static func memberSession() throws -> SignedInSession {
        SignedInSession(
            homeserver: try homeserver(), userId: try UserId("@guest42:fabric.test"), deviceId: try DeviceId("MEMBERDEV"), api: .legacy,
            tokens: IssuedTokens(access: AccessToken("member-token"), refresh: .notIssued, lifetime: .unstated, issuedAt: .unknown(.notReportedByServer)), signIn: .password)
    }
}
