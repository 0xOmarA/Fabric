package import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricProtocol
internal import FabricRichText
package import FabricStore

/// The messages of one room as agent access reads them (agent access 15.4, 6.0, 6.5): a window of the room's main
/// timeline (`TimelineWindows`) assembled into messages, oldest first. An encrypted event shows its decryption
/// (`DecryptedPayloadReader`, which only reads stored results) or, when it has none, `pending` or `failed` and never
/// any text; an edited message shows its confirmed edit's content (`RelationsRead.effectiveContent`); a redacted one is
/// `deleted` with no text; edits, reactions and redactions themselves are not messages; senders the account ignores
/// are left out, as the interface's timeline leaves them out. Text is the export projection of the rich-text pipeline
/// (`PlainProjection`, `.export`), the Markdown a copy of the message gives.
///
/// Built only for a room the grant's resolver returned (`AgentRoomReadable`).
///
/// ```swift
/// let window = try await account.room(ConversationMessages.self, in: room).window(.latest, limit: 30, events: false)
/// ```
package struct ConversationMessages: AgentRoomReadable {
    /// The account's readers and migrations.
    private let scope: AccountReadScope
    /// The room.
    private let room: VisibleRoom

    /// The messages of `room` over `scope`.
    package init(scope: AccountReadScope, room: VisibleRoom) {
        self.scope = scope
        self.room = room
    }

    /// Up to `limit` messages of the window `anchor` asks for (state changes too with `events`), and where the next
    /// windows start; `nil` when `anchor` is an event the room's timeline has not placed.
    package func window(_ anchor: MessageAnchor, limit: Int, events: Bool) async throws(StoreFailure) -> ConversationMessageWindow? {
        let rows = min(TimelineWindow.maximumRows, max(limit * 4, 40))
        guard let count = try? WindowRows(rows) else {
            return nil
        }
        let request: WindowRequest =
            switch anchor {
            case .latest: .latest(count)
            case .before(let cursor): .before(cursor, count)
            case .after(let cursor): .after(cursor, count)
            case .around(let event): .around(event, count)
            }
        let read = try await TimelineWindows(reader: RepositoryReader(readers: scope.readers, area: .timeline, migrations: scope.migrations))
            .window(room: room.id, request).value
        guard case .window(let window) = read else {
            return nil
        }
        let assembled = try await scope.readers.read { snapshot throws(StoreFailure) -> [AssembledRow] in
            let own: UserId? =
                if case .bound(let user) = try IdentityBindingStore.user(in: snapshot) { user } else { nil }
            let ignored = Set(try IgnoredUsersReading.list(in: snapshot))
            return try window.items.map { row throws(StoreFailure) -> AssembledRow in
                switch row.content {
                case .event(let event):
                    guard !ignored.contains(event.sender) else {
                        return AssembledRow(cursor: row.cursor, message: nil, mark: .event)
                    }
                    return AssembledRow(cursor: row.cursor, message: try MessageAssembler(cursor: row.cursor, own: own, events: events).message(event, in: snapshot), mark: .event)
                case .gap:
                    return AssembledRow(cursor: row.cursor, message: nil, mark: .gap)
                case .boundary:
                    return AssembledRow(cursor: row.cursor, message: nil, mark: .start)
                }
            }
        }.value
        return Self.cut(assembled, anchor: anchor, limit: limit, liveEdge: window.liveEdge)
    }

    /// The `limit` messages a window answers: the newest of them for the latest window and for one before a cursor,
    /// the oldest for one after a cursor, and those nearest the event for one around it; the cursors are the rows of
    /// the first and last message returned.
    private static func cut(_ rows: [AssembledRow], anchor: MessageAnchor, limit: Int, liveEdge: LiveEdgeState) -> ConversationMessageWindow {
        let indices = rows.indices.filter { rows[$0].message != nil }
        let kept: ArraySlice<Int>
        switch anchor {
        case .latest, .before: kept = indices.suffix(limit)
        case .after: kept = indices.prefix(limit)
        case .around(let event):
            let focus = indices.firstIndex { rows[$0].message?.id == event } ?? indices.count / 2
            let start = max(0, min(focus - limit / 2, indices.count - limit))
            kept = indices[start..<min(indices.count, start + limit)]
        }
        let messages = kept.compactMap { rows[$0].message }
        let first = kept.first
        let last = kept.last
        // Before the first message: a message left out means more; else a gap Fabric has not filled, the start of
        // history, or rows the window did not reach.
        let before = first.map { rows[..<$0] } ?? rows[...]
        let older: OlderMessages
        if before.contains(where: { $0.message != nil }) {
            older = .more
        } else if before.contains(where: { $0.mark == .gap }) {
            older = .loading
        } else if rows.isEmpty || rows.first?.mark == .start {
            older = .start
        } else {
            older = .more
        }
        let after = last.map { rows[($0 + 1)...] } ?? rows[rows.endIndex...]
        let newer: NewerMessages
        if after.contains(where: { $0.message != nil }) {
            newer = .more
        } else {
            switch liveEdge {
            case .continuous, .sealed: newer = .latest
            case .gapAtEnd, .notAtLiveEnd: newer = .more
            }
        }
        let olderCursor = first.map { rows[$0].cursor } ?? rows.first?.cursor
        let newerCursor = last.map { rows[$0].cursor } ?? rows.last?.cursor
        return ConversationMessageWindow(messages: messages, older: older, newer: newer, olderCursor: olderCursor, newerCursor: newerCursor)
    }
}

