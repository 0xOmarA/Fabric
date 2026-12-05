import AppKit
import FabricComponents
import Testing

/// C65's full main menu and long receipts submenu in the smallest app window.
struct MenuCardViewportGalleryTests {
    /// A 490 pt main menu still keeps both margins and reveals its keyboard selection.
    @Test func crowdedMainMenuRevealsItsKeyboardSelection() {
        // Arrange
        let window = CGRect(x: 0, y: 0, width: 760, height: 480)
        let desired = CGSize(width: 300, height: 490)
        let last = CGRect(x: 0, y: 450, width: 0, height: 28)

        // Act
        let size = MenuCardViewport.fittedSize(desired, in: window)
        let origin = MenuCardViewport.origin(CGPoint(x: 454, y: -18), size: size, in: window)
        let viewport = MenuCardViewport(bounds: CGRect(origin: .zero, size: size), listHeight: desired.height, pinnedStart: nil)
        let firstFrame = viewport.visible(last, offset: 0)
        let selected = viewport.visible(last, offset: viewport.offset(revealing: last, from: 0))

        // Assert
        #expect(CGRect(origin: origin, size: size) == CGRect(x: 452, y: 8, width: 300, height: 464))
        #expect(firstFrame.height == 14)
        #expect(selected == CGRect(x: 0, y: 436, width: 300, height: 28))
        #expect(!selected.contains(CGPoint(x: -1, y: 450)) && !selected.contains(CGPoint(x: 301, y: 450)))
    }

    /// The overflowing card and submenu both start below the 40 pt toolbar and keep their bottom margin.
    @Test(arguments: [true, false])
    func mainMenuAndReceiptsKeepTheirFirstRowBelowTheToolbar(flipped: Bool) {
        // Arrange
        let window = CGRect(x: 0, y: 0, width: 760, height: 480)
        let native = CGRect(x: 0, y: flipped ? 22 : 0, width: 760, height: 458)
        let toolbar = CGRect(x: 245, y: flipped ? 0 : 440, width: 400, height: 40)
        let first = CGRect(x: 0, y: 12, width: 0, height: 28)
        let all = CGRect(x: 0, y: 589, width: 0, height: 28)

        // Act
        let host = MenuCardViewport.placementBounds(in: window, contentLayout: native, toolbar: toolbar, flipped: flipped)
        let mainSize = MenuCardViewport.fittedSize(CGSize(width: 300, height: 490), in: host)
        let receiptsSize = MenuCardViewport.fittedSize(CGSize(width: 220, height: 629), in: host)
        let main = CGRect(origin: MenuCardViewport.origin(CGPoint(x: 410, y: -16), size: mainSize, in: host), size: mainSize)
        let nested = CGRect(origin: MenuCardViewport.origin(CGPoint(x: 170, y: 205), size: receiptsSize, in: host), size: receiptsSize)
        let receipts = MenuCardViewport(bounds: CGRect(origin: .zero, size: nested.size), listHeight: 629, pinnedStart: 572)
        let top = flipped ? host.minY : host.maxY
        let firstFrame = receipts.visible(first, offset: 0)
        let pinned = receipts.visible(all, offset: 200)

        // Assert
        #expect(top == (flipped ? 40 : 440))
        #expect(main.height == 424 && nested.height == 424)
        #expect(main.minY == (flipped ? 48 : 8) && nested.minY == main.minY)
        #expect(firstFrame.height == 28 && firstFrame.minY == 12)
        #expect(pinned == CGRect(x: 0, y: 384, width: 220, height: 28))
        #expect(pinned == receipts.visible(all, offset: 0))
    }

    /// A 463 pt card must move from y 475 to y 429 after its rows have arrived in a 900 pt window.
    @Test func growingMenuReappliesItsTrailingClearance() {
        // Arrange
        let window = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = CGSize(width: 452, height: 463)

        // Act
        let contained = MenuCardViewport.updatedOrigin(CGPoint(x: 930, y: 475), size: size, in: window, rowShiftFromTop: 0, flipped: true)
        let anchored = MenuCardViewport.updatedOrigin(CGPoint(x: 930, y: 300), size: size, in: window, rowShiftFromTop: 28, flipped: true)

        // Assert
        #expect(contained == CGPoint(x: 930, y: 429))
        #expect(anchored == CGPoint(x: 930, y: 272))
        #expect(CGRect(origin: contained, size: size).maxY == 892)
    }

