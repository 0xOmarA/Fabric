import FabricAccount
import CryptoKit
import FabricCore
@testable import FabricE2EE
import FabricJSON
import FabricNotify
import FabricSearch
import FabricStore
import FabricTestScratch
import FabricTestSearchQuality
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation

/// The corpus as an account store holds it after sync: every message this Mac holds stored as the timeline writers store
/// it (the event's bytes, its effective content pointer), so the search file's move and writer can be run over it
/// (`docs/research/search-spec-proposal.md#the-search-engine-contract`) and the new engine measured through the seam on the same questions.
///
/// - A message `.onThisMac` is an `m.room.message` (`m.text`, or `m.image`, `m.video`, `m.audio`, `m.file` with the
///   attachment's name as `filename`), with real formatted mention links, notification metadata in `m.mentions`,
///   and a thread reply's
///   `m.thread` relation.
/// - An edited message is its earlier event plus an `m.replace` edit, the effective pointer on the edit.
/// - A deleted message is its earlier event, redacted.
/// - A message waiting for keys or never readable is an `m.room.encrypted` event with no plaintext.
/// - History not downloaded is not stored.
///
/// Encrypted conversations' readable messages are stored as their plaintext events: the yardstick measures search, not
/// decryption. Reactions and pins are not stored yet.
struct CorpusEventStore: SearchFileStateWriting {
    /// The store's location.
    let location: StoreLocation
    /// The store's account key.
    let account: AccountKey
    /// The writer, which the caller releases.
    let writer: FencedWriter
    /// The store's readers.
    let readers: ReaderPool
    /// The corpus message of each stored message event.
    let messages: [EventId: MessageID]
    /// The room of each conversation.
    let rooms: [ConversationID: RoomId]

    /// The schema modules the store is made with.
    static func modules(includeSearchFile: Bool) throws -> SchemaModuleSet {
        var modules: [any SchemaModule.Type] = [DataCoreModule.self, WorkModule.self, SyncModule.self, SearchModule.self]
        if includeSearchFile {
            modules += [AccountModule.self, E2EEModule.self, NotifyModule.self]
        }
        return try SchemaModuleSet.accountStore(modules)
    }

