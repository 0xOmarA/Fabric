import AppKit
import FabricComponents
import Testing

@testable import FabricUI

/// A menu of tiles as Slack draws its Create menu (the reference Slack, 2026-12-05): a 360 pt card with a 44 pt heading,
/// 56 pt rows with round tiles and 1 pt separators and no padding, a lit row under a faint wash with its tile's colours
/// traded, and the card beside the rail's + raised just enough to end 10 pt above the window's bottom.
@MainActor
@Suite(.serialized)
struct MenuCardTilesTests {
    /// An action of no standard command, so macOS gives its items no symbol of their own.
    static let choose = Selector(("chooseSampleTile:"))

    /// A tile row titled `title` with `line` under it, in `tile`'s colours, showing `glyph`.
    static func row(_ title: String, line: String?, tile: MenuCardTile, glyph: NSImage) -> MenuCardTileItem {
        let item = MenuCardTileItem(title: title, action: choose, keyEquivalent: "")
        item.subtitle = line
        item.tile = tile
        item.image = glyph
        return item
    }

    /// Fabric's Create menu in miniature: the heading, Message, Group or room and Space, a separator and Browse public
    /// rooms, all enabled.
    static func menu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.identifier = MenuCard.tiles
        menu.addItem(MenuCard.headingItem("Create"))
        menu.addItem(row("Message", line: "Start a conversation in a DM", tile: .message, glyph: SlackGlyph.compose.image(label: "")))
        menu.addItem(row("Group or room", line: "Start a conversation around a topic", tile: .room, glyph: SlackGlyph.hash.image(label: "")))
        menu.addItem(row("Space", line: "Gather groups and rooms around a team", tile: .space, glyph: CreateMenuSymbols.image(.grid)))
        menu.addItem(.separator())
        menu.addItem(row("Browse public rooms", line: nil, tile: .plain, glyph: CreateMenuSymbols.image(.globe)))
        return menu
    }

    /// Whether `colour` is `expected` within two levels of 255 in each channel.
    static func near(_ colour: SRGBValue, _ expected: SRGBValue) -> Bool {
        abs(colour.red - expected.red) <= 2 / 255 && abs(colour.green - expected.green) <= 2 / 255 && abs(colour.blue - expected.blue) <= 2 / 255
    }

    /// The heading's row is 44 pt at the card's top, each tile row 56 pt and the separator its 1 pt line, with nothing
    /// above the heading or below the last row; the card is 360 pt wide and its titles start 68 pt in.
    @Test func aMenuOfTilesIsLaidOutAsSlacksCreateMenu() {
        // Arrange
        let menu = Self.menu()

        // Act
        let rows = MenuCardLayout.rows(of: menu).map(\.frame)
        let view = MenuCardView(menu: menu)

        // Assert
        #expect(rows.map(\.minY) == [0, 44, 100, 156, 212, 213], "\(rows)")
        #expect(rows.map(\.height) == [44, 56, 56, 56, 1, 56], "\(rows)")
        #expect(view.fittingSize == NSSize(width: 360, height: 269), "\(view.fittingSize)")
        #expect(MenuCardLayout.titleInset(of: menu) == 68)
    }

    /// In dark, a lit row lies under Slack's wash and its tile trades fill and glyph (Message's circle in its glyph's
    /// aubergine), while the next row's tile keeps its grey; a plain row has no circle until it is lit, then one in the
    /// titles' ink.
    @Test func aLitRowTradesItsTilesColoursUnderTheWash() throws {
        // Arrange
        let view = MenuCardView(menu: Self.menu())
        view.frame = CGRect(origin: .zero, size: view.fittingSize)
        view.appearance = NSAppearance(named: .darkAqua)
        let fill = FabricColor.resolved(.menuCardFill, in: .dark)

        // Act
        view.highlight(1, opening: false)
        let message = try PixelGrid(GalleryRenderer.bitmap(of: view))
        view.highlight(5, opening: false)
        let browse = try PixelGrid(GalleryRenderer.bitmap(of: view))

        // Assert
        let washed = FabricColor.resolved(.createMenuWash, in: .dark).over(fill)
        #expect(Self.near(message.colour(atPoint: CGPoint(x: 300, y: 48)), washed), "\(message.colour(atPoint: CGPoint(x: 300, y: 48)))")
        #expect(Self.near(message.colour(atPoint: CGPoint(x: 21, y: 71)), FabricColor.resolved(.createTileMessageGlyph, in: .dark)))
        #expect(Self.near(message.colour(atPoint: CGPoint(x: 300, y: 104)), fill))
        #expect(Self.near(message.colour(atPoint: CGPoint(x: 21, y: 127)), FabricColor.resolved(.createTileRoom, in: .dark)))
        #expect(Self.near(message.colour(atPoint: CGPoint(x: 21, y: 240)), fill), "a plain glyph drew a circle at rest")
        #expect(Self.near(browse.colour(atPoint: CGPoint(x: 21, y: 240)), FabricColor.resolved(.createMenuText, in: .dark)))
        #expect(Self.near(browse.colour(atPoint: CGPoint(x: 21, y: 71)), FabricColor.resolved(.createTileMessage, in: .dark)))
    }

    /// Beside the rail's +, the card stands 15 pt clear of it with its top at the +'s top where it fits below, and
    /// rises only far enough to end 10 pt above the window's bottom where it does not.
    @Test func theCreateMenuOpensBesideTheRailAsSlacksDoes() throws {
        // Arrange
        let high = MenuCardSectionsTests.window(anchor: CGRect(x: 17, y: 500, width: 36, height: 36))
        let low = MenuCardSectionsTests.window(anchor: CGRect(x: 17, y: 120, width: 36, height: 36))

        // Act
        let fits = try #require(MenuCard.show(Self.menu(), from: high.anchor, placement: .besideRail)).view.frame
        MenuCard.showing(in: high.window)?.close(.cancelled)
        let rises = try #require(MenuCard.show(Self.menu(), from: low.anchor, placement: .besideRail)).view.frame
        MenuCard.showing(in: low.window)?.close(.cancelled)
        high.window.close()
        low.window.close()

        // Assert
        #expect(fits.minX == 68 && fits.maxY == 536, "\(fits)")
        #expect(rises.minX == 68 && rises.minY == 10 && rises.height == 269, "\(rises)")
    }

    /// Each glyph of the Create menu is 16 pt of ink, as Slack's hash.
    @Test func theTileGlyphsAreSixteenPoints() throws {
        // Arrange
        let glyphs = [SlackGlyph.hash.image(label: "")] + CreateMenuSymbols.Symbol.allCases.map(CreateMenuSymbols.image)

        // Act
        let inks = try glyphs.map { try #require(SymbolInk.bounds(of: $0)) }

        // Assert
        #expect(inks.allSatisfy { abs($0.width - 16) <= 0.5 && abs($0.height - 16) <= 0.5 }, "\(inks)")
    }
}
