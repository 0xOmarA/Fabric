package import AppKit
package import FabricCore
package import FabricPresentation
internal import FabricStrings
package import FabricUI

/// A Threads tab card's menu (R8), opened by a secondary click on the card outside its message rows (its top, its
/// "Show N more replies" line, its bottom; each message row keeps its own message menu): View thread opens the thread in
/// the thread panel, as Return on the card does; Copy Link copies the root's permalink, as the message menu's Copy Link
/// does. Both are the account's own doing on this Mac: neither sends anything nor marks anything read.
extension ThreadListViewController {
    /// The same receipt section the transcript puts on its message menus, scoped to the card's room and thread.
    package func addReceipts(to menu: NSMenu, for item: TimelineItem) {
        let times = model?.formatter ?? .current
        let today = receiptToday()
        let message = item.withHeader { $0.time = times.time(of: $0.timestamp) }
        guard let section = MessageMenuReceipts.append(to: menu, item: message, times: times, today: today), section.seenBy != nil else { return }
        guard let event = MessageMenuReceipts.seenEvent(of: item),
              let root = rows.first(where: { $0.item == item })?.id.root,
              let room = room(of: root), let account = receiptScope()?.account else {
            section.leaveOutSeenBy()
            return
        }
        let key = TimelineKey(account: account, room: room, thread: root == event ? .main : .thread(root: root))
        guard let reader = receiptReader(key) else {
            section.leaveOutSeenBy()
            return
        }
        if let receiptMenu { clearReceiptMenu(receiptMenu.menu) }
        receiptMenu = (menu, key, event, section)
        let sender = TimelineRowHeader.header(of: item.content)?.sender
        menuTasks.spawn { [weak self, weak menu] in
            let read = await reader.readers(of: event)
            guard let self, let menu, self.receiptMenu?.menu === menu else { return }
            let seen = sender.map(read.excluding) ?? read
            if case .readers(let readers) = seen {
                let photos = readers.prefix(MessageMenuReceipts.namedReaders).compactMap(\.avatar)
                    .map { PersonPhoto(uri: $0, pixels: TimelinePeoplePhotos.rowPixels) }
                self.receiptPeople?.wantForMenu(Set(photos))
            }
            section.fill(seen, times: times, today: today, target: self, selector: #selector(self.chooseMessageReader(_:)),
                         photos: self.receiptPeople?.images ?? [:],
                         showAll: SeenByShowAll(event: event, sender: sender, action: #selector(self.showAllMessageReaders(_:)), target: self))
        }
    }

    /// A close that selected an item keeps its context until the action runs.
    func clearReceiptMenu(_ menu: NSMenu, keepingSelection: Bool = false) {
        guard receiptMenu?.menu === menu else { return }
        receiptPeople?.wantForMenu([])
        if !keepingSelection { receiptMenu = nil }
    }

    @objc private func chooseMessageReader(_ sender: NSMenuItem) {
        guard let person = sender.representedObject as? SeenByPerson, let context = receiptMenu else { return }
        clearReceiptMenu(context.menu)
        openReceiptProfile(person.user, context.key.room)
    }

    @objc private func showAllMessageReaders(_ sender: NSMenuItem) {
        guard let readers = sender.representedObject as? SeenByShowAll, let context = receiptMenu, context.event == readers.event,
              let source = receiptSource(for: context.event, in: context.key, excluding: readers.sender) else { return }
        clearReceiptMenu(context.menu)
        showMessageReaders(source: source, room: context.key.room, count: readers.count)
    }

    package func openMessageMenu(of row: TimelineRowView, at point: NSPoint) -> Bool {
        guard let menu = row.messageMenu() else { return false }
        return openContextMenu(menu, of: row, at: point)
    }

    package func openContextMenu(_ menu: NSMenu, of row: TimelineRowView, at point: NSPoint) -> Bool {
        showCardMessageMenu(menu, from: row, placement: .at(point))
    }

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
    func cardEntries(of root: EventId) -> [(String, @MainActor () -> Void)] {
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
