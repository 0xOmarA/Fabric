import AppKit
import FabricComponents
import FabricCore
import FabricTestScratchTesting
import Foundation
import ImageIO
import Testing

@testable import FabricUI

/// A message's picture names as its parent the element that lists it (row K6). From outside the app, in the real
/// window, every picture of the timeline was listed by the message element of the cell AppKit presents for its row, and
/// named instead another message element with the same words, off screen, whose parent was the row view itself: a
/// second cell the row view held besides the presented one. VoiceOver's move up from a picture then went there. Here the
/// row view holds such a second cell, placed before the one AppKit presents, and the parts are listed as AppKit lists
/// them: by the row view and by the presented cell's element, in either order, since whichever lists last names the
/// parent.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct PictureParentTests {
    /// A picture row with an older second cell in its row view: after the row view and the presented message element
    /// have each listed the parts, in either order, the picture names the presented element as its parent, and so does
    /// every element-made part beside it.
    @Test func aPictureNamesThePresentedElementThatListsIt() async throws {
        // Arrange
        let scene = try await TimelineAssistiveTests.scene()
        let window = scene.window
        let row = try #require(TimelineAssistiveTests.rowView("$picture", in: window))
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="))
        let pixels = try #require(CGImageSourceCreateWithData(png as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        row.showImage(pixels)
        let table = window.timeline.table
        let presented = try #require(table.view(atColumn: 0, row: table.row(for: row), makeIfNecessary: false) as? TimelineRowCell)
        let other = TimelineRowCell(frame: row.bounds)
        presented.removeFromSuperview()
        row.addSubview(other)
        row.addSubview(presented)

        // Act
        _ = presented.element.accessibilityChildren()
        _ = row.accessibilityChildren()
        let afterTheRow = (presented.element.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
        _ = row.accessibilityChildren()
        let elements = (presented.element.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
        _ = row.accessibilityChildren()
        let picture = elements.first { $0 is DrawnImageElement }
        let strays = (elements + afterTheRow).filter { ($0.accessibilityParent() as? NSObject) !== presented.element }.map { $0.accessibilityLabel() ?? "" }
        let pictureParent = picture?.accessibilityParent() as? NSObject
        other.removeFromSuperview()
        TimelineAssistiveTests.close(scene)

        // Assert
        #expect(picture != nil, "the presented element lists no picture: \(elements)")
        #expect(pictureParent === presented.element, "the picture names \(String(describing: pictureParent))")
        #expect(strays.isEmpty, "parts naming another parent: \(strays)")
    }
}
