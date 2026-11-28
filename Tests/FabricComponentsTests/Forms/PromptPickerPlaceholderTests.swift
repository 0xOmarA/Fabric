import AppKit
import FabricComponents
import Testing

/// A prompt picker can start with nothing chosen (Forward…, B-76).
@MainActor
struct PromptPickerPlaceholderTests {
    /// The placeholder shows first, counts as no choice and cannot be picked again; a real pick is reported by its index.
    /// It shows as an enabled item, so the pop-up's title reads in its normal ink and the control the person must use first
    /// does not look disabled (N28M-7); once a conversation is picked it leaves the menu.
    /// Mistake: a disabled placeholder item, which draws the pop-up's title grey as if the control were off.
    @Test func thePlaceholderIsNoChoice() {
        // Arrange
        let choices = [AppKitPromptChoice(title: "Plans"), AppKitPromptChoice(title: "Notes")]
        let picker = AppKitPromptPicker(choices, placeholder: "Choose a conversation", label: "Forward this message to…", font: .systemFont(ofSize: 13))
        var reported: [Int] = []
        picker.onSelection = { reported.append($0) }
        let before = picker.selectedIndex
        let placeholderEnabled = picker.popUp.item(at: 0)?.isEnabled

        // Act
        picker.popUp.selectItem(at: 2)
        _ = picker.popUp.sendAction(picker.popUp.action, to: picker.popUp.target)

        // Assert
        #expect(before == -1)
        #expect(picker.popUp.titleOfSelectedItem == "Notes")
        #expect(placeholderEnabled == true)
        #expect(picker.popUp.item(at: 0)?.isHidden == true)
        #expect(picker.selectedIndex == 1)
        #expect(reported == [1])
    }
}
