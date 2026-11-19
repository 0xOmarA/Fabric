package import FabricCore
package import FabricE2EE
package import FabricSearch
package import FabricStore
internal import FabricJSON
internal import FabricProtocol
internal import FabricRichText
internal import FabricSync
package import Foundation

/// What the results card lists of a query's hits: the message cards, the files among them, and whether the scope holds
/// an encrypted conversation.
nonisolated package struct SearchListing: Sendable, Equatable {
    /// The message cards, newest first.
    package let cards: [SearchMessageCard]
    /// The photos, videos and documents among the hits, newest first.
    package let files: [SearchFileResult]
    /// Whether a searched conversation is encrypted (the coverage note's first sentence).
    package let encryptedInScope: Bool

    /// A listing of these parts.
    package init(cards: [SearchMessageCard], files: [SearchFileResult], encryptedInScope: Bool) {
        self.cards = cards
        self.files = files
        self.encryptedInScope = encryptedInScope
    }

    /// Nothing listed.
    package static let empty = SearchListing(cards: [], files: [], encryptedInScope: false)
}

/// Reads what the search surfaces draw beyond the hits themselves (DESIGN.md 3.6.2, 3.6.3): each hit's context, sender
/// and time, which hits are files, and the conversations matching a query, off the main actor. Every read is
/// `@concurrent`: a surface on the main actor asking on each keystroke runs none of the read's work there (BB 6.2;
/// without it a `nonisolated` async read would run on its caller's actor until its reader hop).
nonisolated package protocol SearchResultsDescribing: Sendable {
    /// The cards and files of `hits` for `query` searched in `scope`, their times relative to `now`.
    @concurrent func listing(of hits: [SearchHit], sources: [EventId: SearchResultSource], query: String, scope: SearchScopeChoice, now: Date) async
        -> SearchListing
    /// The conversations whose name, address, topic or direct members match `text`, best first (SEARCH-06); every
    /// membership is returned, and the surfaces list only joined and invited ones.
    @concurrent func conversations(matching text: String) async -> [SearchConversation]
    /// The conversations of `rooms`, in that order, as the recents of the suggestions panel list them.
    @concurrent func conversations(of rooms: [RoomId]) async -> [SearchConversation]
}

