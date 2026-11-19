package import AppKit
package import FabricCore
internal import FabricStrings
internal import FabricUI

/// A Threads tab card's menu (R8), opened by a secondary click on the card outside its message rows (its top, its
/// "Show N more replies" line, its bottom; each message row keeps its own message menu): View thread opens the thread in
/// the thread panel, as Return on the card does; Copy Link copies the root's permalink, as the message menu's Copy Link
/// does. Both are the account's own doing on this Mac: neither sends anything nor marks anything read.
extension ThreadListViewController {
    /// The menu of the card whose root is `root`.
    package func cardMenu(of root: EventId) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (title, perform) in cardEntries(of: root) {
            let target = ThreadsTabMenuTarget(perform)
            let item = NSMenuItem(title: title, action: #selector(ThreadsTabMenuTarget.choose(_:)), keyEquivalent: "")
            item.target = target
            item.representedObject = target
            menu.addItem(item)
        }
        return menu
    }

    /// What a card offers (its menu's items, its ⋯ button's menu, its top's VoiceOver actions): View thread, which opens
    /// it in the thread card, and Copy Link, the root's permalink. Neither sends anything.
    func cardEntries(of root: EventId) -> [(String, () -> Void)] {
        [
            (L10n.actionsViewThread(), { [weak self] in self?.openThread(root) }),
            (L10n.actionCopyLink(), { [weak self] in self?.copyLink(root) }),
        ]
    }

    /// The card's offers as VoiceOver's actions on its top (the Actions rotor), as the hover bar's cells are also actions
    /// of their row. Each acts after the assistive application's call has been answered (`afterAnswering`): View thread
    /// changes the window, and done while the call waits the Accessibility server reports the action failed (AXError
    /// -25200) although it acted, which VoiceOver and every outside client read as broken (row B49).
    func cardActions(of root: EventId) -> [NSAccessibilityCustomAction] {
        cardEntries(of: root).map { title, perform in
            NSAccessibilityCustomAction(name: title) {
                TimelineMessageElement.afterAnswering(perform)
                return true
            }
        }
    }

    /// The menu of the card the table's row `row` belongs to, or nil for a message row (whose own menu shows) and
    /// outside any card.
    func cardMenu(atRow row: Int) -> NSMenu? {
        guard rows.indices.contains(row), rows[row].item == nil else {
            return nil
        }
        switch rows[row].part {
        case .head, .top, .more, .bottom: return cardMenu(of: rows[row].id.root)
        case .row, .reply, .gap: return nil
        }
    }
}

/// A card menu item's action.
private final class ThreadsTabMenuTarget: NSObject {
    /// What the item does.
    let perform: () -> Void

    /// A target performing `perform`.
    init(_ perform: @escaping () -> Void) {
        self.perform = perform
    }

    /// Performs the item's action.
    @objc func choose(_ sender: NSMenuItem) {
        perform()
    }
}
