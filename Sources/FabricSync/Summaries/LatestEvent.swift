package import FabricCore
package import FabricJSON
package import FabricProtocol
package import FabricRichText
internal import FabricStore

/// The one latest-event rule of DC 10.3 (Law 18): which events a room's preview may show and what it shows.
///
/// Candidates are main-sequence events (thread replies excluded) of the display types `m.room.message`,
/// `m.room.encrypted`, `m.sticker`, `m.poll.start`, call invites, the user's own membership changes and
/// invites. A redacted event, an edit (`m.replace`), an event decrypted to another type, every other state event,
/// an `m.server_notice` message in a room without the `m.server_notice` tag (DC 9.9, which the timeline hides) and a
/// message event whose sender is in `ignored_user` (DC 9.9 "Ignored users": the timeline hides it, and
/// `ignore_users.md` asks clients to hide an ignored user's earlier content) are not candidates; an ignored user's
/// state candidates (an invite they sent) still are, since the specification keeps state events visible. A candidate shows its effective (edited) content, the user's queued edit winning while it
/// exists, except that an edit into a server notice outside the notices room is ignored, as the timeline ignores
/// it; an undecryptable candidate shows the "encrypted message" state until it decrypts.
/// A candidate the conversation's activity line choices hide is not one either (DESIGN 3.8.8.7: a hidden line is never
/// the preview, the newest shown line is): of the candidates, only two are activity lines (`ActivityLineKind.of`, the
/// message list's one table): another person's invitation, a joins-and-leaves line, and a message, sticker, poll or call
/// invite whose content does not decode, an unsupported line. The account's own membership changes are never hidden.
/// The choices are the stored documents as the server holds them (`PreviewActivityLines`), not this Mac's pending edits.
/// The preview text is the rich-text pipeline's preview projection (reply fallbacks stripped, at most
/// `PlainProjection.previewLimit` grapheme clusters).
///
/// `candidacy(of:)` is the per-event formula both the incremental pointer and the rebuild call (DC 4.1). It is
/// split in two steps so the pointer pays for a preview only once per room: `qualification(of:)` decides
/// candidacy from the event's head (everything but its effective content) and returns what the preview is built
/// from, and `LatestPreviewBasis.preview(effectiveContent:words:)` builds the preview of the one candidate that
/// wins. The rich-text projection and the effective-content reads are the expensive parts, and a catch-up
/// segment places many candidates per room of which only the newest is shown.
///
/// ```swift
/// switch LatestEvent.candidacy(of: input, words: vocabulary) {
/// case .candidate(let preview): ...   // the room's latest event shows `preview`
/// case .notCandidate: ...             // look further back
/// }
/// ```
package enum LatestEvent {
    /// Whether the event described by `input` can be a room's latest event, and its preview.
    package static func candidacy(of input: LatestEventInput, words: ProjectionVocabulary) -> LatestCandidacy {
        switch qualification(of: input.head) {
        case .candidate(let basis): .candidate(basis.preview(effectiveContent: input.effectiveContent, words: words))
        case .notCandidate: .notCandidate
        }
    }

    /// Whether the event described by `head` can be a room's latest event, and what its preview is built from;
    /// no preview text is produced here.
    static func qualification(of head: LatestEventHead) -> LatestQualification {
        guard case .none = head.redaction, head.timeline == .main else {
            return .notCandidate
        }
        if case .ignored = head.sender, head.stateKey == nil {
            return .notCandidate
        }
        switch head.payload {
        case .undecryptable:
            return .candidate(.fixed(.undecryptable))
        case .readable(let type, let content):
            switch head.relation {
            case .replacement:
                return .notCandidate
            case .notReplacement:
                return qualification(type: type, content: content, head: head)
            }
        }
    }

    /// The qualification of a readable event of `type`.
    private static func qualification(type: String, content: JSONView?, head: LatestEventHead) -> LatestQualification {
        switch (type, head.stateKey) {
        case ("m.room.message", .none):
            guard !head.serverNotices.ignores(type: type, content: content), !hidesUnsupported(type: type, content: content, head: head) else {
                return .notCandidate
            }
            return .candidate(.message(content, head.serverNotices))
        case ("m.sticker", .none):
            return hidesUnsupported(type: type, content: content, head: head) ? .notCandidate : .candidate(.fixed(.media))
        case ("m.poll.start", .none), ("org.matrix.msc3381.poll.start", .none):
            return hidesUnsupported(type: type, content: content, head: head) ? .notCandidate : .candidate(.poll(content))
        case ("m.call.invite", .none):
            return hidesUnsupported(type: type, content: content, head: head) ? .notCandidate : .candidate(.fixed(.none))
        case ("m.room.member", .some(let stateKey)):
            return memberQualification(stateKey: stateKey, content: content, head: head)
        default:
            return .notCandidate
        }
    }

    /// Whether the conversation hides unsupported lines and this content of `type` is one: the message list shows a
    /// content of a candidate type that does not decode as an unsupported line (`EventClassifier`, `ActivityLineKind.of`).
    /// The content is decoded only where unsupported lines are hidden.
    private static func hidesUnsupported(type: String, content: JSONView?, head: LatestEventHead) -> Bool {
        guard head.activity.hidden.contains(.unsupported) else {
            return false
        }
        guard let content, let eventType = try? EventType(type), case .valid = EventContent.decode(type: eventType, from: content) else {
            return true
        }
        return false
    }

    /// A member event is a candidate when it is the user's own membership change or an invite. A hidden join,
    /// voluntary departure or request to join is skipped. Incoming invitations and moderation notices about the
    /// account stay eligible.
    private static func memberQualification(stateKey: String, content: JSONView?, head: LatestEventHead) -> LatestQualification {
        guard let membership = content.flatMap({ try? MembershipState(json: $0.member("membership")) }) else {
            return .notCandidate
        }
        if membership == .invite {
            guard stateKey == head.ownUser.rawValue || !head.activity.hidden.contains(.joinsAndLeaves) else {
                return .notCandidate
            }
            return .candidate(.fixed(.none))
        }
        guard stateKey == head.ownUser.rawValue, membership != head.previousMembership else {
            return .notCandidate
        }
        if head.activity.hidden.contains(.joinsAndLeaves) {
            switch (head.previousMembership ?? .leave, membership) {
            case (.leave, .join), (.unknown, .join), (.invite, .join):
                return .notCandidate
            case (.join, .leave), (.invite, .leave), (.knock, .leave), (_, .knock), (_, .unknown):
                if head.sentByAccount {
                    return .notCandidate
                }
            default:
                break
            }
        }
        return .candidate(.fixed(.none))
    }
}

