import AppKit
import FabricComponents
import FabricUI
import Testing

/// The band's controls as Slack's title bar places them (DESIGN.md 3.3.2, owner/02): no Show Sidebar, the search field
/// from the conversation's leading edge with half the room to the window's trailing edge, Forward's centre 25 pt
/// before the field and Back's 32 pt before Forward's, a floor that keeps Back clear of the traffic lights when the
/// list pane is collapsed, and Help centred 21 pt before the window's trailing edge; mirrored in a right-to-left
/// language. Read in window coordinates from a band laid out in a borderless window.
@MainActor
struct ToolbarBandTests {
    /// A band filling a borderless window `width` wide from x 0, its conversation starting at `contentLeading`, laid out
    /// in `direction`.
    static func band(
        windowWidth width: CGFloat, contentLeading: CGFloat, direction: NSUserInterfaceLayoutDirection = .leftToRight
    ) -> (ToolbarBandView, NSWindow) {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 200), styleMask: [.borderless], backing: .buffered, defer: true)
        let band = ToolbarBandView()
        band.userInterfaceLayoutDirection = direction
        band.frame = CGRect(x: 0, y: 0, width: width, height: 28)
        window.contentView?.addSubview(band)
        band.contentLeading = contentLeading
        band.windowWidth = width
        band.layoutSubtreeIfNeeded()
        return (band, window)
    }

    /// At 1440 pt with the list pane at its 260 pt default the field starts at x 332, where the conversation does, and
    /// is 554 pt wide, half of the 1108 pt to the trailing edge (owner/02: 406 of 803); History's 26 pt clock is centred
    /// 22 pt before it and the arrows 32 and 64 pt before that, as Slack's title bar (audit/dms-history), Help is
    /// centred at x 1419 and there is no Show Sidebar. With the list pane collapsed the field moves to the floor that
    /// starts Back at x 84, clear of the traffic lights; in a 760 pt window it keeps half of what is left, and at 1800
    /// it stops at 680 pt.
    @Test func bandPlacesItsControlsAsSlacksTitleBar() {
        // Arrange
        let (wide, wideWindow) = Self.band(windowWidth: 1_440, contentLeading: 332)
        let (collapsed, collapsedWindow) = Self.band(windowWidth: 1_440, contentLeading: 72)
        let (narrow, narrowWindow) = Self.band(windowWidth: 760, contentLeading: 332)
        let (widest, widestWindow) = Self.band(windowWidth: 1_800, contentLeading: 332)

        // Act
        let field = wide.searchField.frame
        let forwardCentre = wide.forward.frame.midX
        let backCentre = wide.back.frame.midX
        let collapsedField = collapsed.searchField.frame
        let collapsedBack = collapsed.back.frame

        // Assert
        #expect(field == CGRect(x: 332, y: 0, width: 554, height: 28))
        #expect(wide.historyMenu.frame == CGRect(x: 297, y: 1, width: 26, height: 26))
        #expect(forwardCentre == 278)
        #expect(backCentre == 246)
        #expect(wide.help.frame == CGRect(x: 1_405, y: 0, width: 28, height: 28))
        #expect(wide.subviews.count == 5)
        #expect(wide.titleControls == [wide.back, wide.forward, wide.historyMenu, wide.help])
        #expect(collapsedField.minX == 184)
        #expect(collapsedBack.minX == 84)
        #expect(narrow.searchField.frame.width == 214)
        #expect(narrow.help.frame.midX == 739)
        #expect(widest.searchField.frame.width == 680)
        withExtendedLifetime([wideWindow, collapsedWindow, narrowWindow, widestWindow]) {}
    }

    /// The field follows the conversation's leading edge as the list pane is dragged, and Back and Forward follow it.
    @Test func searchFieldFollowsTheListPane() {
        // Arrange
        let (band, window) = Self.band(windowWidth: 1_440, contentLeading: 332)

        // Act
        band.contentLeading = 420
        band.layoutSubtreeIfNeeded()

        // Assert
        #expect(band.searchField.frame.minX == 420)
        #expect(band.forward.frame.midX == 366)
        #expect(band.historyMenu.frame.midX == 398)
        withExtendedLifetime(window) {}
    }

    /// When the toolbar gives the band less room than its window positions need (an item 240 pt wide that starts after
    /// the traffic lights, at x 78), Help keeps the band's trailing end and the field does not shrink to nothing: it
    /// keeps 98 pt, ending 8 pt before Help from the floor of the arrows and History, and Back, Forward and History stay
    /// before it, inside the band.
    @Test func narrowBandKeepsTheSearchField() {
        // Arrange
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1_440, height: 200), styleMask: [.borderless], backing: .buffered, defer: true)
        let band = ToolbarBandView()
        band.frame = CGRect(x: 78, y: 0, width: 240, height: 28)
        window.contentView?.addSubview(band)
        band.contentLeading = 332
        band.windowWidth = 1_440

        // Act
        band.layoutSubtreeIfNeeded()

        // Assert
        let field = band.searchField.frame
        #expect(abs(field.width - 98) < 0.01, "\(field)")
        #expect(abs(field.maxX - 204) < 0.01, "\(field)")
        #expect(band.help.frame == CGRect(x: 212, y: 0, width: 28, height: 28))
        #expect(band.historyMenu.frame.maxX <= field.minX)
        #expect(band.back.frame.minX >= 0)
        withExtendedLifetime(window) {}
    }

    /// While a query is typed, the field editor sits where the placeholder is drawn: 29 pt in from the field's leading
    /// edge, after the magnifier, one line high and centred on the field's 28 pt, ending before the clear button; never
    /// over the whole field, where the query would cover the magnifier at the field's top corner.
    @Test func typedQueryStartsWhereThePlaceholderDoes() throws {
        // Arrange
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1_440, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let band = ToolbarBandView()
        band.frame = CGRect(x: 0, y: 100, width: 1_440, height: 28)
        window.contentView?.addSubview(band)
        band.contentLeading = 332
        band.windowWidth = 1_440
        band.layoutSubtreeIfNeeded()
        let field = band.searchField
        field.placeholderString = "Search example.org"
        let placeholder = try #require((field.cell as? NSSearchFieldCell)?.searchTextRect(forBounds: field.bounds))

        // Act
        window.makeFirstResponder(field)
        field.stringValue = "glass"
        let editor = try #require(field.currentEditor())
        let frame = editor.convert(editor.bounds, to: field)
        window.close()

        // Assert
        #expect(frame.minX == placeholder.minX, "\(frame) against \(placeholder)")
        #expect(placeholder.minX == BandSearchField.textInset)
        #expect(abs(frame.midY - field.bounds.midY) <= 0.5, "\(frame)")
        #expect(frame.height <= placeholder.height, "\(frame) against \(placeholder)")
    }

    /// The field's clear button draws Slack's plain cross in the field's secondary ink with that ink's alpha, light and
    /// dark, so it stays light on the aubergine field and the field shows through it as through Slack's (`railLabel`, 88
    /// percent in light): the system's cross followed the window's light appearance and drew dark on the band, and a cross
    /// tinted without the alpha drew an opaque grey that nothing showed through. The ink's fullest pixel is the lightest
    /// over black; the same pixel over white shows how much of what is under the cross shows through it.
    @Test func clearCrossIsLightOnTheBandField() throws {
        for appearance in [DesignAppearance.light, .dark] {
            // Arrange
            let (band, window) = Self.band(windowWidth: 1_440, contentLeading: 332)
            band.appearance = NSAppearance(named: appearance.name)
            let field = FabricColor.resolved(.bandSearchFill, in: appearance)

            // Act
            band.searchField.stringValue = "glass"
            let cross = try #require((band.searchField.cell as? NSSearchFieldCell)?.cancelButtonCell?.image)
            let onBlack = try #require(Self.drawn(cross, over: SRGBValue(red: 0, green: 0, blue: 0)))
            let onWhite = try #require(Self.drawn(cross, over: SRGBValue(red: 1, green: 1, blue: 1)))
            let onField = try #require(Self.drawn(cross, over: field))
            withExtendedLifetime(window) {}

            // Assert
            let fullest = try #require(Self.lightestPoint(in: onBlack))
            let black = try #require(Self.colour(in: onBlack, at: fullest))
            let white = try #require(Self.colour(in: onWhite, at: fullest))
            let ink = try #require(Self.colour(in: onField, at: fullest))
            let secondary = try #require(BandSearchField.secondaryInk(in: appearance).usingColorSpace(.sRGB))
            let alpha = secondary.alphaComponent
            #expect(ink.contrast(with: field) >= 4.5, "\(appearance): \(ink)")
            let channels = [
                (white.red, black.red, secondary.redComponent), (white.green, black.green, secondary.greenComponent),
                (white.blue, black.blue, secondary.blueComponent),
            ]
            for (over, under, wanted) in channels {
                #expect(abs((over - under) - (1 - alpha)) < 0.02, "\(appearance): \(white) over white, \(black) over black, \(secondary)")
                #expect(abs(under - wanted * alpha) < 0.02, "\(appearance): \(black) over black, \(secondary)")
            }
        }
    }

    /// `image` drawn at 4x over an opaque `background` in a bitmap tagged sRGB, so it blends in sRGB.
    static func drawn(_ image: NSImage, over background: SRGBValue) -> NSBitmapImageRep? {
        let rect = CGRect(x: 0, y: 0, width: (image.size.width * 4).rounded(.up), height: (image.size.height * 4).rounded(.up))
        let space = SRGBValue.colourSpace
        guard let fill = CIColor(red: background.red, green: background.green, blue: background.blue, alpha: 1, colorSpace: space),
            let base = CIContext().createCGImage(CIImage(color: fill).cropped(to: rect), from: rect, format: .RGBA8, colorSpace: space)
        else {
            return nil
        }
        guard let bitmap = NSBitmapImageRep(cgImage: base).retagging(with: .sRGB), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            return nil
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: rect)
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        return bitmap
    }

    /// The colour of `bitmap` at `point` as stored, the sRGB values `drawn` blends in: `colorAt` names the bitmap's
    /// calibrated RGB space whatever it is tagged, so converting its colour to sRGB would shift the values.
    static func colour(in bitmap: NSBitmapImageRep, at point: (x: Int, y: Int)) -> SRGBValue? {
        guard let colour = bitmap.colorAt(x: point.x, y: point.y), colour.colorSpace.colorSpaceModel == .rgb else {
            return nil
        }
        return SRGBValue(red: colour.redComponent, green: colour.greenComponent, blue: colour.blueComponent)
    }

    /// Where `bitmap` is lightest.
    static func lightestPoint(in bitmap: NSBitmapImageRep) -> (x: Int, y: Int)? {
        var best: (point: (x: Int, y: Int), light: CGFloat)?
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let colour = colour(in: bitmap, at: (x, y)) else {
                    continue
                }
                let light = colour.red + colour.green + colour.blue
                if light > (best?.light ?? -1) {
                    best = ((x, y), light)
                }
            }
        }
        return best?.point
    }

    /// In a right-to-left language the band mirrors (DESIGN.md 3.3.2): Help is centred 21 pt from the window's left
    /// edge, the field ends 332 pt from its right edge, where the conversation starts, History's, Forward's and Back's
    /// centres sit 22, 54 and 86 pt after it, and Back's arrow points right, to where the person came from: its tallest column of ink,
    /// the arrowhead, is in its right half, where a left-to-right band's is in its left half.
    @Test func bandMirrorsForRightToLeft() throws {
        // Arrange
        let (mirrored, window) = Self.band(windowWidth: 1_440, contentLeading: 332, direction: .rightToLeft)
        let (plain, plainWindow) = Self.band(windowWidth: 1_440, contentLeading: 332)

        // Act
        let field = mirrored.searchField.frame
        let mirroredHead = try Self.arrowheadSide(of: mirrored.back)
        let plainHead = try Self.arrowheadSide(of: plain.back)

        // Assert
        #expect(field == CGRect(x: 554, y: 0, width: 554, height: 28))
        #expect(mirrored.historyMenu.frame.midX == 1_130)
        #expect(mirrored.forward.frame.midX == 1_162)
        #expect(mirrored.back.frame.midX == 1_194)
        #expect(mirrored.help.frame.midX == 21)
        #expect(mirroredHead == .right)
        #expect(plainHead == .left)
        withExtendedLifetime([window, plainWindow]) {}
    }

    /// In a right-to-left language the search field mirrors with the band (DESIGN.md 3.0, C63): the magnifier 9 pt of ink
    /// from the field's right edge, the text 29 pt in from that edge and aligned to it, placeholder and query alike, and
    /// the clear button 6 pt from the left edge; left to right the same places from the other side. A field that kept the
    /// magnifier at its left end while the text aligned right left about 450 pt of empty field between the two.
    @Test func searchFieldMirrorsForRightToLeft() throws {
        // Arrange
        let (mirrored, window) = Self.band(windowWidth: 1_440, contentLeading: 332, direction: .rightToLeft)
        let (plain, plainWindow) = Self.band(windowWidth: 1_440, contentLeading: 332)
        mirrored.searchField.placeholderString = "Search example.org"
        let glyph = try #require(FabricSymbol.image(BandSearchField.glyph)).size

        // Act
        let field = mirrored.searchField
        let width = field.bounds.width
        let cell = try #require(field.cell as? NSSearchFieldCell)
        let text = cell.searchTextRect(forBounds: field.bounds)
        let cancel = cell.cancelButtonRect(forBounds: field.bounds)
        let magnifier = field.glyphRect(of: glyph)
        let plainCell = try #require(plain.searchField.cell as? NSSearchFieldCell)
        let plainText = plainCell.searchTextRect(forBounds: plain.searchField.bounds)
        let plainMagnifier = plain.searchField.glyphRect(of: glyph)
        let placeholder = try AttributedString(try #require(field.placeholderAttributedString), including: \.appKit)
        let paragraph = placeholder.runs.first?.appKit.paragraphStyle

        // Assert
        #expect(width == 554)
        #expect(magnifier.maxX == width - BandSearchField.glyphInset && magnifier.width == glyph.width, "\(magnifier)")
        #expect(text.maxX == width - BandSearchField.textInset && text.minX == 26, "\(text)")
        #expect(cancel.minX == 6 && cancel.width == 16, "\(cancel)")
        #expect(text.minX >= cancel.maxX && text.maxX <= magnifier.minX, "\(text) \(magnifier) \(cancel)")
        #expect(field.alignment == .right && paragraph?.alignment == .right)
        #expect(plainMagnifier.minX == BandSearchField.glyphInset && plainText.minX == BandSearchField.textInset)
        #expect(plain.searchField.alignment == .natural)
        withExtendedLifetime([window, plainWindow]) {}
    }

    /// Which half of `button`'s 28 pt square holds its glyph's tallest column of ink: the arrowhead's side.
    static func arrowheadSide(of button: NSButton) throws -> Side {
        let host = SurfaceHost(colour: SRGBValue(hex: 0x4A154B), size: CGSize(width: 28, height: 28))
        host.appearance = NSAppearance(named: .aqua)
        let copy = ToolbarBandView.glyphButton(button.image, label: "")
        copy.frame = host.bounds
        host.addSubview(copy)
        let grid = try PixelGrid(GalleryRenderer.bitmap(of: host))
        let background = SRGBValue(hex: 0x4A154B)
        let heights = (0..<grid.width).map { column in (0..<grid.height).filter { grid[x: column, y: $0].deltaE(to: background) > 20 }.count }
        let tallest = try #require(heights.indices.max { heights[$0] < heights[$1] })
        return tallest < grid.width / 2 ? .left : .right
    }

    /// A half of a square.
    enum Side {
        /// The left half.
        case left
        /// The right half.
        case right
    }

    /// Nothing in the band is glass or bezelled: the arrows and Help are plain glyph buttons, a disabled arrow draws at
    /// 42 percent, and the field draws Slack's flat fill with no bezel.
    @Test func bandControlsArePlain() {
        // Arrange
        let (band, window) = Self.band(windowWidth: 1_440, contentLeading: 332)

        // Act
        band.forward.isEnabled = false

        // Assert
        #expect([band.back, band.forward, band.help].allSatisfy { !$0.isBordered })
        #expect(band.forward.alphaValue == 0.42)
        #expect(band.back.alphaValue == 1)
        #expect(band.searchField.isBezeled == false)
        #expect(band.searchField.drawsBackground == false)
        #expect(band.subviews.allSatisfy { !($0 is NSGlassEffectView) })
        withExtendedLifetime(window) {}
    }

    /// The band's ink as Slack's title bar (owner/02, shell/002 and shell/063 at 2x), drawn offscreen in light over the
    /// field: Back's arrow 14 pt wide, Help's question mark in a circle 18 pt wide centred 21 pt before the trailing
    /// edge (owner/02: x 1096 to 1113 of 1126), and the search field filled with `bandSearchFill`, its magnifier's ink
    /// 9 pt and its placeholder's 31.5 pt from its leading edge.
    @Test func bandInkMatchesSlacksTitleBar() throws {
        // Arrange
        let field = SRGBValue(hex: 0x4A154B)
        let host = SurfaceHost(colour: field, size: CGSize(width: 1_440, height: 28))
        host.appearance = NSAppearance(named: .aqua)
        let band = ToolbarBandView()
        band.frame = host.bounds
        host.addSubview(band)
        band.contentLeading = 332
        band.windowWidth = 1_440
        band.searchField.placeholderString = "Search example.org"
        band.layoutSubtreeIfNeeded()

        // Act
        let grid = try PixelGrid(GalleryRenderer.bitmap(of: host))
        let fill = FabricColor.resolved(.bandSearchFill, in: .light)
        func runs(over background: SRGBValue, from start: CGFloat, to end: CGFloat) -> [ClosedRange<CGFloat>] {
            var found: [ClosedRange<CGFloat>] = []
            for column in Int(start * 2)..<Int(end * 2) where (8..<48).contains(where: { grid[x: column, y: $0].deltaE(to: background) > 20 }) {
                let x = CGFloat(column) / 2
                if let last = found.last, x - last.upperBound <= 2 {
                    found[found.count - 1] = last.lowerBound...(x + 0.5)
                } else {
                    found.append(x...(x + 0.5))
                }
            }
            return found
        }
        let help = runs(over: field, from: band.help.frame.minX, to: band.help.frame.maxX)
        let back = runs(over: field, from: band.back.frame.minX, to: band.back.frame.maxX)
        let search = band.searchField.frame
        let inField = runs(over: fill, from: search.minX + 1, to: search.minX + 120)

        // Assert
        #expect(grid[x: Int(search.midX * 2), y: 4].deltaE(to: fill) < 1.5, "\(String(grid[x: Int(search.midX * 2), y: 4].hex, radix: 16))")
        #expect(help.count == 1 && abs((help[0].upperBound - help[0].lowerBound) - 18) <= 0.5, "\(help)")
        #expect(help.count == 1 && abs((help[0].lowerBound + help[0].upperBound) / 2 - (1_440 - 21)) <= 0.5, "\(help)")
        #expect(back.count == 1 && abs((back[0].upperBound - back[0].lowerBound) - 14) <= 0.5, "\(back)")
        #expect(inField.count >= 2, "\(inField)")
        #expect(abs(inField[0].lowerBound - search.minX - 9) <= 0.5, "\(inField)")
        #expect(abs(inField[1].lowerBound - search.minX - 31.5) <= 0.5, "\(inField)")
    }
}
