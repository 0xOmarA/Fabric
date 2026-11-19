import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricRuntime
import FabricSync
import FabricTestTime
import Foundation
import Synchronization

/// JournalArrival journals in memory, one per account: rows appended by the test, a settled watermark the test can hold back,
/// and every read's limit recorded for the journal-read bound.
final class MemoryJournal: ArrivalJournalSource {
    /// The journals.
    private let state = Mutex<[AccountKey: JournalTable]>([:])
    /// Every read's limit, in order.
    private let limits = Mutex<[Int]>([])

    /// Appends a row of `account` and answers it.
    @discardableResult
    func append(
        _ account: AccountKey, source: ArrivalSource, type: String, room: RoomId? = nil, event: EventId? = nil, sender: UserId? = nil,
        flags: [ArrivalFlag] = [], facts: ArrivalFacts = .unknown
    ) -> JournalArrival {
        state.withLock { journals in
            var table = journals[account] ?? JournalTable(epoch: ArrivalEpoch(bytes: Array(repeating: 1, count: 16)), oldest: 1, rows: [])
            let seq = (table.rows.last?.seq ?? table.oldest &- 1) &+ 1
            let arrival = JournalArrival(
                account: account, seq: seq, source: source, type: type, room: room, event: event, sender: sender, flags: ArrivalFlags(flags), facts: facts,
                at: ServerInstant(milliseconds: 1_728_000_000_000 &+ seq))
            table.rows.append(arrival)
            journals[account] = table
            return arrival
        }
    }

    /// Starts `account`'s journal in a new epoch with no rows from `oldest` on.
    func restart(_ account: AccountKey, epoch: UInt8, oldest: Int64 = 1) {
        state.withLock { $0[account] = JournalTable(epoch: ArrivalEpoch(bytes: Array(repeating: epoch, count: 16)), oldest: oldest, rows: []) }
    }

    /// Prunes `account`'s rows below `oldest`.
    func prune(_ account: AccountKey, below oldest: Int64) {
        state.withLock { journals in
            guard var table = journals[account] else {
                return
            }
            table.rows.removeAll { $0.seq < oldest }
            table.oldest = oldest
            journals[account] = table
        }
    }

    /// The limits of the reads so far.
    var readLimits: [Int] {
        limits.withLock { $0 }
    }

    /// How many reads of the journal's state still fail.
    private let failingStates = Mutex(0)

    /// Fails the next `count` reads of a journal's state, as a busy store would.
    func failStateReads(_ count: Int) {
        failingStates.withLock { $0 = count }
    }

    /// The journal's epoch and oldest row.
    func state(of account: AccountKey) async throws(ToolError) -> ArrivalJournalState {
        let fails = failingStates.withLock { remaining -> Bool in
            guard remaining > 0 else {
                return false
            }
            remaining -= 1
            return true
        }
        if fails {
            throw ToolError.accountUnavailable(.storage)
        }
        return state.withLock { journals in
            guard let table = journals[account] else {
                return .notWritten
            }
            return .open(table.epoch, oldest: table.oldest)
        }
    }

    /// The rows after `seq`, at most `limit`.
    func arrivals(of account: AccountKey, after seq: Int64, limit: Int) async throws(ToolError) -> ArrivalPage {
        limits.withLock { $0.append(limit) }
        return state.withLock { journals in
            let rows = journals[account]?.rows ?? []
            return ArrivalPage(arrivals: Array(rows.filter { $0.seq > seq }.prefix(limit)), watermark: rows.last?.seq ?? 0)
        }
    }

    /// The newest row.
    func watermark(of account: AccountKey) async throws(ToolError) -> Int64 {
        state.withLock { $0[account]?.rows.last?.seq ?? 0 }
    }
}

/// One memory journal.
private struct JournalTable: Sendable {
    /// The epoch.
    let epoch: ArrivalEpoch
    /// The oldest sequence kept.
    var oldest: Int64
    /// The rows.
    var rows: [JournalArrival]
}

