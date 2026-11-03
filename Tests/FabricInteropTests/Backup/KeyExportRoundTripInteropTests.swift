import CryptoKit
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// Key export files between Fabric and matrix-nio's exporter and importer, and the messages each side decrypts with the
/// sessions it read (EI 1.31; EI 4.1 level L1). Interop proves the format, at a few hundred sessions of every shape;
/// `KeyTransferWorkTests` proves that the export and the import stream whatever the number of sessions.
@Suite(.serialized, .scratchDirectory)
struct KeyExportRoundTripInteropTests {
    /// The passphrase of every file.
    private static let passphrase = "export passphrase 42"

    /// Fabric's store holds 120 sessions in five rooms: this device's own, and Bob's and Carol's received directly or
    /// forwarded by another device, each kind with first known index 0, 1 and 2. `e2ee.exportKeys` writes them in pages
    /// of 32 (wrapped, padded Base64) with 100,000 PBKDF2 rounds, a count above 16 bits like the production 500,000
    /// (header bytes 00 01 86 A0 and 00 07 A1 20), so the keys nio derives depend on every byte of the field. nio imports
    /// exactly those sessions and decrypts with them exactly the 240 messages sent from each session's first known index
    /// on, refusing the 114 sent before it. nio's exporter writes them again, and Fabric's two-pass import, decoding each
    /// element as `e2ee.importKeys` does, reads back the same sessions, which decrypt the same messages. nio's own export
    /// of 240 sessions of three devices in five rooms, half of them forwarded through a chain of one or two devices (one
    /// unwrapped, unpadded line), is read by Fabric the same way: every element decodes to the session it names, and
    /// Fabric decrypts exactly the messages nio's copies decrypt. A wrong passphrase and an altered byte are refused
    /// before any session is read. nio's files use 1,000 rounds: nio derives its keys in pure Python, where the
    /// production 500,000 alone take seconds.
    @Test func keyExportsCrossBetweenFabricAndNioAndEachSideDecryptsTheSameMessages() async throws {
        // Arrange
        var generator = SeededGenerator(seed: 0xE4B_0002)
        let core = try await CoreDevice.create(sender: ToDeviceServer(), oneTimeKeys: 0)
        let fabric = try await FabricSessions.plant(120, rooms: 5, on: core, generator: &generator)
        let files = ExchangeFiles(folder: try TestScratch.newFolder(named: "ei"))
        try SentMessage.write(fabric.messages, to: files.fabricMessages)
        let exports = KeyTransfers<KeyExportRequest, KeyExportOutcome>()
        var jobs = DeferredJobRegistry()
        try jobs.register(ExportKeysJob(exports: exports, rounds: 100_000, limits: KeyExportLimits(sessionsPerChunk: 32)))
        let drain = JobDrain(
            writer: core.writer, readers: core.readers, jobs: jobs, role: .app, time: ManualTimeSource().timeSource, jitter: .none)
        let ticket = exports.submit(KeyExportRequest(destination: files.fabricExport, passphrase: Passphrase(Self.passphrase)))

        // Act
        _ = try await drain.drainAvailable()
        let nio = try await EIPeer.with(.nio) { nio in
            NioObservation(
                imported: try NioRead(
                    try await nio.send(
                        "import_keys",
                        [
                            "path": .string(files.fabricExport.path(percentEncoded: false)), "passphrase": .string(Self.passphrase),
                            "messages_path": .string(files.fabricMessages.path(percentEncoded: false)),
                            "export_path": .string(files.nioRoundTrip.path(percentEncoded: false)), "rounds": 1_000,
                        ])),
                exported: try NioRead(
                    try await nio.send(
                        "export_keys",
                        [
                            "path": .string(files.nioExport.path(percentEncoded: false)), "passphrase": .string(Self.passphrase),
                            "count": 240, "rooms": 5, "senders": 3, "forwarded": 2, "rounds": 1_000,
                            "messages_path": .string(files.nioMessages.path(percentEncoded: false)),
                        ])))
        }
        let roundTrip = try FabricRead(files.nioRoundTrip, passphrase: Passphrase(Self.passphrase), messages: fabric.messages)
        let fromNio = try FabricRead(files.nioExport, passphrase: Passphrase(Self.passphrase), messages: try SentMessage.read(files.nioMessages))
        let wrongPassphrase = Self.verificationFailure(files.nioExport, passphrase: Passphrase("export passphrase 43"))
        let alteredFailure = Self.verificationFailure(
            try Self.alteredCopy(of: files.nioExport, into: files.altered), passphrase: Passphrase(Self.passphrase))
        let fabricText = try String(contentsOf: files.fabricExport, encoding: .utf8)

        // Assert
        #expect(Self.outcome(exports.status(of: ticket)) == .exported(sessions: 120, skipped: 0))
        #expect(fabric.expected.decrypted == 240 && fabric.expected.undecryptable == 114)
        #expect(nio.imported.sessions == SessionsRead(count: 120, digest: fabric.digest))
        #expect(nio.imported.decryptions == fabric.expected)
        #expect(roundTrip.sessions == SessionsRead(count: 120, digest: fabric.digest))
        #expect(roundTrip.refused == 0)
        #expect(roundTrip.decryptions == fabric.expected)
        #expect(nio.exported.sessions.count == 240)
        #expect(nio.exported.decryptions.decrypted == 480 && nio.exported.decryptions.undecryptable == 180)
        #expect(fromNio.sessions == nio.exported.sessions)
        #expect(fromNio.refused == 0)
        #expect(fromNio.decryptions == nio.exported.decryptions)
        #expect(wrongPassphrase == .badMac)
        #expect(alteredFailure == .badMac)
        #expect(fabricText.hasPrefix("-----BEGIN MEGOLM SESSION DATA-----\n"))
        #expect(fabricText.hasSuffix("\n-----END MEGOLM SESSION DATA-----\n"))
        #expect(fabricText.split(separator: "\n").dropFirst().dropLast(2).allSatisfy { $0.count == 76 })
    }

