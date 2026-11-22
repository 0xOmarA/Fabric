import AppKit
import FabricComponents
import FabricTestScratch
import FabricTestScratchTesting
import Testing

/// Covers the room Settings card's value, action tint and read-only rows.
@MainActor
@Suite(.scratchDirectory)
struct RoomSettingsCardGalleryTests {
    /// The card shows the current link state on its own row and keeps a read-only note inside the same card.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func settingsRowsKeepTheirContentAtEachAppearance(appearance: ComponentGalleryAppearance, readOnly: Bool) throws {
        // Arrange
        let metrics = RoomSettingsRowMetrics(row: 54, line: 22, labelMinimum: 76, inset: 20, padding: 16)
        let card = AppKitFormSurface(radius: 9) { _ in (.windowBackgroundColor, .separatorColor, nil) }
        let owner = NSTextField(labelWithString: "Room name")
        owner.font = .boldSystemFont(ofSize: 15)
        let value = NSTextField(labelWithString: "Project notes")
        let link = readOnly ? nil : NSButton()
        let presentation = LinkButtonPresentation(
            font: .boldSystemFont(ofSize: 13), showsUnderlineAtRest: false,
            role: .roomSettings, ink: { .linkColor }
        )
        if let link { presentation.install(on: link, title: "Edit") }
        let editable = RoomSettingsRowView(
            .value(title: owner, value: value, help: nil, action: link, summary: "Room name, Project notes"), metrics: metrics
        ) { _, face in face == .rest ? nil : .selectedControlColor }
        let line = NSTextField(labelWithString: "Shared project archive")
        line.translatesAutoresizingMaskIntoConstraints = false
        let summary = RoomSettingsRowView(.note(line), metrics: metrics) { _, _ in nil }
        let note = readOnly ? NSTextField(labelWithString: "Only administrators can make changes.") : nil
        note?.translatesAutoresizingMaskIntoConstraints = false
        RoomSettingsCardLayout.install(
            in: card, rows: [editable, summary], note: note, separator: {
                let line = AppKitFormSurface(radius: 0) { _ in (.separatorColor, nil, nil) }
                line.heightAnchor.constraint(equalToConstant: 1).isActive = true
                return line
            }, edge: 1, metrics: metrics
        )
        card.widthAnchor.constraint(equalToConstant: 472).isActive = true

        // Act
        if let link {
            presentation.setHovered(true, on: link)
            presentation.setNativePress(true, on: link)
            editable.show(.pressed)
        }
        let size = CGSize(width: 472, height: card.fittingSize.height)
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in card })
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        let name = "fabric-forms-2-settings-\(appearance)-\(readOnly).png"
        try png.write(to: TestScratch.folder().appending(path: name))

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