/// Ignore lists set by the test.
final class MemoryIgnored: IgnoredSenders {
    /// The lists.
    private let lists = Mutex<[AccountKey: Set<UserId>]>([:])

    /// `account` ignores `users`.
    func set(_ account: AccountKey, _ users: Set<UserId>) {
        lists.withLock { $0[account] = users }
    }

    /// The users `account` ignores.
    func ignored(on account: AccountKey) async -> Set<UserId> {
        lists.withLock { $0[account] ?? [] }
    }
}

/// Every room visible but the hidden ones, on every account but the uncovered ones.
final class MemoryVisibility: EventVisibility {
    /// The hidden rooms.
    private let hidden = Mutex<Set<RoomId>>([])
    /// The accounts no grant covers.
    private let uncovered = Mutex<Set<AccountKey>>([])

    /// Hides `room` from every grant.
    func hide(_ room: RoomId) {
        hidden.withLock { _ = $0.insert(room) }
    }

    /// Takes `account` out of every grant.
    func uncover(_ account: AccountKey) {
        uncovered.withLock { _ = $0.insert(account) }
    }

    /// Whether `room` is visible.
    func roomVisible(_ room: RoomId, to client: ClientKey, on account: AccountKey) async -> Bool {
        !hidden.withLock { $0.contains(room) } && !uncovered.withLock { $0.contains(account) }
    }

    /// Whether `account` is covered.
    func covers(_ account: AccountKey, for client: ClientKey) async -> Bool {
        !uncovered.withLock { $0.contains(account) }
    }
}

/// The reads a derivation makes: the account only.
struct NoDerivationReads: DerivationReads {
    /// The account.
    let account: AccountKey
}

/// Derivations recorded by the probe kinds, so a test sees which arrivals reached any kind.
final class DerivationLog: Sendable {
    /// The shared log.
    static let shared = DerivationLog()
    /// The derived sequences by account.
    private let seen = Mutex<[String: [Int64]]>([:])

    /// Records a derivation of `arrival`.
    func record(_ arrival: JournalArrival) {
        seen.withLock { $0[arrival.account.rawValue, default: []].append(arrival.seq) }
    }

    /// The sequences derived on `account`.
    func derived(on account: AccountKey) -> [Int64] {
        seen.withLock { $0[account.rawValue] ?? [] }
    }
}

/// A probe `message` kind: every `m.room.message`.
enum ProbeMessage: AccessEventKind {
    /// The payload.
    struct Payload: ToolOutput {
        /// The arrival's sequence.
        let seq: Int64
        /// The shape.
        static let shape = ObjectShape(Payload.init(seq:), Field("seq", \.seq, doc: "The arrival's sequence."))
    }

    static let name: EventKindName = "message"
    static let summary: StaticString = "A message."
    static let refines: EventKindName? = nil
    static let arrivals = ArrivalFilter.roomEvent(["m.room.message"])
    static let changesConversationList = true

    /// Every arrival, recorded.
    static func derive(_ arrival: JournalArrival, _ reads: any DerivationReads) async throws(ToolError) -> Payload? {
        DerivationLog.shared.record(arrival)
        return Payload(seq: arrival.seq)
    }

    /// The account's conversations resource.
    static func touches(_ payload: Payload, arrival: JournalArrival, account: UserId) -> [ResourceURI] {
        [ResourceURI(canonical: "fabric://account/\(URITemplate.percentEncode(account.rawValue))/conversations")]
    }

    /// Never pushed.
    static func channelLine(_ payload: Payload, arrival: JournalArrival, account: OwnIdentifier?, reads: any DerivationReads) async -> ChannelLine? {
        nil
    }
}

/// A probe `mention` kind refining `message`: a message flagged `mentions_me`.
enum ProbeMention: AccessEventKind {
    /// The payload.
    struct Payload: ToolOutput {
        /// Whether the user is mentioned.
        let mentionsMe: Bool
        /// The shape.
        static let shape = ObjectShape(Payload.init(mentionsMe:), Field("mentions_me", \.mentionsMe, doc: "Whether the user is mentioned."))
    }

