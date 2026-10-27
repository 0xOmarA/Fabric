import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// EI 1.12's `heldVerificationsSigned` across Fabric devices on their own Macs (PLAN W12.5): a verification made by a
/// member device before it held the user-signing key is signed once it does, again after an identity reset, and a
/// signature the server refused is not uploaded again until one of its keys changes. tuwunel checks every uploaded
/// signature (EI 1.24) and its `/keys/query` is the oracle. Each test also runs under the `spec-minimum` and `hostile`
/// proxy profiles from the end of the SAS with B on: the in-room request of that SAS cannot pass the `hostile` profile,
/// whose timestamps ten years ahead the request's freshness rule (S9) refuses, and the held signing is what is tested.
@Suite(.serialized, .scratchDirectory)
struct HeldVerificationSystemTests {
    /// Member A on two runtimes and member B on a third: A's second device, before it is verified, completes SAS with B
    /// (B's pin is `verified` there and the second device uploads no signature); A's first device then verifies the second
    /// (self-verification, which sends it the user-signing key), `crossSigningReady` is done, and `heldVerificationsSigned`
    /// uploads B's master key's signature, which tuwunel's `/keys/query` returns as A's user-signing signature; the second
    /// device then resets A's identity, and the re-check signs B's master key with the new user-signing key.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(20)), arguments: SalvageProfile.allCases)
    func aMemberSignsTheVerificationsItMadeBeforeItHeldTheUserSigningKey(_ profile: SalvageProfile) async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let devices = try await HeldDevices.make(in: scenario)
            let beforeSas = try await scenario.proxy.logMark()
            let peerSas = try await FabricSas.run(devices.second, devices.peer, target: devices.peerTarget, in: scenario)
            try await scenario.proxy.setProfiles(profile.profiles, for: .userAgentPrefix("Fabric"))
            let pinAfterSas = try await devices.pin(of: devices.peer.user.userID, at: devices.second)
            let uploadsDuringSas = try await devices.signatureUploads(by: devices.second, since: beforeSas)

            // Act
            let beforeSelfVerification = try await scenario.proxy.logMark()
            let selfVerification = try await FabricSas.run(devices.second, devices.first, target: ["target": "ownDevices"], in: scenario)
            try await devices.waitForItem("crossSigningReady", "done", at: devices.second)
            let signed = try await devices.waitForSignatureOfPeer(asking: devices.second)
            try await devices.waitForItem("heldVerificationsSigned", "done", at: devices.second)
            let uploadsAfterSelfVerification = try await devices.signatureUploads(by: devices.second, since: beforeSelfVerification)
            try await devices.second.host.succeededIdentity("resetIdentity", account: SystemAccount(user: devices.second.user, key: devices.second.account))
            let resigned = try await eventuallyFinds("the new user-signing key signs B", timeout: .seconds(120), interval: .milliseconds(300)) {
                let now = try await scenario.masterSignatures(
                    of: devices.peer.user.userID, signedBy: devices.second.user.userID, asking: devices.second.user)
                return now.signedByCurrentUserSigningKey && now.signerUserSigningKey != signed.signerUserSigningKey ? now : nil
            }