/// Which window `ConversationMessages` reads.
package enum MessageAnchor: Sendable, Hashable {
    /// The newest messages.
    case latest
    /// The messages before a row.
    case before(WindowCursor)
    /// The messages after a row.
    case after(WindowCursor)
    /// The messages around an event.
    case around(EventId)
}

/// A window of messages and where the next windows start.
package struct ConversationMessageWindow: Sendable {
    /// The messages, oldest first.
    package let messages: [ConversationMessage]
    /// What lies before the first message.
    package let older: OlderMessages
    /// What lies after the last message.
    package let newer: NewerMessages
    /// The row the next older window starts before.
    package let olderCursor: WindowCursor?
    /// The row the next newer window starts after.
    package let newerCursor: WindowCursor?
}

/// What lies before a window's first message.
package enum OlderMessages: Sendable, Hashable {
    /// More stored messages.
    case more
    /// A gap Fabric has not filled yet.
    case loading
    /// The start of the history Fabric can reach.
    case start
}

/// What lies after a window's last message.
package enum NewerMessages: Sendable, Hashable {
    /// More messages.
    case more
    /// The newest message.
    case latest
}

/// One message as agent access shows it.
package struct ConversationMessage: Sendable, Hashable {
    /// Its row's position, where a window that starts at it begins.
    package let cursor: WindowCursor
    /// The event.
    package let id: EventId
    /// Its sender.
    package let sender: UserId
    /// When it was sent, on its server's clock.
    package let at: ServerInstant
    /// What kind of message it is.
    package let kind: MessageKindValue
    /// Its text as Markdown, absent when it has none or cannot be read.
    package let text: UserText?
    /// The message it replies to.
    package let replyTo: EventId?
    /// The thread it belongs to.
    package let threadRoot: EventId?
    /// How many replies its thread has, for a thread's root.
    package let threadReplies: Int64?
    /// Whether it was edited.
    package let edited: Bool
    /// Its reactions.
    package let reactions: [MessageReaction]
    /// Whether it mentions the account's user.
    package let mentionsYou: Bool
    /// Why it carries no text, for an encrypted message.
    package let decryption: MessageDecryption?
    /// Its attachment's facts.
    package let media: MessageMedia?
}

/// A message's kind (agent access 15.4).
package enum MessageKindValue: String, Sendable, Hashable, CaseIterable {
    /// `m.text`.
    case text
    /// `m.emote`.
    case emote
    /// `m.notice`.
    case notice
    /// `m.image`.
    case image
    /// `m.video`.
    case video
    /// `m.audio`.
    case audio
    /// `m.file`.
    case file
    /// `m.location`.
    case location
    /// `m.sticker`.
    case sticker
    /// A poll.
    case poll
    /// A membership, name or topic change.
    case event
    /// A redacted message.
    case deleted
    /// Anything else.
    case unsupported
}

/// Why an encrypted message carries no text.
package enum MessageDecryption: Sendable, Hashable {
    /// Its key has not arrived.
    case pending
    /// It cannot be decrypted.
    case failed
}

/// One reaction key of a message.
package struct MessageReaction: Sendable, Hashable {
    /// The key.
    package let key: UserText
    /// How many people reacted with it.
    package let count: Int64
    /// Whether the account's user is one of them.
    package let includesYou: Bool
}

/// An attachment's declared facts.
package struct MessageMedia: Sendable, Hashable {
    /// Its file name.
    package let name: UserText?
    /// Its declared MIME type.
    package let mimeType: String?
    /// Its declared size in bytes.
    package let sizeBytes: Int64?
}

