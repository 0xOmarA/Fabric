import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
import FabricRuntime
import FabricSQLite
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestServer
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// The account lifecycle killed in process at every journal point (EI 1.9, 1.36; docs/TESTING.md rule 5; run-17
/// CR-LIFECYCLE): the production `ProcessRuntime` of each simulated process over one data root of a `LifecycleMac`, whose
/// Keychain, homeserver and clock outlive every kill, killed by a `halt` rule at the point and launched again on what the
/// kill left. Every registry commit of every process is judged by the Mac's `RegistryLedger` (no two ownable rows of one
/// user; no member row whose store still holds a guest's token).
@Suite(.scratchDirectory)
struct AccountLifecycleCrashMatrixTests {
    /// A guest's upgrade killed at one point of its journal (EI 1.36 "Recovery"; the end table of the deleted
    /// `GuestUpgradeKillSystemTests`): a guest signs in, its app owns it and starts the upgrade, which the server answers
    /// in place or on another device, keeping or revoking the guest's token at the answer, and the app is killed at the
    /// point (for `creation.afterBinding=fail` the creation fails once without a kill). The next launch ends where the table
    /// says: the unchanged guest; a member on the guest's own device through the journal's recovery alone, or through
    /// "Finish creating your account" once the recovery met the revoked token and made the guest
    /// `softLoggedOut(.upgradeInterrupted)`; or the new device `active` with the guest `retired(.replacedAtUpgrade)`, its
    /// sessions salvaged and its held values carried once. No commit ever shows two ownable rows of the user or a member
    /// row whose store holds a guest token; no row is left `creating`, the launch's creation recovery resolves exactly the
    /// rows the kill left `creating`, nothing but a guest replaced at the upgrade is retired, and an undone new device
    /// leaves no row, Keychain item or files. A member end of an another-device run lists the keyless new device the
    /// server kept under the member's other sessions, offered for removal (EI 1.36), and nothing else. Each point runs
    /// twice: relaunched as the app alone, and with the agent launched first, which owns the guest with its journal
    /// unresolved (and may meet the revoked token) until it quits and the app launches.
    @Test(arguments: UpgradeKillPoint.table)
    func upgradeMatrixEndsAsTheTableSaysAtEveryJournalPoint(_ point: UpgradeKillPoint) async throws {
        // Arrange
        let mac = try LifecycleMac(upgrade: point.run.serverAnswer)
        let guest = try await GuestSeed.signIn(on: mac)

        // Act
        let round = try await UpgradeRound.run(point, guest: guest, on: mac)

        // Assert
        #expect(round.killedAt == point.killsAt)
        #expect(round.ledgerViolations == [])
        #expect(round.creatingAtEnd == [])
        #expect(round.mismatchedAccess == [])
        #expect(round.unexpectedlyRetired == [])
        #expect(round.end == point.end)
        #expect(round.resolvedAtLaunch == round.creatingAtKill)
        #expect(point.interruption.admits(round.interruptedBeforeFinish))
        #expect(round.salvaged == (point.end == .newDevice))
        #expect(round.carried == (point.end == .newDevice ? [guest.key] : []))
        #expect(round.undoneLeftovers == [])
        #expect(round.offeredSessions == round.keylessServerDevices)
        #expect(round.keylessServerDevices.count == (point.offersKeylessDevice ? 1 : 0))
        #expect(round.agentOwnedGuest == (point.relaunch == .agentFirst && round.guestOwnableAtKill))
    }

    /// A member sign-in's account creation killed at one of its points (EI 1.9; replaces the system suite's real kills at
    /// each point): the next app launch's creation recovery, before anything acquires, resolves the row the kill left
    /// from the creation transaction's own rows. Killed before that transaction, the creation is undone: no row, no
    /// Keychain item and no store files remain, and the launch sends no request at all. Killed after it, the creation is
    /// finished: the row is `active`, the launch owns the account and syncs with the stored token, and nobody signs in
    /// again. A creation that fails without a kill is resolved at once, by the same rule, and the launch finds nothing to
    /// resolve. No commit shows a member row whose store holds no member token.
    @Test(arguments: CreationKillPoint.allCases)
    func halfCreatedAccountIsFinishedOrUndoneByTheNextLaunchAtEveryCreationPoint(_ point: CreationKillPoint) async throws {
        // Arrange
        let mac = try LifecycleMac(upgrade: .asTuwunel)
        let device = try mac.model.addDevice(for: try mac.model.registerUser("alice"))

        // Act
        let round = try await CreationRound.run(point, device: device, on: mac)

        // Assert
        #expect(round.killedAt == point.killsAt)
        #expect(round.ledgerViolations == [])
        #expect(round.resolutions == point.expectedResolutions(of: round.created))
        #expect(round.rows == point.expectedRows(of: round.created))
        #expect(round.keychainItems == point.expectedItems(of: round.created))
        #expect(round.storeFolders == point.expectedItems(of: round.created))
        #expect(round.owned == point.expectedItems(of: round.created))
        #expect(round.syncsWithStoredToken == point.finishes)
        #expect(round.logins == 0)
        #expect(round.requestsWhenNothingRemains == (point.finishes ? nil : 0))
    }

    /// A member creation killed right after its creation transaction committed (EI 1.9; PLAN W12.5 build note b), its
    /// store then made unreadable before the next launch: `store.sqlite` without any permission, or the account
    /// directory without its search permission, so looking for or opening the store answers `EACCES`, which is not
    /// "no store". That launch's recovery leaves the row `creating` (`left(storeUnreadable)`), keeps the Keychain item
    /// and owns nothing, and the store's files are byte for byte as the kill left them. With the permission back, the
    /// launch after finishes the creation from its committed rows: the row is `active` and the app owns the account. A
    /// recovery that read an unreadable store as absent would undo the committed account.
    @Test(arguments: StoreDamage.allCases)
    func committedCreationWithAnUnreadableStoreIsLeftCreatingUntilItCanBeReadAgain(_ damage: StoreDamage) async throws {
        // Arrange
        let mac = try LifecycleMac(upgrade: .asTuwunel)
        let device = try mac.model.addDevice(for: try mac.model.registerUser("alice"))

        // Act
        let round = try await UnreadableCreationRound.run(damage, device: device, on: mac)

        // Assert
        #expect(round.killedAt == "creation.afterCreationTransaction")
        #expect(round.whileUnreadable == ["left: unreadable"])
        #expect(round.rowsWhileUnreadable == ["creating"])
        #expect(round.itemWhileUnreadable)
        #expect(round.ownedWhileUnreadable == 0)
        #expect(round.filesUnchanged)
        #expect(round.onceReadable == ["finished"])
        #expect(round.rowsAtEnd == ["active"])
        #expect(round.ownedAtEnd)
        #expect(round.ledgerViolations == [])
    }

    /// A new device replacing a guest is killed right after its creation transaction committed (EI 1.9, 1.36), and the
    /// guest's account directory is gone before the next launch. The agent launches first: it never resolves
    /// creations, so the new device's row stays `creating`, and its acquisition of the guest finds the store missing and
    /// retires it `storeMissing`. The app launches next: its creation recovery finishes the new device from its committed
    /// rows (the only resolution), its row is `active`, the guest stays `retired(storeMissing)`, no row is left
    /// `creating`, and the app never owns the guest.
    @Test func newDeviceReplacingAGuestTheAgentRetiredIsFinishedByTheNextAppLaunch() async throws {
        // Arrange
        let mac = try LifecycleMac(upgrade: .anotherDevice(.kept))
        let guest = try await GuestSeed.signIn(on: mac)

        // Act
        let round = try await RetiredGuestRound.run(guest: guest, on: mac)

        // Assert
        #expect(round.killedAt == "creation.afterCreationTransaction")
        #expect(round.afterAgent == ["guest retired(storeMissing)", "new creating"])
        #expect(round.resolutions == ["new finished"])
        #expect(round.atEnd == ["guest retired(storeMissing)", "new active"])
        #expect(!round.appOwnedGuest)
        #expect(round.ledgerViolations == [])
    }

    /// A guest's removal while its upgrade is unresolved leaves no room (EI 1.11, 1.36; ES 1.4.7): the guest joined two
    /// of Bob's rooms and starts an in-place upgrade whose answer the server holds after performing it (the old token
    /// goes on working, as tuwunel keeps old tokens). While the attempt runs, the removal's confirmation and the removal
    /// itself are unavailable. The held answer is then lost (the connection drops) and the attempt's `whoami` answers
    /// 500 once: a transient failure is no rejection, so the attempt fails with its `requested` journal row left and the
    /// guest `active`, never `softLoggedOut(.upgradeInterrupted)`. The confirmation is then the interrupted-upgrade one,
    /// without "Leave conversations", and the removal wipes the store and removes the row with no leave and no
    /// `/logout`: the user stays joined in both rooms.
    @Test func guestRemovalIsUnavailableWhileItsUpgradeRunsAndLeavesNoRoomOnceItWasInterrupted() async throws {
        // Arrange
        let mac = try LifecycleMac(upgrade: .inPlace(.keptAnswerHeld))
        let guest = try await GuestSeed.signIn(on: mac)
        let bob = try InProcessPeer(connection: mac.server, account: try mac.model.registerUser("bob"))

        // Act
        let round = try await InterruptedRemovalRound.run(guest: guest, bob: bob, on: mac)

        // Assert
        #expect(round.whileAttempting == ["unavailable", "unavailable"])
        #expect(round.attempt == "failed")
        #expect(round.journal == "requested")
        #expect(round.stageAfterAttempt == "active")
        #expect(round.stagesBeforeRemoval.last == "active")
        #expect(!round.stagesBeforeRemoval.contains("softLoggedOut(upgradeInterrupted)"))
        #expect(round.confirmation == "interruptedUpgrade")
        #expect(round.removal == "removalStarted")
        #expect(!round.folderAtEnd)
        #expect(!round.rowAtEnd)
        #expect(round.leaves == 0)
        #expect(round.logouts == 0)
        #expect(round.memberships == ["join", "join"])
        #expect(round.ledgerViolations == [])
    }

