import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import FabricTestTime
import Testing

/// A locked or suspended account as the production app shows it and as its Settings operations end (client-server API
/// "Account locking" and "Account suspension"; ES 1.4.5; DESIGN 3.20.5, 3.20.6, 3.24.8; CR-W12-72): the composition's
/// one `RestrictionBoard` follows the runtime's restriction reports, so the shown account's session and health banner
/// read `restricted` with no sign-in while the server refuses it; a lock is stored in the registry with the server's
/// reason, so a relaunch starts locked, and the first `/sync` the server answers clears it; a device sign-out the
/// server refuses for a restriction ends naming it and frees the account-security lane. Weaker oracle: the answers are
/// scripted as a spec-following server sends them; tuwunel cannot lock or suspend an account through its client API.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RestrictionSurfaceCompositionTests {
    /// The server's reason in the scripted lock.
    static let lockReason = UserText("This account has been locked")
    /// The device the account signs out.
    static let oldDevice = try! DeviceId("OLDLAPTOP")
    /// The path of a device sign-out.
    static let deleteDevicesPath = "/_matrix/client/v3/delete_devices"

    /// `/sync` answered `401 M_USER_LOCKED` with `soft_logout: true` once the owner started (its first poll held until
    /// then, so the lock is the first answer it reads): the shown account's banner is the restricted session with no
    /// action (no Sign In Again), its session reads the lock with the server's reason, and the registry stores the
    /// lock. A later `200` to `/sync` clears all three.
    @Test func lockedAnswerShowsRestrictedAndOffersNoSignIn() async throws {
        // Arrange
        let clock = ManualTimeSource()
        let open = try await OpenWindow.launch(rooms: 1, time: clock, syncJitter: .none)
        await open.waitUntilOwned()
        open.scene.transport.answer(.get, AccountRestrictionCompositionTests.syncPath, status: 401, body: AccountRestrictionCompositionTests.lockedBody)
        AccountRestrictionCompositionTests.refuseTheOwnersStartAsLocked(on: open.scene.transport)
        let process = try #require(open.composition.process)
        let health = open.session.health
        let key = open.account.key
        await open.scene.settle { health.selection == .banner(.session(.restricted(.locked))) }
        let banner = health.selection
        let restriction = process.restrictions.restriction(of: key)
        let stored = await Self.storedLock(of: key, in: open) { $0 != .unlocked }
        await open.scene.waitForSleeper(ahead: AccountRestrictionCompositionTests.lockedBackoff)

        // Act
        open.scene.transport.answer(.get, AccountRestrictionCompositionTests.syncPath, status: 200, body: #"{"next_batch":"lifted"}"#)
        AccountRestrictionCompositionTests.acceptTheOwnersStart(on: open.scene.transport)
        await clock.advance(by: AccountRestrictionCompositionTests.lockedBackoff)
        await open.scene.settle { health.selection == .none }
        let cleared = await Self.storedLock(of: key, in: open) { $0 == .unlocked }
        let afterwards = process.restrictions.restriction(of: key)
        await open.close()

        // Assert
        #expect(banner == .banner(.session(.restricted(.locked))))
        #expect(HealthBanner.session(.restricted(.locked)).action == .none)
        #expect(restriction == .restricted(.locked, reason: Self.lockReason))
        #expect(stored == .locked(AccountLock(reason: Self.lockReason)))
        #expect(cleared == .unlocked)
        #expect(afterwards == .unrestricted)
    }

    /// A send refused with `403 M_USER_SUSPENDED` makes the shown account's banner the suspended session; a suspension
    /// is never stored, so the registry holds no lock.
    @Test func suspendedSendShowsSuspended() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let process = try #require(open.composition.process)
        let room = AccountRestrictionCompositionTests.refusedRoom
        open.scene.transport.answer(
            .put, pathPrefix: AccountRestrictionCompositionTests.sendPrefix(room), status: 403, body: AccountRestrictionCompositionTests.suspendedBody)
        let send = AccountRestrictionCompositionTests.message("refused", in: room)
        let health = open.session.health

        // Act
        _ = try await open.session.surface.sends.submit(send, origin: .ui)
        await open.scene.settle { health.selection == .banner(.session(.restricted(.suspended))) }
        let banner = health.selection
        let restriction = process.restrictions.restriction(of: open.account.key)
        let stored = try await process.registry.lock(of: open.account.key)
        let list = open.session.list
        let waits = { list.displayed.first { $0.id == room }.map { if case .waitingSuspended = $0.preview { true } else { false } } ?? false }
        await open.scene.settle { waits() }
        let rowWaits = waits()
        await open.close()

        // Assert
        #expect(banner == .banner(.session(.restricted(.suspended))))
        #expect(rowWaits)
        #expect(restriction == .restricted(.suspended, reason: UserText("You cannot perform this action while suspended.")))
        #expect(stored == .unlocked)
    }

    /// A lock the agent stored while the app was closed (the registry's `account_lock`, written by the agent's registry
    /// writer) is on the board when the app launches, before any request of this process was refused, and the owner's
    /// restriction watch starts locked from it; the first `/sync` the server answers proves it lifted, which clears the
    /// board and the stored lock.
    @Test func lockTheAgentStoredShowsLockedFromLaunchUntilSyncSucceeds() async throws {
        // Arrange
        let clock = ManualTimeSource()
        let open = try await OpenWindow.launch(rooms: 1, time: clock, syncJitter: .none) { scene, account in
            let agent = try await AccountRegistry.open(scene.paths, writer: .agent, profile: .host, signals: NoProcessSignals())
            try await agent.storeLock(AccountLock(reason: UserText("Locked while you were away")), for: account.key)
            scene.transport.answer(.get, AccountRestrictionCompositionTests.syncPath, status: 401, body: Self.lockedBody(reason: "Locked while you were away"))
            AccountRestrictionCompositionTests.refuseTheOwnersStartAsLocked(on: scene.transport, body: Self.lockedBody(reason: "Locked while you were away"))
        }
        let process = try #require(open.composition.process)
        let key = open.account.key
        let atLaunch = process.restrictions.restriction(of: key)
        await open.waitUntilOwned()
        let runtime = try await AccountRestrictionCompositionTests.runtime(open)
        let watched = runtime.restrictions.current
        let health = open.session.health
        await open.scene.settle { health.selection == .banner(.session(.restricted(.locked))) }
        await open.scene.waitForSleeper(ahead: AccountRestrictionCompositionTests.lockedBackoff)

        // Act
        open.scene.transport.answer(.get, AccountRestrictionCompositionTests.syncPath, status: 200, body: #"{"next_batch":"lifted"}"#)
        AccountRestrictionCompositionTests.acceptTheOwnersStart(on: open.scene.transport)
        await clock.advance(by: AccountRestrictionCompositionTests.lockedBackoff)
        await open.scene.settle { health.selection == .none }
        let cleared = await Self.storedLock(of: key, in: open) { $0 == .unlocked }
        await open.close()

        // Assert
        #expect(atLaunch == .restricted(.locked, reason: UserText("Locked while you were away")))
        #expect(watched == .restricted(.locked))
        #expect(cleared == .unlocked)
        #expect(process.restrictions.restriction(of: key) == .unrestricted)
    }

    /// A lock the server lifted while the app was closed: the stored lock is on the board at launch, and the first
    /// `/sync` the server answers, though nothing refused a request in this process, proves it lifted, because the
    /// owner's restriction watch started from it; the board and the stored lock clear. Until then `/sync` is answered
    /// `503`, so nothing is answered before the clock moves.
    @Test func lockLiftedWhileClosedClearsAtTheFirstAnsweredSync() async throws {
        // Arrange
        let clock = ManualTimeSource()
        let open = try await OpenWindow.launch(rooms: 1, time: clock, syncJitter: .none) { scene, account in
            let agent = try await AccountRegistry.open(scene.paths, writer: .agent, profile: .host, signals: NoProcessSignals())
            try await agent.storeLock(AccountLock(reason: nil), for: account.key)
            scene.transport.answer(.get, AccountRestrictionCompositionTests.syncPath, status: 503, body: "{}")
            AccountRestrictionCompositionTests.refuseTheOwnersStart(on: scene.transport, status: 503, body: SceneAnswer.unavailableBody)
        }
        let process = try #require(open.composition.process)
        let key = open.account.key
        let atLaunch = process.restrictions.restriction(of: key)
        await open.waitUntilOwned()
        let backoff = RetryPolicy.backoff(profile: .userVisible, attempt: .first, jitter: .none)
        await open.scene.waitForSleeper(ahead: backoff)

        // Act
        open.scene.transport.answer(.get, AccountRestrictionCompositionTests.syncPath, status: 200, body: #"{"next_batch":"after"}"#)
        AccountRestrictionCompositionTests.acceptTheOwnersStart(on: open.scene.transport)
        await clock.advance(by: backoff)
        let cleared = await Self.storedLock(of: key, in: open) { $0 == .unlocked }
        await open.scene.settle { process.restrictions.restriction(of: key) == .unrestricted }
        await open.close()

        // Assert
        #expect(atLaunch == .restricted(.locked, reason: nil))
        #expect(cleared == .unlocked)
        #expect(process.restrictions.restriction(of: key) == .unrestricted)
    }

    /// Signing out another device while the account is suspended (`403 M_USER_SUSPENDED` on `POST /delete_devices`)
    /// ends with the suspension named, not as a session that needs attention.
    @Test func deviceDeletionRefusedForSuspensionReportsRestriction() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        open.scene.transport.answer(.post, Self.deleteDevicesPath, status: 403, body: AccountRestrictionCompositionTests.suspendedBody)
        open.scene.transport.answer(.get, SettingsCompositionTests.authMetadataPath, status: 404, body: SettingsCompositionTests.noOAuth)
        let sessions = try Self.deviceSessions(open)

        // Act
        let outcome = await open.scene.settled { await sessions.signOut([Self.oldDevice], responder: LateSheet()) }
        await open.close()

        // Assert
        #expect(outcome == .failed(.accountRestricted(.suspended)))
    }

    /// A device sign-out the server accepts while its `GET /devices` keeps listing the device (a slow server, a proxy
    /// serving a cached list) is sent once, never again however long the list lags, and the sessions pane says the
    /// server still lists the session.
    @Test func signOutOfADeviceTheServerKeepsListingIsSentOnceAndSaysSo() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let transport = open.scene.transport
        transport.answer(.post, Self.deleteDevicesPath, status: 200, body: "{}")
        transport.answer(.get, SettingsCompositionTests.authMetadataPath, status: 404, body: SettingsCompositionTests.noOAuth)
        transport.answer(
            .get, "/_matrix/client/v3/devices", status: 200, body: #"{"devices":[{"device_id":"APPROLEDEV"},{"device_id":"\#(Self.oldDevice.rawValue)"}]}"#)
        let sessions = try Self.deviceSessions(open)

        // Act
        let outcome = await open.scene.settled { await sessions.signOut([Self.oldDevice], responder: LateSheet()) }
        let ended = await open.scene.rest()
        let deletions = transport.count(.post, Self.deleteDevicesPath)
        await open.close()

        // Assert
        #expect(outcome == .stillListed)
        #expect(ended == .resting)
        #expect(deletions == 1)
        #expect(SessionsCopy.notice(.stillListed) == SessionsCopy.stillListed)
    }

    /// After a device sign-out the server refused for a suspension, the refused operation no longer heads the
    /// account-security lane: no `account.deleteDevices` intent is left, and the next operation (a rename) runs and
    /// succeeds instead of waiting behind it.
    @Test func restrictedOperationFreesTheAccountSecurityLane() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let transport = open.scene.transport
        transport.answer(.post, Self.deleteDevicesPath, status: 403, body: AccountRestrictionCompositionTests.suspendedBody)
        transport.answer(.get, SettingsCompositionTests.authMetadataPath, status: 404, body: SettingsCompositionTests.noOAuth)
        transport.answer(.put, "/_matrix/client/v3/devices/\(Self.oldDevice.rawValue)", status: 200, body: "{}")
        let sessions = try Self.deviceSessions(open)
        let refused = await open.scene.settled { await sessions.signOut([Self.oldDevice], responder: LateSheet()) }

        // Act
        let left = try await open.scene.intentStates("account.deleteDevices", of: open.account.key)
        let renamed = await open.scene.settled { await sessions.rename(Self.oldDevice, to: "Old laptop") }
        await open.close()

        // Assert
        #expect(refused == .failed(.accountRestricted(.suspended)))
        #expect(left == [])
        #expect(renamed == .done)
    }

    /// Creating the cross-signing identity while the account is locked (`401 M_USER_LOCKED` with `soft_logout: true` on
    /// `POST /keys/device_signing/upload` and on `/sync`) ends with the lock named, not as an internal fault; the
    /// operation stays parked for its journal to resume when the lock lifts.
    @Test func securityOperationRefusedForLockReportsRestriction() async throws {
        // Arrange
        let clock = ManualTimeSource()
        let open = try await OpenWindow.launch(rooms: 1, time: clock, syncJitter: .none) { scene, _ in
            scene.transport.answer(.get, AccountRestrictionCompositionTests.syncPath, status: 401, body: AccountRestrictionCompositionTests.lockedBody)
            AccountRestrictionCompositionTests.refuseTheOwnersStartAsLocked(on: scene.transport)
        }
        await open.waitUntilOwned()
        open.scene.transport.answer(
            .post, "/_matrix/client/v3/keys/device_signing/upload", status: 401, body: AccountRestrictionCompositionTests.lockedBody)
        let surface = open.session.surface
        let device = OwnDevice(user: surface.account.userId, device: surface.account.deviceId, account: surface.key)
        let operations = OwnerOperations(
            owner: surface.owner, readers: surface.readers, feed: surface.feed,
            context: UIAContext(homeserver: surface.account.homeserver, user: .user(surface.account.userId.rawValue)), opener: RecordedPages())
        let gateway = SecurityGateway(
            device: device, owner: surface.owner, readers: surface.readers, operations: operations, commands: surface.commands,
            feed: surface.feed, time: open.scene.time.timeSource, verify: { _ in .stoppedWaiting })

        // Act
        let result = await open.scene.settled { await gateway.perform(.bootstrapCrossSigning, consent: nil, responder: LateSheet()) }
        let uploads = open.scene.transport.count(.post, "/_matrix/client/v3/keys/device_signing/upload")
        await open.close()

        // Assert
        #expect(result == .failed(.accountRestricted(.locked)))
        #expect(uploads == 1)
    }

    /// The Settings › Accounts sessions of the shown account, built as `AccountSettings` builds them: the production
    /// `OwnerOperations` over the account's owner, its restriction read from the owner.
    static func deviceSessions(_ open: OpenWindow) throws -> DeviceSessions {
        let process = try #require(open.composition.process)
        let surface = open.session.surface
        let device = OwnDevice(user: surface.account.userId, device: surface.account.deviceId, account: surface.key)
        let operations = OwnerOperations(
            owner: surface.owner, readers: surface.readers, feed: surface.feed,
            context: UIAContext(homeserver: surface.account.homeserver, user: .user(surface.account.userId.rawValue)), opener: RecordedPages())
        let offer = OldSessionsOffer(
            own: device, registry: process.registry, paths: process.system.paths, homeserver: surface.account.homeserver, readers: surface.readers)
        let reads = AccountReads(
            context: OperationContext(
                sender: process.environment.network.sender, account: surface.key, user: surface.account.userId, homeserver: surface.account.homeserver,
                facts: StoredPolicyFacts(readers: surface.readers, access: surface.account.access)))
        return DeviceSessions(
            device: device, sender: process.environment.network.sender, operations: operations, offer: offer, commands: surface.commands,
            restrictions: surface.owner, permissions: open.session.settings.serverPermissions, reads: reads, readers: surface.readers)
    }

    /// The spec's lock with `reason`.
    static func lockedBody(reason: String) -> String {
        #"{"errcode":"M_USER_LOCKED","error":"\#(reason)","soft_logout":true}"#
    }

    /// The registry's lock of `account` once `accept` takes it, read as `open`'s scene settles (a lock's store and
    /// removal are the composition's own commits); the last lock read, with the issue recorded, when the scene comes to
    /// rest first.
    static func storedLock(of account: AccountKey, in open: OpenWindow, until accept: (StoredLock) -> Bool) async -> StoredLock? {
        let registry = open.composition.process?.registry
        var lock: StoredLock?
        await open.scene.settle(untilAsync: {
            lock = try? await registry?.lock(of: account)
            return lock.map(accept) ?? false
        })
        return lock
    }
}

/// Signals that go nowhere: the agent's registry in a test that has no agent process.
private struct NoProcessSignals: ProcessSignals {
    /// Drops `signal`.
    func post(_ signal: ProcessSignal) {}

    /// No other process.
    func incoming() -> TrackedStream<ProcessSignal> {
        .ended()
    }
}