/// One window row with what it assembled to.
private struct AssembledRow: Sendable {
    /// The row's position.
    let cursor: WindowCursor
    /// The message, `nil` for a row that is no message.
    let message: ConversationMessage?
    /// What the row is.
    let mark: RowMark
}

/// What a window row is.
private enum RowMark: Sendable, Hashable {
    /// An event.
    case event
    /// A gap.
    case gap
    /// The start of history.
    case start
}

/// Builds one message from a stored event row.
private struct MessageAssembler {
    /// The row's position.
    let cursor: WindowCursor
    /// The account's user.
    let own: UserId?
    /// Whether membership, name and topic changes are messages.
    let events: Bool

    /// The message `event` is, or `nil` for an event that is not one.
    func message(_ event: TimelineEventRow, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ConversationMessage? {
        let outer = try? JSONDocument.parse(event.raw).root
        let outerContent = outer?["content"]
        let isState = outer?["state_key"] != nil
        if isState {
            return events ? stateMessage(event, content: outerContent, stateKey: try? outer?.decode(String.self, at: "state_key")) : nil
        }
        let relation = outerContent?["m.relates_to"]
        let relationType = try? relation?.decode(String.self, at: "rel_type")
        if relationType == "m.replace" || event.type.rawValue == "m.reaction" || event.type.rawValue == "m.room.redaction" {
            return nil
        }
        let replyTo = try? relation?["m.in_reply_to"]?.decode(EventId.self, at: "event_id")
        let threadRoot = relationType == "m.thread" ? try? relation?.decode(EventId.self, at: "event_id") : nil
        guard event.redaction == .none else {
            guard ["m.room.message", "m.room.encrypted", "m.sticker", "m.poll.start", "org.matrix.msc3381.poll.start"].contains(event.type.rawValue) else {
                return nil
            }
            return try base(event, kind: .deleted, text: nil, replyTo: nil, threadRoot: nil, decryption: nil, media: nil, mentions: false, in: snapshot)
        }
        var type = event.type.rawValue
        var content = outerContent
        if type == "m.room.encrypted" {
            switch try DecryptedPayloadReader().read(event.nid, in: snapshot) {
            case .decrypted(let decrypted):
                guard let contents = try? decrypted.payload.contents() else {
                    return try base(event, kind: .text, text: nil, replyTo: replyTo, threadRoot: threadRoot, decryption: .failed, media: nil, mentions: false, in: snapshot)
                }
                type = contents.type.rawValue
                content = try? contents.content.document().root
            case .undecryptable:
                return try base(event, kind: .text, text: nil, replyTo: replyTo, threadRoot: threadRoot, decryption: .failed, media: nil, mentions: false, in: snapshot)
            case .noRecord:
                return try base(event, kind: .text, text: nil, replyTo: replyTo, threadRoot: threadRoot, decryption: .pending, media: nil, mentions: false, in: snapshot)
            }
        }
        switch type {
        case "m.room.message":
            let shown = try editedContent(of: event.id, in: snapshot) ?? content
            guard let shown, let message = try? RoomMessageContent(json: shown) else {
                return try base(event, kind: .unsupported, text: nil, replyTo: replyTo, threadRoot: threadRoot, decryption: nil, media: nil, mentions: false, in: snapshot)
            }
            let text = PlainProjection.text(of: RichContent.document(for: message), for: .export, names: NoMentionNames())
            let mentions = own.map { message.mentions?.userIds?.contains($0) ?? false } ?? false
            return try base(
                event, kind: Self.kind(of: message.kind), text: text, replyTo: replyTo, threadRoot: threadRoot, decryption: nil, media: Self.media(of: message.kind),
                mentions: mentions, in: snapshot)
        case "m.sticker":
            let body = try? content?.decode(String.self, at: "body")
            return try base(event, kind: .sticker, text: body.map(UserText.init), replyTo: replyTo, threadRoot: threadRoot, decryption: nil, media: nil, mentions: false, in: snapshot)
        case "m.poll.start", "org.matrix.msc3381.poll.start":
            let question = (content.flatMap { try? PollStartContent(json: $0) })?.poll.question.plainText
            return try base(event, kind: .poll, text: question.map(UserText.init), replyTo: replyTo, threadRoot: threadRoot, decryption: nil, media: nil, mentions: false, in: snapshot)
        default:
            return nil
        }
    }

    /// A membership, name or topic change as a message of kind `event`, its text Fabric's sentence with the names the
    /// event carries; other state is not shown.
    private func stateMessage(_ event: TimelineEventRow, content: JSONView?, stateKey: String?) -> ConversationMessage? {
        let text: String
        switch event.type.rawValue {
        case "m.room.member":
            let membership = (try? content?.decode(String.self, at: "membership")) ?? ""
            let target = stateKey ?? ""
            switch membership {
            case "join": text = target == event.sender.rawValue ? "\(target) joined" : "\(target) was added"
            case "leave": text = target == event.sender.rawValue ? "\(target) left" : "\(target) was removed"
            case "invite": text = "\(target) was invited"
            case "ban": text = "\(target) was banned"
            case "knock": text = "\(target) asked to join"
            default: return nil
            }
        case "m.room.name":
            text = "The conversation was renamed to \((try? content?.decode(String.self, at: "name")) ?? "")"
        case "m.room.topic":
            text = "The topic was changed to \((try? content?.decode(String.self, at: "topic")) ?? "")"
        default:
            return nil
        }
        return ConversationMessage(
            cursor: cursor, id: event.id, sender: event.sender, at: event.originTimestamp, kind: .event, text: UserText(text), replyTo: nil, threadRoot: nil, threadReplies: nil,
            edited: false, reactions: [], mentionsYou: false, decryption: nil, media: nil)
    }

    /// A message with its relations read: thread replies, edit and reactions.
    private func base(
        _ event: TimelineEventRow, kind: MessageKindValue, text: UserText?, replyTo: EventId?, threadRoot: EventId?, decryption: MessageDecryption?,
        media: MessageMedia?, mentions: Bool, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> ConversationMessage {
        let replies: Int64? =
            switch try RelationsRead.threadSummary(of: event.id, in: snapshot) {
            case .noReplies: nil
            case .summary(let summary):
                switch summary.replies {
                case .exact(let count): count
                case .approximate(let atLeast): atLeast
                }
            }
        let edited: Bool =
            if case .computed(let effective) = try RelationsRead.effectiveContent(of: event.id, in: snapshot), case .edited = effective.edit { true } else { false }
        let reactions = try RelationsRead.reactions(on: event.id, in: snapshot).map { group in
            MessageReaction(key: UserText(group.key), count: group.count, includesYou: group.own != .none)
        }
        return ConversationMessage(
            cursor: cursor, id: event.id, sender: event.sender, at: event.originTimestamp, kind: kind, text: text, replyTo: replyTo, threadRoot: threadRoot,
            threadReplies: replies, edited: edited, reactions: reactions, mentionsYou: mentions, decryption: decryption, media: media)
    }

    /// The `m.new_content` of the confirmed edit of `event`, decrypted when the edit is encrypted; `nil` when it has none
    /// or the edit cannot be read.
    private func editedContent(of event: EventId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JSONView? {
        guard case .computed(let effective) = try RelationsRead.effectiveContent(of: event, in: snapshot), case .edited(let editing) = effective.edit,
            case .interned(let reference) = try snapshot.lookup(editing), let stored = try snapshot.query(RelationEventQuery.byNid, reference.nid).first
        else {
            return nil
        }
        guard stored.type == "m.room.encrypted" else {
            return (try? JSONDocument.parse(stored.raw).root)?["content"]?["m.new_content"]
        }
        guard case .decrypted(let decrypted) = try DecryptedPayloadReader().read(reference.nid, in: snapshot), let contents = try? decrypted.payload.contents()
        else {
            return nil
        }
        return (try? contents.content.document().root)?["m.new_content"]
    }

    /// The kind of a message's `msgtype`.
    private static func kind(of kind: MessageKind) -> MessageKindValue {
        switch kind {
        case .text: .text
        case .emote: .emote
        case .notice, .serverNotice: .notice
        case .image: .image
        case .video: .video
        case .audio: .audio
        case .file: .file
        case .location: .location
        case .keyVerificationRequest, .unknown: .unsupported
        }
    }

    /// An attachment's declared facts.
    private static func media(of kind: MessageKind) -> MessageMedia? {
        switch kind {
        case .image(let media), .video(let media), .audio(let media), .file(let media):
            return MessageMedia(name: media.filename.map(UserText.init), mimeType: nil, sizeBytes: nil)
        case .text, .emote, .notice, .location, .serverNotice, .keyVerificationRequest, .unknown:
            return nil
        }
    }
}
