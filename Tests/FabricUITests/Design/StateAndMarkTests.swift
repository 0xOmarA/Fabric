import AppKit
import FabricUI
import Foundation
import Testing

/// C29's pills and marks on every row surface, C38's list-state buttons and full pages, C30's edge-to-edge seams, the
/// 1 pt edges, the render's pinned accent and sidecar text runs, and the custom symbols' shapes, over the production
/// view classes.
@MainActor
@Suite
struct StateAndMarkTests {
    /// C29: a mention pill holds `at` (its ink), 1.5 pt, then the count, with Slack's 7 pt side padding, so "@ 3" is
    /// about 33 pt wide; the icon-only mark is a 14 pt pill holding `at` alone, centred.
    @Test func mentionPillsHoldAtThenTheCount() throws {
        // Arrange
        let mention = CountPillView(style: .list(.unselected), count: 3, isMention: true)
        let iconOnly = CountPillView(style: .iconOnly(.unselected), count: 1, isMention: true)

        // Act
        mention.layoutSubtreeIfNeeded()
        iconOnly.layoutSubtreeIfNeeded()
        let at = try #require(mention.atGlyphFrame)
        let digits = try #require(mention.digitsFrame)
        let alone = try #require(iconOnly.atGlyphFrame)

        // Assert
        #expect(abs(digits.minX - at.maxX - 1.5) < 0.01, "gap \(digits.minX - at.maxX)")
        #expect(abs(at.minX - 7) <= 0.5 && abs(mention.frame.width - digits.maxX - 7) <= 0.5, "\(at) \(digits) in \(mention.frame.width)")
        #expect(mention.frame.width < 37, "\(mention.frame.width)")
        #expect(iconOnly.frame.size == CGSize(width: 14, height: 14))
        #expect(abs(alone.midX - 7) < 0.01 && iconOnly.digitsFrame == nil, "\(alone)")
        #expect(mention.at.accessibilityLabel() == nil && !mention.at.isAccessibilityElement())
    }

    /// C29's inactive-window rule: on the selected row of a window that is not key, dots take
    /// `listSelectedInactiveText`, and presence on that receded pill reaches 3:1 in every appearance (the near-white
    /// pill's darker green would give about 1.2:1 on it in light).
    @Test(arguments: DesignAppearance.allCases)
    func inactivePillMarksStayLegible(in appearance: DesignAppearance) {
        // Arrange
        let pill = GalleryBackground.listSelectedInactive.colour(in: appearance)

        // Act
        let presence = FabricColor.resolved(AvatarSurface.listSelectedInactive.presenceRole, in: appearance).over(pill)
        let dot = FabricColor.resolved(DotKind.list(.unread, on: .selectedInactive).role, in: appearance).over(pill)

        // Assert
        #expect(GalleryBackground.listSelectedInactive.avatarSurface == .listSelectedInactive)
        #expect(presence.contrast(with: pill) >= 3, "presence \(presence.contrast(with: pill)):1")
        #expect(dot.contrast(with: pill) >= 3, "dot \(dot.contrast(with: pill)):1")
        #expect(DotKind.list(.unread, on: .selectedInactive).role == .theme(.listSelectedInactiveText))
    }

    /// C38 and C32's tone rule: the list state's buttons take the appearance whose text matches the pane's tone, Dark
    /// Aqua in light as well since the pane is dark in both modes, so their titles read on the pane; the state's own
    /// view keeps the window's appearance.
    @Test(arguments: DesignAppearance.allCases)
    func listStateButtonsTakeThePanesTone(in appearance: DesignAppearance) {
        // Arrange
        let state = ListStateView(
            symbol: .bubbleLeftAndBubbleRight, title: "No Conversations", body: "Start one, or find a room to join.",
            actions: [StateAction(title: "New Message") {}, StateAction(title: "Browse Public Rooms") {}], appearance: appearance)

        // Act
        let tones = state.buttons.map { DesignAppearance(bestMatch: $0.appearance?.bestMatch(from: DesignAppearance.matchOrder)).isDark }

        // Assert
        #expect(PaneTone.listPane(in: appearance) == .dark)
        #expect(tones == [true, true])
        #expect(state.appearance == nil)
    }

