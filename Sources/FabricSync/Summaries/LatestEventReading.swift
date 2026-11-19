internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricRichText
internal import FabricStore

/// Builds the latest-event rule's inputs from the store: stored events with their thread assignment,
/// decrypted payload and effective content, and the newest displayable outgoing item (DC 10.3).
///
/// Every answer comes from primary data and the relations index's outputs (an earlier stage), so the
/// incremental pointer, the rebuild and the audit's digest read the same inputs (DC 4.1).
struct LatestEventReading {
    /// The account's user.
    let ownUser: UserId
    /// Decrypted payloads of encrypted events.
    let plaintext: any RelationPlaintextSource
    /// The words the preview projection inserts.
    let words: ProjectionVocabulary

    /// The candidacy of a stored event with its preview; an event the store does not hold is not a candidate.
    func candidacy<Store: SummaryReading & ~Copyable>(of event: EventNid, in store: borrowing Store) throws(StoreFailure)
        -> LatestCandidacy
    {
        switch try qualification(of: event, in: store) {
        case .candidate(let basis): .candidate(try preview(of: event, from: basis, in: store))
        case .notCandidate: .notCandidate
        }
    }

    /// Whether a stored event qualifies, without building its preview or reading its effective content; an
    /// event the store does not hold is not a candidate.
    func qualification<Store: SummaryReading & ~Copyable>(of event: EventNid, in store: borrowing Store) throws(StoreFailure)
        -> LatestQualification
    {
        guard let head = try head(of: event, in: store) else {
            return .notCandidate
        }
        return LatestEvent.qualification(of: head)
    }

    /// The preview of the candidate `event` qualified with `basis`: reads its effective content only when the
    /// basis shows edits.
    func preview<Store: SummaryReading & ~Copyable>(of event: EventNid, from basis: LatestPreviewBasis, in store: borrowing Store)
        throws(StoreFailure) -> SummaryPreview
    {
        let effective = basis.readsEffectiveContent ? try effectiveContent(of: event, in: store) : nil
        let people = basis.mentionedPeople(effectiveContent: effective)
        guard !people.isEmpty, let room = try store.query(LatestEventRoomQuery.ofEvent, event).first else {
            return basis.preview(effectiveContent: effective, words: words)
        }
        // The preview's pills read the names the conversation's rows give their people (`RoomSummaryRead.memberName`);
        // a name that arrives later marks the room's membership, and the summary projects the preview again.
        var names: [String: UserText] = [:]
        for user in people.prefix(MentionedPreviewNames.limit) {
            guard case .interned(let userNid) = try store.lookup(user),
                case .named(let name) = try RoomSummaryRead.memberName(of: user, nid: userNid, in: room, store: store), name != UserText(user.rawValue)
            else {
                continue
            }
            names[user.rawValue] = name
        }
        return basis.preview(effectiveContent: effective, words: words, names: MentionedPreviewNames(people: names))
    }

    /// The newest displayable outgoing item of `room` with its preview: messages, media, stickers, polls and
    /// locations outside threads, which always follow every placed event (DC 12.6).
    func newestOutgoing<Store: SummaryReading & ~Copyable>(in room: RoomNid, in store: borrowing Store) throws(StoreFailure)
        -> LatestOutgoing?
    {
        guard let row = try store.query(OutgoingLatestQuery.newest, room).first else {
            return nil
        }
        let content = try outgoingContent(row.transaction, sealed: row.content, in: store)
        let serverNotices = try ServerNoticeRoom.of(room, in: store)
        let preview: SummaryPreview =
            switch row.kind {
            case .sticker: .media
            case .message, .media, .location, .poll:
                content.map { view in
                    LatestEvent.candidacy(of: outgoingInput(view, kind: row.kind, serverNotices: serverNotices), words: words).preview ?? .none
                } ?? .none
            case .reaction, .edit, .redaction, .stateChange, .callSignal, .verification, .pollResponse, .pollEnd: .none
            }
        return LatestOutgoing(transaction: row.transaction, preview: preview)
    }

    /// The head of one stored event: everything the candidacy decision reads.
    private func head<Store: SummaryReading & ~Copyable>(of nid: EventNid, in store: borrowing Store) throws(StoreFailure)
        -> LatestEventHead?
    {
        guard let event = try store.query(RelationEventQuery.byNid, nid).first else {
            return nil
        }
        let timeline: LatestTimeline =
            switch try store.query(StoredAssignmentQuery.ofEvent, nid).first?.assignment {
            case .main?, .none: .main
            case .thread?, .unresolved?: .thread
            }
        let relation: LatestRelation =
            switch event.link {
            case .relation(.replace): .replacement
            case .relation, .redacts, .none: .notReplacement
            }
        let envelope: StateEnvelope =
            switch event.category {
            case .message: .message
            case .state: StateEnvelope(raw: event.raw, account: ownUser)
            }
        let sender: LatestSender = try store.query(IgnoredSenderQuery.ofUser, event.sender).isEmpty ? .shown : .ignored
        return LatestEventHead(
            redaction: event.redaction == .none ? .none : .redacted, timeline: timeline, stateKey: envelope.stateKey,
            payload: try payload(of: event, in: store), relation: relation, previousMembership: envelope.previousMembership,
            sender: sender, ownUser: ownUser, serverNotices: try ServerNoticeRoom.of(event.room, in: store),
            activity: try PreviewActivityLines.of(event.room, in: store), sentByAccount: envelope.sentByAccount)
    }

