import AppKit
@testable import FabricComponents
import Testing

/// Covers the room Settings card's value, action tint and read-only rows.
@MainActor
struct RoomSettingsCardGalleryTests {
    /// Carries a native link's tracking state to the row that owns its fill.
    private final class TrackedButton: NSButton, RoomSettingsRowAction {
        var onLook: (ButtonFaceState) -> Void = { _ in }
        func showRowHover(_ on: Bool) {}
    }

    /// The card shows the current link state on its own row and keeps a read-only note inside the same card.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func settingsRowsKeepTheirContentAtEachAppearance(appearance: ComponentGalleryAppearance, readOnly: Bool) throws {
        // Arrange
        let card = AppKitFormSurface(radius: 9) { _ in (.windowBackgroundColor, .separatorColor, nil) }
        let owner = NSTextField(labelWithString: "Room name")
        owner.font = .boldSystemFont(ofSize: 15)
        let value = NSTextField(labelWithString: "Project notes")
        let link = readOnly ? nil : TrackedButton()
        let presentation = LinkButtonPresentation(
            font: .boldSystemFont(ofSize: 13), showsUnderlineAtRest: false,
            role: .roomSettings, ink: { .linkColor }
        )
        if let link { presentation.install(on: link, title: "Edit") }
        let entry = RoomSettingsRowContent.value(title: owner, value: value, help: nil, action: link, summary: "Room name, Project notes")
        let line = NSTextField(labelWithString: "Shared project archive")
        line.translatesAutoresizingMaskIntoConstraints = false
        let note = readOnly ? NSTextField(labelWithString: "Only administrators can make changes.") : nil
        note?.translatesAutoresizingMaskIntoConstraints = false
        RoomSettingsCardLayout.install(in: card, rows: [.setting(entry), .setting(.note(line))], note: note) {
            _, face in face == .rest ? nil : .selectedControlColor
        }
        let stack = try #require(card.subviews.first { $0 is NSStackView } as? NSStackView)
        let editable = try #require(stack.arrangedSubviews.first as? RoomSettingsRowView)
        let summary = try #require(stack.arrangedSubviews.first { line.isDescendant(of: $0) })
        card.widthAnchor.constraint(equalToConstant: 472).isActive = true

        // Act
        if let link {
            presentation.setHovered(true, on: link)
            presentation.setNativePress(true, on: link)
            link.onLook(.pressed)
        }
        let size = CGSize(width: 472, height: card.fittingSize.height)
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in card })
        try FrameGalleryPicture.write(bitmap, named: "fabric-forms-2-settings-\(appearance)-\(readOnly)")

        // Assert
        #expect(editable.bounds.height >= 76 && summary.bounds.height >= 54)
        #expect(owner.bounds.width >= owner.intrinsicContentSize.width)
        #expect(card.accessibilityRole() == .group)
        #expect(editable.accessibilityLabel() == "Room name, Project notes")
        #expect(!owner.isAccessibilityElement() && !value.isAccessibilityElement())
        #expect(presentation.isPressed == !readOnly && !presentation.isUnderlined)
        #expect((editable.layer?.backgroundColor != nil) == !readOnly)
        #expect((note?.isDescendant(of: card) == true) == readOnly)
    }
}
