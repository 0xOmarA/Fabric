import AppKit
import FabricUI
import Testing
import FabricTestScratchTesting

/// The key-view loop of DESIGN.md 3.32.5 as `KeyViewLoop` and `ShellWindow` build it: stops in reading order (rows from
/// the top, each from the leading edge, mirrored right to left), parts in their order with a nested part taking its own
/// stops, the toolbar first and unclaimed stops last, hidden views and the insides of controls passed over, and one
/// closed chain that lets go of views that left it. Windows are built and never shown.
@MainActor
@Suite
struct KeyViewLoopTests {
    /// A flipped view, so frames read from the top as the window shows them.
    final class Flipped: NSView {
        override var isFlipped: Bool {
            true
        }
    }

    /// A window, never shown, whose content view is a flipped `width` by `height` view, laid out right to left when
    /// `rightToLeft`.
    static func window(width: CGFloat = 600, height: CGFloat = 400, rightToLeft: Bool = false) -> (NSWindow, NSView) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = Flipped(frame: NSRect(x: 0, y: 0, width: width, height: height))
        content.userInterfaceLayoutDirection = rightToLeft ? .rightToLeft : .leftToRight
        window.contentView = content
        return (window, content)
    }

    /// A button titled `title` at `frame` in `parent`.
    @discardableResult
    static func button(_ title: String, _ frame: CGRect, in parent: NSView) -> NSButton {
        let button = NSButton(title: title, target: nil, action: nil)
        button.frame = frame
        parent.addSubview(button)
        return button
    }

    /// A container at `frame` in `parent`.
    static func container(_ frame: CGRect, in parent: NSView) -> NSView {
        let view = Flipped(frame: frame)
        parent.addSubview(view)
        return view
    }

    /// The titles of `stops`, in order.
    static func titles(_ stops: [NSView]) -> [String] {
        stops.map { ($0 as? NSButton)?.title ?? ($0 is NSTextView ? "text" : "\(type(of: $0))") }
    }

    /// Stops read row by row from the top, each row from the left; right to left, each row from the right. The order
    /// the views were added in does not matter.
    @Test func stopsReadRowByRowFromTheLeadingEdge() {
        // Arrange
        let (window, content) = Self.window()
        let (mirrored, mirroredContent) = Self.window(rightToLeft: true)
        for parent in [content, mirroredContent] {
            Self.button("c", CGRect(x: 10, y: 60, width: 60, height: 24), in: parent)
            Self.button("b", CGRect(x: 300, y: 10, width: 60, height: 24), in: parent)
            Self.button("a", CGRect(x: 10, y: 12, width: 60, height: 20), in: parent)
        }

        // Act
        let leftToRight = KeyViewLoop.stops(toolbar: [], regions: [], rest: content)
        let rightToLeft = KeyViewLoop.stops(toolbar: [], regions: [], rest: mirroredContent)
        window.close()
        mirrored.close()

        // Assert
        #expect(Self.titles(leftToRight) == ["a", "b", "c"])
        #expect(Self.titles(rightToLeft) == ["b", "a", "c"])
    }

    /// Views share a row when each one's middle lies within the other's height (a header's star, title and glyph,
    /// whose tops differ by a point); a pill over the bottom of a tall transcript is no part of the transcript's row and
    /// reads after it, though it sits further left.
    @Test func aRowHoldsViewsWhoseMiddlesLieWithinEachOther() {
        // Arrange
        let (window, content) = Self.window(height: 900)
        Self.button("title", CGRect(x: 40, y: 10, width: 150, height: 30), in: content)
        Self.button("star", CGRect(x: 10, y: 11, width: 28, height: 28), in: content)
        Self.button("glyph", CGRect(x: 200, y: 17, width: 13, height: 15), in: content)
        Self.button("transcript", CGRect(x: 100, y: 60, width: 400, height: 700), in: content)
        Self.button("pill", CGRect(x: 20, y: 700, width: 60, height: 24), in: content)

        // Act
        let stops = KeyViewLoop.stops(toolbar: [], regions: [], rest: content)
        window.close()

        // Assert
        #expect(Self.titles(stops) == ["star", "title", "glyph", "transcript", "pill"])
    }

    /// Parts come in their order, each with the stops under it that no other part claims: the composer's text view, a
    /// part nested in the composer's box, comes before the box's buttons though the formatting row sits above it, and
    /// the box's buttons after the card's own; a region named first comes first though it sits lower in the window.
    @Test func partsComeInTheirOrderAndANestedPartTakesItsStops() {
        // Arrange
        let (window, content) = Self.window()
        let card = Self.container(CGRect(x: 200, y: 0, width: 400, height: 400), in: content)
        Self.button("header", CGRect(x: 10, y: 10, width: 60, height: 24), in: card)
        let box = Self.container(CGRect(x: 0, y: 300, width: 400, height: 100), in: card)
        Self.button("bold", CGRect(x: 10, y: 0, width: 28, height: 28), in: box)
        let text = NSTextView(frame: CGRect(x: 10, y: 30, width: 300, height: 30))
        box.addSubview(text)
        Self.button("send", CGRect(x: 350, y: 64, width: 32, height: 28), in: box)
        let rail = Self.container(CGRect(x: 0, y: 100, width: 60, height: 300), in: content)
        Self.button("tile", CGRect(x: 10, y: 10, width: 36, height: 36), in: rail)

        // Act
        let stops = KeyViewLoop.stops(toolbar: [], regions: [[rail], [card, text, box]], rest: content)
        window.close()

        // Assert
        #expect(Self.titles(stops) == ["tile", "header", "text", "bold", "send"])
    }

    /// A hidden view and everything under it, a label, and the parts inside a control (a search field's buttons, a
    /// table's rows) are no stops; a selectable text field, a disabled control and a view that takes focus without
    /// being a control are, since Tab passes over the ones that cannot take focus now.
    @Test func hiddenViewsLabelsAndTheInsidesOfControlsAreNoStops() throws {
        // Arrange
        let (window, content) = Self.window()
        let hidden = Self.container(CGRect(x: 0, y: 0, width: 200, height: 40), in: content)
        Self.button("under hidden", CGRect(x: 0, y: 0, width: 60, height: 24), in: hidden)
        hidden.isHidden = true
        let label = NSTextField(labelWithString: "label")
        label.frame = CGRect(x: 0, y: 50, width: 60, height: 20)
        content.addSubview(label)
        let selectable = NSTextField(labelWithString: "selectable")
        selectable.isSelectable = true
        selectable.frame = CGRect(x: 0, y: 80, width: 80, height: 20)
        content.addSubview(selectable)
        let search = NSSearchField(frame: CGRect(x: 0, y: 110, width: 200, height: 24))
        content.addSubview(search)
        let disabled = Self.button("disabled", CGRect(x: 0, y: 150, width: 80, height: 24), in: content)
        disabled.isEnabled = false
        let focusable = FocusTaker(frame: CGRect(x: 0, y: 190, width: 80, height: 24))
        content.addSubview(focusable)
        Self.button("inside", CGRect(x: 0, y: 0, width: 40, height: 20), in: focusable)

        // Act
        let stops = KeyViewLoop.stops(toolbar: [], regions: [], rest: content)
        window.close()

        // Assert
        #expect(try stops.map(ObjectIdentifier.init) == [selectable, search, disabled, focusable, checked(0, of: focusable.subviews, "the focusable view's subviews")].map(ObjectIdentifier.init), "\(Self.titles(stops))")
    }

    /// The toolbar's views come first, then the regions, then every stop of the content view no part claims (a banner
    /// along the window's foot), so no control is left out of the loop.
    @Test func theToolbarComesFirstAndUnclaimedStopsLast() {
        // Arrange
        let (window, content) = Self.window()
        let band = Self.container(CGRect(x: 0, y: 0, width: 300, height: 40), in: NSView())
        Self.button("back", CGRect(x: 0, y: 0, width: 28, height: 28), in: band)
        Self.button("banner", CGRect(x: 0, y: 10, width: 200, height: 24), in: content)
        let list = Self.container(CGRect(x: 0, y: 60, width: 300, height: 300), in: content)
        Self.button("row", CGRect(x: 0, y: 0, width: 200, height: 24), in: list)

        // Act
        let stops = KeyViewLoop.stops(toolbar: [band], regions: [[list]], rest: content)
        window.close()

        // Assert
        #expect(Self.titles(stops) == ["back", "row", "banner"])
    }

    /// Linking closes the loop, the last stop leading back to the first; linking again without a stop clears that
    /// view's link, so it no longer leads into the loop, and the loop closes over the stops that remain.
    @Test func linkingClosesTheLoopAndLetsGoOfViewsThatLeftIt() {
        // Arrange
        let (window, content) = Self.window()
        let a = Self.button("a", CGRect(x: 0, y: 0, width: 40, height: 20), in: content)
        let b = Self.button("b", CGRect(x: 50, y: 0, width: 40, height: 20), in: content)
        let c = Self.button("c", CGRect(x: 100, y: 0, width: 40, height: 20), in: content)

        // Act
        KeyViewLoop.link([a, b, c], replacing: [])
        let first = [a, b, c].map { KeyViewLoop.next(after: $0) }
        KeyViewLoop.link([a, c], replacing: [a, b, c])
        let second = [a, b, c].map { KeyViewLoop.next(after: $0) }
        window.close()

        // Assert
        #expect(first.map { $0.map(ObjectIdentifier.init) } == [b, c, a].map { Optional(ObjectIdentifier($0)) })
        #expect(second[0] === c && second[1] == nil && second[2] === a)
    }

    /// A table in a scroll view is the stop, not the scroll view or its clip view; the link into it goes to its scroll
    /// view, which AppKit links on to the clip view and the table, and the table's own link goes on to the next stop, so
    /// the chain walks through the scroll view as AppKit's own loop does and stays closed.
    @Test func aScrollViewsDocumentIsEnteredThroughItsScrollView() throws {
        // Arrange
        let (window, content) = Self.window()
        let above = Self.button("above", CGRect(x: 10, y: 10, width: 60, height: 24), in: content)
        let scroll = NSScrollView(frame: CGRect(x: 0, y: 50, width: 300, height: 200))
        let table = NSTableView(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("column")))
        scroll.documentView = table
        content.addSubview(scroll)
        let below = Self.button("below", CGRect(x: 10, y: 300, width: 60, height: 24), in: content)

        // Act
        let chain = KeyViewLoop.chain(toolbar: [], regions: [], rest: content)
        KeyViewLoop.link(chain, replacing: [])
        var walked: [NSView] = [above]
        while let next = KeyViewLoop.next(after: try #require(walked.last)), next !== above, walked.count < 10 {
            walked.append(next)
        }
        window.close()

        // Assert
        #expect(chain.stops.map(ObjectIdentifier.init) == [above, table, below].map { ObjectIdentifier($0) })
        #expect(KeyViewLoop.next(after: above) === scroll)
        #expect(KeyViewLoop.next(after: table) === below)
        #expect(walked.contains { $0 === table } && walked.last === below, "\(walked.map { type(of: $0) })")
    }

    @Test(arguments: [false, true])
    func placingStopsWithinTheirPartMatchesWindowOrder(rightToLeft: Bool) {
        // Arrange
        let (window, content) = Self.window(rightToLeft: rightToLeft)
        let part = Self.container(CGRect(x: 30, y: 70, width: 350, height: 220), in: content)
        let nested = NSView(frame: CGRect(x: 30, y: 40, width: 300, height: 180))
        part.addSubview(nested)
        let buttons = [
            Self.button("last", CGRect(x: 110, y: 10, width: 60, height: 24), in: nested),
            Self.button("left", CGRect(x: 30, y: 80, width: 60, height: 24), in: part),
            Self.button("right", CGRect(x: 130, y: 118, width: 60, height: 24), in: nested),
            Self.button("first", CGRect(x: 155, y: 5, width: 60, height: 24), in: part),
        ]
        func order() -> [String] {
            Self.titles(KeyViewLoop.stops(toolbar: [], regions: [[part]], rest: content))
        }
        func fromWindow() -> [String] {
            Self.titles(KeyViewLoop.readingOrder(buttons, rightToLeft: rightToLeft))
        }

        // Act
        let plain = (order(), fromWindow())
        nested.bounds.origin = CGPoint(x: 3, y: 48)
        let moved = (order(), fromWindow())
        part.frameRotation = 70
        let rotated = (order(), fromWindow())
        window.close()

        // Assert
        #expect(plain.0 == (rightToLeft ? ["first", "right", "left", "last"] : ["first", "left", "right", "last"]))
        #expect(plain.0 == plain.1)
        #expect(moved.0 == moved.1)
        #expect(rotated.0 == rotated.1)
    }

    /// A single update can lay the window out for constraints, damage and display.
    /// An immediate Tab must still find a control added during any of those passes.
    @Test func repeatedLayoutsShareTheWalkButTabSeesANewControl() {
        // Arrange
        let window = ShellWindow(size: NSSize(width: 800, height: 600))
        window.isReleasedWhenClosed = false
        let content = Flipped(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        window.contentView = content
        let first = Self.button("first", CGRect(x: 0, y: 0, width: 70, height: 28), in: content)
        var walks = 0
        window.keyViewRegions = { walks += 1; return [] }
        window.layoutIfNeeded()
        let before = walks

        // Act
        let next = Self.button("second", CGRect(x: 90, y: 0, width: 70, height: 28), in: content)
        for _ in 0..<10 { window.layoutIfNeeded() }
        let afterLayouts = walks
        window.selectKeyView(following: first)
        let afterTab = walks
        let linked = KeyViewLoop.next(after: first)
        window.close()

        // Assert
        #expect(afterLayouts - before <= 1)
        #expect(afterTab > afterLayouts)
        #expect(linked === next)
    }

    @Test func scrollingDefersKeyViewWalksUntilNavigationOrTheEndOfTheGesture() {
        // Arrange
        let window = ShellWindow(size: NSSize(width: 800, height: 600))
        window.isReleasedWhenClosed = false
        let content = Flipped(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let scroll = NSScrollView(frame: content.bounds)
        window.contentView = content
        content.addSubview(scroll)
        let button = Self.button("next", CGRect(x: 0, y: 0, width: 70, height: 28), in: content)
        var walks = 0
        window.keyViewRegions = { walks += 1; return [[scroll]] }
        window.layoutIfNeeded()
        let before = walks

        // Act
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        for _ in 0..<10 { window.layoutIfNeeded() }
        let during = walks
        window.selectKeyView(following: button)
        let tab = walks
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        let after = walks
        window.close()

        // Assert
        #expect(before > 0 && during == before)
        #expect(tab > during && after > tab)
    }

    /// The shell window links its loop when it lays out, over the regions its controller names and then the rest of
    /// its content view, and recalculates it itself rather than through AppKit's own order.
    @Test func shellWindowLinksItsLoopWhenItLaysOut() {
        // Arrange
        let window = ShellWindow(size: NSSize(width: 800, height: 600))
        window.isReleasedWhenClosed = false
        let content = Flipped(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        window.contentView = content
        let lower = Self.container(CGRect(x: 0, y: 300, width: 800, height: 300), in: content)
        let late = Self.button("late", CGRect(x: 0, y: 0, width: 60, height: 24), in: lower)
        let early = Self.button("early", CGRect(x: 0, y: 10, width: 60, height: 24), in: content)
        window.keyViewRegions = { [[lower]] }

        // Act
        let before = KeyViewLoop.next(after: late)
        window.layoutIfNeeded()
        let after = (KeyViewLoop.next(after: late), KeyViewLoop.next(after: early))
        let automatic = window.autorecalculatesKeyViewLoop
        window.close()

        // Assert
        #expect(before == nil)
        #expect(after.0 === early && after.1 === late)
        #expect(!automatic)
    }
}

/// A view that takes keyboard focus without being a control, as the list header's scope button does.
final class FocusTaker: NSView {
    /// It takes focus.
    override var acceptsFirstResponder: Bool {
        true
    }
}
