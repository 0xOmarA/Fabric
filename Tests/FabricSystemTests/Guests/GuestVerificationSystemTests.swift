import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// What a guest keeps through an upgrade onto another device (EI 1.36, EI 1.12 `heldVerificationsSigned`, EI 1.11
/// salvage; PLAN W12.4) on a `ProcessRig`: the people it verified by SAS as a guest, signed by the member's new
/// user-signing key from the new device's store. A guest on a Mac of its own (an app host) and a Fabric member on
/// another; tuwunel cannot upgrade a guest (EI T7), so the guest host's listener's upgrade emulation performs it
/// (weaker oracle, ES 4.2), but tuwunel checks every uploaded signature (EI 1.24) and its `/keys/query` is the oracle of
/// the signing. Each case is one run of the deleted profile sweep's `plain` profile (docs/TESTING.md rule 7: no
/// profile sweeps; the server-quirk cases of the guest module are I-GUEST's `ServerFace` cases).
@Suite(.scratchDirectory)
struct GuestVerificationSystemTests {
    /// On another device: member B, whom the guest verified by SAS before the upgrade, is signed by the new account's
    /// user-signing key, with the signature that tuwunel's `/keys/query` returns, once the rig settled after the
    /// upgrade and its clocks passed the salvage's first retry. The guest's owner releases the guest store once the rig
    /// settled; the new store's salvage records the guest store `done` and copies B's verified pin only once that owner
    /// can no longer commit to it, so a last chunk that ran while the owner still held the store's lock (the two
    /// leases start and end in the same moment of the app) waits out the drain's first backoff (EI 1.11 build note d),
    /// and the copied pin marks `heldVerificationsSigned` again, which signs it.
    @Test func upgradeOntoAnotherDeviceSignsTheGuestsVerifications() async throws {
        try await GuestSystem.with { guests in
            // Arrange
            let verified = try await VerifiedGuest.make(in: guests, guestMac: "guest-first", peerMac: "peer-first")
            try await guests.emulate(.anotherDevice, oldToken: .kept, on: verified.app)

            // Act
            let outcome = try await guests.upgrade(verified.guest, through: verified.app)
            try await guests.rig.settle()
            try await verified.requireGuestReleased(in: guests)
            try await guests.rig.advance(by: GuestSystem.salvageRetry)
            let replacing = try verified.replacingAccount(in: guests)
            let salvage = try await verified.app.salvage(of: replacing)
            let signed = try await guests.masterSignatures(of: verified.peer.user.userID, signedBy: verified.guest.user.userID, asking: verified.guest.user)

            // Assert
            #expect(verified.sasVerified)
            #expect(outcome == "upgradedOnNewDevice")
            #expect(salvage.filter { $0.state == "done" }.map(\.source) == [verified.guest.key.rawValue])
            #expect(signed.signedByCurrentUserSigningKey)
        }
    }

    /// The app that performs the upgrade holds salvage back (`salvage.beforeCommit=fail`, armed at its launch) until
    /// `heldVerificationsSigned` is done with nothing to sign: B is not signed by the new user-signing key. The next
    /// launch on that Mac, without the rule, runs salvage, which copies B's verified pin and opens the item again, and
    /// once the rig settled B is signed and `retired_salvage` records the guest store `done`; the guest store's bytes
    /// never change after its retirement, through both launches. Weaker than the deleted single run, which launched a
    /// third app to see that a later launch runs no salvage chunk: a `ProcessRig` runs at most three hosts and this
    /// case needs B's; the salvage's record stays `done` with its merged count (read from the store after the second
    /// launch quit), and that a done source runs no chunk again is `SalvageRetiredJobTests`' in process.
    @Test func heldSalvageSignsTheGuestsVerificationsOnlyAtTheNextLaunch() async throws {
        try await GuestSystem.with { guests in
            // Arrange
            let held = [CrashPointRule(name: "salvage.beforeCommit", index: .any, action: .fail)]
            let verified = try await VerifiedGuest.make(in: guests, guestMac: "guest-second", peerMac: "peer-second", crashPoints: held)
            try await guests.emulate(.anotherDevice, oldToken: .kept, on: verified.app)

            // Act
            let outcome = try await guests.upgrade(verified.guest, through: verified.app)
            try await guests.rig.settle()
            try await verified.requireGuestReleased(in: guests)
            let replacing = try verified.replacingAccount(in: guests)
            let itemWhileHeld = try await verified.app.bootstrapState("heldVerificationsSigned", of: replacing)
            let salvageWhileHeld = try await verified.app.salvage(of: replacing)
            let signedWhileHeld = try await guests.masterSignatures(
                of: verified.peer.user.userID, signedBy: verified.guest.user.userID, asking: verified.guest.user)
            try await verified.app.quit()
            let guestStore = guests.directory(of: verified.guest.key, on: verified.mac)
            let guestDigests = try RootFiles.digests(of: ["store.sqlite", "store.sqlite-wal"], in: guestStore)
            let salvaging = try await guests.launchApp(on: verified.mac)
            _ = try await salvaging.waitForOwning(replacing)
            try await guests.rig.settle()
            let salvaged = try await salvaging.salvage(of: replacing)
            let signed = try await guests.masterSignatures(of: verified.peer.user.userID, signedBy: verified.guest.user.userID, asking: verified.guest.user)
            try await salvaging.quit()
            let recorded = try VerifiedGuest.salvageRows(of: replacing, in: guests, on: verified.mac)
            let guestDigestsAfter = try RootFiles.digests(of: ["store.sqlite", "store.sqlite-wal"], in: guestStore)

            // Assert
            #expect(verified.sasVerified)
            #expect(outcome == "upgradedOnNewDevice")
            #expect(itemWhileHeld == "done")
            #expect(!salvageWhileHeld.contains { $0.state == "done" })
            #expect(!signedWhileHeld.signedByCurrentUserSigningKey)
            #expect(salvaged.filter { $0.state == "done" }.map(\.source) == [verified.guest.key.rawValue])
            #expect(signed.signedByCurrentUserSigningKey)
            #expect(recorded == salvaged.map { "\($0.source)|\($0.state)|\($0.merged)" })
            #expect(!guestDigests.isEmpty)
            #expect(guestDigestsAfter == guestDigests)
        }
    }
}

