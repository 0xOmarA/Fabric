import Testing

@testable import FabricTextLayout

/// The typesetter places fractions, scripts, roots and operators by the rules of the TeXbook's Appendix G (W12.6).
///
/// Oracle: Appendix G's rules with Computer Modern's parameters (`cmsy10`: sup2 0.363 em, sub1 0.150 em, sub2 0.247 em,
/// num1 0.677 em; the TeXbook's spacing table on page 170) written out here as numbers, and the system font's own
/// x-height and minus sign measured with Core Text, never the typesetter's own parameter values.
struct MathsTypesettingTests {
    /// Tolerance for positions computed in floating point.
    private static let epsilon = 0.01

    /// `\frac{a}{b}` puts the numerator above the bar and the denominator below, each at least three rule thicknesses
    /// away in display style; the bar is centred on the maths axis and exactly as wide as the wider part, which is
    /// flush with it while the narrower part is centred; a nested fraction sets its parts a style smaller, entirely
    /// above the outer bar.
    @Test func fractionsSetNumeratorOverDenominator() throws {
        // Arrange
        let theta = MathsProbe.ruleThickness

        // Act
        let simple = try MathsProbe.box(#"\frac{a}{b}"#)
        let wide = try MathsProbe.box(#"\frac{abc}{d}"#)
        let nested = try MathsProbe.box(#"\frac{\frac{a}{b}}{c}"#)

        // Assert
        let bar = try #require(MathsProbe.rules(in: simple).first)
        let numerator = MathsProbe.ink(of: try MathsProbe.glyph(MathsProbe.italic("a"), in: simple))
        let denominator = MathsProbe.ink(of: try MathsProbe.glyph(MathsProbe.italic("b"), in: simple))
        #expect(numerator.bottom >= bar.top + 3 * theta - Self.epsilon)
        #expect(denominator.top <= bar.y - 3 * theta + Self.epsilon)
        #expect(abs((bar.y + bar.top) / 2 - MathsProbe.axis()) < Self.epsilon)
        #expect(abs(bar.height - theta) < Self.epsilon)
        let wideBar = try #require(MathsProbe.rules(in: wide).first)
        let first = try MathsProbe.glyph(MathsProbe.italic("a"), in: wide)
        let last = try MathsProbe.glyph(MathsProbe.italic("c"), in: wide)
        let lone = try MathsProbe.glyph(MathsProbe.italic("d"), in: wide)
        #expect(abs(wideBar.x - first.x) < Self.epsilon)
        #expect(abs(wideBar.x + wideBar.width - (last.x + MathsProbe.advance(of: last))) < Self.epsilon)
        #expect(abs(lone.x + MathsProbe.advance(of: lone) / 2 - (wideBar.x + wideBar.width / 2)) < Self.epsilon)
        let bars = MathsProbe.rules(in: nested)
        #expect(bars.count == 2)
        let outer = try #require(bars.first)
        let inner = try #require(bars.last)
        #expect(inner.y > outer.top)
        #expect(inner.width < outer.width)
        #expect(try MathsProbe.glyph(MathsProbe.italic("a"), in: nested).size == MathsProbe.size * 0.7)
        #expect(try MathsProbe.glyph(MathsProbe.italic("c"), in: nested).size == MathsProbe.size)
    }

    /// `x^2` raises the 2 by TeX's sup2 (sup1 in display style) at script size, `x_i` lowers the i by sub1, `x_i^2`
    /// stacks both at the same x where the x ends, sub2 down and four rule thicknesses apart by rule 18e, and `e^{i\pi}`
    /// sets the whole group as the superscript.
    @Test func subAndSuperscriptsShiftAndShrink() throws {
        // Arrange
        let scriptSize = MathsProbe.size * 0.7
        let two = "2"

        // Act
        let squared = try MathsProbe.box("x^2", mode: .inline)
        let displaySquared = try MathsProbe.box("x^2", mode: .display)
        let indexed = try MathsProbe.box("x_i", mode: .inline)
        let both = try MathsProbe.box("x_i^2", mode: .inline)
        let euler = try MathsProbe.box(#"e^{i\pi}"#, mode: .inline)

        // Assert
        let base = try MathsProbe.glyph(MathsProbe.italic("x"), in: squared)
        let exponent = try MathsProbe.glyph(two, in: squared)
        #expect(exponent.size == scriptSize)
        #expect(abs(exponent.y - MathsProbe.size * 0.363) < Self.epsilon)
        #expect(abs(exponent.x - MathsProbe.advance(of: base)) < Self.epsilon)
        #expect(abs(try MathsProbe.glyph(two, in: displaySquared).y - MathsProbe.size * 0.413) < Self.epsilon)
        let index = try MathsProbe.glyph(MathsProbe.italic("i"), in: indexed)
        let indexInk = MathsProbe.ink(of: index)
        let expectedDrop = max(MathsProbe.size * 0.150, (indexInk.top - index.y) - MathsProbe.xHeight() * 4 / 5)
        #expect(index.size == scriptSize)
        #expect(abs(-index.y - expectedDrop) < Self.epsilon)
        let upper = try MathsProbe.glyph(two, in: both)
        let lower = try MathsProbe.glyph(MathsProbe.italic("i"), in: both)
        let expected = Self.rule18e(
            superscriptDepth: max(upper.y - MathsProbe.ink(of: upper).bottom, 0), subscriptHeight: MathsProbe.ink(of: lower).top - lower.y)
        #expect(upper.x == lower.x)
        #expect(abs(upper.y - expected.up) < Self.epsilon)
        #expect(abs(-lower.y - expected.down) < Self.epsilon)
        #expect(MathsProbe.ink(of: upper).bottom - MathsProbe.ink(of: lower).top >= 4 * MathsProbe.ruleThickness - Self.epsilon)
        let i = try MathsProbe.glyph(MathsProbe.italic("i"), in: euler)
        let pi = try MathsProbe.glyph("\u{1D70B}", in: euler)
        #expect(i.size == scriptSize && pi.size == scriptSize)
        #expect(i.y == pi.y && i.y > 0)
        #expect(pi.x > i.x)
    }

    /// `\sqrt{x}` draws the sign's strokes from below the radicand up to an overbar that covers the radicand with at
    /// least a rule thickness of clearance; the sign of `\sqrt{\frac{a}{b}}` is taller; `\sqrt[3]{x}` sets the 3 at
    /// script-script size in the sign's notch: left of the radicand, right of the sign's start, above its foot.
    @Test func rootsDrawTheRadicalOverTheRadicand() throws {
        // Arrange
        let theta = MathsProbe.ruleThickness

        // Act
        let root = try MathsProbe.box(#"\sqrt{x}"#, mode: .inline)
        let tall = try MathsProbe.box(#"\sqrt{\frac{a}{b}}"#, mode: .inline)
        let cube = try MathsProbe.box(#"\sqrt[3]{x}"#, mode: .inline)

        // Assert
        let radicand = try MathsProbe.glyph(MathsProbe.italic("x"), in: root)
        let radicandInk = MathsProbe.ink(of: radicand)
        let overbar = try #require(MathsProbe.rules(in: root).first)
        let strokes = MathsProbe.polygons(in: root).flatMap { $0 }
        let signTop = try #require(strokes.map(\.y).max())
        let signBottom = try #require(strokes.map(\.y).min())
        #expect(MathsProbe.polygons(in: root).count == 3)
        #expect(overbar.x <= radicand.x)
        #expect(overbar.x + overbar.width >= radicand.x + MathsProbe.advance(of: radicand) - Self.epsilon)
        #expect(overbar.y >= radicandInk.top + theta - Self.epsilon)
        #expect(abs(signTop - overbar.top) < theta)
        #expect(signBottom < radicandInk.bottom)
        let tallStrokes = MathsProbe.polygons(in: tall).flatMap { $0 }
        let tallHeight = try #require(tallStrokes.map(\.y).max()) - (try #require(tallStrokes.map(\.y).min()))
        #expect(tallHeight > signTop - signBottom + MathsProbe.size * 0.5)
        let degree = try MathsProbe.glyph("3", in: cube)
        let cubeRadicand = try MathsProbe.glyph(MathsProbe.italic("x"), in: cube)
        let cubeStrokes = MathsProbe.polygons(in: cube).flatMap { $0 }
        let signLeft = try #require(cubeStrokes.map(\.x).min())
        let foot = try #require(cubeStrokes.map(\.y).min())
        #expect(degree.size == MathsProbe.size * 0.5)
        #expect(degree.x + MathsProbe.advance(of: degree) <= cubeRadicand.x)
        #expect(degree.x + MathsProbe.advance(of: degree) > signLeft)
        #expect(MathsProbe.ink(of: degree).bottom > foot + MathsProbe.size * 0.2)
    }

    /// TeX's spacing table: a medium space (4 mu) around `+` and `\times`, a thick space (5 mu) around `=`, `\le`,
    /// `\neq` and `\to`, a thin space (3 mu) after `\sin` and `\log`, none after a unary minus or around a binary
    /// operation in a script; `\sum` takes its limits above and below in display style and beside in text style,
    /// `\int` beside in both, and `\prod` is larger in display style.
    @Test func operatorsAndRelationsTakeTeXSpacing() throws {
        // Arrange
        let medium = 4 * MathsProbe.mu()
        let thick = 5 * MathsProbe.mu()
        let thin = 3 * MathsProbe.mu()

        // Act
        let gaps = try [
            (#"a+b"#, "+"), (#"a\times b"#, "\u{00D7}"), (#"a=b"#, "="), (#"a\le b"#, "\u{2264}"), (#"a\neq b"#, "\u{2260}"),
            (#"a\to b"#, "\u{2192}"),
        ].map { source, symbol in try Self.gapsAround(symbol, in: try MathsProbe.box(source, mode: .inline)) }
        let sine = try MathsProbe.box(#"\sin x"#, mode: .inline)
        let logarithm = try MathsProbe.box(#"\log x"#, mode: .inline)
        let unary = try MathsProbe.box("-a", mode: .inline)
        let script = try MathsProbe.box("x^{a+b}", mode: .inline)
        let displaySum = try MathsProbe.box(#"\sum_{i=1}^{n} i"#, mode: .display)
        let textSum = try MathsProbe.box(#"\sum_{i=1}^{n} i"#, mode: .inline)
        let integral = try MathsProbe.box(#"\int_0^1 f"#, mode: .display)
        let displayProduct = try MathsProbe.box(#"\prod"#, mode: .display)
        let textProduct = try MathsProbe.box(#"\prod"#, mode: .inline)

        // Assert
        #expect(gaps.map(\.before) == gaps.map(\.after))
        #expect(gaps.prefix(2).allSatisfy { abs($0.before - medium) < Self.epsilon })
        #expect(gaps.suffix(4).allSatisfy { abs($0.before - thick) < Self.epsilon })
        for box in [sine, logarithm] {
            let name = try #require(box.items.compactMap { item -> MathsGlyphs? in
                if case .glyphs(let glyphs) = item, glyphs.text.count == 3 { glyphs } else { nil }
            }.first)
            let variable = try MathsProbe.glyph(MathsProbe.italic("x"), in: box)
            #expect(abs(variable.x - (name.x + MathsProbe.advance(of: name)) - thin) < Self.epsilon)
        }
        let minus = try MathsProbe.glyph("\u{2212}", in: unary)
        #expect(abs(try MathsProbe.glyph(MathsProbe.italic("a"), in: unary).x - MathsProbe.advance(of: minus)) < Self.epsilon)
        let scriptGaps = try Self.gapsAround("+", in: script)
        #expect(abs(scriptGaps.before) < Self.epsilon && abs(scriptGaps.after) < Self.epsilon)
        let sum = MathsProbe.ink(of: try MathsProbe.glyph("\u{2211}", in: displaySum))
        let upperLimit = MathsProbe.ink(of: try MathsProbe.glyph(MathsProbe.italic("n"), in: displaySum))
        let lowerLimit = MathsProbe.ink(of: try MathsProbe.glyph("1", in: displaySum))
        #expect(upperLimit.bottom > sum.top)
        #expect(lowerLimit.top < sum.bottom)
        #expect(abs(try MathsProbe.glyph(MathsProbe.italic("n"), in: displaySum).x + MathsProbe.advance(of: try MathsProbe.glyph(MathsProbe.italic("n"), in: displaySum)) / 2 - (try MathsProbe.glyph("\u{2211}", in: displaySum).x + MathsProbe.advance(of: try MathsProbe.glyph("\u{2211}", in: displaySum)) / 2)) < Self.epsilon)
        let textOperator = try MathsProbe.glyph("\u{2211}", in: textSum)
        #expect(try MathsProbe.glyph(MathsProbe.italic("n"), in: textSum).x >= textOperator.x + MathsProbe.advance(of: textOperator) - Self.epsilon)
        let integralSign = try MathsProbe.glyph("\u{222B}", in: integral)
        #expect(try MathsProbe.glyph("1", in: integral).x >= integralSign.x + MathsProbe.advance(of: integralSign) - Self.epsilon)
        #expect(try MathsProbe.glyph("0", in: integral).x >= integralSign.x + MathsProbe.advance(of: integralSign) - Self.epsilon)
        let large = MathsProbe.ink(of: try MathsProbe.glyph("\u{220F}", in: displayProduct))
        let small = MathsProbe.ink(of: try MathsProbe.glyph("\u{220F}", in: textProduct))
        #expect(large.top - large.bottom > (small.top - small.bottom) * 1.3)
    }

    /// TeX's rule 18 for a character with both scripts in text style, with `cmsy10`'s sup2 and sub2: the superscript
    /// raised by sup2, the subscript lowered by sub2, moved apart until four rule thicknesses separate them, and both
    /// raised again when the superscript's bottom is below four fifths of the x-height (rule 18e).
    private static func rule18e(superscriptDepth: Double, subscriptHeight: Double) -> Gaps {
        var up = max(MathsProbe.size * 0.363, superscriptDepth + MathsProbe.xHeight() / 4)
        var down = MathsProbe.size * 0.247
        let gap = (up - superscriptDepth) - (subscriptHeight - down)
        if gap < 4 * MathsProbe.ruleThickness {
            down += 4 * MathsProbe.ruleThickness - gap
            let lift = MathsProbe.xHeight() * 4 / 5 - (up - superscriptDepth)
            if lift > 0 {
                up += lift
                down -= lift
            }
        }
        return Gaps(up: up, down: down)
    }

    /// Glyph runs are measured once per thread and reused: a formula of ten terms makes at most one run per distinct
    /// symbol, the same formula with a hundred terms makes none more (the same count at n and 10n), and typesetting it
    /// again makes none.
    @Test func glyphRunsAreMeasuredOncePerThread() throws {
        // Arrange
        let cache = MathsThreadCache.current
        let ten = Array(repeating: "x+y", count: 10).joined(separator: "+")
        let hundred = Array(repeating: "x+y", count: 100).joined(separator: "+")

        // Act
        let before = cache.runsMade
        let shortBox = try MathsProbe.box(ten)
        let afterTen = cache.runsMade
        let longBox = try MathsProbe.box(hundred)
        let afterHundred = cache.runsMade
        _ = try MathsProbe.box(ten)
        let again = cache.runsMade

        // Assert
        #expect(afterTen - before <= 3)
        #expect(afterHundred == afterTen)
        #expect(again == afterTen)
        #expect(MathsProbe.glyphs(MathsProbe.italic("x"), in: shortBox).count == 10)
        #expect(MathsProbe.glyphs(MathsProbe.italic("x"), in: longBox).count == 100)
    }

    /// The space before and after the only glyph item showing `symbol`: from the end of the item before it to its
    /// start, and from its end to the start of the item after it.
    private static func gapsAround(_ symbol: String, in box: MathsBox) throws -> Gaps {
        let items = box.items.compactMap { item -> MathsGlyphs? in
            if case .glyphs(let glyphs) = item { glyphs } else { nil }
        }.sorted { $0.x < $1.x }
        let index = try #require(items.firstIndex { $0.text == symbol })
        let before = items[index - 1]
        let after = items[index + 1]
        let middle = items[index]
        return Gaps(up: middle.x - (before.x + MathsProbe.advance(of: before)), down: after.x - (middle.x + MathsProbe.advance(of: middle)))
    }
}

/// Two distances: the space before and after a symbol, or a superscript's rise and a subscript's drop.
private struct Gaps {
    /// Before the symbol, or the superscript's rise.
    let up: Double
    /// After the symbol, or the subscript's drop.
    let down: Double

    /// The space before the symbol.
    var before: Double { up }
    /// The space after the symbol.
    var after: Double { down }
}