            // Assert
            #expect(peerSas.codesAgree)
            #expect(peerSas.requester == "done.verified")
            #expect(pinAfterSas == "verified")
            #expect(uploadsDuringSas == 0)
            #expect(selfVerification.requester == "done.verified")
            #expect(signed.signedByCurrentUserSigningKey)
            #expect(uploadsAfterSelfVerification == 2, "the self-signature and B's signature")
            #expect(resigned.signedByCurrentUserSigningKey)
        }
    }

    /// As above, A's second device verifies member B by SAS before it is verified, then A's first device verifies it;
    /// the proxy answers every `/keys/signatures/upload` of the second device with a `failures` entry for B's master key
    /// and never forwards it (the first device's own signature of the second device makes it verified all the same). The
    /// held item ends `done` with the refusal recorded, and across ten further key queries of B, each after a sign-in of
    /// B from the test's HTTP client that tuwunel announces in `device_lists.changed`, the second device sends no other
    /// `/keys/signatures/upload`. After the proxy rule is removed and A resets its identity, the new user-signing key's
    /// signature of B follows and tuwunel's `/keys/query` returns it.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(25)), arguments: SalvageProfile.allCases)
    func aRefusedHeldSignatureIsNotUploadedAgainUntilAKeyChanges(_ profile: SalvageProfile) async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let devices = try await HeldDevices.make(in: scenario)
            _ = try await FabricSas.run(devices.second, devices.peer, target: devices.peerTarget, in: scenario)
            try await scenario.proxy.setProfiles(profile.profiles, for: .userAgentPrefix("Fabric"))
            let master = try await devices.peerMaster()
            let failures: JSONValue = [
                "failures": [JSONKey(devices.peer.user.userID.rawValue): [JSONKey(master): ["errcode": "M_INVALID_SIGNATURE", "error": "refused by the test"]]]
            ]
            let refusal = try await scenario.proxy.addRule(
                ProxyMatch(path: "/keys/signatures/upload$", token: devices.second.user.accessToken),
                .replace(ReplacementResponse(status: 200, body: .json(failures)), forward: .never))
            _ = try await FabricSas.run(devices.second, devices.first, target: ["target": "ownDevices"], in: scenario)

            // Act
            try await devices.waitForItem("crossSigningReady", "done", at: devices.second)
            try await devices.waitForItem("heldVerificationsSigned", "done", at: devices.second)
            let refusals = try await devices.second.host.probe("heldRefusals", account: devices.second.account).decode(Int64.self, at: "count")
            let quietMark = try await scenario.proxy.logMark()
            for round in 0..<10 {
                try await devices.peerSignsInAgain(round: round)
            }
            let uploadsAfterQueries = try await devices.signatureUploads(by: devices.second, since: quietMark)
            try await scenario.proxy.removeRule(refusal)
            let before = try await scenario.masterSignatures(of: devices.peer.user.userID, signedBy: devices.second.user.userID, asking: devices.second.user)
            try await devices.second.host.succeededIdentity("resetIdentity", account: SystemAccount(user: devices.second.user, key: devices.second.account))
            let after = try await eventuallyFinds("the new user-signing key signs B", timeout: .seconds(120), interval: .milliseconds(300)) {
                let now = try await scenario.masterSignatures(
                    of: devices.peer.user.userID, signedBy: devices.second.user.userID, asking: devices.second.user)
                return now.signedByCurrentUserSigningKey ? now : nil
            }

            // Assert
            #expect(refusals == 1)
            #expect(!before.signedByCurrentUserSigningKey)
            #expect(uploadsAfterQueries == 0, "the refused signature was uploaded again")
            #expect(after.signedByCurrentUserSigningKey)
            #expect(after.signerUserSigningKey != before.signerUserSigningKey)
        }
    }
}

/// Member A on two Macs and member B on a third, each a provisioned member with its cross-signing as Fabric left it:
/// A's first device and B bootstrapped their identities silently; A's second device sees A's identity and waits for
/// the user.
struct HeldDevices: Sendable {
    /// The scenario.
    let scenario: SystemScenario
    /// A's first device, holding A's cross-signing keys.
    let first: SasParty
    /// A's second device, not yet verified.
    let second: SasParty
    /// Member B.
    let peer: SasParty

