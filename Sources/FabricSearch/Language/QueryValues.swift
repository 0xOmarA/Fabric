/// Reads modifier values (spec 2.2, 2.3). A value is what follows the colon, unquoted; `quoted` says whether it
/// was written in quotes, which makes a person or conversation value a name whatever it looks like
/// (`from:"me"` is a person named "me").
enum QueryValues {
    /// What a modifier and its value read as.
    enum Reading: Equatable {
        /// A filter.
        case filter(SearchFilter)
        /// A modifier Fabric does not have (`is:saved`, `has:star`): the clause is a word (Q13).
        case unsupported(UnsupportedModifier)
    }

    /// The reading of `modifier` with `value` (never empty).
    static func filter(_ modifier: SearchModifier, value: String, quoted: Bool, dates: QueryDateContext) -> Reading {
        switch modifier {
        case .from:
            return .filter(.from(person(value, quoted: quoted)))
        case .with:
            return .filter(.with(person(value, quoted: quoted)))
        case .mentions:
            return .filter(.mentions(person(value, quoted: quoted)))
        case .in:
            return .filter(.inConversation(conversation(value, quoted: quoted)))
        case .before:
            return .filter(.date(.before, QueryDates.read(value, context: dates)))
        case .after:
            return .filter(.date(.after, QueryDates.read(value, context: dates)))
        case .on:
            return .filter(.date(.on, QueryDates.read(value, context: dates)))
        case .during:
            return .filter(.date(.during, QueryDates.read(value, context: dates)))
        case .has:
            if QueryFolding.asciiLowercased(value) == "star" {
                return .unsupported(.hasStar)
            }
            return .filter(.has(has(value)))
        case .hasmy:
            return .filter(.hasMine(emoji(value).map(ReactionValue.emoji) ?? .unreadable(value)))
        case .is:
            switch QueryFolding.asciiLowercased(value) {
            case "saved": return .unsupported(.isSaved)
            case "thread": return .filter(.state(.thread))
            case "dm": return .filter(.state(.dm))
            default: return .filter(.state(.unreadable(value)))
            }
        case .type:
            return .filter(.fileType(fileTypes(value)))
        }
    }

    /// A person (Q10): `me`, `@local:server`, `@local`, or a name.
    static func person(_ value: String, quoted: Bool) -> PersonValue {
        guard !quoted else {
            return .name(value)
        }
        if QueryFolding.asciiLowercased(value) == "me" {
            return .me
        }
        guard value.unicodeScalars.first == "@" else {
            return .name(value)
        }
        let rest = value.unicodeScalars.dropFirst()
        guard let colon = rest.firstIndex(of: ":") else {
            return rest.isEmpty ? .name(value) : .localpart(String(String.UnicodeScalarView(rest)))
        }
        let local = rest[rest.startIndex..<colon]
        let server = rest[rest.index(after: colon)...]
        return local.isEmpty || server.isEmpty ? .name(value) : .userID(value)
    }

    /// A conversation (Q11): `#alias`, `!roomid`, `@person`, or a name.
    static func conversation(_ value: String, quoted: Bool) -> ConversationValue {
        guard !quoted, let first = value.unicodeScalars.first, value.unicodeScalars.count > 1 else {
            return .name(value)
        }
        switch first {
        case "#":
            return .alias(value)
        case "!":
            return .roomID(value)
        case "@":
            let person = person(value, quoted: false)
            if case .name = person {
                return .name(value)
            }
            return .direct(person)
        default:
            return .name(value)
        }
    }

    /// `has:`'s value.
    static func has(_ value: String) -> HasValue {
        if let named = HasValue.named[QueryFolding.asciiLowercased(value)] {
            return named
        }
        return emoji(value).map(HasValue.emoji) ?? .unreadable(value)
    }

    /// An emoji: `:shortcode:` (a name of at least one character between colons) or one emoji character.
    static func emoji(_ value: String) -> EmojiValue? {
        let scalars = value.unicodeScalars
        if scalars.count >= 3, scalars.first == ":", scalars.last == ":" {
            let inner = String(String.UnicodeScalarView(scalars.dropFirst().dropLast()))
            return inner.unicodeScalars.contains(where: SearchQueryParsing.isSpace) ? nil : .shortcode(inner)
        }
        guard value.count == 1, let first = scalars.first, !first.isASCII, first.properties.isEmoji else {
            return nil
        }
        return .character(value)
    }

    /// `type:`'s list: kinds and extensions separated by commas; empty entries are skipped.
    static func fileTypes(_ value: String) -> [FileTypeValue] {
        let entries = value.split(separator: ",").map(String.init)
        guard !entries.isEmpty else {
            return [.unreadable(value)]
        }
        return entries.map { entry in
            let lowered = QueryFolding.asciiLowercased(entry)
            if let kind = FileKind(rawValue: lowered) {
                return .kind(kind)
            }
            let bare = lowered.hasPrefix(".") ? String(lowered.dropFirst()) : lowered
            let isExtension = (1...10).contains(bare.unicodeScalars.count)
                && bare.unicodeScalars.allSatisfy { $0.isASCII && $0.properties.isAlphabetic || ("0"..."9").contains($0) }
            return isExtension ? .fileExtension(bare) : .unreadable(entry)
        }
    }
}

/// The foldings the language uses.
enum QueryFolding {
    /// `text` with ASCII capitals made small and nothing else changed: modifier names and the closed value lists
    /// are ASCII, and folding them must not depend on a locale (Law 24).
    static func asciiLowercased(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if ("A"..."Z").contains(scalar), let lower = Unicode.Scalar(scalar.value + 0x20) {
                scalars.append(lower)
            } else {
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    /// The search normalisation of words (DC 14.3: NFKC, case and accents folded without a locale, white space
    /// collapsed): the same folding the index applies, so duplicates and names compare as the engine matches.
    static func fold(_ text: String) -> String {
        SearchNormalizer.normalize(text)
    }
}
