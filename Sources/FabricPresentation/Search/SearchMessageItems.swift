package import FabricCore
package import FabricE2EE
package import FabricStore
internal import FabricSync
internal import FabricRichText
internal import FabricProtocol
internal import Foundation

/// The shown message and the room's known names for the people it mentions.
nonisolated package struct SearchMessageItem: Sendable {
    /// The classified message.
    package let row: TimelineItem
    /// The people its pills name, read in the same snapshot.
    package let mentionedNames: [UserId: UserText]

    /// A message of these parts.
    package init(row: TimelineItem, mentionedNames: [UserId: UserText]) {
        self.row = row
        self.mentionedNames = mentionedNames
    }
}

/// The messages of a page's hits as their conversations show them (the owner's report of 2026-11-18: a result's text is
/// drawn by the code that draws the message in the conversation): each hit's stored event read and classified as the
/// transcript, the Pins tab and the Mentions list classify it, so a result draws its pills, links, code, emoji,
/// formatting and its sender's picture as the conversation does.
nonisolated package protocol SearchMessageItemReading: Sendable {
    /// The timeline items of `records` this Mac holds, by event; a hit it cannot read is left out (its card falls back
    /// to the record's text).
    func items(of records: [SearchPageRecord]) async -> [EventId: SearchMessageItem]
}

/// The items read from the account's store.
nonisolated package struct StoreSearchMessageItems: SearchMessageItemReading {
    /// The store's readers.
    private let readers: ReaderPool
    /// The account's own device, whose user decides what is the account's.
    private let own: OwnDevice
    /// The times' formatter.
    private let formatter: TimeFormatter

    /// Items read through `readers` for `own`, their times by `formatter`.
    package init(readers: ReaderPool, own: OwnDevice, formatter: TimeFormatter) {
        self.readers = readers
        self.own = own
        self.formatter = formatter
    }

    /// The items of `records`, read in one snapshot.
    package func items(of records: [SearchPageRecord]) async -> [EventId: SearchMessageItem] {
        let own = own
        let formatter = formatter
        let read = try? await readers.read { snapshot throws(StoreFailure) -> [EventId: SearchMessageItem] in
            var items: [EventId: SearchMessageItem] = [:]
            var names: [RoomId: SenderNames] = [:]
            var contexts: [RoomId: (ClearArrivalRoom, ServerNoticeRoom)] = [:]
            for record in records {
                let context: (ClearArrivalRoom, ServerNoticeRoom)
                if let cached = contexts[record.room] {
                    context = cached
                } else {
                    guard case .interned(let nid) = try snapshot.lookup(record.room) else { continue }
                    context = (try ClearArrival.room(record.room, in: snapshot), try ServerNoticeRoom.of(nid, in: snapshot))
                    contexts[record.room] = context
                }
                let source = try SourceEventReader(
                    room: record.room, own: own, clear: context.0, names: names[record.room] ?? SenderNames()
                ).referenced(record.event, in: snapshot)
                names[record.room] = source.names
                let classifier = EventClassifier(
                    account: own.user, thread: .main, serverNotices: context.1, formatter: formatter)
                if case .shown(let content) = classifier.referenced(source.source) {
                    var mentioned: [UserId: UserText] = [:]
                    if case .stored(let event) = source.source {
                        var roomNames = source.names
                        mentioned = try MentionedPeople.names(in: [event], room: record.room, names: &roomNames, snapshot: snapshot).named
                        names[record.room] = roomNames
                    }
                    // The card's count pills read the replies and reactions the conversation shows.
                    let reactions = try RelationsRead.reactions(on: record.event, in: snapshot).map { group in
                        let own: OwnReactionMark = switch group.own {
                        case .none: .none
                        case .confirmed(let annotation): .reacted(annotation)
                        case .outgoing(let transaction): .sending(transaction)
                        }
                        return ReactionItem(key: group.key, count: group.count, own: own)
                    }
                    let thread: ThreadMark = switch try RelationsRead.threadSummary(of: record.event, in: snapshot) {
                    case .noReplies: .none
                    case .summary(let summary): .root(replies: summary.replies, participation: .no)
                    }
                    let row = TimelineItem(id: .item(.event(record.event)), content: content).withHeader { header in
                        header.reactions = reactions
                        header.thread = thread
                    }
                    items[record.event] = SearchMessageItem(row: row, mentionedNames: mentioned)
                }
            }
            return items
        }
        return read?.value ?? [:]
    }
}

nonisolated extension SearchMessageResult {
    /// The result as the message row every result card draws (the owner's report of 2026-11-24: two cards on one page
    /// drawn two ways), for a hit whose event this Mac does not hold (found on the server, or let go of): its sender,
    /// time, authenticity, edit mark and thread replies from the record and its text as a plain body, `time` its date.
    /// A held event is drawn from the event itself (`StoreSearchMessageItems`); this is only what the record knows.
    package func recordRow(time: String, formatter: TimeFormatter) -> TimelineItem {
        var header = EventHeader(
            event: record.event, sender: record.sender, senderLabel: .named(UserText(senderName)), authorship: .others,
            timestamp: Self.instant(of: record.sent), time: time, edit: edited ? .edited : .unedited, reactions: [],
            thread: replies.map { .root(replies: .exact(Int64($0.count)), participation: .no) } ?? .none, authenticity: authenticity ?? .notEncrypted)
        // The sender's photo, as the stored message's row shows it: without it the card drew the default avatar (LEAD-2).
        header.senderAvatar = senderPhoto
        if let replies {
            let latest = Self.instant(of: replies.last)
            let moment = LastReplyText.moment(of: latest, formatter: formatter)
            header.replies = RepliesSummary(
                repliers: replies.repliers.compactMap { replier in
                    replier.user.map { ThreadReplier(user: $0, name: UserText(replier.name), avatar: replier.photo) }
                },
                day: moment.day, time: moment.time, stamp: try? formatter.dayStamp(of: latest))
        }
        let document = RichContent.document(plainBody: record.text)
        let message = MessageItem(
            header: header, style: bodyStyle, document: document, mentions: MentionExtractor.mentions(in: document), reply: .none,
            mentionsOfYou: .unmentioned)
        return TimelineItem(id: .item(.event(record.event)), content: .message(message))
    }

    /// The server's instant of a date.
    private static func instant(of date: Date) -> ServerInstant {
        ServerInstant(milliseconds: Int64((date.timeIntervalSince1970 * 1_000).rounded()))
    }
}

extension TimelineItem {
    /// A media message as a search result draws it, as Slack's result does: its caption alone as the row's text (none for
    /// a file without one) and the file as a card under it; nil for any other row, a sticker or a voice message.
    package var searchFileRow: (row: TimelineItem, file: SearchAttachment, captioned: Bool)? {
        guard case .media(let media) = content, media.kind != .sticker, media.voice == nil else {
            return nil
        }
        let document = media.caption?.document ?? RichContent.document(plainBody: "")
        let message = MessageItem(
            header: media.header, style: .text, document: document, mentions: media.caption?.mentions ?? MentionExtractor.mentions(in: document),
            reply: media.reply, mentionsOfYou: media.mentionsOfYou)
        let name = media.media.filename.flatMap { $0.isEmpty ? nil : $0 } ?? media.body.revealForDisplay()
        let kind: SearchFileKind = media.kind == .image || media.kind == .video ? .visual : .document
        return (TimelineItem(id: id, content: .message(message)), SearchAttachment(name: name, kind: kind), media.caption != nil)
    }
}
