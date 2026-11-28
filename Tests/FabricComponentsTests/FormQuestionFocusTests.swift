import AppKit
import FabricComponents
import Testing

/// A question over a page (the space browser's Join All card) is the page's only part for assistive clients while it
/// shows, and once it ends the page lists its own parts again, rows drawn while it showed included (N28M-1: after Join
/// All the browser's rows were gone from the Accessibility tree, though every row was drawn).
@MainActor
struct FormQuestionFocusTests {
    /// Mistake: the page keeping only the question, or no parts at all, once the question ended; a row drawn while the
    /// question showed left out.
    @Test func endingTheQuestionGivesThePageItsOwnPartsBack() throws {
        // Arrange
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 320), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = try #require(window.contentView)
        let page = AppKitFormSurface(radius: 0) { _ in (nil, nil, nil) }
        page.frame = content.bounds
        content.addSubview(page)
        let first = NSButton(title: "Look Room 1", target: nil, action: nil)
        page.addSubview(first)
        let question = NSView(frame: NSRect(x: 40, y: 40, width: 300, height: 160))
        let cancel = NSButton(title: "Cancel", target: nil, action: nil)
        question.addSubview(cancel)
        page.addSubview(question)
        let focus = FormQuestionFocus(page: page, window: window, previous: nil, questionKey: { _ in nil }) {}
        let parts = { (page.accessibilityChildren() ?? []).map { $0 as AnyObject } }

        // Act
        focus.present(question, cancel: cancel, confirm: nil)
        let during = parts()
        question.removeFromSuperview()
        let drawnMeanwhile = NSButton(title: "Look Room 2", target: nil, action: nil)
        page.addSubview(drawnMeanwhile)
        focus.end()
        let after = parts()
        window.close()

        // Assert
        #expect(during.count == 1 && during.first === question, "\(during)")
        let lists = { (button: NSButton) in after.contains { $0 === button || $0 === button.cell } }
        #expect(lists(first) && lists(drawnMeanwhile), "\(after)")
        #expect(!after.contains { $0 === question })
    }
}
