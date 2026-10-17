import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Which retired stores' `verified` pins the salvage copies (EI 1.11; PLAN W12.5): only a store this Mac created and
/// owned is this Mac's evidence of a verification, so a store retired `copiedFromAnotherMac` gives its sessions and
/// none of its pins, and one retired `rolledBack` gives both. tuwunel and two Fabric members on their own Macs; each
/// case also runs under the `spec-minimum` and `hostile` proxy profiles from the end of the SAS on (the SAS is driven
/// as `HeldVerificationSystemTests` drives it).
@Suite(.serialized, .scratchDirectory)
struct SalvagedPinsSystemTests {
    /// Members A and B, each a Fabric member with cross-signing in its own runtime, share an encrypted room, B sends 20
    /// messages that A decrypts, and A verifies B by SAS, so A's store pins B's master key `verified`. Then, while no
    /// host runs, `copiedFromAnotherMac` rewrites `host_uuid` in A's `identity_binding`, and `rolledBack` puts back a
    /// copy of A's store taken after the verification once A has sent 30 messages since; the relaunch retires A for
    /// that reason. A signs in again through `signIn`; the new store's salvage records the source `done` and B's earlier
    /// messages decrypt in the new store. A's new device is never verified, so only a copied pin makes B `verified`
    /// there: it is after `rolledBack` and is not after `copiedFromAnotherMac`.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(20)), arguments: PinSourceDamage.allCases, SalvageProfile.allCases)
    func salvageCopiesPinsOnlyFromStoresThisMacCreated(_ damage: PinSourceDamage, _ profile: SalvageProfile) async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let rig = SalvageRig(scenario: scenario)
            let pair = try await VerifiedPair.make(in: scenario)
            let sas = try await FabricSas.run(pair.member, pair.peer, target: pair.peerTarget, in: scenario)
            try await scenario.proxy.setProfiles(profile.profiles, for: .userAgentPrefix("Fabric"))
            let pinBefore = try await pair.member.host.pins(of: pair.member.account).first { $0.user == pair.peer.user.userID.rawValue }?.state
            let relaunched = try await damage.apply(to: pair, in: scenario)
            let retired = try await eventuallyFinds("A is retired", timeout: .seconds(120), interval: .milliseconds(200)) {
                try rig.stage(of: pair.member.account).flatMap { $0.hasPrefix("4 ") ? $0 : nil }
            }

            // Act
            let new = try await relaunched.signIn(pair.member.user, homeserver: scenario.homeserver)
            try await relaunched.waitForOwning(new, timeout: .seconds(90))
            let salvaged = try await eventuallyFinds("the salvage finishes", timeout: .seconds(180), interval: .milliseconds(200)) {
                try await relaunched.salvage(of: new).first { $0.state == "done" }
            }
            try await eventually("the new owner commits its first sync", timeout: .seconds(90), interval: .milliseconds(100)) {
                try await relaunched.syncToken(of: new) != nil
            }
            let states = try await pair.decrypted(at: relaunched, account: new)
            let pinAfter = try await relaunched.pins(of: new).first { $0.user == pair.peer.user.userID.rawValue }?.state
            let crossSigning = try await relaunched.bootstrapState("crossSigningReady", of: new)

            // Assert
            #expect(sas.requester == "done.verified")
            #expect(pinBefore == "verified")
            #expect(retired == damage.stage)
            #expect(salvaged.source == pair.member.account.rawValue)
            #expect(Set(states.compactMap(\.body)) == Set(pair.peerTexts))
            #expect(crossSigning != "done", "A's new device was verified")
            #expect((pinAfter == "verified") == damage.copiesPins, "B's pin in the new store is \(String(describing: pinAfter))")
        }
    }
}

