import AppKit
import FabricComponents
import Testing

/// The Join All question's names list (DESIGN 3.16.3): eight whole rows before it scrolls, its scroller shown when it
/// can scroll, and long names cut in the middle so each keeps the end that tells it apart (A103, A105).
@MainActor
struct JoinAllListGalleryTests {
    /// Ten names that differ only at their end show eight whole rows, the end of each name and a visible scroller.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func tenLongNamesShowEightWholeRowsAndTheirEnds(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let names = (2...11).map { NSTextField(labelWithString: "Paper catalogue review for binding proofs, page widths, ink colours, workroom \($0)") }
        let list = SpaceJoinAllLayout.list(names, label: "Rooms to join")
        let holder = Self.holder(list)

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 424, height: 200), appearance: appearance) { _ in holder })
        try FrameGalleryPicture.write(bitmap, named: "fabric-join-all-list-\(appearance)")
        let clip = list.contentView
        let eighth = names[7].convert(names[7].bounds, to: clip)

        // Assert
        #expect(abs(list.frame.height - (8 * 22 + 2 * 4 + 2)) < 0.5)
        #expect(!list.autohidesScrollers)
        #expect(eighth.minY >= clip.bounds.minY - 0.5 && eighth.maxY <= clip.bounds.maxY + 0.5)
        #expect(names.allSatisfy { $0.lineBreakMode == .byTruncatingMiddle && $0.toolTip == $0.stringValue })
    }

    /// Eight names fit without scrolling, so the scroller stays hidden.
    @Test func eightNamesFitWithoutAScroller() throws {
        // Arrange
        let names = (1...8).map { NSTextField(labelWithString: "Design room \($0)") }
        let list = SpaceJoinAllLayout.list(names, label: "Rooms to join")
        let holder = Self.holder(list)

        // Act
        _ = try #require(ComponentGallery.bitmap(size: CGSize(width: 424, height: 200), appearance: .light) { _ in holder })
        let last = try #require(names.last)

        // Assert
        #expect(abs(list.frame.height - (8 * 22 + 2 * 4 + 2)) < 0.5)
        #expect(list.autohidesScrollers)
        let lastFrame = last.convert(last.bounds, to: list.contentView)
        #expect(lastFrame.maxY <= list.contentView.bounds.maxY + 0.5)
    }

    /// A 424 pt container holding `list` at its top.
    private static func holder(_ list: NSScrollView) -> NSView {
        let holder = FlippedFormDocumentView()
        holder.addSubview(list)
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: holder.topAnchor),
            list.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
        ])
        return holder
    }
}
