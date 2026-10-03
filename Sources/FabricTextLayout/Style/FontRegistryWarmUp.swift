internal import CoreText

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
enum FontRegistryWarmUp {
    /// Reached once the warm-up font has been created; reading it is free after the first time.
    static let ready: Void = {
        _ = CTFontCreateUIFontForLanguage(.system, 13, nil)
    }()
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