/// How the test makes A's store a retired salvage source while no host runs.
enum PinSourceDamage: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// `host_uuid` in the store's `identity_binding` rewritten, as a store copied from another Mac reads.
    case copiedFromAnotherMac
    /// A copy of the store taken after the verification put back once A has sent 30 messages since, so the Keychain
    /// item records a later watermark (`rolledBack(.keychainAhead)`).
    case rolledBack

    /// The registry's `stage` and `stage_detail` in hex the relaunch leaves (EI 1.5).
    var stage: String {
        switch self {
        case .copiedFromAnotherMac: "4 01"
        case .rolledBack: "4 0201"
        }
    }

    /// Whether the salvage copies the source's `verified` pins.
    var copiesPins: Bool {
        switch self {
        case .copiedFromAnotherMac: false
        case .rolledBack: true
        }
    }

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// Damages A's store and relaunches A's host on its root; returns the relaunched host.
    func apply(to pair: VerifiedPair, in scenario: SystemScenario) async throws -> SystemHost {
        let store = scenario.root.appending(path: "accounts", directoryHint: .isDirectory).appending(path: pair.member.account.rawValue, directoryHint: .isDirectory)
        switch self {
        case .copiedFromAnotherMac:
            try await pair.member.host.quit()
            try StoreBinding.rewriteHostUUID(of: store.appending(path: "store.sqlite", directoryHint: .notDirectory))
        case .rolledBack:
            try await pair.member.host.quit()
            let copy = scenario.folder.appending(path: "store-copy", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
            try StoreCopy.keep(store, in: copy)
            let sending = try await scenario.launch(.app)
            try await sending.waitForOwning(pair.member.account, timeout: .seconds(90))
            let mark = try await scenario.proxy.logMark()
            for index in 0..<30 {
                _ = try await sending.submitText("from A \(index)", to: pair.room, account: pair.member.account)
            }
            try await eventually("A's 30 messages reach the server", timeout: .seconds(180), interval: .milliseconds(200)) {
                try await scenario.proxy.log(since: mark).filter { entry in
                    entry.method == "PUT" && entry.path.contains("/send/m.room.encrypted/") && entry.accessToken == pair.member.user.accessToken
                        && entry.status == 200
                }.count >= 30
            }
            try await sending.quit()
            try StoreCopy.putBack(copy, into: store)
        }
        return try await scenario.launch(.app)
    }
}

/// Member A on the scenario's root and member B on a Mac of its own, each provisioned with cross-signing as Fabric
/// bootstraps it silently, in an encrypted room B created, after B sent 20 messages that A's store decrypted.
struct VerifiedPair: Sendable {
    /// Member A.
    let member: SasParty
    /// Member B.
    let peer: SasParty
    /// The shared room.
    let room: RoomId
    /// B's messages.
    let peerEvents: [EventId]
    /// Their texts.
    let peerTexts: [String]

    /// Provisions A and B, waits for their identities and first syncs, shares the room, sends B's messages and waits
    /// until A's store decrypted each.
    static func make(in scenario: SystemScenario) async throws -> VerifiedPair {
        let alice = try await scenario.instance.registerUser(prefix: "pinalice")
        let bob = try await scenario.instance.registerUser(prefix: "pinbob")
        let memberHost = try await scenario.launch(.app)
        let peerHost = try await scenario.launch(.app, on: try scenario.anotherMac(named: "mac-b"))
        let memberAccount = try await memberHost.provision(alice, homeserver: scenario.homeserver)
        let peerAccount = try await peerHost.provision(bob, homeserver: scenario.homeserver)
        try await scenario.waitForCrossSigning(of: memberAccount, through: memberHost, timeout: .seconds(120))
        try await scenario.waitForCrossSigning(of: peerAccount, through: peerHost, timeout: .seconds(120))
        for (host, account) in [(memberHost, memberAccount.key), (peerHost, peerAccount.key)] {
            try await eventually("the owner commits its first sync", timeout: .seconds(90), interval: .milliseconds(100)) {
                try await host.syncToken(of: account) != nil
            }
        }
        let room = try await scenario.sharedEncryptedRoom(creator: bob, joiner: alice)
        try await eventually("B's device knows A's device", timeout: .seconds(90), interval: .milliseconds(200)) {
            try await peerHost.probe("devices", account: peerAccount.key).member("devices").elements().contains { device in
                (try? device.decode(String.self, at: "device")) == alice.deviceID.rawValue
            }
        }
        let texts = (0..<20).map { "from B \($0)" }
        for text in texts {
            _ = try await peerHost.submitText(text, to: room, account: peerAccount.key)
        }
        let events = try await eventuallyFinds("B's 20 messages reach the server", timeout: .seconds(180), interval: .milliseconds(300)) {
            let found = try await encryptedEvents(in: room, sentBy: bob, in: scenario)
            return found.count >= texts.count ? found : nil
        }
        try await eventually("A's store decrypts B's messages", timeout: .seconds(180), interval: .milliseconds(300)) {
            Set(try await memberHost.eventStates(events, account: memberAccount.key).compactMap(\.body)) == Set(texts)
        }
        return VerifiedPair(
            member: SasParty(host: memberHost, account: memberAccount.key, user: alice), peer: SasParty(host: peerHost, account: peerAccount.key, user: bob),
            room: room, peerEvents: events, peerTexts: texts)
    }