    /// A guest's upgrade onto another device killed at a creation point, then removed from a held launch (the
    /// environment and runtime built, nothing run, as "Remove" before the first acquisition; EI 1.9, 1.36): the removal
    /// resolves the replacing row first. Killed after the creation transaction, it finishes the new device instead of
    /// removing anything: the new row `active`, the guest `retired(replacedAtUpgrade)` with its files kept, never
    /// `loggingOut`. Killed after the binding, it undoes the new device (row, Keychain item and files gone) and starts the
    /// guest's removal with no leave owed. Killed after the creation transaction with the new store unreadable, it leaves
    /// the new row `creating` with its files unchanged and starts the guest's removal; the next launch, the store readable
    /// again, makes the new row `active` and the guest is gone. No run leaves a row `creating` at its end.
    @Test(arguments: HalfUpgradeRemoval.allCases)
    func guestRemovalAfterAKilledUpgradeResolvesTheNewDeviceFirst(_ removal: HalfUpgradeRemoval) async throws {
        // Arrange
        let mac = try LifecycleMac(upgrade: .anotherDevice(.kept))
        let guest = try await GuestSeed.signIn(on: mac)

        // Act
        let round = try await HalfUpgradeRemovalRound.run(removal, guest: guest, on: mac)

        // Assert
        #expect(round.killedAt == removal.killPoint)
        #expect(round.removal == removal.expectedRemoval)
        #expect(round.newWhileHeld == removal.expectedNewWhileHeld)
        #expect(round.guestWhileHeld == removal.expectedGuestWhileHeld)
        #expect(round.newLeftovers == removal.expectedNewLeftovers)
        #expect(round.guestFolderAtEnd == removal.guestFilesKept)
        #expect(round.newFilesUnchanged)
        #expect(round.owedLeaves == [])
        #expect(round.atEnd == removal.expectedAtEnd)
        #expect(round.guestEverLoggingOut == !removal.guestFilesKept)
        #expect(round.ledgerViolations == [])
    }

    /// After a completed upgrade onto another device, the old guest session is removed (EI 1.36): its confirmation is
    /// its own (`oldSession`, no "Leave conversations"), and its removal leaves the new account's row as it was, sends no
    /// leave and no `/logout`, and removes the old row.
    @Test func removingTheOldGuestSessionOfACompletedUpgradeLeavesTheNewAccountAndNoRoom() async throws {
        // Arrange
        let mac = try LifecycleMac(upgrade: .anotherDevice(.kept))
        let guest = try await GuestSeed.signIn(on: mac)
        let bob = try InProcessPeer(connection: mac.server, account: try mac.model.registerUser("bob"))

        // Act
        let round = try await OldSessionRemovalRound.run(guest: guest, bob: bob, on: mac)

        // Assert
        #expect(round.upgrade == "upgradedOnNewDevice")
        #expect(round.confirmation == "oldSession \(guest.model.userId.rawValue)")
        #expect(round.removal == "removalStarted")
        #expect(round.newBefore == round.newAfter)
        #expect(round.newAfter.hasSuffix(" active"))
        #expect(!round.guestRowAtEnd)
        #expect(round.leaves == 0)
        #expect(round.logouts == 0)
        #expect(round.membership == "join")
        #expect(round.ledgerViolations == [])
    }

    /// A guest's token rejected while its upgrade's exchange is held (EI 1.10 step 5, 1.36): while the store holds the
    /// upgrade's journal row, a definitive rejection makes the guest `softLoggedOut(.upgradeInterrupted)`, never
    /// `retired`, since the server may have replaced the token with the upgraded account's; the attempt's end decides.
    /// The guest's long poll ends on a message of Bob's and its next `/sync` meets the rejection: the old token refused
    /// from the server's held in-place answer on, a soft logout once, or the token revoked for good. Once the answer is
    /// released, the first ends `upgraded`, `active` with member access on the same device, and stays so once nothing of
    /// the old token is in flight; once the held registration is refused (`M_FORBIDDEN`, before any stage), the second
    /// ends `notOffered` and `active` with guest access again, and the third `notOffered` and only then
    /// `retired(deviceRevoked(hardLogout))`. No commit shows the guest retired while the exchange was held.
    @Test(arguments: HeldTokenRejection.allCases)
    func rejectedGuestTokenDuringTheUpgradeExchangeInterruptsAndNeverRetiresBeforeItsEnd(_ rejection: HeldTokenRejection) async throws {
        // Arrange
        let mac = try LifecycleMac(upgrade: rejection.serverAnswer)
        let guest = try await GuestSeed.signIn(on: mac)
        let bob = try InProcessPeer(connection: mac.server, account: try mac.model.registerUser("bob"))

        // Act
        let round = try await TokenRejectionRound.run(rejection, guest: guest, bob: bob, on: mac)

        // Assert
        #expect(round.whileHeld == ["softLoggedOut(upgradeInterrupted)", "softLoggedOut(upgradeInterrupted)"])
        #expect(round.stagesWhileHeld == ["creating", "creating", "active", "softLoggedOut(upgradeInterrupted)"])
        #expect(round.outcome == rejection.expectedOutcome)
        #expect(round.end == rejection.expectedEnd)
        #expect(round.sameDevice)
        #expect(round.oldTokenParked == 0)
        #expect(round.ledgerViolations == [])
    }

    /// A guest's removal with "Leave conversations" killed between the local wipe and the leaves (EI 1.11, 1.36;
    /// `logout.afterSealingKeyDeleted`): the guest holds two joined rooms and one invite. At the kill no leave was sent and
    /// the account's folder is gone. The next launch of either role resumes the journal from the registry alone: exactly
    /// the three rooms are left, once each, no `/logout` is sent (a guest has none to send), the server shows the guest
    /// gone from all three, and the row is removed with no leave still owed.
    @Test(arguments: [RuntimeRole.app, RuntimeRole.agent])
    func guestRemovalKilledAfterTheWipeLeavesEveryRoomAtTheNextLaunchOfEitherRole(_ role: RuntimeRole) async throws {
        // Arrange
        let mac = try LifecycleMac(upgrade: .asTuwunel)
        let guest = try await GuestSeed.signIn(on: mac)
        let bob = try InProcessPeer(connection: mac.server, account: try mac.model.registerUser("bob"))

        // Act
        let round = try await RemovalRound.run(guest: guest, bob: bob, relaunching: role, on: mac)

        // Assert
        #expect(round.killedAt == "logout.afterSealingKeyDeleted")
        #expect(round.leavesAtKill == 0)
        #expect(!round.folderAtKill)
        #expect(round.leftRooms.sorted() == round.rooms.map(\.rawValue).sorted())
        #expect(round.leaves == 3)
        #expect(round.logouts == 0)
        #expect(round.memberships == ["leave", "leave", "leave"])
        #expect(round.rowAtEnd == false)
        #expect(round.owedLeaves == [])
        #expect(round.ledgerViolations == [])
    }

    /// A guest's held read position carried to its new device, killed right after `sync.carryHeld` read it from the
    /// retired guest store (DC 9.10; `carryHeld.afterRead`): the guest joined Bob's room and marked it read, which a guest
    /// keeps on the Mac; the upgrade lands on another device, whose first owner retires the guest and starts carrying. At
    /// the kill no receipt was sent. The next launch carries again from the retired store, which nothing changed: the
    /// server gets exactly one read receipt for the room, at the event the guest read, and the new store records the
    /// guest store as carried, once.
    @Test func carryHeldKilledAfterItsReadPublishesTheGuestsReadPositionOnce() async throws {
        // Arrange
        let mac = try LifecycleMac(upgrade: .anotherDevice(.kept))
        let guest = try await GuestSeed.signIn(on: mac)
        let bob = try InProcessPeer(connection: mac.server, account: try mac.model.registerUser("bob"))
        mac.server.addRoute(LifecycleMac.receipts)

        // Act
        let round = try await CarryRound.run(guest: guest, bob: bob, on: mac)

        // Assert
        #expect(round.killedAt == "carryHeld.afterRead")
        #expect(round.receiptsAtKill == [])
        #expect(round.receipts == [round.readReceipt])
        #expect(round.carried == [guest.key])
        #expect(round.ledgerViolations == [])
    }

    /// A revoked device's history salvaged into the user's new device, killed before each chunk's commit (EI 1.11;
    /// `salvage.beforeCommit(k)`, chunks of one session): the old device received two rooms' Megolm sessions from Bob,
    /// then was retired `deviceRevoked`; the user signs in again on a new device, whose first owner salvages the retired
    /// store in three commits (one session each, then an empty last chunk that records the source done) and is killed
    /// before its `chunk`-th commit. The next launch resumes from the cursor: its salvage commits only the chunks from
    /// the killed one on (three, two, one; a salvage that started from the first session again would commit three every
    /// time), the new store holds exactly the old store's two sessions, each once and imported from the retired store,
    /// records the salvage done with two merged, decrypts Bob's two messages, and the retired store's files are byte for
    /// byte as they were. How chunks of several sessions split is `SalvageRetiredJobTests`' part.
    @Test(arguments: [1, 2, 3])
    func revokedDeviceSalvageResumesAtEveryChunkCommit(chunk: Int) async throws {
        // Arrange
        let mac = try LifecycleMac(upgrade: .asTuwunel, salvageChunk: SalvageChunkSize(sessions: 1))
        let old = try await SalvageSeed.make(on: mac, rooms: 2)

        // Act
        let round = try await SalvageRound.run(killedBefore: chunk, from: old, on: mac)

        // Assert
        #expect(round.killedAt == "salvage.beforeCommit")
        #expect(round.successorCommits == [3, 2, 1][chunk - 1])
        #expect(round.progress == .finished(.done, merged: 2))
        #expect(round.sessions == old.sessions)
        #expect(round.importedFromRetiredStore == old.sessions.count)
        #expect(round.bodies == old.bodies)
        #expect(round.retiredStoreUnchanged)
        #expect(round.ledgerViolations == [])
    }

    /// The revoked device of a salvaged store is offered for removal once the salvage finished (EI 1.11, 1.12): the old
    /// device received one room's Megolm session from Bob and was retired `deviceRevoked`; the user signs in again on a
    /// new device, whose first owner salvages the retired store to its end. The next launch's `retiredSessionsOffered`
    /// waits, its sessions list the old device as an old session of this Mac, and answering the offer `removed` records
    /// the item done; the launch after that offers no old session and runs no salvage chunk.
    @Test func salvagedRevokedDeviceIsOfferedAsAnOldSessionUntilTheOfferIsAnswered() async throws {
        // Arrange
        let mac = try LifecycleMac(upgrade: .asTuwunel)
        let old = try await SalvageSeed.make(on: mac, rooms: 1)
        let account = try await SalvageSeed.salvaged(old, on: mac)

        // Act
        let offer = try await OldSessionsOfferRound.run(old: old, account: account, on: mac)

        // Assert
        #expect(offer.before == .pending)
        #expect(offer.listed == ["\(old.user.deviceId.rawValue) listed"])
        #expect(offer.after == .done)
        #expect(offer.listedAfterRelaunch == [])
        #expect(offer.salvageCommitsAfterRelaunch == 0)
        #expect(mac.ledger.violations == [])
    }

