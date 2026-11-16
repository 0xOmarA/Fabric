import FabricAppRole
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A backup this Mac uploaded can be opened (EI 1.27, `30-e2ee-and-identity.md` "a backup upload can be restored"),
/// through the app as it ships against tuwunel and Synapse: by a tool that shares no code with Fabric (EI's identity
/// driver, vodozemac's `PkDecryption` and `InboundGroupSession`, given only the recovery key), and by a new Mac given only
/// the recovery key, which reads messages sent before it existed. A person who loses the Mac keeps their history.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct BackupRoundTripCapabilityTests {
    /// The room rotates its Megolm session after every message (`rotation_period_msgs: 1`), so Alice's two messages go
    /// out under two sessions, and Bob's answer brings a third, received key. Once the backup holds the three, the tool
    /// restores the backup with the recovery key and decrypts all three messages from the server's copies; then a new
    /// Mac, given only the recovery key, is verified and shows all three.
    @Test(arguments: HomeserverKind.allCases) func aBackupThisMacUploadedOpensInVodozemacAndOnANewMacAcrossARotation(on server: HomeserverKind)
        async throws
    {
        try await SecurityPeers.run(on: server) { scenario, peers in
            // Arrange
            let trip = try await BackupTrip.start(scenario, peers)

            // Act
            let first = try await trip.send("Before the rotation")
            let second = try await trip.send("After the rotation")
            let answer = try await trip.bobSends("Bob's answer")
            let backedUp = try await trip.backedUp(atLeast: 3)
            let opened = try await trip.restoreWithTheTool(key: trip.keyBytes)
            try await trip.app.quit()
            let newMac = try await trip.newMac()
            let entered = try await newMac.perform(.enterRecovery(.recoveryKey(trip.recoveryKey)))
            try await newMac.settle(identity: "the new Mac verified") { $0 == .verified }
            try await newMac.open(trip.room)
            try await newMac.settle("the three messages readable on the new Mac") {
                Set((try? newMac.shownMessages().map(\.event)) ?? []).isSuperset(of: [first, second, answer])
            }
            let shown = try newMac.shownMessages()

            // Assert
            #expect(backedUp >= 3)
            #expect(opened.opened, "\(opened.reason ?? "")")
            #expect(opened.body(of: first) == "Before the rotation")
            #expect(opened.body(of: second) == "After the rotation")
            #expect(opened.body(of: answer) == "Bob's answer")
            #expect(opened.session(of: first) != nil && opened.session(of: first) != opened.session(of: second), "the room did not rotate")
            #expect(entered == .completed(.recoveryUnlocked))
            #expect(shown.first { $0.event == first }?.text == "Before the rotation")
            #expect(shown.first { $0.event == second }?.text == "After the rotation")
            #expect(shown.first { $0.event == answer }?.text == "Bob's answer")
        }
    }

    /// Alice resets the key backup after a message is backed up: the new version holds that message's key again and the
    /// next message's, the tool restores the new version with the recovery key, and a new Mac reads both.
    @Test(arguments: HomeserverKind.allCases) func aBackupThisMacMovedToANewVersionStillOpens(on server: HomeserverKind) async throws {
        try await SecurityPeers.run(on: server) { scenario, peers in
            // Arrange
            let trip = try await BackupTrip.start(scenario, peers)
            let before = try await trip.send("Kept in the first version")
            _ = try await trip.backedUp(atLeast: 1)
            let oldVersion = try #require(try await scenario.server.backupVersion(as: trip.alice)).version

            // Act
            let reset = try await trip.app.perform(.resetBackup(.recoveryKey(trip.recoveryKey)))
            let after = try await trip.send("Sent after the reset")
            let backedUp = try await trip.backedUp(atLeast: 2)
            let newVersion = try #require(try await scenario.server.backupVersion(as: trip.alice)).version
            let opened = try await trip.restoreWithTheTool(key: trip.keyBytes)
            try await trip.app.quit()
            let newMac = try await trip.newMac()
            let entered = try await newMac.perform(.enterRecovery(.recoveryKey(trip.recoveryKey)))
            try await newMac.open(trip.room)
            try await newMac.settle("both messages readable on the new Mac") {
                Set((try? newMac.shownMessages().map(\.event)) ?? []).isSuperset(of: [before, after])
            }

            // Assert
            #expect(reset.succeeded, "\(reset)")
            #expect(newVersion != oldVersion)
            #expect(backedUp >= 2)
            #expect(opened.opened, "\(opened.reason ?? "")")
            #expect(opened.version == newVersion)
            #expect(opened.body(of: before) == "Kept in the first version")
            #expect(opened.body(of: after) == "Sent after the reset")
            #expect(entered == .completed(.recoveryUnlocked))
        }
    }

    /// A new Mac given a well-formed recovery key that is not the account's: the app refuses it and says so, stays
    /// unverified, the message stays unreadable, and no room key from the backup is in its store. The tool refuses the
    /// same key too, and opens the backup with the right one, which names the session the Mac must not hold.
    @Test(arguments: HomeserverKind.allCases) func aWrongRecoveryKeyImportsNothing(on server: HomeserverKind) async throws {
        try await SecurityPeers.run(on: server) { scenario, peers in
            // Arrange
            let trip = try await BackupTrip.start(scenario, peers)
            let sent = try await trip.send("Only the right key opens this")
            _ = try await trip.backedUp(atLeast: 1)
            try await trip.app.quit()
            let wrongBytes = (0..<32).map { _ in UInt8.random(in: 0...255) }
            let wrong = RecoveryKeyText(RecoveryKeyBytes.text(of: wrongBytes))
            let newMac = try await trip.newMac()

            // Act
            let entered = try await newMac.perform(.enterRecovery(.recoveryKey(wrong)))
            try await newMac.open(trip.room)
            try await newMac.settle("the message shown unreadable") { (try? newMac.shownUndecryptable().contains(sent)) == true }
            let refusedByTheTool = try await trip.restoreWithTheTool(key: Data(wrongBytes).base64EncodedString().replacingOccurrences(of: "=", with: ""))
            let opened = try await trip.restoreWithTheTool(key: trip.keyBytes)
            let session = try #require(opened.session(of: sent))
            let stored = try await newMac.storedInboundSessions()

            // Assert
            #expect(entered == .refused(.recoveryInputWrong))
            #expect(try newMac.ownIdentity() != .verified)
            #expect(try !newMac.shownMessages().contains { $0.event == sent })
            #expect(!refusedByTheTool.opened)
            #expect(opened.body(of: sent) == "Only the right key opens this")
            #expect(!stored.contains(session), "\(stored)")
        }
    }
}

