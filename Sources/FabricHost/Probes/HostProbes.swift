internal import FabricAccount
internal import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricStore
internal import FabricSync

/// The store reads the `probe` control line answers (the system tests' view into an account store, which only a
/// process holding the sealing key can read): each runs in one reader snapshot of the account and returns plain JSON.
///
/// | Probe | Answer |
/// |---|---|
/// | `position` | `{"token", "lifecycle", "commitSeq"}`: the stored `next_batch` (or `null`), the store's lifecycle and commit counter |
/// | `ownership` | `{"generation", "holderRole", "holderPid"}`: the row the last acquisition wrote |
/// | `timeline` | `{"events": [{"event", "type", "body"}]}`: the room's main sequence in order, with EI's decrypted body (`null` when none is stored) |
/// | `intents` | `{"intents": [{"kind", "state", "attempts"}]}`: every live intent |
/// | `outgoing` | `{"items": [{"transaction", "phase"}]}`: the room's send queue in lane order |
/// | `imported` | `{"count"}`: the import tombstones |
/// | `megolmSessions` | `{"sessions": [{"session", "firstIndex"}]}`: every inbound Megolm session EI stored |
/// | `keyShares` | `{"states": [code]}`: the `ShareState` code of every `key_share` row (EI's key-distribution outbox), so a crash test sees a share left owing its to-device request |
/// | `room` | `{"members", "joined", "coverage", "health", "own", "serverJoined"}`: the room's member rows, joined members, `member|state` coverage codes, `room_health` state (`null` when healthy), the user's own membership code (`null` without a `room_meta` row) and the server's `m.joined_member_count` (`null` when it sent none) |
/// | `bootstrapPlan` | `{"states": [code]}`: the bootstrap plan's rows by priority |
/// | `deviceBootstrap` | `{"items": [{"item", "state"}]}`: EI 1.12's checklist, each item and its state by case name (`pending`, `done`, `declined`) |
/// | `events` | `{"events": [{"event", "placements", "body"}]}`: for each listed event, how many main-sequence items hold it and EI's decrypted body (`null` when none), without reading the rest of its room |
enum HostProbes {
    /// The answer of probe `name` with `arguments`, read in `snapshot`.
    static func answer(_ probe: HostProbe, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        switch probe {
        case .position: try position(snapshot)
        case .ownership: try ownership(snapshot)
        case .timeline(let room): try timeline(of: room, snapshot)
        case .intents: try intents(snapshot)
        case .outgoing(let room): try outgoing(of: room, snapshot)
        case .imported: try imported(snapshot)
        case .megolmSessions: try megolmSessions(snapshot)
        case .keyShares: ["states": .array(try snapshot.query(KeyShareProbe.states, NoBindings()).map { .number(JSONNumber($0)) })]
        case .room(let room): try roomState(of: room, snapshot)
        case .bootstrapPlan: ["states": .array(try snapshot.query(PlanProbe.all, NoBindings()).map { .number(JSONNumber($0)) })]
        case .deviceBootstrap: try deviceBootstrap(snapshot)
        case .events(let events): try eventStates(events, snapshot)
        }
    }

    /// The stream position, lifecycle and commit counter.
    private static func position(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        let meta = try snapshot.storeMeta()
        let token: JSONValue
        if case .stored(let record) = try snapshot.streamPosition(), case .streaming(let value) = record.phase {
            token = .string(value.rawValue)
        } else {
            token = .null
        }
        return [
            "token": token, "lifecycle": .string(String(describing: meta.lifecycle)), "commitSeq": .number(JSONNumber(meta.commitSeq.value)),
        ]
    }

    /// The ownership row.
    private static func ownership(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        guard let row = try snapshot.query(OwnershipProbe.row, NoBindings()).first else {
            return .null
        }
        return ["generation": .number(JSONNumber(row.generation)), "holderRole": .string(row.role), "holderPid": .number(JSONNumber(row.pid))]
    }

