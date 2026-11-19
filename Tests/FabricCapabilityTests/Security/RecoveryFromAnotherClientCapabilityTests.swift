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
/// `m.megolm_backup.v1` encrypted under it, a backup version signed by her master key, and messages whose sessions only
/// that backup holds. Her new Mac then enters the recovery key, or the passphrase, as the Enter Recovery Key page hands
/// it on, and is read where other clients and the person see it: the self-signing signature tuwunel lists on the Mac,
/// its own identity state, and the messages in its timeline.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RecoveryFromAnotherClientCapabilityTests {
    /// The recovery key another client showed (48 characters in groups of four) verifies the new Mac and restores the
    /// backup: tuwunel lists the Mac signed by Alice's self-signing key, and the message only the backup's session
    /// decrypts, from a device the Mac never saw, shows in the timeline.
    @Test(arguments: HomeserverKind.allCases) func aRecoveryKeyFromAnotherClientVerifiesThisMacAndRestoresTheBackup(on server: HomeserverKind)
        async throws
    {
        try await SecurityPeers.run(on: server) { scenario, peers in
            // Arrange
            let other = try await OtherClientRecovery.setUp(scenario, peers, passphrase: nil, senders: [.unseenDevice])

            let timeline = try other.app.window.timeline
            try await other.app.settle("the recovery-key remedy on the unverified Mac") {
                (try? other.app.securityOverview()?.keyStorage) == .backupUntrusted
                    && UndecryptableText.fix(of: .sentBeforeThisDevice, remedies: timeline.undecryptableRemedies) == .restoreFromRecoveryKey
            }

            // Act
            let entered = try await other.app.perform(.enterRecovery(.recoveryKey(other.recoveryKey)))
            try await other.app.settle(identity: "this Mac verified by the recovered identity") { $0 == .verified }
            try await other.readEveryMessage()
            let published = try await scenario.server.publishedKeys(of: other.alice.userID, device: try other.app.device, as: other.alice)

            // Assert
            #expect(entered == .completed(.recoveryUnlocked))
            #expect(published.deviceSignedBySelfSigning)
            #expect(published.master?.key == other.master)
        }
    }

    /// The passphrase chosen for the key on another client, its PBKDF2 parameters read from the key's description,
    /// verifies the new Mac and restores the backup as the recovery key does.
    @Test func aPassphraseFromAnotherClientVerifiesThisMacAndRestoresTheBackup() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let other = try await OtherClientRecovery.setUp(scenario, peers, passphrase: OtherClientRecovery.passphrase, senders: [.unseenDevice])

            // Act
            let entered = try await other.app.perform(.enterRecovery(.passphrase(Passphrase(OtherClientRecovery.passphrase))))
            try await other.app.settle(identity: "this Mac verified by the recovered identity") { $0 == .verified }
            try await other.readEveryMessage()
            let published = try await scenario.server.publishedKeys(of: other.alice.userID, device: try other.app.device, as: other.alice)

            // Assert
            #expect(entered == .completed(.recoveryUnlocked))
            #expect(published.deviceSignedBySelfSigning)
            #expect(published.master?.key == other.master)
        }
    }

    /// A backup holding keys from a device deleted before the Mac signed in, a device the Mac never queried and a device
    /// it lists, restored by the recovery key: every message is readable, every time (ten runs). The keys of the first two
    /// name no device the Mac can attribute; they are held and bound to their messages' sender.
    @Test(arguments: 1...10) func keysFromDeletedUnqueriedAndKnownDevicesAreAllRestored(run: Int) async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let other = try await OtherClientRecovery.setUp(scenario, peers, passphrase: nil, senders: [.deletedDevice, .unseenDevice, .knownDevice])

            // Act
            _ = try await other.app.perform(.enterRecovery(.recoveryKey(other.recoveryKey)))
            try await other.app.settle(identity: "this Mac verified by the recovered identity") { $0 == .verified }
            try await other.readEveryMessage()

            // Assert
            #expect(try other.app.shownMessages().map(\.text).sorted() == other.bodies.sorted(), "run \(run)")
        }
    }

    /// Offline: a phone signed out before the Mac signed in backed up a session whose message nobody has sent yet. The
    /// restore finds no message and no device to name its owner, and holds the copy. Once every room is restored the
    /// backup's endpoints answer nothing but 503, and only then does the message arrive: it decrypts from the held copy,
    /// and every request the Mac made to the backup since the block failed.
    @Test func aHeldKeyOpensItsFirstMessageWithTheBackupOutOfReach() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let other = try await OtherClientRecovery.setUp(scenario, peers, passphrase: nil, senders: [.deletedDevice], unsentFrom: .deletedDevice)
            _ = try await other.app.perform(.enterRecovery(.recoveryKey(other.recoveryKey)))
            try await other.app.settle(identity: "this Mac verified by the recovered identity") { $0 == .verified }
            try await other.readEveryMessage()
            try await other.settleRestoreFinished()
            let blocked = ReplacementResponse(status: 503, body: .json(["errcode": "M_UNKNOWN", "error": "backup out of reach"]))
            _ = try await other.app.listener.addRule(ProxyMatch(path: "^/_matrix/client/v3/room_keys/"), .replace(blocked, forward: .never))
            let mark = try await other.app.listener.logMark()

            // Act
            try await other.sendUnsent()
            try await other.app.settle("the unsent message decrypted from the held copy") {
                (try? other.app.shownMessages().contains { $0.text == OtherClientRecovery.unsentBody }) == true
            }
            let backupCalls = try await other.app.listener.log(since: mark).filter { $0.path.hasPrefix("/_matrix/client/v3/room_keys/") }

            // Assert
            #expect(try other.app.shownMessages().map(\.text).contains(OtherClientRecovery.unsentBody))
            #expect(backupCalls.allSatisfy { $0.status == 503 || $0.status == nil }, "\(backupCalls.map { "\($0.method) \($0.path) \($0.status ?? 0)" })")
        }
    }

    /// After the restore, Alice's other device backs up a new key and sends a message under it, which the Mac never
    /// receives from the device: the message arrives undecryptable, the on-demand fetch asks the backup for that one
    /// session, and the message becomes readable without another restore. The key is in the backup before the message is
    /// sent, so the first fetch finds it; the order in which the key reaches the backup only after the fetch is the next
    /// test.
    @Test func aKeyAddedToTheBackupAfterTheRestoreIsFetchedForItsMessage() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let other = try await OtherClientRecovery.setUp(scenario, peers, passphrase: nil, senders: [.unseenDevice])
            _ = try await other.app.perform(.enterRecovery(.recoveryKey(other.recoveryKey)))
            try await other.app.settle(identity: "this Mac verified by the recovered identity") { $0 == .verified }
            try await other.readEveryMessage()

            // Act
            let later = "Backed up after this Mac restored"
            try await other.sendBackedUp(later, sender: .unseenDevice)
            try await other.app.settle("the later message decrypted through the backup") {
                (try? other.app.shownMessages().contains { $0.text == later }) == true
            }

            // Assert
            #expect(try other.app.shownMessages().map(\.text).contains(later))
        }
    }

    /// The order the lead's loaded run hit (2026-11-15): Alice's other device sends a message and backs its key up only
    /// after the Mac's fetch for that session was answered "no such key" (404), as a device that backs keys up a moment
    /// after it sends does. The fetch that found nothing is not final: within one step of the retry pace
    /// (`BackupFetchPace.steps`, the first is one minute) the Mac asks again, finds the key, and the message shows,
    /// without a relaunch. Each fetch of the session is one `GET /room_keys/keys/{room}/{session}` at tuwunel: 404, then
    /// 200, and nothing more.
    @Test func aKeyBackedUpOnlyAfterTheFetchFoundNothingIsFetchedAgain() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let other = try await OtherClientRecovery.setUp(scenario, peers, passphrase: nil, senders: [.unseenDevice])
            _ = try await other.app.perform(.enterRecovery(.recoveryKey(other.recoveryKey)))
            try await other.app.settle(identity: "this Mac verified by the recovered identity") { $0 == .verified }
            try await other.readEveryMessage()
            let mark = try await other.app.listener.logMark()
            let later = "Backed up only after this Mac asked"
            let held = try await other.sendHoldingBackup(later)
            try await other.app.settle("the fetch of the later message's session answered no such key", untilAsync: {
                (try? await other.sessionFetches(since: mark))?.contains(404) == true
            })
            let shownBeforeUpload = try other.app.shownMessages().map(\.text).contains(later)

            // Act
            try await other.upload(held)
            try await other.server.timeline.advance(by: .seconds(60))
            do {
                try await other.app.settle("the later message decrypted once its key reached the backup") {
                    (try? other.app.shownMessages().contains { $0.text == later }) == true
                }
            } catch {
                Issue.record("store \(await other.storeReport()); fetches \((try? await other.sessionFetches(since: mark)) ?? [])")
                throw error
            }
            let fetches = try await other.sessionFetches(since: mark)

            // Assert
            #expect(!shownBeforeUpload)
            #expect(try other.app.shownMessages().map(\.text).contains(later))
            #expect(fetches == [404, 200])
        }
    }
}

