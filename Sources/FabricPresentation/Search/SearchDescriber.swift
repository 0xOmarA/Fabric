package import FabricCore
internal import FabricE2EE
package import FabricSearch
package import FabricStore
internal import FabricJSON
internal import FabricProtocol
internal import FabricSync
package import Foundation

/// Directory requests originate on every keystroke. Keep the lookups and formatting off the main actor.
nonisolated package struct StoreSearchPanelDirectory: SearchPanelDirectory {
    private static let limit = 24
    private let readers: ReaderPool
    private let directory: DirectorySearch
    private let reader: RoomReader

    package init(
        readers: ReaderPool, user: UserId, directory: DirectorySearch, locale: Locale,
        title: @escaping @Sendable (RoomTitle) -> String
    ) {
        self.readers = readers
        self.directory = directory
        reader = RoomReader(account: user, locale: locale, title: title)
    }

    @concurrent package func people(matching text: String) async -> [SearchPerson] {
        let found = (try? await directory.people(matching: UserText(text), limit: Self.limit)) ?? []
        return found.map { $0.searchPerson(matching: text) }
    }

    @concurrent package func conversations(matching text: String) async -> [SearchPanelConversation] {
        guard let rooms = try? await reader.rooms(matching: text, in: directory, limit: Self.limit) else { return [] }
        return await conversations(of: rooms).filter { $0.membership != .other }.map { SearchPanelConversation($0, alias: nil) }
    }

    /// The facts of `rooms`, in order.
    @concurrent package func conversations(of rooms: [RoomId]) async -> [SearchConversation] {
        guard !rooms.isEmpty else {
            return []
        }
        let reader = self.reader
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> [SearchConversation] in
                var listed: [SearchConversation] = []
                for room in rooms {
                    listed.append(try reader.conversation(room, in: snapshot))
                }
                return listed
            }.value
        } catch {
            return []
        }
    }
}

extension SearchConversation {
    /// A hit in a thread always names its room, including in a direct conversation.
    nonisolated func context(inThread: Bool, sender: SearchSender) -> SearchCardContext {
        if inThread { return .thread(roomName: name, mark: mark) }
        if case .person(let peer) = mark {
            let alreadyNamed = sender.user == peer && sender.name == name && hasKnownName
            return .direct(person: alreadyNamed ? nil : name)
        }
        return .room(name: name, mark: mark)
    }
}

/// Display a search sender even when the local profile is missing.
extension MemberNameLookup {
    /// Use the sender's ID when the room has no name for them.
    nonisolated func displayText(for user: UserId) -> String {
        switch self {
        case .named(let name): name.revealForDisplay()
        case .notNamed: user.rawValue
        }
    }
}

