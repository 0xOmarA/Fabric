internal import FabricSync

/// Fixed positions for the three one-click actions and their keyboard equivalents.
/// Choosing an existing reaction exchanges its position with the one being edited.
nonisolated package struct QuickReactions: Sendable, Equatable {
    package private(set) var keys: [String]

    package init(_ stored: [String] = []) {
        keys = Array(RecentReactions.list(of: Array(stored.prefix(3))).prefix(3))
    }

    package mutating func choose(_ value: String, at index: Int) {
        guard keys.indices.contains(index), let key = RecentReactions.drawable(value) else { return }
        if let other = keys.firstIndex(where: { ReactionKey.grouping($0) == ReactionKey.grouping(key) }) {
            keys.swapAt(index, other)
        } else {
            keys[index] = key
        }
    }
}

/// The account's recent emoji lead the picker. Using one must never move a
/// different reaction under the pointer or reassign a keyboard shortcut.
@MainActor
package final class RecentReactions {
    /// Slack's one-click reactions, which follow the account's own: ✅ 👀 🙌.
    nonisolated package static let defaults = ["✅", "👀", "🙌"]
    /// The most the list holds, the picker's Frequently Used (C50).
    nonisolated package static let limit = 16

    /// The account's `m.recent_emoji` values from the most recently used, as its document lists them; empty while no
    /// account is shown or its document is not read yet.
    package var recent: [String] = []
    /// The three choices stay available to keyboard commands when the buttons are hidden.
    package var quick = QuickReactions()
    package var oneClick = false

    /// An empty list: Slack's defaults alone.
    package init() {}

    /// The reactions offered now.
    package var list: [String] {
        Self.list(of: recent)
    }

    /// The reactions to put before Add Reaction in the message toolbar.
    package var barList: [String] {
        oneClick ? quick.keys : []
    }

    /// The reactions `recent` gives: each value drawn as one emoji, fully qualified, once (a value and its unqualified
    /// form take one place, the more recent one's), then the defaults not among them, at most `limit`.
    nonisolated package static func list(of recent: [String]) -> [String] {
        var seen: Set<String> = []
        var list: [String] = []
        for value in recent + defaults where list.count < limit {
            guard let key = drawable(value), seen.insert(ReactionKey.grouping(key)).inserted else {
                continue
            }
            list.append(key)
        }
        return list
    }

    /// `value` as the one emoji it draws, as a reaction key carries it, or nil when it is not exactly one emoji (C50):
    /// shortcode text, an `mxc://` URI, an empty or multi-emoji string, a skin-tone modifier or a regional indicator
    /// alone, a character that is text on its own ("1", "#") or a text-presentation sequence. A single code point
    /// listed with an emoji presentation sequence takes U+FE0F, as an outgoing annotation carries it
    /// (`ReactionKey.outgoing`: "👍" and "❤" alike), and so does the base of an unqualified sequence ("#⃣", "❤‍🔥").
    nonisolated package static func drawable(_ value: String) -> String? {
        let scalars = Array(value.unicodeScalars)
        guard value.count == 1, let base = scalars.first, base.properties.isEmoji, !scalars.contains(Self.textPresentation) else {
            return nil
        }
        if scalars.count == 1 {
            guard !base.properties.isEmojiModifier, !Self.isRegionalIndicator(base) else {
                return nil
            }
            let qualified = ReactionKey.outgoing(value)
            return base.properties.isEmojiPresentation || qualified != value ? qualified : nil
        }
        let next = scalars[1]
        if base.properties.isEmojiPresentation || next == Self.emojiPresentation || next.properties.isEmojiModifier {
            return value
        }
        guard next == Self.keycap || EmojiPresentationBases.codePoints.contains(base.value) else {
            return nil
        }
        var qualified = String.UnicodeScalarView()
        qualified.append(base)
        qualified.append(Self.emojiPresentation)
        qualified.append(contentsOf: scalars.dropFirst())
        return String(qualified)
    }

    /// U+FE0F, the emoji presentation selector.
    nonisolated private static let emojiPresentation: Unicode.Scalar = "\u{FE0F}"
    /// U+FE0E, the text presentation selector.
    nonisolated private static let textPresentation: Unicode.Scalar = "\u{FE0E}"
    /// U+20E3, the combining enclosing keycap.
    nonisolated private static let keycap: Unicode.Scalar = "\u{20E3}"

    /// Whether `scalar` is a regional indicator, half of a flag.
    nonisolated private static func isRegionalIndicator(_ scalar: Unicode.Scalar) -> Bool {
        (0x1F1E6...0x1F1FF).contains(scalar.value)
    }
}

/// A window's owner of the reactions its pickers offer first, which a composer's emoji picker finds through the window.
@MainActor
package protocol RecentReactionsOwner: AnyObject {
    var recentReactions: RecentReactions { get }
}
