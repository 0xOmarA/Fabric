package import FabricCore
package import FabricJSON
package import FabricProtocol
package import FabricRichText
internal import FabricStore

/// The one latest-event rule of DC 10.3 (Law 18): which events a room's preview may show and what it shows.
///
/// Candidates are main-sequence events (thread replies excluded) of the display types `m.room.message`,
/// `m.room.encrypted`, `m.sticker`, `m.poll.start`, call invites, the user's own membership changes and
/// invites. A redacted event, an edit (`m.replace`), an event decrypted to another type and every other
/// state event are not candidates. A candidate shows its effective (edited) content, the user's queued edit
/// winning while it exists; an undecryptable candidate shows the "encrypted message" state until it decrypts.
/// The preview text is the rich-text pipeline's preview projection (reply fallbacks stripped, at most
/// `PlainProjection.previewLimit` grapheme clusters).
///
/// `candidacy(of:)` is the per-event formula both the incremental pointer and the rebuild call (DC 4.1).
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
        guard case .none = input.redaction, input.timeline == .main else {
            return .notCandidate
        }
        switch input.payload {
        case .undecryptable:
            return .candidate(.undecryptable)
        case .readable(let type, let content):
            switch input.relation {
            case .replacement:
                return .notCandidate
            case .notReplacement:
                return candidacy(type: type, content: content, input: input, words: words)
            }
        }
    }

    /// The candidacy of a readable event of `type`.
    private static func candidacy(type: String, content: JSONView?, input: LatestEventInput, words: ProjectionVocabulary)
        -> LatestCandidacy
    {
        switch (type, input.stateKey) {
        case ("m.room.message", .none):
            let effective = input.effectiveContent ?? content
            return .candidate(effective.flatMap { try? RoomMessageContent(json: $0) }.map { preview(of: $0, words: words) } ?? .none)
        case ("m.sticker", .none):
            return .candidate(.media)
        case ("m.poll.start", .none), ("org.matrix.msc3381.poll.start", .none):
            let question = content.flatMap { try? PollStartContent(json: $0) }?.poll.question.plainText
            return .candidate(question.map { text(RichContent.document(plainBody: $0), words: words) } ?? .none)
        case ("m.call.invite", .none):
            return .candidate(.none)
        case ("m.room.member", .some(let stateKey)):
            return memberCandidacy(stateKey: stateKey, content: content, input: input)
        default:
            return .notCandidate
        }
    }

    /// A member event is a candidate when it is the user's own membership change or an invite.
    private static func memberCandidacy(stateKey: String, content: JSONView?, input: LatestEventInput) -> LatestCandidacy {
        guard let membership = content.flatMap({ try? MembershipState(json: $0.member("membership")) }) else {
            return .notCandidate
        }
        if membership == .invite {
            return .candidate(.none)
        }
        guard stateKey == input.ownUser.rawValue, membership != input.previousMembership else {
            return .notCandidate
        }
        return .candidate(.none)
    }

    /// The preview of a message: its text, or the media state for media without a caption.
    private static func preview(of message: RoomMessageContent, words: ProjectionVocabulary) -> SummaryPreview {
        switch message.kind {
        case .image(let media), .video(let media), .audio(let media), .file(let media):
            guard media.caption != nil || (media.filename.map { $0 != message.body } ?? false) else {
                return .media
            }
            return text(RichContent.document(for: message), words: words)
        case .text, .emote, .notice, .location, .serverNotice, .keyVerificationRequest, .unknown:
            return text(RichContent.document(for: message), words: words)
        }
    }

    /// The preview projection of a document; an empty projection has no text to show.
    private static func text(_ document: RichDocument, words: ProjectionVocabulary) -> SummaryPreview {
        let projected = PlainProjection.text(of: document, for: .preview(words), names: NoMentionNames())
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
    /// The account's user.
    package let ownUser: UserId

    /// An input from its parts.
    package init(
        redaction: LatestRedaction, timeline: LatestTimeline, stateKey: String?, payload: LatestPayload, relation: LatestRelation,
        effectiveContent: JSONView?, previousMembership: MembershipState?, ownUser: UserId
    ) {
        self.redaction = redaction
        self.timeline = timeline
        self.stateKey = stateKey
        self.payload = payload
        self.relation = relation
        self.effectiveContent = effectiveContent
        self.previousMembership = previousMembership
        self.ownUser = ownUser
    }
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