/// One round trip's account, room and first Mac: Alice signed in and verified, recovery set up with a random key, key
/// backup on, in an encrypted room Bob made that rotates its session after every message.
@MainActor
struct BackupTrip {
    /// The scenario.
    let scenario: CapabilityScenario
    /// Alice.
    let alice: TestAccount
    /// Bob's nio device.
    let bob: SecurityPeer
    /// The room.
    let room: RoomId
    /// Alice's first Mac.
    let app: CapabilityApp
    /// The recovery key the pane showed.
    let recoveryKey: RecoveryKeyText

    /// The recovery key's 32 bytes, unpadded Base64, decoded by the spec's rules alone.
    var keyBytes: String {
        RecoveryKeyBytes.base64(of: recoveryKey.revealForRecovery()) ?? ""
    }

    /// Sets the trip up.
    static func start(_ scenario: CapabilityScenario, _ peers: SecurityPeers) async throws -> BackupTrip {
        let bob = try await peers.person(prefix: "bob")
        let alice = try await scenario.server.registerUser(prefix: "alice")
        let room = try await rotatingRoom(by: bob.account, inviting: alice, on: scenario.server)
        try await scenario.server.join(alice, to: room)
        try await bob.sync()
        let app = try await scenario.launchApp()
        _ = try await app.signIn(alice)
        try await app.settle(identity: "the first Mac verified by its own identity") { $0 == .verified }
        let made = try await app.perform(.setUpRecovery(.randomKey))
        guard case .completed(.recoveryKeyCreated(let shown?)) = made else {
            throw HarnessFailure.malformed(what: "setting up recovery", reason: "\(made)")
        }
        let enabled = try await app.perform(.enableBackup)
        guard enabled.succeeded else {
            throw HarnessFailure.malformed(what: "turning the backup on", reason: "\(enabled)")
        }
        try await app.open(room)
        return BackupTrip(scenario: scenario, alice: alice, bob: bob, room: room, app: app, recoveryKey: shown)
    }

    /// An encrypted room `creator` makes with `rotation_period_msgs: 1`, inviting `member`.
    private static func rotatingRoom(by creator: TestAccount, inviting member: TestAccount, on server: CapabilityServer) async throws -> RoomId {
        let path = "/_matrix/client/v3/createRoom"
        let body: JSONValue = [
            "name": "Ledger", "invite": [.string(member.userID.rawValue)],
            "initial_state": [
                ["type": "m.room.encryption", "state_key": "", "content": ["algorithm": "m.megolm.v1.aes-sha2", "rotation_period_msgs": 1]]
            ],
        ]
        let response = try await server.tenant.request(RawAdminRequest(method: .post, path: path, body: body), as: creator)
            .requiring(status: 200..<300, path: path)
        let root = try response.document().root
        return try SecurityDecoding.decoded("the created room") { () throws(JSONDecodingError) in try root.decode(RoomId.self, at: "room_id") }
    }

