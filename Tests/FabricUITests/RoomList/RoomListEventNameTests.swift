import FabricCore
import FabricPresentation
import FabricUI
import Testing

/// The sidebar row of a conversation whose latest event comes from a person with a long name keeps the event's words:
/// the name is cut to `RoomListText.eventNameLimit` characters, so "started a video call" is never pushed out of the
/// row's two preview lines (look A87, 2026-11-28); a short name is whole.
@Suite
struct RoomListEventNameTests {
    /// A 56-character name is cut to 24 characters with "…" before the call's words; a short one is whole (each name
    /// isolated from the words around it, as every name in a sentence is).
    @Test func aLongNameIsCutAndTheEventsWordsStay() {
        // Arrange
        let long = PreviewPerson.named(UserText("Bartholomew Montgomery-Fitzgerald of the Northern Office"))
        let short = PreviewPerson.named(UserText("Ava Chen"))

        // Act
        let call = RoomListText.line(.callStarted(long, video: true))
        let joined = RoomListText.line(.joined(short))

        // Assert
        #expect(call == "\u{2068}Bartholomew Montgomery-…\u{2069} started a video call")
        #expect(joined == "\u{2068}Ava Chen\u{2069} joined")
    }
}