    /// A token refresh killed in flight (EI 1.10 steps 2 to 4; the defect re-addressed to this package: the owner never
    /// replayed an `inFlight` refresh): a member's access token was revoked behind its back, so its first `/sync` is
    /// refused and the owner refreshes, and the app is killed after `refresh_state = inFlight` committed (before the
    /// request, or after the server rotated the pair but before the commit). The next launch's owner replays the refresh
    /// with the same refresh token as its very first request of the account, inside the server's reuse grace, before any
    /// `/sync` or intent: one refresh, then the account syncs with the new token, `active`.
    @Test(arguments: ["account.afterRefreshMarkedInFlight", "account.afterTokenResponseBeforeCommit"])
    func refreshKilledInFlightIsReplayedAsTheNextOwnersFirstRequest(_ point: String) async throws {
        // Arrange
        let mac = try LifecycleMac(upgrade: .asTuwunel)
        let device = try mac.model.registerUser("alice")
        let renewed = try mac.model.signInAgain(device)
        mac.server.answerAlways(
            LifecycleMac.refresh,
            with: .response(
                .ok([
                    "access_token": .string(renewed.accessToken.revealForAuthorizationHeader()), "refresh_token": "refresh-2",
                    "expires_in_ms": 3_600_000,
                ])))

        // Act
        let round = try await RefreshRound.run(killedAt: point, device: device, renewed: renewed, on: mac)

        // Assert
        #expect(round.killedAt == point)
        #expect(round.firstRequestAfterKill == "POST /_matrix/client/v3/refresh refresh-1")
        #expect(round.refreshesAfterKill == 1)
        #expect(round.syncedWithRenewedToken)
        #expect(round.stage == .active)
        #expect(round.ledgerViolations == [])
    }
}

/// A refresh killed in flight, and the next owner's first requests.
struct RefreshRound: Sendable {
    /// Where the app died.
    let killedAt: String?
    /// The account's first request after the kill (a refresh, or one carrying an access token), as `METHOD path
    /// refresh_token`.
    let firstRequestAfterKill: String?
    /// `/refresh` requests after the kill.
    let refreshesAfterKill: Int
    /// Whether a `/sync` carried the renewed token after the kill.
    let syncedWithRenewedToken: Bool
    /// The account's stage once the next launch settled.
    let stage: AccountStage?
    /// The registry ledger's violations.
    let ledgerViolations: [String]

    /// Creates `device`'s account with the first refresh token, runs it until the refresh its refused `/sync` starts is
    /// killed at `point`, then launches again.
    static func run(killedAt point: String, device: ModelAccount, renewed: ModelAccount, on mac: LifecycleMac) async throws -> RefreshRound {
        let session = SignedInSession(
            homeserver: try HomeserverURL(validating: LifecycleMac.homeserver), userId: device.userId, deviceId: device.deviceId, api: .legacy,
            tokens: IssuedTokens(
                access: device.accessToken, refresh: .issued(RefreshToken("refresh-1")), lifetime: .limited(.seconds(3_600)),
                issuedAt: .unknown(.notReportedByServer)), signIn: .password)
        let rule = CrashScopeRule(name: point, match: .occurrence(1), action: .halt)
        let killed = try await mac.incarnation(rules: [rule]) { life -> AccountKey in
            let parts = try await life.heldApp()
            let creation = AccountCreation(stores: AppStoreCreation(environment: parts.environment), recovery: parts.environment.creationRecovery)
            let account = try await creation.create(for: .member(session))
            let app = try await life.launch(.app)
            try? await app.settle { !life.isAlive }
            return account
        }
        let account = try killed.outcome.get()
        let killedAt: String? =
            switch killed.end {
            case .survived: nil
            case .killed(let boundary): boundary.point.name
            }
        let before = mac.server.exchanges.count
        let next = try await mac.incarnation { life -> AccountStage? in
            let app = try await life.launch(.app)
            try await app.settle(owning: account)
            guard case .found(let row) = try await app.registry.account(account) else {
                return nil
            }
            return row.stage
        }
        let stage = try next.outcome.get()
        let after = mac.server.exchanges.dropFirst(before).map(\.request)
        let first = after.first { $0.path == LifecycleMac.refresh.pathText || $0.caller != .anonymous }
        return RefreshRound(
            killedAt: killedAt, firstRequestAfterKill: first.map(Self.describe), refreshesAfterKill: after.filter { $0.path == LifecycleMac.refresh.pathText }.count,
            syncedWithRenewedToken: after.contains { $0.path == "/_matrix/client/v3/sync" && $0.caller == .bearer(renewed.accessToken) }, stage: stage,
            ledgerViolations: mac.ledger.violations)
    }

    /// `request` as `METHOD path refresh_token` (the last part only for a body that carries one).
    private static func describe(_ request: ServerRequest) -> String {
        guard case .parsed(let document) = request.body.json, let token = try? document.root.decode(String.self, at: "refresh_token") else {
            return "\(request.method.rawValue) \(request.path)"
        }
        return "\(request.method.rawValue) \(request.path) \(token)"
    }
}

/// A user's revoked device with Bob's Megolm sessions of several rooms, retired as the server's revocation leaves it.
struct SalvageSeed: Sendable {
    /// The user.
    let user: ModelAccount
    /// The retired device's account.
    let account: AccountKey
    /// Bob's messages, one per room, in room order.
    let events: [EventId]
    /// Their bodies.
    let bodies: [String?]
    /// The retired store's inbound session IDs, sorted.
    let sessions: [String]
    /// The retired store's files and their bytes, by relative path.
    let files: [String: Data]

    /// Signs the user in on a device, lets Bob share one Megolm session per room of `rooms` with it (Bob invites it to
    /// every room, it joins them all, and Bob sends one message in each), retires it `deviceRevoked`, and reads what it
    /// left.
    static func make(on mac: LifecycleMac, rooms count: Int) async throws -> SalvageSeed {
        let user = try mac.model.registerUser("alice")
        let bob = try InProcessPeer(connection: mac.server, account: try mac.model.registerUser("bob"))
        try await bob.uploadKeys()
        let session = try LifecycleMac.memberSession(of: user)
        let seeded = try await mac.incarnation { life -> SeededRooms in
            let parts = try await life.heldApp()
            let creation = AccountCreation(stores: AppStoreCreation(environment: parts.environment), recovery: parts.environment.creationRecovery)
            let account = try await creation.create(for: .member(session))
            let app = try await life.launch(.app)
            try await app.settle(owning: account)
            var rooms: [RoomId] = []
            for _ in 0..<count {
                rooms.append(try await bob.createRoom(inviting: [user.userId], encrypted: true))
            }
            try await app.settle()
            for room in rooms {
                try await RemovalRound.submit(MembershipCommand(room: room, action: .join(via: [])), lane: .serial(.room(room)), as: account, in: app)
            }
            try await app.settle()
            _ = try await bob.sync()
            var events: [EventId] = []
            for (index, room) in rooms.enumerated() {
                events.append(try await bob.send(text: "history \(index)", in: room))
            }
            try await app.settle()
            _ = try await AccountRetirement(registry: app.registry).retire(account, reason: .deviceRevoked(.hardLogout))
            try await app.settle()
            return SeededRooms(account: account, events: events)
        }
        let rooms = try seeded.outcome.get()
        let folder = StoreLocation(root: mac.paths, account: rooms.account).paths.directory
        let files = try StoreFiles.read(folder)
        return SalvageSeed(
            user: user, account: rooms.account, events: rooms.events, bodies: (0..<count).map { "history \($0)" },
            sessions: try StoreFiles.sessionIds(in: StoreLocation(root: mac.paths, account: rooms.account).paths.store, readOnlyCopyOf: files, at: folder),
            files: files)
    }

    /// Signs the user in again on a new device in one launch of the app and settles until the new device's salvage of
    /// `old` finished; returns the new device's account.
    static func salvaged(_ old: SalvageSeed, on mac: LifecycleMac) async throws -> AccountKey {
        let session = try LifecycleMac.memberSession(of: try mac.model.addDevice(for: old.user))
        let run = try await mac.incarnation { life -> AccountKey in
            let parts = try await life.heldApp()
            let creation = AccountCreation(stores: AppStoreCreation(environment: parts.environment), recovery: parts.environment.creationRecovery)
            let account = try await creation.create(for: .member(session))
            let app = try await life.launch(.app)
            try await app.settle {
                let progress = try await app.owner(of: account).readers.read { snapshot throws(StoreFailure) in
                    try RetiredSalvageRecords.progress(of: old.account, in: snapshot)
                }.value
                if case .finished = progress {
                    return true
                }
                return false
            }
            return account
        }
        return try run.outcome.get()
    }
}

/// The account and messages of a seeding run.
private struct SeededRooms: Sendable {
    /// The account.
    let account: AccountKey
    /// Bob's messages.
    let events: [EventId]
}

/// A salvage killed before one chunk's commit, and what the next launch's salvage left.
struct SalvageRound: Sendable {
    /// Where the app died.
    let killedAt: String?
    /// The salvage commits of the next launch's lease (`salvage.beforeCommit` reaches).
    let successorCommits: Int
    /// The new store's salvage progress of the retired store.
    let progress: SalvageProgress
    /// The new store's inbound session IDs, sorted.
    let sessions: [String]
    /// How many of them came from the retired store.
    let importedFromRetiredStore: Int
    /// Bob's messages as the new store decrypted them.
    let bodies: [String?]
    /// Whether the retired store's files are as they were.
    let retiredStoreUnchanged: Bool
    /// The registry ledger's violations.
    let ledgerViolations: [String]

