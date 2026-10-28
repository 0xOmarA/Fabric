package import FabricCore
package import FabricE2EE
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
}

/// What a timeline row shows.
nonisolated package enum TimelineItemContent: Sendable, Equatable {
    /// A text, notice, emote or server notice.
    case message(MessageItem)
    /// An image, video, audio clip, file or sticker.
    case media(MediaItem)
    /// A location.
    case location(LocationItem)
    /// A call event.
    case call(CallItem)
    /// An in-room verification request.
    case verificationRequest(EventHeader)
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
}

/// An outgoing item as its echo row shows it (DC 7.7, 12.3): it keeps its transaction identity from the user's
/// action until its placed event replaces it.
nonisolated package struct OutgoingEchoItem: Sendable, Equatable {
    /// The item's identity for life.
    package let transaction: TransactionId
    /// What it sends.
    package let kind: OutgoingKind
    /// Its body text, when its content has one.
    package let body: UserText?
    /// The send state.
    package let phase: OutgoingPhase
    /// Where its queue stands.
    package let queue: OutgoingQueueState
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
    package let time: String
    /// Whether an edit replaced the content.
    package let edit: EditMark
    /// Reaction groups in first-seen order.
    package let reactions: [ReactionItem]
    /// The thread the event roots.
    package let thread: ThreadMark
    /// A redaction of the event still queued or sending (CR-W14-20), read in the snapshot of the row's other facts, so it
    /// clears in the frame the redaction lands (the row turns `redacted`), is cancelled or is refused. A header built
    /// without the timeline's read (a test's row, a quote) has none.
    package var pendingRedaction: PendingRedactionMark = .none
}

/// Whether a redaction of an event is on its way (CR-W14-20): an Undo Send… or Remove… that is queued or sending. It is
/// not an `OutgoingPhase` of the event, which was sent long ago, so a row reads it here rather than from a phase.
nonisolated package enum PendingRedactionMark: Sendable, Hashable {
    /// None is queued or sending.
    case none
    /// This one: queued or sending, an unsend of the account's own event or a removal of another's, with its reason.
    case pending(PendingRedaction)
}

/// A sender as shown.
nonisolated package enum SenderLabel: Sendable, Hashable {
    /// The member's disambiguated name.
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
    package let header: EventHeader
    /// How the text is styled.
    package let style: MessageStyle
    /// The sanitised content (DC 8.3's effective content).
    package let document: RichDocument
    /// The mentions the shown revision makes: its `m.mentions`, or the document's pills when it carries none
    /// (DC 21.4). Editing the message compares against them, so the edit's outer `m.mentions` pings only the users
    /// it adds (ES 1.7.6).
    package let mentions: DocumentMentions
    /// The event it replies to.
    package let reply: ReplyMark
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
    package let header: EventHeader
    /// Which kind.
    package let kind: MediaKind
    /// The media fields as sent: source, file name, declared metadata (untrusted, ES 1.5.5).
    package let media: MediaMessage
    /// The body (file name or description).
    package let body: UserText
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
    package let header: EventHeader
    /// The description.
    package let body: UserText
    /// The `geo:` URI.
    package let geoUri: String
}

/// A call event.
nonisolated package struct CallItem: Sendable, Equatable {
    /// The header.
    package let header: EventHeader
    /// What happened.
    package let event: CallEventKind
}

/// What a call event says.
nonisolated package enum CallEventKind: Sendable, Hashable {
    /// The sender started a call.
    case invited(CallMedia)
    /// The call was answered.
    case answered
    /// The call ended.
    case ended
    /// The call was declined.
    case rejected
}

/// A call's media.
nonisolated package enum CallMedia: Sendable, Hashable {
    /// Audio only.
    case voice
    /// With video.
    case video
}

/// A poll's start.
nonisolated package struct PollItem: Sendable, Equatable {
    /// The header.
    package let header: EventHeader
    /// The question's text.
    package let question: UserText
}

/// A state change.
nonisolated package struct StateChangeItem: Sendable, Equatable {
    /// The header.
    package let header: EventHeader
    /// What changed.
    package let change: StateChange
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
    /// The room's policy server (`policy_servers.md`): its name, absent when the event removes it.
    case policyServer(UserText?)
}

/// One member's change.
nonisolated package struct MembershipChange: Sendable, Equatable {
    /// The member the event is about.
    package let subject: UserId
    /// The member's name in the event, when it carries one.
    package let subjectName: UserText?
    /// What happened.
    package let kind: MembershipChangeKind
}

/// What happened to a member.
nonisolated package enum MembershipChangeKind: Sendable, Hashable {
    /// Joined.
    case joined
    /// Left.
    case left
    /// Was invited.
    case invited
    /// Declined an invite.
    case declinedInvite
    /// Had an invite withdrawn.
    case inviteWithdrawn
    /// Was removed by someone else.
    case kicked
    /// Was banned.
    case banned
    /// Was unbanned.
    case unbanned
    /// Asked to join.
    case knocked
    /// Changed display name or avatar.
    case profileChanged
    /// A membership this build does not know.
    case other
}

/// A run of collapsed rows.
nonisolated package struct CollapsedRun: Sendable, Equatable {
    /// The membership changes, in order.
    package let changes: [MembershipChange]
    /// How many hidden events the run also covers.
    package let hiddenEvents: Int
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
}

/// A day separator row.
nonisolated package struct DaySeparatorItem: Sendable, Hashable {
    /// The day.
    package let day: DayStamp
    /// The day as shown.
    package let text: String
}
