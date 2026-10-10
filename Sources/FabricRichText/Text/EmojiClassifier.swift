internal import FabricCore

/// Decides whether a message is emoji only, which renders large with the system emoji font (ES 1.7.5,
/// RENDER-08).
///
/// A message is emoji only when it is a single paragraph of plain text whose grapheme clusters, ignoring
/// whitespace, are 1 to `maximumCount` emoji: a scalar with emoji presentation (with an optional skin-tone
/// modifier), an emoji followed by VS16, a keycap sequence, a flag, a tag sequence, or a ZWJ sequence of
/// these.
package enum EmojiClassifier {
    /// The most clusters an emoji-only message may have.
    package static let maximumCount = 10

    /// The classification of a document.
    package static func classify(_ document: RichDocument) -> EmojiClassification {
        guard document.blocks.count == 1, case .paragraph(let inlines) = document.blocks.first else {
            return .mixed
        }
        let texts = inlines.compactMap { inline -> String? in
            guard case .text(let text) = inline else {
                return nil
            }
            return text.revealForDisplay()
        }
        guard texts.count == inlines.count else {
            return .mixed
        }
        return classify(text: texts.joined())
    }

    /// The classification of a text.
    package static func classify(text: String) -> EmojiClassification {
        var count = 0
        for character in text where !character.isWhitespace {
            guard isEmoji(character) else {
                return .mixed
            }
            count += 1
            if count > maximumCount {
                return .mixed
            }
        }
        return count == 0 ? .mixed : .emojiOnly(count: count)
    }

    /// The grapheme clusters of `text` that are emoji, in order, repeats included: what a sent message used, for
    /// `m.recent_emoji` (`recent_emoji.md`).
    package static func emoji(in text: String) -> [String] {
        text.filter(isEmoji).map(String.init)
    }

    /// Whether one grapheme cluster is an emoji.
    static func isEmoji(_ character: Character) -> Bool {
        let scalars = Array(character.unicodeScalars)
        let parts = scalars.split(separator: zeroWidthJoiner, omittingEmptySubsequences: false)
        return !parts.isEmpty && parts.allSatisfy { isEmojiElement(Array($0)) }
    }

    /// Whether the scalars between joiners form one emoji.
    private static func isEmojiElement(_ scalars: [Unicode.Scalar]) -> Bool {
        guard let first = scalars.first else {
            return false
        }
        let rest = scalars.dropFirst()
        if isKeycapBase(first) {
            return rest.elementsEqual([variationSelector16, keycap]) || rest.elementsEqual([keycap])
        }
        if isRegionalIndicator(first) {
            return rest.count == 1 && rest.allSatisfy(isRegionalIndicator)
        }
        if first.value == 0x1F3F4, let last = rest.last, last.value == 0xE007F, rest.count > 1 {
            return rest.dropLast().allSatisfy { (0xE0020...0xE007E).contains($0.value) }
        }
        let properties = first.properties
        guard properties.isEmoji else {
            return false
        }
        let afterSelector = rest.first == variationSelector16 ? rest.dropFirst() : rest
        guard let modifier = afterSelector.first else {
            return properties.isEmojiPresentation || !rest.isEmpty
        }
        return afterSelector.count == 1 && properties.isEmojiModifierBase && modifier.properties.isEmojiModifier
    }

    /// `0-9 # *`, the bases of keycap sequences.
    private static func isKeycapBase(_ scalar: Unicode.Scalar) -> Bool {
        ("0"..."9").contains(scalar) || scalar == "#" || scalar == "*"
    }

    /// A regional indicator letter, half of a flag.
    private static func isRegionalIndicator(_ scalar: Unicode.Scalar) -> Bool {
        (0x1F1E6...0x1F1FF).contains(scalar.value)
    }

    /// U+200D.
    private static let zeroWidthJoiner: Unicode.Scalar = "\u{200D}"
    /// U+FE0F.
    private static let variationSelector16: Unicode.Scalar = "\u{FE0F}"
    /// U+20E3.
    private static let keycap: Unicode.Scalar = "\u{20E3}"
}

/// Whether a message renders as large emoji.
package enum EmojiClassification: Sendable, Hashable {
    /// Only emoji, `count` clusters (1 to `EmojiClassifier.maximumCount`).
    case emojiOnly(count: Int)
    /// Anything else.
    case mixed
}
