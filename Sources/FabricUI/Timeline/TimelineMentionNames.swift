package import FabricCore
package import FabricRichText
internal import FabricStrings
internal import Synchronization

/// The names the timeline's pills show (the hostile-input audit's A7): a person's or a room's name as this Mac knows
/// it, and for a message "Message in" its conversation's name (its address when no name is known), never the text the
/// sender wrapped the link in, which anyone can make read "#announcements" or "@Alice (IT)".
///
/// A person is known by the name their messages in a shown conversation carry (the member's disambiguated name), or by
/// the name the store holds for a person a shown message mentions (`TimelineOutput.mentionedNames`), a room by its name
/// in the account's room list, learned again whenever the list changes, and an alias by the room the store resolved it
/// to (`TimelineOutput.mentionedRooms`); a person this Mac does not know shows their
/// identifier and a room its link's words (`InlineWriter.pillText`). Layout reads it on its own executor, so the table is guarded.
///
/// ```swift
/// let names = TimelineMentionNames()
/// names.learn(people: [alice: UserText("Alice")])
/// names.name(for: .user(alice))   // .known("Alice")
/// ```
package final class TimelineMentionNames: MentionNameLookup {
    /// The names known so far, by the identifier a pill names.
    private let known = Mutex<[String: UserText]>([:])
    /// The room ID each alias a shown message links to stands for, as the store resolved it (`mentionedRooms`).
    private let aliasRooms = Mutex<[String: String]>([:])

    /// A lookup that knows no name yet.
    package init() {}

    /// The name of `target` as this Mac knows it, unknown otherwise; `@room` has none.
    package func name(for target: MentionTarget) -> MentionName {
        if case .event(let room, _, _) = target {
            // A message's pill says it is a message and in which conversation, never the conversation's name alone.
            let conversation = roomName(of: room) ?? UserText(room.rawValue)
            return .known(UserText(L10n.messagePillName(conversation: conversation)))
        }
        let name: UserText? =
            switch target {
            case .user(let user): known.withLock { $0[user.rawValue] }
            case .room(let room, _), .event(let room, _, _): roomName(of: room)
            case .roomNotification: nil
            }
        return name.map(MentionName.known) ?? .unknown
    }

    /// The name of `room`: by its ID or alias, or for an alias by the name of the room it resolved to.
    private func roomName(of room: FabricRichText.RoomOrAlias) -> UserText? {
        let key = Self.key(of: room)
        let resolved = aliasRooms.withLock { $0[key] }
        return known.withLock { table in table[key] ?? resolved.flatMap { table[$0] } }
    }

    /// Learns which room each alias the shown messages link to stands for; returns the aliases it did not know or knew
    /// otherwise, whose pills read anew.
    @discardableResult
    package func learn(aliases: [RoomAlias: RoomId]) -> Set<FabricRichText.RoomOrAlias> {
        guard !aliases.isEmpty else {
            return []
        }
        return aliasRooms.withLock { table in
            var changed: Set<FabricRichText.RoomOrAlias> = []
            for (alias, room) in aliases where table[alias.rawValue] != room.rawValue {
                table[alias.rawValue] = room.rawValue
                changed.insert(.alias(alias))
            }
            return changed
        }
    }

    /// Learns people's names (a shown conversation's senders, by their member names there, and the people its messages
    /// mention); returns the people whose name it did not know or knew otherwise, whose pills read anew.
    @discardableResult
    package func learn(people: [UserId: UserText]) -> Set<UserId> {
        guard !people.isEmpty else {
            return []
        }
        return known.withLock { table in
            var changed: Set<UserId> = []
            for (user, name) in people where !name.revealForDisplay().isEmpty && table[user.rawValue] != name {
                table[user.rawValue] = name
                changed.insert(user)
            }
            return changed
        }
    }

    /// Learns rooms' names (the account's room list), by ID and by canonical alias; returns the rooms whose name it did
    /// not know or knew otherwise, whose pills read anew.
    @discardableResult
    package func learn(rooms: [(id: RoomId, alias: RoomAlias?, name: UserText)]) -> Set<FabricRichText.RoomOrAlias> {
        guard !rooms.isEmpty else {
            return []
        }
        let resolved = aliasRooms.withLock { $0 }
        return known.withLock { table in
            var changed: Set<FabricRichText.RoomOrAlias> = []
            for room in rooms where !room.name.revealForDisplay().isEmpty {
                if table[room.id.rawValue] != room.name {
                    table[room.id.rawValue] = room.name
                    changed.insert(.id(room.id))
                }
                if let alias = room.alias, table[alias.rawValue] != room.name {
                    table[alias.rawValue] = room.name
                    changed.insert(.alias(alias))
                }
            }
            // An alias that stands for a renamed room reads anew too.
            let renamed = Set(changed.map(Self.key(of:)))
            for (alias, room) in resolved where renamed.contains(room) {
                if let alias = try? RoomAlias(alias) {
                    changed.insert(.alias(alias))
                }
            }
            return changed
        }
    }

    /// The key of a pill's room.
    private static func key(of room: FabricRichText.RoomOrAlias) -> String {
        switch room {
        case .id(let id): id.rawValue
        case .alias(let alias): alias.rawValue
        }
    }
}
