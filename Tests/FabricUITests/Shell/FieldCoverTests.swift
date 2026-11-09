import AppKit
import FabricPresentation
import Testing

@testable import FabricUI

/// A page over the main window's whole content (the sign-in, DESIGN.md 3.22) keeps the shell's views under it, the views
/// added while it is up included, and hands each back as its owner left it.
@MainActor
struct FieldCoverTests {
    /// A shell in a window of the main window's default size, laid out, with empty contents.
    static func shell() -> (ShellRootController, NSWindow) {
        let shell = ShellRootController(list: NSViewController(), conversation: NSViewController(), right: NSViewController(), options: .shared)
        for controller in [shell.listPane.content, shell.conversationCard.content, shell.rightCard.content] {
            controller.view = NSView()
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = shell
        shell.view.layoutSubtreeIfNeeded()
        return (shell, window)
    }

    /// Search's suggestions panel showing one suggestion, placed over the field as its controller places it.
    static func openSuggestions(over field: NSView) -> SearchSuggestionsView {
        let suggestions = SearchSuggestionsView()
        suggestions.show(.typing([.query("noor")]), selection: 0)
        field.addSubview(suggestions, positioned: .above, relativeTo: nil)
        return suggestions
    }

    /// Whether `view` would draw or be reached in `field`: in it and neither hidden nor in a hidden view.
    static func reachable(_ view: NSView, in field: NSView) -> Bool {
        view.isDescendant(of: field) && !view.isHiddenOrHasHiddenAncestor
    }

    /// A docked call bar and search's suggestions that arrive while the page is up, through the shell's own dock bar and
    /// the suggestions' own placement, wait under it with the rail and the split view, so the page is the field's only
    /// view that draws and the topmost one; when the page goes, all four are back in the field and shown, in their order.
    @Test func viewsAddedWhileThePageIsUpStayUnderIt() {
        // Arrange
        let (shell, window) = Self.shell()
        let field = shell.field
        let cover = FieldCover(field: field)
        let page = NSView(frame: field.bounds)
        cover.cover(with: page)
        field.addSubview(page)

        // Act
        let bar = NSView(frame: NSRect(x: 0, y: 0, width: 1280, height: ShellRootController.dockBarHeight))
        shell.dockBar = bar
        let suggestions = Self.openSuggestions(over: field)
        shell.view.layoutSubtreeIfNeeded()
        let views = [shell.rail, shell.split.view, bar, suggestions]
        let reachableWhileUp = views.map { Self.reachable($0, in: field) }
        let drawingWhileUp = field.subviews.filter { !$0.isHidden }
        let topWhileUp = field.subviews.last
        cover.uncover()
        page.removeFromSuperview()
        let reachableAfter = views.map { Self.reachable($0, in: field) }
        let order = field.subviews.map { view in views.firstIndex { $0 === view } }
        window.close()

        // Assert
        #expect(reachableWhileUp == [false, false, false, false], "\(reachableWhileUp)")
        #expect(drawingWhileUp.count == 1 && drawingWhileUp.first === page, "\(drawingWhileUp.map { "\(type(of: $0))" }) draw beside the page")
        #expect(topWhileUp === page, "\(String(describing: topWhileUp)) is over the page")
        #expect(reachableAfter == [true, true, true, true], "\(reachableAfter)")
        #expect(order == [0, 1, 2, 3], "the field's views came back as \(order)")
    }

    /// The cover never decides a view's own visibility: suggestions their owner closed while the page was up stay closed
    /// once it goes, a view its owner showed meanwhile stays out of reach under the page and shows after, and a bar that
    /// left meanwhile does not come back.
    @Test func eachViewIsBackAsItsOwnerLeftIt() {
        // Arrange
        let (shell, window) = Self.shell()
        let field = shell.field
        let suggestions = Self.openSuggestions(over: field)
        let closed = NSView(frame: NSRect(x: 0, y: 0, width: 40, height: 40))
        closed.isHidden = true
        field.addSubview(closed)
        let bar = NSView(frame: NSRect(x: 0, y: 0, width: 1280, height: ShellRootController.dockBarHeight))
        shell.dockBar = bar
        let cover = FieldCover(field: field)
        let page = NSView(frame: field.bounds)
        cover.cover(with: page)
        field.addSubview(page)

        // Act
        suggestions.show(.hidden, selection: 0)
        closed.isHidden = false
        let openedReachable = Self.reachable(closed, in: field)
        shell.dockBar = nil
        cover.uncover()
        page.removeFromSuperview()
        let after = (
            suggestions: Self.reachable(suggestions, in: field), closed: Self.reachable(closed, in: field), bar: bar.isDescendant(of: field),
            rail: Self.reachable(shell.rail, in: field), split: Self.reachable(shell.split.view, in: field)
        )
        window.close()

        // Assert
        #expect(!openedReachable, "a view its owner showed drew beside the page")
        #expect(!after.suggestions, "the suggestions closed under the page showed again")
        #expect(after.closed, "the view its owner showed under the page stayed hidden")
        #expect(!after.bar, "the bar that left came back")
        #expect(after.rail && after.split)
    }
}
