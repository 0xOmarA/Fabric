internal import CoreGraphics
internal import CoreText
internal import Foundation

/// The Core Text calls that take out-pointers, buffers or C callbacks: the one unsafe island of FabricTextLayout
/// (BB 1.6, lint L2).
///
/// Everything else in the target uses Core Text's value-returning functions, which strict memory safety accepts.
/// Each function here wraps one pointer-based call, returns Swift values, and keeps every pointer inside its own
/// scope, so no caller ever holds one.
///
/// Safety: every buffer Core Text fills is a local array sized from the run's glyph count or a local value, read only
/// inside its call; the colour is narrowed to `CGColor` and a run's font to `CTFont` only after the type identifier says
/// so; a run delegate's reference is retained once and released once, by the delegate's own deallocation callback or at once when
/// Core Text refuses the delegate; and a font `FontTable` keeps (`KeptFont`) is retained once and never released, so the
/// pointer a `KeptFont` holds names a live font for the life of the process, and only `keep(_:)` makes one.
///
/// `KeptFont` is how one font is used by several threads. Apple documents Core Text's font objects (`CTFont`,
/// `CTFontDescriptor`) as safe to use from several threads at once, and its layout objects (typesetter, framesetter,
/// line, run, frame) as not; Swift's checker knows neither and marks none `Sendable`. So only fonts ever go through
/// `KeptFont` (`keep(_:)` takes a `CTFont` and nothing else), never a layout object, which stays on the thread that made
/// it. `FontTableTests.aFaceAndSizeIsMadeOnceAndSharedByEveryThread` is the proof: eight threads asking at once get one
/// font object, made once.
enum CoreTextBridge {
    /// The typographic metrics of a line: `CTLineGetTypographicBounds` reports ascent, descent and leading
    /// through out-pointers.
    static func metrics(of line: CTLine) -> LineMetrics {
        var ascent = CGFloat.zero
        var descent = CGFloat.zero
        var leading = CGFloat.zero
        let width = unsafe CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        return LineMetrics(ascent: Double(ascent), descent: Double(descent), leading: Double(leading), width: Double(width))
    }

