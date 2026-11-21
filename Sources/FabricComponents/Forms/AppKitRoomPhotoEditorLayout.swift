package import AppKit

/// The Name and Photo sheet's portrait and the available edit action.
@MainActor
package enum AppKitRoomPhotoEditorLayout {
    /// The room portrait uses the shared 96 pt profile role.
    package static let portraitSide: CGFloat = 96
    /// The existing outlined edit action overlaps the bottom edge of the portrait.
    package static let editHeight: CGFloat = 22

    /// Centres the portrait in the form and includes the edit action only while editing is allowed.
    package static func make(portrait: NSView, edit: NSView?) -> NSView {
        let group = NSView()
        group.translatesAutoresizingMaskIntoConstraints = false
        portrait.translatesAutoresizingMaskIntoConstraints = false
        group.addSubview(portrait)
        NSLayoutConstraint.activate([
            portrait.widthAnchor.constraint(equalToConstant: portraitSide),
            portrait.heightAnchor.constraint(equalToConstant: portraitSide),
            portrait.centerXAnchor.constraint(equalTo: group.centerXAnchor),
            portrait.topAnchor.constraint(equalTo: group.topAnchor),
        ])
        if let edit {
            edit.translatesAutoresizingMaskIntoConstraints = false
            group.addSubview(edit)
            NSLayoutConstraint.activate([
                edit.centerXAnchor.constraint(equalTo: portrait.centerXAnchor),
                edit.centerYAnchor.constraint(equalTo: portrait.bottomAnchor),
                group.bottomAnchor.constraint(equalTo: edit.bottomAnchor),
            ])
        } else {
            group.bottomAnchor.constraint(equalTo: portrait.bottomAnchor).isActive = true
        }
        return group
    }
}
