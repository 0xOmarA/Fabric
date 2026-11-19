internal import FabricJSON
package import FabricStore

/// This Mac's own uses of emoji (`own_emoji_use`, sync version 18, DC 13.3): the emoji the account sent from here, each
/// with the commit of its last use, whether that use stayed on this Mac, and how many of its uses did.
///
/// A use stays on this Mac when it is text sent into a room that is not known unencrypted: its emoji never reach the
/// synced `m.recent_emoji`, which every client of the account and the server read. Every other use (a reaction, text in
/// an unencrypted room) goes to the synced list as before and is logged here only for its time, so the picker can place
/// the uses that stayed here among the ones this Mac also synced (`RecentEmojiOrder`). The list is one row, sealed like a
/// message's text, at most `maximumEntries` emoji, the least recently used dropped first. It lives in the account's
/// store, so signing out deletes it with the rest.
///
/// ```swift
/// try OwnEmojiUses.record(emoji, stayed: true, at: commit, in: &txn)
/// let own = try OwnEmojiUses.read(in: snapshot)
/// ```
package enum OwnEmojiUses {
    /// The most emoji the list keeps, as the synced list does (`RecentEmojiPatch.maximumEntries`).
    static let maximumEntries = 100
    /// `sync.own_emoji_use.uses`, sealed under its one row's key.
    static let column = SealedColumn(module: .sync, table: "own_emoji_use", column: "uses")
    /// The row key of the one row.
    private static let rowKey: [UInt8] = Array("own_emoji_use".utf8)

    /// One emoji this Mac used.
    package struct Use: Sendable, Equatable {
        /// The emoji.
        package let emoji: String
        /// The commit of its last use from this Mac.
        package let lastUse: Int64
        /// The send's inbox sequence within `lastUse`, zero when no sequence was recorded.
        let sequence: Int64
        /// Whether that last use stayed on this Mac.
        package let lastStayed: Bool
        /// How many of its uses stayed on this Mac.
        package let stayedTotal: Int64

        /// A use record.
        package init(emoji: String, lastUse: Int64, lastStayed: Bool, stayedTotal: Int64, sequence: Int64 = 0) {
            self.emoji = emoji
            self.lastUse = lastUse
            self.lastStayed = lastStayed
            self.stayedTotal = stayedTotal
            self.sequence = sequence
        }

        /// Orders uses of the same commit by their inbox sequence.
        var position: (Int64, Int64) { (lastUse, sequence) }
    }

    /// The list, most recently used first; empty when nothing was recorded.
    package static func read<Store: SharedDocumentReading & ~Copyable>(in store: borrowing Store) throws(StoreFailure) -> [Use] {
        guard let row = try store.query(OwnEmojiQuery.row, NoBindings()).first else {
            return []
        }
        let plaintext = try store.unseal(SealedBlob(bytes: row.uses), column: column, rowKey: rowKey)
        guard let entries = try? JSONDocument.parse(plaintext).root.elements() else {
            throw .corruptRow(RowLocation(module: .sync, column: "own_emoji_use.uses", defect: .undecodableJSON))
        }
        return entries.compactMap(Self.use(from:))
    }

    /// Counts a successful use of each of `emoji` at its send's `commit`, in their order within that send. A late
    /// answer increments the private total without moving an emoji whose newer use already succeeded. A stored list
    /// this build cannot open starts again empty, so a send that has left is never failed by its count.
    package static func record(_ emoji: [String], stayed: Bool, at commit: Int64, sequence: Int64 = 0, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        guard !emoji.isEmpty else {
            return
        }
        var uses = (try? read(in: txn)) ?? []
        for text in emoji {
            let previousIndex = uses.firstIndex { $0.emoji == text }
            let previous = previousIndex.map { uses[$0] }
            let total = (previous?.stayedTotal ?? 0) + (stayed ? 1 : 0)
            if let index = previousIndex, let previous, previous.position > (commit, sequence) {
                uses[index] = Use(emoji: text, lastUse: previous.lastUse, lastStayed: previous.lastStayed, stayedTotal: total, sequence: previous.sequence)
                continue
            }
            if let previousIndex {
                uses.remove(at: previousIndex)
            }
            let index = uses.firstIndex { $0.position <= (commit, sequence) } ?? uses.endIndex
            uses.insert(Use(emoji: text, lastUse: commit, lastStayed: stayed, stayedTotal: total, sequence: sequence), at: index)
        }
        let kept = Array(uses.prefix(maximumEntries))
        let encoded = JSONValue.array(kept.map(Self.json(of:))).encoded()
        let sealed = try txn.seal(encoded, column: column, rowKey: rowKey)
        try txn.execute(OwnEmojiWrite.row, sealed, effect: .changes([.accountData: [.account]]))
    }

    /// The stored form of a use: emoji, commit, inbox sequence, whether it stayed, and the private total.
    private static func json(of use: Use) -> JSONValue {
        .object(
            JSONObject()
                .setting("e", .string(use.emoji)).setting("at", .number(JSONNumber(use.lastUse)))
                .setting("seq", .number(JSONNumber(use.sequence))).setting("stayed", .bool(use.lastStayed))
                .setting("n", .number(JSONNumber(use.stayedTotal))))
    }

    /// One use decoded; an entry this build cannot read is left out.
    private static func use(from value: JSONView) -> Use? {
        guard let emoji = try? value.member("e").string(), let at = try? value.member("at").int64(),
            let stayed = try? value.member("stayed").bool(), let total = try? value.member("n").int64()
        else {
            return nil
        }
        return Use(emoji: emoji, lastUse: at, lastStayed: stayed, stayedTotal: total, sequence: (try? value.member("seq").int64()) ?? 0)
    }
}

/// Reads the one row of the list.
private enum OwnEmojiQuery: StoreQuery {
    /// The row.
    case row

    /// None.
    typealias Bindings = NoBindings
    /// The sealed list.
    typealias Row = OwnEmojiRow

    /// The SQL.
    var sql: StaticString { "SELECT uses FROM own_emoji_use WHERE slot = 1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes the one row of the list.
private enum OwnEmojiWrite: StoreStatement {
    /// The row.
    case row

    /// The sealed list.
    typealias Bindings = SealedBlob

    /// The SQL.
    var sql: StaticString { "INSERT INTO own_emoji_use (slot, uses) VALUES (1, ?1) ON CONFLICT (slot) DO UPDATE SET uses = excluded.uses" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The one row.
private struct OwnEmojiRow: Sendable, SQLRowDecodable {
    /// The sealed list.
    let uses: [UInt8]

    /// Decodes `uses`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        uses = try row.blob(0)
    }
}
