package import FabricCore
package import FabricStore
internal import FabricJSON
internal import FabricProtocol

/// The sealed column and row key of `outgoing.content` (DC 3.4: sealed plaintext content).
///
/// The relations index opens outgoing reactions to read their key; the send pipeline seals the column with
/// exactly this column and row key, so both sides authenticate the same associated data (DC 2.4).
///
/// ```swift
/// let blob = try txn.seal(content, column: OutgoingContentSealing.column, rowKey: OutgoingContentSealing.rowKey(txn))
/// ```
package enum OutgoingContentSealing {
    /// `sync.outgoing.content`.
    package static let column = SealedColumn(module: .sync, table: "outgoing", column: "content")

    /// The row key: the UTF-8 bytes of the item's transaction ID, the row's identity for life.
    package static func rowKey(_ transaction: TransactionId) -> [UInt8] {
        Array(transaction.rawValue.utf8)
    }
}

/// The provisional contribution of one outgoing item to the aggregates (DC 8.1, relations mode 2).
///
/// Outgoing relations get no fake events: their contributions are folded into `reaction_aggregate.own_txn`
/// and `event_effective.pending_edit_txn`, and disappear in the transaction that deletes the outgoing row
/// (reconciliation stores the real event in the same transaction, DC 12.6).
enum OutgoingContribution: Sendable, Equatable {
    /// An outgoing reaction.
    case reaction(OutgoingReaction)
    /// An outgoing edit.
    case edit(OutgoingEdit)

    /// The target event.
    var target: EventNid {
        switch self {
        case .reaction(let reaction): reaction.target
        case .edit(let edit): edit.target
        }
    }

    /// The contributions of `rows`, opening each reaction's sealed content for its key.
    ///
    /// A reaction whose content does not carry an annotation is `corruptRow`: Fabric built that content
    /// itself, so a defect there is damage, never a reaction without a key.
    static func read<Store: RelationsReading & ~Copyable>(_ rows: [OutgoingRelationRow], in store: borrowing Store)
        throws(StoreFailure) -> [OutgoingContribution]
    {
        var contributions: [OutgoingContribution] = []
        for row in rows {
            switch row.kind {
            case .reaction:
                let plaintext = try store.unseal(
                    row.content, column: OutgoingContentSealing.column,
                    rowKey: OutgoingContentSealing.rowKey(row.transaction))
                contributions.append(
                    .reaction(
                        OutgoingReaction(
                            transaction: row.transaction, target: row.target, key: try annotationKey(in: plaintext),
                            createdCommit: row.createdCommit)))
            case .edit:
                contributions.append(
                    .edit(OutgoingEdit(transaction: row.transaction, target: row.target, laneSequence: row.laneSequence)))
            case .message, .media, .redaction, .sticker, .poll, .stateChange, .callSignal, .location, .verification, .pollResponse, .pollEnd:
                continue
            }
        }
        return contributions
    }

    /// The annotation key of a reaction's plaintext content.
    private static func annotationKey(in plaintext: [UInt8]) throws(StoreFailure) -> AnnotationKey {
        guard let document = try? JSONDocument.parse(plaintext), let content = try? EventContentView(document.root),
            case .present(let relatesTo) = RelatesTo.read(from: content),
            case .annotation(_, let key) = relatesTo.relation
        else {
            throw .corruptRow(RowLocation(module: .sync, column: "outgoing.content", defect: .undecodableJSON))
        }
        return AnnotationKey(sent: key)
    }
}

/// The user's reaction while it is still outgoing.
struct OutgoingReaction: Sendable, Equatable {
    /// The item.
    let transaction: TransactionId
    /// The annotated event.
    let target: EventNid
    /// The reaction key.
    let key: AnnotationKey
    /// The commit that recorded the item.
    let createdCommit: Int64
}

/// The user's edit while it is still outgoing.
struct OutgoingEdit: Sendable, Equatable {
    /// The item.
    let transaction: TransactionId
    /// The edited event.
    let target: EventNid
    /// Queue order; the latest queued edit wins.
    let laneSequence: Int64
}
