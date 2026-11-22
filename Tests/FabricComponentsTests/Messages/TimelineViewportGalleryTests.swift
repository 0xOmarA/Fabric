import AppKit
import FabricComponents
import FabricTestScratchTesting
import Testing

/// The native transcript viewport keeps its rows aligned while the enclosing card changes size.
@MainActor
struct TimelineViewportGalleryTests {
    /// The room transcript can stay pinned against the bottom or display a full scrollback.
    @Test(arguments: [true, false], ComponentGalleryAppearance.allCases)
    func tableKeepsLoadedRowsInTheirRectangles(shortTranscript: Bool, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: shortTranscript ? 360 : 540, height: 180)
        let bounds = CGRect(origin: .zero, size: size)
        let host = TimelineResizeHost(frame: bounds)
        let scroll = NSScrollView(frame: bounds)
        let clip = TimelineClipView(frame: bounds)
        scroll.contentView = clip
        scroll.drawsBackground = false
        clip.drawsBackground = false
        let table = TimelineTableSurface()
        let fixture = Rows(count: shortTranscript ? 2 : 8)
        table.dataSource = fixture
        table.delegate = fixture
        table.autoresizingMask = [.width]
        table.frame = bounds
        clip.rowsHeight = { table.numberOfRows == 0 ? nil : table.rowsHeight }
        scroll.documentView = table
        host.addSubview(scroll)
        var repaired = 0
        var completedResize = 0
        table.onPlacementRepair = { repaired += $0 }
        host.onEndLiveResize = { completedResize += 1 }

        // Act
        table.reloadData()
        table.layoutSubtreeIfNeeded()
        let firstRow = try checkedRow(0, of: table.numberOfRows, "timeline viewport")
        let first = try #require(table.rowView(atRow: firstRow, makeIfNecessary: true))
        let expected = table.rect(ofRow: firstRow)
        first.setFrameOrigin(CGPoint(x: expected.minX, y: expected.minY + 10))
        table.placeRowViews(afterUpdate: true)
        let positioned = first.frame
        let occupied = table.rowsHeight
        clip.followRows(in: clip.bounds)
        let constrained = clip.constrainBoundsRect(clip.bounds)
        host.viewWillStartLiveResize()
        let tracked = host.liveResizing
        host.viewDidEndLiveResize()
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) {
            NSAppearance(named: $0.appearance)?.performAsCurrentDrawingAppearance {
                host.wantsLayer = true
                host.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
            }
            return host
        })
        try FrameGalleryPicture.write(bitmap, named: "transcript-viewport-\(shortTranscript ? "short" : "long")-\(appearance)")

        // Assert
        #expect(table.selectionHighlightStyle == .none)
        #expect(positioned == expected && repaired > 0)
        #expect(tracked && !host.liveResizing && completedResize == 1)
        if shortTranscript {
            #expect(occupied < size.height && abs(constrained.maxY - occupied) <= 1)
        } else {
            #expect(occupied > size.height && constrained.minY >= 0)
        }
    }

    /// A native data source with variable row heights and ordinary transcript text.
    private final class Rows: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        /// A small transcript or more rows than the viewport can fit.
        let count: Int

        /// Supplies the requested presentation.
        init(count: Int) {
            self.count = count
        }

        /// The number of messages available to AppKit.
        func numberOfRows(in tableView: NSTableView) -> Int { count }

        /// Models a short message and a message carrying a footer.
        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { row.isMultiple(of: 2) ? 30 : 42 }

        /// Uses normal AppKit text against the transcript's backing.
        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let pen = NSView()
            let text = NSTextField(labelWithString: row.isMultiple(of: 2) ? "I added the draft notes." : "Thanks, I’ll go over them this afternoon.")
            text.font = .systemFont(ofSize: 14)
            text.frame = CGRect(x: 24, y: 5, width: 300, height: 18)
            pen.addSubview(text)
            return pen
        }
    }
}
