import AppKit
import CoreImage
import CoreText
import FabricCore
import FabricRichText
import Testing

@testable import FabricTextLayout

/// How a formula reaches the prepared text (W12.6): typeset, or, when the typesetter cannot set its source, the
/// sender's HTML version whole, or the source in monospace when that shows nothing; and its LaTeX source for the
/// source view and accessibility either way.
///
/// Oracle: `instant_messaging.md` (Mathematical messages: present the fallback for syntax the client cannot render),
/// owner decision 16 answers 9 and 19, and the layout of the same fallback HTML without `data-mx-maths`, which is
/// what "the sender's HTML version" draws.
struct MathsPresentationTests {
    /// A formula with an unknown command, an unsupported environment or unbalanced braces is not typeset at all: inline
    /// and as a block it builds exactly the text and attribute runs of its fallback children laid out on their own, it
    /// draws no formula, and its region says it fell back.
    @Test func unknownCommandFallsBackToTheSendersHTML() throws {
        // Arrange
        let cases = [
            (#"before <span data-mx-maths="\unknowncmd{x}">x<sup>2</sup> <b>y</b></span> after"#, "before x<sup>2</sup> <b>y</b> after"),
            (#"<span data-mx-maths="\begin{tikzpicture}x\end{tikzpicture}">t<i>z</i></span>"#, "t<i>z</i>"),
            ("<span data-mx-maths=\"\\frac{a}{b\">a/<u>b</u></span>", "a/<u>b</u>"),
            (#"<div data-mx-maths="\unknowncmd"><p>x<sup>2</sup></p><p><i>y</i></p></div>"#, "<p>x<sup>2</sup></p><p><i>y</i></p>"),
            (#"<div data-mx-maths="\begin{xymatrix}a\end{xymatrix}"><p><b>m</b></p></div>"#, "<p><b>m</b></p>"),
        ]

        // Act
        let built = try cases.map { maths, plain in
            (
                maths: AttributedBuilder.content(for: try LayoutFixtures.request(html: maths)),
                plain: AttributedBuilder.content(for: try LayoutFixtures.request(html: plain)),
                prepared: TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: maths))
            )
        }

        // Assert
        for (index, result) in built.enumerated() {
            #expect(result.maths.text == result.plain.text, "case \(index)")
            #expect(result.maths.runs.map(\.range) == result.plain.runs.map(\.range), "case \(index)")
            #expect(result.maths.runs.map(\.attributes) == result.plain.runs.map(\.attributes), "case \(index)")
            #expect(!result.maths.text.contains("\u{FFFC}"), "case \(index)")
            #expect(result.prepared.formulas.isEmpty, "case \(index)")
            #expect(result.prepared.maths.map(\.presentation) == [.fallback], "case \(index)")
        }
    }

    /// A formula the typesetter cannot set whose fallback shows nothing shows its source in the monospace font, inline
    /// and as a block, the block at the code block's size on its background, so the message is never blank.
    @Test func fallbackWithoutTextShowsTheSourceInMonospace() throws {
        // Arrange
        let inlineHTML = #"x <span data-mx-maths="\unknowncmd{q}">  </span>"#
        let blockHTML = #"<div data-mx-maths="\begin{tikzpicture}\end{tikzpicture}"> </div>"#
        let mono = LayoutResources.font(for: FontKey(family: .monospace, weight: .regular, slant: .upright, size: StyleMetrics(sheet: .standard).base))
        let blockMono = LayoutResources.font(for: FontKey(family: .monospace, weight: .regular, slant: .upright, size: StyleMetrics(sheet: .standard).codeSize))

        // Act
        let inline = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: inlineHTML))
        let block = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: blockHTML))

        // Assert
        #expect(inline.attributedString.string == #"x \unknowncmd{q}"#)
        #expect(block.attributedString.string == #"\begin{tikzpicture}\end{tikzpicture}"#)
        let inlineFont = try #require(LayoutFixtures.runAttribute(kCTFontAttributeName, at: 3, in: inline))
        let blockFont = try #require(LayoutFixtures.runAttribute(kCTFontAttributeName, at: 0, in: block))
        #expect(CFEqual(inlineFont as AnyObject, mono))
        #expect(CFEqual(blockFont as AnyObject, blockMono))
        #expect(block.decorations.contains { $0.kind == .codeBlock })
        #expect(inline.maths.map(\.presentation) == [.source])
        #expect(block.maths.map(\.presentation) == [.source])
    }

    /// Every formula, typeset or fallen back, inline or a block, yields its exact source for its range; a typeset
    /// formula copies as its source, a fallen-back one as its fallback; the accessibility text reads what is drawn, a
    /// typeset formula as its source and a fallen-back one as its fallback, in place; and the region under a formula's
    /// rectangle is that formula's.
    @Test func latexSourceIsAvailableForEveryFormula() throws {
        // Arrange
        let sources = [#"x^2 + \alpha"#, #"\foo{1}"#, #"\frac{1}{2}"#, #"\bar{ x"#]
        let html = """
            A <span data-mx-maths="\(sources[0])">x2</span> B <span data-mx-maths="\(sources[1])">fb</span> C\
            <div data-mx-maths="\(sources[2])">half</div><div data-mx-maths="\(sources[3])">  </div>
            """

        // Act
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: html))

        // Assert
        let regions = prepared.maths
        #expect(regions.map { $0.source.revealForDisplay() } == sources)
        #expect(regions.map(\.presentation) == [.typeset, .fallback, .typeset, .source])
        #expect(regions.map { prepared.accessibilityText(in: $0.range) } == [sources[0], "fb", sources[2], sources[3]])
        #expect(regions.map { prepared.text(in: $0.range) } == [sources[0], "fb", sources[2], sources[3]])
        #expect(prepared.accessibilityText(in: prepared.fullRange) == "A \(sources[0]) B fb C\n\(sources[2])\n\(sources[3])")
        for region in regions {
            let rect = try #require(region.rects.first)
            #expect(prepared.mathsRegion(at: LayoutPoint(x: rect.x + rect.width / 2, y: rect.y + rect.height / 2)) == region)
        }
    }

    /// A typeset formula is drawn by `drawMaths`: the lines alone leave its rectangle blank (its object character has
    /// no glyph), while drawing the formulas inks it, glyphs, bars and the radical's strokes alike.
    @Test func typesetFormulaDrawsItsGlyphsRulesAndStrokes() throws {
        // Arrange
        let request = try LayoutFixtures.request(html: #"<div data-mx-maths="\sqrt{\frac{a}{b}}">fallback</div>"#, width: 200)
        let prepared = TextLayoutEngine.preparedText(for: request)
        let region = try #require(prepared.maths.first)
        let formula = try #require(prepared.formulas.first)

        // Act
        let linesOnly = try Self.render(prepared, width: 200, height: Int(prepared.size.height) + 4, maths: false)
        let withMaths = try Self.render(prepared, width: 200, height: Int(prepared.size.height) + 4, maths: true)

        // Assert
        let box = try #require(region.rects.first)
        #expect(linesOnly.darkPixels(in: box) == 0)
        #expect(withMaths.darkPixels(in: box) > 40)
        #expect(formula.inkRects.count == formula.drawables.count)
        for ink in formula.inkRects where ink.width >= 1 && ink.height >= 0.5 {
            #expect(withMaths.inkedPixels(in: ink) > 0, "\(ink)")
        }
    }

    /// A typeset formula taller and deeper than the text around it sets its line's height, and its ink, a radical's
    /// strokes included, still lies a point (a whole pixel at any backing scale) inside the line box, inline and as a
    /// block, so a spoiler, the selection and the source view's region, all drawn from the line box, reach past its
    /// antialiased edges.
    @Test func typesetFormulaInkStaysAClearanceInsideItsLineBox() throws {
        // Arrange
        let inlineHTML = #"so <span data-mx-maths="\sqrt{\frac{\frac{a}{b}}{\frac{c}{d}}}">r</span> ok"#
        let blockHTML = #"<div data-mx-maths="\sum_{i=0}^{n} \frac{\sqrt{a_i}}{b_i}">s</div>"#

        // Act
        let inline = try Self.inkMargins(of: TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: inlineHTML)))
        let block = try Self.inkMargins(of: TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: blockHTML)))

        // Assert
        let clearance = 1.0
        #expect(inline.above >= clearance - 0.001, "\(inline)")
        #expect(abs(inline.below - clearance) < 0.001, "\(inline)")
        #expect(block.above >= clearance - 0.001, "\(block)")
        #expect(block.below >= clearance - 0.001, "\(block)")
    }

    /// The spoilers inside a typeset formula's fallback are not drawn, so they are not counted, open or closed: the
    /// spoiler after the formula is the first, and a closed `details` block with typeset formulas does not shift it.
    @Test func spoilersInsideTypesetFormulasAreNotCounted() throws {
        // Arrange
        let inline = #"<span data-mx-maths="y"><span data-mx-spoiler>a</span></span> <span data-mx-spoiler>b</span>"#
        let details = """
            <details><summary>S</summary><div data-mx-maths="p"><span data-mx-spoiler>a</span></div>\
            <table><tr><td><div data-mx-maths="r"><span data-mx-spoiler>c</span></div></td></tr></table></details>\
            <span data-mx-spoiler>d</span>
            """

        // Act
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: inline))
        let closed = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: details))
        let opened = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: details, details: .expanded([DetailsID(ordinal: 0)])))

        // Assert
        #expect(prepared.interactiveRegions.map(\.target) == [.spoiler(SpoilerID(ordinal: 0))])
        #expect(prepared.interactiveRegions.map { prepared.text(in: $0.range) } == ["b"])
        let closedSpoilers = closed.interactiveRegions.filter { if case .spoiler = $0.target { true } else { false } }
        let openSpoilers = opened.interactiveRegions.filter { if case .spoiler = $0.target { true } else { false } }
        #expect(closedSpoilers.map(\.target) == [.spoiler(SpoilerID(ordinal: 0))])
        #expect(openSpoilers.map(\.target) == [.spoiler(SpoilerID(ordinal: 0))])
        #expect(opened.maths.map(\.presentation) == [.typeset, .typeset])
    }

    /// Sources that could make the typesetter recurse or grow without bound, and macro definitions, are refused, so
    /// those formulas show their fallback (the security warning of `instant_messaging.md`).
    @Test func unboundedOrMacroSourcesFallBack() {
        // Arrange
        let sources = [
            String(repeating: "{", count: 40) + "x" + String(repeating: "}", count: 40),
            String(repeating: "x", count: MathsParser.maximumLength + 1),
            String(repeating: #"\frac"#, count: 40) + "12",
            String(repeating: "x+", count: MathsParser.maximumNodes) + "x",
            #"\def\a{\a}\a"#, #"\newcommand{\x}{y}\x"#, #"\input{/etc/passwd}"#, "", "   ",
        ]

        // Act
        let typesets = sources.map { MathsFormula.typesets($0) }

        // Assert
        #expect(typesets == Array(repeating: false, count: sources.count))
        #expect(MathsFormula.typesets(String(repeating: "{", count: 20) + "x" + String(repeating: "}", count: 20)))
    }

    /// A formula wider than its column is set smaller so it fits, down to half its size.
    @Test func formulaWiderThanItsColumnShrinksToFit() throws {
        // Arrange
        let source = #"a+b+c+d+e+f+g+h+i+j+k+l+m+n+o+p"#
        let metrics = StyleMetrics(sheet: .standard)

        // Act
        let roomy = try MathsFormula.typeset(source, mode: .inline, size: 13, color: .context, metrics: metrics, availableWidth: 10_000)
        let narrow = try MathsFormula.typeset(source, mode: .inline, size: 13, color: .context, metrics: metrics, availableWidth: roomy.box.width * 0.8)
        let tiny = try MathsFormula.typeset(source, mode: .inline, size: 13, color: .context, metrics: metrics, availableWidth: 10)

        // Assert
        #expect(narrow.box.width < roomy.box.width * 0.85)
        #expect(narrow.box.width > roomy.box.width * 0.7)
        #expect(abs(tiny.box.width - roomy.box.width / 2) < roomy.box.width * 0.05)
    }

    /// The room between the ink of `prepared`'s first formula and the edges of the line box it sits in.
    private static func inkMargins(of prepared: PreparedText) throws -> InkMargins {
        let box = try #require(prepared.maths.first?.rects.first)
        let formula = try #require(prepared.formulas.first)
        let inked = formula.inkRects.filter { $0.height > 0 }
        let top = try #require(inked.map(\.y).min())
        let bottom = try #require(inked.map(\.maxY).max())
        return InkMargins(above: top - box.y, below: box.maxY - bottom)
    }

    /// `prepared` drawn into a white bitmap one pixel per point, in black, with the text's flipped coordinates: the lines
    /// always, the formulas when `maths` is true.
    private static func render(_ prepared: PreparedText, width: Int, height: Int, maths: Bool) throws -> Bitmap {
        let canvas = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .useSoftwareRenderer: true])
        let white = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let blank = try #require(canvas.createCGImage(white, from: white.extent, format: .RGBA8, colorSpace: space))
        let rep = NSBitmapImageRep(cgImage: blank)
        let graphics = try #require(NSGraphicsContext(bitmapImageRep: rep))
        let context = graphics.cgContext
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        context.saveGState()
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for line in prepared.lines {
            context.textPosition = CGPoint(x: line.origin.x, y: line.origin.y)
            CTLineDraw(line.line, context)
        }
        context.restoreGState()
        if maths {
            prepared.drawMaths(in: context)
        }
        graphics.flushGraphics()
        let image = try #require(rep.cgImage)
        let data = try #require(image.dataProvider?.data as Data?)
        return Bitmap(width: image.width, height: image.height, bytesPerRow: image.bytesPerRow, bytes: [UInt8](data))
    }
}

