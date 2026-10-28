import AppKit

/// A row that takes its colours, fonts and symbols from the design system, and a colour built from message data.
final class Row {
    /// The label.
    let label = NSTextField()

    /// Styles the label; the words in this string ("NSColor.systemRed", systemImage: "x") are not code.
    func style(red: UInt8) {
        label.textColor = FabricColor.color(.secondaryLabel)
        label.font = FabricFont.font(.rowPreview)
        label.font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        label.backgroundColor = NSColor(srgbRed: CGFloat(red) / 255, green: 0, blue: 0, alpha: 1)
        label.layer?.backgroundColor = NSColor.clear.cgColor
        let image = NSImage(systemSymbolName: FabricSymbol.name(.warning), accessibilityDescription: nil)
        _ = image
    }
}
