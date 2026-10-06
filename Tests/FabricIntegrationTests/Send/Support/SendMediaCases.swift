import FabricAPI
import FabricCore
import FabricCrypto
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import CryptoKit
import Foundation

/// Files staged as ES's preparer stages them (ES 1.5.7): the user's file streamed through `AttachmentCipher` into
/// the account's `staging/` under a random name, so the test's own plaintext lives only in its scratch folder,
/// outside the account directory.
enum MediaCases {
    /// Bytes of `size` that start with `marker` repeated and continue with random bytes.
    static func file(size: Int, marker: String) -> Data {
        var data = Data()
        let pattern = Data(marker.utf8)
        while data.count < size / 2 {
            data.append(pattern)
        }
        var generator = SystemRandomNumberGenerator()
        data.append(contentsOf: (0..<(size - data.count)).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
        return data
    }

    /// Stages `plaintext` as ciphertext under `staging`; the plaintext is written to `scratch` first, as the user's
    /// chosen file.
    static func stage(_ plaintext: Data, mimeType: String, into staging: URL, scratch: URL) throws -> StagedUpload {
        let source = scratch.appending(path: UUID().uuidString, directoryHint: .notDirectory)
        try plaintext.write(to: source)
        var sink = MemoryAttachmentSink()
        let encryption = try AttachmentCipher.encrypt(source: try FileByteSource(url: source), into: &sink)
        let name = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        try Data(sink.bytes).write(to: staging.appending(path: name, directoryHint: .notDirectory))
        return try StagedUpload(name: name, size: Int64(plaintext.count), mimeType: mimeType, encryption: encryption)
    }

    /// A media message into `room` of `msgtype` for the staged `file`, with the content the preparer builds.
    static func send(_ file: StagedUpload, msgtype: String, name: String, in room: RoomId) throws -> SendRoomEventCommand {
        SendRoomEventCommand(
            room: room, transaction: .generate(), eventType: try EventType("m.room.message"),
            content: JSONObject(members: [
                JSONObject.Member(key: "msgtype", value: .string(msgtype)), JSONObject.Member(key: "body", value: .string(name)),
                JSONObject.Member(key: "info", value: ["mimetype": .string(file.mimeType), "size": .number(JSONNumber(file.size))]),
            ]),
            kind: .media, attachment: .media(MediaFiles(file: file, thumbnail: nil)))
    }

    /// The SHA-256 of `data` in lowercase hex.
    static func digest(_ data: Data) -> String {
        let digits = Array("0123456789abcdef")
        return String(SHA256.hash(data: [UInt8](data)).flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0x0F)]] })
    }

    /// Whether any file under `folder` contains `marker`.
    static func contains(_ marker: String, under folder: URL) -> Bool {
        let needle = Data(marker.utf8)
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return false
        }
        for case let url as URL in walker {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true, let data = try? Data(contentsOf: url) else {
                continue
            }
            if data.range(of: needle) != nil {
                return true
            }
        }
        return false
    }
}

/// nio with the send pipeline's media commands (`Tests/Peers/send`).
extension EngineFixture {
    /// Registers another user and starts a nio peer for them that can fetch and decrypt media.
    func mediaPeer(_ prefix: String) async throws -> NioPeer {
        let peers = HarnessEnvironment.current.peersDirectory
        return try await NioPeer.start(
            account: try await net.instance.registerUser(prefix: prefix), homeserver: net.instance.baseURL,
            extensions: [peers.appending(path: "send", directoryHint: .isDirectory)])
    }
}

/// Media as nio reads it.
extension NioPeer {
    /// The decrypted contents of the latest events of `room` as nio pages them back.
    func contents(in room: RoomId) async throws -> [JSONValue] {
        let page = try await peer.send("room_messages", ["room": .string(room.rawValue), "limit": 100])
        return try page.member("events").elements().compactMap { event in
            guard let source = event["source"], let content = source["content"] else {
                return nil
            }
            return try content.value()
        }
    }

    /// The SHA-256 hex of the file at `url`, decrypted with `file` when one is given, as nio computes it.
    func fetch(_ url: String, file: JSONValue?) async throws -> String {
        var arguments: JSONObject = JSONObject(members: [JSONObject.Member(key: "url", value: .string(url))])
        if let file {
            arguments["file"] = file
        }
        let result = try await peer.send("ext_send_fetch", .object(arguments), timeout: .seconds(120))
        return try result.decode(String.self, at: "sha256")
    }
}