/// A guest on a Mac of its own that verified member B by a request-less to-device SAS: B and the guest share an encrypted
/// room B created that guests may join.
struct VerifiedGuest: Sendable {
    /// The guest's Mac.
    let mac: TestMac
    /// The guest's app host.
    let app: ProcessRigHost
    /// The guest.
    let guest: SystemGuest
    /// Member B.
    let peer: SasParty
    /// Whether the SAS with B ended verified on both sides.
    let sasVerified: Bool

    /// Makes the guest on the Mac named `guestMac` (its app host armed with `crashPoints`), B on the Mac named
    /// `peerMac`, and the verification.
    static func make(in guests: GuestSystem, guestMac: String, peerMac: String, crashPoints: [CrashPointRule] = []) async throws -> VerifiedGuest {
        let rig = guests.rig
        let mac = try rig.anotherMac(named: guestMac)
        let app = try await guests.launchApp(on: mac, crashPoints: crashPoints)
        let guest = try await guests.signInGuest(through: app, on: mac)
        let peer = try await member(named: peerMac, in: guests)
        let room = try await guests.guestRoom(by: peer.user, encrypted: true)
        try await guests.join(guest, to: room, through: app, seenBy: peer.user)
        let guestParty = SasParty(host: app, account: guest.key, user: guest.user)
        _ = try await rig.converge("the guest knows \(peer.user.userID.rawValue)'s device", hosts: [app, peer.host]) {
            try await app.probe("devices", account: guest.key).member("devices").elements().contains { device in
                (try? device.decode(String.self, at: "device")) == peer.user.deviceID.rawValue
            } ? true : nil
        }
        let sas = try await FabricSas.run(guestParty, peer, in: rig)
        return VerifiedGuest(mac: mac, app: app, guest: guest, peer: peer, sasVerified: sas.requester == "done.verified" && sas.responder == "done.verified")
    }

    /// A member signed in on a Mac of its own; once the rig settled its cross-signing is bootstrapped (checked) and its
    /// first sync committed.
    private static func member(named name: String, in guests: GuestSystem) async throws -> SasParty {
        let rig = guests.rig
        let user = try await rig.tenant.registerUser(prefix: name.replacingOccurrences(of: "-", with: ""))
        let host = try await guests.launchApp(on: try rig.anotherMac(named: name))
        let account = try await rig.signIn(user, through: host)
        _ = try await host.waitForOwning(account.key)
        try await rig.settle()
        let published = try await PublishedIdentity.of(account, on: rig.tenant)
        guard published.master != nil, published.deviceSigned, try await host.syncToken(of: account.key) != nil else {
            throw HarnessFailure.malformed(what: "member \(name)", reason: "not bootstrapped and synced once the rig settled")
        }
        return SasParty(host: host, account: account.key, user: user)
    }

    /// Throws, naming the guest's ownership states on its app, unless the guest's owner there released the guest store
    /// once the rig settled after the upgrade (its last state `observing`): an owner still yielding would hold the
    /// store's lock against the new device's salvage, and the app's quit would wait for it at the rig's teardown. Before
    /// it throws, the rig's clocks pass the sync loop's first restart backoff, the wait such a yield was found in
    /// (CR-W13-176), so the teardown ends the hosts and the failure is reported rather than left to the runner's
    /// watchdog.
    func requireGuestReleased(in guests: GuestSystem) async throws {
        let states = app.events(named: "ownership").compactMap { OwnershipEvent($0) }.filter { $0.account == guest.key }
        guard states.last?.state == "observing" else {
            try await guests.rig.advance(by: GuestSystem.syncRestart)
            let shown = states.map { [$0.state, $0.reason].compactMap(\.self).joined(separator: " ") }
            throw HarnessFailure.malformed(what: "the guest's owner after the upgrade", reason: "not observing once the rig settled: \(shown)")
        }
    }

    /// The new device's account that replaced the guest, `active` in the guest's Mac's registry.
    func replacingAccount(in guests: GuestSystem) throws -> AccountKey {
        guard let row = try guests.registry(on: mac).first(where: { $0.replaces == guest.key && $0.stage == .active }) else {
            throw HarnessFailure.malformed(what: "the account that replaces the guest", reason: "\(try guests.registry(on: mac))")
        }
        return row.account
    }

    /// `account`'s `retired_salvage` rows on `mac`, as `source|state|merged` read by the system's `sqlite3` while no
    /// host holds the store.
    static func salvageRows(of account: AccountKey, in guests: GuestSystem, on mac: TestMac) throws -> [String] {
        try DatabaseWriteLock.values(
            of: "SELECT source_key || '|' || CASE state WHEN 1 THEN 'running' WHEN 2 THEN 'done' ELSE 'unreadable' END || '|' || merged FROM retired_salvage ORDER BY source_key",
            in: guests.directory(of: account, on: mac).appending(path: "store.sqlite", directoryHint: .notDirectory))
    }
}