    /// The outcome of a finished export; nil while it waits.
    private static func outcome(_ status: KeyTransferStatus<KeyExportOutcome>) -> KeyExportOutcome? {
        guard case .finished(let outcome) = status else {
            return nil
        }
        return outcome
    }

    /// The error the first pass over `url` ends with, or nil when it verifies.
    private static func verificationFailure(_ url: URL, passphrase: Passphrase) -> KeyExportError? {
        do {
            var verifier = KeyExportVerifier(passphrase: passphrase)
            for piece in try FabricRead.pieces(of: url) {
                try verifier.consume(piece)
            }
            _ = try verifier.finish()
            return nil
        } catch let error as KeyExportError {
            return error
        } catch {
            return nil
        }
    }

    /// A copy of `url` at `target` with the Base64 character in the middle of the file replaced by another.
    private static func alteredCopy(of url: URL, into target: URL) throws -> URL {
        var bytes = Array(try Data(contentsOf: url))
        let middle = bytes.count / 2
        bytes[middle] = bytes[middle] == UInt8(ascii: "A") ? UInt8(ascii: "B") : UInt8(ascii: "A")
        try Data(bytes).write(to: target)
        return target
    }
}

/// The files the two sides exchange.
private struct ExchangeFiles {
    /// Fabric's export.
    let fabricExport: URL
    /// The messages Fabric's sessions encrypted.
    let fabricMessages: URL
    /// nio's export of the sessions it imported from Fabric's file.
    let nioRoundTrip: URL
    /// nio's export of its own sessions.
    let nioExport: URL
    /// The messages nio's sessions encrypted.
    let nioMessages: URL
    /// nio's export with one character altered.
    let altered: URL

    /// The files in `folder`.
    init(folder: URL) {
        fabricExport = folder.appending(path: "fabric-export.txt", directoryHint: .notDirectory)
        fabricMessages = folder.appending(path: "fabric-messages.json", directoryHint: .notDirectory)
        nioRoundTrip = folder.appending(path: "nio-round-trip.txt", directoryHint: .notDirectory)
        nioExport = folder.appending(path: "nio-export.txt", directoryHint: .notDirectory)
        nioMessages = folder.appending(path: "nio-messages.json", directoryHint: .notDirectory)
        altered = folder.appending(path: "altered.txt", directoryHint: .notDirectory)
    }
}

/// One device that created sessions: its identity key and the signing key it claims.
private struct SenderKeys: Sendable {
    /// The Curve25519 identity key.
    let curve: Curve25519PublicKey
    /// The Ed25519 signing key.
    let ed: Ed25519PublicKey

