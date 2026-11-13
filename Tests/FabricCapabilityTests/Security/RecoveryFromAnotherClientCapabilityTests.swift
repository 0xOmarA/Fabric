import FabricAppRole
import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Recovery with secret storage another client set up, through the app as it ships (the owner's report of 2026-11-13:
/// "the recovery flow does not work at all"; spec "Secrets", "Deriving keys from passphrases", "Server-side key
/// backups"). Alice's other device writes everything a third-party client writes when it sets up recovery, from the
/// spec alone (`Tests/Peers/EI/identity_driver.py`, sharing no code with Fabric): her cross-signing identity, a
/// secret-storage key (random, or derived from a passphrase with PBKDF2-SHA512 at 500,000 iterations as Element
/// derives it) with its description, `m.secret_storage.default_key`, the three cross-signing private keys and
/// `m.megolm_backup.v1` encrypted under it, a backup version signed by her master key, and one message whose session
/// only that backup holds. Her new Mac then enters the recovery key, or the passphrase, as the Enter Recovery Key page
/// hands it on, and is read where other clients and the person see it: the self-signing signature tuwunel lists on the
/// Mac, its own identity state, and the message in its timeline.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RecoveryFromAnotherClientCapabilityTests {
    /// The recovery key another client showed (48 characters in groups of four) verifies the new Mac and restores the
    /// backup: tuwunel lists the Mac signed by Alice's self-signing key, and the message only the backup's session
    /// decrypts shows in the timeline.
    @Test func aRecoveryKeyFromAnotherClientVerifiesThisMacAndRestoresTheBackup() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let other = try await OtherClientRecovery.setUp(scenario, peers, passphrase: nil)

            // Act
            let entered = try await other.app.perform(.enterRecovery(.recoveryKey(other.recoveryKey)))
            try await other.app.settle(identity: "this Mac verified by the recovered identity") { $0 == .verified }
            try await other.app.open(other.room)
            try? await other.app.settle("the backed-up message decrypted") {
                (try? other.app.shownMessages().contains { $0.text == OtherClientRecovery.body }) == true
            }
            Issue.record("DIAG \(try await other.diagnosis())")
            let published = try await scenario.server.publishedKeys(of: other.alice.userID, device: try other.app.device, as: other.alice)

            // Assert
            #expect(entered == .completed(.recoveryUnlocked))
            #expect(published.deviceSignedBySelfSigning)
            #expect(published.master?.key == other.master)
        }
    }

    /// Control: the backed-up session names a device Fabric lists (Alice's nio phone), so its owner is known without a
    /// waiting message.
    @Test func aBackedUpSessionFromAKnownDeviceIsRestored() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let other = try await OtherClientRecovery.setUp(scenario, peers, passphrase: nil, knownSender: true)

            // Act
            let entered = try await other.app.perform(.enterRecovery(.recoveryKey(other.recoveryKey)))
            try await other.app.settle(identity: "this Mac verified by the recovered identity") { $0 == .verified }
            try await other.app.open(other.room)
            try? await other.app.settle("the backed-up message decrypted") {
                (try? other.app.shownMessages().contains { $0.text == OtherClientRecovery.body }) == true
            }
            Issue.record("DIAG \(try await other.diagnosis())")

            // Assert
            #expect(entered == .completed(.recoveryUnlocked))
        }
    }

    /// The passphrase chosen for the key on another client, its PBKDF2 parameters read from the key's description,
    /// verifies the new Mac and restores the backup as the recovery key does.
    @Test func aPassphraseFromAnotherClientVerifiesThisMacAndRestoresTheBackup() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let other = try await OtherClientRecovery.setUp(scenario, peers, passphrase: OtherClientRecovery.passphrase)

            // Act
            let entered = try await other.app.perform(.enterRecovery(.passphrase(Passphrase(OtherClientRecovery.passphrase))))
            try await other.app.settle(identity: "this Mac verified by the recovered identity") { $0 == .verified }
            try await other.app.open(other.room)
            try? await other.app.settle("the backed-up message decrypted") {
                (try? other.app.shownMessages().contains { $0.text == OtherClientRecovery.body }) == true
            }
            Issue.record("DIAG \(try await other.diagnosis())")
            let published = try await scenario.server.publishedKeys(of: other.alice.userID, device: try other.app.device, as: other.alice)

            // Assert
            #expect(entered == .completed(.recoveryUnlocked))
            #expect(published.deviceSignedBySelfSigning)
            #expect(published.master?.key == other.master)
        }
    }
}

/// Alice's account as another client left it after setting up recovery, and her new Mac signed in, unverified.
@MainActor
struct OtherClientRecovery {
    /// The message whose session only the backup holds.
    static let body = "Sent before this Mac existed"
    /// The passphrase of the passphrase variant.
    static let passphrase = "correct horse battery staple"

    /// The new Mac.
    let app: CapabilityApp
    /// Alice.
    let alice: TestAccount
    /// The encrypted room the message is in.
    let room: RoomId
    /// The recovery key the other client showed.
    let recoveryKey: RecoveryKeyText
    /// The backup version the other client created.
    let version: String
    /// The message whose session only the backup holds.
    let event: EventId
    /// Alice's master key, unpadded Base64.
    let master: String

