package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork

/// Sends one room event (DC 12.1, backbone 10.4): text, emote, notice, location, poll, sticker, reply, thread
/// reply, reaction, call signalling and media, each with the target room captured at creation (C33).
///
/// The producer builds the content from `JSONValue` (unknown keys kept), generates the transaction ID once
/// (`TransactionId.generate()`, backbone 4.5) and renders the echo from the in-memory submission at once
/// (`OutgoingSubmissions`, DC 12.8); the owner imports it into one `sync.sendRoomEvent` intent and its
/// `outgoing` row in the same transaction.
///
/// ```swift
/// let send = SendRoomEventCommand(room: room, transaction: .generate(), eventType: message, content: ["msgtype": "m.text", "body": "hi"])
/// let command = try Command(send, lane: send.queue, origin: .ui)
/// ```
package struct SendRoomEventCommand: CommandPayload {
    /// `sync.sendRoomEvent`.
    package static let kind = CommandKindID("sync.sendRoomEvent")

    package let room: RoomId
    /// The item's identity for life and the `txnId` of its `PUT`.
    package let transaction: TransactionId
    /// The room's lane or a call's signalling lane.
    package let lane: SendLane
    /// The plaintext event type.
    package let eventType: EventType
    /// The content object (for media without `url`, `file` and the thumbnail's URI, which the send adds).
    package let content: JSONObject
    /// What it sends, for the echo and the summaries.
    package let kind: OutgoingKind
    /// What it relates to.
    package let target: SendTarget
    /// The timeline it is sent into.
    package let thread: SendThread
    /// The staged files of a media message.
    package let attachment: SendAttachment

    /// A replacement includes both the fallback and the new content. Check the encoded
    /// event with the send pipeline's allowance while the editor still holds the text.
    package func exceedsEditLimit(sender: UserId) -> Bool {
        kind == .edit && SendSize.of(content, type: eventType, room: room, sender: sender) >= SendSize.limit
    }

    package init(
        room: RoomId, transaction: TransactionId, lane: SendLane = .room, eventType: EventType, content: JSONObject,
        kind: OutgoingKind = .message, target: SendTarget = .none, thread: SendThread = .main, attachment: SendAttachment = .none
    ) {
        self.room = room
        self.transaction = transaction
        self.lane = lane
        self.eventType = eventType
        self.content = content
        self.kind = kind
        self.target = target
        self.thread = thread
        self.attachment = attachment
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        transaction = try json.decode(TransactionId.self, at: "txn")
        lane = try json.decode(SendLane.self, at: "lane")
        eventType = try json.decode(EventType.self, at: "type")
        guard case .object(let object) = try json.member("content").value() else {
            throw SendText.violation("sync.send.content")
        }
        content = object
        kind = try OutgoingKind.decode(json, at: "kind")
        target = try json.decode(SendTarget.self, at: "target")
        thread = try json.decode(SendThread.self, at: "thread")
        attachment = try json.decode(SendAttachment.self, at: "attachment")
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        [
            "room": room.jsonValue(), "txn": transaction.jsonValue(), "lane": lane.jsonValue(), "type": eventType.jsonValue(),
            "content": .object(content), "kind": kind.json, "target": target.jsonValue(), "thread": thread.jsonValue(),
            "attachment": attachment.jsonValue(),
        ]
    }

    /// The engine lane the command is ordered in (inbox and intent alike).
    package var queue: Lane {
        lane.lane(in: room)
    }
}

/// Imports `SendRoomEventCommand`: one intent on the item's lane and its `outgoing` row at the intent's lane
/// position, in the import transaction (DC 5.6, 12.3).
///
/// A relation to an item still in the queue depends on that item's intent (`mustSucceedFirst`, DC 12.2); a
/// relation to an item already sent names the event it became; one to a cancelled item stays pending and
/// fails in `prepare`.
///
/// The emoji the send uses count once the server has taken it (`SendRecording`), not here: a message cancelled or
/// refused before it leaves counts nothing.
package struct SendRoomEventHandler: CommandHandler {
    package typealias Payload = SendRoomEventCommand
    /// Creates the intent; its registry holds `SendRoomEventKind`.
    let creator: IntentCreator
    private let queue: QueueEditing?

    /// Used by the send pipeline and account-owned wrappers that record local context in the same import.
    package init(creator: IntentCreator) {
        self.creator = creator
        queue = nil
    }

    init(queue: QueueEditing) {
        creator = queue.creator
        self.queue = queue
    }

    /// Creates the intent and its row.
    package func handle(_ command: ImportedCommand<SendRoomEventCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        let send = command.payload
        var target = send.target
        var dependencies: [IntentDependency] = []
        if case .pending(let pending) = send.target {
            switch try TargetResolution.resolve(pending, in: txn) {
            case .event(let event):
                target = .event(event)
            case .notSentYet:
                if case .found(let record) = try OutgoingRows.record(of: pending, in: txn) {
                    // Import and freeze share a transaction boundary. Before the freeze the
                    // original can carry the correction itself. Afterwards the ordinary edit
                    // waits on its target, preserving formatting and mention deltas.
                    if send.kind == .edit, record.room != send.room || record.kind != .message { return }
                    if send.kind == .edit, let queue,
                        case .object(let revision)? = send.content["m.new_content"],
                        case .editable = try queue.frozenness(of: record, in: txn) {
                        queue.shareWatches.release(for: record.transaction)
                        try queue.revise(record, with: revision, in: &txn)
                        return
                    }
                    dependencies.append(IntentDependency(target: record.intent, kind: .mustSucceedFirst))
                }
            case .gone:
                // The original was cancelled while this edit was still in the inbox.
                if send.kind == .edit { return }
            }
        }
        let payload = SendRoomEventPayload(
            room: send.room, lane: send.lane, transaction: send.transaction, eventType: send.eventType, target: target,
            media: SendMedia(send.attachment), stage: .fresh, inboxSequence: command.context.sequence.value)
        let new = NewIntent<SendRoomEventKind>(command: command.context, payload: payload, dependencies: dependencies)
        guard case .inserted(let id) = try creator.insert(new, in: &txn) else {
            return
        }
        try OutgoingRows.insert(
            NewOutgoing(
                transaction: send.transaction, intent: id, room: send.room, laneSequence: try LanePosition.of(id, in: txn), kind: send.kind,
                target: target, thread: send.thread, content: send.content),
            in: &txn)
    }
}

/// The lane position the engine gave a new intent, the display order of its item (DC 12.2).
enum LanePosition {
    /// The position of `intent`, which must sit in a serial lane.
    static func of(_ intent: IntentID, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Int64 {
        guard case .found(let header) = try IntentRecords.header(of: intent, in: txn), case .serial(_, let position) = header.lane else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "a send intent outside a serial lane"))
        }
        return position
    }
}
