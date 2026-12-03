package import AppKit

/// The 28 pt one-line key/value pair used by the room's permissions overview.
@MainActor
package enum AppKitSettingsValueLayout {
    /// The Permissions sheet's body uses the existing wide form measure.
    package static let permissionSheetWidth: CGFloat = 520
    /// The body and trailing value both use the same 13 pt scale.
    package static let fontSize: CGFloat = 13
    /// The clearance between the value and label.
    private static let gap: CGFloat = 12

    /// Mounts a title and an optional value or action without changing their baseline or pitch.
    package static func install(in row: NSView, title: NSView, trailing: NSView?) {
        let interior = SurfaceInterior.settingsValue.installGuide(in: row)
        row.addSubview(title)
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(greaterThanOrEqualTo: interior.topAnchor),
            title.bottomAnchor.constraint(lessThanOrEqualTo: interior.bottomAnchor),
            title.leadingAnchor.constraint(equalTo: interior.leadingAnchor),
            title.centerYAnchor.constraint(equalTo: interior.centerYAnchor),
        ])
        guard let trailing else {
            title.trailingAnchor.constraint(lessThanOrEqualTo: interior.trailingAnchor).isActive = true
            return
        }
        row.addSubview(trailing)
        trailing.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            trailing.trailingAnchor.constraint(equalTo: interior.trailingAnchor),
            trailing.topAnchor.constraint(greaterThanOrEqualTo: interior.topAnchor),
            trailing.bottomAnchor.constraint(lessThanOrEqualTo: interior.bottomAnchor),
            trailing.centerYAnchor.constraint(equalTo: interior.centerYAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -gap),
        ])
    }
}