    static let name: EventKindName = "mention"
    static let summary: StaticString = "A mention."
    static let refines: EventKindName? = "message"
    static let arrivals = ArrivalFilter.roomEvent(["m.room.message"])
    static let changesConversationList = true

    /// A message that mentions the user.
    static func derive(_ arrival: JournalArrival, _ reads: any DerivationReads) async throws(ToolError) -> Payload? {
        arrival.flags.contains(.mentionsMe) ? Payload(mentionsMe: true) : nil
    }

    /// Nothing.
    static func touches(_ payload: Payload, arrival: JournalArrival, account: UserId) -> [ResourceURI] {
        []
    }

    /// Never pushed.
    static func channelLine(_ payload: Payload, arrival: JournalArrival, account: OwnIdentifier?, reads: any DerivationReads) async -> ChannelLine? {
        nil
    }
}

/// A probe kind over `m.room.message` that refines nothing, which overlaps `message`.
enum ProbeEdit: AccessEventKind {
    /// The payload.
    typealias Payload = ProbeMessage.Payload

    static let name: EventKindName = "message_edited"
    static let summary: StaticString = "An edit."
    static var refines: EventKindName? { nil }
    static var arrivals: ArrivalFilter { .roomEvent(["m.room.message"], .relation([.replace])) }
    static let changesConversationList = false

    /// Every arrival.
    static func derive(_ arrival: JournalArrival, _ reads: any DerivationReads) async throws(ToolError) -> Payload? {
        Payload(seq: arrival.seq)
    }

    /// Nothing.
    static func touches(_ payload: Payload, arrival: JournalArrival, account: UserId) -> [ResourceURI] {
        []
    }

    /// Never pushed.
    static func channelLine(_ payload: Payload, arrival: JournalArrival, account: OwnIdentifier?, reads: any DerivationReads) async -> ChannelLine? {
        nil
    }
}

/// A probe kind over `m.room.message` edits that refines `message`: the overlap is declared.
enum ProbeRefinedEdit: AccessEventKind {
    /// The payload.
    typealias Payload = ProbeMessage.Payload

    static let name: EventKindName = "message_edited"
    static let summary: StaticString = "An edit."
    static let refines: EventKindName? = "message"
    static let arrivals = ArrivalFilter.roomEvent(["m.room.message"], .relation([.replace]))
    static let changesConversationList = false

    /// Every arrival.
    static func derive(_ arrival: JournalArrival, _ reads: any DerivationReads) async throws(ToolError) -> Payload? {
        Payload(seq: arrival.seq)
    }

    /// Nothing.
    static func touches(_ payload: Payload, arrival: JournalArrival, account: UserId) -> [ResourceURI] {
        []
    }

    /// Never pushed.
    static func channelLine(_ payload: Payload, arrival: JournalArrival, account: OwnIdentifier?, reads: any DerivationReads) async -> ChannelLine? {
        nil
    }
}

/// A probe kind over `m.room.message` messages with no relation, disjoint from `ProbeEdit`.
enum ProbePlain: AccessEventKind {
    /// The payload.
    typealias Payload = ProbeMessage.Payload

    static let name: EventKindName = "plain_message"
    static let summary: StaticString = "A message that is no edit."
    static let refines: EventKindName? = nil
    static let arrivals = ArrivalFilter.roomEvent(["m.room.message"], .relation([.none]))
    static let changesConversationList = false

    /// Every arrival.
    static func derive(_ arrival: JournalArrival, _ reads: any DerivationReads) async throws(ToolError) -> Payload? {
        Payload(seq: arrival.seq)
    }

    /// Nothing.
    static func touches(_ payload: Payload, arrival: JournalArrival, account: UserId) -> [ResourceURI] {
        []
    }

