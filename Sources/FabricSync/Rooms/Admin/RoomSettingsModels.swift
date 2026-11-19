package import FabricCore
internal import FabricJSON
package import FabricProtocol
package import FabricStore

/// What the account's `m.invite_permission_config` says about invitations (`invite_permission.md`).
///
/// The server enforces it (an invitation of a blocking user is refused with `M_INVITE_BLOCKED`); the client only
/// shows and edits it, so the settings form needs the setting and `SharedDocumentEdit.invitePermission` to change it.
package enum InvitePermissionSetting: Sendable, Equatable {
    /// No `default_action`: invitations are allowed (other rules, such as ignoring users, still apply).
    case allowAll
    /// `default_action: block`: every invitation is rejected.
    case blockAll
    /// An action this build does not know, as written; shown as it is and never rewritten by a read.
    case unrecognised(String)

    /// The setting the account stores; an account without the document allows invitations.
    package static func read<Store: RoomStateQuerying & ~Copyable>(in store: borrowing Store) throws(StoreFailure) -> InvitePermissionSetting {
        guard let document = try RoomSettingsReading.globalContent("m.invite_permission_config", in: store),
            let content = try? InvitePermissionConfigContent(json: document.root)
        else {
            return .allowAll
        }
        return InvitePermissionSetting(content)
    }

    /// The setting a document states.
    package init(_ content: InvitePermissionConfigContent) {
        switch content.defaultAction {
        case nil: self = .allowAll
        case .block?: self = .blockAll
        case .unknown(let text)?: self = .unrecognised(text)
        }
    }
}

