package import FabricCore
package import FabricE2EE
package import FabricJSON
package import FabricProtocol
package import FabricRichText
package import FabricStore
package import FabricSync

/// One row of a timeline as the cell shows it (ES 1.8.5): built off the main actor by the item builder, so cells
/// only assign values. Items are identified for life (DC 7.2), so the table diffs by identity and keeps its scroll
/// anchor as (identity, offset).
nonisolated package struct TimelineItem: Sendable, Identifiable, Equatable {
    /// The row's identity.
    package let id: TimelineRowID
    /// What it shows.
    package let content: TimelineItemContent
    /// Where it sits among its neighbours: its run position and status line slot (DESIGN C40, C48), set by
    /// `TranscriptRuns` over the whole list.
    package var placement = RowPlacement()

    /// An item from its parts, placed as a run's first row until `TranscriptRuns` places it.
    package init(id: TimelineRowID, content: TimelineItemContent, placement: RowPlacement = RowPlacement()) {
        self.id = id
        self.content = content
        self.placement = placement
    }
}

nonisolated extension TimelineItem {
    /// The stored event the row shows, whatever its name: the event it is named by, or, for a row named by the
    /// transaction this device sent it under (DC 12.6), the event its content shows; nil for a message still on its
    /// way (an echo, which is no stored event, as before the naming) and for derived rows.
    package var shownEvent: EventId? {
        switch id {
        case .item(.event(let event)): event
        case .item(.outgoing): TimelineBuilder.header(of: content)?.event
        case .item, .daySeparator, .readMarker, .collapsed, .windowEdge, .invitationStart: nil
        }
    }

    /// Whether this is the row `row` names: its own name, or, when `row` names an event by its ID, the row that shows
    /// that event under the transaction this device sent it under. Every search for a row by an event's ID goes
    /// through here (`TimelineItem.index(ofRow:in:)`), so a jump, a quote, a pin, the thread's root, a reaction, an
    /// edit or a deletion finds an own message whatever its row is named.
    package func answers(to row: TimelineRowID) -> Bool {
        if id == row {
            return true
        }
        guard case .item(.event(let wanted)) = row, case .item(.outgoing) = id else {
            return false
        }
        return shownEvent == wanted
    }
}

/// Rows found by a row's name in a list of rows, where an event's ID also finds the row that shows that event under its
/// transaction's name (`answers(to:)`). Static members of the row's own type rather than an extension of `Collection`:
/// an extension of a standard-library type makes every declaration change in this module recompile every file that
/// uses that type's members, which is nearly every file of every target above it.
nonisolated extension TimelineItem {
    /// The position in `rows` of the row `row` names (`answers(to:)`): by its name first, then, for an event's ID,
    /// the row that shows that event under its transaction's name.
    package static func index<Rows: Collection>(ofRow row: TimelineRowID, in rows: Rows) -> Rows.Index? where Rows.Element == TimelineItem {
        if let named = rows.firstIndex(where: { $0.id == row }) {
            return named
        }
        guard case .item(.event) = row else {
            return nil
        }
        return rows.firstIndex { $0.answers(to: row) }
    }

    /// The row of `rows` that `row` names (`index(ofRow:in:)`).
    package static func row<Rows: Collection>(_ row: TimelineRowID, in rows: Rows) -> TimelineItem? where Rows.Element == TimelineItem {
        index(ofRow: row, in: rows).map { rows[$0] }
    }

    /// Whether a row of `rows` is the one `row` names (`index(ofRow:in:)`).
    package static func contains<Rows: Collection>(row: TimelineRowID, in rows: Rows) -> Bool where Rows.Element == TimelineItem {
        index(ofRow: row, in: rows) != nil
    }
}

/// The identity of a timeline row: DC's item identity, or one of the rows presentation derives.
nonisolated package enum TimelineRowID: Sendable, Hashable {
    /// A stored event, an outgoing item, a gap or a boundary (DC's identities).
    case item(TimelineItemID)
    /// A day separator, anchored on the first item of its day so prepends and appends never move it.
    case daySeparator(DayStamp, before: AnchorID)
    /// The read marker (one per timeline).
    case readMarker
    /// A collapsed run of membership changes and hidden events, named by its first item.
    case collapsed(first: TimelineItemID)
    /// The row at one end of a window that moves it on by a press ("Older messages", "Newer messages").
    case windowEdge(WindowEdge)
    /// The start of a conversation the account is only invited to, whose store holds no start of its own: the intro
    /// that says who invited the account (DESIGN 3.15.2, A80). Presentation derives it, so no stored identity is made up.
    case invitationStart
}

/// An end of a conversation's window past which more stored events lie than the window may hold while they draw too
/// few rows (DESIGN 3.8.1): the list shows a row there whose button moves the window on.
nonisolated package enum WindowEdge: Sendable, Hashable {
    /// The top: "Older messages", Show Older Messages.
    case older
    /// The bottom: "Newer messages", Show Newer Messages.
    case newer
}

/// Which ends of a window show their row (`TimelineModel.windowEdges`).
nonisolated package struct WindowEdges: Sendable, Equatable {
    /// Whether the top shows "Older messages".
    package let older: Bool
    /// Whether the bottom shows "Newer messages".
    package let newer: Bool
}

