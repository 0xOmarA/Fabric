import FabricAPI
import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Synchronization
import Testing

/// The guest's stage an upgrade's work read when it ended.
final class StageSeen: Sendable {
    /// The stage, once read.
    private let seen = Mutex<AccountStage?>(nil)

    /// Records `stage`.
    func record(_ stage: AccountStage) {
        seen.withLock { $0 = stage }
    }

    /// The stage read, if any.
    var stage: AccountStage? {
        seen.withLock { $0 }
    }
}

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

    /// A guest whose upgrade was interrupted is removed while the registry cannot be read for a creation replacing it:
    /// the removal stops and says the registry failed, and the guest stays as it was. Before, the failed read counted as
    /// "no replacing creation" and the guest's logout began, though a creation replacing it might have been there.
    @Test
    func aGuestRemovalThatCannotReadTheRegistryForAReplacingCreationStops() async throws {
        // Arrange
        let unit = try await RuntimeUnit.make(time: ManualTimeSource().timeSource)
        let creation = AccountCreation(stores: AppStoreCreation(environment: unit.environment), recovery: unit.environment.creationRecovery)
        let guest = try await creation.create(for: .guest(try Self.guestSession(), .serverDefault))
        guard case .found(let row) = try await unit.registry.account(guest) else {
            Issue.record("the guest's row is missing")
            return
        }
        _ = try await unit.registry.transition(guest, from: row.sequence, to: .softLoggedOut(.upgradeInterrupted))
        let removal = try unit.processRuntime().guestRemoval()
        let failure = RegistryFailure.store(.constraint(ConstraintName(kind: .storeInvariant, detail: "the registry could not be read")))

        // Act
        await unit.registry.failReads([nil, failure])
        let removed = await removal.remove(guest, consent: DestructiveConsent(confirming: .account(guest)), leaveConversations: false)
        let stage = try await unit.registry.accounts().first { $0.key == guest }?.stage

        // Assert
        #expect(removed == .failed(.registry(failure)))
        #expect(stage == .softLoggedOut(.upgradeInterrupted))
    }

    /// An upgrade of the guest begins right after the removal found none running (a second sheet of the person), and is
    /// held: the removal waits in the guest's queue, so when the upgrade ends the guest is still `active`, and the removal
    /// then enters the journal. Before, the removal went on beside the upgrade, which met a guest already logging out.
    @Test
    func anUpgradeBegunAfterTheRemovalsCheckEndsBeforeTheRemovalActs() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(time: time.timeSource)
        let creation = AccountCreation(stores: AppStoreCreation(environment: unit.environment), recovery: unit.environment.creationRecovery)
        let guest = try await creation.create(for: .guest(try Self.guestSession(), .serverDefault))
        let queue = unit.environment.guestUpgrades
        let registry = unit.registry
        let began = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let release = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let seen = StageSeen()
        var removal = try unit.processRuntime().guestRemoval()
        removal.afterAvailabilityCheck = { guest in
            _ = time.activity.root("test.upgrade") {
                await queue.run(for: guest) { () async -> Void in
                    _ = began.continuation.yield(())
                    for await _ in release.stream {
                        break
                    }
                    if case .found(let row)? = try? await registry.account(guest) {
                        seen.record(row.stage)
                    }
                }
            }
            for await _ in began.stream {
                break
            }
        }

        // Act
        let removing = time.activity.root("test.remove") {
            await removal.remove(guest, consent: DestructiveConsent(confirming: .account(guest)), leaveConversations: false)
        }
        await time.settle()
        _ = release.continuation.yield(())
        let removed = await removing.value
        await time.settle()

        // Assert
        #expect(seen.stage == .active)
        guard case .removalStarted = removed else {
            Issue.record("the removal did not start: \(removed)")
            return
        }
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
