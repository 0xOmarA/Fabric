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
        let matching = try snapshot.query(MentionMemberQuery.eligible, nid.value).compactMap { row -> MemberCandidate? in
            row.user == own ? nil : candidate(row.user, name: row.name, displayName: row.displayName, typed: typed)
        }
        var recency: [UserId: Int] = [:]
        for (index, speaker) in try snapshot.query(RecentSpeakerQuery.newest, Parameters(nid.value, speakerWindow)).enumerated()
        where recency[speaker.user] == nil {
            recency[speaker.user] = index
        }
        let ordered = matching.sorted { left, right in
            switch (recency[left.user], recency[right.user]) {
            case (let l?, let r?): l < r
            case (.some, .none): true
            case (.none, .some): false
            case (.none, .none): (fold(left.name), left.user.rawValue) < (fold(right.name), right.user.rawValue)
            }
        }
        return Array(ordered.prefix(limit))
    }

    /// The account's own member of `room` in `snapshot`, when it matches `text`.
    static func ownMember(of room: RoomId, matching text: String, own: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> MemberCandidate?
    {
        guard case .interned(let nid) = try snapshot.lookup(room) else {
            return nil
        }
        let typed = fold(text)
        return try snapshot.query(MentionMemberQuery.eligible, nid.value).first { $0.user == own }.flatMap { row in
            candidate(row.user, name: row.name, displayName: row.displayName, typed: typed)
        }
    }

    /// The member `user` named as the room names them, when its name, localpart or address matches the folded `typed`.
    private static func candidate(_ user: UserId, name roomName: String?, displayName: String?, typed: String) -> MemberCandidate? {
        let name = roomName.map(PersonName.alone) ?? displayName ?? user.rawValue
        let address = String(user.rawValue.dropFirst())
        let localpart = String(address.prefix { $0 != ":" })
        guard typed.isEmpty || matches(typed, in: name) || matches(typed, in: localpart) || fold(address).hasPrefix(typed) else {
            return nil
        }
        return MemberCandidate(user: user, name: name)
    }

    /// The joined rooms in `snapshot` that are not spaces or direct conversations and have a name, matching `text` by name or
    /// alias, by name: Slack's channels.
    static func rooms(matching text: String, limit: Int, own: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [RoomCandidate] {
        guard limit > 0 else {
            return []
        }
        let typed = fold(text)
        let found = try channels(own: own, in: snapshot) { name, aliases in
            let matched = aliases.first { matches(typed, in: String($0.rawValue.dropFirst())) }
            return (typed.isEmpty || matches(typed, in: name) || matched != nil, matched)
        }
        return Array(found.sorted { (fold($0.name), $0.room.rawValue) < (fold($1.name), $1.room.rawValue) }.prefix(limit))
    }

    /// The joined rooms in `snapshot` whose name is exactly one of `names`, as `rooms(matching:limit:own:in:)` offers them.
    static func rooms(named names: Set<String>, own: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [RoomCandidate] {
        guard !names.isEmpty else {
            return []
        }
        return try channels(own: own, in: snapshot) { name, _ in (names.contains(name), nil) }
    }

    /// Slack's channels in `snapshot`: the joined rooms that are not spaces or direct conversations and have a name, each
    /// kept when `keep` says so of its name and aliases, linked by its canonical alias, else the alias `keep` matched.
    private static func channels(
        own: UserId, in snapshot: borrowing ReadTransaction, keep: (String, [RoomAlias]) -> (Bool, RoomAlias?)
    ) throws(StoreFailure) -> [RoomCandidate] {
        let facts = RoomFacts(account: own)
        var found: [RoomCandidate] = []
        for joined in try snapshot.query(JoinedRoomQuery.all, NoBindings()) {
            let room = joined.room
            guard case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot), summary.kind == .room, summary.directness != .direct else {
                continue
            }
            let name: String
            switch summary.displayName {
            case .named(let text): name = text.revealForDisplay()
            case .alias(let alias): name = String(alias.rawValue.dropFirst().prefix { $0 != ":" })
            case .heroes, .empty, .invitedBy, .roomId: continue
            }
            var aliases: [RoomAlias] = []
            var canonical: RoomAlias?
            if case .content(let view) = try facts.state("m.room.canonical_alias", of: room, in: snapshot), let content = try? CanonicalAliasContent(json: view) {
                canonical = content.alias
                aliases = (content.alias.map { [$0] } ?? []) + (content.altAliases ?? [])
            }
            let (kept, matched) = keep(name, aliases)
            guard kept else {
                continue
            }
            let alias = canonical ?? matched
            found.append(RoomCandidate(
                room: room, name: name, alias: alias, access: RoomAccessGlyph(joinRule: try facts.joinRule(of: room, in: snapshot)),
                via: alias == nil ? try PermalinkServers.read(of: room, facts: facts, in: snapshot) : []))
        }
        return found
    }

    /// Whether the folded `typed` starts `text` or one of its words (split at spaces, punctuation and the separators of
    /// user IDs and aliases), ignoring case and diacritics.
    static func matches(_ typed: String, in text: String) -> Bool {
        let folded = fold(text)
        guard !folded.hasPrefix(typed) else {
            return true
        }
        return folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { $0.hasPrefix(typed) }
    }

    /// `text` without case and diacritics.
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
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

/// The rooms the account has joined.
nonisolated enum JoinedRoomQuery: StoreQuery {
    /// All of them.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// One room.
    typealias Row = JoinedRoomRow

    /// The SQL.
    var sql: StaticString {
        "SELECT r.room_id FROM room_meta AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE m.own_membership = 1"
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

/// One room ID column.
nonisolated struct JoinedRoomRow: SQLRowDecodable, Sendable {
    /// The room.
    let room: RoomId

    /// Decodes `room_id`; text that no longer parses is `corruptRow(.outOfRange)`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        guard let room = try? RoomId(try row.text(0)) else {
            throw row.failure(0, .outOfRange)
        }
        self.room = room
    }
}