    /// 3.20.6: the locked page says "Your Account Is Locked" and the sentence naming the server and the account, with
    /// the server's reason under it when given; it offers only Contact Server Support…, tinted, and only when the
    /// server offers support; never Sign In Again. 3.31.1: the store page says "Fabric Can't Read This Account" and
    /// tints its first action `primaryGreen`.
    @Test func fullPagesSayTheirWordsAndOfferOnlyTheirActions() {
        // Arrange
        let unknown = FullPageStateView.lockedAccount(server: "example.org", userID: "@noor:example.org", reason: nil, contactSupport: nil, appearance: .light)
        let offered = FullPageStateView.lockedAccount(server: "example.org", userID: "@noor:example.org", reason: "Too many failed sign-ins.", contactSupport: {}, appearance: .light)

        // Act
        let store = FullPageStateView.storeCannotOpen(
            sentence: "Fabric found damage in this account's storage.", actions: .primaryAndSecondary(StateAction(title: "Show Storage") {}, StateAction(title: "Quit") {}),
            appearance: .light)

        // Assert
        #expect(unknown.headlineLabel.stringValue == "Your Account Is Locked")
        #expect(unknown.sentenceLabels.map { Self.plain($0.stringValue) } == ["example.org has locked @noor:example.org. Your conversations and keys stay on this Mac and return when the lock is lifted."])
        #expect(unknown.buttons.isEmpty)
        #expect(offered.sentenceLabels.last.map { Self.plain($0.stringValue) } == "example.org says: “Too many failed sign-ins.”")
        #expect(offered.buttons.map(\.title) == ["Contact Server Support…"])
        #expect(offered.primary?.bezelRole == .primaryGreen)
        #expect(store.headlineLabel.stringValue == "Fabric Can't Read This Account")
        #expect(store.primary?.title == "Show Storage" && store.primary?.bezelRole == .primaryGreen)
        #expect(store.buttons.map(\.title) == ["Quit", "Show Storage"])
        #expect(store.secondary.map { !($0 is TintedPushButton) } == true)
    }

    /// 2.9.12 in Slack's container: above the narrow width and in full screen a card carries its rim in dark, open along
    /// its leading edge after the list pane (whose own rim is the divider) or another card (where Slack's grey divider
    /// runs, the card before leaving its trailing edge open), and nothing in light but a hairline along its leading edge
    /// after another card; edge to edge nothing separates a card from the list pane, a card after another card draws
    /// the hairline, and Increase Contrast keeps `cardEdge` everywhere.
    @Test func edgeToEdgeCardsSeparateOnlyAtTheThreadSeam() {
        // Arrange
        let placements = [
            CardPlacement(layout: .floating), CardPlacement(layout: .fullScreen), CardPlacement(layout: .edgeToEdge, isTrailingPane: false),
            CardPlacement(layout: .edgeToEdge, isTrailingPane: true, follows: .card),
        ]

        // Act
        let standard = placements.map { $0.separation(in: .dark) }
        let light = placements.map { $0.separation(in: .light) }
        let thread = CardPlacement(layout: .floating, isTrailingPane: true, follows: .card).separation(in: .light)
        let darkThread = CardPlacement(layout: .floating, isTrailingPane: true, follows: .card).separation(in: .dark)
        let darkLeading = CardPlacement(layout: .floating, isLeadingPane: true, follows: .field).separation(in: .dark)
        let followed = CardPlacement(layout: .floating, isTrailingPane: false)
        let opensTrailing = [DesignAppearance.dark, .light, .highContrastDark].map(followed.opensTrailingEdge(in:))
        let increased = placements.map { $0.separation(in: .highContrastLight) }
        let card = FloatingCardView(options: .fixed(.standard), frame: CGRect(x: 0, y: 0, width: 200, height: 120))
        card.appearance = NSAppearance(named: .darkAqua)
        card.placement = CardPlacement(layout: .edgeToEdge, isTrailingPane: false)
        card.layoutSubtreeIfNeeded()

        // Assert
        #expect(standard == [.rimAfterNeighbour, .rimAfterNeighbour, .none, .leadingHairline])
        #expect(light == [.none, .none, .none, .leadingHairline])
        #expect(thread == .leadingHairline)
        #expect(darkThread == .rimAfterCard && darkLeading == .rim)
        #expect(opensTrailing == [true, false, false])
        #expect(!CardPlacement(layout: .floating).opensTrailingEdge(in: .dark))
        #expect(increased == [.edge, .edge, .edge, .edge])
        #expect(card.appliedSeparation == CardSeparation.none && card.edgeWidth == 0)
    }

