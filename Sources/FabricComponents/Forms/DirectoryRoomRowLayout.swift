package import AppKit

/// The row geometry of public rooms and space results (DESIGN.md 3.16.1 and 3.16.3).
@MainActor
package enum DirectoryRoomRowLayout {
    /// A room avatar or monogram.
    package static let portraitSide: CGFloat = 36
    /// The join-rule glyph before the room name.
    package static let joinGlyphSize: CGFloat = 12.5
    /// The room title's text size.
    package static let titleSize: CGFloat = 14
    /// The size of an outcome caption or refusal.
    package static let captionSize: CGFloat = 12.5
    /// The gap beside the join-rule glyph.
    package static let titleGap: CGFloat = 4
    /// The distance between the visible text lines.
    package static let lineGap: CGFloat = 3
    /// The gap between trailing row actions.
    package static let actionGap: CGFloat = 8
    /// An ordinary row's height.
    private static let regularHeight: CGFloat = 64
    /// The height of a row without a caption, for the lists that size themselves to their rows.
    package static var regularRowHeight: CGFloat { regularHeight }
    /// A row with a third line, including a join refusal.
    private static let captionHeight: CGFloat = 82
    /// Left and right insets of the row.
    private static let edge: CGFloat = 16
    /// Separates the title column from the portrait and actions.
    private static let columnGap: CGFloat = 12

    /// Aligns the portrait, all text lines and the actions. A visible caption gets the taller row measure.
    package static func install(in row: NSView, portrait: NSView, text: NSView, actions: NSView, hasCaption: Bool) {
        portrait.translatesAutoresizingMaskIntoConstraints = false
        for part in [portrait, text, actions] {
            row.addSubview(part)
        }
        actions.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: hasCaption ? captionHeight : regularHeight),
            portrait.widthAnchor.constraint(equalToConstant: portraitSide),
            portrait.heightAnchor.constraint(equalToConstant: portraitSide),
            portrait.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: edge),
            portrait.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            text.leadingAnchor.constraint(equalTo: portrait.trailingAnchor, constant: columnGap),
            text.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            text.trailingAnchor.constraint(lessThanOrEqualTo: actions.leadingAnchor, constant: -columnGap),
            actions.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -edge),
            actions.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
    }
}
