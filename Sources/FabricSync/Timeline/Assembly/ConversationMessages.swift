package import FabricCore
internal import FabricE2EE
internal import FabricJSON
package import FabricProtocol
internal import FabricRichText
package import FabricStore

/// The messages of one room as agent access reads them (agent access 15.4, 6.0, 6.5): a window of the room's main
/// timeline (`TimelineWindows`) assembled into messages, oldest first. An encrypted event shows its decryption
/// (`DecryptedPayloadReader`, which only reads stored results) or, when it has none, `pending` or `failed` and never
/// any text; one decrypted from a device its owner has not cross-signed (`SenderDeviceTrust`), or edited from one, is
/// `unverifiedDevice` with no text or attachment (owner decision 16, answer 5); an edited message shows its confirmed
/// edit's content (`RelationsRead.effectiveContent`); a redacted one is `deleted` with no text; edits, reactions and
/// redactions themselves are not messages; senders the account ignores are left out, as the interface's timeline
/// leaves them out. Whether a message mentions the user is the push rules' highlight (`EventHighlights`), the decision
/// the timeline's mention mark and the counts use. Text is the export projection of the rich-text pipeline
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
        let account = scope.account
        let roomID = room.id
        let assembled = try await scope.readers.read { snapshot throws(StoreFailure) -> [AssembledRow] in
            let own: UserId? =
                if case .bound(let user) = try IdentityBindingStore.user(in: snapshot) { user } else { nil }
            let ignored = Set(try IgnoredUsersReading.list(in: snapshot))
            let trust = try SenderDeviceTrust.read(account: account, in: snapshot)
            let highlights = try own.map { user throws(StoreFailure) in try EventHighlights.prepare(room: roomID, account: user, in: snapshot) }
            let clear = try ClearArrival.room(roomID, in: snapshot)
            return try window.items.map { row throws(StoreFailure) -> AssembledRow in
                switch row.content {
                case .event(let event):
                    guard !ignored.contains(event.sender) else {
                        return AssembledRow(cursor: row.cursor, event: event.id, message: nil, mark: .event)
                    }
                    let assembler = MessageAssembler(
                        cursor: row.cursor, own: own, events: events, trust: trust, highlights: highlights, clear: clear)
                    let message = try assembler.message(event, in: snapshot)
                    return AssembledRow(cursor: row.cursor, event: event.id, message: message, mark: .event)
                case .gap(let gap):
                    return AssembledRow(cursor: row.cursor, event: nil, message: nil, mark: .gap(gap))
                case .boundary:
                    return AssembledRow(cursor: row.cursor, event: nil, message: nil, mark: .start)
                }
            }
        }.value
        return Self.cut(assembled, anchor: anchor, limit: limit, liveEdge: window.liveEdge)
    }

    /// Who sent the room's newest messages, newest first and each once, among the latest `rows` rows of its main
    /// timeline (agent access 15.3: a conversation's members are listed admins first, then by who spoke last); redacted
    /// events and state are not messages.
    package func recentSenders(rows: Int) async throws(StoreFailure) -> [UserId] {
        guard let count = try? WindowRows(min(TimelineWindow.maximumRows, max(rows, 1))) else {
            return []
        }
        let read = try await TimelineWindows(reader: RepositoryReader(readers: scope.readers, area: .timeline, migrations: scope.migrations))
            .window(room: room.id, .latest(count)).value
        guard case .window(let window) = read else {
            return []
        }
        var senders: [UserId] = []
        var seen: Set<UserId> = []
        for row in window.items.reversed() {
            guard case .event(let event) = row.content, event.redaction == .none, Self.messageTypes.contains(event.type.rawValue),
                seen.insert(event.sender).inserted
            else {
                continue
            }
            senders.append(event.sender)
        }
        return senders
    }

    /// The event types a message is built from.
    static let messageTypes: Set<String> = ["m.room.message", "m.room.encrypted", "m.sticker", "m.poll.start", "org.matrix.msc3381.poll.start"]

    /// The `limit` messages a window answers, never across a gap (agent access 15.4: a gap going older returns what is
    /// stored and `older: loading`): the newest of them for the latest window and for one before a cursor, the oldest
    /// for one after a cursor, and those nearest the event for one around it. The cursors are the rows of the first and
    /// last message returned; a page that a gap next to its anchor leaves empty keeps its position, so the same call
    /// reads the messages once Fabric fills the gap. The gaps a walk stopped at that the server can still fill are
    /// named (`fillable`), for the reader to have them filled (6.4). A gap the server cannot fill (`unavailable`: history
    /// purged or not visible, or its attempts used up) is never filled, so a page stops at it as at any gap but its cursor
    /// on that side is the gap itself, which the next page reads past, with `more` on that side: the stored messages
    /// beyond it stay reachable and are never shown as contiguous with those before it. An unavailable gap at the live
    /// end has nothing stored beyond it, so the page reaching it is the latest.
    static func cut(_ rows: [AssembledRow], anchor: MessageAnchor, limit: Int, liveEdge: LiveEdgeState) -> ConversationMessageWindow {
        let last = rows.count - 1
        switch anchor {
        case .latest, .before:
            // The latest window's own gap at the live end says the newest messages are missing (`newer: more`); what
            // is stored before it is still the latest the store holds.
            let passable: GapID? =
                if case .latest = anchor, case .gapAtEnd(let gap) = liveEdge { gap } else { nil }
            let older = MessageWalk(rows, from: last, by: -1, limit: limit, passing: passable)
            let kept = older.messages.reversed().map { rows[$0] }
            let anchorCursor: WindowCursor? = if case .before(let cursor) = anchor { cursor } else { nil }
            let olderCursor = older.beyond(rows, liveEdge: liveEdge) ?? kept.first?.cursor ?? older.resume(in: rows) ?? anchorCursor
            let newerCursor = kept.last?.cursor ?? anchorCursor ?? rows.last?.cursor
            return ConversationMessageWindow(
                messages: kept.compactMap(\.message), older: older.olderValue(rows), newer: Self.newer(after: nil, liveEdge: liveEdge),
                olderCursor: olderCursor, newerCursor: newerCursor, fillable: [older.fillableGap].compactMap { $0 })
        case .after(let cursor):
            let newer = MessageWalk(rows, from: 0, by: 1, limit: limit, passing: nil)
            let kept = newer.messages.map { rows[$0] }
            return ConversationMessageWindow(
                messages: kept.compactMap(\.message), older: .more, newer: Self.newer(after: newer, liveEdge: liveEdge),
                olderCursor: kept.first?.cursor ?? rows.first?.cursor ?? cursor,
                newerCursor: newer.beyond(rows, liveEdge: liveEdge) ?? kept.last?.cursor ?? newer.resume(in: rows) ?? cursor,
                fillable: [newer.fillableGap].compactMap { $0 })
        case .around(let event):
            guard let focus = rows.firstIndex(where: { $0.event == event }) else {
                return ConversationMessageWindow(
                    messages: [], older: .more, newer: .more, olderCursor: rows.first?.cursor, newerCursor: rows.last?.cursor, fillable: [])
            }
            // The focus and the messages before it walk older, those after it walk newer; each side gets half the
            // limit and whatever the other side cannot use.
            let older = MessageWalk(rows, from: focus, by: -1, limit: limit, passing: nil)
            let newer = MessageWalk(rows, from: focus + 1, by: 1, limit: limit, passing: nil)
            let wantOlder = limit - (limit - 1) / 2
            let takeOlder = min(older.messages.count, max(wantOlder, limit - newer.messages.count))
            let takeNewer = min(newer.messages.count, limit - takeOlder)
            let kept = (older.messages.prefix(takeOlder).reversed() + newer.messages.prefix(takeNewer)).map { rows[$0] }
            let olderValue: OlderMessages = takeOlder < older.messages.count ? .more : older.olderValue(rows)
            let newerValue: NewerMessages = takeNewer < newer.messages.count ? .more : Self.newer(after: newer, liveEdge: liveEdge)
            let fillable = (takeOlder < older.messages.count ? [] : [older.fillableGap]) + (takeNewer < newer.messages.count ? [] : [newer.fillableGap])
            let olderBeyond = takeOlder < older.messages.count ? nil : older.beyond(rows, liveEdge: liveEdge)
            let newerBeyond = takeNewer < newer.messages.count ? nil : newer.beyond(rows, liveEdge: liveEdge)
            return ConversationMessageWindow(
                messages: kept.compactMap(\.message), older: olderValue, newer: newerValue, olderCursor: olderBeyond ?? kept.first?.cursor ?? rows[focus].cursor,
                newerCursor: newerBeyond ?? kept.last?.cursor ?? rows[focus].cursor, fillable: fillable.compactMap { $0 })
        }
    }

    /// What lies after the last message of a window: more when a walk towards the newest stopped at a message beyond
    /// the limit or at a gap, except the live end's own gap when the server cannot fill it, which nothing stored lies
    /// beyond; else the live end the window's newest row reached.
    private static func newer(after walk: MessageWalk?, liveEdge: LiveEdgeState) -> NewerMessages {
        switch walk?.stop {
        case .gap(.unavailable)? where walk?.isAtLiveEnd(liveEdge) == true: return .latest
        case .more?, .gap?: return .more
        case .edge?, .boundary?, nil:
            switch liveEdge {
            case .continuous, .sealed: return .latest
            case .gapAtEnd, .notAtLiveEnd: return .more
            }
        }
    }
}

