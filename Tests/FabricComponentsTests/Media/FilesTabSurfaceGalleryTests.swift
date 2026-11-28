import AppKit
import FabricComponents
import Testing

/// The Files tab keeps its navigation and reading position across its content states.
@MainActor
@Suite(.serialized)
struct FilesTabSurfaceGalleryTests {
    /// A column threshold preserves the offset of a tile in the leading visible row; the tiles keep their side across it.
    @Test func reflowKeepsTheLeadingVisibleFile() {
        // Arrange
        let before = FileGridGeometry(width: 535)
        let after = FileGridGeometry(width: 536)

        // Act
        let offset = after.offset(keeping: 3 * 168 + 6, from: before, itemCount: 30)

        // Assert
        #expect(before.columns == 2 && before.side == 160)
        #expect(after.columns == 3 && after.side == 160)
        let expectedRowStart: CGFloat = 2 * 168
        #expect(offset == expectedRowStart + 6)
        #expect(after.offset(keeping: 2 * 168 + 164, from: before, itemCount: 30) == expectedRowStart - 4)
    }

    /// Widening the tab a point at a time never shrinks a tile: tiles keep their 160 pt side and a column is added only
    /// when another whole tile fits (B-30: the tiles jumped from 160 to 120 pt for one point of width).
    /// Mistake: tiles stretched to fill the width and shrunk at once when a column was added.
    @Test func aWiderGridNeverShrinksItsTiles() {
        // Arrange
        let widths = (200...1400).map { CGFloat($0) }

        // Act
        let grids = widths.map { FileGridGeometry(width: $0) }

        // Assert
        let sides = Set(grids.map(\.side))
        #expect(sides == [160], "tile sides seen while widening: \(sides.sorted())")
        #expect(zip(grids, grids.dropFirst()).allSatisfy { $0.columns <= $1.columns })
    }

    /// The same shell measures its header and body around loaded documents, loading, empty and failed content.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func filesShellKeepsItsHeaderWhileContentChanges(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let dark = appearance == .dark || appearance == .increasedDark
        let size = CGSize(width: 600, height: 400)
        let segments = FilesSegmentedControl()
        segments.segmentCount = 2
        segments.setLabel("Photos & Videos", forSegment: 0)
        segments.setLabel("Documents", forSegment: 1)
        segments.selectedSegment = 1
        segments.controlSize = .small
        let filter = ActionButtonView()
        filter.image = NSImage(systemSymbolName: "line.3.horizontal.decrease.circle.fill", accessibilityDescription: "Filter")
        filter.isBordered = false
        filter.contentTintColor = dark ? .systemTeal : .systemBlue
        filter.isHidden = true
        let count = FilesTabControls.label()
        count.alignment = .right
        count.font = .systemFont(ofSize: FileEntryMetrics.tabMetaType)
        count.textColor = .secondaryLabelColor
        count.stringValue = "4 Documents"
        let grid = FileEntryAccessibilityGroup(name: "Files")
        grid.frame = CGRect(x: 0, y: 0, width: size.width, height: 324)
        let status = FilesTabControls.label()
        status.font = count.font
        status.textColor = .secondaryLabelColor
        status.stringValue = "Looking through older messages…"
        let footer = FilesTabControls.action(titled: "Load More")
        footer.bezelStyle = .push
        footer.controlSize = .small
        let shell = FilesTabSurface(segments: segments, filter: filter, count: count, body: grid, status: status, action: footer) { _ in
            dark ? NSColor(white: 0.12, alpha: 1) : .white
        }
        let loadingFrames = FileLoadingLayout.documents(barHeight: 8)
        for (index, name) in ["Test plan.pdf", "Discussion summary.txt", "Budget.ods", "Travel itinerary.pdf"].enumerated() {
            let row = document(name: name, dark: dark)
            let top = loadingFrames[3 * index].minY - FileEntryMetrics.skeletonTop
            row.frame = CGRect(x: 20, y: grid.bounds.height - top - 56, width: 560, height: 56)
            row.autoresizingMask = [.minYMargin, .width]
            grid.addSubview(row)
        }

