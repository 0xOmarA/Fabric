internal import FabricCore
internal import FabricRuntime
internal import FabricSearch
internal import FabricStore
internal import FabricSync
internal import Foundation

/// The production `MessageSearchSource` of one call (agent access 15.17): the account's message search through the
/// process's one seam (`ProcessAccess.messageSearch(of:user:readers:)`, built for the call and never kept), and around
/// it the reads the seam leaves to the tool, each over the grant's scope:
///
/// - the conversations, split by the grant inside the read (`SearchConversationReads`);
/// - the names of the query language through the directory resolver (`DirectoryValueResolver`), shown only the
///   conversations the grant shows, with a typed user ID found only when the store holds that person in one of them;
/// - the messages and context as `read_messages` assembles them (`ConversationMessages`);
/// - corrections over the seam's `corrections(of:visible:)`, the best for each word asked;
/// - and the server search of DC 14.9 through the account's own runtime, while this process owns the account.
///
/// ```swift
/// let source = ProcessMessageSearch(scope: scope, user: me, access: processAccess)
/// let page = try await source.pager().page(request)
/// ```
struct ProcessMessageSearch: MessageSearchSource {
    /// The account's readers, migrations and the grant's room filter.
    let scope: AccountReadScope
    /// The account's user.
    let user: UserId
    /// The process's accounts: the seam, the damage sink, the clocks and the server search.
    let access: ProcessAccess
    /// The account's message search for this call.
    let search: any AccountMessageSearch
    /// Where damage the directories meet is reported (DC 14.8).
    let damage: any SearchDamageSink

    /// The source of one call over `scope`, `user`'s account, through `access`.
    init(scope: AccountReadScope, user: UserId, access: ProcessAccess) async {
        self.scope = scope
        self.user = user
        self.access = access
        search = await access.messageSearch(of: scope.account, user: user, readers: scope.readers)
        damage = await access.searchDamage(of: scope.account)
    }

    /// The Mac's clock and time zone, with the English month and weekday names (Q12): this module reads no locale
    /// (Law 24), and a program writes its queries in English.
    func dates() async -> QueryDateContext {
        QueryDateContext(now: Date(timeIntervalSince1970: Double(access.time.mac.now().milliseconds) / 1_000), timeZone: .current)
    }

    /// The directory resolver over the conversations `conversations` shows.
    func resolver(conversations: SearchConversations) -> any SearchValueResolver {
        /// Every conversation when the grant hides none, otherwise exactly those it shows.
        let visibility: ConversationVisibility = conversations.hidden.isEmpty ? .everyConversation : .only(Set(conversations.shown.keys))
        /// The process's clocks, for the directories' order by use.
        let time = access.time
        /// The directories, shown only `visibility`.
        let directories = DirectoryValueResolver(
            readers: scope.readers, account: user, damage: damage, use: NoSearchUse(), visibility: visibility,
            now: { Date(timeIntervalSince1970: Double(time.mac.now().milliseconds) / 1_000) })
        return KnownPeopleResolver(inner: directories, readers: scope.readers, rooms: Set(conversations.shown.keys), me: user)
    }

    /// The conversations under the grant.
    func conversations(rooms: GrantRoomFilter) async throws(MessageSearchFailure) -> SearchConversations {
        do {
            return try await SearchConversationReads(scope: scope).conversations()
        } catch {
            throw .unavailable
        }
    }

    /// The seam's pages of this call.
    func pager() -> any MessageSearchPaging {
        search.pager()
    }

    /// The best correction the seam offers for each word, among `visible`.
    func corrections(of words: [String], visible: SearchVisibility) async -> [WordCorrection] {
        var found: [WordCorrection] = []
        for word in words {
            guard let best = (try? await search.corrections(of: UserText(word), visible: visible))?.first else {
                continue
            }
            found.append(WordCorrection(typed: word, suggested: best))
        }
        return found
    }

    /// Each of `events` as `read_messages` shows it, read around the event in the room's main timeline.
    func messages(_ events: [EventId], in room: VisibleRoom) async throws(MessageSearchFailure) -> [ConversationMessage] {
        let reads = ConversationMessages(scope: scope, room: room)
        var messages: [ConversationMessage] = []
        for event in events {
            do {
                if let message = try await reads.window(.around(event), limit: 1, events: false)?.messages.first(where: { $0.id == event }) {
                    messages.append(message)
                }
            } catch {
                throw .unavailable
            }
        }
        return messages
    }

    /// Up to `count` messages each side of `event` in the room's main timeline. A thread's reply that the main timeline
    /// does not place has no context yet (`thread` is not read).
    func context(of event: EventId, thread: EventId?, in room: VisibleRoom, count: Int) async throws(MessageSearchFailure) -> SearchContext {
        let window: ConversationMessageWindow?
        do {
            window = try await ConversationMessages(scope: scope, room: room).window(.around(event), limit: 2 * count + 1, events: false)
        } catch {
            throw .unavailable
        }
        guard let messages = window?.messages, let at = messages.firstIndex(where: { $0.id == event }) else {
            return SearchContext(before: [], after: [])
        }
        return SearchContext(
            before: Array(messages[max(0, at - count)..<at]), after: Array(messages[(at + 1)..<min(messages.count, at + 1 + count)]))
    }

    /// One page of the server's search for the query's words in `rooms`, through the account's runtime: its hits are
    /// stored and indexed in the commit that stores them, so the pages read after it rank them with the rest (C2).
    /// `failed` while another process owns the account, since only the owner writes its store.
    func searchServer(_ query: StructuredQuery, rooms: [RoomId]) async -> ServerSearchAnswer {
        guard let server = await access.ownedServerSearch(of: scope.account) else {
            return .failed
        }
        do {
            _ = try await server.search(ServerSearchRequest(term: UserText(query.typedTerms.joined(separator: " ")), rooms: rooms, batch: nil))
            return .searched
        } catch {
            switch error {
            case .unrecognized: return .unsupported
            case .failed(.connectivity): return .offline
            case .failed: return .failed
            }
        }
    }
}

/// The directory resolver with one rule of the tool's (programs review, row 8): a typed user ID names a person only
/// when the store holds that person, in any membership, in a conversation the grant shows; otherwise it is not found,
/// decided from what this Mac holds, with no profile read. Nothing is lost by it: such a person has no message among
/// the conversations searched. Everything else is the directories' answer.
struct KnownPeopleResolver: SearchValueResolver {
    /// The directories.
    let inner: any SearchValueResolver
    /// The account's readers.
    let readers: ReaderPool
    /// The conversations the grant shows.
    let rooms: Set<RoomId>
    /// The account's own user, always known.
    let me: UserId

    /// A user ID the shown conversations hold, or the directories' answer for any other value.
    func resolve(person value: PersonValue) async -> PersonResolution {
        guard case .userID(let typed) = value, let person = try? UserId(typed), person != me else {
            return await inner.resolve(person: value)
        }
        let rooms = rooms
        let held: Bool
        do {
            held = try await readers.read { snapshot throws(StoreFailure) -> Bool in
                try !Set(SearchedRooms.memberRooms(of: person, in: snapshot)).isDisjoint(with: rooms)
            }.value
        } catch {
            return .lookupFailed
        }
        return held ? await inner.resolve(person: value) : .notFound
    }

    /// The directories' answer.
    func resolve(conversation value: ConversationValue) async -> ConversationResolution {
        await inner.resolve(conversation: value)
    }
}
