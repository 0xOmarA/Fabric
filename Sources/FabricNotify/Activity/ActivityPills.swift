internal import FabricCore
internal import FabricRichText

/// Retains the target of each person or room link through the plain notification preview's projection and truncation.
enum ActivityPills {
    private static let firstMarker: UInt32 = 0xE100
    private static let close: Unicode.Scalar = "\u{E001}"

    struct Names: MentionNameLookup {
        struct Entry: Sendable {
            let target: MentionTarget
            let words: String
            let isOwn: Bool
        }

        private let entries: [Entry]
        private let indices: [MentionTarget: Int]

        /// No opening marker can name a person or room in this projection.
        var isEmpty: Bool { entries.isEmpty }

        /// Use the actual tagged name so a second person with the same
        /// display name cannot be mistaken for the inbox's owner.
        var ownMention: String? {
            guard let own = entries.first(where: \.isOwn), case .known(let text) = name(for: own.target) else { return nil }
            return text.revealForDisplay()
        }

        init(people: [UserId], names: [String: UserText], rooms: [MentionTarget: UserText], own: UserId?) {
            entries = people.map { user in
                let words = names[user.rawValue].map { "@" + $0.revealForDisplay() } ?? user.rawValue
                return Entry(target: .user(user), words: words, isOwn: user == own)
            } + rooms.map { Entry(target: $0.key, words: $0.value.revealForDisplay(), isOwn: false) }
            indices = Dictionary(entries.enumerated().map { ($0.element.target, $0.offset) }, uniquingKeysWith: { first, _ in first })
        }

        func name(for target: MentionTarget) -> MentionName {
            guard let index = indices[target], let marker = Unicode.Scalar(ActivityPills.firstMarker + UInt32(index)) else { return .unknown }
            return .known(UserText(String(marker) + entries[index].words + String(ActivityPills.close)))
        }

        func entry(for marker: Unicode.Scalar) -> Entry? {
            let index = Int(marker.value) - Int(ActivityPills.firstMarker)
            return entries.indices.contains(index) ? entries[index] : nil
        }
    }

    static func split(_ preview: MessagePreview, names: Names) -> (message: MessagePreview, pills: [ActivityPreviewPill]) {
        switch preview {
        case .text(let text):
            let (plain, pills) = split(text.revealForDisplay(), names: names)
            return (.text(UserText(plain)), pills)
        case .emote(let text):
            let (plain, pills) = split(text.revealForDisplay(), names: names)
            return (.emote(UserText(plain)), pills)
        case .media, .file, .poll, .hidden:
            return (preview, [])
        }
    }

    /// Only an address named by this projection with matching words can form an interactive pill.
    static func split(_ text: String, names: Names) -> (String, [ActivityPreviewPill]) {
        if names.isEmpty, !text.unicodeScalars.contains(close) { return (text, []) }
        var plain = String.UnicodeScalarView()
        var pills: [ActivityPreviewPill] = []
        var length = 0
        var start: (utf16: Int, scalars: Int, entry: Names.Entry)?
        for scalar in text.unicodeScalars {
            if let entry = names.entry(for: scalar) {
                start = (length, plain.count, entry)
            } else if scalar == close {
                if let from = start, from.utf16 < length, from.entry.words == String(plain.dropFirst(from.scalars)) {
                    pills.append(ActivityPreviewPill(range: from.utf16..<length, isOwnMention: from.entry.isOwn, target: from.entry.target))
                }
                start = nil
            } else {
                plain.append(scalar)
                length += scalar.utf16.count
            }
        }
        if let from = start, from.utf16 < length, from.entry.words.hasPrefix(String(plain.dropFirst(from.scalars))) {
            pills.append(ActivityPreviewPill(range: from.utf16..<length, isOwnMention: from.entry.isOwn, target: from.entry.target))
        }
        return (String(plain), pills)
    }
}
