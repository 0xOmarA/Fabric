package import AppKit
internal import FabricComponents

/// The colours of a tile in a menu of tiles (`MenuCard.tiles`), as roles, so the card resolves them in its own
/// appearance: the circle and the glyph at rest and while the row is lit. Slack's tiles trade the two when lit, and its
/// plain Invite people glyph gains a circle in its own colour (the reference Slack's Create menu, 2026-12-05).
nonisolated package struct MenuCardTile: Sendable, Hashable {
    /// The circle at rest; nil for a plain glyph.
    package let fill: ColourRole?
    /// The glyph at rest.
    package let glyph: ColourRole
    /// The circle while the row is lit.
    package let litFill: ColourRole
    /// The glyph while the row is lit.
    package let litGlyph: ColourRole

    /// Message's aubergine tile.
    package static let message = MenuCardTile(fill: .createTileMessage, glyph: .createTileMessageGlyph, litFill: .createTileMessageGlyph, litGlyph: .createTileMessage)
    /// Group or room's grey tile, Slack's Channel tile.
    package static let room = MenuCardTile(fill: .createTileRoom, glyph: .createTileRoomGlyph, litFill: .createTileRoomGlyph, litGlyph: .createTileRoom)
    /// Space's jade tile, the colour of Slack's third tile.
    package static let space = MenuCardTile(fill: .createTileSpace, glyph: .createTileSpaceGlyph, litFill: .createTileSpaceGlyph, litGlyph: .createTileSpace)
    /// A plain glyph in the titles' ink, as Slack's Invite people, on a circle of that ink while lit.
    package static let plain = MenuCardTile(fill: nil, glyph: .createMenuText, litFill: .createMenuText, litGlyph: .createTilePlainLitGlyph)

    /// The tile in the current appearance.
    @MainActor
    func resolved() -> AppKitMenuCardTiles.Tile {
        AppKitMenuCardTiles.Tile(
            fill: fill.map { FabricColor.color($0) }, glyph: FabricColor.color(glyph), litFill: FabricColor.color(litFill), litGlyph: FabricColor.color(litGlyph))
    }
}

/// An item of a menu of tiles (`MenuCard.tiles`), its image shown in a round tile of its colours, as Slack's Create
/// menu shows Message and Channel.
///
/// ```swift
/// let item = MenuCardTileItem(title: "Message", action: action, keyEquivalent: "n")
/// item.tile = .message
/// ```
nonisolated package final class MenuCardTileItem: NSMenuItem {
    /// The tile's colours.
    @MainActor package var tile: MenuCardTile = .plain
}
