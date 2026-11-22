package import AppKit
internal import FabricComponents

/// Name and Photo's Edit under the room's picture (3.18.2): its click opens the photo's menu, and the menu's Choose
/// Photo… is also the button's VoiceOver action. The class answers its actions itself, as the profile photo does: an
/// assistive application out of process lists only the actions a view's getter returns, and before this the button
/// offered only its press, which pops up a menu an outside client cannot read, so VoiceOver could not choose a room's
/// picture (row B11, 2026-11-16).
package final class RoomPhotoEditButton: FormButton {
    /// What Choose Photo… does; no action is offered while it is nil.
    package var choosePhoto: (@MainActor () -> Void)?
    /// Removes the current photo when the menu offers it.
    package var removePhoto: (@MainActor () -> Void)?

    /// The button's cell answers for it: an outside Accessibility client (VoiceOver, an automation) reaches a button's
    /// cell, not the button, so the actions have to be the cell's (`RoomPhotoEditCell`).
    override package class var cellClass: AnyClass? {
        get { RoomPhotoEditCell.self }
        set {}
    }

    /// The small outlined Edit of the sheet, 22 pt high.
    package static func make() -> RoomPhotoEditButton {
        let button = RoomPhotoEditButton(title: FormsCopy.edit, style: .smallOutlined)
        (button.cell as? RoomPhotoEditCell)?.button = button
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.heightAnchor.constraint(equalToConstant: ContentButtonMetrics.roomPhotoEditHeight),
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: button.intrinsicContentSize.width),
        ])
        button.setContentHuggingPriority(.required, for: .horizontal)
        return button
    }

    /// Choose Photo…, named as the menu names it: what the cell gives an outside client, and the button to one in
    /// process.
    override package func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard isEnabled else { return nil }
        var actions: [NSAccessibilityCustomAction] = []
        if choosePhoto != nil {
            actions.append(NSAccessibilityCustomAction(name: FormsCopy.choosePhoto) { [weak self] in
                guard let choose = self?.choosePhoto else { return false }
                choose()
                return true
            })
        }
        if removePhoto != nil {
            actions.append(NSAccessibilityCustomAction(name: AccountFormCopy.removePhoto) { [weak self] in
                guard let remove = self?.removePhoto else { return false }
                remove()
                return true
            })
        }
        return actions.isEmpty ? nil : actions
    }
}

/// The cell of the room photo's Edit: the element an outside Accessibility client reaches for the button, so it answers
/// the button's custom actions through the getter, the way `ProfilePhotoButton` answers its own. It holds its button
/// weakly (`RoomPhotoEditButton.make()` sets it): the cell's own `controlView` is an unsafe reference.
package final class RoomPhotoEditCell: NSButtonCell {
    /// The button whose actions the cell answers.
    weak var button: RoomPhotoEditButton?

    /// The button's actions.
    override package func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        button?.accessibilityCustomActions()
    }
}