/// What a timeline row shows.
nonisolated package enum TimelineItemContent: Sendable, Equatable {
    /// The row at an end of the window that moves it on by a press (`WindowEdge`).
    case windowEdge(WindowEdge)
    /// A text, notice, emote or server notice.
    case message(MessageItem)
    /// An image, video, audio clip, file or sticker.
    case media(MediaItem)
    /// A location.
    case location(LocationItem)
    /// A call event.
    case call(CallItem)
    /// An in-room verification request, as one system line that says who asked whom and how it came out (3.14.7); the
    /// flow's other events show nothing.
    case verificationRequest(EventHeader, VerificationRequestLine)
    /// A poll's question.
    case poll(PollItem)
    /// A state change other than membership, or a single membership change.
    case stateChange(StateChangeItem)
    /// Several membership changes and hidden events in a row.
    case collapsedRun(CollapsedRun)
    /// A redacted message.
    case redacted(EventHeader)
    /// An encrypted message whose key has not arrived or whose payload is not decrypted yet.
    case awaitingDecryption(EventHeader)
    /// An encrypted message that cannot be decrypted, with EI's typed reason (EI 1.20).
    case undecryptable(EventHeader, UndecryptableReason)
    /// An event Fabric cannot show (unknown type, malformed content): the row still renders (C97).
    case unsupported(EventHeader, UnsupportedReason)
    /// A message, media, location or poll decrypted from a device its sender has not cross-signed, collapsed until the
    /// user shows it (`UnverifiedDeviceHold`; `end_to_end_encryption.md` line 68: such messages "SHOULD NOT be
    /// displayed"). The header keeps the sender, the time, the reactions and the authenticity; the content stays out of
    /// the row, its accessibility label, its quote and every copy.
    case fromUnverifiedDevice(EventHeader)
    /// A gap: history not stored here, with its fill state ("Load missing messages", "Offline").
    case gap(GapItem)
    /// The start of reachable history.
    case boundary(TimelineBoundary)
    /// A day separator.
    case daySeparator(DaySeparatorItem)
    /// The read marker.
    case readMarker
    /// The user's own message on its way (or failed), shown after the live end until its event is placed.
    case outgoing(OutgoingEchoItem)

    /// The event this row replies to, whatever its content kind (`rich_replies.md`: any event may reply since v1.3),
    /// so the model fetches every quoted target the store lacks from one place.
    package var reply: ReplyMark {
        switch self {
        case .message(let item): item.reply
        case .media(let item): item.reply
        case .location(let item): item.reply
        case .poll(let item): item.reply
        case .call, .verificationRequest, .stateChange, .collapsedRun, .redacted, .awaitingDecryption, .undecryptable, .unsupported, .gap, .windowEdge,
            .boundary, .daySeparator, .readMarker, .outgoing, .fromUnverifiedDevice:
            .none
        }
    }

    /// The content with `reply` as its reply mark; content of a kind that never replies stays as it is.
    package func replacingReply(_ reply: ReplyMark) -> TimelineItemContent {
        switch self {
        case .message(var item):
            item.reply = reply
            return .message(item)
        case .media(var item):
            item.reply = reply
            return .media(item)
        case .location(var item):
            item.reply = reply
            return .location(item)
        case .poll(var item):
            item.reply = reply
            return .poll(item)
        case .call, .verificationRequest, .stateChange, .collapsedRun, .redacted, .awaitingDecryption, .undecryptable, .unsupported, .gap, .windowEdge,
            .boundary, .daySeparator, .readMarker, .outgoing, .fromUnverifiedDevice:
            return self
        }
    }
}

nonisolated extension TimelineItem {
    /// The item with no thread mark: the Threads tab's card shows its root without the replies bar, as Slack's Threads
    /// view does (the card is the thread, DESIGN.md C54).
    package var withoutThreadMark: TimelineItem {
        withHeader { $0.thread = .none }
    }

    /// The item with its event header changed by `change`; an item of a kind that shows no event stays as it is. The
    /// Threads tab's cards change their copies only (their roots' thread mark, their times' words), never the
    /// conversation's.
    package func withHeader(_ change: (inout EventHeader) -> Void) -> TimelineItem {
        var content = self.content
        switch content {
        case .message(var item):
            change(&item.header)
            content = .message(item)
        case .media(var item):
            change(&item.header)
            content = .media(item)
        case .location(var item):
            change(&item.header)
            content = .location(item)
        case .call(var item):
            change(&item.header)
            content = .call(item)
        case .poll(var item):
            change(&item.header)
            content = .poll(item)
        case .stateChange(var item):
            change(&item.header)
            content = .stateChange(item)
        case .verificationRequest(var header, let request):
            change(&header)
            content = .verificationRequest(header, request)
        case .redacted(var header):
            change(&header)
            content = .redacted(header)
        case .awaitingDecryption(var header):
            change(&header)
            content = .awaitingDecryption(header)
        case .undecryptable(var header, let reason):
            change(&header)
            content = .undecryptable(header, reason)
        case .unsupported(var header, let kind):
            change(&header)
            content = .unsupported(header, kind)
        case .fromUnverifiedDevice(var header):
            change(&header)
            content = .fromUnverifiedDevice(header)
        case .collapsedRun, .gap, .windowEdge, .boundary, .daySeparator, .readMarker, .outgoing:
            return self
        }
        return TimelineItem(id: id, content: content, placement: placement)
    }
}

/// An outgoing item as its echo row shows it (DC 7.7, 12.3): it keeps its transaction identity from the user's
/// action, and the row of its placed event takes that identity too (`SourceEvent.rowName`, DC 12.6), so the message
/// is one row from the moment it is sent.
nonisolated package struct OutgoingEchoItem: Sendable, Equatable {
    /// The item's identity for life.
    package let transaction: TransactionId
    /// What it sends.
    package let kind: OutgoingKind
    /// Its body text, when its content has one.
    package let body: UserText?
    /// The send state. While the item uploads, `uploading(done:total:)` is the live figure: the bytes its row records plus
    /// what the process's transfer board counts of the files not recorded yet (`LiveUploadCounts`), which the media's
    /// progress bar [C42] and the composer's upload row [C56] draw (DESIGN 3.11.8, 3.12.1).
    package let phase: OutgoingPhase
    /// Where its queue stands.
    package let queue: OutgoingQueueState
    /// The formatted message, parsed from the queued content before the echo is shown.
    package var document: RichDocument? = nil
    /// When the timeline first showed it, which runs it with the rows above (DESIGN C40) and gives its name row a time;
    /// nil until the model stamps it.
    package var stamp: EchoStamp? = nil
    /// While the trust policy blocks it, the names of the people whose changed identity holds it back, which its failure
    /// line names (DESIGN 3.12.2); empty otherwise, or while they are not known.
    package var heldBy: [UserText] = []
    /// The people `heldBy` names, in the same order: the ones Send Anyway accepts, and nobody else (DESIGN 3.12.2).
    package var heldPeople: [HeldPerson] = []
    /// Whether it has been on its way (queued, sending or waiting) for 2 s since the timeline first showed it, so its row
    /// turns grey and its status line says "Sending…" (DESIGN 3.12.1, 3.12.2); the model sets it from its echo clock.
    package var pendingLook = PendingLook.notYet
    /// The media it sends, read from its content: the frame or chip its row reserves until the placed event replaces it,
    /// which the upload's bar runs along (DESIGN C42, 3.12.1); nil for a message without media.
    package var media: EchoMedia? = nil
    /// Where it goes, read from its content's `m.relates_to`: the main timeline, a thread, or a reply to a message there,
    /// so Send as File sends the file to the same place (DESIGN 3.12.3).
    package var placement = MessagePlacement.main
    /// Whether Delete can still take it back with nothing reaching the server (`OutgoingWithdrawal`): the waiting row offers
    /// Delete only while it can (DESIGN 3.12.3).
    package var withdrawal = OutgoingWithdrawal.possible
    /// Whether the person's Delete of it was refused because it may already have been sent (DESIGN 3.12.3): its row says
    /// so, and it offers no Delete, until it leaves the queue.
    package var deleteRefused = DeleteRefusal.none
    /// The held room act this row stands for (an invitation, a setting, a join made offline that waited an hour), nil
    /// for a send: its row says what it was and that it was not done (DESIGN 3.12.3).
    package var heldAct: HeldAct?
    /// Whether an older or another build wrote it (U-A-1): held, its line says so instead of the hour without a connection.
    package var writtenInOlderVersion = false
    /// The body's message style, read from the queued content until the event takes over the row.
    package var style = MessageStyle.text
}

