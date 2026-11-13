import Testing

import FabricRuntime

/// The one English list of agent access's text (catalog summaries, room titles an agent reads): Foundation's list
/// style with "and" in US English, the serial comma included, as the app's own room titles read for a US-English user.
struct AgentEnglishTests {
    /// None, one, two, three and four items.
    @Test func listsJoinWithAndAndTheSerialComma() {
        // Arrange
        let lists = [[], ["Ann"], ["Ann", "Ben"], ["Ann", "Ben", "Cat"], ["read", "send", "react", "manage rooms"]]

        // Act
        let joined = lists.map(AgentEnglish.and)

        // Assert
        #expect(joined == ["", "Ann", "Ann and Ben", "Ann, Ben, and Cat", "read, send, react, and manage rooms"])
    }
}
