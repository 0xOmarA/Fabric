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
    static func openSuggestions(over field: NSView) -> SearchPanelView {
        let suggestions = SearchPanelView()
        suggestions.show(SearchPanelContent(chips: [], sections: [SearchPanelSection(header: nil, rows: [.query("noor")])], footer: false), selection: .row(0))
        field.addSubview(suggestions, positioned: .above, relativeTo: nil)
        return suggestions
    }

    /// Whether `view` would draw or be reached in `field`: in it and neither hidden nor in a hidden view.
    static func reachable(_ view: NSView, in field: NSView) -> Bool {
        view.isDescendant(of: field) && !view.isHiddenOrHasHiddenAncestor
    }

    /// A docked call bar and search's suggestions that arrive while the page is up, through the shell's own dock bar and
    /// the suggestions' own placement, wait under it with the rail, split view and keyboard resize handle. The page
    /// is the only view that draws. Removing it restores the covered views in their original order.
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
        let views = [shell.rail, shell.split.view, shell.sidebarDivider, bar, suggestions]
        let reachableWhileUp = views.map { Self.reachable($0, in: field) }
        let drawingWhileUp = field.subviews.filter { !$0.isHidden }
        let topWhileUp = field.subviews.last
        cover.uncover()
        page.removeFromSuperview()
        let reachableAfter = views.map { Self.reachable($0, in: field) }
        let order = field.subviews.map { view in views.firstIndex { $0 === view } }
        window.close()

        // Assert
        #expect(reachableWhileUp == [false, false, false, false, false], "\(reachableWhileUp)")
        #expect(drawingWhileUp.count == 1 && drawingWhileUp.first === page, "\(drawingWhileUp.map { "\(type(of: $0))" }) draw beside the page")
        #expect(topWhileUp === page, "\(String(describing: topWhileUp)) is over the page")
        #expect(reachableAfter == [true, true, true, true, true], "\(reachableAfter)")
        #expect(order == [0, 1, 2, 3, 4], "the field's views came back as \(order)")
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
        suggestions.show(.hidden, selection: .none)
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

    /// A view placed above a waiting view while the page is up, as the shell places the space column above the rail,
    /// waits in that place among the covered views, out of reach, and is back right above the rail, under the split view
    /// and search's panel, once the page goes (it used to land last, over the split view and the panel).
    @Test func viewPlacedAboveAWaitingViewKeepsItsPlace() {
        // Arrange
        let (shell, window) = Self.shell()
        let field = shell.field
        let suggestions = Self.openSuggestions(over: field)
        let cover = FieldCover(field: field)
        let page = NSView(frame: field.bounds)
        cover.cover(with: page)
        field.addSubview(page)

        // Act
        let column = NSView(frame: NSRect(x: 0, y: 0, width: 60, height: 400))
        field.addSubview(column, positioned: .above, relativeTo: shell.rail)
        let reachableWhileUp = Self.reachable(column, in: field)
        let topWhileUp = field.subviews.last
        cover.uncover()
        page.removeFromSuperview()
        let views = [shell.rail, column, shell.split.view, shell.sidebarDivider, suggestions]
        let order = field.subviews.map { view in views.firstIndex { $0 === view } }
        window.close()

        // Assert
        #expect(!reachableWhileUp)
        #expect(topWhileUp === page)
        #expect(order == [0, 1, 2, 3, 4], "the field's views came back as \(order)")
    }

    /// Search's panel waiting frontmost under the page stands frontmost, so a refresh of search while the page is up
    /// leaves it where it waits instead of moving it out from under the page and back; once a later view waits over it,
    /// or the page went and a view stands over it, it is raised again.
    @Test func suggestionsWaitingOnTopUnderThePageAreLeftWhereTheyWait() {
        // Arrange
        let (shell, window) = Self.shell()
        let field = shell.field
        let suggestions = Self.openSuggestions(over: field)
        let cover = FieldCover(field: field)
        let page = NSView(frame: field.bounds)
        cover.cover(with: page)
        field.addSubview(page)

        // Act
        let waiting = SearchFieldController.standsFrontmost(suggestions, in: field)
        let bar = NSView(frame: NSRect(x: 0, y: 0, width: 1280, height: ShellRootController.dockBarHeight))
        shell.dockBar = bar
        let underBar = SearchFieldController.standsFrontmost(suggestions, in: field)
        cover.uncover()
        page.removeFromSuperview()
        let afterUnderBar = SearchFieldController.standsFrontmost(suggestions, in: field)
        field.addSubview(suggestions, positioned: .above, relativeTo: nil)
        let raised = SearchFieldController.standsFrontmost(suggestions, in: field)
        window.close()

        // Assert
        #expect(waiting, "the panel waiting on top under the page reads as needing to be added again")
        #expect(!underBar && !afterUnderBar)
        #expect(raised)
    }
}