    /// Signs the user in on a new device whose salvage of `old` is killed before its `chunk`-th commit, then launches
    /// again.
    static func run(killedBefore chunk: Int, from old: SalvageSeed, on mac: LifecycleMac) async throws -> SalvageRound {
        let device = try mac.model.addDevice(for: old.user)
        let session = try LifecycleMac.memberSession(of: device)
        let rule = CrashScopeRule(name: "salvage.beforeCommit", match: .index(chunk), action: .halt)
        let killed = try await mac.incarnation(rules: [rule]) { life -> AccountKey in
            let parts = try await life.heldApp()
            let creation = AccountCreation(stores: AppStoreCreation(environment: parts.environment), recovery: parts.environment.creationRecovery)
            let account = try await creation.create(for: .member(session))
            let app = try await life.launch(.app)
            try? await app.settle { !life.isAlive }
            return account
        }
        let account = try killed.outcome.get()
        let killedAt: String? =
            switch killed.end {
            case .survived: nil
            case .killed(let boundary): boundary.point.name
            }
        let next = try await mac.incarnation { life -> SalvageEnd in
            let app = try await life.launch(.app)
            try await app.settle {
                let progress = try await app.owner(of: account).readers.read { snapshot throws(StoreFailure) in
                    try RetiredSalvageRecords.progress(of: old.account, in: snapshot)
                }.value
                if case .finished = progress {
                    return true
                }
                return false
            }
            let owner = try await app.owner(of: account)
            return try await owner.readers.read { snapshot throws(StoreFailure) in
                let progress = try RetiredSalvageRecords.progress(of: old.account, in: snapshot)
                let rows = try snapshot.query(InboundSessionsQuery.all, NoBindings())
                let reader = DecryptedPayloadReader()
                var bodies: [String?] = []
                for event in old.events {
                    guard case .interned(let reference) = try snapshot.lookup(event), case .decrypted(let decrypted) = try reader.read(reference.nid, in: snapshot),
                        let contents = try? decrypted.payload.contents()
                    else {
                        bodies.append(nil)
                        continue
                    }
                    bodies.append(try? contents.content.document().root.decode(String.self, at: "body"))
                }
                return SalvageEnd(progress: progress, sessions: rows, bodies: bodies, commits: 0)
            }.value.counting(commits: life.reaches(of: "salvage.beforeCommit"))
        }
        let end = try next.outcome.get()
        let folder = StoreLocation(root: mac.paths, account: old.account).paths.directory
        let unchanged = try StoreFiles.read(folder) == old.files
        return SalvageRound(
            killedAt: killedAt, successorCommits: end.commits, progress: end.progress, sessions: end.sessions.map(\.sessionId).sorted(),
            importedFromRetiredStore: end.sessions.filter { $0.provenance.contains("retiredStore") }.count, bodies: end.bodies,
            retiredStoreUnchanged: unchanged, ledgerViolations: mac.ledger.violations)
    }
}

/// The old device of a salvaged store offered for removal and the offer answered, then a relaunch (EI 1.12).
struct OldSessionsOfferRound: Sendable {
    /// The offer's checklist state before the answer.
    let before: BootstrapState?
    /// The old sessions of this Mac the sessions list showed, as `device listed|unlisted`.
    let listed: [String]
    /// The offer's checklist state once answered.
    let after: BootstrapState?
    /// The old sessions the list showed after a relaunch.
    let listedAfterRelaunch: [String]
    /// The salvage commits of the relaunch's lease.
    let salvageCommitsAfterRelaunch: Int

    /// Lists and answers in one launch of the app owning `account`, then lists again in the next one.
    static func run(old: SalvageSeed, account: AccountKey, on mac: LifecycleMac) async throws -> OldSessionsOfferRound {
        mac.answerDevices(of: old.user.userId)
        let answered = try await mac.incarnation { life -> OfferAnswer in
            let app = try await life.launch(.app)
            try await app.settle(owning: account)
            let before = try await app.oldSessionsOffer(of: account)
            let listed = try await app.oldSessions(of: account)
            guard try await app.answerOldSessions(.removed, of: account) else {
                throw LifecycleFailure.unexpected("the old-sessions answer was not submitted")
            }
            try await app.settle { try await app.oldSessionsOffer(of: account) != .pending }
            return OfferAnswer(before: before, listed: listed, after: try await app.oldSessionsOffer(of: account))
        }
        let answer = try answered.outcome.get()
        let relaunched = try await mac.incarnation { life -> RelaunchedOffer in
            let app = try await life.launch(.app)
            try await app.settle(owning: account)
            return RelaunchedOffer(listed: try await app.oldSessions(of: account), commits: life.reaches(of: "salvage.beforeCommit"))
        }
        let relaunch = try relaunched.outcome.get()
        return OldSessionsOfferRound(
            before: answer.before, listed: answer.listed, after: answer.after, listedAfterRelaunch: relaunch.listed,
            salvageCommitsAfterRelaunch: relaunch.commits)
    }
}

/// The offer as one launch answered it.
private struct OfferAnswer: Sendable {
    /// The state before.
    let before: BootstrapState?
    /// The old sessions listed.
    let listed: [String]
    /// The state after.
    let after: BootstrapState?
}

/// The offer as the next launch showed it.
private struct RelaunchedOffer: Sendable {
    /// The old sessions listed.
    let listed: [String]
    /// The salvage commits of the lease.
    let commits: Int
}

/// What the next launch's new store holds.
private struct SalvageEnd: Sendable {
    /// The salvage's progress.
    let progress: SalvageProgress
    /// Its inbound sessions.
    let sessions: [InboundSessionRow]
    /// Bob's messages, decrypted.
    let bodies: [String?]
    /// The salvage commits of the lease.
    let commits: Int

    /// The same reading with the lease's salvage commits.
    func counting(commits count: Int) -> SalvageEnd {
        SalvageEnd(progress: progress, sessions: sessions, bodies: bodies, commits: count)
    }
}

/// One inbound Megolm session of a store: its ID and its encoded provenance.
private struct InboundSessionRow: SQLRowDecodable, Sendable {
    /// `session_id`.
    let sessionId: String
    /// `provenance_ref`, as text.
    let provenance: String

    /// Decodes `session_id, provenance_ref`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        sessionId = try row.text(0)
        provenance = String(decoding: try row.blob(1), as: UTF8.self)
    }
}

/// Every inbound Megolm session of a store.
private enum InboundSessionsQuery: StoreQuery {
    /// All of them.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One session.
    typealias Row = InboundSessionRow

    /// The SQL.
    var sql: StaticString { "SELECT session_id, provenance_ref FROM inbound_megolm ORDER BY session_id" }
    /// `e2ee`.
    var module: SchemaModuleID { SchemaModuleID("e2ee") }
}

/// A store folder's files, read for byte comparison and for a plain read of a copy.
enum StoreFiles {
    /// Every regular file under `folder` by relative path, with its bytes, leaving out `-shm` and `.lock` files, which
    /// SQLite and the lock rebuild.
    static func read(_ folder: URL) throws -> [String: Data] {
        var files: [String: Data] = [:]
        let base = folder.standardizedFileURL.path(percentEncoded: false)
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return files
        }
        for case let entry as URL in walker where entry.pathExtension != "lock" && !entry.lastPathComponent.hasSuffix("-shm") {
            guard (try entry.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else {
                continue
            }
            let path = entry.standardizedFileURL.path(percentEncoded: false)
            files[String(path.dropFirst(base.count))] = try Data(contentsOf: entry)
        }
        return files
    }

    /// The inbound session IDs of the store at `store`, read from a copy of its folder's `files` beside `folder`, so the
    /// store itself is never opened.
    static func sessionIds(in store: URL, readOnlyCopyOf files: [String: Data], at folder: URL) throws -> [String] {
        let copy = folder.deletingLastPathComponent().appending(path: folder.lastPathComponent + ".copy", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: copy) }
        for (path, bytes) in files {
            let target = copy.appending(path: path)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: target)
        }
        let connection = try SQLiteConnection(path: copy.appending(path: store.lastPathComponent).path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        let statement = try connection.prepareUncached("SELECT session_id FROM inbound_megolm ORDER BY session_id")
        var ids: [String] = []
        while try statement.step() == .row {
            if case .text(let id) = statement.column(at: 0) {
                ids.append(id)
            }
        }
        return ids.sorted()
    }
}

/// A carry of a retired guest's held values killed after its read, and the next launch's carry.
struct CarryRound: Sendable {
    /// Where the app died.
    let killedAt: String?
    /// The receipt requests when the app died, as `room event`.
    let receiptsAtKill: [String]
    /// The receipt requests in all, as `room event`.
    let receipts: [String]
    /// The receipt the guest's read position stands for, as `room event`.
    let readReceipt: String
    /// The sources the new store recorded as carried.
    let carried: [AccountKey]
    /// The registry ledger's violations.
    let ledgerViolations: [String]

    /// The guest reads Bob's message, upgrades onto another device and is killed while the new device carries; the next
    /// launch settles.
    static func run(guest: GuestSeed, bob: InProcessPeer, on mac: LifecycleMac) async throws -> CarryRound {
        let rule = CrashScopeRule(name: "carryHeld.afterRead", match: .occurrence(1), action: .halt)
        let killed = try await mac.incarnation(rules: [rule]) { life -> CarriedRead in
            let app = try await life.launch(.app)
            try await app.settle(owning: guest.key)
            let room = try await bob.createRoom(inviting: [guest.model.userId], encrypted: false)
            try await app.settle()
            try await RemovalRound.submit(MembershipCommand(room: room, action: .join(via: [])), lane: .serial(.room(room)), as: guest.key, in: app)
            try await app.settle()
            let event = try await bob.send(text: "read me", in: room)
            try await app.settle()
            try await RemovalRound.submit(
                MarkRoomReadCommand(room: room, receipt: .read, evidence: ReadEvidence(userAction: .markRoomRead)), lane: .serial(.room(room)),
                as: guest.key, in: app)
            try await app.settle()
            _ = await app.upgrade.attempt(guest.key, password: LifecycleMac.password, responder: ModelTokenAnswer())
            try? await app.settle { !life.isAlive }
            return CarriedRead(room: room, event: event)
        }
        let read = try killed.outcome.get()
        let killedAt: String? =
            switch killed.end {
            case .survived: nil
            case .killed(let boundary): boundary.point.name
            }
        let receiptsAtKill = Self.receipts(in: mac.server.exchanges)
        let next = try await mac.incarnation { life -> [AccountKey] in
            let app = try await life.launch(.app)
            try await app.settle()
            guard let newDevice = try await app.registry.accounts().first(where: { $0.replaces == .replacing(guest.key) }) else {
                throw LifecycleFailure.noRow(guest.key)
            }
            let read = { () async throws -> [String] in
                try await app.owner(of: newDevice.key).readers.read { snapshot throws(StoreFailure) in
                    try snapshot.query(CarriedSourcesQuery.all, NoBindings())
                }.value
            }
            try await app.settle { try await !read().isEmpty }
            return try await read().map { try AccountKey($0) }
        }
        let carried = try next.outcome.get()
        return CarryRound(
            killedAt: killedAt, receiptsAtKill: receiptsAtKill, receipts: Self.receipts(in: mac.server.exchanges),
            readReceipt: "\(read.room.rawValue) \(read.event.rawValue)", carried: carried, ledgerViolations: mac.ledger.violations)
    }

