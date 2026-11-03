import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// What a guest keeps through an upgrade onto another device (EI 1.36, EI 1.12 `heldVerificationsSigned`, EI 1.11
/// salvage; PLAN W12.4): the people it verified by SAS as a guest, signed by the member's new user-signing key from the
/// new device's store. A guest on a Mac of its own (app host) and a Fabric member on another; tuwunel cannot upgrade a
/// guest (EI T7), so the proxy's upgrade emulation performs it (weaker oracle, ES 4.2), but tuwunel checks every uploaded
/// signature (EI 1.24) and its `/keys/query` is the oracle of the signing. The SAS is driven before the proxy profile is
/// set; each case runs plain and under the `spec-minimum` and `hostile` proxy profiles from then on.
@Suite(.serialized, .scratchDirectory)
struct GuestVerificationSystemTests {
    /// On another device: member B, whom the guest verified by SAS before the upgrade, is signed by the new account's
    /// user-signing key, with the signature that tuwunel's `/keys/query` returns, in two runs. In the first, the new
    /// store's salvage commits before `heldVerificationsSigned` is evaluated. In the second, the app that performs the
    /// upgrade holds salvage back (`salvage.beforeCommit=fail`) until the item is done with nothing to sign; the next
    /// launch, without the rule, runs salvage, which copies B's verified pin and opens the item again, and B is signed; a
    /// third launch runs no salvage chunk (`retired_salvage` records the guest store `done` and its merged count stays),
    /// and the guest store's bytes never change after its retirement.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(30)), arguments: SalvageProfile.allCases)
    func upgradeOntoAnotherDeviceSignsTheGuestsVerifications(_ profile: SalvageProfile) async throws {
        try await GuestSystem.with(.plain) { guests in
            // Arrange
            let scenario = guests.scenario
            let first = try await VerifiedGuest.make(in: guests, guestMac: "guest-first", peerMac: "peer-first")
            let second = try await VerifiedGuest.make(in: guests, guestMac: "guest-second", peerMac: "peer-second")
            try await scenario.proxy.setProfiles(profile.profiles, for: .userAgentPrefix("Fabric"))
            try await guests.emulate(.anotherDevice, oldToken: .kept)

            // Act
            let firstOutcome = try await guests.upgrade(first.guest, through: first.app)
            let firstNew = try await first.replacingAccount(in: guests)
            let firstSalvage = try await first.waitForSalvage(of: firstNew)
            let firstSigned = try await first.waitForSignature(of: first.peer.user, account: firstNew)
            try await second.app.arm("salvage.beforeCommit=fail")
            let secondOutcome = try await guests.upgrade(second.guest, through: second.app)
            let secondNew = try await second.replacingAccount(in: guests)
            try await eventually("heldVerificationsSigned is done before salvage", timeout: .seconds(150), interval: .milliseconds(200)) {
                try await second.app.bootstrapState("heldVerificationsSigned", of: secondNew) == "done"
            }
            let salvageWhileHeld = try await second.app.salvage(of: secondNew)
            let signedWhileHeld = try await scenario.masterSignatures(
                of: second.peer.user.userID, signedBy: second.guest.user.userID, asking: second.guest.user)
            try await second.app.quit()
            let guestStore = guests.directory(of: second.guest.key, on: second.mac)
            let guestDigests = try RootFiles.digests(of: ["store.sqlite", "store.sqlite-wal"], in: guestStore)
            let salvaging = try await scenario.launch(.app, on: second.mac)
            let secondSalvage = try await VerifiedGuest.waitForSalvage(of: secondNew, through: salvaging)
            let secondSigned = try await second.waitForSignature(of: second.peer.user, account: secondNew, host: salvaging)
            try await salvaging.quit()
            let third = try await scenario.launch(.app, on: second.mac)
            try await third.waitForOwning(secondNew, timeout: .seconds(90))
            try await eventually("the third launch's owner commits a sync", timeout: .seconds(90), interval: .milliseconds(200)) {
                try await third.syncToken(of: secondNew) != nil
            }
            let thirdSalvage = try await third.salvage(of: secondNew)
            try await third.quit()
            let guestDigestsAfter = try RootFiles.digests(of: ["store.sqlite", "store.sqlite-wal"], in: guestStore)

            // Assert
            #expect(first.sasVerified)
            #expect(second.sasVerified)
            #expect(firstOutcome == "upgradedOnNewDevice")
            #expect(firstSalvage.source == first.guest.key.rawValue)
            #expect(firstSigned.signedByCurrentUserSigningKey)
            #expect(secondOutcome == "upgradedOnNewDevice")
            #expect(!salvageWhileHeld.contains { $0.state == "done" })
            #expect(!signedWhileHeld.signedByCurrentUserSigningKey)
            #expect(secondSalvage.source == second.guest.key.rawValue)
            #expect(secondSigned.signedByCurrentUserSigningKey)
            #expect(thirdSalvage == [secondSalvage])
            #expect(!guestDigests.isEmpty)
            #expect(guestDigestsAfter == guestDigests)
        }
    }
}

/// A guest on a Mac of its own that verified member B by a request-less to-device SAS: B and the guest share an encrypted
/// room B created that guests may join.
struct VerifiedGuest: Sendable {
    /// The scenario.
    let scenario: SystemScenario
    /// The guest's Mac.
    let mac: TestMac
    /// The guest's app host.
    let app: SystemHost
    /// The guest.
    let guest: SystemGuest
    /// Member B.
    let peer: SasParty
    /// Whether the SAS with B ended verified on both sides.
    let sasVerified: Bool

