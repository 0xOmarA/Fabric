package import FabricCore
package import FabricJSON
package import Foundation

/// What the other person does and sees in the capability tests of calls, media, files and storage cleanup (PLAN W15.2),
/// each straight at tuwunel through nio's own client: `m.call.*` events written as another implementation writes them
/// (version 1, a party ID of its own), media uploaded as nio uploads it (in the clear, or encrypted by nio's own
/// attachment code) and sent in an `m.room.message` (`Tests/Peers/media`), media nio downloads from what the composition
/// sent and, for an encrypted attachment, decrypts (`Tests/Peers/send`), and a removal. In an encrypted room nio
/// encrypts what it sends and decrypts what it receives, so `roomEvents(in:)` reads the plaintext event with
/// `decrypted` set.
///
/// ```swift
/// let bob = try await server.counterpart(prefix: "bob", extensions: CapabilityServer.mediaExtensions)
/// _ = try await bob.sendCallInvite(CapabilityCallInvite(call: "c1", party: "BOBPARTY", invitee: alice.userID, sdp: sdp), to: room)
/// let events = try await bob.roomEvents(in: room)
/// ```
extension CapabilityCounterpart {
    /// Sends `invite` as an `m.call.invite` of version 1 into `room`; its event.
    package func sendCallInvite(_ invite: CapabilityCallInvite, to room: RoomId) async throws(HarnessFailure) -> EventId {
        let content: JSONValue = [
            "call_id": .string(invite.call), "party_id": .string(invite.party), "version": "1",
            "lifetime": .number(JSONNumber(invite.lifetimeMilliseconds)), "invitee": .string(invite.invitee.rawValue),
            "offer": ["type": "offer", "sdp": .string(invite.sdp)],
        ]
        return try await sendEvent(type: "m.call.invite", content: content, to: room)
    }

    /// Answers the call `call` of `room` as party `party` with `sdp` (`m.call.answer`, version 1); its event.
    package func sendCallAnswer(call: String, party: String, sdp: String, to room: RoomId) async throws(HarnessFailure) -> EventId {
        let content: JSONValue = [
            "call_id": .string(call), "party_id": .string(party), "version": "1", "answer": ["type": "answer", "sdp": .string(sdp)],
        ]
        return try await sendEvent(type: "m.call.answer", content: content, to: room)
    }

    /// Hangs up the call `call` of `room` as party `party` (`m.call.hangup`, version 1, `user_hangup`); its event.
    package func sendCallHangup(call: String, party: String, to room: RoomId) async throws(HarnessFailure) -> EventId {
        let content: JSONValue = ["call_id": .string(call), "party_id": .string(party), "version": "1", "reason": "user_hangup"]
        return try await sendEvent(type: "m.call.hangup", content: content, to: room)
    }

    /// Uploads the file at `file` unencrypted as `contentType` (`ext_media_upload`; the counterpart needs
    /// `CapabilityServer.mediaExtensions`); its `mxc://` URI.
    package func uploadMedia(at file: URL, contentType: String) async throws(HarnessFailure) -> String {
        let result = try await nio.peer.send(
            "ext_media_upload", ["path": .string(file.path(percentEncoded: false)), "encrypt": false, "content_type": .string(contentType)])
        return try CapabilityServer.decoded("ext_media_upload result") { () throws(JSONDecodingError) in
            try result.decode(String.self, at: "content_uri")
        }
    }

    /// Encrypts the file at `file` with nio's attachment code and uploads the ciphertext (`ext_media_upload` with
    /// `encrypt`; the counterpart needs `CapabilityServer.mediaExtensions`); the `EncryptedFile` that opens it.
    package func uploadEncryptedMedia(at file: URL) async throws(HarnessFailure) -> CapabilityEncryptedFile {
        let result = try await nio.peer.send("ext_media_upload", ["path": .string(file.path(percentEncoded: false)), "encrypt": true])
        return try CapabilityServer.decoded("ext_media_upload result") { () throws(JSONDecodingError) in
            let file = try result.member("file")
            return CapabilityEncryptedFile(
                url: try file.decode(String.self, at: "url"), key: try file.member("key").decode(String.self, at: "k"),
                iv: try file.decode(String.self, at: "iv"), sha256: try file.member("hashes").decode(String.self, at: "sha256"))
        }
    }

