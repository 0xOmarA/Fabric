internal import Foundation

/// English lists in the text agent access writes: Foundation's list style with "and", in US English.
///
/// The app joins names the same way (`RoomTitle`, the room list and the timeline use `ListFormatStyle` with "and"),
/// and for a US-English user that style writes the serial comma: "Ann and Ben", "Ann, Ben, and Cat". The agent's
/// text is always English, so it takes that style in US English whatever the user's locale.
///
/// ```swift
/// AgentEnglish.and(["Ann", "Ben", "Cat"])   // "Ann, Ben, and Cat"
/// ```
package enum AgentEnglish {
    /// US English, the language of the agent's text.
    private static let english = Locale(identifier: "en_US")

    /// `items` as one English list joined with "and": empty for none, the item for one.
    package static func and(_ items: [String]) -> String {
        items.formatted(.list(type: .and).locale(english))
    }
}