/// Which device a backed-up session names as its creator.
enum BackedUpSender: Sendable, Hashable {
    /// A device the server never listed: random keys, as another person's device the Mac never queried.
    case unseenDevice
    /// Alice's phone, listed by the server: the Mac lists it too.
    case knownDevice
    /// Alice's other phone, which sent and backed up its message and was then signed out, before the Mac signed in.
    case deletedDevice

    /// The device the session names: Alice's phone, her signed-out phone, or none the server lists.
    func device(phone: DeviceId, gone: DeviceId?) -> DeviceId? {
        switch self {
        case .unseenDevice: nil
        case .knownDevice: phone
        case .deletedDevice: gone
        }
    }

    /// The body of its message.
    var body: String {
        switch self {
        case .unseenDevice: "From a device this Mac never saw"
        case .knownDevice: "From Alice's phone"
        case .deletedDevice: "From a phone signed out since"
        }
    }
}

/// Alice's account as another client left it after setting up recovery, and her new Mac signed in, unverified.
@MainActor
struct OtherClientRecovery {
    /// The passphrase of the passphrase variant.
    static let passphrase = "correct horse battery staple"

    /// The new Mac.
    let app: CapabilityApp
    /// The scenario's server.
    let server: CapabilityServer
    /// Alice.
    let alice: TestAccount
    /// Alice's phone, the other client.
    let phone: TestAccount
    /// The encrypted room the messages are in.
    let room: RoomId
    /// The recovery key the other client showed.
    let recoveryKey: RecoveryKeyText
    /// The backup version the other client created.
    let version: String
    /// The backup's public key.
    let publicKey: String
    /// Alice's master key, unpadded Base64.
    let master: String
    /// The bodies of the messages whose sessions only the backup holds.
    let bodies: [String]
    /// The event content of a backed-up message not sent yet, when `setUp` was asked for one.
    let unsent: JSONValue?

