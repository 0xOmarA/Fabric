import AppKit

/// The design system may name colours, sizes and symbols: it is where the roles live.
enum Tokens {
    /// A role's colour.
    static let failure = NSColor.systemRed
    /// A role's font.
    static let body = NSFont.systemFont(ofSize: 13)
    /// A role's symbol.
    static let warning = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
}