    /// The store of `corpus` in a new folder of the process's scratch folder.
    static func make(_ corpus: Corpus, includeSearchFile: Bool = false) async throws -> CorpusEventStore {
        let root = try TestScratch.processFolder().appending(path: "corpus-events-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let location = StoreLocation(root: FabricPaths(root: root), account: account)
        let modules = try modules(includeSearchFile: includeSearchFile)
        _ = try await StoreTemplates.createAccountStore(location, modules: modules, creator: .app)
        let keys = CorpusStoreKeys()
        let lease = try await FileLeaseAcquirer(modules: modules, build: BuildIdentity.buildNumber).acquire(location, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: location, lease: lease, registry: .empty, sealing: keys, feed: ChangeFeed(), checkpoints: .standard)
        let readers = try ReaderPool(store: location, connections: ReaderCount(2), profile: .host, sealing: keys)
        let rooms = Dictionary(uniqueKeysWithValues: try corpus.conversations.map { ($0.id, try Self.room($0.id)) })
        let plan = try Self.plan(corpus, rooms: rooms)
        let joined = rooms.values.sorted { $0.rawValue < $1.rawValue }
        try await writer.write(.commandImport(TraceID.random()), context: Self.context) { txn throws(StoreFailure) in
            for room in joined {
                let roomNid = try txn.intern(room)
                try txn.execute(CorpusRoomMeta.joined, roomNid, effect: .bookkeeping)
            }
        }.value
        var start = 0
        while start < plan.writes.count {
            let batch = Array(plan.writes[start..<min(start + 2_000, plan.writes.count)])
            try await writer.write(.commandImport(TraceID.random()), context: Self.context) { txn throws(StoreFailure) in
                for write in batch {
                    try write.apply(in: &txn)
                }
            }.value
            start += 2_000
        }
        return CorpusEventStore(location: location, account: account, writer: writer, readers: readers, messages: plan.messages, rooms: rooms)
    }

    /// Records the search file's identity and move completion in the same store the pager reads.
    func writeSearchState<Value: Sendable>(
        _ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value
    ) async throws(StoreFailure) -> Value {
        try await writer.write(.commandImport(TraceID.random()), context: Self.context, body).value
    }

    /// The room of a conversation: `!c<index>:yardstick.test`.
    static func room(_ conversation: ConversationID) throws -> RoomId {
        try RoomId("!c\(conversation.index):yardstick.test")
    }

    /// The writes of `corpus`, oldest first, and the message of each stored message event.
    private static func plan(_ corpus: Corpus, rooms: [ConversationID: RoomId]) throws -> (writes: [CorpusEventWrite], messages: [EventId: MessageID]) {
        var writes: [CorpusEventWrite] = []
        var messages: [EventId: MessageID] = [:]
        let mentionLabels = corpus.people.flatMap { ["@" + $0.displayName, "@" + $0.handle] }.sorted { $0.count > $1.count }
        for message in corpus.messages where message.availability != .notDownloaded {
            guard let room = rooms[message.conversation] else { continue }
            let id = try EventId("$\(message.id.raw)")
            let sender = try UserId(corpus.person(message.sender).userID)
            messages[id] = message.id
            switch message.availability {
            case .waitingForKeys, .neverReadable:
                writes.append(.event(StoredEvent(id: id, room: room, sender: sender, type: "m.room.encrypted", time: message.time, content: Self.encrypted(id))))
                continue
            case .onThisMac, .notDownloaded:
                break
            }
            let root = try message.threadRoot.map { try EventId("$\($0.raw)") }
            let mentions = try message.mentions.map { try UserId(corpus.person($0).userID) }
            switch message.history {
            case .original:
                writes.append(.event(StoredEvent(id: id, room: room, sender: sender, type: "m.room.message", time: message.time,
                    content: Self.content(message.text, message: message, mentions: mentions, labels: mentionLabels, root: root))))
            case .edited(let previous):
                let original = StoredEvent(id: id, room: room, sender: sender, type: "m.room.message", time: message.time,
                    content: Self.content(previous, message: message, mentions: mentions, labels: mentionLabels, root: root))
                let edit = StoredEvent(id: try EventId("$\(message.id.raw)-edit"), room: room, sender: sender, type: "m.room.message", time: message.time + 60_000,
                    content: Self.edit(of: id, text: message.text))
                writes.append(.edited(original: original, edit: edit))
            case .deleted(let previous):
                let original = StoredEvent(id: id, room: room, sender: sender, type: "m.room.message", time: message.time,
                    content: Self.content(previous, message: message, mentions: mentions, labels: mentionLabels, root: root))
                writes.append(.redacted(original, by: try EventId("$\(message.id.raw)-redaction")))
            }
        }
        return (writes, messages)
    }

    /// An `m.room.message`'s content: its body, its attachment's kind and name, its pills, its thread.
    private static func content(
        _ text: String, message: Message, mentions: [UserId], labels: [String], root: EventId?
    ) -> JSONValue {
        var members: [JSONObject.Member] = []
        if let attachment = message.attachments.first {
            let type: String =
                switch attachment.kind {
                case .image: "m.image"
                case .video: "m.video"
                case .audio: "m.audio"
                case .document: "m.file"
                }
            members.append(.init(key: "msgtype", value: .string(type)))
            members.append(.init(key: "filename", value: .string(attachment.name)))
            members.append(.init(key: "url", value: .string("mxc://fabric.example/fixture")))
        } else {
            members.append(.init(key: "msgtype", value: .string("m.text")))
        }
        members.append(.init(key: "body", value: .string(text)))
        if let html = formattedPills(in: text, mentions: mentions, labels: labels) {
            members.append(.init(key: "format", value: .string("org.matrix.custom.html")))
            members.append(.init(key: "formatted_body", value: .string(html)))
        }
        if !mentions.isEmpty || message.mentionsEveryone {
            var mention: [JSONObject.Member] = [.init(key: "user_ids", value: .array(mentions.map { .string($0.rawValue) }))]
            if message.mentionsEveryone {
                mention.append(.init(key: "room", value: .bool(true)))
            }
            members.append(.init(key: "m.mentions", value: .object(JSONObject(members: mention))))
        }
        if let root {
            members.append(.init(key: "m.relates_to", value: ["rel_type": "m.thread", "event_id": .string(root.rawValue)]))
        }
        return .object(JSONObject(members: members))
    }

    /// Renders the fixture's visible @names as real Matrix pills. The visible label can name a look-alike.
    private static func formattedPills(in text: String, mentions: [UserId], labels: [String]) -> String? {
        var remainder = text[...]
        var html = ""
        for user in mentions {
            let range = labels.lazy.compactMap { remainder.range(of: $0) }.min { $0.lowerBound < $1.lowerBound }
            guard let range else { break }
            html += escapedHTML(remainder[..<range.lowerBound])
            html += #"<a href="https://matrix.to/#/\#(user.rawValue)">\#(escapedHTML(remainder[range]))</a>"#
            remainder = remainder[range.upperBound...]
        }
        return html.isEmpty ? nil : html + escapedHTML(remainder)
    }

    /// Escapes the corpus text surrounding each pill.
    private static func escapedHTML(_ text: Substring) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    /// An edit's content replacing `target`'s text with `text`.
    private static func edit(of target: EventId, text: String) -> JSONValue {
        [
            "msgtype": "m.text", "body": .string("* \(text)"), "m.new_content": ["msgtype": "m.text", "body": .string(text)],
            "m.relates_to": ["rel_type": "m.replace", "event_id": .string(target.rawValue)],
        ]
    }

    /// An `m.room.encrypted` event's content with no plaintext anywhere.
    private static func encrypted(_ id: EventId) -> JSONValue {
        [
            "algorithm": "m.megolm.v1.aes-sha2", "ciphertext": .string("AwgA\(id.rawValue.dropFirst())"), "session_id": "session",
            "sender_key": "key", "device_id": "DEVICE",
        ]
    }

    /// The commit context of the writes: one never-advanced manual clock's reading.
    private static var context: CommitContext {
        let instant = ManualTimeSource().continuous.continuousInstant
        return CommitContext(attention: .none, now: instant, receivedAt: instant)
    }
}

/// One event to store.
struct StoredEvent: Sendable {
    /// Its ID.
    let id: EventId
    /// Its room.
    let room: RoomId
    /// Its sender.
    let sender: UserId
    /// Its outer type.
    let type: String
    /// `origin_server_ts`.
    let time: Int64
    /// Its content.
    let content: JSONValue