    /// The typographic metrics of a line as a CSS line box counts them: emoji among words with `emoji`'s ascent and
    /// descent, as Slack's inline emoji images sit inside a body line, and runs a fallback face sets not at all.
    static func metrics(of line: CTLine, emoji: (size: Double, ascent: Double, descent: Double)) -> LineMetrics {
        let whole = metrics(of: line)
        var ascent = 0.0
        var descent = 0.0
        var leading = 0.0
        var counted = false
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            guard let font = font(of: run) else { continue }
            let name = CTFontCopyPostScriptName(font) as String
            if name == Typeface.emojiName {
                if Double(CTFontGetSize(font)) >= emoji.size - 0.01 {
                    ascent = max(ascent, emoji.ascent)
                    descent = max(descent, emoji.descent)
                    counted = true
                }
                continue
            }
            guard Typeface.isFabricFace(name) else { continue }
            var runAscent = CGFloat.zero
            var runDescent = CGFloat.zero
            var runLeading = CGFloat.zero
            _ = unsafe CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), &runAscent, &runDescent, &runLeading)
            ascent = max(ascent, Double(runAscent))
            descent = max(descent, Double(runDescent))
            leading = max(leading, Double(runLeading))
            counted = true
        }
        return counted ? LineMetrics(ascent: ascent, descent: descent, leading: leading, width: whole.width) : whole
    }

    /// The largest ascent and descent of a line's monospaced runs, which an inline code chip wraps; nil when it has none.
    static func codeExtent(of line: CTLine) -> (ascent: Double, descent: Double)? {
        let runs = (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).compactMap(font(of:))
            .filter { CTFontGetSymbolicTraits($0).contains(.traitMonoSpace) }
        guard !runs.isEmpty else {
            return nil
        }
        return (runs.map { Double(CTFontGetAscent($0)) }.max() ?? 0, runs.map { Double(CTFontGetDescent($0)) }.max() ?? 0)
    }

    /// The string index, horizontal position and advance of every glyph of a run, read through the buffer
    /// functions `CTRunGetStringIndices`, `CTRunGetPositions` and `CTRunGetAdvances`.
    ///
    /// Positions are relative to the line's origin. Span and selection geometry are built from these, so a
    /// span inside a right-to-left run or across a ligature gets the glyphs it really covers.
    static func glyphExtents(of run: CTRun) -> [GlyphExtent] {
        let count = CTRunGetGlyphCount(run)
        guard count > 0 else {
            return []
        }
        let all = CFRange(location: 0, length: 0)
        var indices = [CFIndex](repeating: 0, count: count)
        var positions = [CGPoint](repeating: .zero, count: count)
        var advances = [CGSize](repeating: .zero, count: count)
        unsafe CTRunGetStringIndices(run, all, &indices)
        unsafe CTRunGetPositions(run, all, &positions)
        unsafe CTRunGetAdvances(run, all, &advances)
        return zip(indices, zip(positions, advances)).map { index, geometry in
            GlyphExtent(stringIndex: index, x: Double(geometry.0.x), advance: Double(geometry.1.width))
        }
    }

    /// The colour a run names in `kCTForegroundColorAttributeName`, nil when it names none (it draws in the context's
    /// fill). The attribute holds a `CGColor`, which Swift reads out of the dictionary only by an unchecked downcast after
    /// its type is checked.
    static func namedColor(of run: CTRun) -> CGColor? {
        let attributes = CTRunGetAttributes(run) as NSDictionary
        guard let value = attributes[kCTForegroundColorAttributeName] as CFTypeRef?, CFGetTypeID(value) == CGColor.typeID else {
            return nil
        }
        return unsafe unsafeDowncast(value, to: CGColor.self)
    }

    /// The font a run is set in (`kCTFontAttributeName`), nil when it names none. The attribute holds a `CTFont`, which
    /// Swift reads out of the dictionary only by an unchecked downcast after its type is checked.
    static func font(of run: CTRun) -> CTFont? {
        let attributes = CTRunGetAttributes(run) as NSDictionary
        guard let value = attributes[kCTFontAttributeName] as CFTypeRef?, CFGetTypeID(value) == CTFontGetTypeID() else {
            return nil
        }
        return unsafe unsafeDowncast(value, to: CTFont.self)
    }

    /// A paragraph style with an explicit base writing direction and, when `tabStops` is not empty, tab stops
    /// aligned to the writing direction at those positions; `CTParagraphStyleCreate` reads its settings through
    /// raw value pointers.
    ///
    /// The direction is explicit rather than natural so the bidi algorithm and the alignment the typesetter
    /// applies agree on it (`TextDirection.strongDirection(of:)`).
    static func paragraphStyle(direction: TextDirection, tabStops: [TextTab], tabInterval: Double = 0) -> CTParagraphStyle {
        var writingDirection: CTWritingDirection =
            switch direction {
            case .leftToRight: .leftToRight
            case .rightToLeft: .rightToLeft
            }
        var tabs = tabStops.map { tab -> CTTextTab in
            let alignment: CTTextAlignment =
                switch tab.alignment {
                case .natural: .natural
                case .center: .center
                case .right: .right
                }
            return CTTextTabCreate(alignment, tab.position, nil)
        } as CFArray
        var interval = CGFloat(tabInterval)
        return withUnsafeBytes(of: &writingDirection) { directionBytes in
            withUnsafeBytes(of: &tabs) { tabBytes in
                withUnsafeBytes(of: &interval) { intervalBytes in
                    guard let directionValue = directionBytes.baseAddress, let tabValue = tabBytes.baseAddress,
                        let intervalValue = intervalBytes.baseAddress
                    else {
                        return CTParagraphStyleCreate(nil, 0)
                    }
                    let directionSetting = unsafe CTParagraphStyleSetting(
                        spec: .baseWritingDirection, valueSize: directionBytes.count, value: directionValue)
                    let tabSetting = unsafe CTParagraphStyleSetting(spec: .tabStops, valueSize: tabBytes.count, value: tabValue)
                    let intervalSetting = unsafe CTParagraphStyleSetting(
                        spec: .defaultTabInterval, valueSize: intervalBytes.count, value: intervalValue)
                    // Core Text's own twelve stops would come before the interval, so a set interval brings its list, even empty.
                    let settings = unsafe [directionSetting] + (tabStops.isEmpty && tabInterval <= 0 ? [] : [tabSetting]) + (tabInterval > 0 ? [intervalSetting] : [])
                    return unsafe CTParagraphStyleCreate(settings, settings.count)
                }
            }
        }
    }

    /// A run delegate that reserves `size` for an inline object (a custom emoji image) sitting on the baseline.
    static func runDelegate(reserving size: LayoutSize) -> CTRunDelegate? {
        runDelegate(width: size.width, ascent: size.height, descent: 0)
    }

    /// A run delegate that reserves `width` and `ascent` above and `descent` below the baseline for an inline
    /// object: an image (no descent) or a typeset formula, whose depth goes below the baseline (W12.6).
    ///
    /// Core Text asks for the object's metrics through C callbacks that receive an opaque reference; the reference
    /// is a retained `ReservedExtent`, released by the delegate's own deallocation callback. `nil` only when Core
    /// Text refuses to create a delegate, in which case the object character is measured as an ordinary glyph.
    static func runDelegate(width: Double, ascent: Double, descent: Double) -> CTRunDelegate? {
        var callbacks = unsafe CTRunDelegateCallbacks(
            version: kCTRunDelegateVersion1,
            dealloc: { reference in unsafe Unmanaged<ReservedExtent>.fromOpaque(reference).release() },
            getAscent: { reference in unsafe CGFloat(Unmanaged<ReservedExtent>.fromOpaque(reference).takeUnretainedValue().ascent) },
            getDescent: { reference in unsafe CGFloat(Unmanaged<ReservedExtent>.fromOpaque(reference).takeUnretainedValue().descent) },
            getWidth: { reference in unsafe CGFloat(Unmanaged<ReservedExtent>.fromOpaque(reference).takeUnretainedValue().width) })
        let reference = unsafe Unmanaged.passRetained(ReservedExtent(width: width, ascent: ascent, descent: descent)).toOpaque()
        guard let delegate = unsafe CTRunDelegateCreate(&callbacks, reference) else {
            unsafe Unmanaged<ReservedExtent>.fromOpaque(reference).release()
            return nil
        }
        return delegate
    }

    /// `font` retained for the life of the process, as a value any thread may hold (`FontTable`): Apple documents Core
    /// Text's fonts as safe to use from several threads at once, but Swift does not mark `CTFont` `Sendable`, so a lock
    /// cannot hand one to another thread. Fonts only: never a layout object.
    static func keep(_ font: CTFont) -> KeptFont {
        KeptFont(bits: unsafe unsafeBitCast(Unmanaged.passRetained(font), to: UInt.self))
    }

    /// The font `kept` holds, unretained: `keep(_:)`'s retain keeps it alive for the life of the process. An
    /// `Unmanaged` reference is one pointer wide, so its bits come back as the reference `keep(_:)` made.
    fileprivate static func font(of kept: KeptFont) -> CTFont {
        unsafe unsafeBitCast(kept.bits, to: Unmanaged<CTFont>.self).takeUnretainedValue()
    }

    /// Registers the font file at `url` for this process (`CTFontManagerRegisterFontsForURL`, which reports a failure
    /// through an out-pointer); whether the face is registered now, by this call or an earlier one.
    static func registerFontForProcess(at url: URL) -> Bool {
        var error: Unmanaged<CFError>?
        let registered = unsafe CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
        guard !registered, let failure = unsafe error?.takeRetainedValue() else {
            return registered
        }
        return CFErrorGetCode(failure) == CTFontManagerError.alreadyRegistered.rawValue
    }
}

/// The extent a run delegate reports, kept alive by the delegate's reference until Core Text releases it.
private final class ReservedExtent {
    /// Width in points.
    let width: Double
    /// Height above the baseline in points.
    let ascent: Double
    /// Depth below the baseline in points.
    let descent: Double

    /// An extent of `width`, `ascent` and `descent`.
    init(width: Double, ascent: Double, descent: Double) {
        self.width = width
        self.ascent = ascent
        self.descent = descent
    }
}

/// A font retained for the life of the process (`CoreTextBridge.keep(_:)`), as a value any thread may hold: what
/// `FontTable` keeps behind its lock, since a `CTFont` is not `Sendable` although Apple documents fonts as safe to use
/// from several threads at once. Only the bridge makes one, from a font it retained, so `font` always names a live font;
/// it holds fonts only, never a Core Text layout object, which is not safe to share.
struct KeptFont: Sendable {
    /// The retained font's pointer, as bits.
    fileprivate let bits: UInt

    /// The kept font whose retained pointer is `bits`.
    fileprivate init(bits: UInt) {
        self.bits = bits
    }

    /// The font.
    var font: CTFont {
        CoreTextBridge.font(of: self)
    }
}