    /// Never pushed.
    static func channelLine(_ payload: Payload, arrival: JournalArrival, account: OwnIdentifier?, reads: any DerivationReads) async -> ChannelLine? {
        nil
    }
}

/// A resource mirroring `name_length` once per account, for the resource tests.
enum ProbeAccountResource: AccessResource {
    static let template: StaticString = "fabric://account/{account}/conversations"
    static let title: StaticString = "Conversations"
    static let mimeType = ResourceMIMEType.json
    static let listing = ResourceListingRule.listedPerAccount
    static let changedBy: [EventKindName] = ["message"]
    static var read: ResourceRead {
        .mirroring(NameLength.self) { values in ["account": .string(values["account"] ?? ""), "name": "list"] }
    }
}

/// A resource mirroring `gated_room_read` through its template only.
enum ProbeConversationResource: AccessResource {
    static let template: StaticString = "fabric://account/{account}/conversation/{conversation}"
    static let title: StaticString = "Conversation"
    static let mimeType = ResourceMIMEType.json
    static let listing = ResourceListingRule.templateOnly
    static let changedBy: [EventKindName] = ["message"]
    static var read: ResourceRead {
        .mirroring(GatedRoomRead.self) { values in
            ["account": .string(values["account"] ?? ""), "conversation": .string(values["conversation"] ?? "")]
        }
    }
}

extension CommandWorld {
    /// A hub over `catalog`'s kinds and the world's journal, ignore lists and grant view.
    func hub(_ catalog: AccessCatalog, journal: MemoryJournal, ignored: MemoryIgnored = MemoryIgnored(), visibility: MemoryVisibility = MemoryVisibility())
        -> EventHub
    {
        EventHub(
            catalog: catalog, journal: journal, ignored: ignored, visibility: visibility, reads: { NoDerivationReads(account: $0) }, keys: FixedKeys(),
            time: time.timeSource)
    }
}

/// The new display names the rename probe reads, by event: the test writes one before appending its arrival, standing in
/// for the store read a real `display_name_changed` makes.
final class ProbeNames: Sendable {
    /// The shared table.
    static let shared = ProbeNames()
    /// The names by event ID.
    private let names = Mutex<[String: Int64]>([:])

    /// `event` set the display name numbered `name`.
    func set(_ event: EventId, name: Int64) {
        names.withLock { $0[event.rawValue] = name }
    }

    /// The name `event` set.
    func name(of event: EventId) -> Int64? {
        names.withLock { $0[event.rawValue] }
    }
}

/// A probe `display_name_changed` kind (8.3): an `m.room.member` display name change, folded by person and new name.
enum ProbeRename: AccessEventKind {
    /// The payload.
    struct Payload: ToolOutput {
        /// Who renamed.
        let person: UserId
        /// The new name's number.
        let newName: Int64
        /// How many conversations the folded event covers.
        let conversationsAffected: Int64
        /// The shape.
        static let shape = ObjectShape(
            Payload.init(person:newName:conversationsAffected:), Field("person", \.person, doc: "Who renamed."),
            Field("new_name", \.newName, doc: "The new name's number."),
            Field("conversations_affected", \.conversationsAffected, doc: "How many conversations the event covers."))
    }

    static let name: EventKindName = "display_name_changed"
    static let summary: StaticString = "A rename."
    static let refines: EventKindName? = nil
    static let arrivals = ArrivalFilter.roomEvent(["m.room.member"], .memberChange([.displayName]))
    static let changesConversationList = false
    static let folding = EventFolding<Payload>.byKey(
        key: { EventFoldKey($0.person.rawValue, String($0.newName)) },
        counted: { payload, count in Payload(person: payload.person, newName: payload.newName, conversationsAffected: Int64(count)) })

    /// The sender's rename to the name the test set for the event.
    static func derive(_ arrival: JournalArrival, _ reads: any DerivationReads) async throws(ToolError) -> Payload? {
        guard let sender = arrival.sender, let event = arrival.event, let newName = ProbeNames.shared.name(of: event) else {
            return nil
        }
        return Payload(person: sender, newName: newName, conversationsAffected: 1)
    }

