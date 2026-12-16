import CryptoKit
import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricNet
import FabricProtocol
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import ImageIO
import Testing

/// Agent access's attachment paths against tuwunel and matrix-nio (AA 7.6, 7.7; CR-W12-53 (4), CR-W12-60): what an agent
/// reads is decrypted in memory only, and what it sends has lost its location before it leaves the staging folder.
@Suite(.serialized, .scratchDirectory) struct AgentAttachmentInteropTests {
    /// AA 7.6: `AttachmentReads` over the production request coordinator downloads what nio uploaded and returns exactly
    /// nio's plaintext (equal SHA-256) for an encrypted and a plain upload; a ciphertext byte nio flipped after hashing is
    /// refused as tampered; an encrypted file one byte over 4 MiB is refused as too large with its size; and no file
    /// appears in the test's folder while Fabric reads (nothing is decrypted to disk).
    @Test func attachmentReadsDecryptInMemoryOnly() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "agent-attachment-reads")) { instance in
            // Arrange
            let alice = try await instance.registerUser(prefix: "alice")
            let bob = try await instance.registerUser(prefix: "bob")
            let scratch = try TestScratch.newFolder(named: "reads")
            let nio = try await NioPeer.start(
                account: bob, homeserver: instance.baseURL,
                extensions: [HarnessEnvironment.current.peersDirectory.appending(path: "media", directoryHint: .isDirectory)])
            var generator = SplitMix64(seed: 0xA7_7A06)
            let plaintext = Data(RandomBytes.bytes(count: 300_007, using: &generator))
            let large = Data(RandomBytes.bytes(count: AttachmentReads.limit + 1, using: &generator))
            let encrypted = try EncryptedFile(json: try await Self.upload(plaintext, by: nio, in: scratch, encrypt: true, flip: nil).member("file"))
            let tampered = try EncryptedFile(json: try await Self.upload(plaintext, by: nio, in: scratch, encrypt: true, flip: 40).member("file"))
            let plain = try await Self.upload(plaintext, by: nio, in: scratch, encrypt: false, flip: nil).decode(MxcUri.self, at: "content_uri")
            let oversized = try EncryptedFile(json: try await Self.upload(large, by: nio, in: scratch, encrypt: true, flip: nil).member("file"))
            await nio.stop()
            let before = Self.files(under: scratch)

            // Act
            let readings = try await InteropCoordinator.with(instance: instance, account: alice) { sender, key in
                let reads = AttachmentReads(sender: sender, scope: .account(key)) { .authenticated }
                return AttachmentReadings(
                    encrypted: await Self.outcome(reads, .encrypted(encrypted)), plain: await Self.outcome(reads, .plain(plain)),
                    tampered: await Self.outcome(reads, .encrypted(tampered)), oversized: await Self.outcome(reads, .encrypted(oversized)))
            }
            let after = Self.files(under: scratch)

            // Assert
            #expect(readings.encrypted == .read(Self.digest(plaintext)))
            #expect(readings.plain == .read(Self.digest(plaintext)))
            #expect(readings.tampered == .tampered)
            #expect(readings.oversized == .tooLarge(Int64(AttachmentReads.limit + 1)))
            #expect(after == before)
        }
    }

    /// AA 7.7: a JPEG with GPS metadata, staged as ciphertext straight from memory as the agent's transfer stages it,
    /// prepared under the agent's budget, uploaded and sent as an `m.image` with `AttachmentContent`, reaches nio without
    /// a GPS dictionary (nio downloads and decrypts it with its own attachment code); the picture is the original's size,
    /// and the only files that ever existed are the staged ciphertext of the preparation.
    @Test func attachmentPreparerRemovesLocationFromCiphertext() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "agent-attachment-gps")) { instance in
            // Arrange
            let alice = try await instance.registerUser(prefix: "alice")
            let bob = try await instance.registerUser(prefix: "bob")
            let nio = try await NioPeer.start(
                account: bob, homeserver: instance.baseURL,
                extensions: [HarnessEnvironment.current.peersDirectory.appending(path: "send", directoryHint: .isDirectory)])
            let room = try await nio.createRoom(name: "Photos", invite: [alice.userID])
            let roomPath = "/_matrix/client/v3/rooms/\(Self.segment(room.rawValue))"
            _ = try await instance.request(RawAdminRequest(method: .post, path: "\(roomPath)/join", body: [:]), as: alice)
                .requiring(status: 200..<300, path: "join")
            let scratch = try TestScratch.newFolder(named: "gps")
            let account = scratch.appending(path: "accounts/k", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: account, withIntermediateDirectories: true)
            let staging = AccountFolder(["staging"], in: account)
            let photo = try #require(GeotaggedPhoto.jpeg(width: 1_200, height: 900, latitude: 51.5, longitude: 0.12))
            let original = try StagingWriter.stage(MemoryByteSource(data: photo), in: staging, census: .standalone())
            let preparer = AttachmentPreparer(staging: staging, mediaConfig: .unknown(.notYetLoaded))

            // Act
            guard case .prepared(let prepared) = try await preparer.prepare(.staged(original), name: "IMG_2041.JPG", budget: .agent) else {
                Issue.record("the core read no image")
                return
            }
            let ciphertext = try Data(contentsOf: prepared.content.url(in: staging.url))
            let uploaded = try await instance.request(
                RawAdminRequest(
                    method: .post, path: "/_matrix/media/v3/upload", upload: RawAdminRequest.Upload(data: ciphertext, contentType: "application/octet-stream")),
                as: alice
            ).requiring(status: 200..<300, path: "upload").document().root.decode(MxcUri.self, at: "content_uri")
            var content = AttachmentContent.content(of: prepared, caption: .none)
            content["file"] = EncryptedFileCoding.file(for: prepared.content.encryption, at: uploaded).jsonValue()
            _ = try await instance.request(
                RawAdminRequest(method: .put, path: "\(roomPath)/send/m.room.message/gps-1", body: .object(content)), as: alice
            ).requiring(status: 200..<300, path: "send")
            try await nio.syncOnce()
            let messages = try await nio.peer.send("room_messages", ["room": .string(room.rawValue), "limit": 10])
            let received = try messages.member("events").elements().first { (try? $0.member("type").string()) == "m.room.message" }
            let file = try #require(received).member("source").member("content").member("file")
            let fetched = try await nio.peer.send(
                "ext_send_fetch", ["url": .string(try file.member("url").string()), "file": try file.value(), "include_bytes": true])
            let delivered = try #require(Data(base64Encoded: try fetched.member("base64").string()))
            await nio.stop()
            let files = Self.files(under: scratch)

            // Assert
            #expect(GeotaggedPhoto.hasLocation(photo))
            #expect(!GeotaggedPhoto.hasLocation(delivered))
            #expect(GeotaggedPhoto.pixelSize(of: delivered) == GeotaggedPhoto.pixelSize(of: photo))
            #expect(try fetched.member("sha256").string() == Self.digest(delivered))
            #expect(files.allSatisfy { $0.hasPrefix("accounts/k/staging/") && $0.count == "accounts/k/staging/".count + 32 })
            #expect(!files.contains("accounts/k/staging/\(original.file.url.lastPathComponent)"))
        }
    }

    /// Has nio upload `data` (encrypted with nio's own code when `encrypt` is true, one ciphertext byte flipped after
    /// hashing when `flip` names an offset), from a file of nio's in `folder`; answers nio's `content_uri` and, when
    /// encrypted, its `file`.
    private static func upload(_ data: Data, by nio: NioPeer, in folder: URL, encrypt: Bool, flip: Int?) async throws -> JSONView {
        let input = folder.appending(path: "nio-\(UUID().uuidString)", directoryHint: .notDirectory)
        try data.write(to: input)
        var arguments = JSONObject(members: [
            JSONObject.Member(key: "path", value: .string(input.path(percentEncoded: false))),
            JSONObject.Member(key: "encrypt", value: .bool(encrypt)),
        ])
        if let flip {
            arguments["flip_byte"] = .number(JSONNumber(Int64(flip)))
        }
        return try await nio.peer.send("ext_media_upload", .object(arguments))
    }

    /// What one read of `source` gave.
    private static func outcome(_ reads: AttachmentReads, _ source: MediaSource) async -> ReadOutcome {
        do {
            return .read(digest(Data(try await reads.read(source, trace: .random()).bytes)))
        } catch {
            switch error {
            case .tampered: return .tampered
            case .tooLarge(let bytes): return .tooLarge(bytes)
            case .network, .unsupported, .unreadable: return .failed("\(error)")
            }
        }
    }

    /// The lower-case hexadecimal SHA-256 of `data`.
    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { byte in byte < 16 ? "0" + String(byte, radix: 16) : String(byte, radix: 16) }.joined()
    }

    /// Every regular file under `folder`, as paths relative to it.
    private static func files(under folder: URL) -> Set<String> {
        let root = folder.resolvingSymlinksInPath().path(percentEncoded: false)
        let urls = (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])?.allObjects ?? []).compactMap {
            $0 as? URL
        }
        return Set(
            urls.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
                .map { String(String($0.resolvingSymlinksInPath().path(percentEncoded: false).dropFirst(root.count)).trimmingPrefix("/")) })
    }

    /// `text` as one percent-encoded path segment.
    private static func segment(_ text: String) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text
    }
}

/// How one attachment read ended, comparable in an expectation.
private enum ReadOutcome: Sendable, Equatable {
    /// The plaintext's SHA-256.
    case read(String)
    /// Refused as tampered.
    case tampered
    /// Refused as too large, with the size.
    case tooLarge(Int64)
    /// Another failure.
    case failed(String)
}

/// The four reads of the first test.
private struct AttachmentReadings: Sendable {
    /// nio's encrypted upload.
    let encrypted: ReadOutcome
    /// nio's plain upload.
    let plain: ReadOutcome
    /// The upload with a flipped byte.
    let tampered: ReadOutcome
    /// The upload over 4 MiB.
    let oversized: ReadOutcome
}
