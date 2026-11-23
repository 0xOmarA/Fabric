package import AppKit

/// The 28 pt one-line key/value pair used by the room's permissions overview.
@MainActor
package enum AppKitSettingsValueLayout {
    /// The pitch of each policy, excluding the dividing rule.
    package static let pitch: CGFloat = 28
    /// The Permissions sheet's body uses the existing wide form measure.
    package static let permissionSheetWidth: CGFloat = 520
    /// The body and trailing value both use the same 13 pt scale.
    package static let fontSize: CGFloat = 13
    /// The clearance between the value and label.
    private static let gap: CGFloat = 12

    /// Mounts a title and an optional value or action without changing their baseline or pitch.
    package static func install(in row: NSView, title: NSView, trailing: NSView?, inset: CGFloat) {
        row.addSubview(title)
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: pitch),
            title.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: inset),
            title.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])
        guard let trailing else {
            title.trailingAnchor.constraint(lessThanOrEqualTo: row.trailingAnchor, constant: -inset).isActive = true
            return
        }
        row.addSubview(trailing)
        trailing.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            trailing.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -inset),
            trailing.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -gap),
        ])
    }
}