    /// The body of the message not sent at setup.
    static let unsentBody = "Sent once the backup was out of reach"

    /// Sets the account up as the other client would, the key derived from `passphrase` when given, sends one backed-up
    /// message per sender in `senders`, backs up one more as `unsentFrom` without sending it when given, and signs the
    /// new Mac in, settled unverified with recovery set up.
    static func setUp(
        _ scenario: CapabilityScenario, _ peers: SecurityPeers, passphrase: String?, senders: [BackedUpSender],
        unsentFrom: BackedUpSender? = nil
    ) async throws -> OtherClientRecovery {
        let alice = try await scenario.server.registerUser(prefix: "alice")
        let bob = try await peers.person(prefix: "bob")
        let room = try await bob.createRoom(named: "History", encryption: .encrypted, members: [alice])
        let phone = try await peers.anotherDevice(of: alice)
        let gone = senders.contains(.deletedDevice) || unsentFrom == .deletedDevice ? try await peers.anotherDevice(of: alice) : nil
        let made = try await IdentityDriver.with(account: phone.account, baseURL: scenario.server.tenant.serverURL) { driver in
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
            let version = try backup.decode(String.self, at: "version")
            let publicKey = try backup.decode(String.self, at: "public_key")
            for sender in senders {
                let device = sender.device(phone: phone.device, gone: gone?.device)
                try await Self.send(sender.body, as: device, room: room, version: version, publicKey: publicKey, through: driver)
            }
            let unsent: JSONValue? =
                switch unsentFrom {
                case nil: nil
                case let sender?:
                    try await Self.send(
                        unsentBody, as: sender.device(phone: phone.device, gone: gone?.device), room: room, version: version,
                        publicKey: publicKey, through: driver, sending: false
                    ).member("content").value()
                }
            return (master, key, version, publicKey, unsent)
        }
        if let gone {
            let path = "/_matrix/client/v3/logout"
            _ = try await scenario.server.tenant.request(RawAdminRequest(method: .post, path: path, body: [:]), as: gone.account)
                .requiring(status: 200..<300, path: path)
        }
        let app = try await scenario.launchApp()
        _ = try await app.signIn(alice)
        try await app.settle(identity: "the new Mac unverified, with recovery set up") {
            if case .thisDeviceUnverified(let options) = $0 { options.recovery == .configured } else { false }
        }
        return OtherClientRecovery(
            app: app, server: scenario.server, alice: alice, phone: phone.account, room: room,
            recoveryKey: RecoveryKeyText(try made.1.decode(String.self, at: "recovery_key")), version: made.2, publicKey: made.3, master: made.0,
            bodies: senders.map(\.body), unsent: made.4)
    }

