import AppKit
import FabricCore
import FabricStrings
import FabricUI
import Testing

/// The rail tiles answer the pointer and the keyboard as DESIGN.md C31 and 3.32.5 say (hover audit batch B4): each kind's
/// hover and pressed look, the account tile's and own avatar's ring while hovered or while their menu shows, the +
/// turning into a close mark while its menu shows (at once under Reduce Motion), the pointing hand over every enabled
/// tile, and a 2 pt `railGlyph` focus ring along the tile's shape in place of the system's. The tiles stand alone in the
/// dark appearance: a hover is told to the tile as its `PointerHover` tells it, a press as AppKit's highlight of its cell.
@MainActor
@Suite(.serialized)
struct RailTilePointerTests {
    /// A tile of `kind` in the dark appearance, laid out at its side.
    static func tile(_ kind: RailTileKind) -> RailTileButton {
        let tile = RailTileButton(kind: kind)
        tile.appearance = NSAppearance(named: .darkAqua)
        tile.layoutSubtreeIfNeeded()
        tile.layout()
        return tile
    }

    /// `role`'s value in the dark appearance.
    static func dark(_ role: ThemeColourRole) -> SRGBValue {
        FabricColor.resolved(role, in: .dark)
    }

    /// Whether `colour` is `role`'s dark value.
    static func shows(_ colour: CGColor?, _ role: ThemeColourRole) -> Bool {
        ShellIncreaseContrastTests.same(ShellIncreaseContrastTests.value(of: colour), dark(role))
    }

    /// A tab tile: no fill at rest, `railTileHover` hovered and pressed (a press never draws the chosen square: what is
    /// chosen changes with the content, DECISIONS.md, Motion), `railTileSelected` chosen, the chosen fill kept under the
    /// pointer.
    @Test func aTabTileFillsOnHoverAndPressAsC31sTableSays() {
        // Arrange
        let tile = Self.tile(.tab(.home))

        // Act
        let rest = tile.layer?.backgroundColor
        tile.pointerHoverChanged(true)
        let hovered = tile.layer?.backgroundColor
        tile.cell?.isHighlighted = true
        let pressed = tile.layer?.backgroundColor
        tile.cell?.isHighlighted = false
        tile.pointerHoverChanged(false)
        tile.isChosen = true
        tile.pointerHoverChanged(true)
        let chosenHovered = tile.layer?.backgroundColor

        // Assert
        #expect(rest == nil)
        #expect(Self.shows(hovered, .railTileHover))
        #expect(Self.shows(pressed, .railTileHover))
        #expect(Self.shows(chosenHovered, .railTileSelected))
    }

    /// A press ended the way AppKit's click tracking ends it, past the cell's setter (`highlight(_:withFrame:in:)`),
    /// after it began by the setter as a real click's press does (`NSButton.highlight(_:)`): the tile drops its pressed
    /// look. Row K13 (2026-11-17) saw every tab tile clicked once keep `railTileSelected` in the real window, two and
    /// three tiles drawn chosen at once, because the cell heard only the setter.
    @Test(arguments: [RailTab.home, .directMessages])
    func aPressAppKitEndsPastTheSetterLeavesNoPressedFill(_ tab: RailTab) throws {
        // Arrange
        let tile = Self.tile(.tab(tab))
        let space = Self.tile(.space(try RoomId("!design:example.org")))

        // Act
        tile.highlight(true)
        space.highlight(true)
        let pressed = (tile.layer?.backgroundColor, space.coverFill)
        tile.cell?.highlight(false, withFrame: tile.bounds, in: tile)
        space.cell?.highlight(false, withFrame: space.bounds, in: space)

        // Assert
        #expect(Self.shows(pressed.0, .railTileHover))
        #expect(Self.shows(pressed.1, .railTileHover))
        #expect(tile.layer?.backgroundColor == nil)
        #expect(!tile.drawsChosen)
        #expect(space.coverFill == nil)
    }

