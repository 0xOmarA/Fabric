internal import FabricAPI
internal import FabricCore
internal import FabricJSON
internal import FabricStore
internal import FabricWork
internal import os

/// The import of the queue commands (DC 12.7): edit, cancel, retry and redact, each inside the import
/// transaction and so serialised with the engine's own steps. The dividing line is persisted: whether the item's
/// intent is at a step whose request bytes are frozen (`SendRoomEventKind.editability`); an edit that commits
/// before the freezing step is what the freeze reads, and a freeze that commits first makes the edit an
/// `m.replace` (attack R2-INTEGRITY-09).
struct QueueEditing {
    /// Creates the intents of replacements and redactions.
    let creator: IntentCreator
    /// Cancels and reopens intents.
    let control: IntentControl
    /// The share watches of the pipeline's sends, which an edit or a cancel ends (`ShareWaitWatches`, CR-W13-138).
    let shareWatches: ShareWaitWatches
    /// The process's uploads, asked how far a cancelled item's running upload got (`LeftUploads`).
    let transfers: any TransferSender

    /// Whether an item's request bytes are frozen: from a send's `transmit` or a redaction's `redact` step on, read
    /// from the intent row inside this transaction.
    func frozenness(of record: OutgoingRecord, in txn: borrowing WriteTransaction) throws(StoreFailure) -> ItemFrozenness {
        guard case .found(let header) = try IntentRecords.header(of: record.intent, in: txn) else {
            return .settled
        }
        switch header.state {
        case .succeeded, .cancelled: return .settled
        case .pending, .awaitingObservation, .parked, .failed: break
        }
        switch header.kind {
        case SendRoomEventKind.id:
            switch SendRoomEventStep(rawValue: header.step) {
            case .transmit: return .frozen(header)
            case .some: return .editable(header)
            case .none: return .foreign
            }
        case RedactKind.id:
            switch RedactStep(rawValue: header.step) {
            case .redact: return .frozen(header)
            case .prepare: return .editable(header)
            case .none: return .foreign
            }
        default:
            return .foreign
        }
    }

    /// Edits `item`: in place while editable, otherwise an `m.replace` that waits for the original. The item's share
    /// watch ends first, whichever way, so a send that waits for its shares prepares them again for the new content.
    func edit(_ edit: EditOutgoingCommand, context: ImportedCommandContext, in txn: inout WriteTransaction) throws(StoreFailure) {
        shareWatches.release(for: edit.item)
        guard case .found(let record) = try OutgoingRows.record(of: edit.item, in: txn) else {
            if case .event(let event) = try TargetResolution.resolve(edit.item, in: txn) {
                try replace(.event(event), with: edit, dependencies: [], context: context, in: &txn)
            }
            return
        }
        switch try frozenness(of: record, in: txn) {
        case .editable:
            try revise(record, with: edit.content, in: &txn)
        case .frozen(let header):
            try replace(.pending(edit.item), with: edit, dependencies: [IntentDependency(target: header.id, kind: .mustSucceedFirst)], context: context, in: &txn)
        case .settled:
            if case .sent(let event) = record.phase {
                try replace(.event(event), with: edit, dependencies: [], context: context, in: &txn)
            }
        case .foreign:
            Log.sync.notice("edit ignored: the item is not a message this build sends")
        }
    }

    /// The original send carries the exact reply and thread fallback, which a
    /// replacement's new content deliberately omits.
    func revise(_ record: OutgoingRecord, with content: JSONObject, in txn: inout WriteTransaction) throws(StoreFailure) {
        var revised = content
        revised["m.relates_to"] = try OutgoingRows.content(of: record, in: txn)["m.relates_to"]
        try OutgoingRows.rewriteContent(revised, of: record, in: &txn)
    }

