package import FabricCore
package import FabricPresentation
package import FabricUI
internal import FabricRichText
internal import Synchronization

/// The composer's suggestions of one room (ES 1.8.6 rule 4; R027): `/` commands from `SlashCommandSuggestions`; `@` the
/// room's members, and `@room` when the account may notify the room; `#` the account's joined rooms by alias; `:` the
/// emoji whose short names hold the typed text (`EmojiTable`), inserted as the emoji itself. Choosing
/// a member, `@room` or a room inserts a pill, so the sent message's `m.mentions` names the member (or sets `room`)
/// and its formatted body links them, which is what notifies (push rules `.m.rule.is_user_mention` and
/// `.m.rule.is_room_mention`; the body-matching rules were removed in v1.17). Members and rooms come from the account's
/// store (`MentionCandidates`).
///
/// A mention completion's first query also asks for the room's whole member list once (DC 9.3, spec "Lazy-loading room
/// members": a client offering display-name completion needs every member). The owner loads the list only when it is
/// partial and no loading of the room is live, so a room whose list is complete costs one command and nothing else; the
/// members then arrive through the store for the next query. The ask is made once per composer: the first `@` query of
/// its life. A composer opened again (the room shown again) asks again, which also covers a list that became partial in
/// between.
///
/// ```swift
/// suggestions: ComposerSuggestions(room: room, loading: surface.memberLoading, candidates: MentionCandidates(readers: surface.readers, own: me))
/// ```
nonisolated package struct ComposerSuggestions: AutocompleteSource {
    /// The room the composer writes in.
    private let room: RoomId
    /// Asks for the room's whole member list.
    private let loading: any MemberListLoading
    /// The members and rooms the store offers.
    private let candidates: MentionCandidates
    /// The slash commands.
    private let commands = SlashCommandSuggestions()
    /// Whether this composer asked for the member list yet.
    private let asked: MentionStart

    /// The suggestions of a composer in `room`, asking `loading` for its members when a mention completion starts and
    /// offering what `candidates` read.
    package init(room: RoomId, loading: any MemberListLoading, candidates: MentionCandidates) {
        self.room = room
        self.loading = loading
        self.candidates = candidates
        asked = MentionStart()
    }

    /// The commands for `/`, the members and `@room` for `@`, the rooms for `#`, the emoji for `:`; at most `limit`.
    @concurrent package func suggestions(for query: AutocompleteQuery, limit: Int) async -> [AutocompleteSuggestion] {
        switch query.kind {
        case .command:
            return await commands.suggestions(for: query, limit: limit)
        case .member:
            if asked.claim() {
                await loading.loadAllMembers(of: room)
            }
            let members = await candidates.members(of: room, matching: query.text, limit: limit).map { member in
                AutocompleteSuggestion(
                    title: member.name, insertion: .pill(.user(member.user), displayText: member.name), leading: .person(userID: member.user.rawValue),
                    detail: member.user.rawValue)
            }
            guard await candidates.offersRoomMention(in: room, matching: query.text) else {
                return members
            }
            let everyone = AutocompleteSuggestion(
                title: MentionTarget.roomNotificationText, insertion: .pill(.roomNotification, displayText: MentionTarget.roomNotificationText))
            return Array((members + [everyone]).prefix(max(limit, 0)))
        case .room:
            return await candidates.rooms(matching: query.text, limit: limit).map { room in
                AutocompleteSuggestion(
                    title: room.alias.rawValue, insertion: .pill(.room(.alias(room.alias), via: []), displayText: room.alias.rawValue),
                    leading: .room(roomID: room.room.rawValue, name: room.alias.rawValue))
            }
        case .emoji:
            return EmojiTable.search(query.text, limit: limit).map { entry in
                AutocompleteSuggestion(title: entry.shortcode, insertion: .text(entry.emoji), leading: .emoji(entry.emoji))
            }
        }
    }
}

/// Whether a composer's first mention completion has started: claimed by exactly one query, however many run at once.
nonisolated final class MentionStart: Sendable {
    /// Whether it was claimed.
    private let claimed = Mutex(false)

    /// Not yet claimed.
    init() {}

    /// Claims the start; `true` only for the first caller.
    func claim() -> Bool {
        claimed.withLock { claimed in
            guard !claimed else {
                return false
            }
            claimed = true
            return true
        }
    }
}