/// Reads search descriptions from the account's store: the hit's event through the timeline's own reader and
/// classifier (its sender's name in the room, its thread, whether it is media), and each room's summary, join rule,
/// member count, encryption and the account's membership.
///
/// ```swift
/// let describer = StoreSearchDescriber(readers: readers, own: device, directory: searches.directory,
///     formatter: formatter) { title in RoomListText.title(title, locale: locale) }
/// let listing = await describer.listing(of: results.hits, sources: results.sources, query: "glass", scope: .everywhere, now: Date())
/// ```
nonisolated package struct StoreSearchDescriber: SearchResultsDescribing {
    /// The most conversations a query asks the directory for.
    static let directoryLimit = 24

    /// The account's readers.
    private let readers: ReaderPool
    /// The account's device, whose trust the event reader needs.
    private let own: OwnDevice
    /// The room directory.
    private let directory: DirectorySearch
    /// How times are formatted.
    private let formatter: TimeFormatter
    /// A room's title as the list shows it.
    private let title: @Sendable (RoomTitle) -> String
    /// The locale titles are formatted in.
    private let locale: Locale

    /// A describer over `readers` for the account of `own`.
    package init(
        readers: ReaderPool, own: OwnDevice, directory: DirectorySearch, formatter: TimeFormatter, locale: Locale,
        title: @escaping @Sendable (RoomTitle) -> String
    ) {
        self.readers = readers
        self.own = own
        self.directory = directory
        self.formatter = formatter
        self.locale = locale
        self.title = title
    }

    /// The cards and files of `hits`, read in one snapshot; an unreadable store lists nothing.
    @concurrent package func listing(of hits: [SearchHit], sources: [EventId: SearchResultSource], query: String, scope: SearchScopeChoice, now: Date) async
        -> SearchListing
    {
        let own = own
        let formatter = formatter
        let style = RelativeTimeStyle(formatter: formatter)
        let reader = RoomReader(account: own.user, locale: locale, title: title)
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> SearchListing in
                var rooms: [RoomId: SearchConversation] = [:]
                var cards: [SearchMessageCard] = []
                var files: [SearchFileResult] = []
                for hit in hits {
                    let room: SearchConversation
                    if let known = rooms[hit.room] {
                        room = known
                    } else {
                        room = try reader.conversation(hit.room, in: snapshot)
                        rooms[hit.room] = room
                    }
                    let read = try SourceEventReader(room: hit.room, own: own, clear: try ClearArrival.room(hit.room, in: snapshot), names: SenderNames()).referenced(hit.event, in: snapshot)
                    let time = style.resultTime(of: Date(timeIntervalSince1970: Double(hit.key.milliseconds) / 1_000), now: now)
                    guard case .stored(let event) = read.source else {
                        let sender = SearchSender(user: nil, name: "")
                        cards.append(
                            SearchMessageCard(
                                hit: hit, context: Self.context(of: room, assignment: .main), sender: sender, time: time,
                                onServer: sources[hit.event] == .server, marks: SearchMessageCard.marks(of: hit, query: query)))
                        continue
                    }
                    // A stored hit can predate a sender check or a change of identity.
                    if case .undecryptable = event.decryption {
                        continue
                    }
                    if case .edited(.notDecrypted) = event.edit {
                        continue
                    }
                    let photo = try RoomSummaryRead.memberAvatar(of: event.sender, in: hit.room, snapshot: snapshot)
                    let sender = SearchSender(user: event.sender, name: Self.name(of: event), photo: photo)
                    let thread = Self.thread(of: event.assignment)
                    let classifier = EventClassifier(account: own.user, thread: .main, serverNotices: .untagged, formatter: formatter)
                    if case .shown(.media(let media)) = classifier.referenced(.stored(event)) {
                        let kind: SearchFileKind = media.kind == .image || media.kind == .video ? .visual : .document
                        let name = media.media.fileName(body: media.body.revealForDisplay()).value
                        files.append(
                            SearchFileResult(
                                event: hit.event, room: hit.room, name: name, kind: kind, sender: sender, roomName: room.name,
                                date: style.resultTime(of: TimeFormatter.date(of: event.timestamp), now: now), media: media, thread: thread))
                        continue
                    }
                    let shownHit = try Self.withPills(named: hit, classified: classifier.referenced(.stored(event)), in: snapshot)
                    cards.append(
                        SearchMessageCard(
                            hit: shownHit, context: Self.context(of: room, assignment: event.assignment), sender: sender, time: time,
                            onServer: sources[hit.event] == .server, marks: SearchMessageCard.marks(of: shownHit, query: query), thread: thread))
                }
                let encrypted: Bool
                switch scope {
                case .conversation(let room):
                    encrypted = try reader.conversation(room, in: snapshot).encrypted != false
                case .everywhere:
                    encrypted = try reader.anyEncrypted(in: snapshot)
                }
                return SearchListing(cards: cards, files: files, encryptedInScope: encrypted)
            }.value
        } catch {
            return .empty
        }
    }

    /// The directory's matches for `text`, each with its facts; an unreadable store or directory matches nothing.
    @concurrent package func conversations(matching text: String) async -> [SearchConversation] {
        let rooms: [RoomId]
        do {
            rooms = try await directory.rooms(matching: UserText(text), limit: Self.directoryLimit)
        } catch {
            return []
        }
        return await conversations(of: rooms)
    }

    /// The facts of `rooms`, in order.
    @concurrent package func conversations(of rooms: [RoomId]) async -> [SearchConversation] {
        guard !rooms.isEmpty else {
            return []
        }
        let reader = RoomReader(account: own.user, locale: locale, title: title)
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

    /// `hit` with the text of `classified`, a message whose pills name people, as the card shows it: each pill as the
    /// drawn pill reads it, the name the store holds for its person or else their localpart, never its link text or
    /// its ID, which the index's text holds (owner report R14). Any other hit keeps the index's text.
    static func withPills(named hit: SearchHit, classified: ReferencedEvent, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> SearchHit
    {
        guard case .shown(.message(let message)) = classified else {
            return hit
        }
        let people = MentionExtractor.mentions(in: message.document).users
        guard !people.isEmpty else {
            return hit
        }
        var names: [String: UserText] = [:]
        for user in people.prefix(MentionedPeople.limit) {
            if case .named(let name) = try RoomSummaryRead.memberName(of: user, in: hit.room, snapshot: snapshot), name != UserText(user.rawValue) {
                names[user.rawValue] = name
            }
        }
        let text = PlainProjection.text(of: message.document, for: .searchResult, names: SearchCardNames(people: names))
        return SearchHit(event: hit.event, room: hit.room, key: hit.key, text: text, kind: hit.kind, emphasis: hit.emphasis)
    }

    /// The sender's name in the room, or their user ID.
    private static func name(of event: SourceEvent) -> String {
        switch event.senderName {
        case .named(let name): name.revealForDisplay()
        case .notNamed: event.sender.rawValue
        }
    }

    /// The timeline an event of `assignment` opens in: its thread's view for a thread reply, else the main timeline.
    static func thread(of assignment: ThreadAssignmentRead) -> ThreadSelection {
        if case .thread(let root) = assignment {
            return .thread(root: root)
        }
        return .main
    }

    /// The context line of a hit in `room`.
    static func context(of room: SearchConversation, assignment: ThreadAssignmentRead) -> SearchCardContext {
        if case .thread = assignment {
            return .thread(roomName: room.name, mark: room.mark)
        }
        if case .person = room.mark {
            return .direct(person: room.name)
        }
        return .room(name: room.name, mark: room.mark)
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

    /// The conversation `room` as search lists it.
    func conversation(_ room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SearchConversation {
        let summary: RoomSummaryRecord?
        if case .summarised(let record) = try RoomSummaryRead.summary(of: room, in: snapshot) {
            summary = record
        } else {
            summary = nil
        }
        let header = try ConversationMenuReads.header(of: room, for: account, in: snapshot)
        let members = header.joinedMembers.count
        let name = summary.map { title(RoomTitle($0.displayName, locale: locale)) } ?? room.rawValue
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
                mark = header.access == .anyone ? .publicRoom : .privateRoom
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
        var addresses: [String] = []
        if case .content(let view) = try RoomFacts(account: account).state("m.room.canonical_alias", of: room, in: snapshot),
            let content = try? CanonicalAliasContent(json: view)
        {
            addresses = ((content.alias.map { [$0] } ?? []) + (content.altAliases ?? [])).map(\.rawValue)
        }
        return SearchConversation(
            room: room, name: name, mark: mark, line: line, membership: membership, encrypted: encrypted, photo: photo, addresses: addresses)
    }

    /// Whether any joined room of the account is encrypted.
    func anyEncrypted(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        try snapshot.query(EncryptedSummaryQuery.any, NoBindings()).first != nil
    }
}

/// The children a space lists, for "Space · 6 conversations".
nonisolated enum SpaceChildTally {
    /// The number of `m.space.child` state events of `space` with content.
    static func count(of space: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Int {
        guard case .interned(let nid) = try snapshot.lookup(space) else {
            return 0
        }
        return Int(try snapshot.query(SpaceChildCountQuery.ofRoom, nid).first ?? 0)
    }
}

/// Counts a space's child events.
nonisolated enum SpaceChildCountQuery: StoreQuery {
    /// Of one room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The count.
    typealias Row = Int64

    /// The SQL: the room's current `m.space.child` state whose content is valid (an empty content is a removed child and
    /// reads as absent).
    var sql: StaticString { "SELECT count(*) FROM room_state WHERE room_nid = ?1 AND type = 'm.space.child' AND validity = 1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Whether any summarised room is encrypted.
nonisolated enum EncryptedSummaryQuery: StoreQuery {
    /// Any.
    case any

    /// Nothing.
    typealias Bindings = NoBindings
    /// A marker.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT 1 FROM room_summary WHERE encryption IN (3, 4) LIMIT 1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The names a search card's pills read: its message's people, named as the store holds them.
nonisolated struct SearchCardNames: MentionNameLookup {
    /// The names, by user ID text.
    let people: [String: UserText]

    /// The name of a person the table holds; anything else is unknown.
    func name(for target: MentionTarget) -> MentionName {
        guard case .user(let user) = target, let name = people[user.rawValue] else {
            return .unknown
        }
        return .known(name)
    }
}
