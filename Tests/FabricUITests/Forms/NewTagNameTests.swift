import Testing

@testable import FabricUI

/// What the New Tag sheet's name allows (DESIGN 3.4.6, C-270): Add only for a trimmed name whose `u.` key fits 255
/// bytes in UTF-8, counted in bytes, not characters.
struct NewTagNameTests {
    /// Empty and spaces allow nothing; a name is trimmed; 253 ASCII characters fit, 254 do not; 126 two-byte
    /// characters fit, 127 do not.
    @Test func addFollowsTheTrimmedNameAndTheByteLimit() {
        // Arrange
        let fits = String(repeating: "a", count: 253)
        let over = String(repeating: "a", count: 254)
        let wideFits = String(repeating: "é", count: 126)
        let wideOver = String(repeating: "é", count: 127)

        // Act
        let states = ["", "   ", "  Reading \n", fits, over, wideFits, wideOver].map(NewTagName.init)

        // Assert
        #expect(states == [.empty, .empty, .ready("Reading"), .ready(fits), .tooLong, .ready(wideFits), .tooLong])
        #expect(states.map(\.name) == [nil, nil, "Reading", fits, nil, wideFits, nil])
    }
}