    /// An edge-to-edge card fills the corner beneath the window's own clipping, in either reading direction.
    @Test(arguments: [true, false]) func narrowCardFillsTheWindowsBottomCorner(leftToRight: Bool) throws {
        let field = SRGBValue(hex: 0xC00080)
        let host = SurfaceHost(colour: field, size: CGSize(width: 120, height: 80))
        host.appearance = NSAppearance(named: .darkAqua)
        let card = FloatingCardView(options: .fixed(.standard), frame: host.bounds)
        card.userInterfaceLayoutDirection = leftToRight ? .leftToRight : .rightToLeft
        card.placement = CardPlacement(layout: .edgeToEdge)
        host.addSubview(card)
        card.layoutSubtreeIfNeeded()

        let grid = try PixelGrid(GalleryRenderer.bitmap(of: host))
        let trailing = leftToRight ? 237 : 2
        let fill = FabricColor.resolved(.cardBackground, in: .dark)
        #expect(grid[x: trailing, y: 157].deltaE(to: fill) < 1)
        #expect(grid[x: trailing, y: 2].deltaE(to: field) < 1)
    }

    /// 2.9.12 in dark: the divider between the conversation card and the thread card is Slack's grey `paneDivider`,
    /// 1 pt (2 px), in the thread card's first column: the conversation card draws no rim along its trailing edge and
    /// the thread card none along its leading edge, while both keep their rims along the top.
    @Test func darkCardsMeetOverSlacksPaneDivider() throws {
        // Arrange
        let red = SRGBValue(hex: 0xFF0000)
        let backdrop = SRGBValue(hex: 0x000000)
        let host = SurfaceHost(colour: backdrop, size: CGSize(width: 240, height: 80))
        host.appearance = NSAppearance(named: .darkAqua)
        let placements = [
            CardPlacement(layout: .floating, isTrailingPane: false, follows: .listPane), CardPlacement(layout: .floating, isTrailingPane: true, follows: .card),
        ]
        for (index, placement) in placements.enumerated() {
            let card = FloatingCardView(options: .fixed(.standard), frame: CGRect(x: CGFloat(index) * 120, y: 0, width: 120, height: 80))
            card.placement = placement
            card.contentView.addSubview(SurfaceHost(colour: red, size: card.bounds.size))
            host.addSubview(card)
            card.layoutSubtreeIfNeeded()
        }

        // Act
        let grid = try PixelGrid(GalleryRenderer.bitmap(of: host))
        let divider = (236..<244).map { grid[x: $0, y: 80] }

        // Assert
        let rim = FabricColor.resolved(.containerRim, in: .dark).over(backdrop)
        let grey = FabricColor.resolved(.paneDivider, in: .dark).over(red)
        let isGrey = divider.map { $0.deltaE(to: grey) < 1.5 }
        let isRed = divider.map { $0.deltaE(to: red) < 1 }
        #expect(isGrey == [false, false, false, false, true, true, false, false], "\(divider.map { String($0.hex, radix: 16) })")
        #expect(isRed == [true, true, true, true, false, false, true, true])
        #expect(grid[x: 300, y: 0].deltaE(to: rim) < 1.5 && grid[x: 300, y: 1].deltaE(to: rim) < 1.5 && grid[x: 300, y: 2].deltaE(to: red) < 1)
        #expect(grid[x: 236, y: 0].deltaE(to: rim) < 1.5 && grid[x: 236, y: 2].deltaE(to: red) < 1)
    }

    /// 2.9.6 and 2.9.12: the card's separation lines draw above whatever the card holds, in a render as on screen: an
    /// Increase Contrast card's `cardEdge` and an edge-to-edge thread card's leading hairline both show over content
    /// that fills the card.
    @Test func cardEdgesDrawAboveTheContent() throws {
        // Arrange
        let red = SRGBValue(hex: 0xFF0000)
        func card(_ placement: CardPlacement, contrast: ContrastSetting) -> SurfaceHost {
            let host = SurfaceHost(colour: SRGBValue(hex: 0x000000), size: CGSize(width: 120, height: 80))
            host.appearance = NSAppearance(named: .aqua)
            let card = FloatingCardView(options: .fixed(DisplayOptions(contrast: contrast)), frame: host.bounds)
            card.placement = placement
            let content = SurfaceHost(colour: red, size: host.bounds.size)
            card.contentView.addSubview(content)
            host.addSubview(card)
            card.layoutSubtreeIfNeeded()
            return host
        }

        // Act
        let edged = try PixelGrid(GalleryRenderer.bitmap(of: card(CardPlacement(layout: .floating), contrast: .increased)))
        let seamed = try PixelGrid(GalleryRenderer.bitmap(of: card(CardPlacement(layout: .edgeToEdge, isTrailingPane: true, follows: .card), contrast: .standard)))

        // Assert
        let edge = FabricColor.resolved(.cardEdge, in: .highContrastLight).over(red)
        let hairline = FabricColor.resolved(.hairline, in: .light).over(red)
        #expect(edged[x: 0, y: 80].deltaE(to: edge) < 1.5 && edged[x: 1, y: 80].deltaE(to: edge) < 1.5, "\(String(edged[x: 0, y: 80].hex, radix: 16))")
        #expect(edged[x: 4, y: 80].deltaE(to: red) < 1)
        #expect(seamed[x: 0, y: 80].deltaE(to: hairline) < 1.5 && seamed[x: 1, y: 80].deltaE(to: hairline) < 1.5, "\(String(seamed[x: 0, y: 80].hex, radix: 16))")
        #expect(seamed[x: 4, y: 80].deltaE(to: red) < 1)
    }

