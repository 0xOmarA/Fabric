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
        _ = NSApplication.shared
        let alias = "#plans:one.example.org"
        let longID = "!" + String(repeating: "opaque", count: 18) + ":two.example.org"
        let choices = [AppKitPromptChoice(title: "Plans", identity: alias), AppKitPromptChoice(title: "Plans", identity: longID),
                       AppKitPromptChoice(title: "Announcements")]
        let caption = NSTextField(wrappingLabelWithString: "")
        caption.translatesAutoresizingMaskIntoConstraints = false
        let picker = AppKitPromptPicker(choices, label: "Forward", font: .systemFont(ofSize: 15), caption: caption)
        picker.appearance = NSAppearance(named: appearance.appearance)
        picker.widthAnchor.constraint(equalToConstant: 440).isActive = true
        caption.preferredMaxLayoutWidth = 440
        FormGalleryBackdrop.show(behind: picker, appearance: appearance)

        // Act
        let first = caption.stringValue
        picker.popUp.selectItem(withTitle: "Plans · " + longID)
        NSApplication.shared.sendAction(try #require(picker.popUp.action), to: picker.popUp.target, from: picker.popUp)
        let second = caption.stringValue
        let shown = !caption.isHidden
        let image = try #require(ComponentGallery.bitmap(size: picker.fittingSize, appearance: appearance) { _ in picker })
        try FrameGalleryPicture.write(image, named: "prompt-duplicate-\(appearance)")
        picker.popUp.selectItem(withTitle: "Announcements")
        NSApplication.shared.sendAction(try #require(picker.popUp.action), to: picker.popUp.target, from: picker.popUp)

        // Assert
        #expect(first == alias)
        #expect(second == longID && shown)
        #expect(picker.popUp.itemTitles == ["Plans · " + alias, "Plans · " + longID, "Announcements"])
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
        #expect(picker.popUp.itemTitles == ["Read", "Write"])
        #expect(picker.fittingSize == CGSize(width: 260, height: 26))
    }
}
