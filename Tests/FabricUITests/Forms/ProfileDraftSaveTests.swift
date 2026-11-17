import FabricUI
import Testing

/// What Save does with a field row's draft (A6): nothing while the text is the server's, ask first for an emptied name,
/// save anything else; an emptied status is saved, clearing it.
struct ProfileDraftSaveTests {
    /// Each draft's Save.
    @Test func saveWritesOnlyAnEditAndAsksBeforeRemovingTheName() {
        // Arrange
        var unchanged = PrefsFieldDraft(stored: "Noor Haddad")
        var edited = PrefsFieldDraft(stored: "Noor Haddad")
        edited.text = "Noor H"
        var emptied = PrefsFieldDraft(stored: "Noor Haddad")
        emptied.text = ""
        unchanged.text = "Noor Haddad"

        // Act
        let none = unchanged.saving(asksWhenEmpty: true)
        let save = edited.saving(asksWhenEmpty: true)
        let ask = emptied.saving(asksWhenEmpty: true)
        let clear = emptied.saving(asksWhenEmpty: false)

        // Assert
        #expect(!unchanged.isEdited && edited.isEdited && emptied.isEdited)
        #expect(none == .nothing)
        #expect(save == .save("Noor H"))
        #expect(ask == .ask)
        #expect(clear == .save(""))
    }
}
