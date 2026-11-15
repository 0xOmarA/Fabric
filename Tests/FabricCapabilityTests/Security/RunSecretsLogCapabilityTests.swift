import FabricAccount
import FabricAppRole
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricRuntime
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestStore
import FabricUI
import Foundation
import Testing

// The check reads `LogTap`, which exists in debug builds only (backbone 7.6).
#if DEBUG
/// No secret a whole encrypted session held reaches a log line, at any level, private values included (requirement 8,
/// "Logging"; backbone 7.3), through the app as it ships against tuwunel and Synapse: the run-time half of what
/// lint L48 (`scripts/check-unloggable.sh`) proves at compile time, for the values themselves, whatever type carried them.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RunSecretsLogCapabilityTests {
    /// Alice signs in, sets up recovery with a random key and turns on key backup; she sends in an encrypted room (the
    /// room key goes to Bob's cross-signed device), Bob answers (his key comes in), the backup uploads both sessions;
    /// she changes the recovery key to a passphrase, exports her room keys and imports the file again, and verifies Bob
    /// by SAS. Then every emission the tap heard, every level, values in full, is searched for each secret the run
    /// held, read back from where it lives: the password and every access token the app sent (the proxy's log) and any
    /// refresh token it was given (the recorded login answer); each room key (from the app's own export, opened here
    /// with FabricCrypto's reader: the exported key as text and its 128-byte ratchet); the device's Curve25519 and
    /// Ed25519 private keys (the stored Olm account); the master, self-signing, user-signing and backup private keys
    /// (the store's private keys); the recovery key (as shown, without spaces, and its 32 bytes) and the passphrase; the
    /// export's passphrase; and every Keychain item the app wrote, the store's sealing key among them. Bytes are looked
    /// for as Base64 (standard and URL-safe, at each of the three alignments), as hex in both cases and as a printed
    /// byte list; text as it is, as Base64 and as hex of its UTF-8. Every user, room, device and event ID of the run must
    /// also stay out of what the unified log shows in clear (`publicText`, also read percent-decoded, as a logged request path
    /// carries an ID): an identifier logged public fails.
    @Test(arguments: HomeserverKind.allCases) func noSecretTheRunHeldReachesAnyLogLine(on server: HomeserverKind) async throws {
        try await LogTap.listen { tap in
            try await SecurityPeers.run(on: server) { scenario, peers in
                // Arrange
                let bob = try await peers.person(prefix: "bob")
                let bobIdentity = try await bob.publishIdentity()
                let alice = try await scenario.server.registerUser(prefix: "alice")
                let room = try await bob.createRoom(named: "Ledger", encryption: .encrypted, members: [alice])
                let app = try await scenario.launchApp()
                _ = try await app.listener.addRule(.exactPath("/_matrix/client/v3/login", method: .post), .record)
                _ = try await app.listener.addRule(.exactPath("/_matrix/client/v3/refresh", method: .post), .record)
                let folder = try await HarnessPool.shared.allocateDirectory(suite: "run-secrets")
                let exportFile = folder.appending(path: "room-keys.txt", directoryHint: .notDirectory)
                let exportPassphrase = "export \(UUID().uuidString)"
                let recoveryPassphrase = "recovery \(UUID().uuidString)"

                // Act
                _ = try await app.signIn(alice)
                try await app.settle(identity: "This Mac verified by its own identity") { $0 == .verified }
                let made = try await app.perform(.setUpRecovery(.randomKey))
                let enabled = try await app.perform(.enableBackup)
                try await app.open(room)
                try await app.send("The ledger balances")
                try await app.settle("Alice's message placed") {
                    (try? app.shownMessages().contains { $0.text == "The ledger balances" }) == true
                }
                try await bob.sync()
                let answer = try await bob.sendText("Then we close the quarter", to: room)
                try await app.settle("Bob's message readable") { (try? app.shownMessages().contains { $0.event == answer }) == true }
                let backedUp = try await Self.backedUp(atLeast: 2, by: app, of: alice, on: scenario.server)
                let changed = try await app.perform(.changeRecoveryKey(.passphrase(Passphrase(recoveryPassphrase))))
                let exported = try await app.perform(.exportKeys(destination: exportFile, passphrase: Passphrase(exportPassphrase)))
                let imported = try await app.perform(.importKeys(source: exportFile, passphrase: Passphrase(exportPassphrase)))
                let mac = try app.device
                let sas = try await SpecSas.start(from: bob, to: alice.userID, device: mac)
                let sheet = try await app.settle(sheet: "the incoming request's sheet") { $0 == .incomingRequest }
                await app.press(.accept, on: sheet)
                try await app.settle(sheet: "the accept sent") { $0 == .negotiating }
                try await sas.sendKey()
                try await app.settle(sheet: "the numbers shown") { if case .comparing = $0 { true } else { false } }
                _ = try await sas.numbers()
                try await sas.sendMac([("ed25519:\(bob.device.rawValue)", try await bob.deviceKey()), ("ed25519:\(bobIdentity.master)", bobIdentity.master)])
                try await app.settleTheirMac(on: sheet)
                await app.press(.confirmSas, on: sheet)
                try await app.settle(sheet: "the verification finished") { if case .finished = $0 { true } else { false } }

                // The secrets, read back from where each lives.
                var needles = SecretNeedles()
                needles.text("the password", alice.password)
                let proxied = try await app.listener.log()
                for token in Set(proxied.compactMap(\.accessToken)) {
                    needles.text("an access token the app sent", token)
                }
                for response in try await app.listener.recordedResponses() {
                    for name in ["access_token", "refresh_token"] {
                        if let token = Self.member(name, of: response.body) {
                            needles.text("the \(name) the server gave", token)
                        }
                    }
                }
                guard case .completed(.recoveryKeyCreated(let shown?)) = made else {
                    Issue.record("setting up recovery ended \(made)")
                    return
                }
                let recoveryKey = shown.revealForRecovery()
                needles.text("the recovery key", recoveryKey)
                needles.text("the recovery key without spaces", recoveryKey.replacing(" ", with: ""))
                if let bytes = RecoveryKeyBytes.base64(of: recoveryKey).flatMap(Self.unpadded) {
                    needles.bytes("the recovery key's bytes", bytes)
                }
                needles.text("the recovery passphrase", recoveryPassphrase)
                needles.text("the export passphrase", exportPassphrase)
                let roomKeys = try Self.roomKeys(in: exportFile, passphrase: exportPassphrase)
                for key in roomKeys {
                    needles.text("room key \(key.session.prefix(8)) as exported", key.exported)
                    needles.bytes("room key \(key.session.prefix(8))'s ratchet", key.ratchet)
                }
                let held = try await app.heldPrivateKeys()
                for (label, bytes) in held {
                    needles.bytes(label, bytes)
                }
                let keychain = app.mac.keychain
                let items = keychain.items.compactMap { keychain.value(of: $0) }
                for (index, value) in items.enumerated() {
                    needles.bytes("Keychain item \(index + 1)", value)
                }
                let identifiers = [
                    alice.userID.rawValue, bob.user.rawValue, room.rawValue, answer.rawValue, mac.rawValue, bob.device.rawValue,
                ]
                let records = tap.records
                let leaks = records.flatMap { record in needles.found(in: record.text).map { "\($0) at \(record.level): \(record.publicText.prefix(160))" } }
                // A logged request path or URL holds an identifier percent-encoded, so each line is also read decoded.
                let publicIdentifiers = records.flatMap { record in
                    let shown = [record.publicText, record.publicText.removingPercentEncoding ?? record.publicText]
                    return identifiers.filter { identifier in shown.contains { $0.contains(identifier) } }
                        .map { "\($0) in clear: \(record.publicText.prefix(160))" }
                }
                let heardIdentifiers = identifiers.filter { identifier in records.contains { $0.text.contains(identifier) } }

                // Assert
                #expect(enabled.succeeded, "\(enabled)")
                #expect(backedUp >= 2)
                #expect(changed.succeeded, "\(changed)")
                #expect(exported.succeeded, "\(exported)")
                #expect(imported.succeeded, "\(imported)")
                guard case .finished(.verified) = sheet.state.step else {
                    Issue.record("the verification did not end verified: \(sheet.state.step)")
                    return
                }
                #expect(Set(proxied.compactMap(\.accessToken)).count >= 1)
                #expect(roomKeys.count >= 2, "the export holds \(roomKeys.count) room keys")
                #expect(held.map(\.label).sorted() == SecretNeedles.expectedHeld, "\(held.map(\.label))")
                #expect(!items.isEmpty)
                #expect(leaks.isEmpty, "\(leaks.prefix(5))")
                #expect(publicIdentifiers.isEmpty, "\(publicIdentifiers.prefix(5))")
                #expect(!heardIdentifiers.isEmpty, "the tap heard none of the run's identifiers, so it heard nothing of the run")
                #expect(records.contains { $0.level == .debug })
            }
        }
    }

    /// Settles the app and reads the server's backup until it holds `count` room keys, up to twenty rounds; the count
    /// it reached.
    private static func backedUp(atLeast count: Int64, by app: CapabilityApp, of account: TestAccount, on server: CapabilityServer)
        async throws -> Int64
    {
        var reached: Int64 = 0
        for _ in 0..<20 {
            try await app.settle("the backup upload") { true }
            reached = try await server.backupVersion(as: account)?.count ?? 0
            if reached >= count {
                break
            }
        }
        return reached
    }

    /// The string member `name` of the JSON object `body`, if any.
    private static func member(_ name: String, of body: String) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any] else {
            return nil
        }
        return object[name] as? String
    }

    /// The bytes of unpadded Base64 `text`.
    private static func unpadded(_ text: String) -> [UInt8]? {
        let padded = text + String(repeating: "=", count: (4 - text.count % 4) % 4)
        return Data(base64Encoded: padded).map(Array.init)
    }

    /// The room keys of a key export, opened with FabricCrypto's reader: each session's ID, its exported key as the
    /// file writes it and the 128-byte ratchet inside it (version byte and 32-bit index first).
    private static func roomKeys(in file: URL, passphrase: String) throws -> [ExportedRoomKey] {
        let bytes = Array(try Data(contentsOf: file))
        var verifier = KeyExportVerifier(passphrase: Passphrase(passphrase))
        try verifier.consume(bytes)
        var decryptor = KeyExportDecryptor(verified: try verifier.finish())
        let elements = try decryptor.decrypt(bytes) + (try decryptor.finish())
        return try elements.compactMap { element -> ExportedRoomKey? in
            guard case .session(let secret) = element else {
                return nil
            }
            let json = secret.withSecretBytes { Data($0) }
            guard let object = try JSONSerialization.jsonObject(with: json) as? [String: Any], let key = object["session_key"] as? String,
                let session = object["session_id"] as? String, let raw = unpadded(key), raw.count >= 133
            else {
                return nil
            }
            return ExportedRoomKey(session: session, exported: key, ratchet: Array(raw[5..<133]))
        }
    }
}

