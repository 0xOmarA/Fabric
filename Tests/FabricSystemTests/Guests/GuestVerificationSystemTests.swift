import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// What a guest keeps through its upgrade (EI 1.36, EI 1.12 `heldVerificationsSigned`, EI 1.11 salvage; PLAN W12.4): the
/// account, its rooms and history in place, and the people it verified by SAS as a guest, signed by the member's new
/// user-signing key in place or in the new device's store. A guest on the scenario's own Mac (app host), Fabric members
/// on Macs of their own, and a nio peer; tuwunel cannot upgrade a guest (EI T7), so the proxy's upgrade emulation performs
/// it (weaker oracle, ES 4.2), but tuwunel checks every uploaded signature (EI 1.24) and its `/keys/query` is the oracle
/// of the signing. The SAS is driven before the proxy profile is set, as `HeldVerificationSystemTests` does; each case
/// runs plain and under the `spec-minimum` and `hostile` proxy profiles from then on.
@Suite(.serialized, .scratchDirectory)
struct GuestVerificationSystemTests {
    /// In place, the token kept: the Matrix ID, device ID and `AccountKey` stay, with one registry row; tuwunel still
    /// shows the user joined in every room it had joined (an encrypted room of member B, nio's room and nio's direct
    /// chat the guest accepted) with no membership event after the upgrade; B's guest-era encrypted message still
    /// decrypts and a new one decrypts too. The member-only requests (the rollback marker's account-data write and
    /// `/keys/device_signing/upload`; no owner reads `GET /room_keys/version` at acquisition yet, EI 1.27) appear only
    /// after the upgrade; the held direct acceptance
    /// becomes nio's entry in `m.direct`; the agent, owning the account afterwards in a new boot session, builds the member
    /// profile (its identity gate reads the server's rollback marker, which a guest's gate never does). B, whom the guest verified by SAS, is signed by the new user-signing key once
    /// `crossSigningReady` is done; member C, also verified, whose identity reset changed the pin before the upgrade, is not.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(25)), arguments: SalvageProfile.allCases)
    func upgradeKeepsTheUserIdDeviceRoomsAndHistory(_ profile: SalvageProfile) async throws {
        try await GuestSystem.with(.plain) { guests in
            // Arrange
            let scenario = guests.scenario
            let world = try await VerifiedGuest.make(in: guests, withChangedPeer: true)
            let nio = try await scenario.peer("nioowner")
            let nioRoom = try await guests.guestRoom(by: nio.account)
            try await guests.join(world.guest, to: [nioRoom], through: world.app, seenBy: nio.account)
            let direct = try await guests.guestRoom(by: nio.account, invite: [world.guest.user.userID], direct: true)
            try await guests.waitUntilHeld([direct], of: world.guest, through: world.app)
            try await world.app.submitMembership("join", room: direct, account: world.guest.key)
            try await eventually("the guest accepts nio's direct chat", timeout: .seconds(90), interval: .milliseconds(200)) {
                try await guests.membership(of: world.guest.user.userID, in: direct, as: nio.account) == "join"
            }
            try await eventually("the guest holds the direct chat", timeout: .seconds(60), interval: .milliseconds(200)) {
                try await world.app.guestState(of: world.guest.key).directHeld > 0
            }
            let guestEra = try await world.peerSends("guest era", in: world.encryptedRoom)
            let membershipEventsBefore = try await Self.membershipEvents(of: world.guest, in: [nioRoom, direct], guests: guests, reader: nio.account)
            try await scenario.proxy.setProfiles(profile.profiles, for: .userAgentPrefix("Fabric"))
            try await guests.emulate(.inPlace, oldToken: .kept)
            let before = try await scenario.proxy.logMark()

            // Act
            let outcome = try await guests.upgrade(world.guest, through: world.app)
            try await scenario.waitForCrossSigning(of: world.guestAccount, through: world.app, timeout: .seconds(150))
            try await eventually("heldVerificationsSigned is done", timeout: .seconds(150), interval: .milliseconds(200)) {
                try await world.app.bootstrapState("heldVerificationsSigned", of: world.guest.key) == "done"
            }
            let signedPeer = try await world.waitForSignature(of: world.peer.user)
            let changedPeer = try await scenario.masterSignatures(
                of: world.changedPeer.user.userID, signedBy: world.guest.user.userID, asking: world.guest.user)
            let memberOnly = try await MemberOnlyRequests.read(of: world.guest, in: scenario, before: before)
            let memberships = try await Self.memberships(of: world.guest, in: [world.encryptedRoom, nioRoom, direct], guests: guests, reader: nio.account, peer: world.peer.user)
            let membershipEventsAfter = try await Self.membershipEvents(of: world.guest, in: [nioRoom, direct], guests: guests, reader: nio.account)
            let afterUpgrade = try await world.peerSends("member era", in: world.encryptedRoom)
            let decrypted = try await world.app.eventStates([guestEra, afterUpgrade], account: world.guest.key)
            let directChats = try await eventuallyFinds("m.direct lists nio's chat", timeout: .seconds(90), interval: .milliseconds(300)) {
                let chats = try await guests.directChats(of: world.guest.user)
                return chats[nio.account.userID.rawValue]?.contains(direct.rawValue) == true ? chats : nil
            }
            let rows = try guests.registry()
            try await world.app.quit()
            let agentMark = try await scenario.proxy.logMark()
            let agent = try await scenario.launch(.agent, arguments: ["--boot-session", "fedcba9876543210fedcba9876543210"])
            try await agent.waitForOwning(world.guest.key, timeout: .seconds(90))
            let agentMarker = try await eventuallyFinds("the agent's member gate reads the server marker", timeout: .seconds(90), interval: .milliseconds(200)) {
                try await scenario.proxy.log(since: agentMark).first { entry in
                    entry.accessToken == world.guest.user.accessToken && entry.path.contains("app.fabric.rollback_marker") && entry.progress == .finished
                }
            }

            // Assert
            #expect(world.sasVerified)
            #expect(world.changedPinBeforeUpgrade != "verified")
            #expect(outcome == "upgraded")
            #expect(rows.count == 1)
            #expect(rows.first?.account == world.guest.key)
            #expect(rows.first?.user == world.guest.user.userID)
            #expect(rows.first?.device == world.guest.user.deviceID)
            #expect(rows.first?.access == GuestRegistryRow.member)
            #expect(memberships == ["join", "join", "join"])
            #expect(membershipEventsAfter == membershipEventsBefore)
            #expect(membershipEventsBefore == [1, 2])
            #expect(decrypted.map(\.body) == ["guest era", "member era"])
            #expect(memberOnly.beforeUpgrade.isEmpty, "\(memberOnly.beforeUpgrade)")
            #expect(memberOnly.markerWrites == 1)
            #expect(memberOnly.crossSigningUploads == 1)
            #expect(directChats[nio.account.userID.rawValue] == [direct.rawValue])
            #expect(agentMarker.status == 200 || agentMarker.status == 404)
            #expect(signedPeer.signedByCurrentUserSigningKey)
            #expect(!changedPeer.signers.contains { key in signedPeer.signerUserSigningKey.map { key == "ed25519:\($0)" } ?? false })
        }
    }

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
            let first = try await VerifiedGuest.make(in: guests, withChangedPeer: false, guestMac: "guest-first", peerMac: "peer-first")
            let second = try await VerifiedGuest.make(in: guests, withChangedPeer: false, guestMac: "guest-second", peerMac: "peer-second")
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