/// A search hit may outlive the stored event. Keep the conversation for the fallback card,
/// and share the event reader across all hits in that room on this page.
nonisolated struct SearchHitReader {
    /// Resolves headings for this account and locale.
    let rooms: RoomReader
    /// The device used to evaluate message trust.
    let own: OwnDevice
    /// One pair per room in this snapshot, shared by its search hits.
    private(set) var cache: [RoomId: (conversation: SearchConversation, events: SourceEventReader)] = [:]

    /// Resolve the heading even for a missing or blocked message.
    mutating func read(_ event: EventId, room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> (SearchConversation, ReferencedSource)
    {
        let context: (conversation: SearchConversation, events: SourceEventReader)
        if let cached = cache[room] {
            context = cached
        } else {
            context = (try rooms.conversation(room, in: snapshot), try SourceEventReader(room: room, own: own, in: snapshot))
            cache[room] = context
        }
        return (context.conversation, try context.events.referenced(event, in: snapshot))
    }
}

/// Reads one conversation's facts in a snapshot.
nonisolated struct RoomReader {
    /// The account's user.
    let account: UserId
    /// The locale titles are formatted in.
    let locale: Locale
    /// A title as the list shows it.
    let title: @Sendable (RoomTitle) -> String

    func rooms(matching text: String, in directory: DirectorySearch, limit: Int) async throws(StoreFailure) -> [RoomId] {
        let query = UserText(text.hasPrefix("#") && !text.contains(":") ? String(text.dropFirst()) : text)
        let found = try await directory.rooms(matching: query, limit: limit)
        return try await directory.includingGroupTitles(found, matching: query, limit: limit, title: groupTitle)
    }

    func groupTitle(_ room: RoomId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> String? {
        guard let name = try RoomSummaryRead.storedDisplayName(of: room, in: snapshot),
            case .heroes(let names, let others) = name, names.count > 1 || others > 0 else { return nil }
        return title(RoomTitle(name, locale: locale))
    }

    /// The conversation `room` as search lists it.
    func conversation(_ room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SearchConversation {
        let summary: RoomSummaryRecord?
        if case .summarised(let record) = try RoomSummaryRead.summary(of: room, in: snapshot) {
            summary = record
        } else {
            summary = nil
        }
        let header = try ConversationMenuReads.header(of: room, for: account, in: snapshot)
        let members = header.joinedCount
        let roomTitle = summary.map { RoomTitle($0.displayName, locale: locale) }
        let name = roomTitle.map(title) ?? room.rawValue
        let hasKnownName: Bool = switch roomTitle {
        case .none, .sentence(.unnamed): false
        default: true
        }
        let membership: SearchMembership
        var inviter: String?
        switch try RoomFacts(account: account).ownMembership(of: room, in: snapshot) {
        case .known(.joined):
            membership = .joined
        case .known(.invited(let by)):
            membership = .invited
            if case .named(let user) = by {
                switch try RoomSummaryRead.memberName(of: user, in: room, snapshot: snapshot) {
                case .named(let text): inviter = text.revealForDisplay()
                case .notNamed: inviter = user.rawValue
                }
            }
        default:
            membership = .other
        }
        let encrypted: Bool? =
            switch summary?.encryption {
            case .encrypted, .encryptedDowngradeWarning: true
            case .unencrypted: false
            case .unknown, .none:
                switch header.encryption {
                case .encrypted: true
                case .notEncrypted: false
                case .settling: nil
                }
            }
        // Whose conversation it is, by the one rule the sidebar, the header and the intro follow (`ConversationFaces`), so a
        // conversation is drawn the same in search as in the sidebar; with that person's photo.
        let mark: SearchRoomMark
        var photo: MxcUri?
        if summary?.kind == .space {
            mark = .space
        } else {
            let face = try summary.map { record throws(StoreFailure) in try ConversationFaces.face(of: room, own: account, summary: record, in: snapshot) } ?? .room
            switch face {
            case .person(let person):
                mark = .person(person)
                photo = try ConversationMenuReads.memberProfile(of: person, in: room, in: snapshot).avatar
            case .group(let lead, _):
                mark = .group(lead)
                photo = try ConversationMenuReads.memberProfile(of: lead, in: room, in: snapshot).avatar
            case .personNotKnown:
                mark = .personNotKnown
            case .room:
                mark = header.access == .publicRoom ? .publicRoom : .privateRoom
            }
        }
        let line: SearchConversationLine
        if membership == .invited {
            line = .invitation(from: inviter ?? name)
        } else if mark == .space {
            line = .space(conversations: try SpaceChildTally.count(of: room, in: snapshot))
        } else if encrypted == false {
            line = .notEncrypted(members: members)
        } else {
            line = .members(members)
        }
        let addresses = try RoomFacts(account: account).publishedAddresses(of: room, in: snapshot).map(\.rawValue)
        return SearchConversation(
            room: room, name: name, mark: mark, line: line, membership: membership, encrypted: encrypted, photo: photo, addresses: addresses, hasKnownName: hasKnownName)
    }
}

extension RoomFacts {
    /// Canonical address first. Only inspect the state already held for the room.
    package func publishedAddresses(of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [RoomAlias] {
        guard case .content(let view) = try state("m.room.canonical_alias", of: room, in: snapshot),
            let content = try? CanonicalAliasContent(json: view) else { return [] }
        return (content.alias.map { [$0] } ?? []) + (content.altAliases ?? [])
    }
}

/// The children a space lists, for "Space · 6 conversations".
nonisolated enum SpaceChildTally {
    /// The number of `m.space.child` state events of `space` with content.
    static func count(of space: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Int {
        guard case .interned(let nid) = try snapshot.lookup(space) else {
            return 0
        }
        return Int(try snapshot.query(spaceChildCountQuery, nid).first ?? 0)
    }
}

/// Counts a space's child events.
/// Binds the room.
/// The room's current `m.space.child` state whose content is valid (an empty content is a removed child and
/// reads as absent).
nonisolated private let spaceChildCountQuery: some StoreQuery<RoomNid, Int64> = SyncModule.query(
    "SELECT count(*) FROM room_state WHERE room_nid = ?1 AND type = 'm.space.child' AND validity = 1"
)