    /// Cancels `item` while nothing of it can have reached the server: while it is editable, or frozen with every
    /// attempt ended before a byte of its request was written (`IntentControl.cancel`, `IntentTransmission`); and
    /// dismisses it once it failed for good (a definitive rejection delivered nothing). A frozen item that may have been
    /// delivered is left for "delete" (a redaction) and the cancel is `declined`, which the caller reports. The item's
    /// share watch ends first, and a share wait on it with it.
    ///
    /// Deleting the intent is what stops an upload on the wire: the engine cancels a running step whose row left the
    /// store, which closes its request. A cancel that came after a file of the item reached the server, or may have,
    /// keeps the item's row as `withdrawn` with what the server kept (`LeftUploads`), the window's notice until the user
    /// dismisses it, which is a cancel of the row alone; a cancel in time deletes the row. Delete Message on a send that
    /// failed for good after its files reached the server keeps the same notice.
    @discardableResult
    func cancel(_ item: TransactionId, in txn: inout WriteTransaction) throws(StoreFailure) -> QueueCancel {
        shareWatches.release(for: item)
        guard case .found(let record) = try OutgoingRows.record(of: item, in: txn) else {
            return .absent
        }
        switch try frozenness(of: record, in: txn) {
        case .frozen(let header) where header.state == .failed:
            // Delete Message on a send that failed after its files went up (the event was refused): the server keeps
            // them as it keeps a late cancel's, and the row says so the same way.
            let left = try LeftUploads(transfers: transfers).left(by: header, item: item, in: txn)
            _ = try control.cancel(header.id, in: &txn)
            if let left {
                try OutgoingRows.setPhase(.withdrawn(left), of: record, in: &txn)
            } else {
                try removeCancelled(record, in: &txn)
            }
            return .cancelled
        case .editable(let header), .frozen(let header):
            let left = try LeftUploads(transfers: transfers).left(by: header, item: item, in: txn)
            switch try control.cancel(header.id, in: &txn) {
            case .cancelled, .noRow:
                guard let left else {
                    try removeCancelled(record, in: &txn)
                    return .cancelled
                }
                Log.sync.notice("cancelled after an upload reached the server: the item stays as a notice")
                try OutgoingRows.setPhase(.withdrawn(left), of: record, in: &txn)
                return .cancelled
            case .attemptInFlight:
                Log.sync.notice("cancel deferred: a request of the item is on the wire now")
                return .inFlight
            case .bytesFrozen, .alreadySettled, .notThisBuild:
                Log.sync.notice("cancel declined: the item may already have been delivered")
                return .declined
            }
        case .settled:
            if case .sent = record.phase {
                return .declined
            }
            try removeCancelled(record, in: &txn)
            return .cancelled
        case .foreign:
            Log.sync.notice("cancel declined: the item is not a message this build sends")
            return .declined
        }
    }

    /// A replacement of a withdrawn message has no independent meaning or visible row.
    /// Leaving it parked on the cancelled intent would block every later send in the room.
    private func removeCancelled(_ record: OutgoingRecord, in txn: inout WriteTransaction) throws(StoreFailure) {
        if record.kind == .message {
            for row in try txn.query(OutgoingSQL.dependents, record.transaction.rawValue) where row.kind == .edit {
                let edit = try row.record(in: txn)
                guard edit.room == record.room else { continue }
                switch try control.cancel(edit.intent, in: &txn) {
                case .cancelled, .noRow: try OutgoingRows.delete(edit, in: &txn)
                case .attemptInFlight, .alreadySettled, .bytesFrozen, .notThisBuild: break
                }
            }
        }
        try OutgoingRows.delete(record, in: &txn)
    }

    /// Reopens `item`'s parked or failed intent and shows it queued; an item kept unencrypted only when the person said
    /// it may leave unencrypted (`unencrypted`, Send…), so a Try Again or Send Now from a row drawn before the room was
    /// kept unencrypted never sends a message typed in the belief that it would be encrypted.
    func retry(_ item: TransactionId, unencrypted: Bool = false, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .found(let record) = try OutgoingRows.record(of: item, in: txn) else {
            return
        }
        if case .failed(.keptUnencrypted) = record.phase, !unencrypted {
            return
        }
        guard case .reopened = try control.reopen(record.intent, in: &txn) else {
            return
        }
        try OutgoingRows.setPhase(.queued, of: record, in: &txn)
    }

