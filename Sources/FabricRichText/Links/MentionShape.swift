internal import FabricCore
internal import Foundation

/// How a link to a message is drawn (owner's decision, 2026-11-18): the words its sender wrote over it stay, as ordinary
/// link text that opens the message, and the message's pill follows them, reading "Message in" and its conversation;
/// a bare address (no words, or the address of the same message) is the pill alone. The pill never shows the sender's
/// text (ES 1.7.4, the hostile-input audit's A7), so words that read like another conversation's name always stand
/// next to the pill naming the real one, and opening the link asks nothing.
///
/// Links to people and rooms are always their pill, whatever text the sender wrapped them in.
///
/// | The text over a message link | Drawn as |
/// |---|---|
/// | none | the pill |
/// | the address of the same message (matrix.to or `matrix:`) | the pill |
/// | anything else, an address of something else included | the words as a link, then the pill |
///
/// The drawing (`InlineWriter`), the plain text and the row's spoken label (`PlainProjection`) read the same shape,
/// so assistive tools read what is drawn.
///
/// ```swift
/// if MentionShape.of(target, words: MentionShape.words(of: children)) == .wordsAndPill { drawWords(children); drawPill(target) }
/// ```
package enum MentionShape: Sendable, Equatable {
    /// The pill alone.
    case pill
    /// The sender's words as a link, then the pill.
    case wordsAndPill

    /// The shape of a link to `target` whose text reads `words`.
    package static func of(_ target: MentionTarget, words: String) -> MentionShape {
        guard case .event(_, let event, _) = target else {
            return .pill
        }
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            return .pill
        }
        if case .event(_, let named, _)? = MatrixLink.parse(text)?.target, named == event {
            return .pill
        }
        return .wordsAndPill
    }

    /// The text `inlines` read as, for deciding their shape: their text, with an image as its alternative text.
    package static func words(of inlines: [RichInline]) -> String {
        inlines.map { inline in
            switch inline {
            case .text(let text): text.revealForDisplay()
            case .styled(_, let children), .colored(_, let children), .spoiler(_, let children), .link(_, let children),
                .mention(_, let children, _):
                words(of: children)
            case .inlineImage(_, let alt, _): alt.revealForDisplay()
            case .maths(let source, _): source.revealForDisplay()
            case .lineBreak: " "
            }
        }.joined()
    }
}
