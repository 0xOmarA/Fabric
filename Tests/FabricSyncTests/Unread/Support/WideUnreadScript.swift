import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestTime
import FabricWork
import Foundation

/// A wide random history of one room, each batch settled as the app settles one (`UnreadFixture.settledSync`), so
/// deletions and edits take effect as they do in the app. Beyond `UnreadScript`'s inputs it deletes events (in a later
/// sync, in the same batch, before their target in the batch, a thread's root, a reply, a mention), edits messages to
/// add or drop a mention, mentions the account in threads, sends replies whose thread relation is broken (an unknown
/// root, a reply as root), sends activity lines and a room upgrade, names events the Mac does not hold yet in receipts,
/// marks the room unread and clears it, ignores Alice (never again: un-ignoring enqueues room refreshes the counts
/// fixture registers no kind for), leaves and rejoins, fills gaps with settled pages, and
/// now and then reads everything. A failing case reproduces from its seed; `trace` says what each step did.
struct WideUnreadScript {
    /// The room.
    static let room = try! RoomId("!wide:example.org")

    /// The store.
    let fixture: UnreadFixture
    /// The generator.
    private var random: SplitMix64
    /// The server's timeline, oldest first.
    private(set) var server: [WideEvent] = []
    /// Indexes of `server` the store holds.
    private(set) var delivered = Set<Int>()
    /// Index ranges the store has a gap for.
    private var gaps: [Range<Int>] = []
    /// Encrypted events decrypted.
    private var decrypted = Set<Int>()
    /// The server index the last sync reached.
    private var synced = 0
    /// Whether the account is in the room.
    private(set) var joined = true
    /// Whether the account ignores Alice.
    private var aliceIgnored = false
    /// Whether the room is marked unread.
    private var marked = false
    /// What each step did.
    private(set) var trace: [String] = []
    /// What each step wrote, in order: the history `WideReplay` replays and shrinks.
    private(set) var ops: [WideOp] = []

    /// A script over a fresh store, its room joined and a first batch synced.
    static func start(seed: UInt64) async throws -> WideUnreadScript {
        let fixture = try await UnreadFixture.make()
        try await fixture.join(room)
        var script = WideUnreadScript(fixture: fixture, random: SplitMix64(seed: seed))
        try await script.sync()
        return script
    }

    /// A script from its parts.
    private init(fixture: UnreadFixture, random: SplitMix64) {
        self.fixture = fixture
        self.random = random
    }

    /// Runs one random step; returns whether it read everything (an own receipt at the newest event the Mac holds).
    mutating func step() async throws -> Bool {
        guard joined else {
            try await perform(.rejoin)
            joined = true
            trace.append("rejoin")
            return false
        }
        switch random.below(100) {
        case 0..<44: try await sync()
        case 44..<54: try await ownReceipt()
        case 54..<58: try await receiptAhead()
        case 58..<62: try await othersReceipt()
        case 62..<69: try await fillGap()
        case 69..<72: try await decrypt()
        case 72..<76: try await markUnread()
        case 76..<80 where !aliceIgnored: try await ignoreAlice()
        case 80..<83: try await leave()
        default:
            return try await readEverything()
        }
        return false
    }

    /// Writes `op` and records it.
    private mutating func perform(_ op: WideOp) async throws {
        ops.append(op)
        try await op.apply(to: fixture, room: Self.room)
    }

    // MARK: - Events

    /// Appends an event to the server's timeline.
    @discardableResult
    private mutating func add(_ kind: WideKind, sender: WideSender, type: String, stateKey: String? = nil, content: String) -> Int {
        let index = server.count
        let wire = UnreadEvent(id: try! EventId("$w\(index)"), sender: sender.user, type: type, stateKey: stateKey, content: content)
        server.append(WideEvent(index: index, kind: kind, sender: sender, wire: wire))
        return index
    }

    /// The event ID of `index`.
    static func id(_ index: Int) -> String {
        "$w\(index)"
    }