/// Whether a Delete of a waiting message was refused.
nonisolated package enum DeleteRefusal: Sendable, Hashable {
    /// None was.
    case none
    /// The queue refused it: the message may already have been sent.
    case tooLate
}

/// One person whose changed identity holds an own message back, as its failure line names them (DESIGN 3.12.2, C69).
nonisolated package struct HeldPerson: Sendable, Equatable {
    /// The person.
    package let user: UserId
    /// Their name in the room.
    package let name: UserText
    /// Whether the account had verified the identity that changed (`verifiedThenChanged`): accepting the change removes
    /// that verification, so Send Anyway warns first.
    package let verified: Bool
    /// The replacement master key read by the held row. Send Anyway requires it for a named person.
    package let master: [UInt8]?

    /// A person from their parts.
    package init(user: UserId, name: UserText, verified: Bool, master: [UInt8]? = nil) {
        self.user = user
        self.name = name
        self.verified = verified
        self.master = master
    }
}

/// Whether an echo on its way shows the pending look (DESIGN 3.12.1): its row stays as it is for its first 2 s, so an
/// ordinary send never flashes "Sending…" before "Delivered".
nonisolated package enum PendingLook: Sendable, Equatable {
    /// Not yet: the row draws normally and its status line is empty.
    case notYet
    /// Its text takes `metaText`, its media draws at 60 percent and the status line says "Sending…" or its wait.
    case shown
}

/// The media an echo sends, as its row reserves it (DESIGN C42): a picture's frame of its declared size, or a file's
/// chip.
nonisolated package enum EchoMedia: Sendable, Equatable {
    /// An image, a video or a sticker, with the size its content declares.
    case visual(DeclaredSize)
    /// A file or an audio clip.
    case file

    /// The media of an outgoing `kind` with `content`, or nil when it sends none: a sticker, or a message whose
    /// `msgtype` is media (the composer's file sends are messages with an attachment, whatever their kind).
    package static func of(kind: OutgoingKind, content: JSONObject) -> EchoMedia? {
        switch kind {
        case .sticker:
            return .visual(size(in: content))
        case .message, .media:
            switch content["msgtype"] {
            case .string("m.image")?, .string("m.video")?: return .visual(size(in: content))
            case .string("m.file")?, .string("m.audio")?: return .file
            default: return nil
            }
        case .poll, .location, .reaction, .edit, .redaction, .stateChange, .callSignal, .verification, .pollResponse, .pollEnd:
            return nil
        }
    }

    /// The `w` and `h` of `content`'s `info`, when both are whole numbers in range.
    private static func size(in content: JSONObject) -> DeclaredSize {
        guard case .object(let info)? = content["info"] else {
            return .absent
        }
        switch (info["w"], info["h"]) {
        case (.none, .none):
            return .absent
        case (.number(let width)?, .number(let height)?):
            guard let w = try? width.int64(), let h = try? height.int64(), let side = Int(exactly: w), let other = Int(exactly: h),
                let size = try? PixelSize(width: side, height: other)
            else {
                return .invalid
            }
            return .valid(size)
        default:
            return .invalid
        }
    }
}

/// When a timeline first showed an echo: the instant, which stands in for its `origin_server_ts` until the server places
/// it, and that instant as the name row shows it.
nonisolated package struct EchoStamp: Sendable, Hashable {
    /// The instant.
    package let instant: ServerInstant
    /// The time as shown.
    package let time: String
    /// The local day of `instant` in the user's calendar and time zone, which a thread's view names the time by
    /// ("Yesterday at 3:28 PM"); nil when the Gregorian calendar names no date for it.
    package let day: DayStamp?

    /// A stamp from its parts.
    package init(instant: ServerInstant, time: String, day: DayStamp? = nil) {
        self.instant = instant
        self.time = time
        self.day = day
    }
}

