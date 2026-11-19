import FabricAppRole
import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Testing

/// The stand-in that verifies the Mac holds only cross-signing keys. A second device can recover an old message
/// once it is trusted, even after the first device's bounded attempts have run out.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct BackupSecretAcquisitionCapabilityTests {
    private static let body = "An old message with its session in the backup only"
    private static let name = "m.megolm_backup.v1"

    @Test func aVerifiedMacTriesAnotherDeviceAfterTheVerifierCannotAnswer() async throws {
        try await SecurityPeers.run { scenario, peers in
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let verifier = try await peers.anotherDevice(of: alice)
            let identity = try await verifier.nio.peer.send("ext_ei_verify_identity", ["password": .string(alice.password)])
            let room = try await verifier.createRoom(named: "Backed-up history", encryption: .encrypted, members: [])
            let backup = try await Self.setUpBackup(as: alice, on: scenario.server, in: room, identity: identity)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let mac = try app.device
            try await app.open(room)
            try await app.settle("the old message is unreadable") { Self.unreadable(app) }
            let other = OtherClientVerification(peer: verifier, mac: mac)
            try await Self.verify(app, with: other, identity: identity)
            try await app.settle("the Mac verified without the backup key") {
                (try? app.securityOverview()?.keyStorage) == .backupKeyNotHeld
            }

            // Only the verifier is trusted. It never answers these three attempts.
            let first = try await Self.backupRequest(at: other, app: app, count: 1)
            try await scenario.server.timeline.advance(by: .seconds(3))
            try await other.read()
            #expect(Self.requests(at: other).count == 1)
            try await scenario.server.timeline.advance(by: .seconds(3))
            let second = try await Self.backupRequest(at: other, app: app, count: 2)
            try await scenario.server.timeline.advance(by: .seconds(11))
            try await other.read()
            #expect(Self.requests(at: other).count == 2)
            try await scenario.server.timeline.advance(by: .seconds(5))
            let third = try await Self.backupRequest(at: other, app: app, count: 3)
            #expect(Set([first, second, third]).count == 3)
            let holder = try await peers.anotherDevice(of: alice)
            let receiving = OtherClientVerification(peer: holder, mac: mac)
            try await Self.reply(third, with: backup.secret, from: receiving)
            try await scenario.server.timeline.settle()
            #expect(try await Self.missingKey(app))
            try await scenario.server.timeline.advance(by: .seconds(90))
            try await other.read()
            #expect(Self.requests(at: other).count == 3)
            let overview = try #require(try app.securityOverview())
            #expect(overview.identity == .verified)
            #expect(overview.keyStorage == .backupKeyNotHeld)
            #expect(MainWindowController.remedies(identity: overview.identity, recovery: overview.recovery, keys: overview.keyStorage).keyStorage)
            #expect(Self.unreadable(app))

            try await receiving.read()
            #expect(Self.requests(at: receiving).isEmpty)
            _ = try await verifier.nio.peer.send("ext_ei_verify_sign_device", ["device_id": .string(holder.device.rawValue)])
            try await Self.restore(backup, in: room, through: receiving, app: app)
            try await app.settle("the already shown message decrypts from the backup") {
                (try? app.shownMessages().contains { $0.text == Self.body }) == true
            }
        }
    }

    /// Forces the wrong key and a version change while the trusted holder's requests are outstanding.
    private static func restore(_ backup: Backup, in room: RoomId, through holder: OtherClientVerification, app: CapabilityApp) async throws {
        let server = holder.peer.server
        let first = try await backupRequest(at: holder, app: app, count: 1)
        try await reply(first, with: backup.previousSecret, from: holder)
        try await server.timeline.settle()
        #expect(try await missingKey(app))

        try await server.timeline.advance(by: .seconds(6))
        let second = try await backupRequest(at: holder, app: app, count: 2)
        try await IdentityDriver.with(account: holder.peer.account, baseURL: server.tenant.serverURL) { driver in
            // Hold the public key constant so key matching alone cannot accept a reply for the old version.
            let replacement = try await driver.send(
                "create_backup", ["master_seed": .string(backup.masterSeed), "private_key": .string(backup.secret)])
            try await driver.send(
                "upload_backup_entry",
                ["room": room.jsonValue(), "version": try replacement.member("version").value(),
                    "session_id": .string(backup.session), "entry": backup.entry])
        }
        try await reply(second, with: backup.secret, from: holder)
        try await server.timeline.settle()
        #expect(try await missingKey(app))
        #expect(unreadable(app))

        try await holder.read()
        if requests(at: holder).count < 3 {
            try await server.timeline.advance(by: .seconds(6))
        }
        let latest = try await backupRequest(at: holder, app: app, count: 3)
        try await reply(latest, with: backup.secret, from: holder)
    }

    /// Sends an actual Olm reply from the named stand-in.
    private static func reply(_ request: String, with secret: String, from sender: OtherClientVerification) async throws {
        _ = try await sender.peer.nio.peer.send(
            "ext_ei_secret_send_backup",
            ["request_id": .string(request), "user": sender.peer.user.jsonValue(), "device": sender.mac.jsonValue(), "backup_secret": .string(secret)])
    }

    /// The local hold, independent of the timeline's update pace.
    private static func missingKey(_ app: CapabilityApp) async throws -> Bool {
        try await app.session.surface.readers.read { snapshot throws(StoreFailure) in
            if case .found = try PrivateKeyStore.key(.backupDecryption, in: snapshot) { false } else { true }
        }.value
    }

    /// Lets the stand-in verify over SAS and answer just the three cross-signing requests.
    private static func verify(_ app: CapabilityApp, with other: OtherClientVerification, identity: JSONView) async throws {
        let peer = other.peer
        let next = OtherDeviceVerificationCapabilityTests.next
        let master = try identity.decode(String.self, at: "master")
        try await other.request(methods: ["m.sas.v1"], at: try await OtherClientVerification.serverMilliseconds(peer.server, as: peer.account))
        let incoming = try await app.settle(sheet: "the verifier's SAS offer") { $0 == .incomingRequest }
        await app.press(.accept, on: incoming)
        _ = try await next("m.key.verification.ready", other, app)
        try await other.startSas()
        _ = try await OtherDeviceVerificationCapabilityTests.exchangeKeys(after: .peer, at: other, app: app)
        let comparing = try await app.settle(sheet: "the SAS numbers") { if case .comparing = $0 { true } else { false } }
        try await other.sendMac(deviceKey: peer.deviceKey(), master: master)
        try await app.settleTheirMac(on: comparing)
        await app.press(.confirmSas, on: comparing)
        _ = try await next("m.key.verification.done", other, app)
        try await other.done()
        try await app.settle("the cross-signing requests at the verifier", untilAsync: {
            try? await other.read()
            return other.pending("m.secret.request").count >= 3
        })
        let names = try await other.answerCrossSigningRequests()
        #expect(Set(names) == ["m.cross_signing.master", "m.cross_signing.self_signing", "m.cross_signing.user_signing"])
        try await app.settle(sheet: "verification completes without the backup key") {
            if case .finished(.verified) = $0 { true } else { false }
        }
    }

    /// The holder's key, an older version's key and the backed-up session to carry across the version change.
    private struct Backup {
        let masterSeed: String
        let secret: String
        let previousSecret: String
        let session: String
        let entry: JSONValue
    }

    /// Sets up recovery and saves a session that was never sent to either of the Mac's peers.
    private static func setUpBackup(as account: TestAccount, on server: CapabilityServer, in room: RoomId, identity: JSONView) async throws -> Backup {
        let seeds = try identity.member("seeds")
        let master = try seeds.decode(String.self, at: "m.cross_signing.master")
        return try await IdentityDriver.with(account: account, baseURL: server.tenant.serverURL) { driver in
            let previous = try await driver.send("create_backup", ["master_seed": .string(master)])
            let created = try await driver.send("create_backup", ["master_seed": .string(master)])
            let secret = try created.decode(String.self, at: "private_key")
            let storage = try await driver.send("new_secret_storage_key")
            let keyID = try storage.decode(String.self, at: "key_id")
            let key = try storage.decode(String.self, at: "key")
            try await driver.send("describe_key", ["key_id": .string(keyID), "description": try storage.member("description").value()])
            for name in ["m.cross_signing.master", "m.cross_signing.self_signing", "m.cross_signing.user_signing", Self.name] {
                let value = name == Self.name ? secret : try seeds.decode(String.self, at: JSONKey(name))
                try await driver.send(
                    "store_secret", ["name": .string(name), "key_id": .string(keyID), "key": .string(key), "secret": .string(value)])
            }
            try await driver.send("set_default", ["key_id": .string(keyID)])
            let sent = try await OtherClientRecovery.send(
                Self.body, as: nil, room: room, version: created.decode(String.self, at: "version"),
                publicKey: created.decode(String.self, at: "public_key"), through: driver)
            return Backup(
                masterSeed: master, secret: secret, previousSecret: try previous.decode(String.self, at: "private_key"),
                session: try sent.decode(String.self, at: "session_id"), entry: try sent.member("entry").value())
        }
    }

    /// The request IDs the peer actually received on the wire.
    private static func requests(at other: OtherClientVerification) -> [String] {
        other.drained.compactMap { event in
            guard event.type == "m.secret.request", event.sender == other.peer.user,
                (try? event.content.decode(String.self, at: "requesting_device_id")) == other.mac.rawValue,
                (try? event.content.decode(String.self, at: "name")) == name
            else {
                return nil
            }
            return try? event.content.decode(String.self, at: "request_id")
        }
    }

    /// Waits for the indicated request, within the current reply window.
    private static func backupRequest(at other: OtherClientVerification, app: CapabilityApp, count: Int) async throws -> String {
        try await app.settle("backup key request \(count) at the selected device", untilAsync: {
            try? await other.read()
            return requests(at: other).count >= count
        })
        return try #require(requests(at: other).last)
    }

    /// The timeline already contains the waiting row.
    private static func unreadable(_ app: CapabilityApp) -> Bool {
        (try? app.window.timeline.displayed.contains {
            if case .undecryptable = $0.content { true } else { false }
        }) == true
    }
}