    /// Nothing.
    static func touches(_ payload: Payload, arrival: JournalArrival, account: UserId) -> [ResourceURI] {
        []
    }

    /// Never pushed.
    static func channelLine(_ payload: Payload, arrival: JournalArrival, account: OwnIdentifier?, reads: any DerivationReads) async -> ChannelLine? {
        nil
    }
}

/// A probe `membership_changed` kind (8.3): an `m.room.member` membership change, disjoint from the rename probe.
enum ProbeMembership: AccessEventKind {
    /// The payload.
    typealias Payload = ProbeMessage.Payload

    static let name: EventKindName = "membership_changed"
    static let summary: StaticString = "A membership change."
    static let refines: EventKindName? = nil
    static let arrivals = ArrivalFilter.roomEvent(["m.room.member"], .memberChange([.membership]))
    static let changesConversationList = false

    /// Every arrival.
    static func derive(_ arrival: JournalArrival, _ reads: any DerivationReads) async throws(ToolError) -> Payload? {
        Payload(seq: arrival.seq)
    }

    /// Nothing.
    static func touches(_ payload: Payload, arrival: JournalArrival, account: UserId) -> [ResourceURI] {
        []
    }

    /// Never pushed.
    static func channelLine(_ payload: Payload, arrival: JournalArrival, account: OwnIdentifier?, reads: any DerivationReads) async -> ChannelLine? {
        nil
    }
}

/// A probe kind over to-device events, disjoint from every room-event kind.
enum ProbeToDevice: AccessEventKind {
    /// The payload.
    typealias Payload = ProbeMessage.Payload

    static let name: EventKindName = "device_message"
    static let summary: StaticString = "A to-device message."
    static let refines: EventKindName? = nil
    static let arrivals = ArrivalFilter.toDevice(["m.room_key_request"])
    static let changesConversationList = false

    /// Every arrival.
    static func derive(_ arrival: JournalArrival, _ reads: any DerivationReads) async throws(ToolError) -> Payload? {
        Payload(seq: arrival.seq)
    }

    /// Nothing.
    static func touches(_ payload: Payload, arrival: JournalArrival, account: UserId) -> [ResourceURI] {
        []
    }

    /// Never pushed.
    static func channelLine(_ payload: Payload, arrival: JournalArrival, account: OwnIdentifier?, reads: any DerivationReads) async -> ChannelLine? {
        nil
    }
}

/// A SplitMix64 source, so the random-arrival test draws the same arrivals on every run.
struct SplitMix: RandomNumberGenerator {
    /// The position.
    private var state: UInt64

    /// A source at the start of `seed`'s sequence.
    init(seed: UInt64) {
        state = seed
    }

    /// The next 64 bits.
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}

/// A probe kind refining `membership_changed`: a membership change in a direct chat. Its filter overlaps only the kind
/// it refines.
enum ProbeDirectMembership: AccessEventKind {
    /// The payload.
    typealias Payload = ProbeMessage.Payload

    static let name: EventKindName = "direct_membership_changed"
    static let summary: StaticString = "A membership change in a direct chat."
    static let refines: EventKindName? = "membership_changed"
    static let arrivals = ArrivalFilter.roomEvent(["m.room.member"], .memberChange([.membership]))
    static let changesConversationList = false

    /// A change flagged direct.
    static func derive(_ arrival: JournalArrival, _ reads: any DerivationReads) async throws(ToolError) -> Payload? {
        arrival.flags.contains(.direct) ? Payload(seq: arrival.seq) : nil
    }

    /// Nothing.
    static func touches(_ payload: Payload, arrival: JournalArrival, account: UserId) -> [ResourceURI] {
        []
    }

    /// Never pushed.
    static func channelLine(_ payload: Payload, arrival: JournalArrival, account: OwnIdentifier?, reads: any DerivationReads) async -> ChannelLine? {
        nil
    }
}