/// What every event row shows besides its content.
nonisolated package struct EventHeader: Sendable, Equatable {
    /// The event.
    package let event: EventId
    /// The sender.
    package let sender: UserId
    /// The sender's label.
    package let senderLabel: SenderLabel
    /// Whether the account sent it.
    package let authorship: Authorship
    /// `origin_server_ts`, display only.
    package let timestamp: ServerInstant
    /// The time as shown.
    package var time: String
    /// The local day of `timestamp` in the user's calendar and time zone, which a thread's view names the time by
    /// ("Yesterday at 3:28 PM", C54); nil when the Gregorian calendar names no date for it or a header was built without
    /// the timeline's read.
    package var day: DayStamp? = nil
    /// Whether an edit replaced the content.
    package let edit: EditMark
    /// When the replacing edit was sent, which the "(edited)" tooltip names; nil when unedited.
    package var editedAt: ServerInstant? = nil
    /// The local day of `editedAt`.
    package var editedDay: DayStamp? = nil
    /// Reaction groups in first-seen order.
    package var reactions: [ReactionItem]
    /// The thread the event roots.
    package var thread: ThreadMark
    /// How far the shown content can be trusted: decrypted events carry EI's `MessageAuthenticity`, re-read at every
    /// read so a verification or a better copy of a session shows on the next frame (EI 1.23).
    package let authenticity: AuthenticityMark

    /// Decrypted messages that passed sender checks are shown with their authenticity mark.
    package var disclosure: MessageDisclosure { .shown }

    /// A redaction of the event still queued or sending (CR-W14-20), read in the snapshot of the row's other facts, so it
    /// clears in the frame the redaction lands (the row turns `redacted`), is cancelled or is refused. A header built
    /// without the timeline's read (a test's row, a quote) has none.
    package var pendingRedaction: PendingRedactionMark = .none
    /// A reaction, edit or deletion of the event that Fabric held because it waited for a connection for over an hour
    /// (DESIGN 3.12.3), read in the snapshot of the row's other facts: the row says it was not sent and offers Send Now
    /// and Delete for it. A header built without the timeline's read has none.
    package var heldRelation: HeldRelationMark = .none
    /// Whether a thread may start from the event (`ThreadReplyRule`), from its cleartext `m.relates_to` as the
    /// classifier read it. A header built without that read (a test's row) may root none, so Reply in Thread is never
    /// offered on a relation nobody read.
    package var rooting: ThreadRooting = .related
    /// The replies bar's repliers and last-reply words when the event roots a thread (DESIGN.md C53); a header built
    /// without the timeline's read has none, and its bar shows the count alone.
    package var replies: RepliesSummary? = nil
    /// The sender's picture in the room (their member event's `avatar_url`), which the row's avatar shows in place of the
    /// default avatar once decoded (C28); nil while they have none or a header was built without the timeline's read.
    package var senderAvatar: MxcUri? = nil
    /// What the sender line shows dimmed beside the sender's name, never inside it (`PersonAside`): their user ID while
    /// another member of the conversation has exactly their name, their server for a look-alike from another server;
    /// nil without either or for a header built without the timeline's read.
    package var senderAside: PersonAside? = nil
    /// Whether the room's `m.room.pinned_events` names the event, read in the snapshot of the row's other facts: the
    /// message menu offers Unpin from Conversation on a pinned event and Pin to Conversation otherwise (DESIGN.md 3.8.5).
    /// A header built without the timeline's read (a test's row, a quote) is not pinned.
    package var pinned: PinnedMark = .notPinned
}

/// Whether the room's pinned list names an event (DC 9.11, `m.room.pinned_events`), and who changed the list last,
/// whom the row's "Pinned by" line names (Matrix records no pinner per event).
nonisolated package enum PinnedMark: Sendable, Hashable {
    /// It does not.
    case notPinned
    /// It does, the list last changed by `pinner`.
    case pinned(by: Pinner)

    /// Whether the event is pinned.
    package var isPinned: Bool {
        switch self {
        case .notPinned: false
        case .pinned: true
        }
    }
}

/// Who last changed a room's pinned list, as a pinned row names them.
nonisolated package enum Pinner: Sendable, Hashable {
    /// The account.
    case you
    /// Another member, by their name in the room (their user ID while they have none).
    case person(UserText)
    /// No readable sender: the line says only "Pinned".
    case unknown
}

/// What the replies bar shows beside the count (DESIGN.md C53): up to three repliers, the latest first, and the day and
/// time of the latest reply.
nonisolated package struct RepliesSummary: Sendable, Hashable {
    /// The repliers, the latest first.
    package let repliers: [ThreadReplier]
    /// The latest reply's day ("Oct 28").
    package let day: String
    /// The latest reply's time of day.
    package let time: String
    /// The local calendar day of the latest reply, which the replies bar measures from today as Slack's "Last reply today
    /// at 9:46 AM" or "3 days ago" does; nil when the calendar names none.
    package let stamp: DayStamp?
    /// Whether the thread has replies the user has not read.
    package let unread: ThreadUnreadMark

    /// A summary from its parts.
    package init(repliers: [ThreadReplier], day: String, time: String, stamp: DayStamp? = nil, unread: ThreadUnreadMark = .read) {
        self.repliers = repliers
        self.day = day
        self.time = time
        self.stamp = stamp
        self.unread = unread
    }
}

/// Whether a redaction of an event is on its way (CR-W14-20): an Undo Send… or Remove… that is queued or sending. It is
/// not an `OutgoingPhase` of the event, which was sent long ago, so a row reads it here rather than from a phase.
nonisolated package enum PendingRedactionMark: Sendable, Hashable {
    /// None is queued or sending.
    case none
    /// This one: queued or sending, an unsend of the account's own event or a removal of another's, with its reason.
    case pending(PendingRedaction)
}

/// Whether a reaction, edit or deletion of an event is held for want of a connection (DESIGN 3.12.3).
nonisolated package enum HeldRelationMark: Sendable, Hashable {
    /// None is.
    case none
    /// This one is.
    case held(HeldRelation)
}

/// How far a row's content can be trusted (EI 1.23, `end_to_end_encryption.md` lines 68 to 90 and 1677 to 1679).
nonisolated package enum AuthenticityMark: Sendable, Equatable {
    /// The event was sent in the clear: nothing to authenticate.
    case notEncrypted
    /// The shown content was decrypted; how far its session and sending device can be trusted.
    case decrypted(MessageAuthenticity)
    /// The event arrived in clear in a room this Mac knows to be encrypted (`ClearArrival`): the row says "Not encrypted"
    /// in `failure`, whoever its sender claims to be.
    case sentInClear(ClearSend)
}

/// What arrived in clear in an encrypted room.
nonisolated package enum ClearSend: Sendable, Equatable {
    /// A message (a reply in clear to an encrypted message included).
    case message
    /// An edit, which the relations index refused (an edit in clear never replaces an encrypted message's text): it shows
    /// as its own message, and the original keeps its text.
    case ignoredEdit
}

/// Whether a row shows its content at once.
nonisolated package enum MessageDisclosure: Sendable, Hashable {
    /// The content shows.
    case shown
    /// The content is from a device its owner has not cross-signed: the row says so and offers Show Message.
    case collapsedUnverifiedDevice
}

/// A sender as shown.
nonisolated package enum SenderLabel: Sendable, Hashable {
    /// The member's name alone (`PersonName`).
    case named(UserText)
    /// The user ID, while no name is known (DC 9.3).
    case userId(UserId)
}

/// Whether the account sent an event.
nonisolated package enum Authorship: Sendable, Hashable {
    /// The account sent it.
    case own
    /// Someone else did.
    case others
}

/// Whether an edit replaced an event's content.
nonisolated package enum EditMark: Sendable, Hashable {
    /// The original content.
    case unedited
    /// The content of the latest valid edit (DC 8.3).
    case edited
    /// An encrypted edit exists but is not decrypted yet; the original content is shown.
    case editNotDecrypted
}

