import FabricRuntime
import Testing

/// `SheetText` (agent access 4.5): text from outside Fabric loses its bidirectional controls, shows every other control
/// as a visible escape, and is capped in the middle so a path keeps its start and its file name.
struct SheetTextTests {
    /// A path with a right-to-left override cannot read backwards; the override is gone, nothing else changes.
    @Test func bidirectionalControlsAreRemoved() {
        // Arrange
        let path = "/Users/me/bin/\u{202E}edoc\u{2066}x\u{200F}\u{061C}"

        // Act
        let shown = SheetText.path(path)

        // Assert
        #expect(shown == "/Users/me/bin/edocx")
    }

    /// A declared name cannot add a second line: newlines, tabs, other controls and line separators are escapes.
    @Test func controlsAreShownAsEscapes() {
        // Arrange
        let declared = "my-agent\nSigned by Apple\t\u{0007}\u{2028}"

        // Act
        let shown = SheetText.name(declared)

        // Assert
        #expect(shown == "my-agent⟨U+000A⟩Signed by Apple⟨U+0009⟩⟨U+0007⟩⟨U+2028⟩")
    }

    /// Names stop at 64 characters and paths at 256, cut in the middle so the start and the end stay.
    @Test func longTextIsCutInTheMiddleAtItsCap() {
        // Arrange
        let name = String(repeating: "a", count: 40) + String(repeating: "z", count: 40)
        let path = "/Users/me/" + String(repeating: "d/", count: 200) + "Report.pdf"
        let fitting = String(repeating: "n", count: SheetText.nameLimit)

        // Act
        let shownName = SheetText.name(name)
        let shownPath = SheetText.path(path)

        // Assert
        #expect(shownName.count == SheetText.nameLimit)
        #expect(shownName.hasPrefix("aaaa") && shownName.hasSuffix("zzzz") && shownName.contains("…"))
        #expect(shownPath.count == SheetText.pathLimit)
        #expect(shownPath.hasPrefix("/Users/me/") && shownPath.hasSuffix("Report.pdf"))
        #expect(SheetText.name(fitting) == fitting)
    }
}
