import AppKit
import Testing

@testable import FabricUI

/// A menu card drawn as Slack's filter card (search's More): its rows closer to the card's edges, a checkbox row with
/// Slack's box where a symbol goes, and a row opening a picker with a submenu's arrow.
@MainActor
@Suite(.serialized)
struct MenuCardFiltersTests {
    /// A filter menu holding a checkbox row, ticked when `on`, and a picker row.
    static func filters(on: Bool) -> NSMenu {
        let menu = NSMenu()
        menu.identifier = MenuCard.filters
        menu.autoenablesItems = false
        let box = NSMenuItem(title: "In a thread", action: MenuCardSectionsTests.choose, keyEquivalent: "")
        box.state = on ? .on : .off
        MenuCard.makeCheckbox(box)
        let picker = NSMenuItem(title: "With people", action: MenuCardSectionsTests.choose, keyEquivalent: "")
        picker.identifier = MenuCard.picker
        picker.state = .on
        [box, picker].forEach(menu.addItem)
        return menu
    }

    /// Mistake: the filter card keeping the usual padding, a checkbox or picker row also drawing a trailing check, the
    /// picker row drawn without the arrow, or the box missing, unticked while on or ticked while off.
    @Test func checkboxAndPickerRowsDrawSlacksBoxAndArrowInTheFilterCard() throws {
        // Arrange
        let ticked = Self.filters(on: true)
        let unticked = Self.filters(on: false)
        let render = { (menu: NSMenu) throws -> (PixelGrid, CGRect) in
            let view = MenuCardView(menu: menu)
            view.frame = CGRect(origin: .zero, size: view.fittingSize)
            view.appearance = NSAppearance(named: .darkAqua)
            let row = try #require(view.rows.first)
            return (try PixelGrid(GalleryRenderer.bitmap(of: view)), row.frame)
        }
        let checked = try #require(FabricColor.resolved(.checkboxChecked, in: .dark).color.usingColorSpace(.sRGB))
        let edge = try #require(FabricColor.resolved(.checkboxEdge, in: .dark).color.usingColorSpace(.sRGB))
        let near = { (pixel: SRGBValue, colour: NSColor) in
            abs(pixel.red - colour.redComponent) < 0.06 && abs(pixel.green - colour.greenComponent) < 0.06 && abs(pixel.blue - colour.blueComponent) < 0.06
        }

        // Act
        let rows = MenuCardLayout.rows(of: ticked)
        let trailing = ticked.items.map(MenuCardLayout.trailing(of:))
        let (on, onRow) = try render(ticked)
        let (off, offRow) = try render(unticked)
        let boxInside = { (row: CGRect) in CGPoint(x: 24 + 3, y: row.midY - 3.5) }
        let boxEdge = { (row: CGRect) in CGPoint(x: 24.5, y: row.midY) }

        // Assert
        #expect(rows.first?.frame.minY == 8)
        #expect(MenuCardLayout.height(of: rows, padding: MenuCardLayout.padding(of: ticked)) == CGFloat(8 + 28 + 28 + 8))
        #expect(trailing.allSatisfy { $0 == nil }, "\(trailing)")
        #expect(ticked.items.map(MenuCard.showsArrow) == [false, true])
        #expect(near(on.colour(atPoint: boxInside(onRow)), checked), "the ticked box is not filled")
        #expect(near(off.colour(atPoint: boxEdge(offRow)), edge), "the unticked box has no edge")
        #expect(!near(off.colour(atPoint: boxInside(offRow)), checked), "the unticked box is filled")
    }
}
