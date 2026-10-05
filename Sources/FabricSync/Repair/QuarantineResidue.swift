package import FabricCore
internal import FabricJSON
package import FabricProtocol
package import FabricStore

/// The part of a quarantined room delta that the server never sends again (DC 6.9 "Residue", backbone 2.7):
/// the user's own receipts, the room's account data (`m.fully_read` included), and invite or knock stripped
/// state. Other users' receipts, typing and state are not kept: presentation refreshes the first from later
/// traffic, and repair takes state from `GET /state`.
///
/// The residue is applied at once through its normal paths, in a savepoint of its own after the room's
/// rollback, so a receipt that names an event of the quarantined timeline is stored with that event and takes
/// effect when the gap fill places it (DC 11.1; attack R3-INTEGRITY-03). Only if that savepoint throws too is
/// the latest value per key kept in `quarantine_item` (`items`), which the repair replays through the same
/// paths (`replay`).
///
/// ```swift
/// let residue = QuarantineResidue(delta: delta, account: account, batch: kind)
/// try txn.isolated(.room(delta.room)) { txn throws(StoreFailure) in try residue.apply(in: &txn) }
/// ```
package struct QuarantineResidue: Sendable {
    /// The room.
    package let room: RoomId
    /// The account whose receipts are its own.
    package let account: UserId
    /// The user's own receipts in the delta, valid ones with their bytes.
    let receipts: [ResidueReceipt]
    /// The room's account data events, valid ones with their bytes.
    let accountData: [ResidueAccountData]
    /// The invite or knock stripped state, when the delta's section carries it.
    let stripped: ResidueStripped?
    /// The kind of batch the delta came in, for the invite path's own-membership machine.
    let batch: SyncBatchKind

    /// The residue of `delta` for `account`.
    package init(delta: RoomDelta, account: UserId, batch: SyncBatchKind) {
        room = delta.room
        self.account = account
        self.batch = batch
        receipts = delta.receipts.compactMap { decoded in
            guard case .valid(let entry, _) = decoded, entry.user == account else {
                return nil
            }
            return ResidueReceipt(entry: entry)
        }
        accountData = delta.accountData.compactMap { decoded in
            guard case .valid(let event, let raw) = decoded else {
                return nil
            }
            return ResidueAccountData(event: event, raw: raw.bytes)
        }
        stripped =
            switch delta.section {
            case .invite(let state): ResidueStripped(kind: .invite, state: state)
            case .knock(let state): ResidueStripped(kind: .knock, state: state)
            case .join, .leave: nil
            }
    }

    /// Applies the residue through its normal paths.
    package func apply(in txn: inout WriteTransaction) throws(StoreFailure) {
        try ReceiptIngest(account: account).apply(receipts.map(\.entry), room: room, in: &txn)
        for data in accountData {
            try ResidueAccountData.write(data.event, raw: data.raw, room: room, account: account, in: &txn)
        }
        if let stripped {
            try stripped.apply(room: room, account: account, batch: batch, in: &txn)
        }
    }

    /// The latest value per residue key, as `quarantine_item` keeps them.
    package var items: [ResidueItem] {
        receipts.map(\.item) + accountData.map(\.item) + (stripped.map { [$0.item] } ?? [])
    }

    /// Replays the stored residue of a repaired room through the same paths (DC 6.9 `replay`). An item this
    /// build cannot read (written by another build, or damaged) is skipped: its value is lost, never guessed.
    package static func replay(_ items: [QuarantineItem], room: RoomId, account: UserId, in txn: inout WriteTransaction) throws(StoreFailure) {
        for item in items {
            guard let document = try? JSONDocument.parse(item.raw) else {
                continue
            }
            let root = document.root
            switch ResidueKind(key: item.key) {
            case .receipt:
                guard let content = try? EventContentView(root) else {
                    continue
                }
                let entries = ReceiptEntry.entries(of: content).compactMap { decoded -> ReceiptEntry? in
                    guard case .valid(let entry, _) = decoded, entry.user == account else {
                        return nil
                    }
                    return entry
                }
                try ReceiptIngest(account: account).apply(entries, room: room, in: &txn)
            case .accountData:
                guard let event = try? AccountDataEvent(json: root) else {
                    continue
                }
                try ResidueAccountData.write(event, raw: item.raw, room: room, account: account, in: &txn)
            case .stripped:
                guard let stripped = try? ResidueStripped(json: root) else {
                    continue
                }
                try stripped.replay(room: room, account: account, in: &txn)
            case .unknown:
                continue
            }
        }
    }
}

/// One residue value as `quarantine_item` stores it.
package struct ResidueItem: Sendable, Equatable {
    /// The key: `ownReceipt:<type>:<thread>`, `accountData:<type>` or `stripped`.
    package let key: QuarantineItemKey
    /// The bytes the replay reads back.
    package let raw: [UInt8]
}

/// One of the user's own receipts.
struct ResidueReceipt: Sendable {
    /// The receipt.
    let entry: ReceiptEntry