/// The room between a formula's ink and the top and bottom of its line box.
private struct InkMargins {
    /// From the line box's top to the ink's top.
    let above: Double
    /// From the ink's bottom to the line box's bottom.
    let below: Double
}

/// An RGBA bitmap read back as bytes, row 0 at the top.
private struct Bitmap {
    /// Columns.
    let width: Int
    /// Rows.
    let height: Int
    /// Bytes per row.
    let bytesPerRow: Int
    /// The pixels.
    let bytes: [UInt8]

    /// How many pixels whose centres lie in `rect` are darker than mid grey.
    func darkPixels(in rect: LayoutRect) -> Int {
        pixels(in: rect, darkerThan: 128)
    }

    /// The pixels of `rect` with any ink: a fraction bar thinner than a pixel that straddles two rows inks each of them
    /// only partly, where Lato's maths axis puts it.
    func inkedPixels(in rect: LayoutRect) -> Int {
        pixels(in: rect, darkerThan: 224)
    }

    /// The pixels of `rect` whose red channel is below `threshold`.
    private func pixels(in rect: LayoutRect, darkerThan threshold: UInt8) -> Int {
        let columns = max(Int(rect.x.rounded(.down)), 0)..<min(Int(rect.maxX.rounded(.up)), width)
        let rows = max(Int(rect.y.rounded(.down)), 0)..<min(Int(rect.maxY.rounded(.up)), height)
        guard !columns.isEmpty, !rows.isEmpty else {
            return 0
        }
        return rows.reduce(0) { count, row in
            count + columns.filter { column in bytes[row * bytesPerRow + column * 4] < threshold }.count
        }
    }
}