    /// B's messages as `account`'s store at `host` holds them once back-pagination decrypted each, or as it holds them
    /// when it did not within two minutes.
    func decrypted(at host: SystemHost, account: AccountKey) async throws -> [EventState] {
        do {
            return try await eventuallyFinds("B's messages decrypt", timeout: .seconds(120), interval: .milliseconds(500)) {
                let states = try await host.paginate(room, of: account, until: peerEvents)
                return Set(states.compactMap(\.body)) == Set(peerTexts) ? states : nil
            }
        } catch {
            return try await host.eventStates(peerEvents, account: account)
        }
    }

    /// The start of A's verification of B: a request-less to-device start to B's device.
    var peerTarget: JSONValue {
        ["target": "legacyDevice", "user": .string(peer.user.userID.rawValue), "device": .string(peer.user.deviceID.rawValue)]
    }

    /// The encrypted events `sender` sent to `room`, read from tuwunel's `/messages` with the sender's token.
    private static func encryptedEvents(in room: RoomId, sentBy sender: TestAccount, in scenario: SystemScenario) async throws -> [EventId] {
        let response = try await scenario.instance.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/messages", query: ["dir": "b", "limit": "200"]), as: sender
        ).requiring(status: 200..<300, path: "messages")
        return try response.document().root.member("chunk").elements().compactMap { event in
            guard (try? event.decode(String.self, at: "type")) == "m.room.encrypted", (try? event.decode(String.self, at: "sender")) == sender.userID.rawValue else {
                return nil
            }
            return try event.decode(EventId.self, at: "event_id")
        }
    }
}

/// The store's `identity_binding` rewritten by the system's `sqlite3` while no host runs (a counterpart that shares no
/// code with Fabric).
enum StoreBinding {
    /// Sets `host_uuid` to 16 random bytes, as a store made on another Mac reads; throws unless the value changed.
    static func rewriteHostUUID(of store: URL) throws {
        let query = "SELECT hex(host_uuid) FROM identity_binding WHERE id = 1"
        let before = try DatabaseWriteLock.values(of: query, in: store)
        let write = Process()
        write.executableURL = URL(filePath: "/usr/bin/sqlite3")
        write.arguments = ["-cmd", ".timeout 5000", store.path(percentEncoded: false), "UPDATE identity_binding SET host_uuid = randomblob(16) WHERE id = 1;"]
        write.standardOutput = FileHandle.nullDevice
        write.standardError = FileHandle.nullDevice
        try write.run()
        write.waitUntilExit()
        let after = try DatabaseWriteLock.values(of: query, in: store)
        guard write.terminationStatus == 0, before.count == 1, after.count == 1, before != after else {
            throw HarnessFailure.malformed(what: "identity_binding.host_uuid", reason: "\(before) became \(after)")
        }
    }
}

/// A copy of an account store's database files.
enum StoreCopy {
    /// The files of the store's database.
    static let names = ["store.sqlite", "store.sqlite-wal", "store.sqlite-shm"]

    /// Copies the files of the store in `directory` that exist into `folder` (no host may run).
    static func keep(_ directory: URL, in folder: URL) throws {
        for name in names where FileManager.default.fileExists(atPath: directory.appending(path: name).path(percentEncoded: false)) {
            try FileManager.default.copyItem(
                at: directory.appending(path: name, directoryHint: .notDirectory), to: folder.appending(path: name, directoryHint: .notDirectory))
        }
    }

    /// Replaces the store's files in `directory` with the copy in `folder` (no host may run).
    static func putBack(_ folder: URL, into directory: URL) throws {
        for name in names {
            let file = directory.appending(path: name, directoryHint: .notDirectory)
            if FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
                try FileManager.default.removeItem(at: file)
            }
            let kept = folder.appending(path: name, directoryHint: .notDirectory)
            if FileManager.default.fileExists(atPath: kept.path(percentEncoded: false)) {
                try FileManager.default.copyItem(at: kept, to: file)
            }
        }
    }
}