    /// The other client sends `body` into `room`, encrypted under a new session created by `device` (a device the server
    /// never listed when nil), and backs that session up first; the Mac never receives its key from the device. With `sending`
    /// false the message is only backed up, and the answer holds its event content; with `backingUp` false the message is
    /// sent and the key is not uploaded, and the answer holds the backup entry and its session.
    @discardableResult
    static func send(
        _ body: String, as device: DeviceId?, room: RoomId, version: String, publicKey: String, through driver: IdentityDriver,
        sending: Bool = true, backingUp: Bool = true
    ) async throws -> JSONView {
        try await driver.send(
            "send_backed_up_message",
            [
                "room": .string(room.rawValue), "body": .string(body), "version": .string(version), "public_key": .string(publicKey),
                "device_id": .string(device?.rawValue ?? "UNSEEN"), "sender_device": device.map { .string($0.rawValue) } ?? .null,
                "send": .bool(sending), "backup": .bool(backingUp),
            ])
    }

    /// The other client sends `body` now as a device the server never listed, and holds its key back from the backup.
    func sendHoldingBackup(_ body: String) async throws -> HeldBackupEntry {
        try await IdentityDriver.with(account: phone, baseURL: server.tenant.serverURL) { driver in
            let sent = try await Self.send(
                body, as: nil, room: room, version: version, publicKey: publicKey, through: driver, backingUp: false)
            return HeldBackupEntry(session: try sent.decode(String.self, at: "session_id"), entry: try sent.member("entry").value())
        }
    }

    /// The other client uploads the key `sendHoldingBackup` held back.
    func upload(_ held: HeldBackupEntry) async throws {
        _ = try await IdentityDriver.with(account: phone, baseURL: server.tenant.serverURL) { driver in
            try await driver.send(
                "upload_backup_entry",
                ["room": .string(room.rawValue), "session_id": .string(held.session), "entry": held.entry, "version": .string(version)])
        }
    }

    /// The statuses of the Mac's fetches of one session from the backup (`GET /room_keys/keys/{room}/{session}`) since
    /// `mark`, in order; nil for a request that got no answer.
    func sessionFetches(since mark: Int) async throws -> [Int?] {
        try await app.listener.log(since: mark)
            .filter { $0.method == "GET" && $0.path.hasPrefix("/_matrix/client/v3/room_keys/keys/") && $0.path.split(separator: "/").count == 7 }
            .map(\.status)
    }