    /// The guest's membership in each of `rooms` as tuwunel states it: read by `peer` in the first, by `reader` in the
    /// others.
    private static func memberships(of guest: SystemGuest, in rooms: [RoomId], guests: GuestSystem, reader: TestAccount, peer: TestAccount) async throws -> [String] {
        var found: [String] = []
        for (index, room) in rooms.enumerated() {
            found.append(try await guests.membership(of: guest.user.userID, in: room, as: index == 0 ? peer : reader))
        }
        return found
    }

    /// How many `m.room.member` events of the guest's user each of `rooms` holds at tuwunel, read as `reader`.
    private static func membershipEvents(of guest: SystemGuest, in rooms: [RoomId], guests: GuestSystem, reader: TestAccount) async throws -> [Int] {
        var counts: [Int] = []
        for room in rooms {
            let events = try await guests.scenario.serverMessages(in: room, as: reader)
            counts.append(
                events.filter { event in
                    (try? event.decode(String.self, at: "type")) == "m.room.member"
                        && (try? event.decode(String.self, at: "state_key")) == guest.user.userID.rawValue
                }.count)
        }
        return counts
    }
}

/// The member-only requests of an upgraded guest's token, before and after the upgrade began.
struct MemberOnlyRequests: Sendable {
    /// Member-only requests before the upgrade began.
    let beforeUpgrade: [String]
    /// The rollback marker's account-data writes after it.
    let markerWrites: Int
    /// `GET /room_keys/version` after it.
    let backupReads: Int
    /// `/keys/device_signing/upload` after it.
    let crossSigningUploads: Int

    /// Reads the proxy log of `guest`'s token around `mark`, the upgrade's start.
    static func read(of guest: SystemGuest, in scenario: SystemScenario, before mark: Int) async throws -> MemberOnlyRequests {
        let all = try await scenario.proxy.log().filter { $0.accessToken == guest.user.accessToken }
        let early = all.filter { $0.index < mark && isMemberOnly($0) }.map(\.path)
        let late = all.filter { $0.index >= mark }
        return MemberOnlyRequests(
            beforeUpgrade: early, markerWrites: late.filter { $0.method == "PUT" && $0.path.contains("app.fabric.rollback_marker") }.count,
            backupReads: late.filter { $0.method == "GET" && $0.path.hasSuffix("/room_keys/version") }.count,
            crossSigningUploads: late.filter { $0.path.hasSuffix("/keys/device_signing/upload") && $0.status == 200 }.count)
    }