    /// The readable type and content of an event, decrypted when it is encrypted.
    private func payload<Store: SummaryReading & ~Copyable>(of event: RelationEvent, in store: borrowing Store)
        throws(StoreFailure) -> LatestPayload
    {
        guard event.isEncrypted else {
            return .readable(type: event.type, content: event.content.view)
        }
        switch try store.plaintext(of: event.nid, from: plaintext) {
        case .decrypted(let decrypted):
            return .readable(type: decrypted.type, content: try? decrypted.content.document().root)
        case .notDecrypted:
            return .undecryptable
        }
    }

    /// The `m.new_content` of the user's queued edit of `event`, else of its winning confirmed edit.
    private func effectiveContent<Store: SummaryReading & ~Copyable>(of event: EventNid, in store: borrowing Store)
        throws(StoreFailure) -> JSONView?
    {
        guard let effective = try store.query(StoredEffectiveQuery.ofEvent, event).first else {
            return nil
        }
        if let queued = effective.pendingEdit, let row = try store.query(OutgoingContentQuery.byTransaction, queued.rawValue).first {
            return try outgoingContent(queued, sealed: row.content, in: store)?["m.new_content"]
        }
        guard let edit = effective.edit, let stored = try store.query(RelationEventQuery.byNid, edit).first,
            case .readable(_, let content) = try payload(of: stored, in: store)
        else {
            return nil
        }
        return content?["m.new_content"]
    }

    /// The plaintext content object of an outgoing item.
    private func outgoingContent<Store: SummaryReading & ~Copyable>(
        _ transaction: TransactionId, sealed: SealedBlob, in store: borrowing Store
    ) throws(StoreFailure) -> JSONView? {
        let bytes = try store.unseal(sealed, column: OutgoingContentSealing.column, rowKey: OutgoingContentSealing.rowKey(transaction))
        return try? JSONDocument.parse(bytes).root
    }

    /// The input of an outgoing item's content in a room of `serverNotices`.
    private func outgoingInput(_ content: JSONView, kind: OutgoingKind, serverNotices: ServerNoticeRoom) -> LatestEventInput {
        let type =
            switch kind {
            case .poll: "m.poll.start"
            case .message, .media, .location, .sticker, .reaction, .edit, .redaction, .stateChange, .callSignal, .verification, .pollResponse, .pollEnd: "m.room.message"
            }
        return LatestEventInput(
            redaction: .none, timeline: .main, stateKey: nil, payload: .readable(type: type, content: content), relation: .notReplacement,
            effectiveContent: nil, previousMembership: nil, sender: .shown, ownUser: ownUser, serverNotices: serverNotices)
    }
}

/// Whether a user is in the account's ignore list (hot: once per event whose candidacy is decided; a primary-key
/// lookup of `ignored_user`).
enum IgnoredSenderQuery: StoreQuery {
    /// By user.
    case ofUser

    /// The sender.
    typealias Bindings = UserNid
    /// A row exists when the user is ignored.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT 1 FROM ignored_user WHERE user_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per candidacy decision.
    var heat: StatementHeat { .hot }
}

/// The parts of a stored event's envelope only state events need: its state key and the previous membership
/// a member event states. A message event has neither, so its stored bytes are not parsed a second time.
private enum StateEnvelope {
    /// A message event.
    case message
    /// A state event with its state key and `unsigned.prev_content.membership`, when readable.
    case state(key: String?, previousMembership: MembershipState?, sentByAccount: Bool)

    /// The envelope read from a state event's stored bytes.
    init(raw: [UInt8], account: UserId) {
        let root = try? JSONDocument.parse(raw).root
        self = .state(
            key: try? root?.member("state_key").string(),
            previousMembership: (try? root?.member("unsigned").member("prev_content").member("membership")).flatMap {
                try? MembershipState(json: $0)
            }, sentByAccount: (try? root?.member("sender").string()) == account.rawValue)
    }

    /// The state key; nil for a message event.
    var stateKey: String? {
        switch self {
        case .message: nil
        case .state(let key, _, _): key
        }
    }

    /// The previous membership; nil for a message event.
    var previousMembership: MembershipState? {
        switch self {
        case .message: nil
        case .state(_, let previous, _): previous
        }
    }

    /// Whether this state event was sent by the account.
    var sentByAccount: Bool {
        switch self {
        case .message: false
        case .state(_, _, let own): own
        }
    }
}

/// The newest displayable outgoing item of a room.
struct LatestOutgoing: Sendable, Equatable {
    /// The item.
    let transaction: TransactionId
    /// What it previews.
    let preview: SummaryPreview
}

extension LatestCandidacy {
    /// The preview of a candidate, nil otherwise.
    var preview: SummaryPreview? {
        switch self {
        case .candidate(let preview): preview
        case .notCandidate: nil
        }
    }
}

/// The names a room list preview's pills read: the people the latest message mentions, named as the store holds them.
struct MentionedPreviewNames: MentionNameLookup {
    /// The people a preview reads names for at most.
    static let limit = 16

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

/// The room an event was first received in (hot: per preview of a latest message that mentions people).
enum LatestEventRoomQuery: StoreQuery {
    /// By event.
    case ofEvent

    /// The event.
    typealias Bindings = EventNid
    /// The room.
    typealias Row = RoomNid

    /// The SQL; `event`'s primary key.
    var sql: StaticString { "SELECT room_nid FROM event WHERE event_nid = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per preview that mentions people.
    var heat: StatementHeat { .hot }
}