    /// The account tile and the own avatar: the 2 pt `railTileHover` ring while hovered and while their menu shows,
    /// none otherwise.
    @Test(arguments: [RailTileKind.account, .profile])
    func theAccountTileAndOwnAvatarRingWhileHoveredOrTheirMenuShows(_ kind: RailTileKind) {
        // Arrange
        let tile = Self.tile(kind)

        // Act
        let rest = tile.ringStroke
        tile.pointerHoverChanged(true)
        let hovered = tile.ringStroke
        tile.pointerHoverChanged(false)
        tile.isMenuOpen = true
        let menuOpen = tile.ringStroke
        tile.isMenuOpen = false
        let closed = tile.ringStroke

        // Assert
        #expect(rest == nil)
        #expect(Self.shows(hovered, .railTileHover))
        #expect(Self.shows(menuOpen, .railTileHover))
        #expect(closed == nil)
    }

    /// A space tile shows its tooltip alone on hover and `railTileHover` over the tile while pressed.
    @Test func aSpaceTileCoversOnlyWhilePressed() throws {
        // Arrange
        let tile = Self.tile(.space(try RoomId("!design:example.org")))

        // Act
        tile.pointerHoverChanged(true)
        let hovered = tile.coverFill
        tile.cell?.isHighlighted = true
        let pressed = tile.coverFill
        tile.cell?.isHighlighted = false
        let released = tile.coverFill

        // Assert
        #expect(hovered == nil)
        #expect(Self.shows(pressed, .railTileHover))
        #expect(released == nil)
    }

    /// The + circle: `railTileHover` over it while hovered; while its menu shows the plus turns 45 degrees over `quick`
    /// into a close mark, and back once the menu closes.
    @Test func thePlusCoversOnHoverAndTurnsIntoACloseMarkWhileItsMenuShows() {
        // Arrange
        let tile = Self.tile(.create)

        // Act
        let rest = (tile.coverFill, tile.plusAngle)
        tile.pointerHoverChanged(true)
        let hovered = tile.coverFill
        tile.isMenuOpen = true
        let open = (tile.plusAngle, tile.plusTurn?.duration)
        tile.isMenuOpen = false
        let closed = (tile.plusAngle, tile.plusTurn?.duration)

        // Assert
        #expect(rest.0 == nil)
        #expect(rest.1 == 0)
        #expect(Self.shows(hovered, .railTileHover))
        #expect(abs(abs(open.0) - .pi / 4) < 0.0001)
        #expect(open.1 == MotionToken.quick.seconds)
        #expect(abs(closed.0) < 0.0001)
        #expect(closed.1 == MotionToken.quick.seconds)
    }

    /// Under Reduce Motion the plus becomes the close mark at once: the same angle, no turn.
    @Test func underReduceMotionThePlusBecomesTheCloseMarkWithoutTurning() {
        // Arrange
        let tile = Self.tile(.create)
        tile.motion = .reduced

        // Act
        tile.isMenuOpen = true
        let open = (tile.plusAngle, tile.plusTurn)

        // Assert
        #expect(abs(abs(open.0) - .pi / 4) < 0.0001)
        #expect(open.1 == nil)
    }

    /// Every enabled tile shows the pointing hand over it (`KeyStopButton`'s `PointerHand`); a disabled tile keeps the
    /// arrow and is never hovered.
    @Test(arguments: [RailTileKind.tab(.mentions), .account, .create, .profile])
    func everyEnabledTileShowsTheHandOverIt(_ kind: RailTileKind) {
        // Arrange
        let tile = Self.tile(kind)
        let disabled = Self.tile(kind)
        disabled.isEnabled = false
        let middle = CGPoint(x: tile.bounds.midX, y: tile.bounds.midY)

        // Act
        let shape = tile.pointerHand.shape(at: middle)
        let disabledShape = disabled.pointerHand.shape(at: middle)
        disabled.pointerHoverChanged(true)

        // Assert
        #expect(shape == .pointingHand)
        #expect(disabledShape == .arrow)
        #expect(!disabled.isHovered)
    }

