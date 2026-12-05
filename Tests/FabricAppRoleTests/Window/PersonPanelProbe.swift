import AppKit
import FabricAppRole
import FabricStrings
import FabricUI

/// The person page a user link opens in the profile panel (DESIGN.md 3.13.3), read and pressed as a person does.
@MainActor
enum PersonPanelProbe {
    /// The panel's person page, while the panel is open.
    static func content(in window: MainWindowController) -> ProfileContent? {
        window.details.panel?.content
    }

    /// What the page offers, named as a profile's actions: Message (its first button), Verify (its card row) and
    /// Report (its ⋯ menu).
    static func offers(in window: MainWindowController) -> Set<UserProfileButton> {
        guard let content = content(in: window) else {
            return []
        }
        var offers: Set<UserProfileButton> = []
        if content.buttons.contains(.message) {
            offers.insert(.message)
        }
        let verifies = content.cards.flatMap(\.rows).contains { row in
            if case .action(_, _, _, .verify) = row { true } else { false }
        }
        if verifies {
            offers.insert(.verify)
        }
        if menuItem(L10n.detailsReportPerson(), in: window) != nil {
            offers.insert(.report)
        }
        return offers
    }

    /// The ⋯ menu's item titled `title`.
    static func menuItem(_ title: String, in window: MainWindowController) -> NSMenuItem? {
        window.details.panel?.body.overflowMenu?()?.items.first { $0.title == title }
    }

    /// Chooses the ⋯ menu's item titled `title`, as a click on it does.
    static func choose(_ title: String, in window: MainWindowController) {
        guard let item = menuItem(title, in: window), let action = item.action else {
            return
        }
        _ = NSApplication.shared.sendAction(action, to: item.target, from: item)
    }

    /// Presses the page's Message button.
    static func pressMessage(in window: MainWindowController) {
        window.details.panel?.body.buttons.first { $0.accessibilityLabel() == L10n.detailsMessage() }?.performClick(nil)
    }
}