    /// The read-receipt requests among `exchanges`, as `room event` (decoded from the path).
    private static func receipts(in exchanges: [ServerExchange]) -> [String] {
        exchanges.compactMap { exchange -> String? in
            let parts = exchange.request.path.split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
            guard exchange.request.method == .post, parts.count == 8, parts[3] == "rooms", parts[5] == "receipt", parts[6] == "m.read" else {
                return nil
            }
            return "\(parts[4]) \(parts[7])"
        }
    }
}

/// The room and event the guest read.
private struct CarriedRead: Sendable {
    /// The room.
    let room: RoomId
    /// The event read up to.
    let event: EventId
}

/// A guest's removal killed after its wipe, and the next launch's resumption of its journal.
struct RemovalRound: Sendable {
    /// Where the app died.
    let killedAt: String?
    /// The guest's rooms: two joined, one invited.
    let rooms: [RoomId]
    /// `/leave` requests when the app died.
    let leavesAtKill: Int
    /// Whether the guest's account folder existed when the app died.
    let folderAtKill: Bool
    /// The rooms of the `/leave` requests after the kill.
    let leftRooms: [String]
    /// `/leave` requests in all.
    let leaves: Int
    /// `/logout` requests in all.
    let logouts: Int
    /// The guest's membership in each room at the server, in room order.
    let memberships: [String?]
    /// Whether the guest's row exists once the next launch settled.
    let rowAtEnd: Bool
    /// The leaves the registry still owes.
    let owedLeaves: [RoomId]
    /// The registry ledger's violations.
    let ledgerViolations: [String]

    /// The removal killed after the wipe, then the next launch of `role` until the guest's row is gone.
    static func run(guest: GuestSeed, bob: InProcessPeer, relaunching role: RuntimeRole, on mac: LifecycleMac) async throws -> RemovalRound {
        let rule = CrashScopeRule(name: "logout.afterSealingKeyDeleted", match: .occurrence(1), action: .halt)
        let killed = try await mac.incarnation(rules: [rule]) { life -> [RoomId] in
            let app = try await life.launch(.app)
            try await app.settle(owning: guest.key)
            var rooms: [RoomId] = []
            for _ in 0..<3 {
                rooms.append(try await bob.createRoom(inviting: [guest.model.userId], encrypted: false))
            }
            try await app.settle()
            for room in rooms.prefix(2) {
                try await Self.join(room, as: guest.key, in: app)
                try await app.settle()
            }
            _ = await app.runtime.guestRemoval().remove(
                guest.key, consent: DestructiveConsent(confirming: .account(guest.key)), leaveConversations: true)
            try? await app.settle { !life.isAlive }
            return rooms
        }
        let rooms = try killed.outcome.get()
        let killedAt: String? =
            switch killed.end {
            case .survived: nil
            case .killed(let boundary): boundary.point.name
            }
        let leavesAtKill = Self.leaves(in: mac.server.exchanges).count
        let folderAtKill = FilePresenceProbe.exists(StoreLocation(root: mac.paths, account: guest.key).paths.directory)
        let next = try await mac.incarnation { life -> RemovalEnd in
            let process = try await life.launch(role)
            try await process.settle {
                guard case .found = try await process.registry.account(guest.key) else {
                    return true
                }
                return false
            }
            let row = try await process.registry.account(guest.key)
            return RemovalEnd(row: row != .confirmedAbsent, owed: try await process.registry.pendingGuestLeaves(guest.key))
        }
        let end = try next.outcome.get()
        let exchanges = mac.server.exchanges
        return RemovalRound(
            killedAt: killedAt, rooms: rooms, leavesAtKill: leavesAtKill, folderAtKill: folderAtKill,
            leftRooms: Self.leaves(in: exchanges).compactMap { $0.request.path.split(separator: "/").dropLast().last.map(String.init) }
                .compactMap { $0.removingPercentEncoding }, leaves: Self.leaves(in: exchanges).count,
            logouts: exchanges.filter { $0.request.method == .post && $0.request.path == "/_matrix/client/v3/logout" }.count,
            memberships: rooms.map { mac.model.membership(of: guest.model.userId, in: $0) }, rowAtEnd: end.row, owedLeaves: end.owed,
            ledgerViolations: mac.ledger.violations)
    }

    /// The guest's runtime joins `room`, as the window's Join does.
    private static func join(_ room: RoomId, as guest: AccountKey, in app: LifecycleProcess) async throws {
        try await submit(MembershipCommand(room: room, action: .join(via: [])), lane: .serial(.room(room)), as: guest, in: app)
    }

    /// Submits `payload` on `lane` into `account`'s inbox as the window does, and tells the owner.
    static func submit<Payload: CommandPayload>(_ payload: Payload, lane: Lane, as account: AccountKey, in app: LifecycleProcess) async throws {
        let owner = try await app.owner(of: account)
        _ = try await owner.submitter.submit(try Command(payload, lane: lane, origin: .ui))
        owner.commandsSubmitted()
    }

    /// The `/rooms/{id}/leave` requests among `exchanges`.
    private static func leaves(in exchanges: [ServerExchange]) -> [ServerExchange] {
        exchanges.filter { $0.request.method == .post && $0.request.path.hasPrefix("/_matrix/client/v3/rooms/") && $0.request.path.hasSuffix("/leave") }
    }
}

/// What the next launch left of a removed guest.
private struct RemovalEnd: Sendable {
    /// Whether its row exists.
    let row: Bool
    /// The leaves still owed.
    let owed: [RoomId]
}

/// One point of a member account's creation and whether the next launch finishes or undoes it (EI 1.9).
enum CreationKillPoint: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// After the row (`creating(creatingKey)`).
    case afterRow
    /// After the sealing key.
    case afterKey
    /// After the store file was renamed into place.
    case afterStoreFile
    /// After the binding transaction.
    case afterBinding
    /// After the creation transaction, the commit point.
    case afterCreationTransaction
    /// A failure without a kill after the binding, resolved at once.
    case failAfterBinding

    /// The rule armed in the creating process.
    var rule: CrashScopeRule {
        switch self {
        case .afterRow: CrashScopeRule(name: "creation.afterRow", match: .occurrence(1), action: .halt)
        case .afterKey: CrashScopeRule(name: "creation.afterKey", match: .occurrence(1), action: .halt)
        case .afterStoreFile: CrashScopeRule(name: "creation.afterStoreFile", match: .occurrence(1), action: .halt)
        case .afterBinding: CrashScopeRule(name: "creation.afterBinding", match: .occurrence(1), action: .halt)
        case .afterCreationTransaction: CrashScopeRule(name: "creation.afterCreationTransaction", match: .occurrence(1), action: .halt)
        case .failAfterBinding: CrashScopeRule(name: "creation.afterBinding", match: .occurrence(1), action: .fail)
        }
    }

    /// Where the creating process dies.
    var killsAt: String? {
        switch self {
        case .failAfterBinding: nil
        case .afterRow, .afterKey, .afterStoreFile, .afterBinding, .afterCreationTransaction: rule.name
        }
    }

    /// Whether the creation transaction committed, so the account is finished.
    var finishes: Bool {
        self == .afterCreationTransaction
    }

    /// The launch's resolutions: the killed creation's, finished or undone; none after a failure resolved at once.
    func expectedResolutions(of created: AccountKey?) -> [CreationResolution] {
        guard let created, killsAt != nil else {
            return []
        }
        return [CreationResolution(account: created, outcome: finishes ? .finished : .undone)]
    }

    /// The rows once the launch settled: the finished account, `active`; none otherwise.
    func expectedRows(of created: AccountKey?) -> [String] {
        guard let created, finishes else {
            return []
        }
        return ["\(created.rawValue) active"]
    }

    /// The accounts with a Keychain item, a store folder and an owner once the launch settled.
    func expectedItems(of created: AccountKey?) -> Set<AccountKey> {
        guard let created, finishes else {
            return []
        }
        return [created]
    }

    /// The name in test results.
    var testDescription: String {
        rawValue
    }
}

/// What one killed creation left and how the next launch resolved it.
struct CreationRound: Sendable {
    /// Where the creating process died.
    let killedAt: String?
    /// The registry ledger's violations.
    let ledgerViolations: [String]
    /// The account the creation made a row for, if it got that far.
    let created: AccountKey?
    /// What the launch's creation recovery resolved.
    let resolutions: [CreationResolution]
    /// The rows once the launch settled, as `key stage`.
    let rows: [String]
    /// The created accounts whose sealing-key item the Keychain holds.
    let keychainItems: Set<AccountKey>
    /// The created accounts whose store folder exists.
    let storeFolders: Set<AccountKey>
    /// The created accounts the launch owns.
    let owned: Set<AccountKey>
    /// Whether a `/sync` carried the device's token after the kill.
    let syncsWithStoredToken: Bool
    /// `POST /login` requests after the kill.
    let logins: Int
    /// When no account remains, the requests the launch sent; `nil` when one does.
    let requestsWhenNothingRemains: Int?