    /// A long receipt name stays inside the window and Show All keeps the same target while names scroll.
    @Test func longReceiptMenuKeepsItsFinalActionPinned() {
        // Arrange
        let window = CGRect(x: 0, y: 0, width: 760, height: 480)
        let desired = CGSize(width: 870, height: 629)
        let lastReader = CGRect(x: 0, y: 544, width: 0, height: 28)
        let all = CGRect(x: 0, y: 589, width: 0, height: 28)

        // Act
        let size = MenuCardViewport.fittedSize(desired, in: window)
        let origin = MenuCardViewport.origin(CGPoint(x: -268, y: 200), size: size, in: window)
        let viewport = MenuCardViewport(bounds: CGRect(origin: .zero, size: size), listHeight: desired.height, pinnedStart: 572)
        let end = viewport.offset(revealing: lastReader, from: 0)

        // Assert
        #expect(CGRect(origin: origin, size: size) == window.insetBy(dx: 8, dy: 8))
        #expect(viewport.visible(lastReader, offset: 0).isNull)
        #expect(viewport.visible(lastReader, offset: end) == CGRect(x: 0, y: 379, width: 744, height: 28))
        #expect(viewport.visible(all, offset: 0) == CGRect(x: 0, y: 424, width: 744, height: 28))
        #expect(viewport.visible(all, offset: end) == viewport.visible(all, offset: 0))
    }

    /// A card opens down from its control's top where it fits, flips up to its control's bottom where it does not, and
    /// takes the whole room under the title bar when it fits on neither side (the lead's decision of 2026-11-24), in
    /// flipped and unflipped hosts alike. Each control is 28 pt tall, `fromTop` points below the host's top; the card's
    /// top edge is measured from the host's top. Flipped up, a 200 pt card under a control whose bottom is 380 + 28 below
    /// the top starts at 208 (one literal: a sum of literals compared unequal under Swift 6.4).
    @Test(arguments: [true, false])
    func aCardOpensDownFlipsUpOrTakesTheRoom(flipped: Bool) {
        // Arrange
        let host = CGRect(x: 0, y: 0, width: 620, height: 432)
        let edges = { (fromTop: CGFloat) -> (top: CGFloat, bottom: CGFloat) in
            flipped ? (fromTop, fromTop + 28) : (host.maxY - fromTop, host.maxY - fromTop - 28)
        }
        let topOf = { (y: CGFloat, height: CGFloat) -> CGFloat in flipped ? y - host.minY : host.maxY - y - height }

        // Act
        let high = edges(40)
        let low = edges(380)
        let down = topOf(MenuCardViewport.openingY(downFrom: high.top, upTo: high.bottom, height: 200, in: host, flipped: flipped), 200)
        let up = topOf(MenuCardViewport.openingY(downFrom: low.top, upTo: low.bottom, height: 200, in: host, flipped: flipped), 200)
        let tall = topOf(MenuCardViewport.openingY(downFrom: high.top, upTo: high.bottom, height: 416, in: host, flipped: flipped), 416)

        // Assert
        #expect(down == 40)
        #expect(up == 208)
        #expect(tall == MenuCardViewport.margin)
    }

    /// A card that opens up first, as the message box's Paragraph menu does, ends at its control's top where it fits
    /// above and opens down from the control's bottom where it does not, in flipped and unflipped hosts alike: a 136 pt
    /// card over a control 380 pt below the host's top starts at 244, and one over a control 40 pt below it starts under
    /// the control, at 68.
    @Test(arguments: [true, false])
    func anUpFirstCardOpensUpOrFallsBelow(flipped: Bool) {
        // Arrange
        let host = CGRect(x: 0, y: 0, width: 620, height: 432)
        let edges = { (fromTop: CGFloat) -> (top: CGFloat, bottom: CGFloat) in
            flipped ? (fromTop, fromTop + 28) : (host.maxY - fromTop, host.maxY - fromTop - 28)
        }
        let topOf = { (y: CGFloat, height: CGFloat) -> CGFloat in flipped ? y - host.minY : host.maxY - y - height }

        // Act
        let low = edges(380)
        let high = edges(40)
        let up = topOf(MenuCardViewport.openingY(upTo: low.top, downFrom: low.bottom, height: 136, in: host, flipped: flipped), 136)
        let down = topOf(MenuCardViewport.openingY(upTo: high.top, downFrom: high.bottom, height: 136, in: host, flipped: flipped), 136)

        // Assert
        #expect(up == 244)
        #expect(down == 68)
    }

