package import SwiftUI
package import AppKit

/// The form's reading text uses the supplied font, ink, and line height without limiting its lines.
package struct FormReadingText: View {
    /// The displayed copy.
    private let text: String
    /// The selected form typography.
    private let font: NSFont
    /// The line pitch, if the role specifies one.
    private let lineHeight: CGFloat?
    /// The text's resolved ink.
    private let ink: Color

    /// Displays a resolved text role at its measured line pitch.
    package init(_ text: String, font: NSFont, lineHeight: CGFloat? = nil, ink: Color) {
        self.text = text
        self.font = font
        self.lineHeight = lineHeight
        self.ink = ink
    }

    /// The native line metrics stay unchanged when the role has no explicit pitch.
    package var body: some View {
        let native = font.ascender - font.descender + font.leading
        Text(text).font(Font(font)).foregroundStyle(ink).lineSpacing(max(0, (lineHeight ?? native) - native))
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The C69 shortcut pill shown within the form's help copy.
package struct FormShortcutKey: View {
    /// The size of the visible shortcut.
    package static let fontSize: CGFloat = 12
    /// The shortcut's horizontal padding.
    private static let horizontalInset: CGFloat = 4
    /// The shortcut's vertical padding.
    private static let verticalInset: CGFloat = 1
    /// The cap's corner radius.
    private static let radius: CGFloat = 4

    /// The shortcut's displayed title.
    private let key: String
    /// Resolved typography.
    private let font: NSFont
    /// Resolved title, plate and edge colours.
    private let colours: (ink: Color, fill: Color, edge: Color)

    /// Creates the cap in the host's theme.
    package init(_ key: String, font: NSFont, colours: (ink: Color, fill: Color, edge: Color)) {
        self.key = key
        self.font = font
        self.colours = colours
    }

    /// The plate and its inside edge share one continuous inset.
    package var body: some View {
        Text(key).font(Font(font)).foregroundStyle(colours.ink)
            .padding(.horizontal, Self.horizontalInset).padding(.vertical, Self.verticalInset)
            .background(RoundedRectangle(cornerRadius: Self.radius).fill(colours.fill))
            .overlay(RoundedRectangle(cornerRadius: Self.radius).strokeBorder(colours.edge, lineWidth: FormSectionMetrics.ruleHeight))
    }
}