    /// Whether `entry` is one a guest never sends.
    private static func isMemberOnly(_ entry: ProxyLogEntry) -> Bool {
        entry.path.contains("app.fabric.rollback_marker") || entry.path.hasSuffix("/room_keys/version") || entry.path.hasSuffix("/keys/device_signing/upload")
            || entry.path.hasSuffix("/keys/signatures/upload")
    }
}

/// A guest on a Mac of its own that verified member B (and, when asked, member C, whose identity reset then changed the
/// guest's pin) by a request-less to-device SAS: B and the guest share an encrypted room B created that guests may join,
/// and C and the guest one of C's own, so C's reset never stops B's sends in B's room (a room member's unacknowledged
/// identity change holds its room's sends, EI 1.23).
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
    /// Member C, verified and then reset (the guest itself when not asked for).
    let changedPeer: SasParty
    /// B's encrypted room.
    let encryptedRoom: RoomId
    /// Whether the SAS with B ended verified on both sides.
    let sasVerified: Bool
    /// The guest's pin of C after C's reset.
    let changedPinBeforeUpgrade: String?

    /// The guest as a `SystemAccount`.
    var guestAccount: SystemAccount {
        SystemAccount(user: guest.user, key: guest.key)
    }

    /// Makes the guest, B (and C) and the verifications.
    static func make(
        in guests: GuestSystem, withChangedPeer: Bool, guestMac: String? = nil, peerMac: String = "member-b"
    ) async throws -> VerifiedGuest {
        let scenario = guests.scenario
        let mac = try guestMac.map { try scenario.anotherMac(named: $0) } ?? guests.home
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
        var changed = guestParty
        var changedPin: String?
        if withChangedPeer {
            changed = try await member(named: "\(peerMac)-c", in: scenario)
            let ownRoom = try await guests.guestRoom(by: changed.user, encrypted: true)
            try await guests.join(guest, to: [ownRoom], through: app, seenBy: changed.user)
            try await knows(changed.user, at: guestParty)
            _ = try await FabricSas.run(
                guestParty, changed,
                target: ["target": "legacyDevice", "user": .string(changed.user.userID.rawValue), "device": .string(changed.user.deviceID.rawValue)],
                in: scenario)
            try await changed.host.succeededIdentity("resetIdentity", account: SystemAccount(user: changed.user, key: changed.account))
            changedPin = try await eventuallyFinds("the guest sees C's reset", timeout: .seconds(120), interval: .milliseconds(300)) {
                let pin = try await app.pins(of: guest.key).first { $0.user == changed.user.userID.rawValue }
                return pin.flatMap { $0.state == "verified" ? nil : $0.state }
            }
        }
        return VerifiedGuest(
            scenario: scenario, mac: mac, app: app, guest: guest, peer: peer, changedPeer: changed, encryptedRoom: room,
            sasVerified: sas.requester == "done.verified" && sas.responder == "done.verified", changedPinBeforeUpgrade: changedPin)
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

    /// B sends `body` into `room` through its own host; returns the event (found at tuwunel by the send's transaction ID)
    /// once the guest's store decrypted it.
    func peerSends(_ body: String, in room: RoomId) async throws -> EventId {
        let transaction = try await peer.host.submitText(body, to: room, account: peer.account)
        let event: EventId
        do {
            event = try await eventuallyFinds("B's message reaches the server", timeout: .seconds(90), interval: .milliseconds(200)) {
                try await scenario.serverMessages(in: room, as: peer.user).first { message in
                    (try? message.member("unsigned").decode(String.self, at: "transaction_id")) == transaction
                }.flatMap { try? $0.decode(EventId.self, at: "event_id") }
            }
        } catch {
            let outgoing = String(decoding: (try? await peer.host.probe("outgoing", account: peer.account, room: room).raw.bytes) ?? [], as: UTF8.self)
            let intents = String(decoding: (try? await peer.host.probe("intents", account: peer.account).raw.bytes) ?? [], as: UTF8.self)
            let sends = (try? await scenario.proxy.log().filter { $0.accessToken == peer.user.accessToken && $0.method == "PUT" }.map { "\($0.path) \($0.status.map(String.init) ?? "-")" }) ?? []
            throw HarnessFailure.malformed(what: "B's message \(transaction)", reason: "\(error); outgoing \(outgoing); intents \(intents); B's PUTs \(sends.suffix(10))")
        }
        try await eventually("the guest decrypts B's message", timeout: .seconds(120), interval: .milliseconds(200)) {
            try await app.eventStates([event], account: guest.key).first?.body == body
        }
        return event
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
