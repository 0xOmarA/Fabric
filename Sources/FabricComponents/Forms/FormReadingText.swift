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

/// The C69 shortcut pill shown within the form's help copy, or a larger cap of the shortcuts panel.
package struct FormShortcutKey: View {
    /// The size of the visible shortcut.
    package static let fontSize: CGFloat = 12

    /// A cap's insets, corner and least size.
    package struct Shape: Sendable {
        /// Space either side of the key's name.
        package let horizontalInset: CGFloat
        /// Space over and under the key's name.
        package let verticalInset: CGFloat
        /// The corner radius.
        package let radius: CGFloat
        /// The least width.
        package let minWidth: CGFloat
        /// The least height.
        package let minHeight: CGFloat
        /// Whether the plate has an inside edge.
        package let edged: Bool

        /// A cap of these measurements.
        package init(horizontalInset: CGFloat, verticalInset: CGFloat, radius: CGFloat, minWidth: CGFloat = 0, minHeight: CGFloat = 0, edged: Bool = true) {
            self.horizontalInset = horizontalInset
            self.verticalInset = verticalInset
            self.radius = radius
            self.minWidth = minWidth
            self.minHeight = minHeight
            self.edged = edged
        }

        /// The pill within help copy.
        package static let pill = Shape(horizontalInset: 4, verticalInset: 1, radius: 4)
    }

    /// The shortcut's displayed title.
    private let key: String
    /// Resolved typography.
    private let font: NSFont
    /// Resolved title, plate and edge colours.
    private let colours: (ink: Color, fill: Color, edge: Color)
    /// The cap's measurements.
    private let shape: Shape

    /// Creates the cap in the host's theme.
    package init(_ key: String, font: NSFont, colours: (ink: Color, fill: Color, edge: Color), shape: Shape = .pill) {
        self.key = key
        self.font = font
        self.colours = colours
        self.shape = shape
    }

    /// The plate and its inside edge share one continuous inset.
    package var body: some View {
        Text(key).font(Font(font)).foregroundStyle(colours.ink).lineLimit(1)
            .padding(.horizontal, shape.horizontalInset).padding(.vertical, shape.verticalInset)
            .frame(minWidth: shape.minWidth, minHeight: shape.minHeight)
            .background(RoundedRectangle(cornerRadius: shape.radius).fill(colours.fill))
            .overlay(RoundedRectangle(cornerRadius: shape.radius).strokeBorder(shape.edged ? colours.edge : .clear, lineWidth: FormSectionMetrics.ruleHeight))
    }
}