    /// Sends `media` as an `m.room.message` of its `msgtype` into `room`, naming its `file` when it has one (an
    /// encrypted attachment) and its `url` otherwise; nio encrypts the event in an encrypted room. Its event.
    package func sendMedia(_ media: CapabilityMediaMessage, to room: RoomId) async throws(HarnessFailure) -> EventId {
        var info: JSONObject = ["mimetype": .string(media.mimeType), "size": .number(JSONNumber(media.size))]
        if let width = media.width, let height = media.height {
            info["w"] = .number(JSONNumber(width))
            info["h"] = .number(JSONNumber(height))
        }
        var content: JSONObject = [
            "msgtype": .string(media.messageType), "body": .string(media.name), "filename": .string(media.name), "info": .object(info),
        ]
        if let file = media.file {
            content["file"] = file.json
        } else {
            content["url"] = .string(media.url)
        }
        return try await sendEvent(type: "m.room.message", content: .object(content), to: room)
    }

    /// Downloads the media `url` through the authenticated media endpoint as nio does (`ext_send_fetch`; the
    /// counterpart needs `CapabilityServer.mediaExtensions`): the bytes nio received, as the server holds them.
    package func fetchMedia(_ url: String) async throws(HarnessFailure) -> Data {
        try await fetch(["url": .string(url), "include_bytes": true])
    }

    /// Downloads the encrypted attachment `file` names as nio does and decrypts it with nio's own attachment code,
    /// which checks its hash first (`ext_send_fetch` with `file`): the plaintext nio read.
    package func fetchMedia(_ file: CapabilityEncryptedFile) async throws(HarnessFailure) -> Data {
        try await fetch(["url": .string(file.url), "file": file.json, "include_bytes": true])
    }

    /// The bytes `ext_send_fetch` answers for `arguments`.
    private func fetch(_ arguments: JSONValue) async throws(HarnessFailure) -> Data {
        let result = try await nio.peer.send("ext_send_fetch", arguments)
        let encoded = try CapabilityServer.decoded("ext_send_fetch result") { () throws(JSONDecodingError) in
            try result.decode(String.self, at: "base64")
        }
        guard let data = Data(base64Encoded: encoded) else {
            throw .malformed(what: "ext_send_fetch result", reason: "its base64 does not decode")
        }
        return data
    }

    /// Publishes a fresh cross-signing identity for the counterpart's user and signs its own device with it, as a
    /// client with cross-signing does once signed in (`ext_ei_xsign_bootstrap` and `ext_ei_xsign_sign_device`; the
    /// counterpart needs `CapabilityServer.crossSigningExtensions`). Fabric shares room keys only with devices their
    /// owner cross-signed (its default sharing policy, owner decision 15), and withholds them from nio's plain device
    /// with `m.unverified`: what the app encrypts reaches nio decryptable once this ran before the app read the user's
    /// keys.
    package func crossSignOwnDevice() async throws(HarnessFailure) {
        try await nio.syncOnce()
        _ = try await nio.peer.send("ext_ei_xsign_bootstrap", ["password": .string(account.password)])
        _ = try await nio.peer.send("ext_ei_xsign_sign_device", ["device_id": .string(account.deviceID.rawValue)])
    }

    /// Removes (kicks) `user` from `room`.
    package func remove(_ user: UserId, from room: RoomId) async throws(HarnessFailure) {
        try await nio.kick(user, from: room)
    }

