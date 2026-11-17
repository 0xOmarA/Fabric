import FabricCore
import FabricJSON
import FabricProtocol
import FabricSync

/// Synthetic `/sync` response bodies for the normaliser's unit tests, built as JSON values in a chosen key order so
/// a test can put `rooms` before the head sections, as tuwunel does (attack R2-PERFORMANCE-10).
enum SyncBodies {
    /// The account the frames normalise for.
    static let me = "@me:example.org"
    /// Another user.
    static let alice = "@alice:example.org"

    /// One room event.
    static func event(_ id: String, type: String = "m.room.message", sender: String = alice, stateKey: String? = nil, content: JSONValue = ["body": "hi"], ts: Int64 = 1_000) -> JSONValue {
        var members: [JSONObject.Member] = [
            JSONObject.Member(key: "event_id", value: .string(id)), JSONObject.Member(key: "type", value: .string(type)),
            JSONObject.Member(key: "sender", value: .string(sender)), JSONObject.Member(key: "origin_server_ts", value: .number(JSONNumber(ts))),
            JSONObject.Member(key: "content", value: content),
        ]
        if let stateKey {
            members.append(JSONObject.Member(key: "state_key", value: .string(stateKey)))
        }
        return .object(JSONObject(members: members))
    }

    /// A member event of `user`.
    static func member(_ user: String, id: String, membership: String = "join") -> JSONValue {
        event(id, type: "m.room.member", sender: user, stateKey: user, content: ["membership": .string(membership)])
    }

    /// The room's create event.
    static func create(id: String = "$create") -> JSONValue {
        event(id, type: "m.room.create", sender: alice, stateKey: "", content: ["room_version": "11"])
    }

    /// A joined room's object.
    static func joined(
        stateAfter: [JSONValue], timeline: [JSONValue], limited: Bool = false, receipts: [ReceiptMark] = [], typing: [String]? = nil
    ) -> JSONValue {
        var ephemeral: [JSONValue] = []
        if !receipts.isEmpty {
            let byEvent = Dictionary(grouping: receipts, by: \.event)
            let content = JSONValue.object(
                JSONObject(
                    members: byEvent.keys.sorted().map { event in
                        let users = (byEvent[event] ?? []).map { mark in
                            JSONObject.Member(key: JSONKey(mark.user), value: ["ts": .number(JSONNumber(mark.ts))])
                        }
                        return JSONObject.Member(key: JSONKey(event), value: ["m.read": .object(JSONObject(members: users))])
                    }))
            ephemeral.append(["type": "m.receipt", "content": content])
        }
        if let typing {
            ephemeral.append(["type": "m.typing", "content": ["user_ids": .array(typing.map(JSONValue.string))]])
        }
        return [
            "state_after": ["events": .array(stateAfter)], "timeline": ["events": .array(timeline), "limited": .bool(limited), "prev_batch": "p1"],
            "ephemeral": ["events": .array(ephemeral)],
        ]
    }

    /// A left room's object.
    static func left(timeline: [JSONValue]) -> JSONValue {
        ["timeline": ["events": .array(timeline), "limited": false]]
    }

    /// A whole response; `toDeviceSection`, when given, replaces the `to_device` object built from `toDevice`, and
    /// `headSections` follow `account_data`.
    static func response(
        rooms: [RoomEntry], toDevice: [JSONValue] = [], toDeviceSection: JSONValue? = nil, accountData: [JSONValue] = [], roomsFirst: Bool = false,
        nextBatch: String = "s2", headSections: [JSONObject.Member] = []
    ) -> [UInt8] {
        var groups: [String: [JSONObject.Member]] = [:]
        var order: [String] = []
        for room in rooms {
            if groups[room.group] == nil {
                order.append(room.group)
            }
            groups[room.group, default: []].append(JSONObject.Member(key: JSONKey(room.id), value: room.value))
        }
        let roomsValue = JSONValue.object(JSONObject(members: order.map { JSONObject.Member(key: JSONKey($0), value: .object(JSONObject(members: groups[$0] ?? []))) }))
        let head: [JSONObject.Member] = [
            JSONObject.Member(key: "next_batch", value: .string(nextBatch)),
            JSONObject.Member(key: "to_device", value: toDeviceSection ?? ["events": .array(toDevice)]),
            JSONObject.Member(key: "account_data", value: ["events": .array(accountData)]),
        ] + headSections
        let roomsMember = JSONObject.Member(key: "rooms", value: roomsValue)
        return JSONValue.object(JSONObject(members: roomsFirst ? [roomsMember] + head : head + [roomsMember])).encoded()
    }