/// The messages met walking a window's rows from one row towards one end, up to `limit` of them and never across a gap
/// or the start of history, and what stopped the walk.
struct MessageWalk {
    /// The rows of the messages met, in walking order.
    let messages: [Int]
    /// What stopped the walk.
    let stop: MessageWalkStop
    /// The row that stopped it, for a gap or a boundary.
    let stoppedAt: Int?
    /// The direction: -1 towards the oldest row, 1 towards the newest.
    let step: Int
    /// The gap that stopped it, for a gap.
    let stoppedGap: GapID?

    /// Walks `rows` from `start` by `step`; the gap `passing` names is walked over.
    init(_ rows: [AssembledRow], from start: Int, by step: Int, limit: Int, passing: GapID?) {
        var messages: [Int] = []
        var stop = MessageWalkStop.edge
        var stoppedAt: Int?
        var stoppedGap: GapID?
        var index = start
        walking: while rows.indices.contains(index) {
            switch rows[index].mark {
            case .event:
                if rows[index].message != nil {
                    guard messages.count < limit else {
                        stop = .more
                        break walking
                    }
                    messages.append(index)
                }
            case .gap(let gap):
                if gap.id != passing {
                    stop = .gap(gap.fill)
                    stoppedAt = index
                    stoppedGap = gap.id
                    break walking
                }
            case .start:
                stop = .boundary
                stoppedAt = index
                break walking
            }
            index += step
        }
        self.messages = messages
        self.stop = stop
        self.stoppedAt = stoppedAt
        self.step = step
        self.stoppedGap = stoppedGap
    }