    /// Every room event nio has received in `room` (messages, call events and the rest), oldest first, with its
    /// content's fields, after one sync that does not wait. An event of an encrypted room is the plaintext nio
    /// decrypted, marked `decrypted`; one nio could not decrypt is not among them.
    package func roomEvents(in room: RoomId) async throws(HarnessFailure) -> [CapabilityRoomEvent] {
        try await nio.syncOnce()
        var events: [CapabilityRoomEvent] = []
        for event in nio.peer.events where event.name == "room_message" || event.name == "room_event" {
            let data = event.data
            guard (try? data.decode(String.self, at: "room_id")) == room.rawValue, let source = data["source"] else {
                continue
            }
            let decrypted = (try? data.decode(Bool.self, at: "decrypted")) == true
            events.append(try CapabilityRoomEvent(json: source, decrypted: decrypted, what: "nio's room event"))
        }
        return events
    }

    /// Sends one room event of any `type` with `content` into `room` as nio sends it (encrypted in an encrypted room):
    /// a poll's start, response or end, say; its event. Needs `CapabilityServer.mediaExtensions`.
    package func sendRoomEvent(type: String, content: JSONValue, to room: RoomId) async throws(HarnessFailure) -> EventId {
        try await sendEvent(type: type, content: content, to: room)
    }

    /// Sends one event of `type` with `content` into `room` through nio's `room_send`; its event.
    private func sendEvent(type: String, content: JSONValue, to room: RoomId) async throws(HarnessFailure) -> EventId {
        let result = try await nio.peer.send("send_event", ["room": .string(room.rawValue), "type": .string(type), "content": content])
        return try CapabilityServer.decoded("send_event result") { () throws(JSONDecodingError) in
            try result.decode(EventId.self, at: "event_id")
        }
    }
}

extension CapabilityServer {
    /// The extension folders a counterpart needs to upload and fetch media: `Tests/Peers/media` and `Tests/Peers/send`.
    package static var mediaExtensions: [URL] {
        let peers = HarnessEnvironment.current.peersDirectory
        return [peers.appending(path: "media", directoryHint: .isDirectory), peers.appending(path: "send", directoryHint: .isDirectory)]
    }

    /// The extension folder a counterpart needs to publish a cross-signing identity and sign its own device
    /// (`CapabilityCounterpart.crossSignOwnDevice()`): `Tests/Peers/EI`.
    package static var crossSigningExtensions: [URL] {
        [HarnessEnvironment.current.peersDirectory.appending(path: "EI", directoryHint: .isDirectory)]
    }

    /// Every event of `room` the server serves `reader` (a member), oldest first, with its content's fields: the room's
    /// history as tuwunel holds it, paged to the start with `/messages`.
    package func contentHistory(of room: RoomId, as reader: TestAccount) async throws(HarnessFailure) -> [CapabilityRoomEvent] {
        let path = "/_matrix/client/v3/rooms/\(Self.escaped(room.rawValue))/messages"
        var collected: [CapabilityRoomEvent] = []
        var from: String?
        repeat {
            var query = ["dir": "b", "limit": "100"]
            if let from {
                query["from"] = from
            }
            let response = try await tenant.request(RawAdminRequest(method: .get, path: path, query: query), as: reader)
                .requiring(status: 200..<300, path: path)
            let root = try response.document().root
            let page = try Self.decoded("the /messages page") { () throws(JSONDecodingError) in
                (try root.member("chunk").elements(), try root.decodeIfPresent(String.self, at: "end"))
            }
            for event in page.0 {
                collected.append(try CapabilityRoomEvent(json: event, decrypted: false, what: "an event of /messages"))
            }
            from = page.1
        } while from != nil
        return collected.reversed()
    }

