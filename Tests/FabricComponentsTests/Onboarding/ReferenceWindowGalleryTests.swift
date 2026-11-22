import AppKit
import FabricComponents
import Testing

/// The source viewer in light and dark at the smaller reference-window measure.
@MainActor
struct ReferenceWindowGalleryTests {
    /// View Source displays the stored JSON as-is and keeps it selectable.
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
        try SetupGalleryPNG.write(image, name: "reference-source-\(appearance)")

        // Assert
        #expect(shown.string == original && shown.isSelectable && !shown.isEditable)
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
            text: "Couldn’t read the event source.", font: font, waiting: false, retry: ("Try Again", { didRetry = true }))

        // Act
        for (state, view) in [("loading", pending), ("missing", absent), ("failed", failed)] {
            let paper = SetupColumnView(frame: CGRect(origin: .zero, size: size))
            paper.wantsLayer = true
            paper.layer?.backgroundColor = (dark ? NSColor(white: 0.12, alpha: 1) : NSColor.white).cgColor
            view.frame = paper.bounds
            paper.addSubview(view)
            let image = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in paper })
            try SetupGalleryPNG.write(image, name: "reference-source-\(state)-\(appearance)")
        }
        let retry = try #require(failed.subviews.compactMap { $0 as? InlineNoticeView }.first?.retry)
        retry.performClick(nil)

        // Assert
        #expect(pending.subviews.contains { $0 is ProgressArcView })
        #expect(absent.subviews.compactMap { $0 as? InlineNoticeView }.first?.retry == nil)
        #expect(didRetry)
    }
}