    /// G21: a 1 pt edge is one even line all round. Drawn offscreen as renders draw it, an Increase Contrast card's
    /// `cardEdge` covers 2 pixels across its leading side and 2 pixels measured across its corner arc, so the corner is
    /// neither flared nor pinched where it meets the sides.
    @Test func edgesAreOnePointAlongTheSidesAsAtTheCorners() throws {
        // Arrange
        let white = FabricColor.resolved(.cardBackground, in: .highContrastLight)
        let edge = FabricColor.resolved(.cardEdge, in: .highContrastLight)
        let host = SurfaceHost(colour: white, size: CGSize(width: 140, height: 100))
        host.appearance = NSAppearance(named: .aqua)
        let card = FloatingCardView(options: .fixed(DisplayOptions(contrast: .increased)), frame: CGRect(x: 10, y: 10, width: 120, height: 80))
        card.placement = CardPlacement(layout: .floating, isLeadingPane: true, isTrailingPane: true)
        host.addSubview(card)
        card.layoutSubtreeIfNeeded()

        // Act
        let grid = try PixelGrid(GalleryRenderer.bitmap(of: host))
        func coverage(_ x: Int, _ y: Int) -> CGFloat {
            let span = white.relativeLuminance - edge.relativeLuminance
            return max(0, min(1, (white.relativeLuminance - grid[x: x, y: y].relativeLuminance) / span))
        }
        let side = (14..<34).map { coverage($0, 100) }.reduce(0, +)
        let corner = (0..<24).map { coverage(20 + $0, 20 + $0) }.reduce(0, +) * 2.squareRoot()

        // Assert
        #expect(abs(side - 2) <= 0.3, "side \(side) px")
        #expect(abs(corner - 2) <= 0.5, "corner \(corner) px")
    }

    /// 5.4 step 4: renders pin the accent to Fabric's Multicolor asset values (2.6.7), whatever the Mac's accent is, so
    /// the Threads dot draws #1264A3 in light and #1D9BD1 in dark; outside a render the accent is the system's.
    @Test(arguments: [DesignAppearance.light, .dark])
    func rendersPinTheAccentToFabricsAsset(in appearance: DesignAppearance) throws {
        // Arrange
        let expected = AccentSource.multicolorValues.value(in: appearance)

        // Act
        let sidecar = try GalleryRenderer.sidecar(of: .marks, appearance: appearance)
        let dot = try #require(sidecar.cells.first { $0.state == "dot-tab" })
        let pinned = FabricColor.$accentSource.withValue(.multicolor) { FabricColor.resolved(.accent, in: appearance) }

        // Assert
        #expect(dot.views.flatMap(\.colours).contains("fill " + ComponentGalleryTests.hex(expected)), "\(dot.views.flatMap(\.colours))")
        #expect(pinned == expected)
        #expect(FabricColor.accentSource == .system)
    }

    /// Rubric G8: the sidecar records each text run's own font, size and weight from the attributed string, not the
    /// field's default 13 pt font, and the full page's tinted button records its bezel role.
    @Test func sidecarRecordsEachRunsFontAndTheBezelRole() throws {
        // Arrange
        let sheet = GallerySheet.states

        // Act
        let sidecar = try GalleryRenderer.sidecar(of: sheet, appearance: .light)
        let page = try #require(sidecar.cells.first { $0.state == "full-locked" })
        let headline = try #require(page.views.flatMap(\.text).first { $0.string == "Your Account Is Locked" })
        let store = try #require(sidecar.cells.first { $0.state == "full-store" })

        // Assert
        #expect(headline.size == 22 && headline.weight >= 0.3, "\(headline)")
        #expect(store.views.compactMap(\.bezel).first?.hasPrefix("primaryGreen ") == true, "\(store.views.compactMap(\.bezel))")
    }

