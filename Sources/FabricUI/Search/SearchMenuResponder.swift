package import AppKit

/// Search's responder of the menu bar (DESIGN.md 3.6.1): Edit › Find › Find in Conversation (⌥⌘F) and the
/// conversation header's Find button focus the toolbar's field scoped to the open conversation. Registered with the
/// window's `FabricMenuRouter` for `findInConversation`, so the item works whatever has focus.
///
/// ```swift
/// let responder = SearchMenuResponder(canFind: { shown != nil }, find: { search.scope(to: room, name: name) })
/// router.register(responder, for: [.findInConversation])
/// ```
package final class SearchMenuResponder: NSObject, FabricMenuActions, NSMenuItemValidation {
    /// Whether a conversation is open to find in.
    private let canFind: () -> Bool
    /// Scopes the field to the open conversation and focuses it.
    private let find: () -> Void

    /// A responder finding through `find` while `canFind` says so.
    package init(canFind: @escaping () -> Bool, find: @escaping () -> Void) {
        self.canFind = canFind
        self.find = find
        super.init()
    }

    /// Find in Conversation.
    @objc package func findInConversation(_ sender: Any?) {
        guard canFind() else {
            return
        }
        find()
    }

    /// Enabled while a conversation is open.
    package func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        canFind()
    }
}