    /// New keys drawn from `generator`.
    static func generate(using generator: inout SeededGenerator) throws -> SenderKeys {
        SenderKeys(
            curve: try Curve25519PrivateKey.generate(using: &generator).publicKey, ed: try Ed25519PrivateKey.generate(using: &generator).publicKey)
    }
}

/// One Megolm message as an `m.room.encrypted` event names its session.
private struct SentMessage: Sendable {
    /// `room_id`.
    let room: String
    /// `sender_key`.
    let senderKey: String
    /// `session_id`.
    let session: String
    /// The ciphertext.
    let message: MegolmMessage

    /// Writes `messages` as the nio peer's messages file.
    static func write(_ messages: [SentMessage], to url: URL) throws {
        let json = JSONValue.array(
            messages.map { message in
                [
                    "room_id": .string(message.room), "sender_key": .string(message.senderKey), "session_id": .string(message.session),
                    "ciphertext": .string(message.message.base64),
                ]
            })
        try Data(json.encoded()).write(to: url)
    }

    /// The messages of the nio peer's messages file at `url`.
    static func read(_ url: URL) throws -> [SentMessage] {
        try JSONDocument.parse(Data(contentsOf: url)).root.elements().map { element in
            SentMessage(
                room: try element.member("room_id").string(), senderKey: try element.member("sender_key").string(),
                session: try element.member("session_id").string(), message: try MegolmMessage(base64: try element.member("ciphertext").string()))
        }
    }
}

/// Where a session is filed: as a client looks it up for a room event.
private struct SessionAddress: Hashable {
    /// The room.
    let room: String
    /// The creating device's identity key.
    let senderKey: String
    /// The session ID.
    let session: String
}

/// What one side decrypted of a list of messages, in the nio peer's terms.
private struct Decryptions: Sendable, Equatable {
    /// Messages decrypted.
    let decrypted: Int
    /// The nio peer's digest of their `session_id|index|plaintext` lines.
    let digest: String
    /// Messages refused, those before the session's first known index among them.
    let undecryptable: Int
    /// Messages naming no session.
    let unknown: Int

    /// The decryptions of `messages` by `sessions`.
    init(_ messages: [SentMessage], sessions: [SessionAddress: MegolmInboundState]) {
        var lines: [String] = []
        var undecryptable = 0
        var unknown = 0
        let cache = MegolmRatchetCache()
        for sent in messages {
            guard let state = sessions[SessionAddress(room: sent.room, senderKey: sent.senderKey, session: sent.session)] else {
                unknown += 1
                continue
            }
            guard let decryption = try? Megolm.decryptNow(state, sent.message, cache: cache) else {
                undecryptable += 1
                continue
            }
            lines.append("\(sent.session)|\(decryption.index.value)|\(String(decoding: decryption.plaintext.revealed, as: UTF8.self))")
        }
        self.init(decrypted: lines.count, digest: SessionLines.digest(lines), undecryptable: undecryptable, unknown: unknown)
    }

    /// The nio peer's report.
    init(_ report: JSONView) throws {
        self.init(
            decrypted: Int(try report.member("decrypted").int64()), digest: try report.member("decrypted_digest").string(),
            undecryptable: Int(try report.member("undecryptable").int64()), unknown: Int(try report.member("unknown").int64()))
    }

    /// The counts and digest.
    init(decrypted: Int, digest: String, undecryptable: Int, unknown: Int) {
        self.decrypted = decrypted
        self.digest = digest
        self.undecryptable = undecryptable
        self.unknown = unknown
    }
}

/// The sessions one side read, as the nio peer compares them.
private struct SessionsRead: Sendable, Equatable {
    /// Sessions read.
    let count: Int
    /// The digest of their lines.
    let digest: String
}

/// The comparable lines of the nio peer: `room|session_id|key at the first index|sender_key|claimed ed25519`.
private enum SessionLines {
    /// The line of one session.
    static func line(room: String, state: MegolmInboundState, senderKey: String, claimed: String) throws -> String {
        let key = try Megolm.export(state, at: state.firstKnownIndex).base64.revealed
        return [room, state.sessionId.value, String(decoding: key, as: UTF8.self), senderKey, claimed].joined(separator: "|")
    }