    /// The IDs of the rooms tuwunel lists in `account`'s left rooms (`include_leave`), from one sync that does not wait: a
    /// room the account left or was removed from stays there until it is forgotten.
    package func leftRooms(of account: TestAccount) async throws(HarnessFailure) -> Set<String> {
        let path = "/_matrix/client/v3/sync"
        let request = RawAdminRequest(method: .get, path: path, query: ["filter": #"{"room":{"include_leave":true}}"#, "timeout": "0"])
        let response = try await tenant.request(request, as: account).requiring(status: 200..<300, path: path)
        let root = try response.document().root
        return try Self.decoded("the sync's left rooms") { () throws(JSONDecodingError) in
            guard let left = root["rooms"]?["leave"] else {
                return []
            }
            return Set(try left.members().map(\.key.rawValue))
        }
    }
}

/// An `m.call.invite` another person's client places (spec `voip_events.md`, version 1).
package struct CapabilityCallInvite: Sendable, Equatable {
    /// The `call_id`.
    package let call: String
    /// The caller's `party_id`.
    package let party: String
    /// The user invited.
    package let invitee: UserId
    /// The offer's SDP.
    package let sdp: String
    /// The `lifetime`, in milliseconds.
    package let lifetimeMilliseconds: Int64

    /// An invite of `call` from `party` to `invitee` offering `sdp`, ringing for `lifetimeMilliseconds` (60 s unless
    /// given).
    package init(call: String, party: String, invitee: UserId, sdp: String, lifetimeMilliseconds: Int64 = 60_000) {
        self.call = call
        self.party = party
        self.invitee = invitee
        self.sdp = sdp
        self.lifetimeMilliseconds = lifetimeMilliseconds
    }
}

/// A media message another person's client sends: an uploaded file's `mxc://` URI, or the `EncryptedFile` of an
/// encrypted attachment, with its name and declared info.
package struct CapabilityMediaMessage: Sendable, Equatable {
    /// The `msgtype`: `m.image`, `m.file` and the rest.
    package let messageType: String
    /// The `body` and `filename`.
    package let name: String
    /// The `url` of a file sent in the clear; an encrypted attachment's ciphertext is at `file.url`.
    package let url: String
    /// The `file` of an encrypted attachment, sent in place of `url`.
    package let file: CapabilityEncryptedFile?
    /// `info.mimetype`.
    package let mimeType: String
    /// `info.size`.
    package let size: Int64
    /// `info.w`, for a picture.
    package let width: Int64?
    /// `info.h`, for a picture.
    package let height: Int64?

    /// A message of `messageType` naming `name` at `url`, declaring `mimeType` and `size` (and a picture's size).
    package init(messageType: String, name: String, url: String, mimeType: String, size: Int64, width: Int64? = nil, height: Int64? = nil) {
        self.messageType = messageType
        self.name = name
        self.url = url
        file = nil
        self.mimeType = mimeType
        self.size = size
        self.width = width
        self.height = height
    }

    /// A message of `messageType` naming `name`, the encrypted attachment `file`, declaring `mimeType` and the
    /// plaintext's `size`.
    package init(messageType: String, name: String, file: CapabilityEncryptedFile, mimeType: String, size: Int64) {
        self.messageType = messageType
        self.name = name
        url = file.url
        self.file = file
        self.mimeType = mimeType
        self.size = size
        width = nil
        height = nil
    }
}

/// An encrypted attachment's `EncryptedFile` (spec "Sending encrypted attachments", version 2): the ciphertext's
/// `mxc://` URI, the AES-CTR key, the IV and the ciphertext's SHA-256, each unpadded base64 as the event carries it.
package struct CapabilityEncryptedFile: Sendable, Equatable {
    /// `url`.
    package let url: String
    /// `key.k`.
    package let key: String
    /// `iv`.
    package let iv: String
    /// `hashes.sha256`.
    package let sha256: String

    /// The file from its parts.
    package init(url: String, key: String, iv: String, sha256: String) {
        self.url = url
        self.key = key
        self.iv = iv
        self.sha256 = sha256
    }

    /// The file an event's content names under `prefix` (`file`), or `nil` when it lacks a part.
    package init?(_ content: ContentFields, at prefix: String = "file") {
        guard let url = content["\(prefix).url"], let key = content["\(prefix).key.k"], let iv = content["\(prefix).iv"],
            let sha256 = content["\(prefix).hashes.sha256"]
        else {
            return nil
        }
        self.init(url: url, key: key, iv: iv, sha256: sha256)
    }

    /// The `EncryptedFile` as an event carries it: version 2, the key as an AES-CTR JSON web key.
    var json: JSONValue {
        [
            "url": .string(url),
            "key": ["kty": "oct", "alg": "A256CTR", "ext": true, "k": .string(key), "key_ops": ["encrypt", "decrypt"]],
            "iv": .string(iv), "hashes": ["sha256": .string(sha256)], "v": "v2",
        ]
    }
}

/// One room event as tuwunel serves it or a counterpart received it, with its content's fields: what a capability test
/// of calls and media compares field by field with what the composition sent. In an encrypted room tuwunel serves the
/// `m.room.encrypted` envelope, and a counterpart the plaintext it decrypted.
package struct CapabilityRoomEvent: Sendable, Equatable {
    /// The event.
    package let event: EventId
    /// Its sender.
    package let sender: UserId
    /// Its type.
    package let type: String
    /// Its content's fields.
    package let content: ContentFields
    /// Whether the counterpart decrypted it: what it read arrived as `m.room.encrypted`. Never set for tuwunel's.
    package let decrypted: Bool

    /// One event's JSON (an event of `/messages`, the `source` of a nio event), `decrypted` when nio decrypted it,
    /// `what` naming it in a failure.
    init(json: JSONView, decrypted: Bool, what: String) throws(HarnessFailure) {
        self = try CapabilityServer.decoded(what) { () throws(JSONDecodingError) in
            CapabilityRoomEvent(
                event: try json.decode(EventId.self, at: "event_id"), sender: try json.decode(UserId.self, at: "sender"),
                type: try json.decode(String.self, at: "type"), content: try ContentFields(json["content"]), decrypted: decrypted)
        }
    }

    /// An event from its parts.
    private init(event: EventId, sender: UserId, type: String, content: ContentFields, decrypted: Bool) {
        self.event = event
        self.sender = sender
        self.type = type
        self.content = content
        self.decrypted = decrypted
    }
}

/// The string and integer leaves of an event's content by their dotted paths (`call_id`, `offer.sdp`, `info.size`), so a
/// test compares what was sent field by field. Arrays are left out.
package struct ContentFields: Sendable, Equatable {
    /// The string leaves.
    package let strings: [String: String]
    /// The integer leaves.
    package let integers: [String: Int64]

    /// The fields of `content`; none for an absent or non-object content.
    init(_ content: JSONView?) throws(JSONDecodingError) {
        var strings: [String: String] = [:]
        var integers: [String: Int64] = [:]
        if let content {
            try Self.collect(content, prefix: "", strings: &strings, integers: &integers)
        }
        self.strings = strings
        self.integers = integers
    }

    /// The string at `path`.
    package subscript(path: String) -> String? {
        strings[path]
    }

    /// The integer at `path`.
    package func integer(_ path: String) -> Int64? {
        integers[path]
    }

    /// Adds the leaves of `value` under `prefix`.
    private static func collect(
        _ value: JSONView, prefix: String, strings: inout [String: String], integers: inout [String: Int64]
    ) throws(JSONDecodingError) {
        switch value.kind {
        case .object:
            for member in try value.members() {
                let path = prefix.isEmpty ? member.key.rawValue : "\(prefix).\(member.key.rawValue)"
                try collect(member.value, prefix: path, strings: &strings, integers: &integers)
            }
        case .string:
            strings[prefix] = try value.string()
        case .number:
            if let integer = try? value.int64() {
                integers[prefix] = integer
            }
        default:
            return
        }
    }
}
