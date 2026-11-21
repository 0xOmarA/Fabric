import AppKit
import FabricComponents
import FabricCore
import FabricTestScratchTesting
import Testing

/// The reader sheet keeps its actions visible above the bottom of a small conversation window.
@MainActor
struct ReceiptReaderGalleryTests {
    /// Twenty-five readers remain reachable before and after the receipt status adds Reload.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func theReaderListMakesRoomForItsActions(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let parentHeight: CGFloat = 480
        let native = try #require(NSAppearance(named: appearance.appearance))
        let rows = Readers()
        let table = ReceiptReaderList.table(label: "Read up to this message or later.")
        let list = ReceiptReaderList.viewport(for: table)
        table.dataSource = rows
        table.delegate = rows
        let close = NSButton(title: "×", target: nil, action: nil)
        let done = NSButton(title: "Done", target: nil, action: nil)
        done.bezelStyle = .push
        done.keyEquivalent = "\r"
        done.heightAnchor.constraint(equalToConstant: 36).isActive = true
        let reload = NSButton(title: "Reload", target: nil, action: nil)
        reload.bezelStyle = .push
        reload.isHidden = true
        let note = NSTextField(labelWithString: "One more reader since you opened this.")
        note.isHidden = true
        let footer = ReceiptReaderList.statusLine(label: note, actions: [reload])
        let title = NSTextField(labelWithString: "Seen by 25")
        title.font = .systemFont(ofSize: 22, weight: .bold)
        let caption = NSTextField(labelWithString: "Read up to this message or later.")
        let body = AppKitFormLayout.column([caption, list, footer], spacing: ReceiptReaderList.spacing)
        let root = NSView()
        root.appearance = native
        root.wantsLayer = true
        native.performAsCurrentDrawingAppearance {
            root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
        AppKitFormLayout.installSheet(
            in: root, width: ReceiptReaderList.sheetWidth, inset: SheetShellMetrics.padding, title: title,
            subtitle: nil, close: close, body: body, titleGap: 20, notice: nil, leading: nil, actions: [done])
        table.reloadData()

        // Act
        list.fit(in: root, parentHeight: parentHeight)
        let restHeight = root.fittingSize.height
        let restViewport = list.visibleHeight
        root.setFrameSize(root.fittingSize)
        root.layoutSubtreeIfNeeded()
        let rest = try #require(ComponentGallery.bitmap(size: root.bounds.size, appearance: appearance) { _ in root })
        note.isHidden = false
        reload.isHidden = false
        list.fit(in: root, parentHeight: parentHeight)
        let arrivalSize = root.fittingSize
        let arrivalViewport = list.visibleHeight
        root.setFrameSize(arrivalSize)
        root.layoutSubtreeIfNeeded()
        let reloadFrame = reload.convert(reload.bounds, to: root)
        let doneFrame = done.convert(done.bounds, to: root)
        let listFrame = list.convert(list.bounds, to: root)
        let visibleAtTop = table.rows(in: list.documentVisibleRect)
        let arrival = try #require(ComponentGallery.bitmap(size: arrivalSize, appearance: appearance) { _ in root })
        let firstReader = try checkedRow(0, of: table.numberOfRows, "receipt readers")
        let first = try #require(table.view(atColumn: 0, row: firstReader, makeIfNecessary: true) as? ReceiptReaderList.Cell)
        let rowBody = try #require(first.subviews.first as? CompactListRowView)
        rowBody.layoutSubtreeIfNeeded()
        let fullTimeWidth = rowBody.detail.attributedStringValue.size().width.rounded(.up)
        let displayedTimeWidth = rowBody.detail.frame.width
        table.scrollRowToVisible(24)
        let visibleAtEnd = table.rows(in: list.documentVisibleRect)
        let end = try #require(ComponentGallery.bitmap(size: arrivalSize, appearance: appearance) { _ in root })
        if let directory = ProcessInfo.processInfo.environment["FABRIC_COMPONENT_GALLERY_DIR"] {
            for (state, picture) in [("rest", rest), ("reload", arrival), ("last-reader", end)] {
                let png = try #require(picture.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("seen-by-\(state)-\(appearance).png"))
            }
        }

        // Assert
        #expect(restHeight <= parentHeight && arrivalSize.height <= parentHeight)
        #expect(arrivalViewport > 0 && arrivalViewport < restViewport)
        #expect(arrivalSize.width == ReceiptReaderList.sheetWidth)
        #expect(!reloadFrame.isEmpty && !doneFrame.isEmpty)
        #expect(root.bounds.contains(reloadFrame) && root.bounds.contains(doneFrame))
        #expect(!listFrame.intersects(reloadFrame) && !listFrame.intersects(doneFrame))
        #expect(displayedTimeWidth > fullTimeWidth)
        #expect(NSLocationInRange(0, visibleAtTop) && NSLocationInRange(24, visibleAtEnd))
    }

    /// A sequence long enough to exercise the native list's last row.
    private final class Readers: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        /// All twenty-five entries are kept in the same table.
        func numberOfRows(in tableView: NSTableView) -> Int { 25 }

        /// Mounts the production reader cell, including its portrait, measured name, time and spoken label.
        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let name = "Reader \(row + 1)"
            let time = "at 4:18 PM"
            let portrait = PersonPictureView(size: .avatar(ReceiptReaderList.rowVariant.leadingSide))
            if let user = try? UserId("@reader\(row + 1):example.org") {
                portrait.show(.generated(user))
            }
            return ReceiptReaderList.Cell(
                portrait: portrait, name: name, time: time, spoken: "\(name), \(time)",
                nameFont: .systemFont(ofSize: 15, weight: .bold), nameInk: .labelColor,
                timeFont: .systemFont(ofSize: 13), timeInk: .secondaryLabelColor)
        }
    }
}