    /// The nio peer's digest: SHA-256 over the sorted lines joined by line breaks, in hexadecimal.
    static func digest(_ lines: [String]) -> String {
        SHA256.hash(data: Data(lines.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }.joined(separator: "\n").utf8))
            .map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
    }
}

/// Sessions planted in Fabric's store through the inbound merge, with the messages each encrypted.
private struct FabricSessions: Sendable {
    /// The digest of their lines.
    let digest: String
    /// Every message the sessions encrypted.
    let messages: [SentMessage]
    /// What a copy of every session from its first known index decrypts of the messages: each message from that index
    /// on, and none before it.
    let expected: Decryptions

    /// Plants `count` sessions. Session `n` is in room `n % rooms` and was created by this device (`n % 3 == 0`, its own
    /// outbound session) or by Bob's or Carol's device, received directly (odd `n`) or forwarded by another device (even
    /// `n`), so how it was received repeats every six sessions; it encrypted `n / 6 % 3` messages before the copy the
    /// store holds (its first known index) and two after, so every kind starts at index 0, 1 and 2.
    static func plant(_ count: Int, rooms: Int, on core: CoreDevice, generator: inout SeededGenerator) async throws -> FabricSessions {
        let own = try await core.keys()
        let bob = try SenderKeys.generate(using: &generator)
        let carol = try SenderKeys.generate(using: &generator)
        let forwarder = try SenderKeys.generate(using: &generator)
        let senders = [SenderKeys(curve: own.curve25519, ed: own.ed25519), bob, carol]
        let users = [core.own.user, try UserId("@bob:fabric.test"), try UserId("@carol:fabric.test")]
        var planted: [PlantedSession] = []
        for index in 0..<count {
            let sender = index % 3
            let provenance: SessionProvenance =
                switch (sender, index % 2) {
                case (0, _): .ownOutbound
                case (_, 0): .forwarded(by: .pendingDevice(curve25519: forwarder.curve, claimedEd25519: forwarder.ed))
                default: .direct(.pendingDevice(curve25519: senders[sender].curve, claimedEd25519: senders[sender].ed))
                }
            planted.append(
                try PlantedSession.create(
                    index: index, firstKnownIndex: index / 6 % 3, room: try RoomId("!room\(index % rooms):fabric.test"),
                    sender: senders[sender], user: users[sender], provenance: provenance, generator: &generator))
        }
        let decryption = core.ingest.decryption
        try await core.write { [planted] txn throws(StoreFailure) in
            var copies: [InboundCopy] = []
            for session in planted {
                copies.append(
                    InboundCopy(
                        state: session.state, room: try txn.intern(session.room),
                        sender: InboundSender(curve: session.sender.curve, user: try txn.intern(session.user), claimedEd25519: session.sender.ed),
                        provenance: session.provenance, sharedHistory: .notShared))
            }
            _ = try decryption.deliver(copies, in: &txn)
        }
        let decryptable = planted.flatMap(\.decryptable)
        return FabricSessions(
            digest: SessionLines.digest(
                try planted.map { session in
                    try SessionLines.line(
                        room: session.room.rawValue, state: session.state, senderKey: session.sender.curve.base64,
                        claimed: session.sender.ed.base64)
                }),
            messages: planted.flatMap(\.messages),
            expected: Decryptions(
                decrypted: decryptable.count, digest: SessionLines.digest(decryptable),
                undecryptable: planted.map { $0.messages.count - $0.decryptable.count }.reduce(0, +), unknown: 0))
    }
}

/// One planted session.
private struct PlantedSession: Sendable {
    /// Its room.
    let room: RoomId
    /// The creating device.
    let sender: SenderKeys
    /// The device's owner.
    let user: UserId
    /// How the store received it.
    let provenance: SessionProvenance
    /// The copy the store holds.
    let state: MegolmInboundState
    /// The messages it encrypted, from index 0.
    let messages: [SentMessage]
    /// The `session_id|index|plaintext` lines of the messages from the held copy's index on.
    let decryptable: [String]

