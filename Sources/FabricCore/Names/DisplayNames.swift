internal import Foundation

/// The one rule for names other people choose (hostile-input A8): how Fabric draws them, and when two of them look
/// alike. Every surface that draws a display name, a room name or a file name draws `visible(_:)` of it, and every place
/// that asks whether two people's names collide compares `key(_:)`.
///
/// - `visible` removes what draws nothing or reorders what follows it: default-ignorable code points (zero-width spaces
///   and joiners, word joiners, the byte order mark, soft hyphens, Hangul fillers, variation selectors, tags), every
///   bidirectional control (marks, embeddings, overrides, isolates), and other format and control characters, line and
///   paragraph separators among them. A joiner or variation selector that is part of an emoji sequence stays, so "👩‍💻"
///   still draws as one picture.
/// - `key` is UTS #39's confusable skeleton, from the system's ICU (`ConfusableSkeletonIsland`), of the visible name in
///   NFKC with its surrounding white space trimmed and every run of white space one space: "Alice", "Аlice" (Cyrillic
///   А), "Alice\u{200B}", "A\u{301}lice" written apart and "Ａｌｉｃｅ" give the same key. On a Mac whose ICU offers no
///   skeleton (its function is in no SDK header, so a later macOS may drop it; said once in the log) the key is the
///   visible name in NFKC with case folded: the invisible and directional tricks, other widths and case still collide,
///   letters of other scripts no longer do.
///
/// The Matrix specification shows a member's user ID beside their name when another member of the room has the same
/// display name ("Calculating the display name for a user"); comparing keys is stricter than that, which the
/// specification allows, and leaves every pair it disambiguates disambiguated.
///
/// ```swift
/// DisplayNames.visible("Alice\u{202E}xyz")              // "Alicexyz"
/// DisplayNames.key("Аlice") == DisplayNames.key("Alice") // true
/// ```
package enum DisplayNames {
    /// `text` as Fabric draws it: with nothing invisible or directional in it.
    package static func visible(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        var kept = String.UnicodeScalarView()
        for (index, scalar) in scalars.enumerated() where !isHidden(scalar) || joinsEmoji(at: index, in: scalars) {
            kept.append(scalar)
        }
        return String(kept)
    }

    /// The key two names compare by: equal keys look alike. `confusables` says where the skeleton comes from: this
    /// Mac's ICU, or (for a test of the fallback) an ICU function of another name, which the library lacks.
    package static func key(_ name: String, confusables: ConfusableSource = .system) -> String {
        let normalised = visible(name).precomposedStringWithCompatibilityMapping
        let words = normalised.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !words.isEmpty else {
            return ""
        }
        let skeleton: String? =
            switch confusables {
            case .system: ConfusableSkeletonIsland.systemHasSkeleton ? ConfusableSkeletonIsland.skeleton(of: words) : nil
            case .symbol(let name): ConfusableSkeletonIsland.skeleton(of: words, symbol: name)
            }
        return skeleton ?? words.folding(options: [.caseInsensitive], locale: nil)
    }

    /// Whether `a` and `b` look alike.
    package static func lookAlike(_ a: String, _ b: String) -> Bool {
        key(a) == key(b)
    }

    /// A person can appear in both the DM and people sections. Only different
    /// accounts with the same visible name require an extra identifier.
    package static func ambiguousPeople(_ entries: [(UserId, String)]) -> Set<UserId> {
        var first: [String: UserId] = [:]
        var ambiguous: Set<UserId> = []
        for (user, name) in entries {
            let nameKey = key(name)
            if let other = first[nameKey] {
                if other != user {
                    ambiguous.insert(other)
                    ambiguous.insert(user)
                }
            } else {
                first[nameKey] = user
            }
        }
        return ambiguous
    }

    /// Whether `scalar` draws nothing or steers the direction of what follows.
    private static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        let properties = scalar.properties
        if properties.isDefaultIgnorableCodePoint || properties.isBidiControl {
            return true
        }
        switch properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate: return true
        default: return false
        }
    }

    /// Whether the hidden scalar at `index` belongs to an emoji sequence: a zero-width joiner between two emoji, or a
    /// variation selector or tag after one.
    private static func joinsEmoji(at index: Int, in scalars: [Unicode.Scalar]) -> Bool {
        let scalar = scalars[index]
        let before = index > 0 ? scalars[index - 1] : nil
        let after = index + 1 < scalars.count ? scalars[index + 1] : nil
        switch scalar.value {
        case 0x200D:
            return before.map { isEmoji($0) || $0.value == 0xFE0F } == true && after.map(isEmoji) == true
        case 0xFE0E, 0xFE0F, 0xE0020...0xE007F:
            return before.map { isEmoji($0) || (0xE0020...0xE007F).contains($0.value) } == true
        default:
            return false
        }
    }

    /// Whether `scalar` is a pictographic emoji or an emoji modifier.
    private static func isEmoji(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isEmojiPresentation || scalar.properties.isEmojiModifier || (scalar.properties.isEmoji && scalar.value > 0xFF)
    }
}

/// Where `DisplayNames.key` takes the confusable skeleton from.
package enum ConfusableSource: Sendable, Hashable {
    /// This Mac's ICU (`uspoof_getSkeletonUTF8`), when it has it.
    case system
    /// The ICU function of this name: a test names one the library lacks to take the fallback.
    case symbol(String)
}
