import AppKit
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
/// row view holds such a second cell, and the parts are listed as AppKit lists them, through the presented cell.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct PictureParentTests {
    /// A picture row with a second cell in its row view: the picture the presented message element lists names that
    /// element as its parent, and so does every element-made part beside it.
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
        row.addSubview(other, positioned: .below, relativeTo: nil)

        // Act
        let parts = presented.element.accessibilityChildren() ?? []
        let elements = parts.compactMap { $0 as? NSAccessibilityElement }
        let picture = elements.first { $0 is DrawnImageElement }
        let strays = elements.filter { ($0.accessibilityParent() as? NSObject) !== presented.element }.map { $0.accessibilityLabel() ?? "" }
        let pictureParent = picture?.accessibilityParent() as? NSObject
        other.removeFromSuperview()
        TimelineAssistiveTests.close(scene)

        // Assert
        #expect(picture != nil, "the presented element lists no picture: \(parts)")
        #expect(pictureParent === presented.element, "the picture names \(String(describing: pictureParent))")
        #expect(strays.isEmpty, "parts naming another parent: \(strays)")
    }
}