/// One reaction group.
nonisolated package struct ReactionItem: Sendable, Hashable {
    /// The key as shown.
    package let key: String
    /// How many reacted.
    package let count: Int64
    /// Whether the account reacted with it.
    package let own: OwnReactionMark
    /// Who else reacted with it, as the timeline names them (DESIGN.md C49's tooltip).
    package var reactors: ReactorNames = .notRead
}

/// The people other than the account who reacted with one key, named as the timeline names senders in the room: the
/// earliest first, at most `shownLimit`, read in the snapshot of the row (DESIGN.md C49's tooltip and VoiceOver label).
nonisolated package enum ReactorNames: Sendable, Hashable {
    /// The row was not read with its reactors; the pill says how many reacted.
    case notRead
    /// The first reactors other than the account, at most `shownLimit`; ignored senders are left out, as the count
    /// leaves them out.
    case named([SenderLabel])

    /// The most reactors a pill names.
    package static let shownLimit = 3
}

/// Whether the account reacted, with what taking the reaction back acts on (DC 8.4).
nonisolated package enum OwnReactionMark: Sendable, Hashable {
    /// It did not.
    case none
    /// It did with this annotation event; taking the reaction back redacts it.
    case reacted(EventId)
    /// Its reaction is on its way as this outgoing item; taking it back cancels the item, which never reaches the server.
    case sending(TransactionId)
}

/// The thread an event roots.
nonisolated package enum ThreadMark: Sendable, Equatable {
    /// No replies.
    case none
    /// Replies exist.
    case root(replies: ThreadReplyCount, participation: Participation)
}

/// A text, notice, emote or server notice.
nonisolated package struct MessageItem: Sendable, Equatable {
    /// The header.
    package var header: EventHeader
    /// How the text is styled.
    package let style: MessageStyle
    /// The sanitised content (DC 8.3's effective content).
    package let document: RichDocument
    /// The effective revision’s fallback records the author’s paragraph breaks for editing.
    package var editingBody: UserText? = nil

    /// The rich text with the author’s paragraph gaps restored for the editor.
    package var editingDocument: RichDocument {
        editingBody.map { MessageParagraphs.forEditing(document, body: $0) } ?? document
    }

    /// The mentions the shown revision makes: its `m.mentions`, or the document's pills when it carries none
    /// (DC 21.4). Editing the message compares against them, so the edit's outer `m.mentions` pings only the users
    /// it adds (ES 1.7.6).
    package let mentions: DocumentMentions
    /// The event it replies to.
    package var reply: ReplyMark
    /// Which of its pills name the account's user and whether the push rules highlighted it (A123).
    package let mentionsOfYou: MentionsOfYou
}

/// How a message mentions the account's user (owner decision 16, answer 6; DESIGN C6): two facts kept apart. The pills
/// that name the user decide the yellow pill; whether the push rules highlighted the message decides "mentions you",
/// the "@" jump pill and the Mentions list's highlight records, which hold the same messages. A pill alone highlights
/// nothing since v1.17, and a bridged message whose `m.mentions` leaves the user out keeps its yellow pill; an
/// `m.mentions`-only message the rules highlighted shows no pill, so VoiceOver says it mentions you (`badge`).
nonisolated package struct MentionsOfYou: Sendable, Equatable {
    /// The pills that name the account's user.
    package let pills: OwnPills
    /// Whether the account's push rules highlighted the message.
    package let highlight: PushHighlight
    /// Whether the body shows an `@room` pill, which takes the same yellow fill as a pill of the user (`messages/024`).
    package let roomPill: RoomMention
    /// The words of the text the row draws that the account's keyword rules match, on a message they highlighted: the
    /// body marks them pale yellow, as Slack marks a keyword alert's words (`messages/025`); empty otherwise, and empty
    /// when only text the row does not draw holds a keyword (a reply's fallback, a pill, a spoiler, a media caption), so
    /// the badge says it instead (`KeywordHighlights.marked(in:)`).
    package let keywords: [String]

    /// The facts from their parts.
    package init(pills: OwnPills, highlight: PushHighlight, roomPill: RoomMention = .absent, keywords: [String] = []) {
        self.pills = pills
        self.highlight = highlight
        self.roomPill = roomPill
        self.keywords = keywords
    }

    /// Whether the mention needs saying apart from the body: the rules highlighted the message and its body shows nothing
    /// yellow that says so, neither a pill (of the user or `@room`) nor a keyword's marked words. A Matrix message can
    /// mention the user through `m.mentions` or another highlight rule with nothing in its body (`mentions.md`); Slack's
    /// rows draw nothing for it, so only VoiceOver says it.
    package var badge: HighlightBadge {
        switch (highlight, pills, roomPill) {
        case (.notHighlighted, _, _), (.highlighted, .naming, _), (.highlighted, .none, .present): .hidden
        case (.highlighted, .none, .absent): keywords.isEmpty ? .shown : .hidden
        }
    }

    /// Nothing mentions the user: the account's own messages, and every row that is not a message.
    package static let unmentioned = MentionsOfYou(pills: .none, highlight: .notHighlighted)

    /// Whether the message mentions the user at all (DESIGN C6's own-mention flag): a pill names the user or the rules
    /// highlighted it.
    package var ownMention: OwnMention {
        switch (pills, highlight) {
        case (.naming, _), (_, .highlighted): .mentionsYou
        case (.none, .notHighlighted): .doesNotMentionYou
        }
    }
}

/// Whether a highlighted message's mention is said apart from its body.
nonisolated package enum HighlightBadge: Sendable, Hashable {
    /// Not said: the message was not highlighted, or a yellow pill in its body says it mentions the user.
    case hidden
    /// Said: the rules highlighted it and nothing in its body says so.
    case shown
}

/// Which pills of a received message name the account's user.
nonisolated package enum OwnPills: Sendable, Hashable {
    /// None does (or the message is the account's own, whose pills keep the text colour).
    case none
    /// The pills of this user (the account's) name the user and draw in the accent colour.
    case naming(UserId)

    /// Whether the pill of `target` names the account's user.
    package func names(_ target: MentionTarget) -> Bool {
        guard case .naming(let user) = self, case .user(let named) = target else {
            return false
        }
        return named == user
    }
}

/// Whether the account's push rules highlighted an event: the `highlight` tweak of the one evaluation PN's ledger
/// and the unread counts make (DC 11.2, PN 1.6.3).
nonisolated package enum PushHighlight: Sendable, Hashable {
    /// A rule with the `highlight` tweak matched (a user or room mention the rules accept, a keyword, any other
    /// highlight rule).
    case highlighted
    /// No highlight rule matched, or the event is the account's own.
    case notHighlighted
}

