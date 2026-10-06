package import FabricStore

/// The key of a notification that is not a room event (`notify_alert.alert_key`, PN 1.7.3): one verification
/// flow, one intent, or one room's quarantine.
///
/// The stored bytes start with the kind's letter and a colon, so keys of different kinds never collide;
/// identifiers carry only a digest of them (`AlertKeyDigest`).
package enum AlertKey: Sendable, Hashable {
    /// A verification flow, by its flow ID (to-device transaction ID or in-room request event ID).
    case verificationFlow(String)
    /// A notification response's intent.
    case intent(IntentID)
    /// A room's quarantine alert.
    case room(RoomNid)

    /// The kind of alert the key belongs to.
    package var kind: AlertKind {
        switch self {
        case .verificationFlow: .verificationRequest
        case .intent: .responseNotSent
        case .room: .quarantinedActivity
        }
    }

    /// The stored bytes.
    package var bytes: [UInt8] {
        switch self {
        case .verificationFlow(let flow): Array("v:".utf8) + Array(flow.utf8)
        case .intent(let intent): Array("r:".utf8) + intent.bytes
        case .room(let room): Array("q:".utf8) + (0..<8).reversed().map { UInt8(truncatingIfNeeded: room.value >> (8 * $0)) }
        }
    }

    /// Decodes stored bytes; anything this build does not write is `corruptRow`.
    init(bytes: [UInt8]) throws(StoreFailure) {
        let corrupt = StoreFailure.corruptRow(RowLocation(module: .notify, column: "notify_alert.alert_key", defect: .outOfRange))
        guard bytes.count >= 2, bytes[1] == UInt8(ascii: ":") else {
            throw corrupt
        }
        let body = Array(bytes.dropFirst(2))
        switch bytes[0] {
        case UInt8(ascii: "v"):
            self = .verificationFlow(String(decoding: body, as: UTF8.self))
        case UInt8(ascii: "r"):
            guard let intent = try? IntentID(bytes: body) else {
                throw corrupt
            }
            self = .intent(intent)
        case UInt8(ascii: "q"):
            guard body.count == 8, let room = try? RoomNid(body.reduce(Int64(0)) { ($0 << 8) | Int64($1) }) else {
                throw corrupt
            }
            self = .room(room)
        default:
            throw corrupt
        }
    }
}
