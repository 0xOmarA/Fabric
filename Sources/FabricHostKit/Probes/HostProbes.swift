internal import FabricAccount
internal import FabricCore
internal import FabricCrypto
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
/// | `intents` | `{"intents": [{"kind", "state", "attempts", "step", "lastFailure", "transmission"}]}`: every live intent, with its transmission marker (`intent_transmission`) |
/// | `outgoing` | `{"items": [{"transaction", "phase"}]}`: the room's send queue in lane order |
/// | `imported` | `{"count"}`: the import tombstones |
/// | `megolmSessions` | `{"sessions": [{"session", "firstIndex"}]}`: every inbound Megolm session EI stored |
/// | `keyShares` | `{"states": [code]}`: the `ShareState` code of every `key_share` row (EI's key-distribution outbox), so a crash test sees a share left owing its to-device request |
/// | `room` | `{"members", "joined", "coverage", "health", "own", "serverJoined", "markedUnread"}`: the room's member rows, joined members, `member|state` coverage codes, `room_health` state (`null` when healthy), the user's own membership code (`null` without a `room_meta` row), the server's `m.joined_member_count` (`null` when it sent none) and whether the main timeline's `m.marked_unread` flag is set |
/// | `storage` | `{"budgetBytes", "keepAllEncryptedHistory"}`: the storage settings of the compaction record (DC 16) |
/// | `bootstrapPlan` | `{"states": [code]}`: the bootstrap plan's rows by priority |
/// | `deviceBootstrap` | `{"items": [{"item", "state"}]}`: EI 1.12's checklist, each item and its state by case name (`pending`, `done`, `declined`) |
/// | `events` | `{"events": [{"event", "placements", "body", "undecryptable"}]}`: for each listed event, how many main-sequence items hold it, EI's decrypted body (`null` when none) and the reason EI recorded it undecryptable (`null` when none), without reading the rest of its room |
/// | `agentOperations` | `{"operations": [{"command", "kind", "tool", "status"}]}`: every live intent of agent-access origin, oldest first, `status` by `KindStatus` case name (`queued`, `running`, `waiting`, `needsUser`, `succeeded`, `failed`, `cancelled`) as the host's kind table reads it (`HostController.accessKinds()`: the one its agent-access server composed, else the one it composes), with which the controller answers it |
/// | `agentCommands` | `{"commands": [{"command", "kind", "status", "result", "resultKind", "failure", "wait", "intent", "end", "payload"}]}`: each named command as any process reads it from committed data, in the order named: its command kind (`null` when neither a live intent nor a kept payload names it), `status` by `KindStatus` case name through the host's kind table, as `agentOperations` reads it (`null` when it reads unknown), the success value and its kind when succeeded, the failure as `["terminal", reason]` or `["registered", code]` when failed, the wait reason's name when waiting or needing the user, the live intent row as `{"state", "reason"}` (its state by `IntentState` case name, its park or terminal reason, `null` without a row) and the end kept beside its payload as `{"state", "reason"}` (`none`, `succeeded`, `cancelled` or `failed` with its terminal reason; `null` when no payload is kept) and the command's payload as kept at import (`null` when none is kept) |
/// | `arrivalJournal` | `{"epoch", "oldest", "watermark", "rows": [{"seq", "source", "type", "room", "event", "sender", "stateKey", "settles", "flags"}]}`: the arrival journal (`epoch` hex, `null` while it is not written), its settled watermark and every row, `source` by name and `flags` the names of the flags set |
/// | `guest` | `{"journal", "access", "gateBasis", "carriedFrom", "directHeld", "heldMarkers"}`: the `guest_upgrade` step (`none`, `requested`, `credentialsCommitted`, `answeredOnAnotherDevice`), `credentials.access` and `identity_binding.gate_basis` codes, the retired guest stores `sync.carryHeld` recorded, the `direct_held` rows and the receipt-outbox rows not yet sent (EI 1.36, DC 9.10) |
enum HostProbes {
    /// The answer of probe `name` with `arguments`, read in `snapshot` of `own`'s account.
    static func answer(_ probe: HostProbe, own: OwnDevice, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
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
        case .bootstrapPlan: ["states": .array(try snapshot.query(ProbeSQL.allPlans, NoBindings()).map { .number(JSONNumber($0)) })]
        case .deviceBootstrap: try deviceBootstrap(snapshot)
        case .events(let events): try eventStates(events, snapshot)
        case .retiredSalvage: try retiredSalvage(snapshot)
        case .pins: try pins(snapshot)
        case .heldRefusals: ["count": .number(JSONNumber(try snapshot.query(RefusalProbe.count, NoBindings()).first ?? 0))]
        case .verificationFlows: try verificationFlows(of: own, snapshot)
        case .guest: try guest(snapshot)
        case .storage: try storage(snapshot)
        case .arrivalJournal: try arrivalJournal(snapshot)
        case .agentOperations, .agentCommands, .parkedAgentWork, .servingPlan, .agentRequests, .agentActivity, .accessDemand, .accessWork, .bridgeTransfers,
            .accessSteps:
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the controller answers this probe"))
        case .devices:
            ["devices": .array(try snapshot.query(DeviceProbe.all, NoBindings()).map { ["user": .string($0.user), "device": .string($0.device)] })]
        case .ownSecrets:
            [
                "requests": .array(
                    try snapshot.query(OwnSecretRequestProbe.all, NoBindings()).map { ["name": .string($0.name), "state": .number(JSONNumber($0.state))] }),
                "held": .array(try snapshot.query(HeldKeyProbe.usages, NoBindings()).map { .number(JSONNumber($0)) }),
            ]
        case .secretRequests:
            [
                "requests": .array(
                    try snapshot.query(SecretRequestProbe.all, own.user.rawValue).map { row in
                        [
                            "requester": .string(row.requester), "state": .number(JSONNumber(row.state)), "ownList": .number(JSONNumber(row.ownList)),
                            "openFlows": .number(JSONNumber(row.openFlows)),
                        ]
                    })
            ]
        }
    }

    /// A guest store's access and upgrade state and a member store's carried sources (the `guest` probe).
    private static func guest(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        let journal: String =
            switch try GuestUpgradeRecord.read(in: snapshot) {
            case .none: "none"
            case .found(.requested): "requested"
            case .found(.credentialsCommitted): "credentialsCommitted"
            case .found(.answeredOnAnotherDevice): "answeredOnAnotherDevice"
            }
        return [
            "journal": .string(journal),
            "access": .number(JSONNumber(try snapshot.query(GuestProbe.access, NoBindings()).first ?? 0)),
            "gateBasis": .number(JSONNumber(try snapshot.query(GuestProbe.gateBasis, NoBindings()).first ?? 0)),
            "carriedFrom": .array(try snapshot.query(ProbeSQL.carriedKeys, NoBindings()).map { .string($0) }),
            "directHeld": .number(JSONNumber(try snapshot.query(GuestProbe.directHeld, NoBindings()).first ?? 0)),
            "heldMarkers": .number(JSONNumber(try snapshot.query(GuestProbe.heldMarkers, NoBindings()).first ?? 0)),
        ]
    }

    /// `retired_salvage`: `{"sources": [{"source", "after", "state", "merged"}]}`, `state` by `SalvageState` name.
    private static func retiredSalvage(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        let rows = try snapshot.query(SalvageProbe.all, NoBindings())
        return [
            "sources": .array(
                rows.map { row in
                    let state: String =
                        switch row.state {
                        case 1: "running"
                        case 2: "done"
                        case 3: "unreadable"
                        default: "unknown"
                        }
                    return [
                        "source": .string(row.source), "after": .number(JSONNumber(row.after)), "state": .string(state),
                        "merged": .number(JSONNumber(row.merged)),
                    ]
                })
        ]
    }

    /// The identity pins: `{"pins": [{"user", "state", "master"}]}`, `state` by `PinState` name, `master` in Base64.
    private static func pins(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        let rows = try snapshot.query(PinProbe.all, NoBindings())
        return [
            "pins": .array(
                rows.map { row in
                    let state: String =
                        switch row.state {
                        case 1: "pinned"
                        case 2: "verified"
                        case 3: "changedUnacknowledged"
                        case 4: "verifiedThenChanged"
                        default: "unknown"
                        }
                    return ["user": .string(row.user), "state": .string(state), "master": .string(Base64.encode(row.masterKey))]
                })
        ]
    }

    /// The verification flows: `{"flows": [{"flow", "peer", "peerDevice", "role", "phase", "codes"}]}`, `peerDevice` the
    /// peer's device once the flow fixed it (null before), `phase` by case name (and the result's case for `done`),
    /// `codes` the SAS shown while comparing.
    private static func verificationFlows(of own: OwnDevice, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        let flows = try VerificationFlowReader(device: own).flows(in: snapshot)
        return [
            "flows": .array(
                flows.map { flow in
                    let phase: String
                    var codes: JSONValue = .null
                    switch flow.phase {
                    case .requested: phase = "requested"
                    case .ready: phase = "ready"
                    case .sasNegotiating: phase = "sasNegotiating"
                    case .sasComparing(let display):
                        phase = "sasComparing"
                        codes = .string(String(describing: display.codes))
                    case .sasConfirmed: phase = "sasConfirmed"
                    case .qrExchanging: phase = "qrExchanging"
                    case .qrHeld: phase = "qrHeld"
                    case .confirmingSignatures: phase = "confirmingSignatures"
                    case .awaitingSecrets: phase = "awaitingSecrets"
                    case .done(.verified): phase = "done.verified"
                    case .done(.verifiedWithoutSecrets): phase = "done.verifiedWithoutSecrets"
                    case .done(.cancelled): phase = "done.cancelled"
                    case .done(.timedOut): phase = "done.timedOut"
                    case .done(.failed): phase = "done.failed"
                    }
                    let role: String =
                        switch flow.role {
                        case .initiator: "initiator"
                        case .responder: "responder"
                        }
                    return [
                        "flow": flow.id.jsonValue(), "peer": .string(flow.peerUser.rawValue),
                        "peerDevice": flow.peerDevice.map { .string($0.rawValue) } ?? .null, "role": .string(role), "phase": .string(phase),
                        "codes": codes,
                    ]
                })
        ]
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
        guard let row = try snapshot.query(ProbeSQL.ownership, NoBindings()).first else {
            return .null
        }
        return ["generation": .number(JSONNumber(row.generation)), "holderRole": .string(row.role), "holderPid": .number(JSONNumber(row.pid))]
    }

    /// The room's main sequence with decrypted bodies.
    private static func timeline(of room: RoomId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        let reader = DecryptedPayloadReader()
        var events: [JSONValue] = []
        for row in try snapshot.query(ProbeSQL.mainTimeline, room.rawValue) {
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
                    [
                        "kind": .string(row.kind), "state": .number(JSONNumber(row.state)), "attempts": .number(JSONNumber(row.attempts)),
                        "step": .string(row.step), "lastFailure": row.lastFailure.map(JSONValue.string) ?? .null,
                        "transmission": row.transmission.map { .number(JSONNumber($0)) } ?? .null,
                    ]
                })
        ]
    }

    /// The import tombstones: their count and command IDs (hex, as `submit` names commands).
    private static func imported(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        let ids = try snapshot.query(ImportedProbe.ids, NoBindings())
        return ["count": .number(JSONNumber(ids.count)), "commands": .array(ids.map { .string(Hexadecimal.encode($0)) })]
    }

    /// The placements and decrypted bodies of `events`.
    private static func eventStates(_ events: [EventId], _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        let reader = DecryptedPayloadReader()
        var answers: [JSONValue] = []
        for event in events {
            var placements: Int64 = 0
            var body = JSONValue.null
            var undecryptable = JSONValue.null
            if case .interned(let reference) = try snapshot.lookup(event) {
                placements = try snapshot.query(ProbeSQL.placementCount, reference.nid.value).first ?? 0
                switch try reader.read(reference.nid, in: snapshot) {
                case .decrypted(let decrypted):
                    if let contents = try? decrypted.payload.contents(), let text = try? contents.content.document().root.decode(String.self, at: "body") {
                        body = .string(text)
                    }
                case .undecryptable(let reason):
                    undecryptable = .string(String(describing: reason))
                case .noRecord:
                    break
                }
            }
            answers.append([
                "event": .string(event.rawValue), "placements": .number(JSONNumber(placements)), "body": body, "undecryptable": undecryptable,
            ])
        }
        return ["events": .array(answers)]
    }

    /// A room's members, coverage, health, the user's own membership and the server's joined count.
    private static func roomState(of room: RoomId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        let members = try snapshot.query(RoomCountProbe.members, room.rawValue).first ?? 0
        let joined = try snapshot.query(RoomCountProbe.joined, room.rawValue).first ?? 0
        let coverage: JSONValue = try snapshot.query(ProbeSQL.textCoverage, room.rawValue).first.map { .string($0) } ?? .null
        let health: JSONValue = try snapshot.query(RoomCountProbe.health, room.rawValue).first.map { .number(JSONNumber($0)) } ?? .null
        let own: JSONValue = try snapshot.query(RoomCountProbe.own, room.rawValue).first.map { .number(JSONNumber($0)) } ?? .null
        let serverJoined: JSONValue = try snapshot.query(RoomCountProbe.serverJoined, room.rawValue).first.map { .number(JSONNumber($0)) } ?? .null
        let marked = try snapshot.query(RoomCountProbe.markedUnread, room.rawValue).first == MarkedUnread.yes.rawValue
        return [
            "members": .number(JSONNumber(members)), "joined": .number(JSONNumber(joined)), "coverage": coverage, "health": health, "own": own,
            "serverJoined": serverJoined, "markedUnread": .bool(marked),
        ]
    }

    /// The storage settings the compaction record holds.
    private static func storage(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        let settings = try CompactionRecord.read(in: snapshot).settings
        let keepAll: Bool =
            switch settings.encryptedHistory {
            case .keptAll: true
            case .evictable: false
            }
        return ["budgetBytes": .number(JSONNumber(settings.budget.value)), "keepAllEncryptedHistory": .bool(keepAll)]
    }

    /// Every inbound Megolm session.
    private static func megolmSessions(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        let rows = try snapshot.query(InboundSessionProbe.all, NoBindings())
        return [
            "sessions": .array(
                rows.map { row in
                    [
                        "session": .string(row.session), "firstIndex": .number(JSONNumber(row.firstIndex)), "provenance": .string(row.provenance),
                        "backedUp": .bool(row.backedUp),
                    ]
                })
        ]
    }

    /// The room's send queue.
    private static func outgoing(of room: RoomId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONValue {
        let rows = try snapshot.query(ProbeSQL.outgoingByRoom, room.rawValue)
        return ["items": .array(rows.map { row in ["transaction": .string(row.transaction), "phase": .number(JSONNumber(row.phase))] })]
    }
}
