package import FabricCore

/// User text as a menu item draws it (DESIGN.md 3.19, 3.3.4): the account menu's and the profile menu's titles name an
/// account by the display name its user chose, which an `NSMenuItem` takes as plain text. The view layer reveals it
/// here, once, for drawing (BB 7.3).
///
/// ```swift
/// item.title = session.ownName.map(MenuText.name) ?? userID
/// ```
package enum MenuText {
    /// The text of `name`, for a menu item's title.
    package static func name(_ name: UserText) -> String {
        name.revealForDisplay()
    }
}
