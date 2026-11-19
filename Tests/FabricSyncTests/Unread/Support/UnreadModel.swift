import FabricCore
import FabricStore
import FabricSync

/// The ground truth of a scripted room (DC 20.2 "Unread counts: test-script ground truth"): the server's whole
/// timeline as the script built it, which events the store has received, the account's receipts and which
/// encrypted events have been decrypted, and the counts the spec's rules give for that history.
///
/// It is written from the rules, not from the projection: read positions are the greatest resolved receipt,
/// own message and nothing else (the account's join is state only here); an event counts when someone else
/// sent a message, a mention, a notice or an encrypted event after the position in its timeline; messages,
/// mentions and encrypted events notify in this two-member room, notices do not, and only mentions highlight.
struct UnreadModel {
    /// The server's timeline, oldest first.
    private(set) var server: [ModelEvent] = []
    /// Indexes of `server` the store holds.
    private(set) var delivered = Set<Int>()
    /// Index ranges the store has a gap for, as `lowerBound..<upperBound`.
    private(set) var gaps: [Range<Int>] = []
    /// Every index each own receipt key has named, in order.
    private(set) var receipts: [ModelReceiptKey: [Int]] = [:]
    /// Encrypted events whose payload is known.
    private(set) var decrypted = Set<Int>()

    /// Appends an event to the server's timeline and returns its index.
    mutating func append(_ kind: ModelKind) -> Int {
        let index = server.count
        server.append(ModelEvent(index: index, kind: kind))
        return index
    }

    /// Records that the store received `indexes`.
    mutating func deliver(_ indexes: Range<Int>) {
        delivered.formUnion(indexes)
    }

    /// Records a gap the store holds.
    mutating func openGap(_ range: Range<Int>) {
        guard !range.isEmpty else {
            return
        }
        gaps.append(range)
    }

    /// Records that the oldest gap was filled.
    mutating func fillOldestGap() -> Range<Int>? {
        guard let oldest = gaps.min(by: { $0.lowerBound < $1.lowerBound }) else {
            return nil
        }
        gaps.removeAll { $0 == oldest }
        delivered.formUnion(oldest)
        return oldest
    }

    /// Records an own receipt naming `index`.
    mutating func receipt(_ key: ModelReceiptKey, at index: Int) {
        receipts[key, default: []].append(index)
    }

    /// Records a decryption.
    mutating func decrypt(_ index: Int) {
        decrypted.insert(index)
    }

    /// The expected counts of every scope with something to report.
    func expected() -> ModelCounts {
        let main = tally(.main)
        let threads = Dictionary(uniqueKeysWithValues: threadRoots().map { ($0, tally(.thread($0))) }.filter { !$0.1.isEmpty })
        return ModelCounts(main: main, threads: threads, followed: Set(threadRoots().filter(follows)))
    }

    /// The read position of a scope as an index, nil when no term exists.
    func position(_ scope: ModelScope) -> Int? {
        let receiptTerm = receipts.filter { $0.key.covers(scope) }.values.compactMap { named in named.filter(delivered.contains).max() }.max()
        let ownTerm = server.filter { delivered.contains($0.index) && $0.kind.isOwnMessage && $0.scope == scope }.map(\.index).max()
        return [receiptTerm, ownTerm].compactMap { $0 }.max()
    }

    /// The events of `scope` after its position that count, with their effects.
    func counted(_ scope: ModelScope) -> [ModelEvent] {
        let position = position(scope) ?? -1
        return server.filter { delivered.contains($0.index) && $0.index > position && $0.scope == scope && $0.kind.counts }
    }

    /// Whether `event` notifies, given the decryptions so far.
    func notifies(_ event: ModelEvent) -> Bool {
        switch event.kind {
        case .message, .mention, .encrypted, .threadReply: true
        case .notice, .reaction, .topic, .ownMessage, .ownThreadReply: false
        }
    }

    /// The tally of one scope.
    private func tally(_ scope: ModelScope) -> ModelTally {
        let events = counted(scope)
        let position = position(scope) ?? -1
        return ModelTally(
            unread: events.count, notify: events.filter(notifies).count,
            highlight: events.filter { if case .mention = $0.kind { true } else { false } }.count,
            undecryptable: events.filter { if case .encrypted = $0.kind { !decrypted.contains($0.index) } else { false } }.count,
            gap: gaps.contains { $0.lowerBound > position })
    }

    /// Whether the user follows the thread of `root`: the store holds their root or a reply of theirs in it (the thread
    /// summary's participation; model replies never mention the user).
    private func follows(_ root: Int) -> Bool {
        server.contains { event in
            guard delivered.contains(event.index) else {
                return false
            }
            switch event.kind {
            case .ownThreadReply(let thread): return thread == root
            case .ownMessage: return event.index == root
            case .message, .mention, .notice, .reaction, .topic, .encrypted, .threadReply: return false
            }
        }
    }

