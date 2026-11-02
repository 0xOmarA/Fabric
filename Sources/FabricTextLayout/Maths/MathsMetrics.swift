internal import CoreText
internal import Foundation

/// The font parameters of TeX's maths typesetting at one style size (TeXbook Appendix G, the σ and ξ parameters).
///
/// TeX reads them from its maths fonts; Fabric sets maths in the body font, so the shifts and clearances are
/// Computer Modern's (`cmsy10` and `cmex10`) as fractions of the em, while the x-height and the maths axis come from
/// the body font itself, so formulas sit on the same axis as the `+` and `−` of the text around them. Every value is
/// a pure function of the size and the sheet, which keeps measurement deterministic.
struct MathsMetrics {
    /// The em of the style's size.
    let size: Double
    /// The formula's base size (text style), which fixes the rule thickness as plain TeX's single `cmex10` does.
    let baseSize: Double
    /// The body font's x-height at `size` (σ5).
    let xHeight: Double
    /// The height of the maths axis above the baseline (σ22): the middle of the body font's minus sign.
    let axisHeight: Double

    /// One maths unit, an eighteenth of the em.
    var mu: Double { size / 18 }
    /// The default rule thickness (ξ8): fraction bars and radical overbars, at least half a point so it is never
    /// thinner than a pixel on a Retina display.
    var ruleThickness: Double { max(baseSize * 0.04, 0.5) }
    /// Numerator shift in display style (σ8).
    var num1: Double { size * 0.677 }
    /// Numerator shift in other styles with a bar (σ9).
    var num2: Double { size * 0.394 }
    /// Numerator shift without a bar (σ10).
    var num3: Double { size * 0.444 }
    /// Denominator shift in display style (σ11).
    var denom1: Double { size * 0.686 }
    /// Denominator shift in other styles (σ12).
    var denom2: Double { size * 0.345 }
    /// Superscript shift in display style (σ13).
    var sup1: Double { size * 0.413 }
    /// Superscript shift in other uncramped styles (σ14).
    var sup2: Double { size * 0.363 }
    /// Superscript shift in cramped styles (σ15).
    var sup3: Double { size * 0.289 }
    /// Subscript shift without a superscript (σ16).
    var sub1: Double { size * 0.150 }
    /// Subscript shift with a superscript (σ17).
    var sub2: Double { size * 0.247 }
    /// How far below a box's top its superscript's baseline may sit (σ18).
    var supDrop: Double { size * 0.386 }
    /// How far below a box's bottom its subscript's baseline drops (σ19).
    var subDrop: Double { size * 0.050 }
    /// The size of a binomial's delimiters in display style (σ20).
    var delim1: Double { size * 2.39 }
    /// The size of a binomial's delimiters in other styles (σ21).
    var delim2: Double { size * 1.01 }
    /// The least space above a limit (ξ9).
    var bigOpSpacing1: Double { baseSize * 0.111 }
    /// The least space below a limit (ξ10).
    var bigOpSpacing2: Double { baseSize * 0.167 }
    /// The least distance from an operator to an upper limit's baseline (ξ11).
    var bigOpSpacing3: Double { baseSize * 0.2 }
    /// The least distance from an operator to a lower limit's baseline (ξ12).
    var bigOpSpacing4: Double { baseSize * 0.6 }
    /// The padding above and below limits (ξ13).
    var bigOpSpacing5: Double { baseSize * 0.1 }
    /// The space after a script (`\scriptspace`, 0.5 pt at 10 pt).
    var scriptSpace: Double { baseSize * 0.05 }
    /// The width of a null delimiter (`\nulldelimiterspace`, 1.2 pt at 10 pt), on both sides of a fraction.
    var nullDelimiterSpace: Double { baseSize * 0.12 }
    /// How much shorter than its content a growing delimiter may be (`\delimitershortfall`, 5 pt at 10 pt).
    var delimiterShortfall: Double { baseSize * 0.5 }
    /// The share of its content a growing delimiter covers at least (`\delimiterfactor` 901).
    var delimiterFactor: Double { 0.901 }