/// The emoji picker's two orders (`recent_emoji.md`): the last-used order the document keeps, and the order of
/// how often each was used.
///
/// The specification asks clients to remove the elements that do not conform to the event schema, and the schema
/// allows any `total` that is a JSON number, non-negative and below 2^53 (`RecentEmojiTotal`), so an entry with a total
/// of 0 conforms and appears (last in the frequency order, as the least used), and so do `19.0`, `1e2` and `1.5`, placed
/// by value; only non-conforming elements (a negative or too large total, a missing total or one that is not a number,
/// an emoji that is not a string, an element that is not an object) are hidden, exactly those the merge drops when it
/// rewrites the array (`RecentEmojiPatch.conformingEntry`). One such element never hides the others. Entries whose emoji a picker does not know still appear, because the picker decides what it can show
/// and the document keeps them.
///
/// This Mac's own uses that stayed here (`OwnEmojiUses`: text sent into a room not known unencrypted) join both orders
/// on this Mac only. In the recent order each such emoji stands just before the first entry this Mac used earlier than
/// it, or last when there is none; the entries other clients put in the document keep their places. In the frequency
/// order its uses that stayed here add to its synced total.
package struct RecentEmojiOrder: Sendable, Equatable {
    /// The emoji from the most recently used to the least, as the document lists them.
    package let recent: [String]
    /// The emoji from the most used to the least; equal counts keep their recency order.
    package let frequent: [String]

    /// The orders of `content`, whose entries' totals the schema allows by construction (`RecentEmojiTotal`); the
    /// frequency order compares the totals' values, whatever their spelling.
    package init(_ content: RecentEmojiContent) {
        let entries = content.recentEmoji
        recent = entries.map(\.emoji)
        frequent = entries.enumerated()
            .sorted { left, right in
                let (earlier, later) = (left.element.total, right.element.total)
                return earlier < later || later < earlier ? later < earlier : left.offset < right.offset
            }
            .map(\.element.emoji)
    }

    /// This Mac's successful uses `own` in sending order, newest first. The synced entries whose uses are known here
    /// are ordered within their slots. Each use that stayed here goes before the first older local use, with its
    /// private count added to the synced total.
    package init(_ content: RecentEmojiContent, own: [OwnEmojiUses.Use]) {
        guard !own.isEmpty else {
            self.init(content)
            return
        }
        let mine = Dictionary(own.enumerated().map { ($0.element.emoji, $0) }, uniquingKeysWith: { first, _ in first })
        let syncedEmoji = Set(content.recentEmoji.map(\.emoji))
        var local = own.lazy.filter { !$0.lastStayed && syncedEmoji.contains($0.emoji) }.map(\.emoji).makeIterator()
        var order = content.recentEmoji.compactMap { entry in
            guard let use = mine[entry.emoji] else { return entry.emoji }
            return use.element.lastStayed ? nil : local.next()
        }
        for (position, use) in own.enumerated().reversed() where use.lastStayed {
            let before = order.firstIndex { other in mine[other].map { $0.offset > position } ?? false }
            order.insert(use.emoji, at: before ?? order.endIndex)
        }
        for use in own where use.stayedTotal > 0 && !order.contains(use.emoji) {
            order.append(use.emoji)
        }
        let synced = Dictionary(content.recentEmoji.map { ($0.emoji, Self.value(of: $0.total)) }, uniquingKeysWith: { first, _ in first })
        let totals = order.map { emoji in (synced[emoji] ?? 0) + Double(mine[emoji]?.element.stayedTotal ?? 0) }
        let frequent = order.indices.sorted { left, right in
            totals[left] != totals[right] ? totals[left] > totals[right] : left < right
        }.map { order[$0] }
        self.init(recent: order, frequent: frequent)
    }

    /// An order with local and synced uses already combined.
    private init(recent: [String], frequent: [String]) {
        self.recent = recent
        self.frequent = frequent
    }

    /// A total's value as a number.
    private static func value(of total: RecentEmojiTotal) -> Double {
        switch total.magnitude {
        case .integral(let value): Double(value)
        case .fractional(let value): value
        }
    }

    /// The orders the account's document gives; without one, or with a `recent_emoji` that is not an array, both are
    /// empty. Elements are judged one by one, so a non-conforming element is skipped rather than emptying the list.
    package static func read<Store: RoomStateQuerying & SharedDocumentReading & ~Copyable>(in store: borrowing Store) throws(StoreFailure)
        -> RecentEmojiOrder
    {
        let own = try OwnEmojiUses.read(in: store)
        guard let document = try RoomSettingsReading.globalContent("m.recent_emoji", in: store), let object = try? JSONObject(json: document.root),
            case .present(let elements) = object.arrayMember("recent_emoji")
        else {
            return RecentEmojiOrder(RecentEmojiContent(recentEmoji: []), own: own)
        }
        return RecentEmojiOrder(RecentEmojiContent(recentEmoji: elements.compactMap(RecentEmojiPatch.conformingEntry)), own: own)
    }
}

/// Whether guests may join a room (`guest_access.md`): only an `m.room.guest_access` event with `can_join` lets
/// them, and a room without the event keeps them out.
package enum RoomGuestAccess: Sendable, Equatable {
    /// Guests may join.
    case canJoin
    /// Guests may not join: `forbidden`, or no event.
    case forbidden
    /// A value this build does not know, as written.
    case unrecognised(String)

    /// The room's setting in a snapshot. A room without the event forbids guests, but only a room whose state the
    /// store holds completely can say so: while only the skeleton's types are loaded the answer is unknown, and the
    /// settings form first asks for the room's full state (`RefreshRoomStateKind`).
    package static func read<Store: RoomStateQuerying & ~Copyable>(of room: RoomId, in store: borrowing Store) throws(StoreFailure)
        -> Knowledge<RoomGuestAccess>
    {
        guard case .interned(let nid) = try store.lookup(room) else {
            return .unknown(.notYetLoaded)
        }
        if let view = try RoomSettingsReading.stateContent(room: nid, type: "m.room.guest_access", stateKey: "", in: store),
            let content = try? GuestAccessContent(json: view)
        {
            switch content.guestAccess {
            case .canJoin: return .known(.canJoin)
            case .forbidden: return .known(.forbidden)
            case .unknown(let text): return .known(.unrecognised(text))
            }
        }
        switch try RoomSettingsReading.absence(of: "m.room.guest_access", in: nid, in: store) {
        case .confirmed: return .known(.forbidden)
        case .unknown(let reason): return .unknown(reason)
        }
    }
}