    /// A new session of session number `index` that encrypts `firstKnownIndex` messages, gives the store its copy at the
    /// next index, and encrypts two more.
    static func create(
        index: Int, firstKnownIndex first: Int, room: RoomId, sender: SenderKeys, user: UserId, provenance: SessionProvenance,
        generator: inout SeededGenerator
    ) throws -> PlantedSession {
        var outbound = try Megolm.newOutbound(using: &generator)
        let session = outbound.sessionId.value
        var held: MegolmInboundState?
        var messages: [SentMessage] = []
        var decryptable: [String] = []
        for number in 0..<(first + 2) {
            if number == first {
                held = Megolm.inbound(fromOutbound: outbound)
            }
            let plaintext = "fabric session \(index) message \(number)"
            let encryption = try Megolm.encrypt(outbound, Array(plaintext.utf8))
            outbound = encryption.successor
            messages.append(SentMessage(room: room.rawValue, senderKey: sender.curve.base64, session: session, message: encryption.message))
            if number >= first {
                decryptable.append("\(session)|\(number)|\(plaintext)")
            }
        }
        guard let held else {
            preconditionFailure("the loop takes the copy at its first known index")
        }
        return PlantedSession(
            room: room, sender: sender, user: user, provenance: provenance, state: held, messages: messages, decryptable: decryptable)
    }
}

/// What nio reported for one command.
private struct NioRead: Sendable {
    /// The sessions it imported or exported.
    let sessions: SessionsRead
    /// What its copies decrypted of the messages.
    let decryptions: Decryptions

    /// The peer's result; a file nio refused to import throws its reason.
    init(_ result: JSONView) throws {
        if let accepted = try? result.accepted(), !accepted {
            throw NioRefusal(reason: (try? result.member("error").string()) ?? "")
        }
        sessions = SessionsRead(count: Int(try result.member("count").int64()), digest: try result.member("digest").string())
        decryptions = try Decryptions(result)
    }
}

/// nio refused to import a file, for this reason.
private struct NioRefusal: Error {
    /// nio's error.
    let reason: String
}

/// What nio reported for Fabric's file and for its own export.
private struct NioObservation: Sendable {
    /// Its import of Fabric's export.
    let imported: NioRead
    /// Its own export.
    let exported: NioRead
}

/// Fabric's two-pass import of a file, each element decoded as `e2ee.importKeys` decodes it
/// (`SessionKeyCoding.exportCopy`), and what the decoded copies decrypt.
private struct FabricRead {
    /// The sessions decoded.
    let sessions: SessionsRead
    /// Elements that did not decode to the session they name.
    let refused: Int
    /// What the copies decrypt of the messages.
    let decryptions: Decryptions

    /// Reads `url` with `passphrase` in 64 KiB pieces through `KeyFileReader`: the first pass verifies the HMAC, the
    /// second decrypts and decodes every element; the copies then decrypt `messages`.
    init(_ url: URL, passphrase: Passphrase, messages: [SentMessage]) throws {
        let pieces = try Self.pieces(of: url)
        var verifier = KeyExportVerifier(passphrase: passphrase)
        try pieces.forEach { try verifier.consume($0) }
        var decryptor = KeyExportDecryptor(verified: try verifier.finish())
        let elements = try pieces.flatMap { try decryptor.decrypt($0) } + (try decryptor.finish())
        var copies: [RoomSessionKeyCopy] = []
        for element in elements {
            guard case .session(let bytes) = element, case .success(let copy) = SessionKeyCoding.exportCopy(bytes) else {
                continue
            }
            copies.append(copy)
        }
        sessions = SessionsRead(
            count: copies.count,
            digest: SessionLines.digest(
                try copies.map { decoded in
                    try SessionLines.line(
                        room: decoded.room.rawValue, state: decoded.copy.state, senderKey: decoded.copy.senderKey.base64,
                        claimed: decoded.copy.claimedEd25519?.base64 ?? "")
                }))
        refused = elements.count - copies.count
        decryptions = Decryptions(
            messages,
            sessions: Dictionary(
                copies.map { decoded in
                    (
                        SessionAddress(room: decoded.room.rawValue, senderKey: decoded.copy.senderKey.base64, session: decoded.copy.session.rawValue),
                        decoded.copy.state
                    )
                },
                uniquingKeysWith: { first, _ in first }))
    }

    /// The file at `url` in the 64 KiB pieces `KeyFileReader` reads.
    static func pieces(of url: URL) throws -> [[UInt8]] {
        let reader = try KeyFileReader(opening: url, pieceBytes: 65_536)
        defer { reader.close() }
        var pieces: [[UInt8]] = []
        while case let piece = try reader.next(), !piece.isEmpty {
            pieces.append(piece)
        }
        return pieces
    }
}