    /// Registers A and B, provisions A's first device and B, waits for their identities, then signs A in on a second
    /// Mac; returns once every owner committed its first sync, so its command import runs (a command written at the
    /// instant of acquisition may otherwise wait for the next wakeup), and once A's second device knows B's device
    /// through an encrypted room they share.
    ///
    /// A's second device sends an encrypted message into that room, because B sends nothing there: a lazy server (the
    /// sweep's `lazy-everywhere`) withholds B's member event from the second device's stream, so the join alone may
    /// never track B (EI 1.14). The send is the path Fabric takes on such a server: its member list is partial after
    /// the join, so the send fetches the members and tracks every recipient before it shares the room key (DC 9.3,
    /// C17, EI 1.14), and B's device follows from the query. With every member delivered the send changes nothing the
    /// tests read: it uploads no signature.
    static func make(in scenario: SystemScenario) async throws -> HeldDevices {
        let alice = try await scenario.instance.registerUser(prefix: "heldalice")
        let bob = try await scenario.instance.registerUser(prefix: "heldbob")
        let firstHost = try await scenario.launch(.app, on: try scenario.anotherMac(named: "mac-a1"))
        let peerHost = try await scenario.launch(.app, on: try scenario.anotherMac(named: "mac-b"))
        let firstAccount = try await firstHost.provision(alice, homeserver: scenario.homeserver)
        let peerAccount = try await peerHost.provision(bob, homeserver: scenario.homeserver)
        try await scenario.waitForCrossSigning(of: firstAccount, through: firstHost, timeout: .seconds(120))
        try await scenario.waitForCrossSigning(of: peerAccount, through: peerHost, timeout: .seconds(120))
        let aliceSecond = try await scenario.newDevice(of: alice, name: "second")
        let secondHost = try await scenario.launch(.app, on: try scenario.anotherMac(named: "mac-a2"))
        let secondAccount = try await secondHost.provision(aliceSecond, homeserver: scenario.homeserver)
        try await secondHost.waitForOwning(secondAccount.key, timeout: .seconds(90))
        for (host, account) in [(firstHost, firstAccount.key), (peerHost, peerAccount.key), (secondHost, secondAccount.key)] {
            try await eventually("the owner commits its first sync", timeout: .seconds(90), interval: .milliseconds(100)) {
                try await host.syncToken(of: account) != nil
            }
        }
        let room = try await scenario.sharedEncryptedRoom(creator: bob, joiner: alice)
        try await scenario.waitForJoined([room], account: secondAccount, through: secondHost)
        try await secondHost.submitText("A's second device in the shared room", to: room, account: secondAccount.key)
        try await eventually("A's second device knows B's device", timeout: .seconds(90), interval: .milliseconds(200)) {
            try await secondHost.probe("devices", account: secondAccount.key).member("devices").elements().contains { device in
                (try? device.decode(String.self, at: "device")) == bob.deviceID.rawValue
            }
        }
        return HeldDevices(
            scenario: scenario, first: SasParty(host: firstHost, account: firstAccount.key, user: alice),
            second: SasParty(host: secondHost, account: secondAccount.key, user: aliceSecond), peer: SasParty(host: peerHost, account: peerAccount.key, user: bob))
    }

    /// The start of A's second device's verification of B: a request-less to-device start to B's device (deterministic,
    /// and untouched by the `hostile` profile's timeline timestamps).
    var peerTarget: JSONValue {
        ["target": "legacyDevice", "user": .string(peer.user.userID.rawValue), "device": .string(peer.user.deviceID.rawValue)]
    }

    /// The state of `user`'s pin in `party`'s store, `nil` without one.
    func pin(of user: UserId, at party: SasParty) async throws -> String? {
        try await party.host.pins(of: party.account).first { $0.user == user.rawValue }?.state
    }

    /// Waits until checklist item `item` of `party` is in `state`.
    func waitForItem(_ item: String, _ state: String, at party: SasParty) async throws {
        try await eventually("\(item) is \(state)", timeout: .seconds(150), interval: .milliseconds(200)) {
            try await party.host.bootstrapState(item, of: party.account) == state
        }
    }

    /// The `/keys/signatures/upload` requests `party`'s device sent through the proxy since `mark`.
    func signatureUploads(by party: SasParty, since mark: Int) async throws -> Int {
        try await scenario.proxy.log(since: mark).filter { $0.path.hasSuffix("/keys/signatures/upload") && $0.accessToken == party.user.accessToken }.count
    }

    /// Waits until tuwunel returns B's master key signed by A's current user-signing key, asked as A's second device.
    func waitForSignatureOfPeer(asking party: SasParty) async throws -> MasterSignatures {
        try await eventuallyFinds("A's user-signing key signs B", timeout: .seconds(150), interval: .milliseconds(300)) {
            let now = try await scenario.masterSignatures(of: peer.user.userID, signedBy: party.user.userID, asking: party.user)
            return now.signedByCurrentUserSigningKey ? now : nil
        }
    }

    /// B's master key as tuwunel publishes it, unpadded Base64.
    func peerMaster() async throws -> String {
        let read = try await scenario.masterSignatures(of: peer.user.userID, signedBy: peer.user.userID, asking: peer.user)
        guard let master = read.master else {
            throw HarnessFailure.malformed(what: "B's master key", reason: "not published")
        }
        return master
    }

    /// B signs in again from the test's HTTP client (a new device tuwunel announces in `device_lists.changed`), and A's
    /// second device queries B's keys again.
    func peerSignsInAgain(round: Int) async throws {
        let before = try await scenario.proxy.log().filter { $0.path.hasSuffix("/keys/query") && $0.accessToken == second.user.accessToken }.count
        _ = try await scenario.newDevice(of: peer.user, name: "round \(round)")
        try await eventually("A's second device queries B's keys again", timeout: .seconds(90), interval: .milliseconds(100)) {
            try await scenario.proxy.log().filter { $0.path.hasSuffix("/keys/query") && $0.accessToken == second.user.accessToken }.count > before
        }
    }
}
