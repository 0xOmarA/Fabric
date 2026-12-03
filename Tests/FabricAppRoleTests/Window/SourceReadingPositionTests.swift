import AppKit
@testable import FabricAppRole
import FabricCore
import FabricTestTime
import Testing

/// Both event representations preserve the selection and copy the original bytes to the same private board.
@MainActor
struct SourceReadingPositionTests {
    @Test func copyingAcrossDisplayModesPreservesTheOriginalAndTheSelection() throws {
        // Arrange
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let controller = SourceWindowController(event: "$example:example.org", account: try AccountKey("0123456789abcdef0123456789abcdef"), board: board, time: ManualTimeSource().timeSource)
        let source = #"{ "z": 1.00e+02, "nested": {"id":"A\u0042"}, "a": 0 }"#
        controller.show(.source(source))
        let root = try #require(controller.window?.contentView)
        func children(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + children($0) } }
        let strip = try #require(children(root).compactMap { $0 as? NSSegmentedControl }.first)
        let copy = try #require(children(root).compactMap { $0 as? NSButton }.first { $0.title == "Copy Original" })
        // Act
        for index in [0, 1, 0, 1] {
            strip.selectedSegment = index
            _ = strip.sendAction(strip.action, to: strip.target)
            root.layoutSubtreeIfNeeded()
            let text = try #require(children(root).compactMap { $0 as? NSTextView }.first { !$0.isHiddenOrHasHiddenAncestor })
            let selection = NSRange(location: index + 2, length: 3)
            text.setSelectedRange(selection)
            let width = copy.frame.width
            for _ in 0..<2 {
                copy.performClick(nil)
                // Assert
                #expect(board.string(forType: .string) == source)
                #expect(copy.title == "Copied")
                #expect(copy.frame.width == width)
                #expect(text.selectedRange() == selection)
            }
        }
    }
}
