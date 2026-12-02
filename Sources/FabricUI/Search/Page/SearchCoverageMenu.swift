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
/// let menu = SearchCoverageMenu.make(facts.incomplete, remedies: remedies, now: now, calendar: calendar, locale: locale, target: self, action: #selector(open(_:)))
/// ```
@MainActor
package enum SearchCoverageMenu {
    /// The menu of `incomplete`, each item's `representedObject` its `RoomId`, sending `action` to `target`; the waiting
    /// conversations' line offers only what `remedies` says the account can do (C-433).
    package static func make(
        _ incomplete: [SearchIncompleteConversation], reasons: [String] = [], remedies: UndecryptableRemedies = .unknown, now: Date, calendar: Calendar,
        locale: Locale, target: AnyObject?, action: Selector
    ) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if !reasons.isEmpty && (reasons.count > 1 || incomplete.isEmpty) {
            menu.addItem(.sectionHeader(title: L10n.searchPageCoverageDetails()))
            for reason in reasons {
                let item = NSMenuItem(title: reason, action: nil, keyEquivalent: "")
                item.isEnabled = false
                item.toolTip = reason
                menu.addItem(item)
            }
        }
        let ordered = incomplete.sorted { lhs, rhs in
            let order = lhs.name.compare(rhs.name, options: [.caseInsensitive, .numeric], range: nil, locale: locale)
            return order == .orderedSame ? lhs.room.rawValue < rhs.room.rawValue : order == .orderedAscending
        }
        let names = Dictionary(grouping: ordered, by: { $0.name.folding(options: [.caseInsensitive], locale: locale) })
        let downloading = ordered.filter { conversation in
            if case .waitingForKeys = conversation.limit { false } else { true }
        }
        let waiting = ordered.filter { conversation in
            if case .waitingForKeys = conversation.limit { true } else { false }
        }
        let groups = [
            (L10n.searchPageIncompleteDownloadingHeader(), L10n.searchPageIncompleteDownloadingHelp(), downloading),
            (L10n.searchPageIncompleteWaitingHeader(), waitingHelp(remedies), waiting),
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
                let sharedName = (names[conversation.name.folding(options: [.caseInsensitive], locale: locale)]?.count ?? 0) > 1
                let title = sharedName ? "\(conversation.name) · \(conversation.room.rawValue)" : conversation.name
                let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
                item.subtitle = SearchPageWords.limit(conversation.limit, now: now, calendar: calendar, locale: locale)
                item.target = target
                item.representedObject = conversation.room
                menu.addItem(item)
            }
        }
        return menu
    }

    /// What the person can do so the waiting messages can be read, as the transcript's unreadable rows offer it: verifying
    /// this Mac only where another device can verify it, the recovery key only where it brings keys this Mac lacks, and
    /// neither where neither would (an account whose recovery is not set up, or whose security is not read yet).
    package static func waitingHelp(_ remedies: UndecryptableRemedies) -> String {
        switch (remedies.thisMac == .unverified, remedies.keyStorage) {
        case (true, true): L10n.searchPageIncompleteWaitingHelp()
        case (true, false): L10n.searchPageIncompleteWaitingHelpVerify()
        case (false, true): L10n.searchPageIncompleteWaitingHelpRecovery()
        case (false, false): L10n.searchPageIncompleteWaitingHelpNone()
        }
    }
}