    /// The gap that stopped the walk when the server can still fill it.
    var fillableGap: GapID? {
        guard case .gap(let fill) = stop, fill != .unavailable else {
            return nil
        }
        return stoppedGap
    }

    /// Where the next page on the walk's side starts when the walk stopped at a gap the server cannot fill: the gap's own
    /// row, which a window before or after it does not include, so that page reads the stored messages beyond the gap;
    /// `nil` for any other stop, and for the live end's own gap, beyond which nothing is stored.
    func beyond(_ rows: [AssembledRow], liveEdge: LiveEdgeState) -> WindowCursor? {
        guard case .gap(.unavailable) = stop, !isAtLiveEnd(liveEdge), let stoppedAt else {
            return nil
        }
        return rows[stoppedAt].cursor
    }

    /// Whether the gap that stopped the walk is the live end's own gap.
    func isAtLiveEnd(_ liveEdge: LiveEdgeState) -> Bool {
        guard case .gapAtEnd(let gap) = liveEdge else {
            return false
        }
        return stoppedGap == gap
    }

    /// Where a page that kept no message resumes: the row next to the gap or boundary that stopped the walk, on the
    /// anchor's side, so the next read starts at that gap again; the far end of the rows when nothing stopped it, so
    /// rows that are no message are passed over; `nil` when no row of the window is on the anchor's side.
    func resume(in rows: [AssembledRow]) -> WindowCursor? {
        guard let stoppedAt else {
            return step < 0 ? rows.first?.cursor : rows.last?.cursor
        }
        let next = stoppedAt - step
        return rows.indices.contains(next) ? rows[next].cursor : nil
    }

