internal import FabricAccount
internal import FabricCore
internal import FabricJSON
internal import FabricMCP
internal import FabricProtocol
internal import FabricSync

/// `search_public_rooms` (agent access 15.9): a page of a server's public room directory (`POST /publicRooms`), the
/// account's own server's unless `server` names another, each room with whether the account has joined it. The
/// directory's `next_batch` is kept inside the sealed cursor, which the framework binds to the call's query and server,
/// so a cursor reused with another query is `cursor_invalid`; a `since` the server rejects is `cursor_expired`. A guest
/// may browse the directory but not search it (`searchDirectory`, checked when a query is given).
enum SearchPublicRooms: PagedTool {
    /// The search.
    struct Input: ToolInput {
        /// The account; optional with one granted account.
        let account: AccountRef?
        /// The words a room must match; absent lists every room.
        let query: SearchText?
        /// The server whose directory is read; absent is the account's own.
        let server: ServerName?

        /// The shape.
        static let shape = ObjectShape(
            Input.init(account:query:server:), .account(\.account),
            Field("query", \.query, doc: "Words the room's name, alias or topic must match; it is sent to the server.", rule: .length(1...200)),
            Field("server", \.server, doc: "The server whose directory to read; the account's own server by default."))
    }

    /// The item.
    typealias Item = PublicRoomEntry
    /// The page-level facts.
    typealias Summary = DirectorySummary
    /// The position.
    typealias Position = DirectoryPosition

    /// The wire name.
    static let name: ToolName = "search_public_rooms"
    /// The title.
    static let title: StaticString = "Search Public Rooms"
    /// What the model reads.
    static let description: ToolDescription =
        "Search the public room directory of the account's server, or of another server, for conversations to join. With Read Only access, only the account's own server's directory is searched. Use join_conversation with a result's id or alias."
    /// Read Only.
    static let scope = ScopeRule<Input>.read
    /// Reads the directory.
    static let effect = ToolEffect.reads
    /// Browsing the directory; searching it is checked in the body when a query is given.
    static let gate = ToolGate<Input>.account(.action(.browseDirectory))
    /// A homeserver read.
    static let rate = AccessRateClass.homeserverRead
    /// A homeserver read.
    static let latency = LatencyClass.homeserverRead
    /// Twenty a page unless the call asks, at most fifty.
    static let pageSize = PageSize(standard: 20, maximum: 50)

    /// The longest topic a result carries.
    static let topicCharacters = 500

    /// One page of the directory from `position` (its first page when `nil`).
    static func page(_ input: Input, after position: DirectoryPosition?, limit: ToolPageLimit, _ context: QueryContext) async throws(ToolError)
        -> PageResult<PublicRoomEntry, DirectorySummary, DirectoryPosition>
    {
        let account = try context.account()
        if input.query != nil {
            guard let capabilities = await account.standing()?.capabilities else {
                throw .factsUnknown(GateFact(text: "account:unknown"))
            }
            if case .fails(let failure) = AccountGate.action(.searchDirectory).verdict(capabilities) {
                throw failure.toolError
            }
        }
        let skip = Int(position?.skip ?? 0)
        let since = position?.since
        let query = PublicRoomsQuery(search: input.query?.directoryTerm, server: input.server, limit: Int64(skip + limit.count), since: since)
        let directory = try await account.directory()
        let page: PublicRoomsPage
        do throws(ToolError) {
            page = try await directory.publicRooms(query)
        } catch {
            if since != nil, case .serverRefused = error {
                throw .cursorExpired
            }
            throw error
        }
        let taken = Array(page.rooms.dropFirst(skip).prefix(limit.count))
        var entries: [PageEntry<PublicRoomEntry, DirectoryPosition>] = []
        for (offset, room) in taken.enumerated() {
            let consumed = skip + offset + 1
            let after =
                consumed >= page.rooms.count ? DirectoryPosition(since: page.next, skip: 0) : DirectoryPosition(since: since, skip: Int64(consumed))
            entries.append(PageEntry(item: try await entry(room, account: account), position: after))
        }
        let more = skip + taken.count < page.rooms.count || page.next != nil
        return PageResult(entries: entries, summary: DirectorySummary(totalEstimate: page.estimatedTotal), continuation: more ? .more : .end)
    }