/// Whether an event qualifies as a room's latest event, before its preview is built.
enum LatestQualification: Sendable {
    /// A candidate whose preview is built from this basis.
    case candidate(LatestPreviewBasis)
    /// Not a candidate.
    case notCandidate
}

/// What a candidate's preview is built from: kept unbuilt until the candidate is known to be the one shown.
enum LatestPreviewBasis: Sendable {
    /// An `m.room.message` with its own content and the room's server-notice status; an effective (edited) content
    /// replaces it unless the room ignores it (an edit into a server notice outside the notices room).
    case message(JSONView?, ServerNoticeRoom)
    /// A poll start with its content.
    case poll(JSONView?)
    /// A preview that needs no text: media, the encrypted state, or nothing.
    case fixed(SummaryPreview)

    /// Whether the preview reads the event's effective content (only messages show their edits).
    var readsEffectiveContent: Bool {
        switch self {
        case .message: true
        case .poll, .fixed: false
        }
    }

    /// The preview: the rich-text pipeline's preview projection of the text, the media state for media
    /// without a caption, or the fixed state.
    func preview(effectiveContent: JSONView?, words: ProjectionVocabulary, names: any MentionNameLookup = NoMentionNames()) -> SummaryPreview {
        switch self {
        case .message(let content, let serverNotices):
            let shownEdit = effectiveContent.flatMap { serverNotices.ignores(type: "m.room.message", content: $0) ? nil : $0 }
            let effective = shownEdit ?? content
            return effective.flatMap { try? RoomMessageContent(json: $0) }.map { Self.preview(of: $0, words: words, names: names) } ?? .none
        case .poll(let content):
            let question = content.flatMap { try? PollStartContent(json: $0) }?.poll.question.plainText
            return question.map { Self.text(RichContent.document(plainBody: $0), words: words, names: names) } ?? .none
        case .fixed(let preview):
            return preview
        }
    }