    /// 2.8: the Emoji face `fabric.face.smiling` and `fabric.face.smiling.badge.plus` are the outline face in every
    /// appearance: in light and in dark the face's middle row is mostly empty inside the rim, and each draws the same
    /// pixels in both (on macOS 27 the system's `face.smiling` and `face.smiling.inverse` swap their outline and solid
    /// forms between light and dark, CR-W14-55); `fabric.shield.dotted` keeps `shield`'s outline: wider at the
    /// shoulders than low on the sides, and narrowing to a point, where an oval of dots is as wide a quarter from the
    /// top as a quarter from the bottom and still half its width near the bottom.
    @Test func customSymbolsKeepTheirSourcesShapes() throws {
        // Arrange
        let faces = try [SymbolName.fabricFaceSmiling, .fabricFaceSmilingBadgePlus].map { try #require(FabricSymbol.image(SymbolUse($0, 48))) }
        let dotted = try #require(FabricSymbol.image(SymbolUse(.fabricShieldDotted, 48)))

        // Act
        let light = try faces.map { try Self.grid(of: $0, in: .aqua) }
        let dark = try faces.map { try Self.grid(of: $0, in: .darkAqua) }
        let middles = (light + dark).map(Self.middleRowInkFraction)
        let dottedInk = Self.inkRows(try PixelGrid(drawing: dotted, width: Int(dotted.size.width * 2), height: Int(dotted.size.height * 2)))
        let dottedWidths = [0.25, 0.75, 0.93].map { Self.extent(of: dottedInk, from: $0 - 0.04, to: $0 + 0.04) }
        let widest = Double(dottedInk.map { $0.upperBound - $0.lowerBound }.max() ?? 1)

        // Assert
        #expect(middles.allSatisfy { $0 < 0.35 }, "face middle rows inked: \(middles)")
        #expect(light.map(Self.inkMask) == dark.map(Self.inkMask), "a face draws another shape in dark")
        #expect(Double(dottedWidths[0]) >= 1.1 * Double(dottedWidths[1]), "dotted \(dottedWidths)")
        #expect(Double(dottedWidths[2]) <= 0.35 * widest, "dotted \(dottedWidths) of \(widest)")
    }

    /// `image` drawn at twice its size with `appearance` as the drawing appearance, as a view in that appearance draws it.
    static func grid(of image: NSImage, in appearance: NSAppearance.Name) throws -> PixelGrid {
        var grid: Result<PixelGrid, PixelGridError> = .failure(.unreadable)
        NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
            grid = Result { () throws(PixelGridError) in try PixelGrid(drawing: image, width: Int(image.size.width * 2), height: Int(image.size.height * 2)) }
        }
        return try grid.get()
    }

    /// Which pixels are inked (alpha over a half), row by row: the shape, whatever colour draws it.
    static func inkMask(_ grid: PixelGrid) -> [Bool] {
        (0..<grid.height).flatMap { y in (0..<grid.width).map { grid[x: $0, y: y].alpha > 0.5 } }
    }

    /// The share of inked pixels between the first and last inked pixel of the row 11/20 down the ink: about a fifth
    /// for the outline face (rim, eyes), most of the row for the solid disc.
    static func middleRowInkFraction(_ grid: PixelGrid) -> Double {
        let rows = (0..<grid.height).filter { y in (0..<grid.width).contains { grid[x: $0, y: y].alpha > 0.5 } }
        guard let first = rows.first, let last = rows.last else {
            return 1
        }
        let y = first + (last - first) * 11 / 20
        let inked = (0..<grid.width).filter { grid[x: $0, y: y].alpha > 0.5 }
        guard let left = inked.first, let right = inked.last else {
            return 1
        }
        return Double(inked.count) / Double(right - left + 1)
    }

    /// `text` without the isolation marks the strings put around their arguments.
    static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{2068}", with: "").replacingOccurrences(of: "\u{2069}", with: "")
    }

    /// Each row's inked columns as a range, top to bottom, only for rows with ink.
    static func inkRows(_ grid: PixelGrid) -> [ClosedRange<Int>] {
        (0..<grid.height).compactMap { y in
            let columns = (0..<grid.width).filter { grid[x: $0, y: y].alpha > 0.5 }
            guard let first = columns.first, let last = columns.last else {
                return nil
            }
            return first...last
        }
    }

    /// The width the inked rows between the fractions `from` and `to` of the ink's height span together.
    static func extent(of rows: [ClosedRange<Int>], from: Double, to: Double) -> Int {
        let lower = Int(Double(rows.count) * from), upper = max(lower + 1, Int(Double(rows.count) * to))
        let band = rows[lower..<min(rows.count, upper)]
        guard let left = band.map(\.lowerBound).min(), let right = band.map(\.upperBound).max() else {
            return 0
        }
        return right - left
    }
}
