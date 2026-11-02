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
    /// The thread-dictionary key of the cache.
    private static let key = "app.fabric.textlayout.maths.fonts"

    /// The x-height.
    let xHeight: Double
    /// The middle of the minus sign's ink above the baseline.
    let axisHeight: Double

    /// The measure at `size`, from this thread's cache when it has it.
    static func measure(size: Double, metrics: StyleMetrics) -> MathsFontMeasure {
        let cache = MathsFontCache.current(key: key)
        if let cached = cache.measures[size] {
            return cached
        }
        let fontKey = FontKey(family: .text, weight: .regular, slant: .upright, size: size)
        let font = LayoutResources.font(for: fontKey)
        let attributes = LayoutResources.attributes(for: .plain(fontKey), metrics: metrics)
        let minus = MathsGlyphRun(text: "\u{2212}", attributes: attributes)
        let xHeight = Double(CTFontGetXHeight(font))
        let axis = minus.inkTop > 0 ? (minus.inkTop - minus.inkBottom) / 2 : xHeight / 2
        let measured = MathsFontMeasure(xHeight: xHeight, axisHeight: axis)
        cache.remember(measured, for: size)
        return measured
    }
}

/// One thread's measured font sizes, kept in the thread's dictionary like `LayoutResources`' tables.
private final class MathsFontCache {
    /// The most sizes kept before the cache is emptied; a sheet derives a handful.
    private static let limit = 64

    /// Measures by size.
    private(set) var measures: [Double: MathsFontMeasure] = [:]

    /// The calling thread's cache.
    static func current(key: String) -> MathsFontCache {
        let dictionary = Thread.current.threadDictionary
        if let cache = dictionary[key] as? MathsFontCache {
            return cache
        }
        let cache = MathsFontCache()
        dictionary[key] = cache
        return cache
    }

    /// Keeps a measure.
    func remember(_ measure: MathsFontMeasure, for size: Double) {
        if measures.count >= Self.limit {
            measures.removeAll(keepingCapacity: true)
        }
        measures[size] = measure
    }
}