/// Setting a room's guest access is an ordinary state command on the room's lane.
extension RoomGuestAccess {
    /// The command that makes the room's guest access this value. A value this build does not know is written as it
    /// was read, so changing nothing else never rewrites it.
    package func command(in room: RoomId) throws(IdentifierError) -> SetStateCommand {
        let word: String =
            switch self {
            case .canJoin: "can_join"
            case .forbidden: "forbidden"
            case .unrecognised(let text): text
            }
        return SetStateCommand(
            room: room, eventType: try EventType("m.room.guest_access"), stateKey: StateKey(""),
            content: JSONObject(members: [JSONObject.Member(key: "guest_access", value: .string(word))]))
    }
}

/// A room's server ACL as the room settings show it and as the server judges a server name against it
/// (`server_acls.md`).
///
/// The judgement follows the federation rules: a server name is judged without its port; an IP literal is denied
/// when `allow_ip_literals` is false; a name matching `deny` is denied; a name matching `allow` is allowed;
/// anything else is denied. A room without the event allows every server.
package struct ServerACLDisplay: Sendable, Equatable {
    /// The patterns that allow a server; `*` matches any run of characters and `?` any one.
    package let allow: [String]
    /// The patterns that deny a server.
    package let deny: [String]
    /// Whether IP literals may take part.
    package let allowsIPLiterals: Bool

    /// An ACL from its parts.
    package init(allow: [String], deny: [String], allowsIPLiterals: Bool) {
        self.allow = allow
        self.deny = deny
        self.allowsIPLiterals = allowsIPLiterals
    }

    /// The ACL an event states: absent lists are empty, an absent `allow_ip_literals` is true.
    package init(_ content: ServerACLContent) {
        self.init(allow: content.allow ?? [], deny: content.deny ?? [], allowsIPLiterals: content.allowIPLiterals ?? true)
    }

    /// The room's ACL in a snapshot: confirmed absent for a room without one (which is not an ACL that allows nothing),
    /// unknown while the room's state coverage cannot tell.
    package static func read<Store: RoomStateQuerying & ~Copyable>(of room: RoomId, in store: borrowing Store) throws(StoreFailure)
        -> Knowledge<ServerACLDisplay>
    {
        guard case .interned(let nid) = try store.lookup(room) else {
            return .unknown(.notYetLoaded)
        }
        if let view = try RoomSettingsReading.stateContent(room: nid, type: "m.room.server_acl", stateKey: "", in: store),
            let content = try? ServerACLContent(json: view)
        {
            return .known(ServerACLDisplay(content))
        }
        switch try RoomSettingsReading.absence(of: "m.room.server_acl", in: nid, in: store) {
        case .confirmed: return .confirmedAbsent
        case .unknown(let reason): return .unknown(reason)
        }
    }

    /// Whether the ACL lets `server` take part in the room.
    package func permits(_ server: ServerName) -> Bool {
        let host = Self.host(of: server.rawValue)
        if !allowsIPLiterals && Self.isIPLiteral(host) {
            return false
        }
        if deny.contains(where: { GlobPattern.matches($0, host) }) {
            return false
        }
        return allow.contains { GlobPattern.matches($0, host) }
    }

    /// The server name without its port; an IPv6 literal keeps its brackets.
    static func host(of name: String) -> String {
        if name.hasPrefix("[") {
            guard let close = name.firstIndex(of: "]") else {
                return name
            }
            return String(name[...close])
        }
        guard let colon = name.lastIndex(of: ":") else {
            return name
        }
        return String(name[..<colon])
    }

    /// Whether `host` is an IPv4 or IPv6 literal.
    static func isIPLiteral(_ host: String) -> Bool {
        if host.hasPrefix("[") {
            return true
        }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }
    }
}
