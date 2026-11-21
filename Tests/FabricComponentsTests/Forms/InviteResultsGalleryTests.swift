import AppKit
import FabricComponents
import Testing

/// Add People's measured rows in a viewport with a fixed title and footer.
@MainActor
struct InviteResultsGalleryTests {
    /// The 14 result rows scroll without expanding the 480 pt parent's sheet.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func busyAndSettledResultsKeepTheSameBoundedBody(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let native = try #require(NSAppearance(named: appearance.appearance))
        let viewport = AppKitFormResultsViewport()
        viewport.appearance = native
        viewport.sheetChromeHeight = 152
        let pending = (0..<14).map { index in Self.row(status: index == 0 ? "Inviting…" : "Queued") }
        let settled = (0..<14).map { index in Self.row(status: index == 13 ? "Try Again" : "Invited") }

        // Act
        viewport.show(pending, parentHeight: 480)
        viewport.setFrameSize(CGSize(width: 472, height: viewport.visibleHeight))
        viewport.layoutSubtreeIfNeeded()
        let height = viewport.visibleHeight
        let pendingHeights = pending.map(\.frame.height)
        viewport.show(settled, parentHeight: 480)
        let settledHeight = viewport.visibleHeight
        let settledHeights = settled.map(\.frame.height)
        let first = try #require(settled.first)
        let picture = try #require(first.subviews.first)
        let last = try #require(settled.last)
        _ = last.scrollToVisible(last.bounds)
        let offset = viewport.contentView.bounds.minY

        // Assert
        #expect(height == 232 && settledHeight == height)
        #expect(pendingHeights == Array(repeating: 44, count: 14))
        #expect(viewport.rows.count == 14 && settledHeights == pendingHeights)
        #expect(picture.frame.size == CGSize(width: 28, height: 28))
        #expect(offset > 0)
        #expect(viewport.contentView.bounds.contains(last.convert(last.bounds, to: viewport.contentView)))
    }

    /// A result row with the measurement constraints of its real picture, title and status.
    private static func row(status result: String) -> NSView {
        let row = NSView()
        let picture = NSView()
        let text = NSTextField(labelWithString: "Person")
        let status = NSTextField(labelWithString: result)
        text.translatesAutoresizingMaskIntoConstraints = false
        status.translatesAutoresizingMaskIntoConstraints = false
        InviteResultRowLayout.install(in: row, picture: picture, text: text, status: status)
        return row
    }
}