/// Whether a message mentions the account's user in either way.
nonisolated package enum OwnMention: Sendable, Hashable {
    /// A pill names the user or the push rules highlighted the message.
    case mentionsYou
    /// Neither.
    case doesNotMentionYou
}

/// How a message's text is styled.
nonisolated package enum MessageStyle: Sendable, Hashable {
    /// `m.text`, or an unknown message type shown by its body.
    case text
    /// `m.notice`.
    case notice
    /// `m.emote`.
    case emote
    /// `m.server_notice`.
    case serverNotice
}

/// Whether a message replies to another (DC 8.6). A thread reply whose `m.in_reply_to` is only the fallback for
/// clients without threads (`is_falling_back`) does not.
nonisolated package enum ReplyMark: Sendable, Equatable {
    /// It does not.
    case none
    /// It replies to this event, quoted as the store holds it now.
    case to(ReplyQuote)
}

/// The event a reply quotes, read from the store at render time, so a later edit, redaction, decryption or fetch of
/// the target shows in the quote (C90).
nonisolated package struct ReplyQuote: Sendable, Equatable {
    /// The target's ID.
    package let event: EventId
    /// What the store holds of it.
    package let target: ReferencedEvent
    /// The root of the thread the target is a reply in, nil when it is in the main timeline or not stored: Show
    /// Original opens the thread card at a target inside a thread (DESIGN.md 3.9).
    package let thread: EventId?
    /// Whether the target is the row directly above the reply in the list shown, where only the context shows and no
    /// quote (C52); set by `ReplyAdjacency` over the rows a card shows.
    package var originalAbove: Bool

    /// The quote of `event`, held as `target`, inside `thread`'s thread when it names one.
    package init(event: EventId, target: ReferencedEvent, thread: EventId? = nil, originalAbove: Bool = false) {
        self.event = event
        self.target = target
        self.thread = thread
        self.originalAbove = originalAbove
    }
}

/// How an event another row refers to shows (DC 8.5, 8.6): a reply's target, a thread's root.
nonisolated package indirect enum ReferencedEvent: Sendable, Equatable {
    /// Stored, placed or unplaced: as a timeline row would show it (its sender, its effective content, or its
    /// `redacted` and `undecryptable` state). A quoted reply's own target is not followed.
    case shown(TimelineItemContent)
    /// Stored, but not a displayable event (unknown state, a folded relation).
    case notShown
    /// Not stored: a placeholder saying where the fetch by ID stands.
    case missing(MissingEvent)
    /// From a sender the account blocked (DC 9.9): the timeline hides its row, so nothing of it shows, not even its
    /// sender's name, and nothing leads to it.
    case blocked
}

/// Where the fetch by ID of an event the store lacks stands (DC 8.8, `event_fetch`).
nonisolated package enum MissingEvent: Sendable, Hashable {
    /// Never fetched: the view's model asks the loader, and the placeholder shows it is loading.
    case fetching
    /// The server has no such event in this room (remembered for good).
    case notFound
    /// The server refused access (remembered for good).
    case forbidden
    /// The last fetch failed; the model asks again and the loader retries under the `bestEffort` profile.
    case unavailable

    /// Whether the view's model asks the loader for the event.
    package var needsFetch: Bool {
        switch self {
        case .fetching, .unavailable: true
        case .notFound, .forbidden: false
        }
    }
}

/// An image, video, audio clip, file or sticker.
nonisolated package struct MediaItem: Sendable, Equatable {
    /// The header.
    package var header: EventHeader
    /// Which kind.
    package let kind: MediaKind
    /// The media fields as sent: source, file name, declared metadata (untrusted, ES 1.5.5).
    package let media: MediaMessage
    /// The body: the file name or description, or the caption when `caption` is present.
    package let body: UserText
    /// The caption (`instant_messaging.md` 355 to 389): present when `filename` is present, non-empty and differs from
    /// `body`, with its formatted form preferred; read from the shown revision, so an edited caption shows.
    package let caption: MessageCaption?
    /// The event it replies to (a reply may be any event type since v1.3, `rich_replies.md`).
    package var reply: ReplyMark
    /// Whether the push rules highlighted the event. The row draws no caption, so no pill or marked word of it says so,
    /// and a highlighted media row always draws the badge.
    package let mentionsOfYou: MentionsOfYou
    /// The recording's facts when an `m.audio` event is a voice message; `nil` for an audio file and other kinds (C-417).
    package var voice: VoiceClip? = nil
}

/// A media caption as the bubble shows it.
nonisolated package struct MessageCaption: Sendable, Equatable {
    /// The sanitised caption document, from `formatted_body` when the sender gave one.
    package let document: RichDocument
    /// The mentions the caption makes: its `m.mentions`, or its pills when it carries none.
    package let mentions: DocumentMentions
}

/// A kind of media.
nonisolated package enum MediaKind: Sendable, Hashable {
    /// `m.image`.
    case image
    /// `m.video`.
    case video
    /// `m.audio`.
    case audio
    /// `m.file`.
    case file
    /// `m.sticker`.
    case sticker
}

/// A location.
nonisolated package struct LocationItem: Sendable, Equatable {
    /// The header.
    package var header: EventHeader
    /// The description.
    package let body: UserText
    /// The `geo:` URI.
    package let geoUri: String
    /// The event it replies to.
    package var reply: ReplyMark
}

/// A call event.
nonisolated package struct CallItem: Sendable, Equatable {
    /// The header.
    package var header: EventHeader
    /// The call the event belongs to (its `call_id`), which tells the row of the call under way from an older call's.
    package let call: CallID
    /// What happened.
    package let event: CallEventKind
}

/// What a call event says.
nonisolated package enum CallEventKind: Sendable, Hashable {
    /// The sender started a call.
    case invited(CallMedia)
    /// The sender started a call whose ring was suppressed here, for this reason (spec `voip_events.md` "Invitees": an
    /// invite whose ringing a client suppresses is still shown and annotated as ignored; CR-W7-21).
    case ignored(CallMedia, IgnoredCallReason)
    /// The call was answered.
    case answered
    /// The call ended.
    case ended
    /// The call was declined.
    case rejected
}

/// Why an incoming call did not ring here, as the notification ledger recorded it when it decided the ring (PN 1.9).
nonisolated package enum IgnoredCallReason: Sendable, Hashable {
    /// The conversation's join rule was `public` (the spec recommends ignoring such invites).
    case publicConversation
    /// The account's notification settings were silent for the call (`.m.rule.call` off, or the conversation muted).
    case notificationSettings
    /// The invite was for another member (`invitee`), so it never rang for the user.
    case forAnotherMember(UserId)
}