    /// Roots of threads that have replies on the server.
    private func threadRoots() -> [Int] {
        Array(Set(server.compactMap { if case .thread(let root) = $0.scope { root } else { nil } })).sorted()
    }
}

/// One event of the scripted server.
struct ModelEvent: Sendable {
    /// Its index in the server's timeline.
    let index: Int
    /// What it is.
    let kind: ModelKind

    /// The event ID.
    var id: EventId { try! EventId("$e\(index)") }

    /// The timeline it belongs to.
    var scope: ModelScope {
        switch kind {
        case .threadReply(let root), .ownThreadReply(let root): .thread(root)
        case .message, .mention, .notice, .reaction, .topic, .ownMessage, .encrypted: .main
        }
    }

    /// The event as the server sends it.
    var wire: UnreadEvent {
        let id = "$e\(index)"
        switch kind {
        case .message: return .message(id)
        case .mention: return .mention(id)
        case .notice: return .notice(id)
        case .reaction(let target): return .reaction(id, to: try! EventId("$e\(target)"))
        case .topic: return .topic(id)
        case .ownMessage: return .message(id, from: UnreadFixture.me)
        case .encrypted: return .encrypted(id)
        case .threadReply(let root): return .threadReply(id, root: try! EventId("$e\(root)"))
        case .ownThreadReply(let root): return .threadReply(id, root: try! EventId("$e\(root)"), from: UnreadFixture.me)
        }
    }
}

/// What a scripted event is.
enum ModelKind: Sendable, Equatable {
    /// A message from Alice.
    case message
    /// A message from Alice mentioning the account.
    case mention
    /// A notice from Alice.
    case notice
    /// Alice's reaction to an event.
    case reaction(Int)
    /// A topic change by Alice.
    case topic
    /// The account's own message.
    case ownMessage
    /// An encrypted message from Alice.
    case encrypted
    /// Alice's reply in a thread.
    case threadReply(root: Int)
    /// The account's reply in a thread.
    case ownThreadReply(root: Int)

    /// Whether it counts when after the position.
    var counts: Bool {
        switch self {
        case .message, .mention, .notice, .encrypted, .threadReply: true
        case .reaction, .topic, .ownMessage, .ownThreadReply: false
        }
    }

    /// Whether it is an own message (a read-position term).
    var isOwnMessage: Bool {
        switch self {
        case .ownMessage, .ownThreadReply: true
        case .message, .mention, .notice, .reaction, .topic, .encrypted, .threadReply: false
        }
    }
}

/// A timeline of the scripted room.
enum ModelScope: Sendable, Hashable {
    /// The main timeline.
    case main
    /// The thread with the root at this index.
    case thread(Int)
}

/// The key of an own receipt.
enum ModelReceiptKey: Sendable, Hashable {
    /// Unthreaded.
    case unthreaded
    /// `main`.
    case main
    /// A thread by its root index.
    case thread(Int)

    /// Whether the receipt moves `scope`'s position.
    func covers(_ scope: ModelScope) -> Bool {
        switch (self, scope) {
        case (.unthreaded, _), (.main, .main): true
        case (.thread(let root), .thread(let other)): root == other
        case (.main, .thread), (.thread, .main): false
        }
    }
}

/// The expected counts.
struct ModelCounts: Sendable, Equatable {
    /// The main timeline.
    let main: ModelTally
    /// Threads with counted events, by root index.
    let threads: [Int: ModelTally]
    /// Roots of the threads the user follows (their unread replies show on the thread's bar; the room's total takes only a
    /// thread's mentions, R18).
    let followed: Set<Int>
}

/// The expected counts of one scope.
struct ModelTally: Sendable, Equatable {
    /// Counted events.
    let unread: Int
    /// Those that notify.
    let notify: Int
    /// Those that highlight.
    let highlight: Int
    /// Those still undecryptable.
    let undecryptable: Int
    /// Whether a gap lies after the position.
    let gap: Bool

    /// Whether nothing counts.
    var isEmpty: Bool { unread == 0 }

    /// The part of a thread's tally the room's total takes: its replies that mention the user, each counted, notifying and
    /// highlighting, with its gap.
    var mentionsOnly: ModelTally {
        ModelTally(unread: highlight, notify: highlight, highlight: highlight, undecryptable: 0, gap: gap)
    }

    /// The sum of two tallies, with either gap.
    func adding(_ other: ModelTally) -> ModelTally {
        ModelTally(
            unread: unread + other.unread, notify: notify + other.notify, highlight: highlight + other.highlight,
            undecryptable: undecryptable + other.undecryptable, gap: gap || other.gap)
    }

    /// The shape of the counts this tally predicts.
    var shape: CountShape {
        var causes = Set<CauseShape>()
        if gap {
            causes.insert(.gap)
        }
        if undecryptable > 0 {
            causes.insert(.undecryptable(undecryptable))
        }
        return CountShape(unread: unread, notify: notify, highlight: highlight, certainty: causes.isEmpty ? .exact : .atLeast(causes))
    }
}