    /// The room's main sequence with decrypted bodies.
    private static func timeline(of room: RoomId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        let reader = DecryptedPayloadReader()
        var events: [JSONValue] = []
        for row in try snapshot.query(TimelineProbe.main, room.rawValue) {
            var body = JSONValue.null
            if let nid = try? EventNid(row.nid), case .decrypted(let decrypted) = try reader.read(nid, in: snapshot),
                let contents = try? decrypted.payload.contents(),
                let text = try? contents.content.document().root.decode(String.self, at: "body")
            {
                body = .string(text)
            }
            events.append(["event": .string(row.event), "type": .string(row.type), "body": body])
        }
        return ["events": .array(events)]
    }

    /// The device bootstrap checklist, by case names.
    private static func deviceBootstrap(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        let rows = try DeviceBootstrap.rows(in: snapshot)
        return ["items": .array(rows.map { ["item": .string(String(describing: $0.item)), "state": .string(String(describing: $0.state))] })]
    }

    /// Every live intent.
    private static func intents(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        let rows = try snapshot.query(IntentProbe.all, NoBindings())
        return [
            "intents": .array(
                rows.map { row in
                    ["kind": .string(row.kind), "state": .number(JSONNumber(row.state)), "attempts": .number(JSONNumber(row.attempts))]
                })
        ]
    }

    /// The import tombstones: their count and command IDs (hex, as `submit` names commands).
    private static func imported(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        let ids = try snapshot.query(ImportedProbe.ids, NoBindings())
        return ["count": .number(JSONNumber(ids.count)), "commands": .array(ids.map { .string(HexText.text(of: $0)) })]
    }

    /// The placements and decrypted bodies of `events`.
    private static func eventStates(_ events: [EventId], _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        let reader = DecryptedPayloadReader()
        var answers: [JSONValue] = []
        for event in events {
            var placements: Int64 = 0
            var body = JSONValue.null
            if case .interned(let reference) = try snapshot.lookup(event) {
                placements = try snapshot.query(PlacementProbe.count, reference.nid.value).first ?? 0
                if case .decrypted(let decrypted) = try reader.read(reference.nid, in: snapshot), let contents = try? decrypted.payload.contents(),
                    let text = try? contents.content.document().root.decode(String.self, at: "body")
                {
                    body = .string(text)
                }
            }
            answers.append(["event": .string(event.rawValue), "placements": .number(JSONNumber(placements)), "body": body])
        }
        return ["events": .array(answers)]
    }

    /// A room's members, coverage, health, the user's own membership and the server's joined count.
    private static func roomState(of room: RoomId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        let members = try snapshot.query(RoomCountProbe.members, room.rawValue).first ?? 0
        let joined = try snapshot.query(RoomCountProbe.joined, room.rawValue).first ?? 0
        let coverage: JSONValue = try snapshot.query(RoomTextProbe.coverage, room.rawValue).first.map { .string($0) } ?? .null
        let health: JSONValue = try snapshot.query(RoomCountProbe.health, room.rawValue).first.map { .number(JSONNumber($0)) } ?? .null
        let own: JSONValue = try snapshot.query(RoomCountProbe.own, room.rawValue).first.map { .number(JSONNumber($0)) } ?? .null
        let serverJoined: JSONValue = try snapshot.query(RoomCountProbe.serverJoined, room.rawValue).first.map { .number(JSONNumber($0)) } ?? .null
        return [
            "members": .number(JSONNumber(members)), "joined": .number(JSONNumber(joined)), "coverage": coverage, "health": health, "own": own,
            "serverJoined": serverJoined,
        ]
    }

    /// Every inbound Megolm session.
    private static func megolmSessions(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        let rows = try snapshot.query(InboundSessionProbe.all, NoBindings())
        return ["sessions": .array(rows.map { row in ["session": .string(row.session), "firstIndex": .number(JSONNumber(row.firstIndex))] })]
    }

    /// The room's send queue.
    private static func outgoing(of room: RoomId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        let rows = try snapshot.query(OutgoingProbe.ofRoom, room.rawValue)
        return ["items": .array(rows.map { row in ["transaction": .string(row.transaction), "phase": .number(JSONNumber(row.phase))] })]
    }
}
