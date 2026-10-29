internal import FabricCore
package import FabricProtocol
package import FabricSync

/// The emote picker's suggestions for what the user typed after `:` (`image_packs.md`, emote picker suggestions).
///
/// Shortcodes are not unique across packs, so the picker never resolves one silently: every match is a separate
/// suggestion, and when several packs hold the same shortcode each suggestion also carries the slug of its pack's
/// display name, so the user can tell `cat_wave/my_pack` from `cat_wave/other`. A shortcode that breaks the
/// grammar is still offered (the specification asks clients to render such images so people can fix them) and is
/// marked.
///
/// ```swift
/// let found = ImagePackSuggestions.matching("cat", in: packs, as: .emoticon)
/// ```
nonisolated package enum ImagePackSuggestions {
    /// The most suggestions one query returns, so a pack of thousands never builds a thousand-row popup.
    package static let limit = 50

    /// The images whose shortcode starts with `prefix` (compared ignoring case), in pack priority and then pack
    /// order, at most `limit` of them. Only packs that offer `usage` take part.
    package static func matching(_ prefix: String, in packs: [ImagePack], as usage: ImagePackUsage) -> [ImageSuggestion] {
        let folded = prefix.lowercased()
        var counts: [String: Int] = [:]
        for pack in packs where pack.offers(usage) {
            for image in pack.images {
                counts[image.shortcode, default: 0] += 1
            }
        }
        var found: [ImageSuggestion] = []
        for pack in packs where pack.offers(usage) {
            for image in pack.images where image.shortcode.lowercased().hasPrefix(folded) {
                let ambiguous = (counts[image.shortcode] ?? 0) > 1
                found.append(
                    ImageSuggestion(
                        pack: pack.id, shortcode: image.shortcode, image: image, packLabel: ambiguous ? Self.slug(of: pack) : nil,
                        wellFormed: Self.isWellFormed(image.shortcode)))
                if found.count == limit {
                    return found
                }
            }
        }
        return found
    }

    /// Whether `shortcode` matches the grammar: one to a hundred bytes of ASCII letters, digits, `-` and `_`.
    package static func isWellFormed(_ shortcode: String) -> Bool {
        let bytes = Array(shortcode.utf8)
        return !bytes.isEmpty && bytes.count <= 100
            && bytes.allSatisfy { byte in
                (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
                    || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "_")
            }
    }

    /// The pack's resolved name as a slug: lower-case letters and digits, with `_` between words. The name is the pack's
    /// own `display_name`, else the defining room's (`m.room.name`, its alias, or the names of the members DC names it
    /// after), so two packs of differently named rooms stay apart; a room known only by its ID, and a name without a
    /// usable letter, fall back to the pack's state key, then to `pack`.
    static func slug(of pack: ImagePack) -> String {
        slug(of: label(of: pack.name)) ?? slug(of: pack.id.stateKey) ?? "pack"
    }

    /// The text a pack's name is slugged from, `nil` for a room known only by its ID.
    private static func label(of name: ImagePackName) -> String? {
        switch name {
        case .declared(let text), .room(.named(let text)), .room(.invitedBy(let text)): text.revealForDisplay()
        case .room(.alias(let alias)): alias.rawValue
        case .room(.heroes(let names, _)), .room(.empty(let names)): names.map { $0.revealForDisplay() }.joined(separator: " ")
        case .room(.roomId): nil
        }
    }

    /// `name` as a slug, `nil` when it holds no ASCII letter or digit.
    private static func slug(of name: String?) -> String? {
        guard let name else {
            return nil
        }
        var slug = ""
        var pendingSeparator = false
        for character in name.lowercased() {
            if character.isASCII, character.isLetter || character.isNumber {
                if pendingSeparator, !slug.isEmpty {
                    slug.append("_")
                }
                pendingSeparator = false
                slug.append(character)
            } else {
                pendingSeparator = true
            }
        }
        return slug.isEmpty ? nil : slug
    }
}

/// One image the emote picker offers.
nonisolated package struct ImageSuggestion: Sendable, Equatable {
    /// The pack the image is in.
    package let pack: ImagePackID
    /// The image's shortcode.
    package let shortcode: String
    /// The image.
    package let image: ImagePackImage
    /// The slug of the pack's name, present when another pack has the same shortcode and the suggestion needs
    /// something to tell them apart.
    package let packLabel: String?
    /// Whether the shortcode follows the grammar.
    package let wellFormed: Bool

    /// The text the picker shows between colons: `shortcode`, or `shortcode/pack` when it needs disambiguating.
    package var displayText: String {
        packLabel.map { "\(shortcode)/\($0)" } ?? shortcode
    }
}
