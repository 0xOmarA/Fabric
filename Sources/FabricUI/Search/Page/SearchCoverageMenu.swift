package import AppKit
internal import FabricCore
package import FabricPresentation
internal import FabricStrings

/// The menu "Show Conversations" opens under the coverage note (DESIGN.md 3.6.3, C4; the owner's report 12 of
/// 2026-11-22, where the link did nothing): every incomplete conversation of the scope, complete, under a header saying
/// why and a line saying what happens or what the person can do, each conversation an item that opens it. The
/// conversations still downloading come first, as the note's sentences do.
///
/// ```swift
/// let menu = SearchCoverageMenu.make(facts.incomplete, now: now, calendar: calendar, locale: locale, target: self, action: #selector(open(_:)))
/// ```
@MainActor
package enum SearchCoverageMenu {
    /// The menu of `incomplete`, each item's `representedObject` its `RoomId`, sending `action` to `target`.
    package static func make(
        _ incomplete: [SearchIncompleteConversation], now: Date, calendar: Calendar, locale: Locale, target: AnyObject?, action: Selector
    ) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let downloading = incomplete.filter { conversation in
            if case .waitingForKeys = conversation.limit { false } else { true }
        }
        let waiting = incomplete.filter { conversation in
            if case .waitingForKeys = conversation.limit { true } else { false }
        }
        let groups = [
            (L10n.searchPageIncompleteDownloadingHeader(), L10n.searchPageIncompleteDownloadingHelp(), downloading),
            (L10n.searchPageIncompleteWaitingHeader(), L10n.searchPageIncompleteWaitingHelp(), waiting),
        ]
        for (header, help, conversations) in groups where !conversations.isEmpty {
            if !menu.items.isEmpty {
                menu.addItem(.separator())
            }
            menu.addItem(.sectionHeader(title: header))
            let helpItem = NSMenuItem(title: help, action: nil, keyEquivalent: "")
            helpItem.isEnabled = false
            menu.addItem(helpItem)
            for conversation in conversations {
                let item = NSMenuItem(title: conversation.name, action: action, keyEquivalent: "")
                item.subtitle = SearchPageWords.limit(conversation.limit, now: now, calendar: calendar, locale: locale)
                item.target = target
                item.representedObject = conversation.room
                menu.addItem(item)
            }
        }
        return menu
    }
}
