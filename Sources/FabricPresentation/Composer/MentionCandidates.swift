package import FabricCore
internal import FabricJSON
internal import Foundation
internal import FabricProtocol
package import FabricSearch
package import FabricStore
internal import FabricSync
internal import os

/// What the composer's `@` and `#` completions offer (ES 1.8.6 rule 4; `mentions.md` 57 to 77; R027), read from DC's
/// member, timeline and room-state rows of the account's store: no index of its own.
///
/// - `@` offers the shown room's joined and invited members, the account's own user left out (a self-mention notifies no one,
///   `mentions.md` 34 to 36). A member matches when its room name (DC's disambiguated name), its user ID or its user
///   ID's localpart starts with the typed text, or a word of its name or localpart does, ignoring case and
///   diacritics; the server name's words never match alone, or every member of a server would match its first
///   letters. Members who spoke most recently come first, then the rest by name; at most `limit`.
/// - `@room` is offered for a typed prefix of "room" only when the account's power reaches `notifications.room`
///   (`RoomCapabilities.mentionRoom` known `allowed`): a mention the server would not let notify is never offered.
/// - `#` offers the joined rooms that are not direct conversations and have a name, matching by name or by their canonical
///   and alternative aliases; a room's pill links by its canonical alias, else the alias that matched, else its ID with the
///   servers to join it through.
///
/// ```swift
/// let candidates = MentionCandidates(readers: surface.readers, own: me)
/// let members = await candidates.members(of: room, matching: "ali", limit: 50)
/// ```
nonisolated package struct MentionCandidates: Sendable {
    /// The most members or rooms one completion offers.
    package static let limit = 50
    /// How many of the room's newest messages decide who spoke recently.
    package static let speakerWindow: Int64 = 200
    /// The word `@room` completes from.
    package static let roomWord = "room"

    /// The account's readers.
    private let readers: ReaderPool
    /// The account's own user.
    package let own: UserId

    /// Candidates of the account whose store `readers` read and whose user is `own`.
    package init(readers: ReaderPool, own: UserId) {
        self.readers = readers
        self.own = own
    }

    /// The joined and invited members of `room` matching `text`, recent speakers first, at most `limit` (and `MentionCandidates.limit`).
    package func members(of room: RoomId, matching text: String, limit: Int) async -> [MemberCandidate] {
        let own = own
        let count = min(max(limit, 0), Self.limit)
        do {
            return try await readers.read { snapshot throws(StoreFailure) in
                try Self.members(of: room, matching: text, limit: count, own: own, in: snapshot)
            }.value
        } catch {
            Log.ui.error("a room's members could not be read for a mention: \(cases: error)")
            return []
        }
    }

    /// Whether `@room` is offered for `text` in `room`: the text starts the word "room" and the account may notify the
    /// room.
    package func offersRoomMention(in room: RoomId, matching text: String) async -> Bool {
        guard Self.fold(Self.roomWord).hasPrefix(Self.fold(text)) else {
            return false
        }
        let own = own
        do {
            return try await readers.read { snapshot throws(StoreFailure) in
                try RoomFacts(account: own).capabilities(of: room, in: snapshot).mentionRoom == .allowed
            }.value
        } catch {
            Log.ui.error("a room's power levels could not be read for @room: \(cases: error)")
            return false
        }
    }

    /// The account's own member of `room` when it matches `text`: Slack lists the writer first.
    package func ownMember(of room: RoomId, matching text: String) async -> MemberCandidate? {
        let own = own
        do {
            return try await readers.read { snapshot throws(StoreFailure) in try Self.ownMember(of: room, matching: text, own: own, in: snapshot) }.value
        } catch {
            Log.ui.error("the account's own member could not be read for a mention: \(cases: error)")
            return nil
        }
    }

    /// The joined rooms that are not spaces or direct conversations matching `text`, at most `limit` (and `MentionCandidates.limit`), by name.
    package func rooms(matching text: String, limit: Int) async -> [RoomCandidate] {
        let own = own
        let count = min(max(limit, 0), Self.limit)
        do {
            return try await readers.read { snapshot throws(StoreFailure) in try Self.rooms(matching: text, limit: count, own: own, in: snapshot) }.value
        } catch {
            Log.ui.error("the joined rooms could not be read for a room link: \(cases: error)")
            return []
        }
    }

    /// The joined rooms named exactly one of `names`, which a typed `#name` links to when it is sent.
    package func rooms(named names: Set<String>) async -> [RoomCandidate] {
        let own = own
        do {
            return try await readers.read { snapshot throws(StoreFailure) in try Self.rooms(named: names, own: own, in: snapshot) }.value
        } catch {
            Log.ui.error("the joined rooms could not be read for a typed room link: \(cases: error)")
            return []
        }
    }

    /// The members of `room` in `snapshot` matching `text`.
    static func members(of room: RoomId, matching text: String, limit: Int, own: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> [MemberCandidate]
    {
        guard limit > 0, case .interned(let nid) = try snapshot.lookup(room) else {
            return []
        }
        let typed = fold(text)
        var recency: [UserId: Int] = [:]
        for (index, speaker) in try snapshot.query(RecentSpeakerQuery.newest, Parameters(nid.value, speakerWindow)).enumerated()
        where recency[speaker.user] == nil {
            recency[speaker.user] = index
        }
        let rows = try snapshot.query(MentionMemberQuery.eligible, nid.value)
        // A bare @ matches everyone. Compute the speaker rank and folded name once per match and
        // keep only the best rows, even when the room has thousands of members.
        var best: [(member: MemberCandidate, rank: (Int, String, String))] = []
        for row in rows where row.user != own {
            if Task.isCancelled { return [] }
            let name = row.name.map(PersonName.alone) ?? row.displayName ?? row.user.rawValue
            let folded = fold(name)
            guard typed.isEmpty || matchesFolded(typed, in: folded) || matches(typed, user: row.user) else { continue }
            let rank = (recency[row.user] ?? Int.max, folded, row.user.rawValue)
            if best.count == limit, let last = best.last {
                guard rank < last.rank else { continue }
                best.removeLast()
            }
            let index = best.firstIndex { rank < $0.rank } ?? best.endIndex
            best.insert((MemberCandidate(user: row.user, name: name), rank), at: index)
        }
        return best.map(\.member)
    }

    /// The account's own member of `room` in `snapshot`, when it matches `text`.
    static func ownMember(of room: RoomId, matching text: String, own: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> MemberCandidate?
    {
        guard case .interned(let nid) = try snapshot.lookup(room), case .interned(let user) = try snapshot.lookup(own),
            let row = try snapshot.query(MentionWriterQuery.member, Parameters(nid.value, user.value)).first
        else {
            return nil
        }
        let name = row.name.map(PersonName.alone) ?? row.displayName ?? row.user.rawValue
        let typed = fold(text)
        guard typed.isEmpty || matches(typed, in: name) || matches(typed, user: own) else { return nil }
        return MemberCandidate(user: own, name: name)
    }

    /// A server name only matches as part of the full address. Without a colon a prefix of
    /// the address is already a prefix of the local part.
    static func matches(_ typed: String, user: UserId) -> Bool {
        let address = user.rawValue.dropFirst()
        if typed.contains(":") { return fold(String(address)).hasPrefix(typed) }
        return matches(typed, in: String(address.prefix { $0 != ":" }))
    }

    /// The joined rooms in `snapshot` that are not spaces or direct conversations and have a name, matching `text` by name or
    /// alias, by name: Slack's channels.
    static func rooms(matching text: String, limit: Int, own: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [RoomCandidate] {
        guard limit > 0 else {
            return []
        }
        let typed = fold(text)
        return try channels(own: own, limit: limit, in: snapshot) { name, aliases in
            let matched = aliases.first { matches(typed, in: String($0.rawValue.dropFirst())) }
            return (typed.isEmpty || matches(typed, in: name) || matched != nil, matched)
        }
    }

    /// Every exact match matters here. Two rooms with the same name prevent automatic linking.
    static func rooms(named names: Set<String>, own: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [RoomCandidate] {
        guard !names.isEmpty else { return [] }
        return try channels(own: own, limit: nil, in: snapshot) { name, _ in (names.contains(name), nil) }
    }

    /// Find matches using just the projected names and aliases. Only the rooms that will be offered need their
    /// access glyph and, for a room without an alias, its membership, power levels and server ACL for the link.
    private static func channels(
        own: UserId, limit: Int?, in snapshot: borrowing ReadTransaction, keep: (String, [RoomAlias]) -> (Bool, RoomAlias?)
    ) throws(StoreFailure) -> [RoomCandidate] {
        let facts = RoomFacts(account: own)
        var matches: [(room: RoomId, name: String, alias: RoomAlias?, folded: String)] = []
        for joined in try snapshot.query(JoinedRoomQuery.all, NoBindings()) {
            if limit != nil, Task.isCancelled { return [] }
            let name: String
            switch joined.displayName {
            case .named(let text): name = text.revealForDisplay()
            case .alias(let alias): name = String(alias.rawValue.dropFirst().prefix { $0 != ":" })
            case .heroes, .empty, .invitedBy, .roomId: continue
            }
            var aliases: [RoomAlias] = []
            var canonical: RoomAlias?
            if joined.hasAlias, case .content(let view) = try facts.state("m.room.canonical_alias", of: joined.room, in: snapshot),
                let content = try? CanonicalAliasContent(json: view)
            {
                canonical = content.alias
                aliases = (content.alias.map { [$0] } ?? []) + (content.altAliases ?? [])
            }
            let (kept, matched) = keep(name, aliases)
            if kept { matches.append((joined.room, name, canonical ?? matched, limit == nil ? "" : fold(name))) }
        }
        if limit != nil { matches.sort { ($0.folded, $0.room.rawValue) < ($1.folded, $1.room.rawValue) } }
        var found: [RoomCandidate] = []
        for match in matches.prefix(limit ?? matches.count) {
            if limit != nil, Task.isCancelled { return [] }
            found.append(RoomCandidate(
                room: match.room, name: match.name, alias: match.alias, access: RoomAccessGlyph(joinRule: try facts.joinRule(of: match.room, in: snapshot)),
                via: match.alias == nil ? try PermalinkServers.read(of: match.room, facts: facts, in: snapshot) : []))
        }
        return found
    }

    /// Whether the folded `typed` starts `text` or one of its words (split at spaces, punctuation and the separators of
    /// user IDs and aliases), ignoring case and diacritics.
    static func matches(_ typed: String, in text: String) -> Bool {
        matchesFolded(typed, in: fold(text))
    }

    /// Reuse a name already folded for its position in the result list.
    private static func matchesFolded(_ typed: String, in folded: String) -> Bool {
        if folded.hasPrefix(typed) { return true }
        let bytes = folded.utf8
        guard bytes.allSatisfy({ $0 < 128 }) else {
            return folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { $0.hasPrefix(typed) }
        }
        // Avoid splitting each name and ID into an array on every keystroke. A word match must
        // fit inside a single word. Punctuation only matches the full prefix checked above.
        guard typed.utf8.allSatisfy(isWordByte) else { return false }
        var boundary = false
        for index in bytes.indices {
            if !isWordByte(bytes[index]) {
                boundary = true
            } else if boundary {
                if bytes[index...].starts(with: typed.utf8) { return true }
                boundary = false
            }
        }
        return false
    }

    /// ASCII letters after folding and the decimal digits, the same boundaries as the Unicode path.
    private static func isWordByte(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
    }

    /// `text` without case and diacritics.
    static func fold(_ text: String) -> String {
        if text.utf8.allSatisfy({ $0 < 128 }) { return text.lowercased() }
        return text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}

/// A member a mention completion offers.
nonisolated package struct MemberCandidate: Sendable, Hashable {
    /// The member.
    package let user: UserId
    /// The member's name in the room alone (`PersonName`), else the display name, else the user ID: the pill's text.
    package let name: String
}

extension MemberCandidate {
    /// Uses the directory display name for the pill while preserving the canonical user for the mention.
    nonisolated package init(directoryResult: PersonResult) {
        self.init(user: directoryResult.user, name: directoryResult.displayName?.revealForDisplay() ?? directoryResult.user.rawValue)
    }
}

/// A room a room-link completion offers.
nonisolated package struct RoomCandidate: Sendable, Hashable {
    /// The room.
    package let room: RoomId
    /// The room's name as the sidebar shows it.
    package let name: String
    /// The alias the pill links by: the canonical one, else the one that matched; nil links by the room's ID.
    package let alias: RoomAlias?
    /// Whether the room shows the sidebar's # or lock.
    package let access: RoomAccessGlyph
    /// The servers a link by ID routes a join through.
    package let via: [ServerName]
}

/// The account's row by the primary key. Asking for a self-mention must not read the whole room again.
nonisolated enum MentionWriterQuery: StoreQuery {
    /// One joined or invited member.
    case member

    /// The room and user integers.
    typealias Bindings = Parameters<Int64, Int64>
    /// The writer's names.
    typealias Row = MentionMemberRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT m.user_id, m.display_name, d.name
        FROM room_member AS m
        LEFT JOIN member_display AS d ON d.room_nid = m.room_nid AND d.user_nid = m.user_nid
        WHERE m.room_nid = ?1 AND m.user_nid = ?2 AND m.membership IN (1, 2)
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// A single row per completion.
    var heat: StatementHeat { .ordinary }
}

/// The joined and invited members of a room with their names (DC 9.3's `room_member` and `member_display`).
nonisolated enum MentionMemberQuery: StoreQuery {
    /// Every joined or invited member of one room.
    case eligible

    /// The room integer.
    typealias Bindings = Int64
    /// One member.
    typealias Row = MentionMemberRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT m.user_id, m.display_name, d.name
        FROM room_member AS m
        LEFT JOIN member_display AS d ON d.room_nid = m.room_nid AND d.user_nid = m.user_nid
        WHERE m.room_nid = ?1 AND m.membership IN (1, 2)
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs once per completion keystroke, off the main actor, never per frame.
    var heat: StatementHeat { .ordinary }
}

/// A person with active or pending membership.
nonisolated struct MentionMemberRow: SQLRowDecodable, Sendable {
    /// The member.
    let user: UserId
    /// The display name its member event sets, when any.
    let displayName: String?
    /// DC's disambiguated name, when the summary projection wrote one.
    let name: String?

    /// Decodes `user_id, display_name, name`; a user ID that no longer parses is `corruptRow(.outOfRange)`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        guard let user = try? UserId(try row.text(0)) else {
            throw row.failure(0, .outOfRange)
        }
        self.user = user
        displayName = try row.optionalText(1)
        name = try row.optionalText(2)
    }
}

/// The senders of a room's newest messages, newest first.
nonisolated enum RecentSpeakerQuery: StoreQuery {
    /// The newest.
    case newest

    /// The room integer and how many messages are looked at.
    typealias Bindings = Parameters<Int64, Int64>
    /// One sender.
    typealias Row = MentionUserRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT u.user_id FROM event AS e JOIN user_ref AS u ON u.user_nid = e.sender_nid
        WHERE e.room_nid = ?1 AND e.type IN ('m.room.message', 'm.room.encrypted', 'm.sticker')
        ORDER BY e.event_nid DESC LIMIT ?2
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs once per completion keystroke, off the main actor, never per frame.
    var heat: StatementHeat { .ordinary }
}

/// Names of joined channels, with an indexed check for alias state. Exclude spaces and direct conversations here.
nonisolated enum JoinedRoomQuery: StoreQuery {
    /// All of them.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// One room.
    typealias Row = JoinedRoomRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT r.room_id, s.display_name, a.event_nid IS NOT NULL
        FROM room_meta AS m
        JOIN room_ref AS r ON r.room_nid = m.room_nid
        JOIN room_summary AS s ON s.room_nid = m.room_nid
        LEFT JOIN room_state AS a ON a.room_nid = m.room_nid AND a.type = 'm.room.canonical_alias' AND a.state_key = ''
        WHERE m.own_membership = 1 AND s.kind = 1 AND s.directness = 1
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs once per completion keystroke, off the main actor, never per frame.
    var heat: StatementHeat { .ordinary }
}

/// One user ID column.
nonisolated struct MentionUserRow: SQLRowDecodable, Sendable {
    /// The user.
    let user: UserId

    /// Decodes `user_id`; text that no longer parses is `corruptRow(.outOfRange)`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        guard let user = try? UserId(try row.text(0)) else {
            throw row.failure(0, .outOfRange)
        }
        self.user = user
    }
}

/// A joined channel name and whether its aliases need to be checked.
nonisolated struct JoinedRoomRow: SQLRowDecodable, Sendable {
    /// The room.
    let room: RoomId

    /// The name the room list uses.
    let displayName: RoomDisplayName
    /// Whether the room has a canonical alias state event, possibly just alternative aliases.
    let hasAlias: Bool

    /// Decodes the room ID, display name and alias flag.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        guard let room = try? RoomId(try row.text(0)) else {
            throw row.failure(0, .outOfRange)
        }
        self.room = room
        displayName = try EncodedRoomDisplayName(bytes: row.blob(1)).decoded()
        hasAlias = try row.int64(2) != 0
    }
}
