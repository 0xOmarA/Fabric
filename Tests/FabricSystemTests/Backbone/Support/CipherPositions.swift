import FabricAPI
import FabricCore
import FabricJSON
import FabricTestServer
import Foundation

/// The ratchet positions of every ciphertext one device put on the wire, read from the server's request log, for the
/// index and chain checks of C8 and C41 (EI 1.19, 1.20): a position that carried two different ciphertexts is a reused
/// Megolm index or Olm chain step, which lets anyone who sees both recover keystream. The same ciphertext sent twice
/// (a retried `PUT` under its transaction ID) is one ciphertext.
///
/// The positions are parsed from the wire formats as the specification defines them, never through Fabric's code:
/// a Megolm message is a version byte followed by protobuf-style fields, field 1 the message index; an Olm normal
/// message has field 1 the ratchet key and field 2 the chain index; a pre-key message carries the normal message in
/// its field 4.
struct CipherPositions: Sendable, Equatable {
    /// Every Megolm position, with the distinct ciphertexts sent at it.
    let megolm: [MegolmPosition: Set<String>]
    /// Every Olm position, with the distinct ciphertexts sent at it.
    let olm: [OlmPosition: Set<String>]
    /// Ciphertexts whose wire format could not be read: a reading of zero is part of every check.
    let unreadable: Int

    /// The positions of the ciphertexts `caller` sent: the `m.room.encrypted` room events it `PUT` and the Olm
    /// messages in its `m.room.encrypted` to-device `PUT`s.
    init(of caller: ServerCaller, in exchanges: [ServerExchange]) {
        var megolm: [MegolmPosition: Set<String>] = [:]
        var olm: [OlmPosition: Set<String>] = [:]
        var unreadable = 0
        for exchange in exchanges where exchange.request.method == .put && exchange.request.caller == caller {
            guard case .parsed(let document) = exchange.request.body.json else {
                continue
            }
            let path = exchange.request.path
            if path.hasPrefix("/_matrix/client/v3/rooms/"), path.contains("/send/m.room.encrypted/") {
                guard let session = try? document.root.decode(String.self, at: "session_id"),
                    let ciphertext = try? document.root.decode(String.self, at: "ciphertext"),
                    let index = WireMessage.megolmIndex(ciphertext)
                else {
                    unreadable += 1
                    continue
                }
                megolm[MegolmPosition(session: session, index: index), default: []].insert(ciphertext)
            } else if path.hasPrefix("/_matrix/client/v3/sendToDevice/m.room.encrypted/") {
                for message in Self.olmMessages(document.root) {
                    guard let position = WireMessage.olmPosition(message) else {
                        unreadable += 1
                        continue
                    }
                    olm[position, default: []].insert(message.body)
                }
            }
        }
        self.megolm = megolm
        self.olm = olm
        self.unreadable = unreadable
    }

    /// The Megolm positions that carried more than one ciphertext.
    var reusedMegolm: [MegolmPosition] {
        megolm.filter { $0.value.count > 1 }.map(\.key)
    }

    /// The Olm positions that carried more than one ciphertext.
    var reusedOlm: [OlmPosition] {
        olm.filter { $0.value.count > 1 }.map(\.key)
    }

    /// Every Olm message of a to-device body: `messages.<user>.<device>.ciphertext.<recipient key>`.
    private static func olmMessages(_ body: JSONView) -> [OlmWireMessage] {
        guard case .object(let users)? = try? body.member("messages").value() else {
            return []
        }
        return users.members.flatMap { user -> [OlmWireMessage] in
            guard case .object(let devices) = user.value else {
                return []
            }
            return devices.members.flatMap { device -> [OlmWireMessage] in
                guard case .object(let recipients)? = device.value.field("ciphertext") else {
                    return []
                }
                return recipients.members.compactMap { recipient -> OlmWireMessage? in
                    guard let body = recipient.value.field("body")?.textValue, let type = recipient.value.field("type")?.integerValue else {
                        return nil
                    }
                    return OlmWireMessage(recipient: recipient.key.rawValue, type: type, body: body)
                }
            }
        }
    }
}

