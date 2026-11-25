package import AppKit

/// A Settings person row places its picture, words and optional role or action on one measured line.
@MainActor
package enum AppKitSettingsPersonLayout {
    /// Appearance of a member in a Settings section.
    package enum Variant: Equatable {
        /// Banned People shows the reason and attribution below a member.
        case moderation
        /// Roles shows a compact member and permission pill.
        case role

        /// The side of the portrait.
        package var portraitSide: CGFloat { self == .role ? 20 : 28 }
        /// The minimum pitch of this row.
        package var pitch: CGFloat { self == .role ? 36 : 52 }
        /// The gap below the member's title for rows with detail.
        package var detailGap: CGFloat { 2 }
        /// The size of the member's title.
        package var titleSize: CGFloat { 14 }
        /// The size of each detail line under a banned person.
        package var detailSize: CGFloat { 12.5 }
        /// The most lines a detail line (a ban's reason) wraps over before it ends in an ellipsis: enough for a reason of a
        /// few sentences to show whole (C-394).
        package var detailLines: Int { 6 }
    }

    /// The role capsule's words, across read-only and actionable rows.
    package static let roleFontSize: CGFloat = 12

    /// The space from the portrait and from any trailing controls to the words.
    private static let textClearance: CGFloat = 12
    /// The shortest clearance above a wrapping moderation caption.
    private static let topInset: CGFloat = 8
    /// Gap between a role's Edit action and its badge.
    private static let accessoryGap: CGFloat = 8

    /// Fits one or more trailing controls into the same reserved column.
    package static func accessoryGroup(_ views: [NSView]) -> NSView? {
        guard let first = views.first else { return nil }
        guard views.count > 1 else { return first }
        let group = NSStackView(views: views)
        group.orientation = .horizontal
        group.alignment = .centerY
        group.spacing = accessoryGap
        group.translatesAutoresizingMaskIntoConstraints = false
        return group
    }

    /// Installs the current row without changing its picture or action when the enclosing card narrows.
    package static func install(
        in row: NSView, variant: Variant, portrait: NSView, words: NSView, accessory: NSView?, inset: CGFloat
    ) {
        row.addSubview(portrait)
        row.addSubview(words)
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: variant.pitch),
            portrait.widthAnchor.constraint(equalToConstant: variant.portraitSide),
            portrait.heightAnchor.constraint(equalToConstant: variant.portraitSide),
            portrait.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: inset),
            portrait.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            words.leadingAnchor.constraint(equalTo: portrait.trailingAnchor, constant: textClearance),
            words.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            words.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: topInset),
        ])
        if let accessory {
            row.addSubview(accessory)
            NSLayoutConstraint.activate([
                accessory.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -inset),
                accessory.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                words.trailingAnchor.constraint(lessThanOrEqualTo: accessory.leadingAnchor, constant: -textClearance),
            ])
        } else {
            words.trailingAnchor.constraint(lessThanOrEqualTo: row.trailingAnchor, constant: -inset).isActive = true
        }
    }

    /// Mounts the controls kit's passive capsule using the measured role badge size.
    package static func roleBadge(_ title: String, font: NSFont, colours: @escaping @MainActor (NSAppearance) -> CountBadgeColours) -> NSView {
        let style = CountBadgeStyle.notification(height: 20, minimumWidth: 20, padding: 8)
        let badge = CountBadgeView(style: style, colours: colours)
        badge.show(style: style, digits: CountBadgeText(title, font: font))
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.widthAnchor.constraint(equalToConstant: badge.fittingSize.width).isActive = true
        badge.heightAnchor.constraint(equalToConstant: style.height).isActive = true
        return badge
    }
}