    /// The stored bytes.
    var raw: [UInt8] {
        JSONValue.object(
            JSONObject(members: [
                .init(key: "event_id", value: .string(id.rawValue)), .init(key: "type", value: .string(type)),
                .init(key: "sender", value: .string(sender.rawValue)), .init(key: "origin_server_ts", value: .number(JSONNumber(time))),
                .init(key: "content", value: content),
            ])
        ).encoded()
    }

    /// The event stored with its effective content pointer; returns its number.
    @discardableResult
    func insert(in txn: inout WriteTransaction) throws(StoreFailure) -> EventNid {
        let roomNid = try txn.intern(room)
        let reference = try txn.intern(id, receivedIn: roomNid)
        let senderNid = try txn.intern(sender)
        let bytes = raw
        try txn.execute(
            CorpusEventInsert.ifAbsent, Parameters(reference.nid, roomNid, senderNid, type, time, Int64(1), bytes, Int64(bytes.count)),
            effect: .changes([.timeline: [.room(room), .event(room, id)]]))
        try txn.execute(
            CorpusEffectiveVersion.version, Parameters(reference.nid, CorpusEventStore.version(bytes)),
            effect: .changes([.relations: [.event(room, id)]]))
        return reference.nid
    }
}

/// One write of the plan.
enum CorpusEventWrite: Sendable {
    /// A plain event.
    case event(StoredEvent)
    /// An event and its edit, the effective pointer on the edit.
    case edited(original: StoredEvent, edit: StoredEvent)
    /// An event, then its redaction by `by`.
    case redacted(StoredEvent, by: EventId)

