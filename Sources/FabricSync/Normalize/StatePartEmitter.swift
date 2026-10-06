internal import FabricCore
internal import FabricJSON
internal import FabricProtocol

/// Splits a room whose delta exceeds the segment budget into state parts and a final part (backbone 2.1; DC 6.4
/// step 5a; EI 1.14; attacks R2-PERFORMANCE-01, R3-PERFORMANCE-06).
///
/// Pass 2 reads the room's state block once to collect the non-member state events (they are few, and include
/// `m.room.create` and `m.room.encryption`) and the account's own member event, then reads it again yielding the
/// other members' events in parts. The non-member events go first, in parts of their own, so each later part's
/// `applyMembershipChanges` decides tracking with the room's real encryption state and a large unencrypted room
/// tracks nobody. Other users' receipts ride with the parts in groups of at most `receiptGroup`. The final part
/// holds what the ledger and the counts read: the own member event, the timeline, own receipts, room account data
/// and hints, so no event of the room is placed before its final part (Law 7).
///
/// A block that carries the room's `m.room.create` is complete whatever the request (D24); the emitter decides the
/// scope from the whole block and every part and the final part use it. Memory holds one part of member events
/// at a time plus the non-member events.
struct StatePartEmitter {
    /// The room.
    private let material: RoomMaterial
    /// The account.
    private let account: UserId
    /// The part bounds.
    private let budget: SegmentBudget
    /// The scope of the room's whole block.
    let scope: SnapshotScope
    /// Non-member parts not yet emitted.
    private var nonMemberParts: [[Decoded<TimelineEvent>]]
    /// The own member events, for the final part.
    private let ownMembers: [Decoded<TimelineEvent>]
    /// Where member events come from.
    private var members: MemberSource
    /// Other users' receipt groups not yet emitted.
    private var receiptGroups: [[Decoded<ReceiptEntry>]]
    /// The own receipts, for the final part.
    private let ownReceipts: [Decoded<ReceiptEntry>]
    /// The index of the next part.
    private var nextIndex = 0
    /// Whether the final part was emitted.
    private var finished = false

    /// An emitter for `material`, reading its state block from `reader`.
    init(_ material: RoomMaterial, frame: ResponseFrame, reader: JSONStreamReader) throws(StatePartError) {
        self.material = material
        account = frame.account
        budget = frame.budget
        var collected = BlockCollection()
        switch material.state {
        case .inline(let events):
            events.forEach { collected.take($0, account: frame.account) }
            members = .inline(PartChunks.of(events.filter { StateEventRole.of($0, account: frame.account) == .otherMember }, budget: frame.budget))
        case .partitioned(let array):
            var parts = try Self.parts(of: array, reader: reader)
            while let part = try Self.next(&parts, material: material, array: array) {
                part.forEach { collected.take($0, account: frame.account) }
            }
            members = .partitioned(try Self.parts(of: array, reader: reader), array)
        }
        switch (material.scope, collected.carriesCreate) {
        case (.delta, true): scope = .complete(types: StateTypeSelection(types: .all, members: .complete))
        case (.delta, false), (.complete, _): scope = material.scope
        }
        nonMemberParts = PartChunks.of(collected.nonMembers, budget: frame.budget)
        ownMembers = collected.ownMembers
        let receipts = material.ephemeral.receipts
        ownReceipts = receipts.filter { Self.isOwn($0, account: frame.account) }
        let others = receipts.filter { !Self.isOwn($0, account: frame.account) }
        receiptGroups = stride(from: 0, to: others.count, by: frame.budget.receiptGroup).map { start in
            Array(others[start..<min(start + frame.budget.receiptGroup, others.count)])
        }
    }

    /// The room being split.
    var roomId: RoomId { material.room }
    /// Its winning section.
    var group: MembershipGroup { material.group }
    /// Its bytes.
    var raw: RawJSON { material.raw }
    /// The request's timeline limit.
    var limit: TimelineLimit { material.timeline.requestedLimit }

    /// The next state part, then the final part, then nothing.
    mutating func next() throws(StatePartError) -> PartOutput? {
        guard !finished else {
            return nil
        }
        if !nonMemberParts.isEmpty {
            return part(nonMemberParts.removeFirst())
        }
        if let events = try nextMemberEvents() {
            return part(events)
        }
        if !receiptGroups.isEmpty {
            return part([])
        }
        finished = true
        let delta = RoomDelta(
            room: material.room, section: material.section, state: material.semantics.update(StateBlock(events: ownMembers), scope: scope),
            timeline: material.timeline, receipts: ownReceipts, accountData: material.accountData, hints: material.hints)
        return .final(RoomUnit(delta: delta, raw: material.raw, shape: .finalPart(afterParts: nextIndex)))
    }

    /// The next non-empty batch of other members' events.
    private mutating func nextMemberEvents() throws(StatePartError) -> [Decoded<TimelineEvent>]? {
        switch members {
        case .inline(var chunks):
            guard !chunks.isEmpty else {
                return nil
            }
            let first = chunks.removeFirst()
            members = .inline(chunks)
            return first
        case .partitioned(var parts, let array):
            while let part = try Self.next(&parts, material: material, array: array) {
                let others = part.filter { StateEventRole.of($0, account: account) == .otherMember }
                if !others.isEmpty {
                    members = .partitioned(parts, array)
                    return others
                }
            }
            members = .inline([])
            return nil
        }
    }

