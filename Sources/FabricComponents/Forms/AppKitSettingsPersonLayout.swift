package import AppKit

/// A Settings person row places its picture, words and optional role or action on one measured line.
@MainActor
package enum AppKitSettingsPersonLayout {
    /// Appearance of a member in a Settings section.
    nonisolated package enum Variant: Equatable {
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
    /// Gap between a role's Edit action and its badge.
    private static let accessoryGap: CGFloat = 8

    /// Fits one or more trailing controls into the same reserved column.
    static func accessoryGroup(_ views: [NSView]) -> NSView? {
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
    static func install(in row: NSView, variant: Variant, portrait: NSView, words: NSView, accessory: NSView?) {
        let guide = SurfaceInterior.roomPerson(variant).installGuide(in: row)
        row.addSubview(portrait)
        row.addSubview(words)
        NSLayoutConstraint.activate([
            portrait.widthAnchor.constraint(equalToConstant: variant.portraitSide),
            portrait.heightAnchor.constraint(equalToConstant: variant.portraitSide),
            portrait.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            portrait.centerYAnchor.constraint(equalTo: guide.centerYAnchor),
            portrait.topAnchor.constraint(greaterThanOrEqualTo: guide.topAnchor),
            portrait.bottomAnchor.constraint(lessThanOrEqualTo: guide.bottomAnchor),
            words.leadingAnchor.constraint(equalTo: portrait.trailingAnchor, constant: textClearance),
            words.centerYAnchor.constraint(equalTo: guide.centerYAnchor),
            words.topAnchor.constraint(greaterThanOrEqualTo: guide.topAnchor),
            words.bottomAnchor.constraint(lessThanOrEqualTo: guide.bottomAnchor),
        ])
        if let accessory {
            row.addSubview(accessory)
            NSLayoutConstraint.activate([
                accessory.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
                accessory.centerYAnchor.constraint(equalTo: guide.centerYAnchor),
                accessory.topAnchor.constraint(greaterThanOrEqualTo: guide.topAnchor),
                accessory.bottomAnchor.constraint(lessThanOrEqualTo: guide.bottomAnchor),
                words.trailingAnchor.constraint(lessThanOrEqualTo: accessory.leadingAnchor, constant: -textClearance),
            ])
        } else {
            words.trailingAnchor.constraint(lessThanOrEqualTo: guide.trailingAnchor).isActive = true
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

/// A card-owned person row. Its button, menu and VoiceOver action identify the same member.
package final class RoomSettingsMemberView: NSView {
    /// The canonical member identity.
    package let user: String
    /// The independent moderation or role action.
    package let button: NSButton?

    /// Mounts the resolved content inside the renderer's member layout.
    init(user: String, variant: AppKitSettingsPersonLayout.Variant, portrait: NSView, words: NSView,
         button: NSButton?, badge: NSView?, status: NSView?, spoken: String) {
        self.user = user
        self.button = button
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let accessory = AppKitSettingsPersonLayout.accessoryGroup([button, badge, status].compactMap { $0 })
        AppKitSettingsPersonLayout.install(in: self, variant: variant, portrait: portrait, words: words, accessory: accessory)
        if variant == .role { toolTip = user }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(spoken)
    }

    /// The renderer constructs member rows from the current room.
    required init?(coder: NSCoder) { nil }

    /// VoiceOver invokes the same native button as the pointer.
    override package func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard let button else { return nil }
        return [NSAccessibilityCustomAction(name: button.title) { [weak button] in
            button?.performClick(nil)
            return button != nil
        }]
    }

    /// The context menu acts on the member under the pointer.
    override package func menu(for event: NSEvent) -> NSMenu? {
        guard let button else { return nil }
        let menu = NSMenu()
        let item = NSMenuItem(title: button.title, action: #selector(NSButton.performClick(_:)), keyEquivalent: "")
        item.target = button
        menu.addItem(item)
        return menu
    }
}
