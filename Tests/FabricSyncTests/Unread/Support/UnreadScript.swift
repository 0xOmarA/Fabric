import FabricCore
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestTime

/// A random history of one room driven through the store and the ground-truth model side by side: sync
/// batches (some limited, leaving gaps), gap fills, the account's receipts (some naming events still in a
/// gap), other users' receipts and late decryptions. A failing case reproduces from its seed.
struct UnreadScript {
    /// The room.
    static let room = try! RoomId("!scripted:example.org")

    /// The store.
    let fixture: UnreadFixture
    /// The ground truth.
    private(set) var model = UnreadModel()
    /// The generator.
    private var random: SplitMix64
    /// The server index the last sync reached.
    private var synced = 0

    /// A script over a fresh store, its room joined.
    static func start(seed: UInt64) async throws -> UnreadScript {
        let fixture = try await UnreadFixture.make()
        try await fixture.join(room)
        var script = UnreadScript(fixture: fixture, random: SplitMix64(seed: seed))
        try await script.sync()
        return script
    }

    /// A script from its parts.
    private init(fixture: UnreadFixture, random: SplitMix64) {
        self.fixture = fixture
        self.random = random
    }

    /// Runs one random step.
    mutating func step() async throws {
        switch random.below(100) {
        case 0..<50: try await sync()
        case 50..<68: try await ownReceipt()
        case 68..<78: try await othersReceipt()
        case 78..<89: try await fillGap()
        default: try await decrypt()
        }
    }

    /// The thread roots of the server's history, by index.
    var threadRoots: [Int] {
        Set(model.server.compactMap { if case .thread(let root) = $0.scope { root } else { nil } }).sorted()
    }

    /// One read of what a step compares: the counts, the main-sequence keys of `keyed`, the thread roots and the read
    /// positions, and the audit (one reader transaction per step, whatever the history's length).
    func snapshot(keyed: [EventId] = []) async throws -> UnreadSnapshot {
        try await fixture.snapshot(Self.room, events: keyed, threadRoots: threadRoots.map { try EventId("$e\($0)") })
    }

    /// The counts of `snapshot`, as shapes keyed like the model's.
    func storedShapes(_ snapshot: UnreadSnapshot) throws -> ShapeSet {
        guard case .counted(let counts) = snapshot.counts else {
            throw UnreadFixtureError.notCounted
        }
        var threads: [Int: CountShape] = [:]
        for root in threadRoots {
            guard let nid = snapshot.rootNids[try EventId("$e\(root)")], let thread = counts.threads[nid] else {
                continue
            }
            threads[root] = CountShape(thread)
        }
        return ShapeSet(total: CountShape(counts.total), main: CountShape(counts.main), threads: threads, threadCount: counts.threads.count)
    }

    /// The counts the model expects, as shapes.
    func expectedShapes() -> ShapeSet {
        let expected = model.expected()
        // The room's total: the main timeline and, of every thread, the replies that mention the user (R18, as Slack counts
        // a channel): a plain reply counts in no total, followed or not.
        let total = expected.threads.values.filter { $0.highlight > 0 }.map(\.mentionsOnly).reduce(expected.main) { $0.adding($1) }
        return ShapeSet(
            total: total.shape, main: expected.main.shape, threads: expected.threads.mapValues(\.shape), threadCount: expected.threads.count)
    }

    /// New server events, delivered whole or as a limited batch that leaves a gap.
    private mutating func sync() async throws {
        let count = 1 + random.below(4)
        let indexes = (0..<count).map { _ in model.append(nextKind()) }
        let head = model.server.count
        let first = indexes.first ?? head
        let limited = synced > 0 && count >= 2 && random.chance(25)
        let delivered = limited ? (head - 1 - random.below(count - 1))..<head : first..<head
        let events = delivered.map { model.server[$0].wire }
        let edges: SyncTimelineEdges =
            switch (synced, limited) {
            case (0, _): try UnreadEdges.first()
            case (_, true): try UnreadEdges.next(since: synced, limit: delivered.count, limited: .limited, prevBatch: delivered.lowerBound)
            case (_, false): try UnreadEdges.next(since: synced, limit: 20)
            }
        try await fixture.sync(Self.room, events, edges: edges)
        if limited {
            model.openGap(synced..<delivered.lowerBound)
        }
        model.deliver(delivered)
        synced = head
    }

