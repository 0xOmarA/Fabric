package import FabricCore
internal import FabricE2EE
internal import FabricNotify
internal import FabricJSON
internal import FabricStore
internal import FabricSync
internal import FabricVoIP
internal import FabricWork
internal import os

/// A resolved room and the timeline a quick reply goes into.
struct ResolvedTimeline: Sendable {
    /// The room.
    let room: RoomId
    /// The main timeline or the notified event's thread.
    let thread: ReplyThread
}

/// The event that declines a ring: `m.call.reject` for version 1 and later, `m.call.hangup` for version 0, which
/// has no reject (spec "Call Events", V5).
struct CallDecline: Sendable {
    /// The event type.
    let type: EventType
    /// The content.
    let content: JSONObject

    /// The decline of `call`, absent only when the event type cannot be named (never for these constants).
    init?(_ call: RingingCall) {
        switch call.level {
        case .current:
            guard let type = try? EventType("m.call.reject") else {
                return nil
            }
            self.type = type
            content = JSONObject(members: [
                JSONObject.Member(key: "call_id", value: .string(call.call.rawValue)),
                JSONObject.Member(key: "party_id", value: .string(CallPartyID.random().rawValue)), JSONObject.Member(key: "version", value: "1"),
            ])
        case .legacy:
            guard let type = try? EventType("m.call.hangup") else {
                return nil
            }
            self.type = type
            content = JSONObject(members: [JSONObject.Member(key: "call_id", value: .string(call.call.rawValue)), JSONObject.Member(key: "version", value: 0)])
        }
    }
}

/// The room of a notification's destination, as the router reads it.
extension DestinationTarget {
    /// The room a target names, absent for verification and account targets.
    var roomNid: RoomNid? {
        switch self {
        case .room(let room), .event(let room, _, _), .call(let room, _), .callBack(let room): room
        case .verification, .account: nil
        }
    }
}
