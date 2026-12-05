package import Foundation
internal import FabricStrings

/// The conversation a composer writes to, as its placeholder names it (DESIGN.md 3.11.5): the name the list shows,
/// the room's leading glyph as its sidebar row draws it (none for a one-to-one conversation), and whether the
/// conversation lacks `m.room.encryption`, read from the same state as the header's badge.
nonisolated package struct ComposerSubject: Sendable, Equatable {
    /// The name the list shows.
    package let name: String
    /// The room's leading glyph; `nil` for a one-to-one conversation.
    package let glyph: ComposerRoomGlyph?
    /// Whether the conversation has no `m.room.encryption`.
    package let notEncrypted: Bool

    /// A subject from its parts.
    package init(name: String, glyph: ComposerRoomGlyph?, notEncrypted: Bool) {
        self.name = name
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
/// thread…" or "Add a caption", ending " (not encrypted)" in a conversation without encryption. Only the name is ever cut, at its end with
/// "…"; when not one character of it fits, the glyph and the name go and "Message (not encrypted)" stays whole.
///
/// ```swift
/// let placeholder = ComposerPlaceholder(subject: subject, purpose: .message).fitted(to: 288) { width(of: $0) }
/// ```
nonisolated package struct ComposerPlaceholder: Sendable, Equatable {
    /// The leading words: "Message", "Reply…", "Reply to thread…" or "Add a caption".
    package let lead: String
    /// The room's glyph after the lead, if shown.
    package let glyph: ComposerRoomGlyph?
    /// The conversation's name, if shown, cut at its end when it does not fit.
    package let name: String?
    /// "(not encrypted)" in a conversation without encryption.
    package let suffix: String?

    /// A placeholder from its parts.
    package init(lead: String, glyph: ComposerRoomGlyph?, name: String?, suffix: String?) {
        self.lead = lead
        self.glyph = glyph
        self.name = name
        self.suffix = suffix
    }

    /// The placeholder for writing `purpose` in `subject`'s conversation; a subject not named yet (its conversation's
    /// facts are being read and the list does not show it) gives the lead alone, with no glyph.
    package init(subject: ComposerSubject, purpose: ComposerPurpose) {
        let suffix = subject.notEncrypted ? L10n.composerPlaceholderNotEncrypted() : nil
        let named = !subject.name.isEmpty
        switch purpose {
        case .message:
            self.init(
                lead: L10n.composerPlaceholderMessage(), glyph: named ? subject.glyph : nil, name: named ? subject.name : nil, suffix: suffix)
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
        let words = [lead, name].compactMap { $0 }.joined(separator: " ")
        return suffix == nil ? words : L10n.composerPlaceholderSpokenNotEncrypted(placeholder: words)
    }

    /// The placeholder cut to fit `width` as `measure` measures a placeholder: the name loses characters from its end,
    /// replaced by "…"; when no character of it fits, the glyph and the name are dropped. The lead and the suffix are
    /// never cut.
    package func fitted(to width: CGFloat, measure: (ComposerPlaceholder) -> CGFloat) -> ComposerPlaceholder {
        guard let name, measure(self) > width else {
            return self
        }
        let characters = Array(name)
        var low = 1
        var high = characters.count - 1
        var best: ComposerPlaceholder?
        while low <= high {
            let count = (low + high) / 2
            let candidate = ComposerPlaceholder(lead: lead, glyph: glyph, name: String(characters.prefix(count)) + "…", suffix: suffix)
            if measure(candidate) <= width {
                best = candidate
                low = count + 1
            } else {
                high = count - 1
            }
        }
        return best ?? ComposerPlaceholder(lead: lead, glyph: nil, name: nil, suffix: suffix)
    }
}

nonisolated extension ComposerSubject {
    /// The subject the conversation header shows: its name, its kind's glyph (none for a person) and its "Not
    /// encrypted" fact, so the placeholder, the badge and the room row never disagree.
    package init(header: ConversationHeaderContent) {
        let glyph: ComposerRoomGlyph? =
            switch header.kind {
            case .publicRoom: .number
            case .privateRoom: .privateRoom
            case .person: nil
            }
        self.init(name: header.name, glyph: glyph, notEncrypted: header.notEncrypted)
    }
}