    /// The kind of the next server event.
    private mutating func nextKind() -> ModelKind {
        let roots = model.server.filter { $0.kind == .message }.map(\.index)
        switch random.below(100) {
        case 0..<34: return .message
        case 34..<44: return .mention
        case 44..<52: return .notice
        case 52..<60: return model.server.isEmpty ? .message : .reaction(random.below(model.server.count))
        case 60..<64: return .topic
        case 64..<73: return .ownMessage
        case 73..<80: return .encrypted
        case 80..<95: return roots.isEmpty ? .message : .threadReply(root: roots[random.below(roots.count)])
        default: return roots.isEmpty ? .ownMessage : .ownThreadReply(root: roots[random.below(roots.count)])
        }
    }

    /// An own receipt, often at a recent event, sometimes at one still in a gap.
    private mutating func ownReceipt() async throws {
        let index = randomIndex()
        let roots = model.server.compactMap { if case .thread(let root) = $0.scope { root } else { nil } }
        let key: ModelReceiptKey =
            switch random.below(10) {
            case 0..<6: .unthreaded
            case 6..<8: .main
            default: roots.isEmpty ? .unthreaded : .thread(roots[random.below(roots.count)])
            }
        let thread: ReceiptThreadText =
            switch key {
            case .unthreaded: .unthreaded
            case .main: .main
            case .thread(let root): .thread(try EventId("$e\(root)"))
            }
        let type = random.chance(50) ? "m.read" : "m.read.private"
        try await fixture.receipt(Self.room, from: UnreadFixture.me, at: model.server[index].id, type: type, thread: thread)
        model.receipt(key, at: index)
    }

    /// Another user's receipt, which never changes counts.
    private mutating func othersReceipt() async throws {
        let index = randomIndex()
        try await fixture.receipt(Self.room, from: UnreadFixture.bob, at: model.server[index].id)
    }

    /// Fills the oldest gap with one page.
    private mutating func fillGap() async throws {
        guard let range = model.gaps.min(by: { $0.lowerBound < $1.lowerBound }) else {
            return
        }
        try await fixture.fillGap(Self.room, with: range.map { model.server[$0].wire })
        _ = model.fillOldestGap()
    }

    /// Decrypts a delivered encrypted event.
    private mutating func decrypt() async throws {
        let candidates = model.server.filter { $0.kind == .encrypted && model.delivered.contains($0.index) && !model.decrypted.contains($0.index) }
        guard !candidates.isEmpty else {
            return
        }
        let event = candidates[random.below(candidates.count)]
        try await fixture.decrypt(event.id, in: Self.room, type: "m.room.message", content: #"{"msgtype":"m.text","body":"secret"}"#)
        model.decrypt(event.index)
    }

    /// A server index, mostly among the newest five.
    private mutating func randomIndex() -> Int {
        let count = model.server.count
        return random.chance(70) ? max(0, count - 1 - random.below(min(5, count))) : random.below(count)
    }
}

/// The counts of a room as comparable shapes.
struct ShapeSet: Sendable, Equatable {
    /// The total.
    let total: CountShape
    /// The main timeline.
    let main: CountShape
    /// Threads by root index.
    let threads: [Int: CountShape]
    /// How many threads report counts.
    let threadCount: Int
}

/// One scope's counts with the kinds of its causes (gap IDs are the store's, the model knows only that a gap
/// exists).
struct CountShape: Sendable, Equatable {
    /// Counted events.
    let unread: Int
    /// Those that notify.
    let notify: Int
    /// Those that highlight.
    let highlight: Int
    /// Exact, or a lower bound with its causes.
    let certainty: CertaintyShape

    /// A shape from its parts.
    init(unread: Int, notify: Int, highlight: Int, certainty: CertaintyShape) {
        self.unread = unread
        self.notify = notify
        self.highlight = highlight
        self.certainty = certainty
    }

    /// The shape of stored counts.
    init(_ counts: ScopeCounts) {
        unread = counts.unread.value
        notify = counts.notify.value
        highlight = counts.highlight.value
        switch counts.unread {
        case .exact: certainty = .exact
        case .atLeast(_, let uncertainty):
            certainty = .atLeast(
                Set(uncertainty.causes.map { cause in
                    switch cause {
                    case .gap: CauseShape.gap
                    case .ownReceiptUnknown: .ownReceiptUnknown
                    case .undecryptable(let count): .undecryptable(count)
                    case .rulesChanged: .rulesChanged
                    }
                }))
        }
    }
}

/// Exact or a lower bound.
enum CertaintyShape: Sendable, Equatable {
    /// Exact.
    case exact
    /// A lower bound with these causes.
    case atLeast(Set<CauseShape>)
}

/// A cause without its gap ID.
enum CauseShape: Sendable, Hashable {
    /// A gap.
    case gap
    /// The own receipt is not loaded.
    case ownReceiptUnknown
    /// Undecryptable events.
    case undecryptable(Int)
    /// Rules changed.
    case rulesChanged
}
