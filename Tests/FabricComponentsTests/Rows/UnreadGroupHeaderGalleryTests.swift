import AppKit
import FabricComponents
import Testing

/// Renders a conversation's header in the Unreads view at the sidebar's width, a short and a long name.
@MainActor
struct UnreadGroupHeaderGalleryTests {
    /// The caret, the mark, the name and the count lead; Mark as read stays whole at the trailing edge, and a long name
    /// is cut before the count instead of running under it.
    @Test(arguments: ["design-review", "a conversation whose name is far longer than the sidebar can show"], ComponentGalleryAppearance.allCases)
    func markAsReadStaysWholeBesideAnyName(_ name: String, _ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 300, height: UnreadGroupHeaderView.height)
        let header = UnreadGroupHeaderView(
            title: name, count: "3 new", markReadTitle: "Mark as read",
            caret: NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil), caretLabel: "Collapse",
            mark: NSImage(systemSymbolName: "number", accessibilityDescription: nil),
            titleFont: .boldSystemFont(ofSize: 13), countFont: .systemFont(ofSize: 12), ink: .labelColor, secondaryInk: .secondaryLabelColor,
            actionInk: .linkColor)

        // Act
        let image = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in header })
        if let directory = ProcessInfo.processInfo.environment["FABRIC_CALLS_GALLERY"] {
            let png = try #require(image.representation(using: .png, properties: [:]))
            let file = "unread-group-\(name.count > 20 ? "long" : "short")-\(appearance.appearance.rawValue).png"
            try png.write(to: URL(filePath: directory, directoryHint: .isDirectory).appending(path: file))
        }

        // Assert
        #expect(header.markRead.frame.minX >= 0 && header.markRead.frame.maxX <= size.width - UnreadGroupMetrics.inset + 0.5)
        #expect(header.title.frame.maxX <= header.count.frame.minX)
        #expect(header.count.frame.maxX <= header.markRead.frame.minX)
        #expect(header.markRead.frame.width >= header.markRead.intrinsicContentSize.width - 0.5)
    }
}