    /// The people the preview's text mentions by pills, whose names the preview reads (owner report R14).
    func mentionedPeople(effectiveContent: JSONView?) -> [UserId] {
        guard case .message(let content, let serverNotices) = self else {
            return []
        }
        let shownEdit = effectiveContent.flatMap { serverNotices.ignores(type: "m.room.message", content: $0) ? nil : $0 }
        guard let message = (shownEdit ?? content).flatMap({ try? RoomMessageContent(json: $0) }) else {
            return []
        }
        return MentionExtractor.mentions(in: RichContent.document(for: message)).users
    }

    /// The preview of a message: its text, or the media state for media without a caption.
    private static func preview(of message: RoomMessageContent, words: ProjectionVocabulary, names: any MentionNameLookup) -> SummaryPreview {
        switch message.kind {
        case .image(let media), .video(let media), .audio(let media), .file(let media):
            guard media.caption != nil || (media.filename.map { $0 != message.body } ?? false) else {
                return .media
            }
            return text(RichContent.document(for: message), words: words, names: names, reply: message.relatesTo?.inReplyTo != nil)
        case .text, .emote, .notice, .location, .serverNotice, .keyVerificationRequest, .unknown:
            return text(RichContent.document(for: message), words: words, names: names, reply: message.relatesTo?.inReplyTo != nil)
        }
    }

    /// The preview projection of a document, its pills named by `names`; an empty projection has no text to show.
    private static func text(_ document: RichDocument, words: ProjectionVocabulary, names: any MentionNameLookup, reply: Bool = false) -> SummaryPreview {
        if reply, case .quote? = document.blocks.first {
            let authored = document.blocks.drop { if case .quote = $0 { true } else { false } }
            let preview = PlainProjection.text(of: RichDocument(blocks: Array(authored)), for: .preview(words), names: names)
            if preview != UserText("") { return .text(preview) }
        }
        let projected = PlainProjection.text(of: document, for: .preview(words), names: names)
        return projected == UserText("") ? .none : .text(projected)
    }
}

/// Whether an event can be a room's latest event (DC 10.3).
package enum LatestCandidacy: Sendable, Equatable {
    /// A candidate, previewed this way.
    case candidate(SummaryPreview)
    /// Not a candidate: hidden, redacted, a state event other than the listed membership changes, or a thread
    /// reply.
    case notCandidate
}

/// What a room's preview shows (`room_summary.preview_state` with `preview_text`, DC 3.5).
package enum SummaryPreview: Sendable, Equatable {
    /// Text, sealed in encrypted rooms.
    case text(UserText)
    /// The latest event cannot be decrypted yet ("encrypted message"), recomputed when it decrypts (C87).
    case undecryptable
    /// The latest event was redacted.
    case redacted
    /// Media without text.
    case media
    /// Nothing to preview: no latest item, or one that presentation describes from its type (a call, a
    /// membership change).
    case none

    /// The stored state code.
    var state: PreviewState {
        switch self {
        case .text: .text
        case .undecryptable: .undecryptable
        case .redacted: .redacted
        case .media: .media
        case .none: .none
        }
    }
}

