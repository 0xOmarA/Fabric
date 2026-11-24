import FabricCore
import Testing

/// How Fabric names a person (lead, owner's report of 2026-11-23) over a table: the room's disambiguated form loses its
/// user ID, anything else in brackets at the end of a name stays, and a name that is nothing but the bracketed ID keeps it.
struct PersonNameTests {
    /// Each stored name with the name every surface but a conversation's sender lines shows.
    static let names: [(stored: String, shown: String)] = [
        ("Alice (@alice:example.org)", "Alice"),
        ("Firstname (@firstname:example.org)", "Firstname"),
        ("Ava Chen (@ava.chen:chat.example.org:8448)", "Ava Chen"),
        ("Bob (Design) (@bob:example.org)", "Bob (Design)"),
        ("\u{0410}lice (@mallory:evil.example)", "\u{0410}lice"),
        ("Alice", "Alice"),
        ("Bob (Design)", "Bob (Design)"),
        ("Carol (@not an id)", "Carol (@not an id)"),
        ("Dan (@dan:example.org) and more", "Dan (@dan:example.org) and more"),
        (" (@eve:example.org)", " (@eve:example.org)"),
        ("@frank:example.org", "@frank:example.org"),
        ("x > y (z)", "x > y (z)"),
    ]

    /// Every stored name of the table is shown as the table says.
    @Test(arguments: names.indices)
    func aStoredNameIsShownAlone(_ index: Int) {
        // Arrange
        let row = Self.names[index]

        // Act
        let shown = PersonName.alone(row.stored)

        // Assert
        #expect(shown == row.shown, "\(row.stored)")
    }
}