    /// One directory room with whether the account joined it.
    private static func entry(_ room: PublicRoom, account: AccountReads) async throws(ToolError) -> PublicRoomEntry {
        let joined: Bool
        do throws(ToolError) {
            _ = try await account.visibleRoom(.room(room.id), in: [.joined])
            joined = true
        } catch {
            guard case .conversationNotFound = error else {
                throw error
            }
            joined = false
        }
        let rule: DirectoryJoinRule =
            switch room.joinRule {
            case .none, .some(.public): .public
            case .some(.knock), .some(.knockRestricted): .knock
            case .some: .other
            }
        return PublicRoomEntry(
            id: room.id, alias: room.alias.map { UntrustedText(UserText($0.rawValue)) }, name: UntrustedText.nonEmpty(room.name),
            topic: room.topic.flatMap(UntrustedText.nonEmpty).map { UntrustedText.cut($0.userText, to: topicCharacters).text },
            memberCount: room.joinedMembers, joinRule: rule, worldReadable: room.worldReadable, guestsCanJoin: room.guestsCanJoin, joined: joined)
    }
}

/// One room of the directory.
struct PublicRoomEntry: PageItem, ToolOutput, Hashable {
    /// The room.
    let id: RoomId
    /// Its canonical alias, as its server published it.
    let alias: UntrustedText?
    /// Its name.
    let name: UntrustedText?
    /// Its topic, cut at 500 characters.
    let topic: UntrustedText?
    /// Its joined members.
    let memberCount: Int64
    /// How it may be joined.
    let joinRule: DirectoryJoinRule
    /// Whether anyone can read it without joining.
    let worldReadable: Bool
    /// Whether guests may join.
    let guestsCanJoin: Bool
    /// Whether the account has joined it.
    let joined: Bool

    /// The page member.
    static let pageMember: FieldName = "rooms"
    /// The shape.
    static let shape = ObjectShape(
        PublicRoomEntry.init(id:alias:name:topic:memberCount:joinRule:worldReadable:guestsCanJoin:joined:),
        Field("id", \.id, doc: "The room ID; pass it to join_conversation."),
        Field("alias", \.alias, doc: "The room's address as its server lists it."), Field("name", \.name, doc: "The room's name."),
        Field("topic", \.topic, doc: "The room's topic, cut at 500 characters."), Field("member_count", \.memberCount, doc: "How many members joined."),
        Field("join_rule", \.joinRule, doc: "public (anyone may join), knock (ask to join) or other."),
        Field("world_readable", \.worldReadable, doc: "Whether anyone can read it without joining."),
        Field("guests_can_join", \.guestsCanJoin, doc: "Whether guest accounts may join."),
        Field("joined", \.joined, doc: "Whether you have already joined it."))
}

/// How a directory room may be joined.
enum DirectoryJoinRule: String, SchemaEnumValue {
    /// Anyone may join.
    case `public`
    /// One asks to join.
    case knock
    /// Another rule.
    case other
}

/// The directory's page-level facts.
struct DirectorySummary: ToolOutput, Hashable {
    /// The server's estimate of the rooms in the whole directory.
    let totalEstimate: Int64?

    /// The shape.
    static let shape = ObjectShape(
        DirectorySummary.init(totalEstimate:), Field("total_estimate", \.totalEstimate, doc: "The server's estimate of how many rooms the directory holds."))
}

/// Where the next page of the directory starts: the directory's own token of the page the next room is on, and how many
/// rooms of that page were already returned.
struct DirectoryPosition: TokenState, Hashable {
    /// The directory's token (`since`), absent for its first page.
    let since: String?
    /// The rooms of that page already returned.
    let skip: Int64

    /// A position.
    init(since: String?, skip: Int64) {
        self.since = since
        self.skip = skip
    }

    /// Decodes `{"since", "skip"}`.
    init(json: JSONView) throws(JSONDecodingError) {
        since = try json.decodeIfPresent(String.self, at: "since")
        skip = try json.decode(Int64.self, at: "skip")
    }

    /// Encodes `{"since", "skip"}`.
    func jsonValue() -> JSONValue {
        var object: JSONObject = ["skip": .number(JSONNumber(skip))]
        if let since {
            object["since"] = .string(since)
        }
        return .object(object)
    }
}
