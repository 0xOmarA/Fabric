import FabricUI
import Testing

/// Help › Keyboard Shortcuts names Fabric and its own sections, never the app its reference list came from (A142).
@MainActor
struct ShortcutPanelWordsTests {
    /// No section heading and no action of the panel names Slack; the first section is "Basics".
    @Test func thePanelNamesNoOtherApp() {
        // Arrange
        let bindings = ShortcutBindings()

        // Act
        let rows = ShortcutCatalog.panelRows(bindings: bindings)

        // Assert
        let named = rows.filter { $0.section.contains("Slack") || $0.title.contains("Slack") }
        #expect(named.isEmpty, "\(named.map { "\($0.section): \($0.title)" })")
        #expect(rows.first?.section == "Basics")
        #expect(rows.count > 100)
    }
}