/// A call's media.
nonisolated package enum CallMedia: Sendable, Hashable {
    /// Audio only.
    case voice
    /// With video.
    case video
}

/// A poll's start with its results as the card shows them (DESIGN C44, MSC3381).
nonisolated package struct PollItem: Sendable, Equatable {
    /// The header.
    package var header: EventHeader
    /// The question's text.
    package let question: UserText
    /// The event it replies to.
    package var reply: ReplyMark
    /// The answers in the poll's order, at most `PollTally.answerLimit` (MSC3381 truncates the rest).
    package var answers: [PollItemAnswer] = []
    /// Whether results show while the poll is open.
    package var disclosure: PollDisclosure = .undisclosed
    /// How many answers one vote may choose (`max_selections`, one when absent or below one).
    package var maxSelections: Int = 1
    /// The results, nil while the row was read without them (a quote, a test's row).
    package var tally: PollTally? = nil
    /// The first voters each answer shows, at most `PollVoter.shownLimit`, the latest first, by answer ID; empty while the
    /// row was read without results.
    package var faces: [String: [PollVoter]] = [:]

    /// Whether the poll has ended.
    package var hasEnded: Bool {
        if case .ended = tally?.state { true } else { false }
    }

    /// Whether the card shows counts and bars: a disclosed poll always, an undisclosed one once it has ended.
    package var showsResults: Bool {
        disclosure == .disclosed || hasEnded
    }

    /// The selections a click on `answer` sends: with one choice, that answer, or nothing when it is the one chosen
    /// (a second click removes the vote, C44); with several, the chosen set with `answer` toggled, its newest choice
    /// last; nil when `answer` would go past `maxSelections`, which the click then leaves as it is.
    package func selections(afterChoosing answer: String) -> [String]? {
        let chosen = tally?.ownVote.chosen ?? []
        if chosen.contains(answer) {
            return chosen.filter { $0 != answer }
        }
        guard maxSelections > 1 else {
            return [answer]
        }
        return chosen.count < maxSelections ? chosen + [answer] : nil
    }
}

/// One answer of a poll.
nonisolated package struct PollItemAnswer: Sendable, Equatable {
    /// The ID a response selects it by.
    package let id: String
    /// Its text.
    package let text: UserText

    /// An answer.
    package init(id: String, text: UserText) {
        self.id = id
        self.text = text
    }
}

/// Whether a poll shows its results while it is open (MSC3381 `kind`).
nonisolated package enum PollDisclosure: Sendable, Equatable {
    /// `m.disclosed` in either spelling: results show while voting is open.
    case disclosed
    /// `m.undisclosed`, an absent kind or one this build does not know (MSC3381: "assume `m.undisclosed`"): results
    /// show once the poll has ended.
    case undisclosed
}

/// A state change.
nonisolated package struct StateChangeItem: Sendable, Equatable {
    /// The header.
    package var header: EventHeader
    /// What changed.
    package let change: StateChange
    /// A member's profile event shown individually inside an expanded activity group.
    package var showsProfileDetails = false
}

/// What a state event changed.
nonisolated package enum StateChange: Sendable, Equatable {
    /// A member's membership or profile.
    case membership(MembershipChange)
    /// The room's name (absent when removed).
    case roomName(UserText?)
    /// The room's topic (absent when removed).
    case topic(UserText?)
    /// The room's avatar.
    case avatar
    /// Encryption was enabled.
    case encryptionEnabled
    /// The room was created.
    case created
    /// The join rules.
    case joinRules
    /// The history visibility.
    case historyVisibility
    /// The power levels.
    case powerLevels
    /// The pinned events.
    case pinnedEvents
    /// The canonical alias.
    case canonicalAlias
    /// The room was replaced by another (absent when the tombstone names none).
    case tombstone(RoomId?)
    /// A moderation policy rule of a policy list (`moderation_policies.md`): the rule in force, or its removal (an
    /// event that names no entity, or one that was redacted).
    case policyRule(PolicyRuleTarget, ModerationPolicyOutcome)
    /// The room's policy server (`policy_servers.md`): its name, absent when the event removes it, which includes content
    /// that is wiped or lacks a required field (lines 19 to 21 and 77 to 79: such a room uses no policy server).
    case policyServer(UserText?)
    /// The room's server access rules changed (`server_acls.md` 34 to 35: clients should describe the change).
    case serverACL(ServerACLChange)
    /// A third-party invitation (`m.room.third_party_invite`): the name the inviter's client gave the invitee, never its
    /// address.
    case thirdPartyInvite(UserText)
    /// A third-party invitation revoked (its content emptied): the name it had, when the previous content is known.
    case thirdPartyInviteRevoked(UserText?)
}

/// What an `m.room.server_acl` event changed, against its previous content (DESIGN C11).
nonisolated package struct ServerACLChange: Sendable, Equatable {
    /// Whether the change has a previous ACL to compare with.
    package let baseline: ServerACLBaseline
    /// Servers now kept out: added to `deny` or taken off `allow`; with no previous rules, the `deny` list.
    package let notAllowed: [UserText]
    /// Servers let back in: taken off `deny` or added to `allow`.
    package let allowedAgain: [UserText]
    /// Whether servers addressed by an IP literal may take part, when that changed.
    package let ipLiterals: IPLiteralChange

    /// A change from its parts.
    package init(baseline: ServerACLBaseline, notAllowed: [UserText], allowedAgain: [UserText], ipLiterals: IPLiteralChange) {
        self.baseline = baseline
        self.notAllowed = notAllowed
        self.allowedAgain = allowedAgain
        self.ipLiterals = ipLiterals
    }
}

/// What a server ACL change is compared with.
nonisolated package enum ServerACLBaseline: Sendable, Hashable {
    /// The event's `unsigned.prev_content`.
    case previousRules
    /// No previous content: the first ACL, or one whose previous content the server did not send. The line is the
    /// summary form.
    case noPreviousRules
}

/// A change of `allow_ip_literals`.
nonisolated package enum IPLiteralChange: Sendable, Hashable {
    /// Unchanged (or left at the default, allowed).
    case unchanged
    /// Servers addressed by IP may take part again.
    case allowed
    /// Servers addressed by IP may not take part.
    case notAllowed
}