    /// A state part of `events` with the next receipt group.
    private mutating func part(_ events: [Decoded<TimelineEvent>]) -> PartOutput {
        let receipts = receiptGroups.isEmpty ? [] : receiptGroups.removeFirst()
        defer { nextIndex += 1 }
        return .part(
            StatePartUnit(
                part: RoomStatePart(room: material.room, membership: material.group, index: nextIndex, events: .roomState(events), othersReceipts: receipts),
                scope: scope))
    }

    /// The parts of a partitioned state array.
    private static func parts(of array: PartitionedArray, reader: JSONStreamReader) throws(StatePartError) -> JSONStreamParts {
        do {
            return try reader.parts(of: array.array)
        } catch {
            throw .unreadable(error)
        }
    }

    /// The decoded events of the next part of a partitioned array.
    private static func next(_ parts: inout JSONStreamParts, material: RoomMaterial, array: PartitionedArray) throws(StatePartError)
        -> [Decoded<TimelineEvent>]?
    {
        let part: JSONStreamPart?
        do {
            part = try parts.next()
        } catch {
            throw .unreadable(error)
        }
        guard let part else {
            return nil
        }
        let view: RoomStatePartView
        do {
            view = try RoomStatePartView(member: material.member, array: array.array, part: part)
        } catch {
            throw .unattributable(error)
        }
        switch view.events {
        case .roomState(let events): return events
        case .stripped: return []
        }
    }

    /// Whether a receipt is the account's own.
    private static func isOwn(_ receipt: Decoded<ReceiptEntry>, account: UserId) -> Bool {
        guard case .valid(let entry, _) = receipt else {
            return false
        }
        return entry.user == account
    }
}

/// What the emitter yields.
enum PartOutput {
    /// A state part.
    case part(StatePartUnit)
    /// The final part.
    case final(RoomUnit)
}

/// Why a room's state parts could not be read.
enum StatePartError: Error {
    /// The body's bytes could not be read back.
    case unreadable(JSONStreamError)
    /// A part could not be attributed to the room's state array.
    case unattributable(SyncPartError)
}

/// Where an emitter's member events come from.
private enum MemberSource {
    /// Chunks of an inline block.
    case inline([[Decoded<TimelineEvent>]])
    /// The parts of a partitioned array, read again.
    case partitioned(JSONStreamParts, PartitionedArray)
}

/// The non-member events and own member events of a whole block.
private struct BlockCollection {
    /// Non-member state events, in block order.
    var nonMembers: [Decoded<TimelineEvent>] = []
    /// The account's own member events.
    var ownMembers: [Decoded<TimelineEvent>] = []
    /// Whether the block carries the room's `m.room.create`.
    var carriesCreate = false

    /// Takes one event of the block.
    mutating func take(_ event: Decoded<TimelineEvent>, account: UserId) {
        switch StateEventRole.of(event, account: account) {
        case .create:
            carriesCreate = true
            nonMembers.append(event)
        case .nonMember: nonMembers.append(event)
        case .ownMember: ownMembers.append(event)
        case .otherMember: break
        }
    }
}

/// What a state event is to the part split.
enum StateEventRole: Equatable {
    /// The room's `m.room.create` (state key `""`).
    case create
    /// Any other non-member state, or an event whose type does not read.
    case nonMember
    /// The account's own `m.room.member`.
    case ownMember
    /// Another user's `m.room.member`.
    case otherMember

    /// The role of `event`; a malformed envelope is read leniently for its type and state key.
    static func of(_ event: Decoded<TimelineEvent>, account: UserId) -> StateEventRole {
        let identity: StateIdentity?
        switch event {
        case .valid(let valid, _):
            guard case .state(let key) = valid.category else {
                return .nonMember
            }
            identity = StateIdentity(type: valid.type.rawValue, stateKey: key.rawValue)
        case .unrecognized(let raw), .malformed(let raw, _):
            identity = StateIdentity.lenient(raw)
        }
        guard let identity else {
            return .nonMember
        }
        switch identity.type {
        case "m.room.create" where identity.stateKey.isEmpty: return .create
        case "m.room.member": return identity.stateKey.utf8.elementsEqual(account.rawValue.utf8) ? .ownMember : .otherMember
        default: return .nonMember
        }
    }
}

/// The type and state key of a state event.
private struct StateIdentity {
    /// The type.
    let type: String
    /// The state key.
    let stateKey: String

    /// The identity of a malformed envelope, when both fields read as strings.
    static func lenient(_ raw: RawJSON) -> StateIdentity? {
        guard let root = try? raw.document().root, let type = try? root.decode(String.self, at: "type"),
            let key = try? root.decode(String.self, at: "state_key")
        else {
            return nil
        }
        return StateIdentity(type: type, stateKey: key)
    }
}

/// Cuts events into parts within the part bounds.
enum PartChunks {
    /// `events` in consecutive chunks of at most `partEvents` events and `partBytes` bytes (a single larger event
    /// forms a chunk alone).
    static func of(_ events: [Decoded<TimelineEvent>], budget: SegmentBudget) -> [[Decoded<TimelineEvent>]] {
        var chunks: [[Decoded<TimelineEvent>]] = []
        var current: [Decoded<TimelineEvent>] = []
        var bytes = 0
        for event in events {
            let size = event.raw.bytes.count
            if !current.isEmpty, current.count >= budget.partEvents || bytes + size > budget.partBytes {
                chunks.append(current)
                current = []
                bytes = 0
            }
            current.append(event)
            bytes += size
        }
        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks
    }
}
