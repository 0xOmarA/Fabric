import AppKit
import FabricRichText
import FabricTextLayout
import FabricUI
import Testing

/// The timeline's message text view puts typeset formulas on screen (W12.6, ES 1.8.5): a formula's object character
/// has no glyph, so only `MessageTextView.draw` drawing the prepared formulas inks its rectangle, and it draws them
/// before the decorations over the text, so a closed spoiler around a formula hides it until it is revealed.
@MainActor
struct TypesetFormulaDrawingTests {
    /// A message with an inline formula between words.
    static let formulaHTML = #"so <span data-mx-maths="\frac{a}{b}">a/b</span> holds"#
    /// A message whose spoiler holds a red inline formula between words, so the spoiler's rectangle reaches past the
    /// formula's on both sides.
    static let spoiledFormulaHTML = ##"so <span data-mx-spoiler>see <span data-mx-color="#ff0000"><span data-mx-maths="\frac{a}{b}">a/b</span></span> now</span> ok"##

    /// The prepared text of `html` at 400 points.
    static func prepared(_ html: String) throws -> PreparedText {
        TextLayoutEngine.preparedText(
            for: LayoutRequest(
                document: RichContent.document(html: html), width: try LayoutWidth(points: 400), style: .standard, names: NoMentionNames(),
                details: .allCollapsed))
    }

    /// The rectangle of the first formula of `text`, which must be typeset.
    static func formulaBox(in text: PreparedText) throws -> CGRect {
        let region = try #require(text.maths.first)
        try #require(region.presentation == .typeset)
        let rect = try #require(region.rects.first)
        return CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
    }

    /// A light-appearance text view sized to `text`, showing it.
    static func view(showing text: PreparedText) -> MessageTextView {
        let view = MessageTextView(frame: NSRect(x: 0, y: 0, width: text.size.width, height: text.size.height))
        view.appearance = NSAppearance(named: .aqua)
        view.show(text)
        return view
    }

    /// The sRGB pixels of `view`, those whose centres lie in `rect` (view coordinates, top-left origin), drawn into a
    /// transparent sRGB bitmap of `GalleryRenderer.scale` pixels per point. The bitmap's pixel size is fixed, so the
    /// counts never follow the main screen's backing scale (`bitmapImageRepForCachingDisplay(in:)` is 1x on a 1x display).
    private static func pixels(in rect: CGRect, of view: NSView) throws -> [Pixel] {
        let bitmap = try GalleryRenderer.blankBitmap(size: view.bounds.size)
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let scale = CGFloat(GalleryRenderer.scale)
        let columns = max(Int((rect.minX * scale - 0.5).rounded(.up)), 0)..<min(Int((rect.maxX * scale - 0.5).rounded(.up)), bitmap.pixelsWide)
        let rows = max(Int((rect.minY * scale - 0.5).rounded(.up)), 0)..<min(Int((rect.maxY * scale - 0.5).rounded(.up)), bitmap.pixelsHigh)
        var pixels: [Pixel] = []
        for row in rows {
            for column in columns {
                let color = try #require(bitmap.colorAt(x: column, y: row)?.usingColorSpace(.sRGB))
                let channels = [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent].map(Double.init)
                pixels.append(Pixel(column: column, row: row, red: channels[0], green: channels[1], blue: channels[2], alpha: channels[3]))
            }
        }
        return pixels
    }

    /// A typeset formula in a message inks its rectangle on screen, where the lines alone leave it blank: more than a
    /// tenth of the rectangle's pixels (the drawn fraction a over b covers about a sixth).
    @Test func typesetFormulaInksItsRectangleInTheMessageText() throws {
        // Arrange
        let text = try Self.prepared(Self.formulaHTML)
        let box = try Self.formulaBox(in: text)
        let view = Self.view(showing: text)

        // Act
        let pixels = try Self.pixels(in: box, of: view)

        // Assert
        #expect(pixels.count > 100)
        #expect(pixels.filter(\.isInked).count * 10 > pixels.count, "\(pixels.filter(\.isInked).count) of \(pixels.count)")
    }

    /// A closed spoiler around a typeset formula covers it: none of the formula's red ink shows over the spoiler or a
    /// point above or below it, not even an antialiased edge past the line box, and the formula's rectangle is the
    /// spoiler's colour throughout; once the spoiler is revealed, the red formula shows in more than a tenth of its
    /// rectangle's pixels.
    @Test func closedSpoilerCoversATypesetFormulaUntilRevealed() throws {
        // Arrange
        let text = try Self.prepared(Self.spoiledFormulaHTML)
        let box = try Self.formulaBox(in: text)
        let spoiler = try #require(text.interactiveRegions.first { if case .spoiler = $0.target { true } else { false } })
        let cover = try #require(spoiler.rects.first)
        let view = Self.view(showing: text)

        // Act
        let closed = try Self.pixels(in: CGRect(x: cover.x, y: cover.y, width: cover.width, height: cover.height).insetBy(dx: 0, dy: -1), of: view)
        let closedInside = try Self.pixels(in: box.insetBy(dx: 1, dy: 1), of: view)
        view.activate(spoiler.target)
        let revealed = try Self.pixels(in: box, of: view)

        // Assert
        #expect(closed.filter(\.isRed).isEmpty, "red at \(closed.filter(\.isRed).map { [$0.column, $0.row] })")
        #expect(closedInside.count > 50)
        #expect(closedInside.filter { !$0.isInked }.isEmpty, "\(closedInside.filter { !$0.isInked }.count) uncovered of \(closedInside.count)")
        #expect(revealed.filter(\.isRed).count * 10 > revealed.count, "\(revealed.filter(\.isRed).count) red of \(revealed.count)")
    }
}

/// One sRGB pixel read back from a drawn view.
private struct Pixel {
    /// The bitmap column.
    let column: Int
    /// The bitmap row, 0 at the top.
    let row: Int
    /// The red component.
    let red: Double
    /// The green component.
    let green: Double
    /// The blue component.
    let blue: Double
    /// The coverage.
    let alpha: Double

    /// Whether something was drawn here: the view draws no background, so an undrawn pixel is transparent.
    var isInked: Bool {
        alpha > 0.5
    }

    /// Whether the pixel shows the red formula's ink.
    var isRed: Bool {
        isInked && red > 0.6 && green < 0.4 && blue < 0.4
    }
}
