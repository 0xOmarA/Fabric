public import AppKit

/// The native reusable item base binds each selected file card as its content.
open class FileCardItem: NSCollectionViewItem {
    /// Mounts the shared card and binds its available commands to the current item.
    package func showCard(
        _ card: FileEntryCard, open: @escaping () -> Void, menu: @escaping () -> NSMenu?,
        actions: @escaping () -> [NSAccessibilityCustomAction]?, parent: @escaping () -> NSView?
    ) {
        card.open = open
        card.makeMenu = menu
        card.customActions = actions
        card.parent = parent
        view = card
    }
}
