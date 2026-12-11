package import AppKit

/// A room's intro at the top of its history, as Slack lays out its channel foreword (`.p-message_pane__foreword`,
/// measured on 2x captures of the reference Slack, 2026-12-05): the room's glyph and name on a 35 pt line 88 pt down, the
/// sentence 8 pt under it on 26.4 pt lines, and under the last part the foreword's 16 pt margin and the 9 pt label row
/// Slack keeps over its first day divider. Slack draws its 20-unit channel icons in a box the size of the words they
/// stand in, the ink centred, the box 2 pt before the name.
nonisolated package enum RoomIntroTokens {
    /// The row's top to the title's line: the foreword's top margin under the conversation's header.
    package static let top: CGFloat = 88
    /// Shrinks whitespace before the introduction when a narrow conversation needs more wrapped lines.
    package static func top(at width: CGFloat) -> CGFloat { width < 620 ? 28 : top }
    /// The title's line.
    package static let titleLine: CGFloat = 35
    /// The title's baseline under its line's top.
    package static let titleBaseline: CGFloat = 28.5
    /// The title's line to the sentence's first line.
    package static let titleToSentence: CGFloat = 8
    /// The sentence's line.
    package static let sentenceLine: CGFloat = 26.4
    /// The sentence's baseline under its line's top.
    package static let sentenceBaseline: CGFloat = 20.5
    /// The sentence's last line to the encryption line.
    package static let sentenceToEncryption: CGFloat = 6
    /// The encryption line.
    package static let encryptionLine: CGFloat = 18
    /// The last part to the row's bottom: the foreword's 16 pt margin and the 9 pt label row over the day divider.
    package static let bottom: CGFloat = 25
    /// The glyph's box in the title: its words' 28 pt.
    package static let titleBox: CGFloat = 28
    /// The glyph's box in the sentence: its words' 17.6 pt.
    package static let sentenceBox: CGFloat = 17.6
    /// The glyph's box to the name.
    package static let boxToName: CGFloat = 2
    /// How far a private room's title starts before the sentence (Slack's `margin-left: -6px`), so the padlock's ink
    /// stands 2 pt before the words under it.
    package static let privateTitleShift: CGFloat = 6
    /// Slack's member mention pill in an intro's sentence (`c-member_slug--link`): its fill either side of the name.
    package static let mentionInset: CGFloat = 2
    /// The mention pill's corners.
    package static let mentionCorner: CGFloat = 3

    /// The width of `glyph`'s ink in a box `box` wide: the hash's own 16 pt is its 20-unit icon at 20 pt, the
    /// padlock's 13 pt the header's icon at 18 pt.
    package static func glyphWidth(_ glyph: SlackGlyph, box: CGFloat) -> CGFloat {
        glyph.size.width * box / (glyph == .padlock ? 18 : 20)
    }
}
