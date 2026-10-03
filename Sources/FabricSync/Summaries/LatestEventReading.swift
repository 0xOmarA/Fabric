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

    /// The candidacy of a stored event; an event the store does not hold is not a candidate.
    func candidacy<Store: SummaryReading & ~Copyable>(of event: EventNid, in store: borrowing Store) throws(StoreFailure)
        -> LatestCandidacy
    {
        guard let input = try input(of: event, in: store) else {
            return .notCandidate
        }
        return LatestEvent.candidacy(of: input, words: words)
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
        let preview: SummaryPreview =
            switch row.kind {
            case .sticker: .media
            case .message, .media, .location, .poll:
                content.map { view in
                    LatestEvent.candidacy(of: outgoingInput(view, kind: row.kind), words: words).preview ?? .none
                } ?? .none
            case .reaction, .edit, .redaction, .stateChange, .callSignal: .none
            }
        return LatestOutgoing(transaction: row.transaction, preview: preview)
    }

    /// The input of one stored event.
    private func input<Store: SummaryReading & ~Copyable>(of nid: EventNid, in store: borrowing Store) throws(StoreFailure)
        -> LatestEventInput?
    {
        guard let event = try store.query(RelationEventQuery.byNid, nid).first else {
            return nil
        }
        let timeline: LatestTimeline =
            switch try store.query(StoredAssignmentQuery.ofEvent, nid).first?.assignment {
            case .main?, .none: .main
            case .thread?, .unresolved?: .thread
            }
        let root = try? JSONDocument.parse(event.raw).root
        let relation: LatestRelation =
            switch event.link {
            case .relation(.replace): .replacement
            case .relation, .redacts, .none: .notReplacement
            }
        return LatestEventInput(
            redaction: event.redaction == .none ? .none : .redacted, timeline: timeline,
            stateKey: try? root?.member("state_key").string(), payload: try payload(of: event, in: store),
            relation: relation, effectiveContent: try effectiveContent(of: nid, in: store),
            previousMembership: (try? root?.member("unsigned").member("prev_content").member("membership")).flatMap {
                try? MembershipState(json: $0)
            },
            ownUser: ownUser)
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

    /// The input of an outgoing item's content.
    private func outgoingInput(_ content: JSONView, kind: OutgoingKind) -> LatestEventInput {
        let type =
            switch kind {
            case .poll: "m.poll.start"
            case .message, .media, .location, .sticker, .reaction, .edit, .redaction, .stateChange, .callSignal: "m.room.message"
            }
        return LatestEventInput(
            redaction: .none, timeline: .main, stateKey: nil, payload: .readable(type: type, content: content), relation: .notReplacement,
            effectiveContent: nil, previousMembership: nil, ownUser: ownUser)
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
