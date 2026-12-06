internal import FabricCore
internal import FabricRichText

/// The pills of an Activity row's preview, as Slack's Activity draws them: a person as "@Name", a room as "#room". The
/// names read the pill's words between two marks, so the preview's projection shows where each pill landed; `split`
/// takes the marks out again and keeps the places, so nothing past the inbox ever sees a mark. Only words the names
/// gave count as a pill, so marks a sender typed draw nothing.
///
/// ```swift
/// let names = ActivityPills.Names(people: people, rooms: rooms)
/// let marked = builder.preview(type: type, content: content, names: names)
/// let (message, pills) = ActivityPills.split(marked, words: names.words(mentioned: mentioned))   // "@Ana look", [0..<4]
/// ```
enum ActivityPills {
    /// Opens a pill's words.
    static let open: Unicode.Scalar = "\u{E000}"
    /// Closes a pill's words.
    static let close: Unicode.Scalar = "\u{E001}"

    /// The people's and rooms' names with each pill's words marked.
    struct Names: MentionNameLookup {
        /// Each person's shown name, by user ID text; a person missing reads as their user ID.
        let people: [String: UserText]
        /// The rooms' pills' words ("#design"), by room ID text.
        let rooms: [String: UserText]

        /// Every pill's words these names give for the people `mentioned` and the rooms.
        func words(mentioned: [UserId]) -> Set<String> {
            Set(mentioned.map(personWords) + rooms.values.map { $0.revealForDisplay() })
        }

        /// A person's pill words: "@Name", or their ID when unnamed.
        private func personWords(_ user: UserId) -> String {
            people[user.rawValue].map { "@" + $0.revealForDisplay() } ?? user.rawValue
        }

        /// A person's pill as "@Name" (their ID when unnamed), a named room's as its words, each marked.
        func name(for target: MentionTarget) -> MentionName {
            switch target {
            case .user(let user):
                return .known(UserText(ActivityPills.marked(personWords(user))))
            case .room(.id(let room), _):
                return rooms[room.rawValue].map { .known(UserText(ActivityPills.marked($0.revealForDisplay()))) } ?? .unknown
            case .room, .event, .roomNotification:
                return .unknown
            }
        }
    }

    /// `words` between the marks.
    static func marked(_ words: String) -> String {
        String(Character(open)) + words + String(Character(close))
    }

    /// `preview` without the marks, and the UTF-16 ranges of the pills among `words` they closed; a pill cut short by
    /// the preview's length ends where the text does.
    static func split(_ preview: MessagePreview, words: Set<String>) -> (message: MessagePreview, pills: [Range<Int>]) {
        switch preview {
        case .text(let text):
            let (plain, pills) = split(text.revealForDisplay(), words: words)
            return (.text(UserText(plain)), pills)
        case .emote(let text):
            let (plain, pills) = split(text.revealForDisplay(), words: words)
            return (.emote(UserText(plain)), pills)
        case .media, .file, .poll, .hidden:
            return (preview, [])
        }
    }

    /// `text` without the marks, and the UTF-16 ranges of the words between them that are among `words`, or a start of
    /// one where the text ends.
    static func split(_ text: String, words: Set<String>) -> (String, [Range<Int>]) {
        var plain = String.UnicodeScalarView()
        var pills: [Range<Int>] = []
        var length = 0
        var start: (utf16: Int, scalars: Int)?
        for scalar in text.unicodeScalars {
            switch scalar {
            case open:
                start = (length, plain.count)
            case close:
                if let from = start, words.contains(String(String.UnicodeScalarView(plain.dropFirst(from.scalars)))) {
                    pills.append(from.utf16..<length)
                }
                start = nil
            default:
                plain.append(scalar)
                length += scalar.utf16.count
            }
        }
        if let from = start, from.utf16 < length {
            let tail = String(String.UnicodeScalarView(plain.dropFirst(from.scalars)))
            if words.contains(where: { $0.hasPrefix(tail) }) { pills.append(from.utf16..<length) }
        }
        return (String(plain), pills)
    }
}