    /// Redacts an event, or an item: an editable item is cancelled instead, a frozen one is redacted after its
    /// `record`.
    func redact(_ redact: RedactCommand, context: ImportedCommandContext, in txn: inout WriteTransaction) throws(StoreFailure) {
        var target = redact.target
        var dependencies: [IntentDependency] = []
        if case .pending(let item) = redact.target {
            if case .found(let record) = try OutgoingRows.record(of: item, in: txn) {
                switch try frozenness(of: record, in: txn) {
                case .editable:
                    try cancel(item, in: &txn)
                    return
                case .frozen(let header):
                    dependencies.append(IntentDependency(target: header.id, kind: .mustSucceedFirst))
                case .settled, .foreign:
                    if case .sent(let event) = record.phase {
                        target = .event(event)
                    }
                }
            } else if case .event(let event) = try TargetResolution.resolve(item, in: txn) {
                target = .event(event)
            } else {
                return
            }
        }
        let payload = RedactPayload(room: redact.room, transaction: redact.transaction, target: target, reason: redact.reason)
        guard case .inserted(let id) = try creator.insert(NewIntent<RedactKind>(command: context, payload: payload, dependencies: dependencies), in: &txn)
        else {
            return
        }
        try OutgoingRows.insert(
            NewOutgoing(
                transaction: redact.transaction, intent: id, room: redact.room, laneSequence: try LanePosition.of(id, in: txn), kind: .redaction,
                target: target, thread: .main, content: JSONObject(members: redact.reason.text.map { [JSONObject.Member(key: "reason", value: .string($0))] } ?? [])),
            in: &txn)
    }

    /// Queues the `m.replace` of `edit` for `target`.
    private func replace(
        _ target: SendTarget, with edit: EditOutgoingCommand, dependencies: [IntentDependency], context: ImportedCommandContext,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let content = Replacement.content(for: edit.content)
        let payload = SendRoomEventPayload(
            room: edit.room, lane: .room, transaction: edit.replacement, eventType: try Replacement.messageType(), target: target, media: .none,
            stage: .fresh)
        guard case .inserted(let id) = try creator.insert(NewIntent<SendRoomEventKind>(command: context, payload: payload, dependencies: dependencies), in: &txn)
        else {
            return
        }
        try OutgoingRows.insert(
            NewOutgoing(
                transaction: edit.replacement, intent: id, room: edit.room, laneSequence: try LanePosition.of(id, in: txn), kind: .edit, target: target,
                thread: .main, content: content),
            in: &txn)
    }
}

/// Where an item's request bytes stand.
enum ItemFrozenness {
    /// No bytes are frozen: edits rewrite, cancels delete.
    case editable(IntentHeader)
    /// The bytes are frozen and count as possibly delivered.
    case frozen(IntentHeader)
    /// The intent ended (succeeded or cancelled).
    case settled
    /// The intent belongs to another kind or build.
    case foreign
}

/// The `m.replace` of an edited message (spec "Event replacements"): a fallback body `* <new body>`, the new
/// content in `m.new_content`, and a relation whose `event_id` the send fills once the original's event is known.
enum Replacement {
    static func content(for new: JSONObject) -> JSONObject {
        var newContent = new
        newContent["m.relates_to"] = nil
        let body: String =
            switch new["body"] {
            case .string(let text): text
            default: ""
            }
        let msgtype: JSONValue = new["msgtype"] ?? "m.text"
        return JSONObject(members: [
            JSONObject.Member(key: "msgtype", value: msgtype), JSONObject.Member(key: "body", value: .string("* " + body)),
            JSONObject.Member(key: "m.new_content", value: .object(newContent)),
            JSONObject.Member(key: "m.relates_to", value: ["rel_type": "m.replace"]),
        ])
    }

    /// `m.room.message`.
    static func messageType() throws(StoreFailure) -> EventType {
        do {
            return try EventType("m.room.message")
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "m.room.message is not an event type"))
        }
    }
}

/// What a cancel of an outgoing item did (`QueueEditing.cancel`).
enum QueueCancel: Sendable, Equatable {
    /// The item is gone, or kept only as a notice of what its uploads left on the server.
    case cancelled
    /// The item may already have been delivered, or it was sent: it stays, and is sent if it was not.
    case declined
    /// Nothing of the item has left this Mac, but a request of it is on the wire now: it stays; a cancel once that
    /// request ended may remove it.
    case inFlight
    /// No outgoing item has that transaction ID.
    case absent
}