    /// The keyboard focus ring: 2 pt in `railGlyph` along the tile's shape, its inner edge 2 pt outside the tile, shown
    /// only while the tile holds keyboard focus; AppKit's own ring is off.
    @Test(arguments: [RailTileKind.tab(.home), .account, .create, .profile])
    func theFocusRingIsTheRailGlyphAlongTheTilesShape(_ kind: RailTileKind) {
        // Arrange
        let tile = Self.tile(kind)

        // Act
        let rest = tile.drawnFocusRing
        tile.keyboardFocusChanged(true)
        let focused = tile.drawnFocusRing
        tile.keyboardFocusChanged(false)
        let unfocused = tile.drawnFocusRing

        // Assert
        #expect(rest == nil)
        #expect(Self.shows(focused?.colour, .railGlyph))
        #expect(focused?.bounds == tile.bounds.insetBy(dx: -4, dy: -4))
        #expect(unfocused == nil)
        #expect(tile.focusRingType == .none)
    }

    /// A locked account (3.20.6, C-130): the disabled Mentions tab and space tiles show no count pill or dot and do not
    /// read a count, and the stored counts come back unchanged when the lock lifts.
    @Test func aLockedAccountsTilesHideAndSpeakNoCountUntilTheLockLifts() throws {
        // Arrange
        let rail = RailView()
        let mentions = try #require(rail.mentionsTile)
        mentions.tabCount = 1
        let space = Self.tile(.space(try RoomId("!space:example.org")))
        space.show(space: try RoomId("!space:example.org"), name: "Design", label: "Design", locale: Locale(identifier: "en_US_POSIX"))
        space.spaceMark = .mentions(2)
        let quiet = Self.tile(.space(try RoomId("!quiet:example.org")))
        quiet.show(space: try RoomId("!quiet:example.org"), name: "Quiet", label: "Quiet", locale: Locale(identifier: "en_US_POSIX"))
        quiet.spaceMark = .dot

        // Act
        rail.isLocked = true
        space.hidesMarks = true
        quiet.hidesMarks = true
        let locked = (mentions.markCount, mentions.accessibilityLabel(), space.markCount, space.accessibilityLabel(), quiet.markDotFrame, quiet.accessibilityLabel())
        rail.isLocked = false
        space.hidesMarks = false
        quiet.hidesMarks = false
        let unlocked = (mentions.markCount, space.markCount, quiet.markDotFrame)

        // Assert
        #expect(locked.0 == nil && locked.1 == RailTab.mentions.label)
        #expect(locked.2 == nil && locked.3 == "Design")
        #expect(locked.4 == nil && locked.5 == "Quiet")
        #expect(unlocked.0 == 1 && unlocked.1 == 2 && unlocked.2 != nil)
        #expect(mentions.accessibilityLabel() != RailTab.mentions.label)
    }

    /// Every rail tile Slack names on hover carries its tooltip, shown after the rail as Slack's: a space tile the space's
    /// name, the + "Create new"; the account tile carries none, Slack's switcher card standing for it, nor do the tabs,
    /// their names being under them.
    @Test func railTilesCarrySlacksTooltipsAfterTheRail() throws {
        // Arrange
        let rail = RailView()
        let space = Self.tile(.space(try RoomId("!space:example.org")))

        // Act
        rail.accountTile.show(account: RailAccount(user: "@me:example.org", server: "example.org", displayName: "Me", locale: Locale(identifier: "en_US_POSIX")))
        space.show(space: try RoomId("!space:example.org"), name: "Design", label: "Design, 1 mention", locale: Locale(identifier: "en_US_POSIX"))

        // Assert
        #expect(rail.accountTile.slackTooltip == nil)
        #expect(space.slackTooltip?.title == "Design")
        #expect(rail.createTile.slackTooltip?.title == L10n.tooltipCreateNew())
        #expect(rail.tooltipPlacement?.side == .after)
        #expect(rail.tabTiles.allSatisfy { $0.slackTooltip == nil })
    }
}