    /// A text message's content, mentioning the account when `mentions`, in the thread of `root` when given.
    static func text(_ body: String, mentions: Bool, root: String? = nil) -> String {
        let mention = mentions ? #","m.mentions":{"user_ids":["@me:example.org"]}"# : ""
        let thread = root.map { #","m.relates_to":{"rel_type":"m.thread","event_id":"\#($0)"}"# } ?? ""
        return #"{"msgtype":"m.text","body":"\#(body)"\#(mention)\#(thread)}"#
    }

    /// Events of the main timeline a thread can hang from: plain messages.
    private var roots: [Int] {
        server.filter { $0.kind == .message || $0.kind == .mention }.map(\.index)
    }

    /// Alice's messages an edit can change.
    private var editable: [Int] {
        server.filter { $0.sender == .alice && ($0.kind == .message || $0.kind == .mention || $0.kind == .threadReply) }.map(\.index)
    }

    /// Events a deletion can take: anything that is not a deletion, a state event or an edit.
    private var deletable: [Int] {
        server.filter { $0.kind.deletable }.map(\.index)
    }

    /// One or two new server events.
    private mutating func appendEvents() {
        let roots = roots
        switch random.below(100) {
        case 0..<22:
            add(.message, sender: .alice, type: "m.room.message", content: Self.text("hello", mentions: false))
        case 22..<30:
            add(.mention, sender: .alice, type: "m.room.message", content: Self.text("look here", mentions: true))
        case 30..<33:
            add(.other, sender: .alice, type: "m.room.message", content: #"{"msgtype":"m.notice","body":"bot says"}"#)
        case 33..<37 where !server.isEmpty:
            let target = Self.id(random.below(server.count))
            add(.other, sender: .alice, type: "m.reaction", content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"\#(target)","key":"+1"}}"#)
        case 37..<45:
            add(.message, sender: .me, type: "m.room.message", content: Self.text("mine", mentions: false))
        case 45..<49:
            add(.encrypted, sender: .alice, type: "m.room.encrypted", content: #"{"algorithm":"m.megolm.v1.aes-sha2","ciphertext":"AAAA","session_id":"s1","sender_key":"k","device_id":"D"}"#)
        case 49..<61 where !roots.isEmpty:
            let root = Self.id(roots[random.below(roots.count)])
            let mentions = random.chance(30)
            add(.threadReply, sender: .alice, type: "m.room.message", content: Self.text("in thread", mentions: mentions, root: root))
        case 61..<66 where !roots.isEmpty:
            add(.threadReply, sender: .me, type: "m.room.message", content: Self.text("my reply", mentions: false, root: Self.id(roots[random.below(roots.count)])))
        case 66..<68:
            add(.threadReply, sender: .alice, type: "m.room.message", content: Self.text("lost", mentions: random.chance(50), root: "$nowhere"))
        case 68..<70:
            let replies = server.filter { $0.kind == .threadReply }.map(\.index)
            if let reply = replies.isEmpty ? nil : replies[random.below(replies.count)] {
                add(.threadReply, sender: .alice, type: "m.room.message", content: Self.text("nested", mentions: random.chance(50), root: Self.id(reply)))
            } else {
                add(.message, sender: .alice, type: "m.room.message", content: Self.text("hello", mentions: false))
            }
        case 70..<75:
            appendActivityLine()
        case 75..<80 where !editable.isEmpty:
            let target = editable[random.below(editable.count)]
            let mentions = random.chance(50)
            let new = Self.text("fixed", mentions: mentions)
            let top = mentions ? #","m.mentions":{"user_ids":["@me:example.org"]}"# : ""
            add(
                .edit, sender: .alice, type: "m.room.message",
                content: #"{"msgtype":"m.text","body":"* fixed","m.new_content":\#(new)\#(top),"m.relates_to":{"rel_type":"m.replace","event_id":"\#(Self.id(target))"}}"#)
        case 80..<92 where !deletable.isEmpty:
            let target = deletable[random.below(deletable.count)]
            addDeletion(of: target)
        case 92..<96:
            // The deletion first, its target right after it in the same batch.
            let target = server.count + 1
            add(.deletion, sender: .alice, type: "m.room.redaction", content: #"{"redacts":"\#(Self.id(target))"}"#)
            add(.mention, sender: .alice, type: "m.room.message", content: Self.text("gone", mentions: true))
        case 96..<98:
            add(.other, sender: .alice, type: "m.room.tombstone", stateKey: "", content: #"{"body":"moved","replacement_room":"!next:example.org"}"#)
        default:
            add(.message, sender: .alice, type: "m.room.message", content: Self.text("hello", mentions: false))
        }
    }

    /// A deletion of `target` by its sender.
    private mutating func addDeletion(of target: Int) {
        add(.deletion, sender: server[target].sender, type: "m.room.redaction", content: #"{"redacts":"\#(Self.id(target))"}"#)
    }

    /// An activity line: Bob joining or leaving, a name, pins or a topic, or an event this app cannot show.
    private mutating func appendActivityLine() {
        let bob = UnreadFixture.bob.rawValue
        switch random.below(6) {
        case 0:
            add(.other, sender: .bob, type: "m.room.member", stateKey: bob, content: #"{"membership":"join","displayname":"Bob"}"#)
        case 1:
            add(.other, sender: .bob, type: "m.room.member", stateKey: bob, content: #"{"membership":"leave"}"#)
        case 2:
            add(.other, sender: .alice, type: "m.room.name", stateKey: "", content: #"{"name":"Renamed"}"#)
        case 3:
            add(.other, sender: .alice, type: "m.room.pinned_events", stateKey: "", content: #"{"pinned":[]}"#)
        case 4:
            add(.other, sender: .alice, type: "m.room.topic", stateKey: "", content: #"{"topic":"new"}"#)
        default:
            add(.other, sender: .alice, type: "org.example.custom", content: #"{"body":"something new"}"#)
        }
    }

    // MARK: - Steps

    /// New server events, delivered whole or as a limited batch that leaves a gap, and settled.
    private mutating func sync() async throws {
        for _ in 0..<(1 + random.below(3)) {
            appendEvents()
        }
        let head = server.count
        let first = synced
        let count = head - first
        guard count > 0 else {
            return
        }
        let limited = synced > 0 && count >= 2 && random.chance(20)
        let deliveredRange = limited ? (head - 1 - random.below(count - 1))..<head : first..<head
        let edges: SyncTimelineEdges =
            switch (synced, limited) {
            case (0, _): try UnreadEdges.first()
            case (_, true): try UnreadEdges.next(since: synced, limit: deliveredRange.count, limited: .limited, prevBatch: deliveredRange.lowerBound)
            case (_, false): try UnreadEdges.next(since: synced, limit: 20)
            }
        try await perform(.sync(deliveredRange.map { server[$0].wire }, edges))
        if limited, first < deliveredRange.lowerBound {
            gaps.append(first..<deliveredRange.lowerBound)
        }
        delivered.formUnion(deliveredRange)
        synced = head
        trace.append("sync \(limited ? "limited " : "")\(deliveredRange.map(\.description).joined(separator: ",")): \(deliveredRange.map { server[$0].summary }.joined(separator: "; "))")
    }

    /// An own receipt, unthreaded, `main` or in a thread, public or private, often at a recent event, sometimes at one
    /// still in a gap.
    private mutating func ownReceipt() async throws {
        guard !server.isEmpty else {
            return
        }
        let index = randomIndex()
        let threadRoots = Set(server.compactMap(\.root)).sorted()
        let thread: ReceiptThreadText
        switch random.below(10) {
        case 0..<5: thread = .unthreaded
        case 5..<7: thread = .main
        default: thread = threadRoots.isEmpty ? .unthreaded : .thread(try EventId(threadRoots[random.below(threadRoots.count)]))
        }
        let type = random.chance(50) ? "m.read" : "m.read.private"
        try await perform(.receipt(UnreadFixture.me, server[index].wire.id, type, thread))
        trace.append("own \(type) \(thread) at \(index)")
    }

    /// An own receipt at an event the Mac does not hold yet: the next sync brings it.
    private mutating func receiptAhead() async throws {
        let index = add(.message, sender: .alice, type: "m.room.message", content: Self.text("ahead", mentions: random.chance(30)))
        try await perform(.receipt(UnreadFixture.me, server[index].wire.id, "m.read", .unthreaded))
        trace.append("own m.read ahead at \(index)")
    }

    /// Bob's receipt, which never changes counts.
    private mutating func othersReceipt() async throws {
        guard !server.isEmpty else {
            return
        }
        let index = randomIndex()
        try await perform(.receipt(UnreadFixture.bob, server[index].wire.id, "m.read", .unthreaded))
        trace.append("bob's receipt at \(index)")
    }

    /// Fills the oldest gap with one settled page.
    private mutating func fillGap() async throws {
        guard let oldest = gaps.min(by: { $0.lowerBound < $1.lowerBound }) else {
            return
        }
        try await perform(.page(oldest.map { server[$0].wire }))
        gaps.removeAll { $0 == oldest }
        delivered.formUnion(oldest)
        trace.append("page \(oldest.map(\.description).joined(separator: ","))")
    }

    /// Decrypts a delivered encrypted event as a message, which mentions the account half the time.
    private mutating func decrypt() async throws {
        let candidates = server.filter { $0.kind == .encrypted && delivered.contains($0.index) && !decrypted.contains($0.index) }
        guard !candidates.isEmpty else {
            return
        }
        let event = candidates[random.below(candidates.count)]
        let mentions = random.chance(50)
        try await perform(.decrypt(event.wire.id, Self.text("secret", mentions: mentions)))
        decrypted.insert(event.index)
        trace.append("decrypt \(event.index)\(mentions ? " mentioning" : "")")
    }

    /// Marks the room unread, or clears the mark.
    private mutating func markUnread() async throws {
        marked.toggle()
        try await perform(.markUnread(marked))
        trace.append("marked unread \(marked)")
    }

    /// Ignores Alice, or stops ignoring her, through the sync pipeline's write of global account data.
    private mutating func ignoreAlice() async throws {
        aliceIgnored.toggle()
        try await perform(.ignoreAlice(aliceIgnored))
        trace.append("alice ignored \(aliceIgnored)")
    }

    /// Leaves the room; the next step rejoins it.
    private mutating func leave() async throws {
        try await perform(.leave)
        joined = false
        trace.append("leave")
    }

    /// Reads everything: an own public unthreaded receipt at the newest event the Mac holds.
    private mutating func readEverything() async throws -> Bool {
        guard let newest = delivered.max() else {
            return false
        }
        try await perform(.receipt(UnreadFixture.me, server[newest].wire.id, "m.read", .unthreaded))
        trace.append("read everything at \(newest)")
        return true
    }

    /// A server index, mostly among the newest five.
    private mutating func randomIndex() -> Int {
        let count = server.count
        return random.chance(70) ? max(0, count - 1 - random.below(min(5, count))) : random.below(count)
    }
}

/// Who sent a scripted event.
enum WideSender: Sendable, Equatable {
    /// The account.
    case me
    /// Alice.
    case alice
    /// Bob.
    case bob

    /// The user.
    var user: UserId {
        switch self {
        case .me: UnreadFixture.me
        case .alice: UnreadFixture.alice
        case .bob: UnreadFixture.bob
        }
    }
}

/// What a scripted event is, as far as the script picks targets by it.
enum WideKind: Sendable, Equatable {
    /// A plain message, a thread's possible root.
    case message
    /// A message mentioning the account, a thread's possible root.
    case mention
    /// A thread reply (its relation may be broken).
    case threadReply
    /// An encrypted message.
    case encrypted
    /// An edit.
    case edit
    /// A deletion.
    case deletion
    /// Anything else: notices, reactions, activity lines, a tombstone.
    case other

    /// Whether a deletion may take it.
    var deletable: Bool {
        switch self {
        case .message, .mention, .threadReply, .encrypted: true
        case .edit, .deletion, .other: false
        }
    }
}

/// One scripted event.
struct WideEvent: Sendable {
    /// Its index.
    let index: Int
    /// What it is.
    let kind: WideKind
    /// Who sent it.
    let sender: WideSender
    /// The event as the server sends it.
    let wire: UnreadEvent

    /// The thread root it names, for thread replies.
    var root: String? {
        guard kind == .threadReply, let range = wire.content.range(of: #""rel_type":"m.thread","event_id":""#) else {
            return nil
        }
        let rest = wire.content[range.upperBound...]
        return rest.firstIndex(of: "\"").map { String(rest[..<$0]) }
    }

    /// A short description for the trace.
    var summary: String {
        "\(index) \(sender) \(wire.type) \(wire.content.prefix(90))"
    }
}

/// One write of a wide history, concrete enough to replay without the generator.
enum WideOp: Sendable, CustomStringConvertible {
    /// A settled sync batch.
    case sync([UnreadEvent], SyncTimelineEdges)
    /// A settled page filling the oldest gap.
    case page([UnreadEvent])
    /// A receipt: its user, event, type and thread.
    case receipt(UserId, EventId, String, ReceiptThreadText)
    /// A decryption of an event as a message with this content.
    case decrypt(EventId, String)
    /// The room marked unread, or the mark cleared.
    case markUnread(Bool)
    /// Alice ignored, or no longer.
    case ignoreAlice(Bool)
    /// The account leaves.
    case leave
    /// The account rejoins.
    case rejoin

    /// Applies the write to `fixture`'s `room`.
    func apply(to fixture: UnreadFixture, room: RoomId) async throws {
        switch self {
        case .sync(let events, let edges):
            try await fixture.settledSync(room, events, edges: edges)
        case .page(let events):
            try await fixture.settledPage(room, with: events)
        case .receipt(let user, let event, let type, let thread):
            try await fixture.receipt(room, from: user, at: event, type: type, thread: thread)
        case .decrypt(let event, let content):
            try await fixture.decrypt(event, in: room, type: "m.room.message", content: content)
        case .markUnread(let marked):
            try await fixture.setRoomAccountData(room, type: "m.marked_unread", content: #"{"unread":\#(marked)}"#)
        case .ignoreAlice(let ignored):
            let listed = ignored ? #""@alice:example.org":{}"# : ""
            let event = Decoded<AccountDataEvent>.decode(
                from: try JSONDocument.parse(Array(#"{"type":"m.ignored_user_list","content":{"ignored_users":{\#(listed)}}}"#.utf8)).root)
            try await fixture.write { txn throws(StoreFailure) in
                try GlobalAccountData.write([event], creator: IntentCreator(kinds: IntentKindRegistry()), trace: TraceID.random(), in: &txn)
            }
        case .leave:
            try await fixture.applyOwnMembership(.left, room: room)
        case .rejoin:
            try await fixture.applyOwnMembership(.joined, room: room)
        }
    }

    /// An event for a report: its ID, sender, type, state key and content.
    static func describe(_ event: UnreadEvent) -> String {
        "\(event.id.rawValue) \(event.sender.rawValue) \(event.type)\(event.stateKey.map { " [\($0)]" } ?? "") \(event.content)"
    }

    /// The write, for a report.
    var description: String {
        switch self {
        case .sync(let events, let edges): "sync(\(edges) \(events.map(Self.describe).joined(separator: ", ")))"
        case .page(let events): "page(\(events.map(Self.describe).joined(separator: ", ")))"
        case .receipt(let user, let event, let type, let thread): "receipt(\(user.rawValue) \(type) \(thread) at \(event.rawValue))"
        case .decrypt(let event, let content): "decrypt(\(event.rawValue) \(content.contains("m.mentions") ? "mentioning" : ""))"
        case .markUnread(let marked): "markUnread(\(marked))"
        case .ignoreAlice(let ignored): "ignoreAlice(\(ignored))"
        case .leave: "leave"
        case .rejoin: "rejoin"
        }
    }
}

/// Replays and shrinks a wide history's writes.
enum WideReplay {
    /// The first write after which the stored counts differ from a recount, replaying `ops` on a fresh store; nil
    /// when none does or when the writes no longer apply (a page with no gap left to fill).
    static func firstMismatch(_ ops: [WideOp]) async -> Int? {
        do {
            let fixture = try await UnreadFixture.make()
            try await fixture.join(WideUnreadScript.room)
            var joined = true
            for (index, op) in ops.enumerated() {
                try await op.apply(to: fixture, room: WideUnreadScript.room)
                switch op {
                case .leave: joined = false
                case .rejoin: joined = true
                default: break
                }
                if joined, try await !fixture.auditMatches(WideUnreadScript.room) {
                    return index
                }
            }
            return nil
        } catch {
            return nil
        }
    }

    /// The fewest writes, found greedily, that still end in a mismatch: the writes after the first mismatch go, then
    /// each write in turn while the mismatch remains, then each event inside each sync and page.
    static func shrink(_ ops: [WideOp]) async -> [WideOp] {
        guard let first = await firstMismatch(ops) else {
            return ops
        }
        var kept = Array(ops.prefix(first + 1))
        var index = kept.count - 1
        while index >= 0 {
            var candidate = kept
            candidate.remove(at: index)
            if await firstMismatch(candidate) != nil {
                kept = candidate
            }
            index -= 1
        }
        for opIndex in kept.indices.reversed() {
            var events: [UnreadEvent]
            switch kept[opIndex] {
            case .sync(let all, _), .page(let all): events = all
            default: continue
            }
            var eventIndex = events.count - 1
            while eventIndex >= 0, events.count > 1 {
                var fewer = events
                fewer.remove(at: eventIndex)
                var candidate = kept
                switch kept[opIndex] {
                case .sync(_, let edges): candidate[opIndex] = .sync(fewer, edges)
                default: candidate[opIndex] = .page(fewer)
                }
                if await firstMismatch(candidate) != nil {
                    kept = candidate
                    events = fewer
                }
                eventIndex -= 1
            }
        }
        return kept
    }
}
