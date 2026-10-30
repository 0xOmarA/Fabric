package import FabricCore
internal import FabricE2EE
internal import FabricJSON
package import FabricStore
package import FabricSync
internal import os

/// Where a thread message's reply fallback points (spec "Threading" 81 to 107: `m.in_reply_to` is "the most recent
/// message known to the client in the thread ... something with a high chance of being rendered by the other client,
/// such as an `m.room.message` event"). It is read when the message is sent, never from the window, so a composer, a
/// file and a sticker sent into one thread at one moment name the same event.
///
/// ```swift
/// let target = await fallback.target(inThreadOf: root, in: room)
/// let relation = placement.relation(fallback: target)
/// ```
nonisolated package protocol ThreadFallbackReading: Sendable {
    /// The event a new message in the thread of `root` in `room` falls back to.
    func target(inThreadOf root: EventId, in room: RoomId) async -> ThreadFallbackTarget
}

/// The fallback target read from the account's store (DC 8.5 `thread_item`): the newest event of the thread, newest
/// first, that is an `m.room.message` or an `m.sticker` (clear, or encrypted and decrypted to one), not an edit and not
/// redacted; reactions, edits, other types, redacted events and events not yet decrypted are skipped. Own messages count once
/// the server gave them an event ID and the store placed them; a message still being sent has none and does not. A
/// thread without such an event, or a store that cannot be read, falls back to the root.
///
/// ```swift
/// let fallback = StoredThreadFallback(readers: surface.readers)
/// ```
nonisolated package struct StoredThreadFallback: ThreadFallbackReading {
    /// How many of the thread's newest rows are looked at: enough to pass the reactions and edits that follow the last
    /// message of any lively thread.
    package static let depth: Int64 = 64

    /// The account's readers.
    private let readers: ReaderPool

    /// The fallback of the account whose store `readers` read.
    package init(readers: ReaderPool) {
        self.readers = readers
    }

    /// The newest message or sticker of the thread, else the root.
    package func target(inThreadOf root: EventId, in room: RoomId) async -> ThreadFallbackTarget {
        do {
            return try await readers.read { snapshot throws(StoreFailure) in try Self.target(inThreadOf: root, in: snapshot) }.value
        } catch {
            Log.ui.error("a thread's latest message could not be read for a reply fallback: \(String(describing: error), privacy: .public)")
            return .root
        }
    }

    /// The fallback target of the thread of `root` in `snapshot`.
    package static func target(inThreadOf root: EventId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ThreadFallbackTarget {
        guard case .interned(let reference) = try snapshot.lookup(root) else {
            return .root
        }
        for row in try snapshot.query(ThreadRowsQuery.latest, Parameters(reference.nid.value, depth)) {
            guard case .event(let columns) = row.content, columns.redaction == .none, columns.id != root, !isEdit(columns) else {
                continue
            }
            if try isRendered(columns, in: snapshot) {
                return .latest(columns.id)
            }
        }
        return .root
    }

    /// Whether the event replaces another (`m.replace` in its cleartext `m.relates_to`, which an encrypted edit keeps in
    /// the clear): an edit is shown as its original, never as a message of its own.
    private static func isEdit(_ columns: ThreadEventColumns) -> Bool {
        guard let document = try? JSONDocument.parse(columns.raw),
            let relation = try? document.root.member("content").member("m.relates_to").member("rel_type").string()
        else {
            return false
        }
        return relation == "m.replace"
    }

    /// Whether the event is one another client very likely renders: a message or a sticker, clear or decrypted to one.
    private static func isRendered(_ columns: ThreadEventColumns, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        switch columns.type.rawValue {
        case "m.room.message", "m.sticker":
            return true
        case "m.room.encrypted":
            guard case .decrypted(let decrypted) = try DecryptedPayloadReader().read(columns.nid, in: snapshot),
                let contents = try? decrypted.payload.contents()
            else {
                return false
            }
            return contents.type.rawValue == "m.room.message" || contents.type.rawValue == "m.sticker"
        default:
            return false
        }
    }
}

/// A fallback that knows no thread event: every thread message falls back to its root. For composers that have no store
/// to read (the test host's `compose` line when the account's readers cannot be opened).
nonisolated package struct RootThreadFallback: ThreadFallbackReading {
    /// The fallback.
    package init() {}

    /// The root.
    package func target(inThreadOf root: EventId, in room: RoomId) async -> ThreadFallbackTarget {
        .root
    }
}
