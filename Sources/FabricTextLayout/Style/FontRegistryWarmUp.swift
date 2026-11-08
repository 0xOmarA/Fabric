internal import CoreText
internal import Foundation

/// The one serial font creation a process makes before any layout, so the process's first font requests are
/// never made by many threads at once.
///
/// Verified on this machine (macOS 27, W3.5): when the first Core Text font requests of a fresh process come from
/// every thread of the cooperative pool at once, each thread can block forever in libFontRegistry's synchronous
/// XPC request to `fontd` (`XTCopyFontWithName`, reached from font fallback inside
/// `CTTypesetterCreateWithAttributedString`): 4 of 6 cold runs of a 10,000-item parallel `measure` hung, and so
/// did 5 of 8 when every child task made the warm-up font itself. Creating one system font before fanning out
/// avoided the hang in every run (twelve concurrent batches included), later fallbacks to fonts the process had
/// not used yet included.
///
/// `ready` is a lazily initialised global: Swift runs its initialiser exactly once, on first access, while any
/// other thread that reaches it waits; nothing runs at load time (ES 1.1: no static initialiser with side
/// effects at load). `LayoutResources.font(for:)` reads it, so every layout path passes through here before its first
/// Core Text call; the `@concurrent` entry points reach it first through `FontRegistryGate`, so concurrent async
/// callers suspend instead of occupying pool threads while it runs. The created font is dropped; what persists
/// is Core Text's own per-process state.
///
/// Formulas (W12.6) reach fonts the body text never does: the maths alphanumerics, operators, arrows and delimiters
/// come from Core Text's cascade (STIX Two Math and its siblings), and a parallel batch of formulas would make those
/// first fallback requests from every thread at once, the pattern above. So the warm-up also typesets one line of
/// maths characters, which makes each of those fallback fonts serially, before any formula is laid out.
enum FontRegistryWarmUp {
    /// Reached once the warm-up font and the maths fallback fonts have been created; reading it is free after the
    /// first time.
    static let ready: Void = warmUp()

    /// Registers Fabric's faces (`Typeface`), creates the body face, then typesets `mathsSample` in it so its fallback
    /// fonts are made too.
    private static func warmUp() {
        Typeface.registerBundledFaces()
        let font = Typeface.font(weight: .regular, slant: .upright, size: 13)
        let string = NSMutableAttributedString(string: mathsSample)
        CFAttributedStringSetAttribute(
            string as CFMutableAttributedString, CFRange(location: 0, length: string.length), kCTFontAttributeName, font)
        _ = CTLineGetGlyphCount(CTLineCreateWithAttributedString(string))
    }

    /// One character of each maths repertoire the typesetter draws: italic, bold, double-struck, script and fraktur
    /// letters, italic Greek, large operators, integrals, relations, arrows, delimiters, primes and accents.
    private static let mathsSample =
        "\u{1D465}\u{1D6FC}\u{1D400}\u{1D538}\u{211D}\u{1D49C}\u{1D504}\u{2211}\u{220F}\u{222B}\u{222C}\u{222E}\u{2A01}"
        + "\u{2264}\u{2260}\u{2192}\u{27F9}\u{27E8}\u{27E9}\u{2016}\u{230A}\u{221A}\u{221E}\u{2032}\u{02C6}\u{2212}"
}

/// Serialises the first font request of the `@concurrent` entry points (`FontRegistryWarmUp`) without blocking.
///
/// An actor runs one caller at a time and the others suspend, so however many batches start at once in a cold
/// process, one pool thread creates the warm-up font while the rest stay free; afterwards `open()` returns at
/// once.
actor FontRegistryGate {
    /// The process's gate.
    static let shared = FontRegistryGate()

    /// Makes sure the warm-up font exists.
    func open() {
        FontRegistryWarmUp.ready
    }
}