    /// Runs the creation of `device`'s account killed at `point`, then the next launch to quiescence.
    static func run(_ point: CreationKillPoint, device: ModelAccount, on mac: LifecycleMac) async throws -> CreationRound {
        let session = try LifecycleMac.memberSession(of: device)
        let killed = try await mac.incarnation(rules: [point.rule]) { life in
            let parts = try await life.heldApp()
            let creation = AccountCreation(stores: AppStoreCreation(environment: parts.environment), recovery: parts.environment.creationRecovery)
            _ = try? await creation.create(for: .member(session))
        }
        _ = try killed.outcome.get()
        let killedAt: String? =
            switch killed.end {
            case .survived: nil
            case .killed(let boundary): boundary.point.name
            }
        let requestsAtKill = mac.server.exchanges.count
        let created = mac.ledger.created.first
        let next = try await mac.incarnation { life in
            let app = try await life.launch(.app)
            try await app.settle()
            let resolutions = try app.recoveries.resolutions()
            let rows = try await app.registry.accounts()
            var owned: Set<AccountKey> = []
            for row in rows where await app.runtime.coordinator.runtime(of: row.key) != nil {
                owned.insert(row.key)
            }
            return LaunchReading(resolutions: resolutions, rows: rows.map { "\($0.key.rawValue) \($0.stage)" }, owned: owned)
        }
        let launch = try next.outcome.get()
        let after = Array(mac.server.exchanges.dropFirst(requestsAtKill))
        let accounts = created.map { [$0] } ?? []
        return CreationRound(
            killedAt: killedAt, ledgerViolations: mac.ledger.violations, created: created, resolutions: launch.resolutions, rows: launch.rows,
            keychainItems: Set(accounts.filter { mac.keychain.value(of: MemoryKeychainItem(mac.namespace.sealingKeyItem($0))) != nil }),
            storeFolders: Set(accounts.filter { FilePresenceProbe.exists(StoreLocation(root: mac.paths, account: $0).paths.directory) }),
            owned: launch.owned,
            syncsWithStoredToken: after.contains { $0.request.path == "/_matrix/client/v3/sync" && $0.request.caller == .bearer(device.accessToken) },
            logins: after.filter { $0.request.method == .post && $0.request.path == "/_matrix/client/v3/login" }.count,
            requestsWhenNothingRemains: launch.rows.isEmpty ? after.count : nil)
    }
}

/// A new device's creation killed after its commit, its guest's directory gone, an agent launch and an app launch.
struct RetiredGuestRound: Sendable {
    /// Where the app died.
    let killedAt: String?
    /// The guest's and the new device's stages once the agent settled, as `guest <stage>` and `new <stage>`.
    let afterAgent: [String]
    /// The app launch's creation resolutions, as `new <outcome>` or `<key> <outcome>`.
    let resolutions: [String]
    /// The stages once the app settled.
    let atEnd: [String]
    /// Whether the app ever owned the guest.
    let appOwnedGuest: Bool
    /// The registry ledger's violations.
    let ledgerViolations: [String]

    /// The upgrade onto another device killed after the new device's creation transaction, the guest's directory moved
    /// out of the data root, then the agent's launch and the app's.
    static func run(guest: GuestSeed, on mac: LifecycleMac) async throws -> RetiredGuestRound {
        let killed = try await mac.incarnation(rules: [CreationKillPoint.afterCreationTransaction.rule]) { life in
            let app = try await life.launch(.app)
            try await app.settle(owning: guest.key)
            _ = await app.upgrade.attempt(guest.key, password: LifecycleMac.password, responder: ModelTokenAnswer())
            try? await app.settle { !life.isAlive }
        }
        _ = try killed.outcome.get()
        let killedAt: String? =
            switch killed.end {
            case .survived: nil
            case .killed(let boundary): boundary.point.name
            }
        let directory = StoreLocation(root: mac.paths, account: guest.key).paths.directory
        try FileManager.default.moveItem(at: directory, to: try TestScratch.newFolder(named: "aside").appending(path: "guest", directoryHint: .isDirectory))
        let agent = try await mac.incarnation { life in
            let agent = try await life.launch(.agent)
            try await agent.settle()
            return try await Self.stages(of: guest, in: agent.registry)
        }
        let afterAgent = try agent.outcome.get()
        let app = try await mac.incarnation { life -> RetiredGuestEnd in
            let app = try await life.launch(.app)
            try await app.settle()
            let resolutions = try app.recoveries.resolutions()
            let rows = try await app.registry.accounts()
            let named = resolutions.map { resolution in
                let name = rows.first { $0.key == resolution.account }?.replaces == .replacing(guest.key) ? "new" : resolution.account.rawValue
                return "\(name) \(resolution.outcome == .finished ? "finished" : "\(resolution.outcome)")"
            }
            return RetiredGuestEnd(
                resolutions: named, stages: try await Self.stages(of: guest, in: app.registry),
                ownedGuest: app.log.history(of: guest.key).contains(where: OwningWatch.isOwning))
        }
        let end = try app.outcome.get()
        return RetiredGuestRound(
            killedAt: killedAt, afterAgent: afterAgent, resolutions: end.resolutions, atEnd: end.stages, appOwnedGuest: end.ownedGuest,
            ledgerViolations: mac.ledger.violations)
    }

    /// The guest's stage and the stage of each row replacing it, as `guest <stage>` and `new <stage>`.
    private static func stages(of guest: GuestSeed, in registry: AccountRegistry) async throws -> [String] {
        let rows = try await registry.accounts()
        let guestRows = rows.filter { $0.key == guest.key }.map { "guest \(Self.describe($0.stage))" }
        let newRows = rows.filter { $0.replaces == .replacing(guest.key) }.map { "new \(Self.describe($0.stage))" }
        return guestRows + newRows
    }

    /// `stage` as the test names it.
    private static func describe(_ stage: AccountStage) -> String {
        switch stage {
        case .creating: "creating"
        case .active: "active"
        case .retired(.storeMissing): "retired(storeMissing)"
        case .retired, .softLoggedOut, .loggingOut, .unknown: "\(stage)"
        }
    }
}

/// What the app launch resolved and left.
private struct RetiredGuestEnd: Sendable {
    /// Its creation resolutions.
    let resolutions: [String]
    /// The guest's and the new device's stages.
    let stages: [String]
    /// Whether it owned the guest.
    let ownedGuest: Bool
}

/// How a test makes a store unreadable without removing it.
enum StoreDamage: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// `store.sqlite` with no permission at all.
    case storeFileWithoutPermission
    /// The account directory without its search permission.
    case directoryWithoutSearch

    /// The file or folder whose permission changes, under `store`.
    func target(of store: AccountPaths) -> URL {
        switch self {
        case .storeFileWithoutPermission: store.store
        case .directoryWithoutSearch: store.directory
        }
    }

    /// The damaged permission.
    var damaged: Int {
        switch self {
        case .storeFileWithoutPermission: 0o000
        case .directoryWithoutSearch: 0o600
        }
    }

    /// The permission it had.
    var restored: Int {
        switch self {
        case .storeFileWithoutPermission: 0o600
        case .directoryWithoutSearch: 0o700
        }
    }

    /// The name in test results.
    var testDescription: String {
        rawValue
    }
}

/// A committed creation killed, its store unreadable at the next launch and readable at the one after.
struct UnreadableCreationRound: Sendable {
    /// Where the creating process died.
    let killedAt: String?
    /// The recovery's outcomes while the store was unreadable.
    let whileUnreadable: [String]
    /// The created row's stage kind then.
    let rowsWhileUnreadable: [String]
    /// Whether the Keychain held the created account's item then.
    let itemWhileUnreadable: Bool
    /// The accounts the launch owned then.
    let ownedWhileUnreadable: Int
    /// Whether the store's files were byte for byte as the kill left them, read once readable again.
    let filesUnchanged: Bool
    /// The recovery's outcomes once readable.
    let onceReadable: [String]
    /// The created row's stage kind at the end.
    let rowsAtEnd: [String]
    /// Whether the last launch owned the account.
    let ownedAtEnd: Bool
    /// The registry ledger's violations.
    let ledgerViolations: [String]

    /// Kills `device`'s creation after its creation transaction, damages its store as `damage` says, launches, repairs
    /// the damage and launches again.
    static func run(_ damage: StoreDamage, device: ModelAccount, on mac: LifecycleMac) async throws -> UnreadableCreationRound {
        let session = try LifecycleMac.memberSession(of: device)
        let killed = try await mac.incarnation(rules: [CreationKillPoint.afterCreationTransaction.rule]) { life in
            let parts = try await life.heldApp()
            let creation = AccountCreation(stores: AppStoreCreation(environment: parts.environment), recovery: parts.environment.creationRecovery)
            _ = try? await creation.create(for: .member(session))
        }
        _ = try killed.outcome.get()
        let killedAt: String? =
            switch killed.end {
            case .survived: nil
            case .killed(let boundary): boundary.point.name
            }
        guard let account = mac.ledger.created.first else {
            throw LifecycleFailure.unexpected("the creation made no row")
        }
        let store = StoreLocation(root: mac.paths, account: account).paths
        let before = try StoreFiles.read(store.directory)
        let target = damage.target(of: store).path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: damage.damaged], ofItemAtPath: target)
        let blocked = try await mac.incarnation { life in
            try await Self.launch(account, in: life)
        }
        try FileManager.default.setAttributes([.posixPermissions: damage.restored], ofItemAtPath: target)
        let unreadable = try blocked.outcome.get()
        let unchanged = try StoreFiles.read(store.directory) == before
        let readable = try await mac.incarnation { life in
            try await Self.launch(account, in: life)
        }
        let end = try readable.outcome.get()
        return UnreadableCreationRound(
            killedAt: killedAt, whileUnreadable: unreadable.outcomes, rowsWhileUnreadable: unreadable.stages,
            itemWhileUnreadable: mac.keychain.value(of: MemoryKeychainItem(mac.namespace.sealingKeyItem(account))) != nil,
            ownedWhileUnreadable: unreadable.owned, filesUnchanged: unchanged, onceReadable: end.outcomes, rowsAtEnd: end.stages,
            ownedAtEnd: end.owned == 1, ledgerViolations: mac.ledger.violations)
    }

    /// Launches the app, settles, and reads what its recovery did with `account`, the row's stage kind and how many
    /// accounts it owns.
    private static func launch(_ account: AccountKey, in life: LifecycleIncarnation) async throws -> RecoveryReading {
        let app = try await life.launch(.app)
        try await app.settle()
        let outcomes = try app.recoveries.resolutions().filter { $0.account == account }.map { resolution in
            switch resolution.outcome {
            case .finished: "finished"
            case .undone: "undone"
            case .left(.running): "left: running"
            case .left(.storeUnreadable): "left: unreadable"
            case .notCreating: "not creating"
            case .failed: "failed"
            }
        }
        let stages = try await app.registry.accounts().filter { $0.key == account }.map { row in
            switch row.stage {
            case .creating: "creating"
            case .active: "active"
            case .softLoggedOut, .retired, .loggingOut, .unknown: "\(row.stage)"
            }
        }
        let owned = await app.runtime.coordinator.runtime(of: account) == nil ? 0 : 1
        return RecoveryReading(outcomes: outcomes, stages: stages, owned: owned)
    }
}

