package import FabricCore
package import FabricPresentation
package import FabricUI
internal import Synchronization

/// The composer's suggestions of one room (ES 1.8.6): `/` commands from `SlashCommandSuggestions`, and the start of a
/// mention completion, which asks for the room's whole member list once (DC 9.3, spec "Lazy-loading room members": a
/// client offering display-name completion needs every member). The owner loads the list only when it is partial and
/// no loading of the room is live, so a room whose list is complete costs one command and nothing else; the members
/// then arrive through the feed for the member suggestions that read the store.
///
/// The ask is made once per composer: the first `@` query of its life. A composer opened again (the room shown again)
/// asks again, which also covers a list that became partial in between.
///
/// ```swift
/// suggestions: ComposerSuggestions(room: room, loading: surface.memberLoading)
/// ```
nonisolated package struct ComposerSuggestions: AutocompleteSource {
    /// The room the composer writes in.
    private let room: RoomId
    /// Asks for the room's whole member list.
    private let loading: any MemberListLoading
    /// The slash commands.
    private let commands = SlashCommandSuggestions()
    /// Whether this composer asked for the member list yet.
    private let asked: MentionStart

    /// The suggestions of a composer in `room`, asking `loading` for its members when a mention completion starts.
    package init(room: RoomId, loading: any MemberListLoading) {
        self.room = room
        self.loading = loading
        asked = MentionStart()
    }

    /// The commands for `/`; for `@`, the first query of the composer asks for the room's members (member suggestions
    /// have no source in this build, so it suggests none).
    @concurrent package func suggestions(for query: AutocompleteQuery, limit: Int) async -> [AutocompleteSuggestion] {
        switch query.kind {
        case .command:
            return await commands.suggestions(for: query, limit: limit)
        case .member:
            if asked.claim() {
                await loading.loadAllMembers(of: room)
            }
            return []
        case .room, .emoji:
            return []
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
