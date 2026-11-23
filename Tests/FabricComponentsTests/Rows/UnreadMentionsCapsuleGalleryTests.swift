import AppKit
import FabricComponents
import Testing

/// The unread mentions control follows the same injected contrast and transparency as the sidebar.
@MainActor
struct UnreadMentionsCapsuleGalleryTests {
    /// Both directions stay legible, including over the opaque Reduce Transparency surface.
    @Test(arguments: ComponentGalleryAppearance.allCases, [true, false])
    func capsuleFollowsTheWindowDisplayOptions(appearance: ComponentGalleryAppearance, opaque: Bool) throws {
        // Arrange
        let dark = appearance == .dark || appearance == .increasedDark
        let highContrast = appearance.increasedContrast
        let regular = dark ? NSColor(srgbRed: 0.54, green: 0.36, blue: 0.68, alpha: 1) : NSColor(srgbRed: 0.82, green: 0.72, blue: 0.89, alpha: 1)
        let strong = dark ? NSColor(srgbRed: 0.35, green: 0.18, blue: 0.53, alpha: 1) : NSColor(srgbRed: 0.92, green: 0.84, blue: 0.96, alpha: 1)
        let ink: NSColor = dark ? .white : .black
        let button = NSButton()
        button.title = ""
        button.isBordered = false
        let capsule = UnreadMentionsCapsule(
            caption: "Unread mentions", font: .systemFont(ofSize: 12, weight: .semibold), height: 28, button: button,
            symbol: { NSImage(systemSymbolName: $0 == .above ? "arrow.up" : "arrow.down", accessibilityDescription: nil) },
            spoken: { $0 == .above ? "Unread mentions above" : "Unread mentions below" },
            palette: { _, increased in (increased ? strong : regular, ink) })
        let direction: UnreadMentionsDirection = opaque ? .above : .below

        // Act
        capsule.show(direction)
        capsule.showDisplayOptions(increasedContrast: highContrast, reducesTransparency: opaque)
        let bitmap = try #require(ComponentGallery.bitmap(size: capsule.intrinsicContentSize, appearance: appearance) { _ in capsule })
        try RowsGalleryArtifact.write(bitmap, named: opaque ? "unread-mentions-opaque" : "unread-mentions-tinted", appearance: appearance)
        let surface = try #require(capsule.contentView?.layer?.backgroundColor)
        let expected = (highContrast ? strong : regular).withAlphaComponent(opaque ? 1 : 0.92).cgColor

        // Assert
        #expect(surface.components == expected.components)
        #expect(button.frame == capsule.bounds)
        #expect(button.accessibilityLabel() == (opaque ? "Unread mentions above" : "Unread mentions below"))
        #expect(capsule.cornerRadius == 14)
    }

    /// The same capsule says "Unread messages" for unread conversations without a mention, and returns to "Unread
    /// mentions" when a mention is out of view again; the button reads the shown words (C-421).
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func capsuleNamesUnreadMessagesWithoutAMention(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let dark = appearance == .dark || appearance == .increasedDark
        let fill = dark ? NSColor(srgbRed: 0.54, green: 0.36, blue: 0.68, alpha: 1) : NSColor(srgbRed: 0.82, green: 0.72, blue: 0.89, alpha: 1)
        let ink: NSColor = dark ? .white : .black
        let button = NSButton()
        button.title = ""
        button.isBordered = false
        let capsule = UnreadMentionsCapsule(
            caption: "Unread mentions", font: .systemFont(ofSize: 12, weight: .semibold), height: 28, button: button,
            symbol: { NSImage(systemSymbolName: $0 == .above ? "arrow.up" : "arrow.down", accessibilityDescription: nil) },
            spoken: { $0 == .above ? "Unread mentions above" : "Unread mentions below" },
            palette: { _, _ in (fill, ink) })

        // Act
        capsule.show(.below, caption: "Unread messages", spoken: "Unread messages below")
        let bitmap = try #require(ComponentGallery.bitmap(size: capsule.intrinsicContentSize, appearance: appearance) { _ in capsule })
        try RowsGalleryArtifact.write(bitmap, named: "unread-messages", appearance: appearance)
        let messages = (capsule.shownCaption, button.accessibilityLabel())
        capsule.show(.above)
        let mentions = (capsule.shownCaption, button.accessibilityLabel())

        // Assert
        #expect(messages.0 == "Unread messages" && messages.1 == "Unread messages below")
        #expect(mentions.0 == "Unread mentions" && mentions.1 == "Unread mentions above")
    }
}