    /// The metrics of the body font at `size`, in a formula of base size `baseSize`, measured once per thread.
    static func of(size: Double, baseSize: Double, metrics: StyleMetrics) -> MathsMetrics {
        let font = MathsFontMeasure.measure(size: size, metrics: metrics)
        return MathsMetrics(size: size, baseSize: baseSize, xHeight: font.xHeight, axisHeight: font.axisHeight)
    }
}

/// The x-height and axis of the body font at one size, measured once per thread and size.
private struct MathsFontMeasure {
    /// The x-height.
    let xHeight: Double
    /// The middle of the minus sign's ink above the baseline.
    let axisHeight: Double

    /// The measure at `size`, from this thread's cache when it has it.
    static func measure(size: Double, metrics: StyleMetrics) -> MathsFontMeasure {
        let cache = MathsThreadCache.current
        if let cached = cache.measures[size] {
            return MathsFontMeasure(xHeight: cached.xHeight, axisHeight: cached.axisHeight)
        }
        let fontKey = FontKey(family: .text, weight: .regular, slant: .upright, size: size)
        let font = LayoutResources.font(for: fontKey)
        let minus = MathsGlyphRun(text: "\u{2212}", attributes: LayoutResources.attributes(for: .plain(fontKey), metrics: metrics))
        let xHeight = Double(CTFontGetXHeight(font))
        let axis = minus.inkTop > 0 ? (minus.inkTop - minus.inkBottom) / 2 : xHeight / 2
        cache.remember(MathsFontSizeMeasure(xHeight: xHeight, axisHeight: axis), for: size)
        return MathsFontMeasure(xHeight: xHeight, axisHeight: axis)
    }
}

/// A font size's measured x-height and axis, as the thread cache keeps it.
struct MathsFontSizeMeasure {
    /// The x-height.
    let xHeight: Double
    /// The axis height.
    let axisHeight: Double
}

/// One thread's maths measurements, kept in the thread's dictionary like `LayoutResources`' tables: the font sizes'
/// x-heights and axes, and the measured glyph runs, so a symbol met again (the same `+`, the same `𝑥`) is not typeset
/// again. Both tables are emptied when they reach their limits, which bounds a thread's memory whatever the formulas.
final class MathsThreadCache {
    /// The thread-dictionary key of the cache.
    private static let key = "app.fabric.textlayout.maths"
    /// The most font sizes kept; a sheet derives a handful.
    private static let sizeLimit = 64
    /// The most glyph runs kept.
    private static let runLimit = 2_048

    /// Measures by font size.
    private(set) var measures: [Double: MathsFontSizeMeasure] = [:]
    /// Glyph runs by text, font and colour.
    private(set) var runs: [MathsGlyphKey: MathsGlyphRun] = [:]
    /// How many glyph runs this thread has made: the typesetter's unit of Core Text work, which tests count.
    private(set) var runsMade = 0

    /// The calling thread's cache.
    static var current: MathsThreadCache {
        let dictionary = Thread.current.threadDictionary
        if let cache = dictionary[key] as? MathsThreadCache {
            return cache
        }
        let cache = MathsThreadCache()
        dictionary[key] = cache
        return cache
    }

    /// Keeps a size's measure.
    func remember(_ measure: MathsFontSizeMeasure, for size: Double) {
        if measures.count >= Self.sizeLimit {
            measures.removeAll(keepingCapacity: true)
        }
        measures[size] = measure
    }

    /// The run of `key`, made with `make` the first time.
    func run(for key: MathsGlyphKey, make: () -> MathsGlyphRun) -> MathsGlyphRun {
        if let cached = runs[key] {
            return cached
        }
        if runs.count >= Self.runLimit {
            runs.removeAll(keepingCapacity: true)
        }
        let made = make()
        runsMade += 1
        runs[key] = made
        return made
    }
}

/// What a measured glyph run depends on.
struct MathsGlyphKey: Hashable {
    /// The code points and face.
    let text: MathsGlyphText
    /// The run's attributes: font, size and colour.
    let attributes: TextAttributes
    /// The appearance, which decides the link colour.
    let appearance: Appearance
}
