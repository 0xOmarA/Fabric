import AppKit
import FabricComponents
import Testing

/// The results document keeps its native commands, static progress arc and formatted coverage actions together, and
/// rings its shown part while it holds the keyboard (B-126).
@MainActor
struct SearchResultsDocumentGalleryTests {
    /// Opens each scoped command and displays the measured search progress and its note in all appearances.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func theDocumentKeepsItsNativeDestinationsAndCoverage(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let document = SearchResultsDocumentView(frame: CGRect(x: 0, y: 0, width: 450, height: 70))
        let progress = ProgressArcView(side: 12, animates: false, arc: .init(stroke: 1.5, fraction: 0.75, inset: 1)) { _ in .labelColor }
        let note = SearchLinkTextView()
        let offline = SearchLinkTextView()
        let font = NSFont.systemFont(ofSize: 12.5)
        let ink: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
        let coverage = SearchResultLinkContent(
            [.init("Searching rooms 🌿 "), .init("See more", link: "example.org/results")],
            plain: ink,
            linked: [.foregroundColor: NSColor.linkColor])
        var reached: [SearchResultsDocumentView.Command] = []
        document.command = { reached.append($0) }

        // Act
        document.moveDown(nil)
        document.moveUp(nil)
        document.insertNewline(nil)
        document.cancelOperation(nil)
        note.show(coverage.text, links: coverage.links)
        note.frame = CGRect(x: 38, y: 14, width: 280, height: 22)
        offline.show(NSAttributedString(string: "Older messages on example.org will be searched when you're back online.", attributes: ink), links: [])
        offline.frame = CGRect(x: 38, y: 39, width: 400, height: 24)
        progress.frame.origin = CGPoint(x: 18, y: 14)
        document.addSubview(progress)
        document.addSubview(note)
        document.addSubview(offline)
        document.wantsLayer = true
        let dark = appearance == .dark || appearance == .increasedDark
        document.layer?.backgroundColor = (dark ? NSColor(srgbRed: 0.14, green: 0.15, blue: 0.17, alpha: 1) : .white).cgColor
        let bitmap = try #require(ComponentGallery.bitmap(size: document.bounds.size, appearance: appearance) { _ in document })
        try FrameGalleryPicture.write(bitmap, named: "result-document-progress-\(appearance)")
        let range = try #require(coverage.links.first?.range)

        // Assert
        #expect(reached == [.next, .previous, .commit, .cancel])
        #expect(document.focusRingMaskBounds == document.visibleRect.insetBy(dx: 3, dy: 3))
        #expect(!document.focusRingMaskBounds.isEmpty)
        #expect((coverage.text.string as NSString).substring(with: range) == "See more")
        #expect(progress.intrinsicContentSize == CGSize(width: 12, height: 12))
        #expect(progress.shapeLayer.lineWidth == 1.5)
        #expect(progress.shapeLayer.animationKeys()?.isEmpty != false)
    }
}