/// What one launch's recovery did with an account.
private struct RecoveryReading: Sendable {
    /// The recovery's outcomes for it.
    let outcomes: [String]
    /// Its row's stage kind.
    let stages: [String]
    /// 1 when the launch owns it.
    let owned: Int
}

/// What a launch resolved and left.
private struct LaunchReading: Sendable {
    /// The creation recovery's resolutions.
    let resolutions: [CreationResolution]
    /// The rows, as `key stage`.
    let rows: [String]
    /// The accounts owned.
    let owned: Set<AccountKey>
}

/// Which upgrade path a run kills, with which treatment of the guest's token (the server's answer, `ServerModel`'s port of
/// the proxy's emulation; tuwunel cannot upgrade a guest, EI T7).
enum UpgradeKillRun: String, CaseIterable, Sendable {
    /// In place, the guest's token kept as the full user's.
    case inPlaceKept
    /// In place, the guest's token revoked at the answer.
    case inPlaceRevoked
    /// On another device, the guest's token kept.
    case anotherDeviceKept
    /// On another device, the guest's token revoked at the answer.
    case anotherDeviceRevoked

    /// The server's answer.
    var serverAnswer: FabricTestServer.GuestUpgrade {
        switch self {
        case .inPlaceKept: .inPlace(.kept)
        case .inPlaceRevoked: .inPlace(.revokedAtAnswer)
        case .anotherDeviceKept: .anotherDevice(.kept)
        case .anotherDeviceRevoked: .anotherDevice(.revokedAtAnswer)
        }
    }

    /// Whether the guest's token is revoked at the answer.
    var revokes: Bool {
        switch self {
        case .inPlaceKept, .anotherDeviceKept: false
        case .inPlaceRevoked, .anotherDeviceRevoked: true
        }
    }

    /// Whether the server answers on another device.
    var onAnotherDevice: Bool {
        switch self {
        case .inPlaceKept, .inPlaceRevoked: false
        case .anotherDeviceKept, .anotherDeviceRevoked: true
        }
    }
}

/// Which processes the launch after the kill starts.
enum UpgradeRelaunch: String, CaseIterable, Sendable {
    /// The app alone.
    case app
    /// The agent first, settled and quit, then the app.
    case agentFirst
}

/// One crash point of a run and the end it must reach (EI 1.36's recovery table).
struct UpgradeKillPoint: Sendable, CustomTestStringConvertible {
    /// The run.
    let run: UpgradeKillRun
    /// The processes of the next launch.
    var relaunch = UpgradeRelaunch.app
    /// The point's name.
    let name: String
    /// Whether a `halt` kills the app there, or a `fail` fails the step once without a kill.
    let action: UpgradeKillAction
    /// The end.
    let end: UpgradeEnd

    /// Every point of every run, in production's order per run, under each relaunch.
    static let table: [UpgradeKillPoint] = UpgradeRelaunch.allCases.flatMap { relaunch in
        UpgradeKillRun.allCases.flatMap(points(of:)).map { point in point.relaunched(relaunch) }
    }

    /// This point under `relaunch`.
    func relaunched(_ relaunch: UpgradeRelaunch) -> UpgradeKillPoint {
        var point = self
        point.relaunch = relaunch
        return point
    }

    /// Whether the end lists the keyless new device under the member's other sessions: a member end of an
    /// another-device run.
    var offersKeylessDevice: Bool {
        run.onAnotherDevice && (end == .memberInPlace || end == .memberAfterFinish)
    }

    /// The points of `run` in production's order, each with its end.
    static func points(of run: UpgradeKillRun) -> [UpgradeKillPoint] {
        let lostAnswer: UpgradeEnd = run.revokes ? .memberAfterFinish : .memberInPlace
        guard run.onAnotherDevice else {
            return [
                UpgradeKillPoint(run: run, name: "guestUpgrade.afterRequested", action: .halt, end: .unchangedGuest),
                UpgradeKillPoint(run: run, name: "guestUpgrade.afterAnswer", action: .halt, end: lostAnswer),
                UpgradeKillPoint(run: run, name: "guestUpgrade.afterCredentialsCommitted", action: .halt, end: .memberInPlace),
                UpgradeKillPoint(run: run, name: "guestUpgrade.afterAccessTransition", action: .halt, end: .memberInPlace),
            ]
        }
        let beforeCommit = [
            "guestUpgrade.afterRequested", "guestUpgrade.afterAnswer", "guestUpgrade.beforeAnsweredCommit", "guestUpgrade.afterAnsweredCommit",
            "creation.afterRow", "creation.afterKey", "creation.afterStoreFile", "creation.afterBinding",
        ]
        let kills = beforeCommit.map { name in
            UpgradeKillPoint(run: run, name: name, action: .halt, end: name == "guestUpgrade.afterRequested" ? .unchangedGuest : lostAnswer)
        }
        return kills + [
            UpgradeKillPoint(run: run, name: "creation.afterCreationTransaction", action: .halt, end: .newDevice),
            UpgradeKillPoint(run: run, name: "guestUpgrade.afterJointTransition", action: .halt, end: .newDevice),
            UpgradeKillPoint(run: run, name: "creation.afterBinding", action: .fail, end: lostAnswer),
        ]
    }

    /// Whether the guest is ever `softLoggedOut(.upgradeInterrupted)`: always before "Finish creating your account";
    /// never while the server keeps the guest's token or before the answer revoked it; otherwise when a role meets the
    /// revoked token first, which the table does not fix (EI 1.36: "already, when a role saw the rejection first").
    var interruption: UpgradeInterruption {
        if end.needsFinish {
            return .required
        }
        if !run.revokes || name == "guestUpgrade.afterRequested" {
            return .forbidden
        }
        return .either
    }

    /// The rule armed in the app.
    var rule: CrashScopeRule {
        switch action {
        case .halt: CrashScopeRule(name: name, match: .occurrence(1), action: .halt)
        case .fail: CrashScopeRule(name: name, match: .occurrence(1), action: .fail)
        }
    }

    /// Where the app must die: at the point for a kill, nowhere for a failed step.
    var killsAt: String? {
        switch action {
        case .halt: name
        case .fail: nil
        }
    }

    /// The name in test results.
    var testDescription: String {
        switch action {
        case .halt: "\(relaunch.rawValue) \(run.rawValue) \(name)"
        case .fail: "\(relaunch.rawValue) \(run.rawValue) \(name)=fail"
        }
    }
}

/// Whether a run must, may or must not leave the guest `softLoggedOut(.upgradeInterrupted)` at some commit.
enum UpgradeInterruption: Sendable {
    /// It must, before "Finish creating your account".
    case required
    /// It must not.
    case forbidden
    /// Either, by which role meets the revoked token first.
    case either

    /// Whether `interrupted` (the guest was interrupted at some commit) is what the run allows.
    func admits(_ interrupted: Bool) -> Bool {
        switch self {
        case .required: interrupted
        case .forbidden: !interrupted
        case .either: true
        }
    }
}

/// How a kill point stops the app.
enum UpgradeKillAction: Sendable {
    /// The app dies at the point.
    case halt
    /// The step fails once, without a kill.
    case fail
}

/// Where an upgrade run ends.
enum UpgradeEnd: String, Sendable, Equatable {
    /// The guest as it was: access guest in the registry and the store, `active`, no journal row.
    case unchangedGuest
    /// A member on the guest's own device, through the journal's recovery alone.
    case memberInPlace
    /// A member on the guest's own device, through "Finish creating your account" after
    /// `softLoggedOut(.upgradeInterrupted)`.
    case memberAfterFinish
    /// The new device's account `active` and the guest `retired(.replacedAtUpgrade)`.
    case newDevice
    /// Anything else.
    case other

    /// Whether the end goes through "Finish creating your account".
    var needsFinish: Bool {
        self == .memberAfterFinish
    }
}

/// A guest signed in on a Mac, as guest sign-in leaves it: the server's guest and the account the app created for it.
struct GuestSeed: Sendable {
    /// The guest as the server registered it.
    let model: ModelAccount
    /// The guest's account.
    let key: AccountKey

    /// Registers a guest at the Mac's server and creates its account through `AccountCreation`, in an incarnation of its
    /// own that holds no runtime.
    static func signIn(on mac: LifecycleMac) async throws -> GuestSeed {
        let model = try mac.model.registerGuest()
        let session = try LifecycleMac.guestSession(of: model)
        let created = try await mac.incarnation { life in
            let parts = try await life.heldApp()
            let creation = AccountCreation(stores: AppStoreCreation(environment: parts.environment), recovery: parts.environment.creationRecovery)
            return try await creation.create(for: .guest(session, .serverDefault))
        }
        let key = try created.outcome.get()
        mac.model.bind(key, to: model)
        return GuestSeed(model: model, key: key)
    }
}

/// What one killed upgrade left and how the next launch resolved it.
struct UpgradeRound: Sendable {
    /// Where the app died, by point name.
    let killedAt: String?
    /// The registry ledger's violations over every process.
    let ledgerViolations: [String]
    /// Rows `creating` once the next launch settled.
    let creatingAtEnd: [AccountKey]
    /// Ownable rows whose registry access differs from their store's `credentials.access`.
    let mismatchedAccess: [String]
    /// Retired rows other than a guest replaced at the upgrade.
    let unexpectedlyRetired: [String]
    /// Where the account ended.
    let end: UpgradeEnd
    /// The rows `creating` when the next launch started.
    let creatingAtKill: Set<AccountKey>
    /// The rows the next launch's creation recovery resolved.
    let resolvedAtLaunch: Set<AccountKey>
    /// Whether the guest was ever `softLoggedOut(.upgradeInterrupted)`.
    let interruptedBeforeFinish: Bool
    /// Whether the new store recorded the guest store's salvage `done`.
    let salvaged: Bool
    /// The sources the new store's `carryHeld` recorded.
    let carried: [AccountKey]
    /// Rows, Keychain items or store files of an undone new device that are still there.
    let undoneLeftovers: [String]
    /// The member's sessions other than its own device, as Settings › Accounts lists them; none read for other ends.
    let offeredSessions: [DeviceId]
    /// The devices of the user the server lists without keys, other than the guest's; none read for other ends.
    let keylessServerDevices: [DeviceId]
    /// Whether the guest's row was ownable when the next launch started.
    let guestOwnableAtKill: Bool
    /// Whether an agent launched first owned the guest.
    let agentOwnedGuest: Bool