/// One member's change.
nonisolated package struct MembershipChange: Sendable, Equatable {
    /// The member the event is about.
    package let subject: UserId
    /// The member's name as the room names them now, as their message rows do; else the event's `displayname`, else
    /// its previous content's.
    package let subjectName: UserText?
    /// What happened.
    package let kind: MembershipChangeKind
    /// The invite itself can arrive before the account's direct-chat list.
    var directInvitation = false
    /// The `reason` the content gives (a removal's, a ban's, a declined request's).
    package let reason: UserText?

    /// A change from its parts.
    package init(subject: UserId, subjectName: UserText?, kind: MembershipChangeKind, reason: UserText?) {
        self.subject = subject
        self.subjectName = subjectName
        self.kind = kind
        self.reason = reason
    }

    /// Whether the change may fold into a collapsed run (DESIGN C11): joins, a member's own leave or declined invitation,
    /// invites, cancelled invitations and profile changes do, each without a reason; removals, bans, unbans, knocks, knock
    /// outcomes and any change carrying a reason are acts a person reads, so they stand alone and end the run before them.
    package var folding: MembershipFolding {
        guard reason == nil else {
            return .standsAlone
        }
        switch kind {
        case .joined, .left, .invited, .declinedInvite, .inviteWithdrawn, .profileChanged, .thirdPartyInviteBound, .other: return .folds
        case .kicked, .banned, .kickedAndBanned, .unbanned, .knocked, .knockedAgain, .knockAccepted, .knockWithdrawn, .knockDeclined:
            return .standsAlone
        }
    }
}

/// Whether a membership change may join a collapsed run.
nonisolated package enum MembershipFolding: Sendable, Hashable {
    /// It may.
    case folds
    /// It is a line of its own.
    case standsAlone
}

/// What happened to a member: one case per line of the `m.room.member` transition table (`m.room.member.yaml`; DESIGN
/// C11). The "No change" and "Must never happen" cells have no case: they show no line.
nonisolated package enum MembershipChangeKind: Sendable, Hashable {
    /// leave → join or invite → join.
    case joined
    /// join → leave, sent by the member.
    case left
    /// leave → invite.
    case invited
    /// invite → leave, sent by the member.
    case declinedInvite
    /// invite → leave, sent by someone else (the invitation was cancelled).
    case inviteWithdrawn
    /// join → leave, sent by someone else.
    case kicked
    /// leave, invite or knock → ban.
    case banned
    /// join → ban.
    case kickedAndBanned
    /// ban → leave.
    case unbanned
    /// leave → knock.
    case knocked
    /// invite → knock (re-knocking).
    case knockedAgain
    /// knock → invite.
    case knockAccepted
    /// knock → leave, sent by the member.
    case knockWithdrawn
    /// knock → leave, sent by someone else.
    case knockDeclined
    /// join → join: the display name or avatar changed.
    case profileChanged(ProfileChange)
    /// leave → invite carrying `third_party_invite`: the invitee's server bound a third-party invitation to the member;
    /// the name is the invitation's `display_name`. This line replaces the table's invite line for such an event.
    case thirdPartyInviteBound(UserText)
    /// A membership this build does not know.
    case other
}

/// What a join → join changed.
nonisolated package struct ProfileChange: Sendable, Hashable {
    /// The display name.
    package let name: ProfileNameChange
    /// The avatar.
    package let avatar: ProfileAvatarChange

    /// A change from its parts.
    package init(name: ProfileNameChange, avatar: ProfileAvatarChange) {
        self.name = name
        self.avatar = avatar
    }
}

/// How a member's display name changed.
nonisolated package enum ProfileNameChange: Sendable, Hashable {
    /// It did not.
    case unchanged
    /// It is now this name; the previous one when there was one.
    case set(UserText, previous: UserText?)
    /// It was removed; the previous one.
    case removed(previous: UserText)
}

/// How a member's avatar changed.
nonisolated package enum ProfileAvatarChange: Sendable, Hashable {
    /// It did not.
    case unchanged
    /// It was set or replaced.
    case changed
    /// It was removed.
    case removed
}

/// A run of collapsed rows, which shows as Slack's quiet row: who did what, then the time of its first change.
nonisolated package struct CollapsedRun: Sendable, Equatable {
    /// The membership changes, in order.
    package let changes: [MembershipChange]
    /// The individual rows with their original event identities, in chronological order.
    package let rows: [TimelineItem]
    /// How many hidden events the run also covers.
    package let hiddenEvents: Int
    /// The time of its first change, formatted as a name row's.
    package let time: String
    /// Whether the timeline is showing the individual events under the summary.
    package var expanded = false

    /// A run from its parts.
    package init(changes: [MembershipChange], hiddenEvents: Int, time: String, rows: [TimelineItem] = []) {
        self.changes = changes
        self.hiddenEvents = hiddenEvents
        self.time = time
        self.rows = rows
    }
}

/// Why an event cannot be shown.
nonisolated package enum UnsupportedReason: Sendable, Hashable {
    /// A type Fabric does not model, with its body text when it has one.
    case unknownType(EventType)
    /// The content fails the type's required fields.
    case malformed
}

/// A gap a timeline shows: one of the room's sequences (DC 7.2) or one of a thread's order (DC 8.5). The two live in
/// separate tables with separate rowids, so the kind decides which demand fills it: a thread gap's ID read as a room
/// gap's would fill an unrelated gap of the room, or none.
nonisolated package enum HistoryGap: Sendable, Hashable {
    /// A gap of the room's main sequence or an island (`timeline_gap`), filled by `/messages`.
    case room(GapID)
    /// A gap of a thread's order (`thread_gap`), filled by `/relations`.
    case thread(ThreadGapID)
}

/// A gap row.
nonisolated package struct GapItem: Sendable, Hashable {
    /// The gap.
    package let gap: HistoryGap
    /// Its fill state.
    package let fill: GapFill
    /// The visible event preceding this gap, where the page includes one.
    package let after: ServerInstant?

    package init(gap: HistoryGap, fill: GapFill, after: ServerInstant? = nil) {
        self.gap = gap
        self.fill = fill
        self.after = after
    }
}

/// A day separator row.
nonisolated package struct DaySeparatorItem: Sendable, Hashable {
    /// The day.
    package let day: DayStamp
    /// The day as shown.
    package let text: String

    /// A separator of `day` shown as `text`.
    package init(day: DayStamp, text: String) {
        self.day = day
        self.text = text
    }
}