    /// The receipt as `m.receipt` content naming only it, keyed by type and thread.
    var item: ResidueItem {
        let thread: String =
            switch entry.thread {
            case .unthreaded: "unthreaded"
            case .main: "main"
            case .thread(let root): root.rawValue
            }
        let threadMember: [JSONObject.Member] =
            switch entry.thread {
            case .unthreaded: []
            case .main: [JSONObject.Member(key: "thread_id", value: "main")]
            case .thread(let root): [JSONObject.Member(key: "thread_id", value: .string(root.rawValue))]
            }
        let timestamp: [JSONObject.Member] =
            switch entry.timestamp {
            case .present(let instant): [JSONObject.Member(key: "ts", value: .number(JSONNumber(instant.milliseconds)))]
            case .absent, .invalid: []
            }
        let user = JSONValue.object(JSONObject(members: timestamp + threadMember))
        let content: JSONValue = .object(
            JSONObject(members: [
                JSONObject.Member(
                    key: JSONKey(entry.event.rawValue),
                    value: .object(
                        JSONObject(members: [
                            JSONObject.Member(
                                key: JSONKey(entry.type.wireValue),
                                value: .object(JSONObject(members: [JSONObject.Member(key: JSONKey(entry.user.rawValue), value: user)])))
                        ])))
            ]))
        return ResidueItem(key: QuarantineItemKey("ownReceipt:\(entry.type.wireValue):\(thread)"), raw: content.encoded())
    }
}

/// One room account-data event.
struct ResidueAccountData: Sendable {
    /// The event.
    let event: AccountDataEvent
    /// Its exact bytes.
    let raw: [UInt8]

    /// The event keyed by type.
    var item: ResidueItem {
        ResidueItem(key: QuarantineItemKey("accountData:\(event.type.rawValue)"), raw: raw)
    }

    /// Writes one room account-data event: `m.fully_read` moves the marker (DC 11.1), every other type is
    /// stored as the room's document of that type.
    static func write(_ event: AccountDataEvent, raw: [UInt8], room: RoomId, account: UserId, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        if event.type.rawValue == "m.fully_read" {
            guard let target = try? event.content.view.decode(EventId.self, at: "event_id") else {
                return
            }
            try ReceiptIngest(account: account).applyFullyRead(target, room: room, in: &txn)
            return
        }
        try txn.execute(
            AccountDataUpsert.roomDocument, Parameters(try txn.intern(room).value, event.type.rawValue, event.content.raw.bytes),
            effect: .changes([.accountData: [.room(room)]]))
    }
}

/// Invite or knock stripped state.
struct ResidueStripped: Sendable {
    /// Which section it came from.
    let kind: StrippedSection
    /// The events.
    let state: StrippedRoomState

    /// A stripped residue.
    init(kind: StrippedSection, state: StrippedRoomState) {
        self.kind = kind
        self.state = state
    }

    /// Decodes `{"section": "invite"|"knock", "events": [...]}`.
    init(json: JSONView) throws(JSONDecodingError) {
        switch try json.decode(String.self, at: "section") {
        case "invite": kind = .invite
        case "knock": kind = .knock
        default: throw TaggedJSON.violation("strippedSection")
        }
        state = StrippedRoomState(events: try json.member("events").elements().map { Decoded<StrippedStateEvent>.decode(from: $0) })
    }

    /// The stripped state under the key `stripped`.
    var item: ResidueItem {
        let section: JSONValue =
            switch kind {
            case .invite: "invite"
            case .knock: "knock"
            }
        let events = state.events.compactMap { event in try? event.raw.document().root.value() }
        let value: JSONValue = ["section": section, "events": .array(events)]
        return ResidueItem(key: QuarantineItemKey("stripped"), raw: value.encoded())
    }

    /// Applies the section through the room's normal invite or knock path.
    func apply(room: RoomId, account: UserId, batch: SyncBatchKind, in txn: inout WriteTransaction) throws(StoreFailure) {
        let section: MembershipSection =
            switch kind {
            case .invite: .invite(state)
            case .knock: .knock(state)
            }
        let limit: TimelineLimit
        do {
            limit = try TimelineLimit(1)
        } catch {
            throw TimelineSlots.invariant("timeline limit 1 refused")
        }
        let delta = RoomDelta(
            room: room, section: section, state: .after(StateBlock(events: []), scope: .delta),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: limit), receipts: [], accountData: [],
            hints: .none)
        _ = try RoomStateIngest(account: account).apply(delta, from: .stream(batch), in: &txn)
    }

    /// Replays the stripped state only while the room is still an invite or knock: a room the user has since
    /// joined or left keeps what its state says.
    func replay(room: RoomId, account: UserId, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .interned(let nid) = try txn.lookup(room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: txn) else {
            return
        }
        let kindMatches: Bool =
            switch (kind, meta.ownMembership) {
            case (.invite, .invited), (.knock, .knocked): true
            default: false
            }
        guard kindMatches else {
            return
        }
        try OwnMembershipWriter.replaceInvite(
            state, kind: kind.stored, account: account, room: room, nid: nid, commit: try PendingCommit.read(in: txn), in: &txn)
    }
}

/// The section stripped state came from.
enum StrippedSection: Sendable, Hashable {
    /// `rooms.invite`.
    case invite
    /// `rooms.knock`.
    case knock

    /// The `room_invite.kind` code.
    var stored: StrippedKind {
        switch self {
        case .invite: .invite
        case .knock: .knock
        }
    }
}

/// What a `quarantine_item` key names.
private enum ResidueKind {
    /// An own receipt.
    case receipt
    /// A room account-data event.
    case accountData
    /// Stripped state.
    case stripped
    /// A key this build does not write.
    case unknown

    /// The kind of `key`.
    init(key: QuarantineItemKey) {
        switch key.rawValue {
        case let text where text.hasPrefix("ownReceipt:"): self = .receipt
        case let text where text.hasPrefix("accountData:"): self = .accountData
        case "stripped": self = .stripped
        default: self = .unknown
        }
    }
}