    /// Runs `point` against `guest` on `mac`: the killed attempt, then the next launch to quiescence.
    static func run(_ point: UpgradeKillPoint, guest: GuestSeed, on mac: LifecycleMac) async throws -> UpgradeRound {
        let killed = try await mac.incarnation(rules: [point.rule]) { life in
            let app = try await life.launch(.app)
            try await app.settle(owning: guest.key)
            _ = await app.upgrade.attempt(guest.key, password: LifecycleMac.password, responder: ModelTokenAnswer())
            if life.isAlive {
                try await app.settle()
            }
        }
        _ = try killed.outcome.get()
        let killedAt: String? =
            switch killed.end {
            case .survived: nil
            case .killed(let boundary): boundary.point.name
            }
        let next = try await mac.incarnation { life in
            try await Self.relaunch(point, guest: guest, on: mac, in: life)
        }
        let reading = try next.outcome.get()
        return UpgradeRound(
            killedAt: killedAt, ledgerViolations: mac.ledger.violations, creatingAtEnd: reading.creatingAtEnd,
            mismatchedAccess: reading.mismatchedAccess, unexpectedlyRetired: reading.unexpectedlyRetired, end: reading.end,
            creatingAtKill: reading.creatingAtLaunch, resolvedAtLaunch: reading.resolvedAtLaunch,
            interruptedBeforeFinish: mac.ledger.stages(of: guest.key).contains(.softLoggedOut(.upgradeInterrupted)), salvaged: reading.salvaged,
            carried: reading.carried, undoneLeftovers: reading.leftovers, offeredSessions: reading.offered, keylessServerDevices: reading.keyless,
            guestOwnableAtKill: reading.guestOwnableAtLaunch, agentOwnedGuest: reading.agentOwnedGuest)
    }

    /// The next launch: the rows as it finds them, the app to quiescence ("Finish creating your account" first when the
    /// guest waits for its password), and what it left.
    private static func relaunch(_ point: UpgradeKillPoint, guest: GuestSeed, on mac: LifecycleMac, in life: LifecycleIncarnation) async throws
        -> RelaunchReading
    {
        let found = try await life.heldApp().environment.registry.accounts()
        let creatingAtLaunch = Set(found.filter { if case .creating = $0.stage { true } else { false } }.map(\.key))
        let replacing = found.filter { $0.replaces == .replacing(guest.key) }.map(\.key)
        let guestOwnable = found.contains { $0.key == guest.key && $0.stage.isOwnable }
        var agentOwned = false
        if case .agentFirst = point.relaunch {
            let agent = try await life.launch(.agent)
            try await agent.settle()
            agentOwned = agent.log.history(of: guest.key).contains(where: OwningWatch.isOwning)
            try await agent.quit()
        }
        let app = try await life.launch(.app)
        try await app.settle()
        let resolved = Set(try app.recoveries.resolutions().map(\.account))
        var finished = false
        if case .found(let row) = try await app.registry.account(guest.key), row.stage == .softLoggedOut(.upgradeInterrupted) {
            mac.answerNextLogin(with: try mac.model.signInAgain(guest.model))
            finished = await app.upgrade.finish(guest.key, password: LifecycleMac.password) == .finished
            try await app.settle()
        }
        let rows = try await app.registry.accounts()
        let end = try await Self.end(of: guest, rows: rows, finished: finished, in: app, on: mac)
        var leftovers: [String] = []
        if point.run.onAnotherDevice, end == .memberInPlace || end == .memberAfterFinish {
            for account in replacing {
                if rows.contains(where: { $0.key == account }) {
                    leftovers.append("row \(account.rawValue)")
                }
                if mac.keychain.value(of: MemoryKeychainItem(mac.namespace.sealingKeyItem(account))) != nil {
                    leftovers.append("item \(account.rawValue)")
                }
                if FilePresenceProbe.exists(StoreLocation(root: mac.paths, account: account).paths.directory) {
                    leftovers.append("files \(account.rawValue)")
                }
            }
        }
        var offered: [DeviceId] = []
        var keyless: [DeviceId] = []
        if point.offersKeylessDevice, end == point.end {
            keyless = mac.model.devices(of: guest.model.userId).filter { $0.id != guest.model.deviceId && !$0.hasKeys }.map(\.id)
            mac.answerDevices(of: guest.model.userId)
            offered = try await app.otherSessions(of: guest.key)
        }
        let newDevice = rows.first { $0.replaces == .replacing(guest.key) && $0.stage == .active }
        var salvage: SalvageReading?
        if let newDevice {
            try await app.settle {
                let reading = try await Self.salvage(of: guest.key, into: newDevice.key, in: app)
                return reading.done && !reading.carried.isEmpty
            }
            salvage = try await Self.salvage(of: guest.key, into: newDevice.key, in: app)
        }
        return RelaunchReading(
            creatingAtLaunch: creatingAtLaunch, resolvedAtLaunch: resolved,
            creatingAtEnd: rows.filter { if case .creating = $0.stage { true } else { false } }.map(\.key),
            mismatchedAccess: rows.filter(\.stage.isOwnable).compactMap { row in
                let stored = mac.ledger.storedAccess(of: row.key)
                let expected: Int64 = row.access == .member ? 1 : 2
                return stored == expected ? nil : "\(row.key.rawValue) \(row.access) with store access \(stored.map(String.init) ?? "unreadable")"
            },
            unexpectedlyRetired: rows.filter { row in
                guard case .retired(let reason) = row.stage else {
                    return false
                }
                return !(row.key == guest.key && reason == .replacedAtUpgrade && end == .newDevice)
            }.map { "\($0.key.rawValue) \($0.stage)" },
            end: end, salvaged: salvage?.done ?? false, carried: salvage?.carried ?? [], leftovers: leftovers, offered: offered, keyless: keyless,
            guestOwnableAtLaunch: guestOwnable, agentOwnedGuest: agentOwned)
    }

    /// Where the guest ended, read from the registry rows and the stores; `finished` says whether "Finish creating your
    /// account" made it a member.
    private static func end(
        of guest: GuestSeed, rows: [RegisteredAccount], finished: Bool, in app: LifecycleProcess, on mac: LifecycleMac
    ) async throws -> UpgradeEnd {
        guard let row = rows.first(where: { $0.key == guest.key }) else {
            return .other
        }
        if case .retired(.replacedAtUpgrade) = row.stage {
            return rows.contains { $0.replaces == .replacing(guest.key) && $0.stage == .active } ? .newDevice : .other
        }
        guard row.stage == .active, row.deviceId == guest.model.deviceId else {
            return .other
        }
        let journal = try await app.owner(of: guest.key).readers.read { snapshot throws(StoreFailure) in
            try GuestUpgradeRecord.read(in: snapshot)
        }.value
        guard case .none = journal else {
            return .other
        }
        let stored = mac.ledger.storedAccess(of: guest.key)
        switch (row.access, stored) {
        case (.guest, 2): return .unchangedGuest
        case (.member, 1): return finished ? .memberAfterFinish : .memberInPlace
        default: return .other
        }
    }

    /// Whether the new store recorded the guest store's salvage `done`, and the sources its `carryHeld` recorded.
    private static func salvage(of guest: AccountKey, into account: AccountKey, in app: LifecycleProcess) async throws -> SalvageReading {
        let read = try await app.owner(of: account).readers.read { snapshot throws(StoreFailure) in
            SalvageRows(progress: try RetiredSalvageRecords.progress(of: guest, in: snapshot), carried: try snapshot.query(CarriedSourcesQuery.all, NoBindings()))
        }.value
        let carried = try read.carried.map { try AccountKey($0) }
        if case .finished(.done, _) = read.progress {
            return SalvageReading(done: true, carried: carried)
        }
        return SalvageReading(done: false, carried: carried)
    }
}

/// What the next launch found and left.
private struct RelaunchReading: Sendable {
    /// Rows `creating` when it started.
    let creatingAtLaunch: Set<AccountKey>
    /// Rows its creation recovery resolved.
    let resolvedAtLaunch: Set<AccountKey>
    /// Rows `creating` once it settled.
    let creatingAtEnd: [AccountKey]
    /// Ownable rows whose access differs from their store's.
    let mismatchedAccess: [String]
    /// Retired rows other than the replaced guest.
    let unexpectedlyRetired: [String]
    /// Where the guest ended.
    let end: UpgradeEnd
    /// Whether the guest store's salvage is done.
    let salvaged: Bool
    /// The carried sources.
    let carried: [AccountKey]
    /// What an undone new device left.
    let leftovers: [String]
    /// The member's other sessions as listed.
    let offered: [DeviceId]
    /// The keyless devices the server lists.
    let keyless: [DeviceId]
    /// Whether the guest's row was ownable when the launch started.
    let guestOwnableAtLaunch: Bool
    /// Whether the agent launched first owned the guest.
    let agentOwnedGuest: Bool
}

/// The new store's salvage and carry of the guest store.
private struct SalvageReading: Sendable {
    /// Whether the salvage is recorded `done`.
    let done: Bool
    /// The sources `carryHeld` recorded.
    let carried: [AccountKey]
}

/// The new store's salvage row of the guest store and its carried sources, as stored.
private struct SalvageRows: Sendable {
    /// The salvage's progress.
    let progress: SalvageProgress
    /// The carried sources' keys.
    let carried: [String]
}

/// The retired guest stores `sync.carryHeld` recorded (DC 9.10).
private enum CarriedSourcesQuery: StoreQuery {
    /// Every one.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One account key.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT account_key FROM carried_from ORDER BY account_key" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Whether a folder exists, for the leftovers of an undone creation.
enum FilePresenceProbe {
    /// Whether `folder` exists.
    static func exists(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.path(percentEncoded: false))
    }
}