        // Act
        try Self.record(shell, size: size, appearance: appearance, name: "documents")
        let gridFrame = grid.frame
        let loading = SkeletonPlaceholderView(shapes: loadingFrames.enumerated().map { index, frame in
            SkeletonPlaceholderShape(frame: frame, radius: index.isMultiple(of: 3) ? 9 : 4)
        }, fade: .none, label: "Loading", frame: gridFrame) { _ in dark ? .darkGray : .lightGray }
        grid.isHidden = true
        status.stringValue = ""
        footer.isHidden = true
        count.stringValue = ""
        shell.addSubview(loading)
        shell.stateView = loading
        try Self.record(shell, size: size, appearance: appearance, name: "documents-loading")
        let loadingFrame = loading.frame

        loading.removeFromSuperview()
        segments.selectedSegment = 0
        filter.isHidden = false
        count.stringValue = "0 Videos"
        let empty = Self.notice("No Videos", "Videos shared here appear here.", dark: dark)
        shell.addSubview(empty)
        shell.stateView = empty
        try Self.record(shell, size: size, appearance: appearance, name: "videos-empty")
        let filterFrame = filter.frame
        let emptyFrame = empty.frame

        empty.removeFromSuperview()
        count.stringValue = ""
        let retry = FilesTabControls.action(titled: "Try Again")
        retry.sizeToFit()
        let failed = Self.notice("Couldn't Load Files", "Fabric couldn't read this conversation's files.", dark: dark, actions: [retry])
        shell.addSubview(failed)
        shell.stateView = failed
        try Self.record(shell, size: size, appearance: appearance, name: "failed")

        // Assert
        #expect(gridFrame.minY == 44 && gridFrame.maxY == 368)
        #expect(filter.frame == filterFrame && filter.frame.width == 24)
        #expect(failed.frame == emptyFrame && emptyFrame == loadingFrame && loadingFrame.maxY == 400)
        #expect(loadingFrames.enumerated().filter { $0.offset.isMultiple(of: 3) }.map { $0.element.minY } == [10, 74, 138, 202])
        #expect(loading.accessibilityLabel() == "Loading")
        #expect(empty.accessibilityLabel() == "No Videos. Videos shared here appear here.")
    }

    /// Displays a representative document using its production card.
    private func document(name: String, dark: Bool) -> FileDocumentRow {
        let actions = NSView()
        actions.isHidden = true
        let row = FileDocumentRow(nameFont: .boldSystemFont(ofSize: 14), metaFont: .systemFont(ofSize: 12),
                                  symbol: NSImage(systemSymbolName: "doc.fill", accessibilityDescription: nil),
                                  actions: actions, actionHeight: FilesActionBar.height, actionWidth: { 0 },
                                  reservedActionWidth: FilesActionBar.width(for: 4)) { _ in
            DocumentCardColours(fill: dark ? NSColor(white: 0.17, alpha: 1) : .white,
                                edge: dark ? .darkGray : NSColor(white: 0.82, alpha: 1), focus: .systemBlue,
                                selected: .darkGray, hover: .gray, thumbnail: dark ? .darkGray : .lightGray,
                                name: dark ? .white : .black, metadata: dark ? .lightGray : .darkGray)
        }
        row.show(name: name, metadata: "Aster · Today")
        return row
    }

    /// Uses the shared content state at the Files tab's card placement.
    private static func notice(_ title: String, _ detail: String, dark: Bool, actions: [NSButton] = []) -> ContentStateView {
        let heading = ContentStateView.makeLabel(ContentStateView.styledText(title, attributes: [
            .font: NSFont.systemFont(ofSize: 17, weight: .semibold), .foregroundColor: dark ? NSColor.white : .black,
        ], alignment: .center))
        let text = ContentStateView.makeLabel(ContentStateView.styledText(detail, attributes: [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: dark ? NSColor.lightGray : .darkGray,
        ], alignment: .center))
        return ContentStateView(placement: .card, spokenText: "\(title). \(detail)", heading: heading, details: [text], actions: actions)
    }

    /// Writes the gallery's current state for visual review.
    private static func record(_ shell: FilesTabSurface, size: CGSize, appearance: ComponentGalleryAppearance, name: String) throws {
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in shell })
        if let directory = ProcessInfo.processInfo.environment["FABRIC_CALLS_GALLERY"] {
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            let file = "files-shell-\(name)-\(appearance.appearance.rawValue).png"
            try png.write(to: URL(filePath: directory, directoryHint: .isDirectory).appending(path: file))
        }
    }
}