    /// A card that cannot show all its rows ends its visible list between two rows, and its knob runs from the top of
    /// the list to the bottom as it scrolls; a card that fits keeps its own height and has no knob; scrolled to its end,
    /// a list whose overflow falls inside a row stops at that row's top, so the top edge falls between rows too. With a
    /// pinned 57, the last whole row ends at 348 (405 in all); an overflow of 216 stops at the row top 12 + 28 × 8 = 236.
    @Test func aScrollingCardEndsBetweenRowsAndHasAKnob() {
        // Arrange
        let bottoms: [CGFloat] = stride(from: 40, through: 600, by: 28).map { CGFloat($0) }

        // Act
        let snapped = MenuCardViewport.snappedHeight(410, natural: 612, rowBottoms: bottoms, pinnedHeight: 0)
        let pinned = MenuCardViewport.snappedHeight(410, natural: 612, rowBottoms: bottoms, pinnedHeight: 57)
        let fits = MenuCardViewport.snappedHeight(410, natural: 300, rowBottoms: bottoms, pinnedHeight: 0)
        let viewport = MenuCardViewport(bounds: CGRect(x: 0, y: 0, width: 300, height: snapped), listHeight: 612, pinnedStart: nil)
        let first = viewport.scrollerKnob(at: 0, width: 4, inset: 4)
        let last = viewport.scrollerKnob(at: viewport.offset(.greatestFiniteMagnitude), width: 4, inset: 4)
        let short = MenuCardViewport(bounds: CGRect(x: 0, y: 0, width: 300, height: 300), listHeight: 300, pinnedStart: nil)
        let tops: [CGFloat] = stride(from: 12, through: 600, by: 28).map { CGFloat($0) }
        let ending = MenuCardViewport(bounds: CGRect(x: 0, y: 0, width: 300, height: 404), listHeight: 620, pinnedStart: nil, rowTops: tops)
        let furthest = ending.offset(.greatestFiniteMagnitude)

        // Assert
        #expect(snapped == 404)
        #expect(pinned == 405)
        #expect(fits == 300)
        #expect(first?.minY == 4 && (last?.maxY ?? 0) == snapped - 4)
        #expect(viewport.hasMoreBelow(at: 0) && !viewport.hasMoreAbove(at: 0))
        #expect(short.scrollerKnob(at: 0, width: 4, inset: 4) == nil && !short.scrolls)
        #expect(furthest == 236)
        #expect(ending.hasMoreAbove(at: furthest) && !ending.hasMoreBelow(at: furthest))
    }

    /// A submenu shown in place keeps its Back row and separator at the card's top while its rows scroll (the lead's
    /// decision of 2026-11-24): the Back row (6 to 34) and the separator (34 to 43) are drawn in the same place at every
    /// offset, the scrolling area starts under them, and the furthest scroll lands on a row top under the head: the
    /// overflow is 216, so the first row top at least 216 + 43 is 43 + 28 × 8 = 267, a scroll of 224.
    @Test func aPinnedBackRowNeverScrolls() {
        // Arrange
        let back = CGRect(x: 0, y: 6, width: 300, height: 28)
        let tops: [CGFloat] = [6, 34] + stride(from: 43, through: 600, by: 28).map { CGFloat($0) }
        let viewport = MenuCardViewport(
            bounds: CGRect(x: 0, y: 0, width: 300, height: 404), listHeight: 620, pinnedStart: nil, pinnedHead: 43, rowTops: tops)
        let firstReader = CGRect(x: 0, y: 43, width: 300, height: 28)

        // Act
        let furthest = viewport.offset(.greatestFiniteMagnitude)
        let backAtStart = viewport.visible(back, offset: 0)
        let backAtEnd = viewport.visible(back, offset: furthest)
        let readerAtEnd = viewport.visible(firstReader, offset: furthest)
        let revealed = viewport.offset(revealing: firstReader, from: furthest)

        // Assert
        #expect(viewport.listClip.minY == 43)
        #expect(furthest == 224)
        #expect(backAtStart == back && backAtEnd == back)
        #expect(readerAtEnd.isEmpty)
        #expect(revealed == 0)
        #expect(viewport.hasMoreAbove(at: furthest) && !viewport.hasMoreBelow(at: furthest))
    }

    /// Revealing the last row (the keyboard reaching the menu's end) scrolls to the list's end, so the fade that says more
    /// rows lie below is gone and does not wash over that row (N28F-3: "Seen by 2" turned from blue to white under it).
    /// Five 30 pt rows with 10 pt of padding under them, in a 100 pt card.
    /// Mistake: the reveal stopping the bottom padding short of the end, still drawing the fade.
    @Test func revealingTheLastRowEndsTheListWithoutAFade() {
        // Arrange
        let tops: [CGFloat] = [0, 30, 60, 90, 120]
        let viewport = MenuCardViewport(bounds: CGRect(x: 0, y: 0, width: 200, height: 100), listHeight: 160, pinnedStart: nil, rowTops: tops)
        let last = CGRect(x: 0, y: 120, width: 200, height: 30)

        // Act
        let offset = viewport.offset(revealing: last, from: 0)

        // Assert
        #expect(viewport.visible(last, offset: offset).height == last.height, "the last row whole at \(offset)")
        #expect(!viewport.hasMoreBelow(at: offset), "a fade below at the list's end, offset \(offset)")
    }
}
