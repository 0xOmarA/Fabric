package import FabricCore
package import FabricPresentation
package import FabricUI
package import Foundation
internal import FabricProtocol
internal import FabricRichText
internal import FabricSearch
internal import FabricStore
internal import FabricStrings
internal import FabricSync
internal import Synchronization

/// The composer's suggestions of one room (ES 1.8.6 rule 4; R027): `/` commands from `SlashCommandSuggestions`; `@` the
/// room's members, invitees, directory matches and exact user IDs, and `@room` when the account may notify the room; `#` the account's joined rooms by alias; `:` the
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

    /// The suggestions of a composer in `room`, asking `loading` for its members when a mention completion starts and
    /// offering what `candidates` read.
    package init(room: RoomId, loading: any MemberListLoading, candidates: MentionCandidates, people: (any PeopleFinding)? = nil, packs: ImagePackPreferences? = nil, locale: Locale = .current) {
        self.room = room
        self.loading = loading
        self.candidates = candidates
        self.people = people
        self.packs = packs
        self.locale = locale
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
            return await memberSuggestions(matching: query.text, limit: limit)
        case .room:
            return await candidates.rooms(matching: query.text, limit: limit).map { room in
                AutocompleteSuggestion(
                    title: room.alias.rawValue, insertion: .pill(.room(.alias(room.alias), via: []), displayText: room.alias.rawValue),
                    leading: .room(roomID: room.room.rawValue, name: room.alias.rawValue))
            }
        case .emoji:
            let emoji = EmojiTable.search(query.text, limit: limit, byName: false).map { entry in
                (equal: entry.shortNames.contains(query.text.lowercased()),
                 suggestion: AutocompleteSuggestion(title: entry.shortcode, insertion: .text(entry.emoji), leading: .emoji(entry.emoji)))
            }
            let emotes = await emotes(matching: query.text, limit: limit)
            let ranked = emotes.filter(\.equal) + emoji.filter(\.equal) + emotes.filter { !$0.equal } + emoji.filter { !$0.equal }
            return Array(ranked.map(\.suggestion).prefix(max(limit, 0)))
        }
    }

    /// Member chips use the same canonical target for room members, directory results, and typed Matrix IDs.
    private func memberSuggestions(matching text: String, limit: Int) async -> [AutocompleteSuggestion] {
        guard limit > 0 else { return [] }
        let local = await candidates.members(of: room, matching: text, limit: limit)
        var result: [AutocompleteSuggestion] = []
        let exact = text.contains(":") ? try? UserId("@" + text) : nil
        if let exact, exact != candidates.own {
            result.append(Self.mention(exact, name: local.first { $0.user == exact }?.name ?? exact.rawValue))
        }
        for member in local where member.user != exact && result.count < limit {
            result.append(Self.mention(member.user, name: member.name))
        }
        if result.count < limit, await candidates.offersRoomMention(in: room, matching: text) {
            result.append(AutocompleteSuggestion(
                title: MentionTarget.roomNotificationText, insertion: .pill(.roomNotification, displayText: MentionTarget.roomNotificationText),
                detail: L10n.composerMentionRoomDetail()))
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
    private static func mention(_ id: UserId, name: String) -> AutocompleteSuggestion {
        AutocompleteSuggestion(title: name, insertion: .pill(.user(id), displayText: name), leading: .person(userID: id.rawValue), detail: id.rawValue)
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