/// A Megolm position: a session and a message index.
struct MegolmPosition: Sendable, Hashable {
    /// The session.
    let session: String
    /// The message index.
    let index: UInt64
}

/// An Olm position: the recipient's identity key, the sending chain's ratchet key and the chain index.
struct OlmPosition: Sendable, Hashable {
    /// The recipient's Curve25519 identity key.
    let recipient: String
    /// The ratchet key of the chain, base64.
    let ratchetKey: String
    /// The chain index.
    let chainIndex: UInt64
}

/// One Olm message of a to-device body.
struct OlmWireMessage: Sendable, Equatable {
    /// The recipient's identity key.
    let recipient: String
    /// 0 for a pre-key message, 1 for a normal one.
    let type: Int64
    /// The message, unpadded base64.
    let body: String
}

/// The spec's wire formats of Megolm and Olm messages, read as far as their positions.
enum WireMessage {
    /// The version byte both formats start with.
    static let version: UInt8 = 3

    /// The message index of a Megolm message (`ciphertext`, unpadded base64), `nil` when it does not parse.
    static func megolmIndex(_ ciphertext: String) -> UInt64? {
        guard let bytes = decode(ciphertext), bytes.first == version else {
            return nil
        }
        var reader = FieldReader(bytes: bytes, offset: 1)
        while let field = reader.next() {
            if case .varint(1, let index) = field {
                return index
            }
        }
        return nil
    }

    /// The position of an Olm message, `nil` when it does not parse.
    static func olmPosition(_ message: OlmWireMessage) -> OlmPosition? {
        guard let bytes = decode(message.body), bytes.first == version else {
            return nil
        }
        let normal: [UInt8]
        switch message.type {
        case 0:
            var reader = FieldReader(bytes: bytes, offset: 1)
            var carried: [UInt8]?
            while carried == nil, let field = reader.next() {
                if case .bytes(4, let inner) = field {
                    carried = inner
                }
            }
            guard let carried, carried.first == version else {
                return nil
            }
            normal = carried
        case 1:
            normal = bytes
        default:
            return nil
        }
        var reader = FieldReader(bytes: normal, offset: 1)
        var ratchet: [UInt8]?
        var chain: UInt64?
        while ratchet == nil || chain == nil, let field = reader.next() {
            switch field {
            case .bytes(1, let key): ratchet = key
            case .varint(2, let index): chain = index
            default: break
            }
        }
        guard let ratchet, let chain else {
            return nil
        }
        return OlmPosition(recipient: message.recipient, ratchetKey: Data(ratchet).base64EncodedString(), chainIndex: chain)
    }

    /// The bytes of unpadded (or padded) base64 `text`.
    private static func decode(_ text: String) -> [UInt8]? {
        let padding = String(repeating: "=", count: (4 - text.count % 4) % 4)
        return Data(base64Encoded: text + padding).map(Array.init)
    }
}

/// One field of a protobuf-style message.
enum WireField: Equatable {
    /// A varint field: its number and value.
    case varint(UInt64, UInt64)
    /// A length-delimited field: its number and bytes.
    case bytes(UInt64, [UInt8])
}

/// Reads protobuf-style fields from an offset; stops at the end or at the first byte that is not a field it reads.
struct FieldReader {
    /// The message.
    let bytes: [UInt8]
    /// Where the next field starts.
    var offset: Int

    /// The next field, `nil` at the end or at anything it cannot read.
    mutating func next() -> WireField? {
        guard let key = varint() else {
            return nil
        }
        let number = key >> 3
        switch key & 7 {
        case 0:
            return varint().map { .varint(number, $0) }
        case 2:
            guard let length = varint(), length <= UInt64(bytes.count - offset) else {
                return nil
            }
            let end = offset + Int(length)
            defer { offset = end }
            return .bytes(number, Array(bytes[offset..<end]))
        default:
            return nil
        }
    }

    /// The varint at the offset, advancing past it; `nil` when the bytes end inside it or it runs past 64 bits.
    private mutating func varint() -> UInt64? {
        var value: UInt64 = 0
        var shift: UInt64 = 0
        while offset < bytes.count, shift < 64 {
            let byte = bytes[offset]
            offset += 1
            value |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 {
                return value
            }
            shift += 7
        }
        return nil
    }
}