    /// Sends the message `setUp` backed up without sending, as Alice's phone, straight at tuwunel.
    func sendUnsent() async throws {
        let content = try #require(unsent, "setUp backed up no unsent message")
        let encodedRoom = room.rawValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? room.rawValue
        let path = "/_matrix/client/v3/rooms/\(encodedRoom)/send/m.room.encrypted/unsent\(UInt32.random(in: 0...UInt32.max))"
        _ = try await server.tenant.request(RawAdminRequest(method: .put, path: path, body: content), as: phone)
            .requiring(status: 200..<300, path: path)
    }

    /// Settles until the restore finished every room it planned.
    func settleRestoreFinished() async throws {
        try await app.settle("the backup's restore finished every room", untilAsync: {
            guard let readers = try? app.session.surface.readers else {
                return false
            }
            let states = try? await readers.read { snapshot throws(StoreFailure) in
                try snapshot.query(RecoveryDiagnostics.restoreStates, NoBindings())
            }.value
            return states.map { !$0.isEmpty && $0.allSatisfy { $0 == "2" } } ?? false
        })
    }

    /// The other client sends and backs up `body` now, as `sender` (a device the server never listed, or Alice's phone).
    func sendBackedUp(_ body: String, sender: BackedUpSender) async throws {
        _ = try await IdentityDriver.with(account: phone, baseURL: server.tenant.serverURL) { driver in
            try await Self.send(
                body, as: sender == .knownDevice ? phone.deviceID : nil, room: room, version: version, publicKey: publicKey, through: driver)
        }
    }

    /// Opens the room and settles until every backed-up message shows decrypted; on failure, says what the store holds.
    func readEveryMessage() async throws {
        try await app.open(room)
        do {
            try await app.settle("every backed-up message decrypted") {
                Set((try? app.shownMessages().map(\.text)) ?? []).isSuperset(of: bodies)
            }
        } catch {
            Issue.record("shown \((try? app.shownMessages().map(\.text)) ?? []); store \(await storeReport())")
            throw error
        }
    }

    /// The undecryptable messages' reasons and sessions, the sessions a fetch was started for, and the held copies.
    func storeReport() async -> String {
        guard let readers = try? app.session.surface.readers else {
            return "no store"
        }
        let read = try? await readers.read { snapshot throws(StoreFailure) -> String in
            let waiting = try snapshot.query(RecoveryDiagnostics.undecryptable, NoBindings())
            let asked = try snapshot.query(RecoveryDiagnostics.asked, NoBindings())
            let held = try snapshot.query(RecoveryDiagnostics.held, NoBindings())
            let stored = try snapshot.query(RecoveryDiagnostics.stored, NoBindings())
            return "undecryptable \(waiting) asked \(asked) held \(held) stored \(stored)"
        }.value
        return read ?? "unreadable store"
    }
}

/// A backup entry the other client made and has not uploaded yet.
struct HeldBackupEntry: Sendable {
    /// The session it holds.
    let session: String
    /// The entry as `PUT /room_keys/keys` takes it.
    let entry: JSONValue
}

/// Reads of the store the recovery tests report when a message stays unreadable.
enum RecoveryDiagnostics: StoreQuery {
    /// Each undecryptable message's reason code and session.
    case undecryptable
    /// The sessions an on-demand fetch was started for.
    case asked
    /// The sessions held for their first message.
    case held
    /// The stored inbound sessions with their provenance code.
    case stored
    /// Each restored room's state code (2 is done).
    case restoreStates

    /// None.
    typealias Bindings = NoBindings
    /// One line per row.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .undecryptable: "SELECT reason || ':' || coalesce(session_id, '-') FROM undecryptable"
        case .asked: "SELECT session_id FROM backup_fetch_asked"
        case .held: "SELECT session_id FROM backup_held_copy"
        case .stored: "SELECT session_id || ':' || provenance FROM inbound_megolm"
        case .restoreStates: "SELECT CAST(state AS TEXT) FROM restore_progress"
        }
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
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