    /// Sets the account up as the other client would, the key derived from `passphrase` when given, and signs the new
    /// Mac in, settled unverified with recovery set up.
    static func setUp(_ scenario: CapabilityScenario, _ peers: SecurityPeers, passphrase: String?, knownSender: Bool = false) async throws -> OtherClientRecovery {
        let alice = try await scenario.server.registerUser(prefix: "alice")
        let bob = try await peers.person(prefix: "bob")
        let room = try await bob.createRoom(named: "History", encryption: .encrypted, members: [alice])
        let phone = try await peers.anotherDevice(of: alice)
        return try await IdentityDriver.with(account: phone.account, baseURL: scenario.server.tenant.serverURL) { driver in
            let identity = try await driver.send("bootstrap_identity")
            let seeds = try identity.member("seeds")
            let master = try identity.member("public").decode(String.self, at: "master")
            let key =
                if let passphrase {
                    try await driver.send("new_passphrase_key", ["passphrase": .string(passphrase)])
                } else {
                    try await driver.send("new_secret_storage_key")
                }
            let keyID = try key.decode(String.self, at: "key_id")
            let secretKey = try key.decode(String.self, at: "key")
            try await driver.send("describe_key", ["key_id": .string(keyID), "description": try key.member("description").value()])
            for usage in ["master", "self_signing", "user_signing"] {
                try await driver.send(
                    "store_secret",
                    [
                        "name": .string("m.cross_signing.\(usage)"), "key_id": .string(keyID), "key": .string(secretKey),
                        "secret": .string(try seeds.decode(String.self, at: JSONKey(usage))),
                    ])
            }
            try await driver.send("set_default", ["key_id": .string(keyID)])
            let backup = try await driver.send("create_backup", ["master_seed": .string(try seeds.decode(String.self, at: "master"))])
            try await driver.send(
                "store_secret",
                [
                    "name": "m.megolm_backup.v1", "key_id": .string(keyID), "key": .string(secretKey),
                    "secret": .string(try backup.decode(String.self, at: "private_key")),
                ])
            let sent = try await driver.send(
                "send_backed_up_message",
                [
                    "room": .string(room.rawValue), "body": .string(body), "version": .string(try backup.decode(String.self, at: "version")),
                    "public_key": .string(try backup.decode(String.self, at: "public_key")), "device_id": .string(phone.device.rawValue),
                    "sender_device": knownSender ? .string(phone.device.rawValue) : .null,
                ])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.settle(identity: "the new Mac unverified, with recovery set up") {
                if case .thisDeviceUnverified(let options) = $0 { options.recovery == .configured } else { false }
            }
            return OtherClientRecovery(
                app: app, alice: alice, room: room, recoveryKey: RecoveryKeyText(try key.decode(String.self, at: "recovery_key")),
                version: try backup.decode(String.self, at: "version"), event: try sent.decode(EventId.self, at: "event_id"), master: master)
        }
    }
}

extension OtherClientRecovery {
    /// What the app holds of the backup's restore and of the backed-up message: the restore's totals for the version
    /// and the message's row as the timeline shows it.
    func diagnosis() async throws -> String {
        let version = try BackupVersion(self.version)
        let summary = try await app.session.surface.readers.read { snapshot throws(StoreFailure) in
            try RestoreProgressStore.summary(version, in: snapshot)
        }.value
        let row = try app.window.timeline.displayed.first { TimelineRowHeader.header(of: $0.content)?.event == event }
        let texts = try app.shownMessages().map(\.text)
        return "restore \(summary) texts \(texts) row \(row.map { String(describing: $0.content).suffix(300) } ?? "none")"
    }
}

/// `Tests/Peers/EI/identity_driver.py` over JSON lines: another device of the user that writes cross-signing, secret
/// storage and backups from the spec alone, straight at the server with its own access token.
struct IdentityDriver: Sendable {
    /// The JSON-line connection.
    let peer: JSONLinePeer

    /// Runs `body` with the driver configured for `account` on `baseURL`, stopping it afterwards.
    static func with<Result>(account: TestAccount, baseURL: URL, _ body: (IdentityDriver) async throws -> Result) async throws -> Result {
        let environment = HarnessEnvironment.current
        let directory = try await HarnessPool.shared.allocateDirectory(suite: "identity_driver")
        let path = environment.peersDirectory.appending(path: "EI/identity_driver.py", directoryHint: .notDirectory)
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "identity_driver", executable: environment.python, arguments: [path.path(percentEncoded: false)],
                environment: ["PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1"],
                logFile: directory.appending(path: "identity_driver.log", directoryHint: .notDirectory), input: .commands, output: .lines))
        let driver = IdentityDriver(peer: JSONLinePeer(process: process))
        do {
            _ = try await driver.send(
                "configure",
                [
                    "base_url": .string(baseURL.absoluteString), "user_id": .string(account.userID.rawValue),
                    "access_token": .string(account.accessToken), "password": .string(account.password),
                ])
            let result = try await body(driver)
            await driver.peer.stop()
            return result
        } catch {
            await driver.peer.stop()
            throw error
        }
    }

    /// One command.
    @discardableResult
    func send(_ command: String, _ arguments: JSONValue = .object(JSONObject())) async throws -> JSONView {
        try await peer.send(command, arguments)
    }
}
