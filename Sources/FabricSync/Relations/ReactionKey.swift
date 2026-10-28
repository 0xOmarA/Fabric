package import FabricJSON

/// The keys of the user's own reactions (DC 8.4): the key an outgoing annotation carries, and the grouping key that
/// tells whether the user already reacted with it.
///
/// Every sender of a reaction (Room › React, the reaction pills, W14.6's picker) qualifies its key here, so a key that is
/// one code point with an emoji presentation sequence carries U+FE0F as `m.reaction`'s schema asks ("If this is an
/// emoji, it should include the unicode emoji presentation selector (`\u{FE0F}`) for codepoints which allow it"), from
/// the table generated out of Unicode's emoji-variation-sequences list (`EmojiPresentationBases`). A key that already
/// carries a selector, a sequence of several code points, plain text and custom keys go out as given.
///
/// ```swift
/// ReactionKey.outgoing("👍") == "👍\u{FE0F}"                        // true
/// ReactionKey.grouping("❤") == ReactionKey.grouping("❤\u{FE0F}")    // true: one pill
/// ```
package enum ReactionKey {
    /// The emoji presentation selector, VS16.
    static let presentationSelector: Unicode.Scalar = "\u{FE0F}"

    /// `key` as an outgoing annotation carries it: with U+FE0F when it is exactly one code point that has an emoji
    /// presentation sequence, otherwise unchanged.
    package static func outgoing(_ key: String) -> String {
        var scalars = key.unicodeScalars.makeIterator()
        guard let only = scalars.next(), scalars.next() == nil, EmojiPresentationBases.codePoints.contains(only.value) else {
            return key
        }
        var qualified = String.UnicodeScalarView()
        qualified.append(only)
        qualified.append(presentationSelector)
        return String(qualified)
    }

    /// The grouping key of `key`: NFC with every variation selector removed, as the relations index groups reactions, so
    /// "❤" and "❤️" are one reaction.
    package static func grouping(_ key: String) -> String {
        AnnotationKey.normalize(key)
    }

    /// The key of a reaction's content (`m.relates_to.key` of an `m.annotation`), when it has one.
    package static func key(ofReaction content: JSONObject) -> String? {
        guard case .object(let relation)? = content["m.relates_to"], case .string("m.annotation")? = relation["rel_type"],
            case .string(let key)? = relation["key"]
        else {
            return nil
        }
        return key
    }
}