    /// Writes it.
    func apply(in txn: inout WriteTransaction) throws(StoreFailure) {
        switch self {
        case .event(let event):
            try event.insert(in: &txn)
        case .edited(let original, let edit):
            let target = try original.insert(in: &txn)
            let editNid = try edit.insert(in: &txn)
            try txn.execute(
                CorpusEffectiveEdit.edit, Parameters(target, editNid, CorpusEventStore.version(original.raw + edit.raw)),
                effect: .changes([.relations: [.room(original.room), .event(original.room, original.id)]]))
        case .redacted(let original, let by):
            let target = try original.insert(in: &txn)
            let roomNid = try txn.intern(original.room)
            let redaction = try txn.intern(by, receivedIn: roomNid).nid
            let redacted = StoredEvent(id: original.id, room: original.room, sender: original.sender, type: original.type, time: original.time, content: [:])
            let bytes = redacted.raw
            try txn.execute(
                CorpusEventRedaction.apply, Parameters(target, bytes, Int64(bytes.count), redaction),
                effect: .changes([.redactions: [.event(original.room, original.id)]]))
            try txn.execute(
                CorpusEffectiveVersion.version, Parameters(target, CorpusEventStore.version(bytes)),
                effect: .changes([.relations: [.event(original.room, original.id)]]))
        }
    }
}

extension CorpusEventStore {
    /// A content version: SHA-256 of the stored bytes.
    static func version(_ raw: [UInt8]) -> [UInt8] {
        Array(SHA256.hash(data: Data(raw)))
    }
}

/// The sealing key of the corpus store: SHA-256 of a constant.
final class CorpusStoreKeys: SealingKeyProvider {
    /// The key.
    private let key: SealingKey?

    /// The constant key.
    init() {
        key = try? SealingKey(SecretBytes(Array(SHA256.hash(data: Data("fabric search yardstick events".utf8)))))
    }

    /// The key.
    func currentSealingKey() -> SealingKeyRead {
        key.map(SealingKeyRead.available) ?? .unavailable(.locked)
    }
}

/// Inserts one event as the timeline writers store it.
enum CorpusEventInsert: StoreStatement {
    /// The insert.
    case ifAbsent
    /// event, room, sender, type, timestamp, decode, bytes, size.
    typealias Bindings = Parameters<EventNid, RoomNid, UserNid, String, Int64, Int64, [UInt8], Int64>
    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO event (event_nid, room_nid, sender_nid, type, state_key, origin_ts, decode, redaction, redacted_by,
                           raw, raw_size, first_arrival, first_commit, timeline_entry)
        VALUES (?, ?, ?, ?, NULL, ?, ?, 1, NULL, ?, ?, 1, 1, 2)
        ON CONFLICT (event_nid) DO NOTHING
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes an unedited event's `event_effective` row as the relations index would.
enum CorpusEffectiveVersion: StoreStatement {
    /// The upsert.
    case version
    /// event, version.
    typealias Bindings = Parameters<EventNid, [UInt8]>
    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO event_effective (event_nid, edit_nid, pending_edit_txn, edit_count, content_version) VALUES (?1, NULL, NULL, 0, ?2)
        ON CONFLICT (event_nid) DO UPDATE SET content_version = ?2
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes an edited event's `event_effective` row as the relations index would.
enum CorpusEffectiveEdit: StoreStatement {
    /// The upsert.
    case edit
    /// event, edit, version.
    typealias Bindings = Parameters<EventNid, EventNid, [UInt8]>
    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO event_effective (event_nid, edit_nid, pending_edit_txn, edit_count, content_version) VALUES (?1, ?2, NULL, 1, ?3)
        ON CONFLICT (event_nid) DO UPDATE SET edit_nid = ?2, edit_count = 1, content_version = ?3
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Stores an event's redacted form.
enum CorpusEventRedaction: StoreStatement {
    /// The update.
    case apply
    /// event, redacted bytes, size, redaction event.
    typealias Bindings = Parameters<EventNid, [UInt8], Int64, EventNid>
    /// The SQL.
    var sql: StaticString {
        "UPDATE event SET raw = ?2, raw_size = ?3, redaction = 2, redacted_by = ?4 WHERE event_nid = ?1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Marks the account joined in a room.
enum CorpusRoomMeta: StoreStatement {
    /// The upsert.
    case joined
    /// The room.
    typealias Bindings = RoomNid
    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO room_meta (room_nid, own_membership, membership_epoch, room_epoch, live_state, live_epoch, state_coverage,
          state_stale_reason, state_coverage_commit, member_coverage, member_coverage_commit, member_partial_reason, bootstrap,
          last_stream_commit, live_gap_seq)
        VALUES (?1, 1, 1, 1, 1, NULL, 2, NULL, 1, 2, 1, NULL, 1, 1, 0)
        ON CONFLICT (room_nid) DO NOTHING
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