/// One room key of an export.
private struct ExportedRoomKey {
    /// The session ID.
    let session: String
    /// The exported key, unpadded Base64.
    let exported: String
    /// The ratchet's 128 bytes.
    let ratchet: [UInt8]
}

/// The forms of each secret a log line could carry it in, and the search.
struct SecretNeedles {
    /// The labels `heldPrivateKeys` must return.
    static let expectedHeld = [
        "the backup private key", "the device's Curve25519 private key", "the device's Ed25519 private key", "the master private key",
        "the self-signing private key", "the user-signing private key",
    ]

    /// What each needle is, and its text.
    private(set) var needles: [(what: String, text: String)] = []

    /// `secret` as text: as it is, and its UTF-8 as Base64 and hex.
    mutating func text(_ what: String, _ secret: String) {
        add(what, secret)
        encodings(what, Array(secret.utf8))
    }

    /// `secret` as bytes: Base64 and hex forms, and the bytes printed as a Swift array prints them.
    mutating func bytes(_ what: String, _ secret: [UInt8]) {
        encodings(what, secret)
        add(what, secret.prefix(8).map(String.init).joined(separator: ", "))
    }

    /// The labels of the needles found in `line`.
    func found(in line: String) -> [String] {
        let lower = line.lowercased()
        return needles.filter { line.contains($0.text) || lower.contains($0.text.lowercased()) && $0.text.allSatisfy(\.isHexDigit) }
            .map(\.what)
    }

