package import Foundation
internal import FabricStrings

/// The conversation a composer writes to, as its placeholder names it (DESIGN.md 3.11.5): the name the list shows,
/// the room's leading glyph as its sidebar row draws it (none for a one-to-one conversation), and whether the
/// conversation lacks `m.room.encryption`, read from the same state as the header's badge.
nonisolated package struct ComposerSubject: Sendable, Equatable {
    /// The name the list shows.
    let title: ConversationTitle
    package var name: String { title.visible }
    /// The room's leading glyph; `nil` for a one-to-one conversation.
    package let glyph: ComposerRoomGlyph?
    /// Whether the conversation has no `m.room.encryption`.
    package let notEncrypted: Bool

    package init(name: String, glyph: ComposerRoomGlyph?, notEncrypted: Bool) {
        self.title = ConversationTitle(name: name, address: nil)
        self.glyph = glyph
        self.notEncrypted = notEncrypted
    }
}

/// A room's leading glyph ([C34]): `number` for a room anyone or the space can join, Slack's `lock` for one people must
/// be invited to or ask to join.
nonisolated package enum ComposerRoomGlyph: Sendable, Equatable {
    /// `number`.
    case number
    /// `lock`.
    case privateRoom
}

/// What the composer is writing, which picks the placeholder's words (DESIGN.md 3.11.5).
nonisolated package enum ComposerPurpose: Sendable, Equatable {
    /// A new message in the conversation.
    case message
    /// A rich reply, or the conversation's box replying in a thread.
    case reply
    /// A reply in the thread card.
    case threadReply
    /// The caption of the one attachment waiting.
    case caption
    /// The question of the poll the poll editor writes (DESIGN C44).
    case pollQuestion
}

/// The composer's placeholder (DESIGN.md 3.11.5): "Message", the room's glyph and its name, or "Reply…", "Reply to
/// thread…" or "Add a caption", ending " (not encrypted)" in a conversation without encryption. If the destination
/// doesn't fit, the glyph and name go and "Message (not encrypted)" stays whole.
///
/// ```swift
/// let placeholder = ComposerPlaceholder(subject: subject, purpose: .message).fitted(to: 288) { width(of: $0) }
/// ```
nonisolated package struct ComposerPlaceholder: Sendable, Equatable {
    /// The leading words: "Message", "Reply…", "Reply to thread…" or "Add a caption".
    package let lead: String
    /// The room's glyph after the lead, if shown.
    package let glyph: ComposerRoomGlyph?
    private let title: ConversationTitle?
    package var name: String? { title?.visible }
    /// "(not encrypted)" in a conversation without encryption.
    package var suffix: String?

    package init(lead: String, glyph: ComposerRoomGlyph?, name: String?, suffix: String?) {
        self.init(lead: lead, glyph: glyph, title: name.map { ConversationTitle(name: $0, address: nil) }, suffix: suffix)
    }

    private init(lead: String, glyph: ComposerRoomGlyph?, title: ConversationTitle?, suffix: String?) {
        self.lead = lead
        self.glyph = glyph
        self.title = title
        self.suffix = suffix
    }

    /// The placeholder for writing `purpose` in `subject`'s conversation; a subject not named yet (its conversation's
    /// facts are being read and the list does not show it) gives the lead alone, with no glyph.
    package init(subject: ComposerSubject, purpose: ComposerPurpose) {
        let suffix = subject.notEncrypted ? L10n.composerPlaceholderNotEncrypted() : nil
        let named = !subject.name.isEmpty
        switch purpose {
        case .message:
            self.init(lead: L10n.composerPlaceholderMessage(), glyph: named ? subject.glyph : nil, title: named ? subject.title : nil, suffix: suffix)
        case .reply:
            self.init(lead: L10n.composerPlaceholderReply(), glyph: nil, name: nil, suffix: suffix)
        case .threadReply:
            self.init(lead: L10n.composerPlaceholderReplyToThread(), glyph: nil, name: nil, suffix: suffix)
        case .caption:
            self.init(lead: L10n.composerPlaceholderCaption(), glyph: nil, name: nil, suffix: suffix)
        case .pollQuestion:
            self.init(lead: L10n.pollEditorQuestionPlaceholder(), glyph: nil, name: nil, suffix: suffix)
        }
    }

    /// The words as VoiceOver reads them, without the glyph: "Message design-review", "Message glass-experiments, not
    /// encrypted".
    package var spoken: String {
        let words = [lead, title?.spoken].compactMap { $0 }.joined(separator: " ")
        return suffix == nil ? words : L10n.composerPlaceholderSpokenNotEncrypted(placeholder: words)
    }

    /// Measure the whole phrase so the lead, glyph and safety cue keep their space.
    package func fitted(to width: CGFloat, measure: (ComposerPlaceholder) -> CGFloat) -> ComposerPlaceholder {
        guard let title else { return self }
        func candidate(_ text: String) -> ComposerPlaceholder {
            let mark = glyph == .number && text.hasPrefix("#") ? nil : glyph
            return ComposerPlaceholder(lead: lead, glyph: mark, name: text, suffix: suffix)
        }
        let fitted = title.fitted { measure(candidate($0)) <= width }
        return fitted.map(candidate) ?? ComposerPlaceholder(lead: lead, glyph: nil, name: nil, suffix: suffix)
    }
}

nonisolated extension ComposerSubject {
    init(recipientTitle: ConversationTitle) {
        title = recipientTitle
        glyph = nil
        notEncrypted = false
    }

    /// The subject the conversation header shows: its name, its kind's glyph (none for a person) and its "Not
    /// encrypted" fact, so the placeholder, the badge and the room row never disagree.
    package init(header: ConversationHeaderContent) {
        let glyph: ComposerRoomGlyph? =
            switch header.kind {
            case .publicRoom: .number
            case .privateRoom: .privateRoom
            case .person: nil
            }
        title = header.title
        self.glyph = glyph
        notEncrypted = header.notEncrypted
    }
}