    /// What lies before the oldest message of a walk towards the oldest row: more for a message beyond the limit, rows
    /// the window did not reach or a gap the server cannot fill (the next page reads past it, `beyond`), loading for a
    /// gap Fabric can still fill, and the start for the start of history or a room with no rows.
    func olderValue(_ rows: [AssembledRow]) -> OlderMessages {
        switch stop {
        case .more: .more
        case .gap(let fill): fill == .unavailable ? .more : .loading
        case .boundary: .start
        case .edge: rows.isEmpty ? .start : .more
        }
    }
}

/// What stopped a walk over a window's rows.
enum MessageWalkStop: Equatable {
    /// A message beyond the limit.
    case more
    /// A gap, with its fill state.
    case gap(GapFill)
    /// The start of history (a room-start or visibility boundary).
    case boundary
    /// The end of the window's rows.
    case edge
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
    /// The gaps the window stopped at that the server can still fill, which the reader asks Fabric to fill (6.4).
    package let fillable: [GapID]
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
    /// Whether it arrived in clear in a conversation this Mac knows to be encrypted (`ClearArrival`).
    package var clear: ClearArrivalMark = .unmarked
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
    /// It decrypted from a device its owner has not cross-signed, or its edit did: its text is never shown.
    case unverifiedDevice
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

/// An attachment's declared facts, and where its bytes are fetched from (agent access 9: a media read resolves the
/// stored event again and fetches from here, so a handle never carries the source itself).
package struct MessageMedia: Sendable, Hashable {
    /// Its file name.
    package let name: UserText?
    /// Its declared MIME type.
    package let mimeType: String?
    /// Its declared size in bytes.
    package let sizeBytes: Int64?
    /// Its declared width and height in pixels, for a picture or a video.
    package let pixels: PixelSize?
    /// Where the file is fetched from; an encrypted source wins over a plain one. `nil` when the content names none.
    package let source: MediaSource?
    /// Where the sender's thumbnail of it is fetched from, when the content names one.
    package let thumbnail: MediaSource?
    /// The thumbnail's declared MIME type.
    package let thumbnailMimeType: String?

    /// An attachment's facts; a test names only what it reads.
    package init(
        name: UserText?, mimeType: String? = nil, sizeBytes: Int64? = nil, pixels: PixelSize? = nil, source: MediaSource? = nil, thumbnail: MediaSource? = nil,
        thumbnailMimeType: String? = nil
    ) {
        self.name = name
        self.mimeType = mimeType
        self.sizeBytes = sizeBytes
        self.pixels = pixels
        self.source = source
        self.thumbnail = thumbnail
        self.thumbnailMimeType = thumbnailMimeType
    }
}

/// One window row with what it assembled to.
struct AssembledRow: Sendable {
    /// The row's position.
    let cursor: WindowCursor
    /// The event the row holds, for an event row.
    let event: EventId?
    /// The message, `nil` for a row that is no message.
    let message: ConversationMessage?
    /// What the row is.
    let mark: RowMark
}

/// What a window row is.
enum RowMark: Sendable, Equatable {
    /// An event.
    case event
    /// A gap.
    case gap(TimelineGapRow)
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
    /// The trust of the senders' devices.
    let trust: SenderDeviceTrust
    /// The push rules' highlights of the room, absent for a store bound to no one.
    let highlights: EventHighlights?
    /// What this Mac knows of the room's encryption, which marks a message in clear (`ClearArrival`).
    let clear: ClearArrivalRoom

