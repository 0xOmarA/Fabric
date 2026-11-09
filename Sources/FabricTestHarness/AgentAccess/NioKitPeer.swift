package import FabricCore
package import FabricJSON
package import Foundation

/// What agent access's test kit asks of a nio peer beyond `NioPeer`'s own commands (agent access 17.3, 17.6): to-device
/// sends as the peer's device to a given device of a given user, in plaintext or Olm-encrypted by nio, the to-device
/// messages the peer's syncs delivered, the room's events as nio reads them (decrypted where nio holds the keys) and a
/// download of an attachment's bytes (`ext_send_fetch`, which needs the `send` extension folder,
/// `NioPeer.kitExtensions`). Every command answers once the server answered; nothing waits on time.
///
/// ```swift
/// try await device.sendToDevice("app.fabric.fixture.ping", content: ["n": 1], to: bob.userID, device: bob.deviceID, as: .olm)
/// try await bob.syncOnce()
/// let received = bob.toDeviceReceived   // [ReceivedToDevice(type: "app.fabric.fixture.ping", encrypted: true, ...)]
/// ```
extension NioPeer {
    /// The extension folders the kit's peers load: `send` (the attachment download).
    package static var kitExtensions: [URL] {
        [HarnessEnvironment.current.peersDirectory.appending(path: "send", directoryHint: .isDirectory)]
    }

    /// Sends one to-device message of `type` with `content` to `device` of `user` as this peer's device: in plaintext,
    /// or encrypted for that one device by nio's Olm (`m.room.encrypted`, a session started from one of the device's
    /// one-time keys when nio has none), so the receiver sees it as sent from this peer's device.
    package func sendToDevice(
        _ type: String, content: JSONObject, to user: UserId, device: DeviceId, as encryption: ToDeviceEncryption, transaction: String? = nil
    ) async throws(HarnessFailure) {
        var arguments: JSONObject = [
            "type": .string(type), "content": .object(content), "user_id": .string(user.rawValue), "device_id": .string(device.rawValue),
            "encrypted": .bool(encryption == .olm),
        ]
        if let transaction {
            arguments["txn_id"] = .string(transaction)
        }
        _ = try await peer.send("send_to_device", .object(arguments))
    }

    /// The to-device messages the peer's syncs delivered so far, oldest first, as nio read them (an Olm-encrypted one
    /// decrypted, with the sending device its payload names).
    package var toDeviceReceived: [ReceivedToDevice] {
        peer.events(named: "to_device").compactMap { event in
            guard let type = try? event.data.decode(String.self, at: "event_type") else {
                return nil
            }
            return ReceivedToDevice(
                type: type, sender: (try? event.data.decode(String.self, at: "sender")) ?? "",
                senderDevice: try? event.data.decode(String.self, at: "sender_device"),
                encrypted: (try? event.data.decode(Bool.self, at: "encrypted")) == true,
                content: (try? event.data.member("content").value()).map { String(decoding: $0.encoded(), as: UTF8.self) } ?? "{}")
        }
    }

    /// The newest `limit` events of `room` as nio reads them after one sync, oldest first: each event's type and its
    /// content, decrypted where nio holds the room key.
    package func roomEvents(in room: RoomId, limit: Int = 100) async throws(HarnessFailure) -> [NioRoomEvent] {
        try await syncOnce()
        let answer = try await peer.send("room_messages", ["room": .string(room.rawValue), "limit": .number(JSONNumber(limit))])
        let events = (try? answer.member("events").elements()) ?? []
        return events.reversed().map { event in
            let source = try? event.member("source")
            return NioRoomEvent(
                eventID: try? event.decode(String.self, at: "event_id"), type: (try? source?.decode(String.self, at: "type")) ?? "",
                isState: (try? source?.member("state_key")) != nil, content: try? source?.member("content"),
                decrypted: (try? event.decode(Bool.self, at: "decrypted")) == true)
        }
    }

    /// Downloads the media at `url` through the authenticated media endpoint, decrypting it with `file` (an
    /// `EncryptedFile`) when given: its length and SHA-256 as nio computed them.
    package func fetchMedia(url: String, file: JSONValue?) async throws(HarnessFailure) -> FetchedMedia {
        var arguments: JSONObject = ["url": .string(url)]
        if let file {
            arguments["file"] = file
        }
        let answer = try await peer.send("ext_send_fetch", .object(arguments))
        guard let length = try? answer.decode(Int.self, at: "length"), let digest = try? answer.decode(String.self, at: "sha256") else {
            throw .malformed(what: "ext_send_fetch result", reason: "no length or sha256")
        }
        return FetchedMedia(length: length, sha256: digest)
    }
}

/// How a to-device message travels (agent access 17.6).
package enum ToDeviceEncryption: Sendable, Equatable {
    /// In plaintext, as its own type.
    case plaintext
    /// Olm-encrypted for the one receiving device, as `m.room.encrypted`.
    case olm
}

/// One to-device message a nio peer received.
package struct ReceivedToDevice: Sendable, Equatable {
    /// Its event type (the decrypted payload's for an Olm message).
    package let type: String
    /// The sending user.
    package let sender: String
    /// The sending device an Olm payload names; `nil` for a plaintext message.
    package let senderDevice: String?
    /// Whether it arrived Olm-encrypted and nio decrypted it.
    package let encrypted: Bool
    /// Its content as JSON text.
    package let content: String

    /// A received message from its parts.
    package init(type: String, sender: String, senderDevice: String?, encrypted: Bool, content: String) {
        self.type = type
        self.sender = sender
        self.senderDevice = senderDevice
        self.encrypted = encrypted
        self.content = content
    }
}

/// One room event as a nio peer reads it.
package struct NioRoomEvent: Sendable {
    /// Its event ID.
    package let eventID: String?
    /// Its type (the decrypted one where nio decrypted it).
    package let type: String
    /// Whether it has a `state_key`.
    package let isState: Bool
    /// Its content.
    package let content: JSONView?
    /// Whether nio decrypted it.
    package let decrypted: Bool
}

/// Media a nio peer downloaded.
package struct FetchedMedia: Sendable, Equatable {
    /// The plaintext's length in bytes.
    package let length: Int
    /// The plaintext's SHA-256 in hex.
    package let sha256: String
}