    /// One to-device event.
    static func toDevice(_ index: Int) -> JSONValue {
        ["type": "org.example.ping", "sender": .string(alice), "content": ["n": .number(JSONNumber(index))]]
    }

    /// A frame for an incremental response.
    static func incremental(budget: SegmentBudget = .standard) throws -> ResponseFrame {
        ResponseFrame(
            continuity: .incremental(since: try SyncToken("s1")), scope: .delta, timelineLimit: try TimelineLimit(20), account: try UserId(me),
            ordering: .received, budget: budget)
    }

    /// A frame for a skeleton.
    static func skeleton(receivedAt: Int64) throws -> ResponseFrame {
        ResponseFrame(
            continuity: .initial(previous: nil), scope: .complete(StateTypeSelection(types: .all, members: .lazy)), timelineLimit: try TimelineLimit(1),
            account: try UserId(me), ordering: .activityRank(receivedAt: .known(ServerInstant(milliseconds: receivedAt))), budget: .standard)
    }

    /// A budget with small part bounds, so a few dozen members make an oversized room.
    static func smallParts() throws -> SegmentBudget {
        try SegmentBudget(toDeviceEvents: 500, rooms: 100, events: 30, bytes: 2 * 1_024 * 1_024, partEvents: 10, partBytes: 2 * 1_024 * 1_024, receiptGroup: 4)
    }

    /// Every unit of `body` in `frame`.
    static func units(_ body: [UInt8], frame: ResponseFrame, head: HeadUse = .apply) throws -> [SyncUnit] {
        let reader = try JSONStreamReader(body: .memory(body), layout: frame.budget.streamLayout)
        let handling: HeadHandling =
            switch head {
            case .apply: .apply(.memory(body))
            case .discard: .discard
            }
        var cursor = try SegmentCursor(reader: reader, frame: frame, head: handling)
        var units: [SyncUnit] = []
        while let unit = try cursor.next() {
            units.append(unit)
        }
        return units
    }
}

/// Whether a test cursor applies the head (reading to-device events from the test body) or discards it.
enum HeadUse {
    /// The acknowledging stream's handling.
    case apply
    /// A bootstrap chunk's handling.
    case discard
}

/// One room of a response.
struct RoomEntry {
    /// `join`, `invite`, `knock` or `leave`.
    let group: String
    /// The room ID.
    let id: String
    /// The room's object.
    let value: JSONValue
}

/// One `m.read` receipt of a test response.
struct ReceiptMark {
    /// The event read.
    let event: String
    /// The reader.
    let user: String
    /// The receipt's timestamp.
    let ts: Int64
}

/// Readable views of units for assertions.
extension SyncUnit {
    /// A one-word description: `head:n`, `rooms:n`, `rooms+head:n` or `part:<index>`, with `!` for the final unit.
    var shape: String {
        let base: String =
            switch content {
            case .head(let head): "head:\(head.segment.toDevice.count)"
            case .rooms(.some(let head), let rooms): "rooms+head\(head.segment.toDevice.count):\(rooms.count)"
            case .rooms(.none, let rooms): "rooms:\(rooms.count)"
            case .statePart(let part): "part:\(part.part.index)"
            }
        switch finality {
        case .final: return base + "!"
        case .intermediate: return base
        }
    }

    /// The deltas of a room unit.
    var deltas: [RoomDelta] {
        guard case .rooms(_, let rooms) = content else {
            return []
        }
        return rooms.compactMap { room in
            guard case .delta(let unit) = room else {
                return nil
            }
            return unit.delta
        }
    }
}

/// Event IDs of decoded events.
extension Array where Element == Decoded<TimelineEvent> {
    /// The IDs of the valid events.
    var ids: [String] {
        compactMap { decoded in
            guard case .valid(let event, _) = decoded else {
                return nil
            }
            return event.eventId.rawValue
        }
    }
}