    /// The message `event` is, or `nil` for an event that is not one; a message in clear in a conversation this Mac knows
    /// to be encrypted says so (`ClearArrival`).
    func message(_ event: TimelineEventRow, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ConversationMessage? {
        guard var message = try assembled(event, in: snapshot) else {
            return nil
        }
        if event.type.rawValue != "m.room.encrypted", event.redaction == .none, message.kind != .event {
            let related = try ClearArrival.relation(to: message.replyTo, in: snapshot)
            if try clear.marks(event.nid, type: event.type.rawValue, stateKey: .absent, relation: related, in: snapshot) {
                message.clear = .notEncrypted
            }
        }
        return message
    }

    /// The message `event` is, as it reads before its mark.
    private func assembled(_ event: TimelineEventRow, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ConversationMessage? {
        let outer = try? JSONDocument.parse(event.raw).root
        let outerContent = outer?["content"]
        let isState = outer?["state_key"] != nil
        if isState {
            return events
                ? stateMessage(
                    event, content: outerContent, previous: outer?["unsigned"]?["prev_content"], stateKey: try? outer?.decode(String.self, at: "state_key"))
                : nil
        }
        let relation = outerContent?["m.relates_to"]
        let relationType = try? relation?.decode(String.self, at: "rel_type")
        if relationType == "m.replace" || event.type.rawValue == "m.reaction" || event.type.rawValue == "m.room.redaction" {
            return nil
        }
        let replyTo = try? relation?["m.in_reply_to"]?.decode(EventId.self, at: "event_id")
        let threadRoot = relationType == "m.thread" ? try? relation?.decode(EventId.self, at: "event_id") : nil
        guard event.redaction == .none else {
            guard ["m.room.message", "m.room.encrypted", "m.sticker", "m.poll.start", "org.matrix.msc3381.poll.start"].contains(event.type.rawValue),
                try !RelationsRead.changedAnother(event.nid, in: snapshot)
            else {
                return nil
            }
            return try base(event, kind: .deleted, text: nil, replyTo: nil, threadRoot: nil, decryption: nil, media: nil, mentions: false, in: snapshot)
        }
        let highlighted = try highlights?.highlight(
            of: HighlightCandidate(nid: event.nid, sender: event.sender, type: event.type, redaction: event.redaction, decode: event.decode, raw: event.raw),
            in: snapshot) == .highlighted
        var type = event.type.rawValue
        var content = outerContent
        var unverified = false
        if type == "m.room.encrypted" {
            let decryption = try DecryptedPayloadReader().read(event.nid, in: snapshot)
            // An encrypted reaction or reference (a poll response or end, a verification step) is no message once
            // decrypted; one that is not decrypted says so by its cleartext relation, which the event carries outside
            // its payload, and is left out as its decryption would leave it out.
            let decrypted: Bool = if case .decrypted = decryption { true } else { false }
            if !decrypted, relationType == "m.annotation" || relationType == "m.reference" {
                return nil
            }
            switch decryption {
            case .decrypted(let decrypted):
                guard let contents = try? decrypted.payload.contents() else {
                    return try base(event, kind: .text, text: nil, replyTo: replyTo, threadRoot: threadRoot, decryption: .failed, media: nil, mentions: false, in: snapshot)
                }
                type = contents.type.rawValue
                content = try? contents.content.document().root
                unverified = try trust.unverifiedDevice(of: decrypted, sentBy: event.sender, in: snapshot)
            case .undecryptable:
                return try base(event, kind: .text, text: nil, replyTo: replyTo, threadRoot: threadRoot, decryption: .failed, media: nil, mentions: false, in: snapshot)
            case .noRecord:
                return try base(event, kind: .text, text: nil, replyTo: replyTo, threadRoot: threadRoot, decryption: .pending, media: nil, mentions: false, in: snapshot)
            }
        }
        switch type {
        case "m.room.message":
            var shown = content
            switch try editedContent(of: event.id, in: snapshot) {
            case .unedited: break
            case .edited(let edited): shown = edited
            case .fromUnverifiedDevice: unverified = true
            }
            guard let shown, let message = try? RoomMessageContent(json: shown) else {
                return try base(
                    event, kind: .unsupported, text: nil, replyTo: replyTo, threadRoot: threadRoot, decryption: unverified ? .unverifiedDevice : nil, media: nil,
                    mentions: highlighted, in: snapshot)
            }
            guard !unverified else {
                return try base(
                    event, kind: Self.kind(of: message.kind), text: nil, replyTo: replyTo, threadRoot: threadRoot, decryption: .unverifiedDevice, media: nil,
                    mentions: highlighted, in: snapshot)
            }
            let text = PlainProjection.text(of: RichContent.document(for: message), for: .export, names: NoMentionNames())
            return try base(
                event, kind: Self.kind(of: message.kind), text: text, replyTo: replyTo, threadRoot: threadRoot, decryption: nil, media: Self.media(of: message.kind),
                mentions: highlighted, in: snapshot)
        case "m.sticker":
            let body = unverified ? nil : try? content?.decode(String.self, at: "body")
            return try base(
                event, kind: .sticker, text: body.map(UserText.init), replyTo: replyTo, threadRoot: threadRoot, decryption: unverified ? .unverifiedDevice : nil,
                media: nil, mentions: highlighted, in: snapshot)
        case "m.poll.start", "org.matrix.msc3381.poll.start":
            let question = unverified ? nil : (content.flatMap { try? PollStartContent(json: $0) })?.poll.question.plainText
            return try base(
                event, kind: .poll, text: question.map(UserText.init), replyTo: replyTo, threadRoot: threadRoot, decryption: unverified ? .unverifiedDevice : nil,
                media: nil, mentions: highlighted, in: snapshot)
        default:
            return nil
        }
    }

    /// A membership, name or topic change as a message of kind `event`, its text Fabric's sentence with the names the
    /// event carries; other state, and a member event that changes nothing the timeline tells, is not shown.
    private func stateMessage(_ event: TimelineEventRow, content: JSONView?, previous: JSONView?, stateKey: String?) -> ConversationMessage? {
        let text: String
        switch event.type.rawValue {
        case "m.room.member":
            guard let sentence = MemberSentence.text(content: content, previous: previous, target: stateKey ?? "", sender: event.sender.rawValue) else {
                return nil
            }
            text = sentence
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

    /// The `m.new_content` of the confirmed edit of `event`, decrypted when the edit is encrypted; `unedited` when it has
    /// none or the edit cannot be read, and `fromUnverifiedDevice` when the edit decrypted from a device its owner has
    /// not cross-signed, whose text is never shown.
    private func editedContent(of event: EventId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> EditedContent {
        guard case .computed(let effective) = try RelationsRead.effectiveContent(of: event, in: snapshot), case .edited(let editing) = effective.edit,
            case .interned(let reference) = try snapshot.lookup(editing), let stored = try snapshot.query(RelationEventQuery.byNid, reference.nid).first
        else {
            return .unedited
        }
        guard stored.type == "m.room.encrypted" else {
            return (try? JSONDocument.parse(stored.raw).root)?["content"]?["m.new_content"].map(EditedContent.edited) ?? .unedited
        }
        guard case .decrypted(let decrypted) = try DecryptedPayloadReader().read(reference.nid, in: snapshot), let contents = try? decrypted.payload.contents()
        else {
            return .unedited
        }
        if case .interned(let sender) = try snapshot.identifier(of: stored.sender), try trust.unverifiedDevice(of: decrypted, sentBy: sender, in: snapshot) {
            return .fromUnverifiedDevice
        }
        return (try? contents.content.document().root)?["m.new_content"].map(EditedContent.edited) ?? .unedited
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
            let info = media.info
            let mimeType: String? = if case .hint(let type)? = info?.mimeType { type.rawValue } else { nil }
            let size: Int64? = if case .valid(let count)? = info?.byteCount { count.value } else { nil }
            let pixels: PixelSize? = if case .valid(let pixels)? = info?.size { pixels } else { nil }
            let thumbnailType: String? = if case .hint(let type)? = info?.thumbnailInfo?.mimeType { type.rawValue } else { nil }
            return MessageMedia(
                name: media.filename.map(UserText.init), mimeType: mimeType, sizeBytes: size, pixels: pixels, source: media.source,
                thumbnail: info?.thumbnailSource, thumbnailMimeType: thumbnailType)
        case .text, .emote, .notice, .location, .serverNotice, .keyVerificationRequest, .unknown:
            return nil
        }
    }
}

/// The content a message shows after its confirmed edit.
private enum EditedContent {
    /// Not edited, or the edit cannot be read: the message's own content.
    case unedited
    /// The edit's `m.new_content`.
    case edited(JSONView)
    /// The edit decrypted from a device its owner has not cross-signed.
    case fromUnverifiedDevice
}

/// The sentence of an `m.room.member` change (agent access 15.4), from the membership it replaced
/// (`unsigned.prev_content`, `leave` when absent) to the one it states, as the interface's timeline tells the same
/// change (`MembershipTable`): a join after a join is a display name or avatar change, a leave after a ban an unban, a
/// leave after an invitation a declined or withdrawn invitation; a change the timeline does not tell has no sentence.
enum MemberSentence {
    /// The sentence for `target`'s change that `sender` made, or `nil` when there is none.
    static func text(content: JSONView?, previous: JSONView?, target: String, sender: String) -> String? {
        let membership = (try? content?.decode(String.self, at: "membership")) ?? ""
        let before = (try? previous?.decode(String.self, at: "membership")) ?? "leave"
        let bySelf = target == sender
        switch (before, membership) {
        case ("knock", "invite"): return "\(target)'s request to join was accepted"
        case (_, "invite"): return before == "leave" ? "\(target) was invited" : nil
        case ("join", "join"): return profileChange(content: content, previous: previous, target: target)
        case ("ban", "join"), ("knock", "join"): return nil
        case (_, "join"): return "\(target) joined"
        case ("invite", "leave"): return bySelf ? "\(target) declined the invitation" : "\(target)'s invitation was withdrawn"
        case ("join", "leave"): return bySelf ? "\(target) left" : "\(target) was removed"
        case ("ban", "leave"): return "\(target) was unbanned"
        case ("knock", "leave"): return bySelf ? "\(target) withdrew their request to join" : "\(target)'s request to join was declined"
        case (_, "leave"): return nil
        case ("join", "ban"): return "\(target) was removed and banned"
        case ("ban", "ban"): return nil
        case (_, "ban"): return "\(target) was banned"
        case ("invite", "knock"): return "\(target) asked to join again"
        case ("leave", "knock"): return "\(target) asked to join"
        default: return nil
        }
    }

    /// What a join after a join changed: the display name first, else the avatar; `nil` when neither changed.
    private static func profileChange(content: JSONView?, previous: JSONView?, target: String) -> String? {
        let name = nonEmpty(content, "displayname")
        let previousName = nonEmpty(previous, "displayname")
        if name != previousName {
            switch name {
            case .some(let name): return previousName == nil ? "\(target) set their display name to \(name)" : "\(target) changed their display name to \(name)"
            case .none: return "\(target) removed their display name"
            }
        }
        let avatar = nonEmpty(content, "avatar_url")
        let previousAvatar = nonEmpty(previous, "avatar_url")
        guard avatar != previousAvatar else {
            return nil
        }
        return avatar == nil ? "\(target) removed their avatar" : "\(target) changed their avatar"
    }

    /// The non-empty string member `key` of `object`.
    private static func nonEmpty(_ object: JSONView?, _ key: String) -> String? {
        guard let text = try? object?.decode(String.self, at: JSONKey(key)), !text.isEmpty else {
            return nil
        }
        return text
    }
}
