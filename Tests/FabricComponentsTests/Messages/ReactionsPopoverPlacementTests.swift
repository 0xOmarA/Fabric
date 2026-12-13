import AppKit
import FabricComponents
import Testing

/// C-415: the View reactions popover stays inside its window, whatever size the window takes while it shows.
@MainActor
struct ReactionsPopoverPlacementTests {
    /// The critic's case: a 413 pt list under pills halfway down a 760 × 480 pt window is cut to the room below or
    /// moves above, and never hangs past the window's bottom edge.
    @Test(arguments: [false, true])
    func aTallListInAShrunkenWindowStaysInside(flipped: Bool) throws {
        // Arrange
        let area = CGRect(x: 0, y: 0, width: 760, height: 440)
        let anchor = CGRect(x: 320, y: flipped ? 230 : 440 - 230 - 22, width: 120, height: 22)

        // Act
        let fit = try #require(ReactionsPopoverPlacement.fit(natural: 413, minimum: 92, anchor: anchor, in: area, flipped: flipped))
        let reserve = ReactionsPopoverPlacement.gap + MenuCardViewport.margin
        let room = fit.side == .below
            ? (flipped ? area.maxY - anchor.maxY : anchor.minY - area.minY)
            : (flipped ? anchor.minY - area.minY : area.maxY - anchor.maxY)

        // Assert
        #expect(fit.side == .above)
        #expect(fit.height < 413 && fit.height + reserve <= room)
    }

    /// A list that fits below its opener keeps that side and its natural height.
    @Test func aListWithRoomBelowKeepsItsHeight() throws {
        // Arrange
        let area = CGRect(x: 0, y: 0, width: 1280, height: 760)
        let anchor = CGRect(x: 400, y: 120, width: 120, height: 22)

        // Act
        let fit = try #require(ReactionsPopoverPlacement.fit(natural: 413, minimum: 92, anchor: anchor, in: area, flipped: true))

        // Assert
        #expect(fit == ReactionsPopoverPlacement.Fit(side: .below, height: 413))
    }

    /// Leading alignment follows the reading direction, even when the pane is offset within the window.
    @Test(arguments: [false, true], [false, true])
    func alignsWithThePillsAndStaysInsideThePane(flipped: Bool, rtl: Bool) throws {
        // Arrange
        let area = CGRect(x: 316, y: 76, width: 800, height: 610)
        let anchor = CGRect(x: 680, y: 313, width: 95, height: 22)
        let size = CGSize(width: 300, height: 162)

        // Act
        let rect = try #require(ReactionsPopoverPlacement.frame(
            size: size, minimum: 92, anchor: anchor, in: area, flipped: flipped, rightToLeft: rtl))

        // Assert
        #expect(rtl ? rect.maxX == anchor.maxX : rect.minX == anchor.minX)
        #expect(flipped ? rect.minY == anchor.maxY + 4 : rect.maxY == anchor.minY - 4)
        let edge = anchor.offsetBy(dx: rtl ? -360 : 330, dy: flipped ? 300 : -225)
        let adjusted = try #require(ReactionsPopoverPlacement.frame(
            size: size, minimum: 92, anchor: edge, in: area, flipped: flipped, rightToLeft: rtl))
        #expect(area.insetBy(dx: MenuCardViewport.margin, dy: MenuCardViewport.margin).contains(adjusted))
        #expect(flipped ? adjusted.maxY == edge.minY - 4 : adjusted.minY == edge.maxY + 4)
    }

    /// Without room for the title and two rows on either side, or with the opener scrolled away, nothing is shown.
    @Test func noRoomOrNoOpenerClosesTheList() {
        // Arrange
        let area = CGRect(x: 0, y: 0, width: 760, height: 150)
        let middle = CGRect(x: 320, y: 64, width: 120, height: 22)
        let away = CGRect(x: 320, y: 900, width: 120, height: 22)

        // Act
        let squeezed = ReactionsPopoverPlacement.fit(natural: 413, minimum: 92, anchor: middle, in: area, flipped: true)
        let scrolledAway = ReactionsPopoverPlacement.fit(natural: 413, minimum: 92, anchor: away, in: area, flipped: true)

        // Assert
        #expect(squeezed == nil && scrolledAway == nil)
    }

    /// The presenter's limit shortens the list and its scrolling viewport; lifting it restores the natural height.
    @Test func theHeightLimitShortensTheListAndItsViewport() throws {
        // Arrange
        let variant = CompactListRowVariant.reaction(scroller: 15)
        let list = ReactionsPopoverView(
            title: "Reactions", font: .systemFont(ofSize: 13.5, weight: .semibold), ink: .labelColor,
            variant: variant, loadingLabel: "Loading") { _ in .secondaryLabelColor }
        let rows = (0..<14).map { index in
            let row = CompactListRowView(variant: variant, spoken: "Person \(index)")
            row.title.stringValue = "Person \(index)"
            return ReactionsPopoverView.Row(view: row, startsGroup: index == 0)
        }
        var reported: [CGSize] = []
        list.sizeChanged = { reported.append($0) }
        _ = list.show(rows)
        let scroll = try #require(list.subviews.compactMap { $0 as? NSScrollView }.first)

        // Act
        list.heightLimit = 150
        let limited = (frame: list.frame.height, viewport: scroll.frame.height)
        list.heightLimit = .greatestFiniteMagnitude

        // Assert
        #expect(list.naturalHeight > 150 && list.minimumHeight == ReactionsPopoverView.titleHeight + 2 * variant.height)
        #expect(limited.frame == 150 && limited.viewport == 150 - ReactionsPopoverView.titleHeight)
        #expect(list.frame.height == list.naturalHeight)
        #expect(reported.suffix(2).map(\.height) == [150, list.naturalHeight])
    }
}
