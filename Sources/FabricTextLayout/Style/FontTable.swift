internal import CoreText
internal import Foundation
internal import Synchronization

/// Every font Fabric draws with, made once per face and size and read by every thread (`Typeface`): the views' fonts
/// on the main thread (`FabricFont`) and the layouts' on the pool (`LayoutResources`) come from this one table.
///
/// Creating a font by name asks Core Text to find the face (`CTFontCreateWithName`), work the font server may answer,
/// and the main thread of a test process was seen inside font creation for four minutes (2026-11-13) when every view
/// made its font by name on every call. Here each Lato face is made once from its bundled file and every size of it is a
/// copy of that font, as is Roboto Mono; only the system faces Fabric uses besides them (Apple Color Emoji, and Monaco
/// when Roboto Mono is missing) are found by name, once each per process, and their sizes copied likewise. A font is made inside the table's lock, so no two
/// threads ever make one at once and none is made twice; a thread that asks meanwhile waits for that one creation.
///
/// Apple documents Core Text's fonts as safe to use from several threads at once, but Swift does not mark `CTFont`
/// `Sendable`, so the table keeps each as a `KeptFont`, retained for the life of the process (`CoreTextBridge`, the
/// target's island of backbone 1.6). Only fonts are kept so; a Core Text layout object is never shared. The fonts are bounded by the faces and sizes Fabric draws, a few hundred at most.
///
/// ```swift
/// let body = FontTable.shared.font(.lato(.regular, size: 15)) { CTFontCreateCopyWithAttributes(file, 15, nil, nil) }
/// ```
final class FontTable: Sendable {
    /// The process's table.
    static let shared = FontTable()

    /// The fonts made so far, by face and size.
    private let fonts = Mutex<[FontTableKey: KeptFont]>([:])
    /// What the table was asked and made.
    private let tally = Mutex(FontTableCounts())

    /// An empty table; the process's is `shared`.
    init() {}

    /// The font of `key`, made by `make` (inside the table's lock) the first time it is asked for; whether this call made
    /// it. `make` must not ask the table for a font: the lock is not re-entrant. A request for a face's base (the font
    /// its sizes copy) is not counted as a request, since it is never a font something draws with.
    func font(_ key: FontTableKey, make: () -> CTFont) -> (font: CTFont, made: Bool) {
        let found = fonts.withLock { table -> (kept: KeptFont, made: Bool) in
            if let kept = table[key] {
                return (kept, false)
            }
            let kept = CoreTextBridge.keep(make())
            table[key] = kept
            return (kept, true)
        }
        tally.withLock { counts in
            counts.requests += key.isBase ? 0 : 1
            counts.creations += found.made ? 1 : 0
        }
        return (found.kept.font, found.made)
    }

    /// The system face named `name` at `size`, found by name: the only creation by name Fabric makes, once per system
    /// face and process (`FontTableKey.systemBase`).
    func named(_ name: String, size: CGFloat) -> CTFont {
        tally.withLock { $0.creationsByName += 1 }
        return CTFontCreateWithName(name as CFString, size, nil)
    }

    /// What the table was asked and made so far.
    var counts: FontTableCounts {
        tally.withLock { $0 }
    }
}

/// A font of the table: a face and a size.
enum FontTableKey: Hashable, Sendable {
    /// A Lato face at a size.
    case lato(LatoFace, size: CGFloat)
    /// Lato of a weight with tabular digits at a size.
    case tabularDigits(LatoWeight, size: CGFloat)
    /// The code face at a size.
    case monospaced(size: CGFloat)
    /// Roboto Mono made from its file, which its sizes copy.
    case monospacedFile
    /// Apple Color Emoji at a size.
    case emoji(size: CGFloat)
    /// A Lato face made from its file, which its sizes copy.
    case latoFile(LatoFace)
    /// A system face found by name (the emoji face, Monaco), which its sizes copy.
    case systemBase(name: String)
    /// The system font standing in for a Lato weight and slant that is not registered, at a size.
    case fallback(LatoWeight, LatoSlant, size: CGFloat)

    /// Whether the key names a face's base, the font its sizes copy, rather than a font something draws with.
    var isBase: Bool {
        switch self {
        case .latoFile, .systemBase, .monospacedFile: true
        case .lato, .tabularDigits, .monospaced, .emoji, .fallback: false
        }
    }
}

/// What a `FontTable` was asked and made.
nonisolated package struct FontTableCounts: Sendable, Equatable {
    /// Fonts asked for to draw with (a face's base, which its sizes copy, is not counted).
    package var requests = 0
    /// Fonts made: the requests the table could not answer from what it held, and the bases they copy.
    package var creations = 0
    /// Fonts found by name (a system face's base), counted in `creations` too.
    package var creationsByName = 0

    /// No request yet.
    package init() {}

    /// The counts since `earlier`.
    package func since(_ earlier: FontTableCounts) -> FontTableCounts {
        var difference = FontTableCounts()
        difference.requests = requests - earlier.requests
        difference.creations = creations - earlier.creations
        difference.creationsByName = creationsByName - earlier.creationsByName
        return difference
    }
}
