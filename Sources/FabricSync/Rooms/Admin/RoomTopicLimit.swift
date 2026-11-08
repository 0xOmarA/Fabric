/// The one limit on a topic the user enters (ES 1.8.1 form rules; `m.room.topic.yaml`: "clients SHOULD limit the length
/// of topics during both entry and display"): 1,000 characters, counted as grapheme clusters, so an emoji with skin-tone
/// modifiers or a flag counts once. Every entry path checks it (Room Settings, New Room, `/topic`); a longer text is
/// refused whole and never cut. Topics received from others are shown whatever their length, capped by line limits.
///
/// ```swift
/// guard case .withinLimit = RoomTopicLimit.check(text) else { return .refused(.topicTooLong(RoomTopicLimit.maximum)) }
/// ```
package enum RoomTopicLimit {
    /// The most characters a topic may have.
    package static let maximum = 1_000

    /// Whether `text` fits the limit.
    package static func check(_ text: String) -> TopicLength {
        let count = text.count
        return count <= maximum ? .withinLimit : .tooLong(characters: count)
    }
}

/// How an entered topic measures against `RoomTopicLimit`.
package enum TopicLength: Sendable, Equatable {
    /// At most `RoomTopicLimit.maximum` characters.
    case withinLimit
    /// Longer than the limit: the text has this many characters.
    case tooLong(characters: Int)
}
