package import FabricCore
package import FabricPresentation
package import FabricUI
package import Foundation
internal import FabricProtocol
package import FabricRichText
internal import FabricRuntime
internal import FabricSearch
internal import FabricStore
internal import FabricStrings
internal import FabricSync
internal import Synchronization

/// The composer's suggestions of one room (ES 1.8.6 rule 4; R027): `/` commands from `SlashCommandSuggestions`; `@` the
/// writer first as "Name (you)", then the room's members, invitees, directory matches and exact user IDs, each with their
/// presence, and `@room` with Slack's megaphone when the account may notify the room; `#` the account's joined rooms that
/// are not direct conversations, by name with the sidebar's # or lock; `:` the
/// emoji whose short names hold the typed text (`EmojiTable`), inserted as the emoji itself, and the custom emoji of the
/// image packs the room offers whose shortcode starts with it (`ImagePackSuggestions`, DESIGN.md C58), each with its
/// pack's name, inserted as an emote attachment; an equal name comes first, a custom emoji before an emoji. Choosing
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
nonisolated package struct ComposerSuggestions: MemberDirectorySuggestions {
    /// The room the composer writes in.
    private let room: RoomId
    /// Asks for the room's whole member list.
    private let loading: any MemberListLoading
    /// The members and rooms the store offers.
    private let candidates: MentionCandidates
    /// The account-scoped directory used when a typed name reaches beyond the room.
    private let people: (any PeopleFinding)?
    /// The slash commands.
    private let commands = SlashCommandSuggestions()
    /// Whether this composer asked for the member list yet.
    private let asked: MentionStart
    /// Whether this composer asked for the state of the rooms whose packs the store may lack.
    private let askedPacks = MentionStart()
    /// The image packs the room offers.
    private let packs: ImagePackPreferences?
    /// The locale a pack named after its room is named in.
    private let locale: Locale
    /// The presence dots of the rows offered in a single menu.
    private let presence: @MainActor @Sendable ([UserId]) -> [UserId: PresenceMark]
    /// The account's recently used emoji, most recent first, which lead the `:` list's matches of each kind.
    private let recent: @Sendable () async -> [String]
    /// Slack's `:` list holds at most this many.
    static let emojiLimit = 25

    /// The suggestions of a composer in `room`, asking `loading` for its members when a mention completion starts and
    /// offering what `candidates` read.
    package init(
        room: RoomId, loading: any MemberListLoading, candidates: MentionCandidates, people: (any PeopleFinding)? = nil, packs: ImagePackPreferences? = nil,
        locale: Locale = .current, presence: @escaping @MainActor @Sendable ([UserId]) -> [UserId: PresenceMark] = { _ in [:] },
        recent: @escaping @Sendable () async -> [String] = { [] }
    ) {
        self.room = room
        self.presence = presence
        self.recent = recent
        self.loading = loading
        self.candidates = candidates
        self.people = people
        self.packs = packs
        self.locale = locale
        asked = MentionStart()
    }

    /// The commands for `/`, the members and `@room` for `@`, the rooms for `#`, the emoji for `:`; at most `limit`.
    /// The joined rooms typed `#name`s name, by name; a name two rooms share links neither.
    @concurrent package func typedRooms(named names: Set<String>) async -> [String: MentionTarget] {
        let rooms = await candidates.rooms(named: names)
        let shared = Dictionary(grouping: rooms, by: \.name).filter { $0.value.count > 1 }.keys
        var found: [String: MentionTarget] = [:]
        for room in rooms where !shared.contains(room.name) {
            found[room.name] = .room(room.alias.map(RoomOrAlias.alias) ?? .id(room.room), via: room.via)
        }
        return found
    }

    @concurrent package func suggestions(for query: AutocompleteQuery, limit: Int) async -> [AutocompleteSuggestion] {
        switch query.kind {
        case .command:
            return await commands.suggestions(for: query, limit: limit)
        case .member:
            if asked.claim() {
                await loading.loadAllMembers(of: room)
            }
            return await memberSuggestions(matching: query.text, limit: limit)
        case .room:
            return await candidates.rooms(matching: query.text, limit: limit).map { room in
                let target: RoomOrAlias = room.alias.map(RoomOrAlias.alias) ?? .id(room.room)
                return AutocompleteSuggestion(
                    title: room.name, insertion: .pill(.room(target, via: room.via), displayText: "#" + room.name), leading: .roomAccess(room.access))
            }
        case .emoji:
            let limit = min(limit, Self.emojiLimit)
            let emoji = EmojiTable.suggestions(for: query.text, limit: limit, recent: await recent()).map { match in
                (equal: match.name == query.text.lowercased(),
                 suggestion: AutocompleteSuggestion(title: match.shortcode, insertion: .text(match.entry.emoji), leading: .emoji(match.entry.emoji)))
            }
            let emotes = await emotes(matching: query.text, limit: limit)
            let ranked = emotes.filter(\.equal) + emoji.filter(\.equal) + emotes.filter { !$0.equal } + emoji.filter { !$0.equal }
            return Array(ranked.map(\.suggestion).prefix(max(limit, 0)))
        }
    }

    /// Member chips use the same canonical target for room members, directory results, and typed Matrix IDs.
    private func memberSuggestions(matching text: String, limit: Int) async -> [AutocompleteSuggestion] {
        guard limit > 0, !Task.isCancelled else { return [] }
        let local = await candidates.members(of: room, matching: text, limit: limit)
        guard !Task.isCancelled else { return [] }
        let own = await candidates.ownMember(of: room, matching: text)
        guard !Task.isCancelled else { return [] }
        let exact = text.contains(":") ? try? UserId("@" + text) : nil
        var choices: [(user: UserId, name: String)] = []
        if let own { choices.append((own.user, own.name)) }
        if let exact, exact != candidates.own, choices.count < limit {
            choices.append((exact, local.first { $0.user == exact }?.name ?? exact.rawValue))
        }
        for member in local where member.user != exact && choices.count < limit {
            choices.append((member.user, member.name))
        }
        let marks = choices.isEmpty ? [:] : await presence(choices.map(\.user))
        guard !Task.isCancelled else { return [] }
        var result = choices.map { user, name in
            if user == candidates.own {
                return AutocompleteSuggestion(
                    title: L10n.composerMentionOwnName(name: UserText(name)), insertion: .pill(.user(user), displayText: name),
                    leading: .person(userID: user.rawValue), presence: marks[user])
            }
            return Self.mention(user, name: name, presence: marks[user])
        }
        if result.count < limit, await candidates.offersRoomMention(in: room, matching: text) {
            result.append(AutocompleteSuggestion(
                title: MentionTarget.roomNotificationText, insertion: .pill(.roomNotification, displayText: MentionTarget.roomNotificationText),
                leading: .megaphone, detail: L10n.composerMentionRoomDetail()))
        }
        return result
    }

    /// Appends directory matches after the room's suggestions. Full Matrix IDs already have an offline completion.
    @concurrent package func directorySuggestions(for text: String, after local: [AutocompleteSuggestion], limit: Int) async -> [AutocompleteSuggestion] {
        guard limit > 0, text.count >= 2, !text.contains(":"), !Task.isCancelled, let people else { return [] }
        guard let directory = try? await people.people(matching: UserText(text)), !Task.isCancelled else { return [] }
        var seen: Set<UserId> = [candidates.own]
        for suggestion in local {
            if case .pill(.user(let id), _) = suggestion.insertion { seen.insert(id) }
        }
        var matches: [AutocompleteSuggestion] = []
        for person in directory.people where seen.insert(person.user).inserted {
            let member = MemberCandidate(directoryResult: person)
            matches.append(Self.mention(member.user, name: member.name))
            if matches.count == limit { break }
        }
        return matches
    }

    /// The row and its eventual message pill share the selected Matrix identity.
    private static func mention(_ id: UserId, name: String, presence: PresenceMark? = nil) -> AutocompleteSuggestion {
        AutocompleteSuggestion(
            title: name, insertion: .pill(.user(id), displayText: name), leading: .person(userID: id.rawValue), detail: id.rawValue, presence: presence)
    }

    /// The custom emoji of the room's packs whose shortcode starts with `text`, in the packs' order, each marked whether
    /// its shortcode equals the text (DESIGN.md C58). Two packs sharing a shortcode give two rows, told apart by the
    /// `shortcode/pack` title and the pack's name; nothing is resolved on its own.
    private func emotes(matching text: String, limit: Int) async -> [(equal: Bool, suggestion: AutocompleteSuggestion)] {
        guard let packs else {
            return []
        }
        let set: ImagePackSet
        do throws(StoreFailure) {
            set = try await packs.available(in: room)
        } catch {
            return []
        }
        // A room loaded with only part of its state may hold packs the store lacks: asked for once per composer.
        if !set.incompleteRooms.isEmpty, askedPacks.claim() {
            await packs.requestFullState(of: set.incompleteRooms)
        }
        let available = set.packs
        let names = Dictionary(available.map { ($0.id, StickerPickerContent.name(of: $0, locale: locale)) }, uniquingKeysWith: { first, _ in first })
        return ImagePackSuggestions.matching(text, in: available, as: .emoticon).prefix(max(limit, 0)).map { found in
            (equal: found.shortcode.lowercased() == text.lowercased(),
             suggestion: AutocompleteSuggestion(
                title: ":\(found.displayText):", insertion: .emote(found.image), leading: .packImage(found.image.url), detail: names[found.pack]))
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

extension AccountSession {
    /// Read the writer's own availability as their avatar does and everyone else's from a single snapshot.
    func suggestionPresence(of users: [UserId]) -> [UserId: PresenceMark] {
        let presence = surface.ephemeral.snapshot().presence
        var marks: [UserId: PresenceMark] = [:]
        for user in users {
            if user == surface.account.userId {
                marks[user] = MainWindowController.ownPresence(of: self)
            } else {
                marks[user] = PresenceMark(.person(presence[user]?.state.map(PresenceState.init(wireValue:))))
            }
        }
        return marks
    }
}
