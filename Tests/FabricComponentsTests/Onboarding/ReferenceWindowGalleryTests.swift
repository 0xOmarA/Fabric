import AppKit
import FabricComponents
import Testing

/// The source viewer in light and dark at the smaller reference-window measure.
@MainActor
struct ReferenceWindowGalleryTests {
    /// The About identity stays fitted when copyright is absent or needs a further line.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func aboutKeepsTheIconAndEachAvailableLineInsideTheWindow(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let icon = try #require(NSImage(systemSymbolName: "app.fill", accessibilityDescription: nil))
        let name = "Example Desk"
        let version = "Version 2.1 (7)"
        let copyright = "© Example Desk contributors and its independent documentation maintainers"
        let dark = appearance == .dark || appearance == .increasedDark
        let nameFont = NSFont.systemFont(ofSize: 13, weight: .bold)
        let detailFont = NSFont.systemFont(ofSize: 11)

        // Act
        for (state, rights) in [("version", ""), ("copyright", copyright)] {
            let identity = AboutIdentityView(
                icon: icon, name: name, version: version, copyright: rights, nameFont: nameFont, detailFont: detailFont,
                nameInk: .labelColor, detailInk: .secondaryLabelColor)
            let size = identity.fittedSize
            identity.wantsLayer = true
            identity.layer?.backgroundColor = (dark ? NSColor(white: 0.12, alpha: 1) : .white).cgColor
            let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in identity })
            try GalleryOutput.signIn.save(bitmap, as: "about-\(state)-\(appearance)")
            let labels = identity.subviews.compactMap { $0 as? NSTextField }
            let artwork = try #require(identity.subviews.first as? NSImageView)

            // Assert
            #expect(size.width == 284 && size.height > 120)
            #expect(artwork.frame.size == CGSize(width: 64, height: 64))
            #expect(labels.map(\.stringValue) == ([name, version] + (rights.isEmpty ? [] : [rights])))
            #expect(labels.allSatisfy { $0.isSelectable && !$0.frame.isEmpty && identity.bounds.contains($0.frame) })
        }
    }

    /// View Source displays the stored JSON as-is and keeps it selectable: its text is the stored text with only the
    /// zero-width break marks that let it wrap between tokens (N28M-12), and a copy of it all is the stored text.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func sourceKeepsItsOriginalText(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 320, height: 292)
        let original = """
        {
          "event_id": "$preview:example.org",
          "type": "m.room.message",
          "content": {"body": "Meet at the launch review"}
        }
        """
        let view = ReferenceTextView(
            text: original, title: "Event source", font: .monospacedSystemFont(ofSize: 12, weight: .regular), size: size)

        // Act
        let shown = try #require(view.documentView as? NSTextView)
        let image = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in view })
        try GalleryOutput.signIn.save(image, as: "reference-source-\(appearance)")

        // Assert
        #expect(shown.string.replacingOccurrences(of: "\u{200B}", with: "") == original && shown.isSelectable && !shown.isEditable)
        #expect(view.copied(NSRange(location: 0, length: (shown.string as NSString).length)) == original)
        #expect(shown.accessibilityLabel() == "Event source")
    }

    /// The utility viewer distinguishes a pending read, a missing event and a retryable failure.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func sourceShowsOnlyItsAvailableRemedy(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let font = NSFont.systemFont(ofSize: 13)
        let size = CGSize(width: 320, height: 148)
        let dark = appearance == .dark || appearance == .increasedDark
        var didRetry = false
        let pending = ReferenceSourceStatusView(text: "Reading the event source…", font: font, waiting: true)
        let absent = ReferenceSourceStatusView(text: "The event source is no longer stored.", font: font, waiting: false)
        let failed = ReferenceSourceStatusView(
            text: "Couldn’t read the event source.", font: font, waiting: false,
            retry: (NSButton(title: "Try Again", target: nil, action: nil), { didRetry = true }))

        // Act
        for (state, view) in [("loading", pending), ("missing", absent), ("failed", failed)] {
            let paper = FlippedContainerView(frame: CGRect(origin: .zero, size: size))
            paper.wantsLayer = true
            paper.layer?.backgroundColor = (dark ? NSColor(white: 0.12, alpha: 1) : NSColor.white).cgColor
            view.frame = paper.bounds
            paper.addSubview(view)
            let image = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in paper })
            try GalleryOutput.signIn.save(image, as: "reference-source-\(state)-\(appearance)")
        }
        let retry = try #require(failed.subviews.compactMap { $0 as? InlineNoticeView }.first?.retry)
        retry.performClick(nil)

        // Assert
        #expect(pending.subviews.contains { $0 is ProgressArcView })
        #expect(absent.subviews.compactMap { $0 as? InlineNoticeView }.first?.retry == nil)
        #expect(didRetry)
    }
}