    /// Alice's first Mac sends `text`; its event once placed.
    func send(_ text: String) async throws -> EventId {
        try await app.send(text)
        try await app.settle("“\(text)” placed") { (try? app.shownMessages().contains { $0.text == text }) == true }
        return try #require(try app.shownMessages().first { $0.text == text }?.event)
    }

    /// Bob sends `text`; its event once the Mac shows it.
    func bobSends(_ text: String) async throws -> EventId {
        try await bob.sync()
        let event = try await bob.sendText(text, to: room)
        try await app.settle("Bob's “\(text)” readable") { (try? app.shownMessages().contains { $0.event == event }) == true }
        return event
    }

    /// Settles the first Mac and reads the server's current backup until it holds `count` room keys of the room, up to
    /// twenty rounds; the count reached.
    func backedUp(atLeast count: Int) async throws -> Int {
        var reached = 0
        for _ in 0..<20 {
            try await app.settle("the backup upload") { true }
            if let version = try await scenario.server.backupVersion(as: alice)?.version {
                reached = try await scenario.server.backedUpSessions(in: room, version: version, as: alice).count
            }
            if reached >= count {
                break
            }
        }
        return reached
    }

    /// The identity driver's restore of the current backup with the secret-storage key `key` (unpadded Base64).
    func restoreWithTheTool(key: String) async throws -> ToolRestore {
        let answer = try await IdentityDriver.with(account: alice, baseURL: scenario.server.tenant.serverURL) { driver in
            try await driver.send("restore_backup", ["key": .string(key), "room": .string(room.rawValue)])
        }
        return try SecurityDecoding.decoded("the tool's restore") { () throws(JSONDecodingError) in
            guard try answer.decode(Bool.self, at: "opened") else {
                return ToolRestore(opened: false, reason: try answer.decodeIfPresent(String.self, at: "reason"), version: nil, events: [])
            }
            let events = try answer.member("events").elements().map { event throws(JSONDecodingError) in
                ToolRestore.Event(
                    event: try event.decode(EventId.self, at: "event_id"), session: try event.decodeIfPresent(String.self, at: "session_id"),
                    body: try event.decodeIfPresent(String.self, at: "body"))
            }
            return ToolRestore(opened: true, reason: nil, version: try answer.decode(String.self, at: "version"), events: events)
        }
    }

    /// A new Mac of Alice, signed in and settled unverified with recovery set up.
    func newMac() async throws -> CapabilityApp {
        let mac = try await scenario.launchApp()
        _ = try await mac.signIn(alice)
        try await mac.settle(identity: "the new Mac unverified, with recovery set up") {
            if case .thisDeviceUnverified(let options) = $0 { options.recovery == .configured } else { false }
        }
        return mac
    }
}

/// What the tool's restore found.
struct ToolRestore: Sendable {
    /// One event of the room.
    struct Event: Sendable {
        /// The event.
        let event: EventId
        /// Its Megolm session.
        let session: String?
        /// Its decrypted body; nil when no backed-up session opened it.
        let body: String?
    }

    /// Whether the key opened the backup.
    let opened: Bool
    /// Why it did not.
    let reason: String?
    /// The version restored.
    let version: String?
    /// The room's encrypted events.
    let events: [Event]

    /// The body the tool decrypted for `event`.
    func body(of event: EventId) -> String? {
        events.first { $0.event == event }?.body
    }

    /// The session of `event`.
    func session(of event: EventId) -> String? {
        events.first { $0.event == event }?.session
    }
}

extension CapabilityApp {
    /// The session IDs of every inbound Megolm session the signed-in account's store holds.
    func storedInboundSessions() async throws -> [String] {
        let readers = try session.surface.readers
        let lines = try await readers.read { snapshot throws(StoreFailure) -> [String] in
            try snapshot.query(RecoveryDiagnostics.stored, NoBindings())
        }.value
        return lines.map { String($0.split(separator: ":").first ?? "") }
    }
}

extension RecoveryKeyBytes {
    /// The recovery key text of `key` by the spec's rules alone (`end_to_end_encryption.md` "Key representation"):
    /// Base58 of `0x8B 0x01`, the key and a parity byte that XORs everything to zero, in groups of four.
    static func text(of key: [UInt8]) -> String {
        let alphabet = Array("123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz")
        let framed = [0x8B, 0x01] + key
        var number = framed + [framed.reduce(0, ^)]
        var digits: [Character] = []
        while number.contains(where: { $0 != 0 }) {
            var remainder = 0
            for index in number.indices {
                let value = remainder * 256 + Int(number[index])
                number[index] = UInt8(value / 58)
                remainder = value % 58
            }
            digits.append(alphabet[remainder])
        }
        let encoded = String(digits.reversed())
        return stride(from: 0, to: encoded.count, by: 4).map { String(encoded.dropFirst($0).prefix(4)) }.joined(separator: " ")
    }
}