/// One event as the latest-event rule reads it.
package struct LatestEventInput: Sendable {
    /// Whether the stored bytes are the redacted form.
    package let redaction: LatestRedaction
    /// Which timeline the event belongs to.
    package let timeline: LatestTimeline
    /// The state key, for state events.
    package let stateKey: String?
    /// The event's type and content, decrypted when it was encrypted.
    package let payload: LatestPayload
    /// Whether the cleartext `m.relates_to` makes the event an edit (`m.replace`).
    package let relation: LatestRelation
    /// The effective content of an edited message: the winning edit's (or the queued edit's) `m.new_content`.
    package let effectiveContent: JSONView?
    /// The previous membership of a member event (`unsigned.prev_content.membership`), when stated; compared
    /// with the event's own `content.membership` to tell a membership change from a profile change.
    package let previousMembership: MembershipState?
    /// Whether the account ignores the event's sender.
    package let sender: LatestSender
    /// The account's user.
    package let ownUser: UserId
    /// Whether the room is the server-notices room, whose `m.server_notice` messages alone are what they claim.
    package let serverNotices: ServerNoticeRoom
    /// The activity lines the conversation hides (`PreviewActivityLines`).
    package let activity: ActivityLineVisibility
    /// Whether the account sent the event.
    package let sentByAccount: Bool

    /// An input from its parts.
    package init(
        redaction: LatestRedaction, timeline: LatestTimeline, stateKey: String?, payload: LatestPayload, relation: LatestRelation,
        effectiveContent: JSONView?, previousMembership: MembershipState?, sender: LatestSender, ownUser: UserId, serverNotices: ServerNoticeRoom,
        activity: ActivityLineVisibility = .everything, sentByAccount: Bool = false
    ) {
        self.redaction = redaction
        self.timeline = timeline
        self.stateKey = stateKey
        self.payload = payload
        self.relation = relation
        self.effectiveContent = effectiveContent
        self.previousMembership = previousMembership
        self.sender = sender
        self.ownUser = ownUser
        self.serverNotices = serverNotices
        self.activity = activity
        self.sentByAccount = sentByAccount
    }

    /// Everything but the effective content, which only the preview reads.
    var head: LatestEventHead {
        LatestEventHead(
            redaction: redaction, timeline: timeline, stateKey: stateKey, payload: payload, relation: relation,
            previousMembership: previousMembership, sender: sender, ownUser: ownUser, serverNotices: serverNotices, activity: activity,
            sentByAccount: sentByAccount)
    }
}

/// One event as the latest-event rule reads it to decide candidacy: `LatestEventInput` without the effective
/// content, which costs reads of the event's edits and matters only for the preview of the candidate shown.
struct LatestEventHead: Sendable {
    /// Whether the stored bytes are the redacted form.
    let redaction: LatestRedaction
    /// Which timeline the event belongs to.
    let timeline: LatestTimeline
    /// The state key, for state events.
    let stateKey: String?
    /// The event's type and content, decrypted when it was encrypted.
    let payload: LatestPayload
    /// Whether the cleartext `m.relates_to` makes the event an edit.
    let relation: LatestRelation
    /// The previous membership of a member event, when stated.
    let previousMembership: MembershipState?
    /// Whether the account ignores the event's sender.
    let sender: LatestSender
    /// The account's user.
    let ownUser: UserId
    /// Whether the room is the server-notices room (DC 9.9).
    let serverNotices: ServerNoticeRoom
    /// The activity lines the conversation hides (DESIGN 3.8.8.7).
    let activity: ActivityLineVisibility
    /// Whether the account sent this state event.
    let sentByAccount: Bool
}

/// Whether the account ignores an event's sender (`ignored_user`, DC 9.9).
package enum LatestSender: Sendable, Equatable {
    /// The sender is not in the account's ignore list.
    case shown
    /// The sender is in the account's ignore list: only their state events can be candidates.
    case ignored
}

/// Whether an event is redacted.
package enum LatestRedaction: Sendable, Equatable {
    /// Not redacted.
    case none
    /// Redacted.
    case redacted
}

/// Whether an event's cleartext relation makes it an edit, which is never a latest-event candidate: the
/// edited original shows the edit's content instead.
package enum LatestRelation: Sendable, Equatable {
    /// An edit (`m.relates_to.rel_type` is `m.replace`).
    case replacement
    /// Any other relation, or none.
    case notReplacement
}

/// Which timeline an event belongs to, as far as the latest-event rule cares.
package enum LatestTimeline: Sendable, Equatable {
    /// The main timeline (thread roots included).
    case main
    /// A thread, or waiting for the event that decides it.
    case thread
}

/// An event's type and content as the latest-event rule reads them.
package enum LatestPayload: Sendable {
    /// The cleartext or decrypted type with its content object.
    case readable(type: String, content: JSONView?)
    /// An encrypted event whose payload is not decrypted.
    case undecryptable
}
