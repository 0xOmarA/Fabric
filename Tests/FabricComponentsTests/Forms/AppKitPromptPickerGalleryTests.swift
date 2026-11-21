import AppKit
import FabricComponents
import Testing

/// The controls of a C68 choice prompt, including complete selection identity for look-alike destinations.
@MainActor
struct AppKitPromptPickerGalleryTests {
    /// A duplicate puts the whole identity in its native menu item and repeats it below its selected field.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func duplicateChoicesShowTheCompleteSelectedIdentity(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let alias = "#plans:one.example.org"
        let longID = "!" + String(repeating: "opaque", count: 18) + ":two.example.org"
        let choices = [AppKitPromptChoice(title: "Plans", identity: alias), AppKitPromptChoice(title: "Plans", identity: longID),
                       AppKitPromptChoice(title: "Announcements")]
        let caption = NSTextField(wrappingLabelWithString: "")
        caption.translatesAutoresizingMaskIntoConstraints = false
        let picker = AppKitPromptPicker(choices, label: "Forward", font: .systemFont(ofSize: 15), caption: caption)
        picker.appearance = try #require(NSAppearance(named: appearance.appearance))

        // Act
        let first = caption.stringValue
        picker.menu.selectItem(withTitle: "Plans · " + longID)
        NSApplication.shared.sendAction(try #require(picker.menu.action), to: picker.menu.target, from: picker.menu)
        let second = caption.stringValue
        let shown = !caption.isHidden
        picker.menu.selectItem(withTitle: "Announcements")
        NSApplication.shared.sendAction(try #require(picker.menu.action), to: picker.menu.target, from: picker.menu)

        // Assert
        #expect(first == alias)
        #expect(second == longID && shown)
        #expect(picker.menu.itemTitles == ["Plans · " + alias, "Plans · " + longID, "Announcements"])
        #expect(caption.isHidden && caption.stringValue.isEmpty)
    }

    /// Ordinary choices keep the C68 native field size and the requested initial item.
    @Test func ordinaryPromptKeepsItsNativeSelectSize() {
        // Arrange
        let choices = [AppKitPromptChoice(title: "Read"), AppKitPromptChoice(title: "Write")]

        // Act
        let picker = AppKitPromptPicker(choices, selected: 1, label: "Access", font: .systemFont(ofSize: 15))

        // Assert
        #expect(picker.selectedIndex == 1)
        #expect(picker.menu.itemTitles == ["Read", "Write"])
        #expect(picker.fittingSize == CGSize(width: 260, height: 26))
    }
}
