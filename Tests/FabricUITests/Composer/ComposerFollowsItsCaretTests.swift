import AppKit
import FabricComponents
import FabricUI
import Testing

/// The owner's report of 2026-11-24: in a bulleted list in a full message box, Shift-Return made a new empty item below
/// the visible lines and the box did not scroll to it until the first letter was typed. After any change that moves the
/// caret, the caret's whole line is in the visible part of the box in the same frame, an empty line too. The box is
/// filled past its full height, each case is performed, the surface is laid out once (as the display cycle lays out
/// before it draws) and the caret's rectangle must lie inside the scrolling field's visible rectangle.
@MainActor
@Suite
struct ComposerFollowsItsCaretTests {
    /// The composer reports a caret rectangle once laid out in a window, at the caret's line. The two lines are one
    /// committed insertion: the caret's place, not the typing, is the subject.
    @Test func caretRectFollowsTheCaret() throws {
        // Arrange
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let harness = ComposerHarness()
        window.contentView = harness.view
        harness.commit("one\ntwo")

        // Act
        let end = try #require(harness.view.caretRect())
        harness.view.setSelectedRange(NSRange(location: 0, length: 0))
        let start = try #require(harness.view.caretRect())

        // Assert
        #expect(end.minY > start.minY)
        #expect(end.minX > start.minX)
    }

    /// One change that moves the caret.
    enum Case: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// Shift-Return in plain text.
        case newLine
        /// Shift-Return after a bulleted item.
        case bulletedItem
        /// Shift-Return after a numbered item.
        case numberedItem
        /// Shift-Return (the new-line key when Return sends) on an empty bulleted item, which leaves the list.
        case leaveList
        /// Shift-Return in a quote.
        case quoteLine
        /// Shift-Return in a code block.
        case codeLine
        /// A pasted block of several lines.
        case pastedBlock
        /// A bulleted list turned on for the last line.
        case listTurnedOn
        /// Undo of a new line and redo of it.
        case undoRedo
        /// The right arrow from the start, the box scrolled to its end. (Page Up and Page Down move no caret in the box:
        /// they scroll the conversation, `ComposerKeyRules`.)
        case arrowKey

        var testDescription: String { rawValue }
    }

    /// The caret's line is inside the box's visible part in the frame of the change.
    @Test(arguments: Case.allCases)
    func theCaretsLineShowsInTheSameFrame(_ change: Case) throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture, width: 600, formatting: false)
        let view = fixture.controller.textView
        view.allowsUndo = true
        fixture.type((1...30).map { "line \($0)" }.joined(separator: "\n"))
        ComposerSurfaceTests.lay(surface)
        Self.prepare(change, view: view, fixture: fixture, surface: surface)

        // Act
        Self.perform(change, view: view, fixture: fixture)
        ComposerSurfaceTests.lay(surface)
        let caret = try #require(view.caretRect())
        let clip = try #require(view.enclosingScrollView?.contentView)
        let visible = clip.documentVisibleRect

        // Assert
        #expect(view.frame.height > visible.height + 1, "the box does not scroll: \(view.frame) in \(visible)")
        #expect(caret.minY >= visible.minY - 0.5 && caret.maxY <= visible.maxY + 0.5, "caret \(caret), visible \(visible)")
    }

    /// The native insertion point stays inside the clip even when Backspace on an empty quoted line removes the indent.
    @Test func leavingAWrappedQuoteKeepsTheNativeCaretVisible() throws {
        // Arrange
        let box = ComposerClickCaretTests.box(key: true)
        defer { box.window.close() }
        let editor = box.fixture.controller.textView
        #expect(box.window.makeFirstResponder(editor))
        box.fixture.type(String(repeating: "A long message with several wrapped lines. ", count: 45))
        // Act
        box.fixture.type("\n>Some quoted text.\n")
        ComposerSurfaceTests.lay(box.surface)
        let indicator = try #require(editor.subviews.compactMap { $0 as? NSTextInsertionIndicator }.first)
        let clip = try #require(editor.enclosingScrollView?.contentView)
        let quoted = indicator.convert(indicator.bounds, to: clip)
        #expect(quoted.height > 0)
        #expect(quoted.minY >= clip.bounds.minY && quoted.maxY <= clip.bounds.maxY)
        box.fixture.pressBackspace()
        ComposerSurfaceTests.lay(box.surface)
        let plain = indicator.convert(indicator.bounds, to: clip)
        // Assert
        #expect(box.window.firstResponder === editor && editor.shouldDrawInsertionPoint && !indicator.isHidden)
        // The line leaves the quote's margin with its indent.
        #expect(plain.minX < quoted.minX && abs(plain.minY - quoted.minY) <= 2, "plain \(plain), quoted \(quoted)")
        #expect(plain.minX >= clip.bounds.minX + 1)
        #expect(plain.minY >= clip.bounds.minY && plain.maxY <= clip.bounds.maxY)
        box.fixture.type("x")
        ComposerSurfaceTests.lay(box.surface)
        let typed = indicator.convert(indicator.bounds, to: clip)
        #expect(typed.minX > plain.minX && abs(typed.midY - plain.midY) <= 2, "typed \(typed), plain \(plain)")
    }

    /// Puts the box in the state the change starts from.
    static func prepare(_ change: Case, view: ComposerTextView, fixture: ComposerControllerFixture, surface: ComposerSurfaceView) {
        switch change {
        case .bulletedItem, .leaveList:
            fixture.type("\n")
            view.toggleComposerBulletedList(nil)
            fixture.type("item")
            if change == .leaveList {
                fixture.type("\n")
            }
        case .numberedItem:
            fixture.type("\n")
            view.toggleComposerNumberedList(nil)
            fixture.type("item")
        case .quoteLine:
            fixture.type("\n")
            view.toggleComposerQuote(nil)
            fixture.type("quoted")
        case .codeLine:
            fixture.type("\n")
            view.toggleComposerCodeBlock(nil)
            fixture.type("let a = 1")
        case .undoRedo:
            fixture.type("\n")
            view.undoManager?.removeAllActions()
        case .arrowKey:
            view.setSelectedRange(NSRange(location: 0, length: 0))
            if let clip = view.enclosingScrollView?.contentView {
                clip.scroll(to: NSPoint(x: 0, y: max(view.frame.height - clip.bounds.height, 0)))
            }
        case .newLine, .pastedBlock, .listTurnedOn:
            break
        }
        ComposerSurfaceTests.lay(surface)
    }

    /// Performs the change.
    static func perform(_ change: Case, view: ComposerTextView, fixture: ComposerControllerFixture) {
        switch change {
        case .newLine, .bulletedItem, .numberedItem, .quoteLine, .codeLine, .leaveList:
            view.doCommand(by: #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)))
        case .pastedBlock:
            view.insertText("pasted one\npasted two\npasted three\npasted four\n", replacementRange: NSRange(location: NSNotFound, length: 0))
        case .listTurnedOn:
            fixture.type("\n")
            view.toggleComposerBulletedList(nil)
        case .undoRedo:
            fixture.type("\n\n")
            view.undoManager?.undo()
            view.undoManager?.redo()
        case .arrowKey:
            view.doCommand(by: #selector(NSResponder.moveRight(_:)))
        }
    }
}