    /// Base64 (standard and URL-safe) at each of the three alignments a run of bytes can sit at inside a longer
    /// encoding, the characters an alignment can change cut off both ends; hex in lower case (found in either).
    private mutating func encodings(_ what: String, _ bytes: [UInt8]) {
        for shift in 0..<3 {
            let encoded = Data(Array(repeating: 0, count: shift) + bytes).base64EncodedString()
            let inner = String(encoded.dropFirst(4).dropLast(4))
            add(what, inner)
            add(what, inner.replacing("+", with: "-").replacing("/", with: "_"))
        }
        add(what, bytes.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined())
    }

    /// Adds `text` unless it is too short to mean anything (under 12 characters).
    private mutating func add(_ what: String, _ text: String) {
        guard text.count >= 12, !needles.contains(where: { $0.text == text }) else {
            return
        }
        needles.append((what, text))
    }
}

extension CapabilityApp {
    /// The private keys the signed-in account's store holds, by name: the Olm account's two and each usage's stored
    /// key, read through the runtime's own readers and the store's codec.
    func heldPrivateKeys() async throws -> [(label: String, bytes: [UInt8])] {
        let key = try session.surface.account.key
        guard let coordinator = composition.process?.runtime.coordinator, let runtime = await coordinator.runtime(of: key) else {
            throw HarnessFailure.malformed(what: "the account's runtime", reason: "not running")
        }
        let names: [PrivateKeyUsage: String] = [
            .master: "the master private key", .selfSigning: "the self-signing private key", .userSigning: "the user-signing private key",
            .backupDecryption: "the backup private key",
        ]
        let read = try await runtime.readers.read { snapshot throws(StoreFailure) -> [HeldKey] in
            var held: [HeldKey] = []
            if case .found(let account) = try OlmAccountStore.account(in: snapshot) {
                held.append(HeldKey(label: "the device's Curve25519 private key", bytes: account.secrets.identityKey.secret.withSecretBytes { $0 }))
                held.append(HeldKey(label: "the device's Ed25519 private key", bytes: account.secrets.signingKey.seed.withSecretBytes { $0 }))
            }
            for usage in PrivateKeyUsage.allCases {
                if case .found(let stored) = try PrivateKeyStore.key(usage, in: snapshot), let name = names[usage] {
                    held.append(HeldKey(label: name, bytes: stored.material.secret.withSecretBytes { $0 }))
                }
            }
            return held
        }
        return read.value.map { ($0.label, $0.bytes) }
    }
}

/// One private key read from the store.
private struct HeldKey: Sendable {
    /// What it is.
    let label: String
    /// Its bytes.
    let bytes: [UInt8]
}
#endif