    /// Makes the guest on the Mac named `guestMac`, B on the Mac named `peerMac`, and the verification.
    static func make(in guests: GuestSystem, guestMac: String, peerMac: String) async throws -> VerifiedGuest {
        let scenario = guests.scenario
        let mac = try scenario.anotherMac(named: guestMac)
        let app = try await scenario.launch(.app, on: mac)
        let guest = try await guests.signInGuest(through: app, on: mac)
        let peer = try await member(named: peerMac, in: scenario)
        let room = try await guests.guestRoom(by: peer.user, encrypted: true)
        try await guests.join(guest, to: [room], through: app, seenBy: peer.user)
        let guestParty = SasParty(host: app, account: guest.key, user: guest.user)
        try await knows(peer.user, at: guestParty)
        let sas = try await FabricSas.run(
            guestParty, peer, target: ["target": "legacyDevice", "user": .string(peer.user.userID.rawValue), "device": .string(peer.user.deviceID.rawValue)],
            in: scenario)
        return VerifiedGuest(
            scenario: scenario, mac: mac, app: app, guest: guest, peer: peer,
            sasVerified: sas.requester == "done.verified" && sas.responder == "done.verified")
    }

    /// A member provisioned on a Mac of its own with its cross-signing bootstrapped and its first sync committed.
    private static func member(named name: String, in scenario: SystemScenario) async throws -> SasParty {
        let user = try await scenario.instance.registerUser(prefix: name.replacingOccurrences(of: "-", with: ""))
        let host = try await scenario.launch(.app, on: try scenario.anotherMac(named: name))
        let account = try await host.provision(user, homeserver: scenario.homeserver)
        try await scenario.waitForCrossSigning(of: account, through: host, timeout: .seconds(120))
        try await eventually("the member's owner commits its first sync", timeout: .seconds(90), interval: .milliseconds(100)) {
            try await host.syncToken(of: account.key) != nil
        }
        return SasParty(host: host, account: account.key, user: user)
    }

    /// Waits until `party`'s store knows `user`'s device.
    private static func knows(_ user: TestAccount, at party: SasParty) async throws {
        try await eventually("the guest knows \(user.userID.rawValue)'s device", timeout: .seconds(90), interval: .milliseconds(200)) {
            try await party.host.probe("devices", account: party.account).member("devices").elements().contains { device in
                (try? device.decode(String.self, at: "device")) == user.deviceID.rawValue
            }
        }
    }

    /// Waits until tuwunel returns `user`'s master key signed by the guest's user's current user-signing key, asked with the
    /// guest's token (kept as the full user's by the emulation; only the signer's own user sees its user-signing key); on a timeout
    /// the failure names the checklist and the pins of `account` (the guest's account unless given) as `host` reads them.
    func waitForSignature(of user: TestAccount, account: AccountKey? = nil, host: SystemHost? = nil) async throws -> MasterSignatures {
        do {
            return try await eventuallyFinds("the guest's user-signing key signs \(user.userID.rawValue)", timeout: .seconds(180), interval: .milliseconds(300)) {
                let now = try await scenario.masterSignatures(of: user.userID, signedBy: guest.user.userID, asking: guest.user)
                return now.signedByCurrentUserSigningKey ? now : nil
            }
        } catch {
            let owner = host ?? app
            let key = account ?? guest.key
            let items = String(decoding: (try? await owner.probe("deviceBootstrap", account: key).raw.bytes) ?? [], as: UTF8.self)
            let pins = (try? await owner.pins(of: key)) ?? []
            let salvage = (try? await owner.salvage(of: key)) ?? []
            let devices = String(decoding: (try? await owner.probe("devices", account: key).raw.bytes) ?? [], as: UTF8.self)
            let server = try? await scenario.masterSignatures(of: user.userID, signedBy: guest.user.userID, asking: guest.user)
            let uploads = (try? await scenario.proxy.log().filter { $0.path.contains("/keys/") && $0.accessToken != user.accessToken }.map { "\($0.method) \($0.path) \($0.status.map(String.init) ?? "-")" }) ?? []
            throw HarnessFailure.malformed(
                what: "the held signature of \(user.userID.rawValue)",
                reason: "\(error); checklist \(items); pins \(pins); salvage \(salvage); devices \(devices); server \(String(describing: server)); keys requests \(uploads.suffix(30))")
        }
    }

    /// The new device's account that replaced the guest, once `active`.
    func replacingAccount(in guests: GuestSystem) async throws -> AccountKey {
        try await eventuallyFinds("the new device replaces the guest", timeout: .seconds(90), interval: .milliseconds(200)) {
            try guests.registry(on: mac).first { $0.replaces == guest.key && $0.stage == .active }?.account
        }
    }

    /// Waits until the new store's salvage recorded the guest store `done` through the guest's app host.
    func waitForSalvage(of account: AccountKey) async throws -> SalvageReading {
        try await Self.waitForSalvage(of: account, through: app)
    }

    /// Waits until `account`'s salvage recorded a source `done` through `host`.
    static func waitForSalvage(of account: AccountKey, through host: SystemHost) async throws -> SalvageReading {
        try await eventuallyFinds("the new store's salvage finishes", timeout: .seconds(180), interval: .milliseconds(200)) {
            try await host.salvage(of: account).first { $0.state == "done" }
        }
    }
}
