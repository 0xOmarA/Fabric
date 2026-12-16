import AppKit
import FabricAppRole
import FabricComponents
import FabricCore
import FabricNotify
import FabricPresentation
import FabricRuntime
import FabricSync
import FabricTestDoubles
import FabricTestTime
import FabricUI
import Foundation

/// Driving and reading the live signals of the composed app (PLAN W15.2: typing, presence, read receipts, notifications
/// and the Dock badge, mentions), as a user drives them through the window and as the window and the Mac show them:
/// keystrokes into the shown composer, the window brought forward, the profile menu, a message's More actions menu, the
/// typing line, the conversation header, the notification center and the Dock tile.
extension CapabilityApp {
    // MARK: Driving

    /// Types `text` into the shown room's composer one key at a time, as the keyboard's text input inserts each
    /// character: every key is a committed change the composer hears of (its typing notifications, its autocomplete,
    /// its draft).
    func type(_ text: String) async throws {
        guard let composer = try window.pane.composer else {
            throw CapabilityFailure.noComposer
        }
        await type(text, into: composer)
    }

    /// Types `text` into `composer`'s text view one key at a time (`type(_:)`).
    func type(_ text: String, into composer: ComposerController) async {
        for character in text {
            await act { composer.textView.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0)) }
        }
    }

    /// Accepts the composer's first autocomplete suggestion once its panel shows one, by pressing Return in the
    /// composer's text view: its key rules give Return to the open panel (`pressReturn(in:)`).
    func acceptSuggestion() async throws {
        guard let composer = try window.pane.composer else {
            throw CapabilityFailure.noComposer
        }
        try await settle("the composer's suggestions") { composer.popupVisibility == .visible }
        await pressReturn(in: composer)
    }

    /// Clicks Send in the shown room's composer, sending what was typed: the button's action, gated as the button
    /// gates it.
    func pressSend() async throws {
        let button = try window.pane.composerSurface.sendButton
        await act { button.performClick(nil) }
    }

    /// The user brings Fabric's window forward: the system reports it key and visible to the window's attention, as
    /// AppKit's key and occlusion notifications do. A window the composition keeps off screen never becomes key by
    /// itself, so the test says what AppKit would (the application is active and the user's input recent already,
    /// `ActiveApplication`, `RecentInput`), and says it to the window's attention publisher directly: this driver stays
    /// at the AppKit boundary, so the `WindowAttentionTracker` that `MainWindowController.present()` wires between the
    /// window's notifications and that publisher is not covered by any capability test.
    func attend() async throws {
        let window = try window
        await act { window.publisher.windowChanged(.keyAndVisible) }
    }

    /// Chooses the profile menu's away or active row once the menu knows the choice; returns whether presence was shown.
    @discardableResult
    func chooseShowOnline() async throws -> Bool {
        let window = try window
        let action = NSSelectorFromString("toggleShowOnline:")
        try await settle("the profile menu's Show When I'm Online") {
            window.profileMenu().items.contains { $0.action == action && $0.isEnabled }
        }
        let menu = window.profileMenu()
        guard let index = menu.items.firstIndex(where: { $0.action == action }) else {
            throw CapabilityFailure.rested("the profile menu's Show When I'm Online", report: "no such item")
        }
        // "Set yourself as away" carries the choice it makes: hiding presence while it is shown.
        let checked = menu.items[index].representedObject as? Bool == false
        await act { menu.performActionForItem(at: index) }
        return checked
    }

    /// The people the Seen by row of `event`'s More actions menu lists, read as the menu fills it once it opened: none
    /// for "Not seen yet"; nil when the menu offers no Seen by row. The menu is the one the conversation's row of the
    /// event opens (its context menu and its hover bar's More), built by the row and filled by the row's handler.
    func seenBy(_ event: EventId) async throws -> [UserId]? {
        let row = try rowView(of: event, in: .conversation)
        var built: NSMenu?
        await act { built = row.messageMenu() }
        guard let menu = built, let row = menu.items.last, !row.isSeparatorItem else {
            return nil
        }
        let reading = row.title
        let listed = { menu.items.contains { $0 === row } }
        do {
            try await settle("the Seen by row filled") { !listed() || row.title != reading }
        } catch CapabilityFailure.rested(let what, let report) {
            // What the row and the store say when the menu never filled (a whole check on 22 November failed here once,
            // with the app idle; not reproduced since): the row's title, whether the menu still lists it, and the
            // readers the timeline's model reads now.
            let readers = await (try? window.timeline)?.model?.readers(of: event)
            let read = readers.map { "\($0)" } ?? "no timeline model"
            let found = "the row: \"\(row.title)\", in the menu: \(listed()), the store's readers now: \(read)"
            throw CapabilityFailure.rested(what, report: "\(report)\n\(found)")
        }
        guard listed() else {
            return nil
        }
        return (row.submenu?.items ?? []).compactMap { ($0.representedObject as? SeenByPerson)?.user }
    }

    /// The Seen by sheet of `event`'s More actions menu, opened from the list's "Show All" as a person chooses it and
    /// loaded, as it shows over the window: nil when the menu offers no Seen by list or the list no Show All (twenty
    /// readers or fewer). The caller closes it (`cancel()`).
    func seenByAll(_ event: EventId) async throws -> SeenBySheetController? {
        let timeline = try window.timeline
        let row = try rowView(of: event, in: .conversation)
        var built: NSMenu?
        await act { built = row.messageMenu() }
        guard let menu = built, let seen = menu.items.last, !seen.isSeparatorItem else {
            return nil
        }
        try await settle("the Seen by row filled") { seen.submenu != nil || !menu.items.contains { $0 === seen } }
        guard let list = seen.submenu, let index = list.items.lastIndex(where: { $0.representedObject is SeenByShowAll }) else {
            return nil
        }
        await act { list.performActionForItem(at: index) }
        try await settle("the Seen by sheet loaded") { timeline.seenBySheet.map { !$0.readers.isEmpty || $0.failed } ?? false }
        return timeline.seenBySheet
    }

    // MARK: Reading

    /// The account's typing and presence as the app's own sync received them (`AccountEphemeral`).
    func ephemeral() throws -> EphemeralMaps {
        try session.surface.ephemeral.snapshot()
    }

    /// The words of the shown conversation's typing line, under its composer; nil while it is empty.
    func typingLine() throws -> String? {
        let line = try window.pane.composerSurface.typingLine
        return line.isHidden ? nil : line.text
    }

    /// What VoiceOver reads of the shown conversation's typing line (its accessibility value); nil while it is empty.
    func spokenTypingLine() throws -> String? {
        try window.pane.composerSurface.typingLine.accessibilityValue() as? String
    }

    /// The presence mark the conversation header draws on a one-to-one conversation's person; nil when it draws none.
    func headerPresence() throws -> PresenceMark? {
        try window.header.content?.kindPresence
    }

    /// The notifications on the Mac's notification center now, delivered and not removed, oldest first.
    func deliveredNotifications() throws -> [PresenterRequest] {
        guard let presenter = system.presenter as? RecordingPresenter else {
            throw CapabilityFailure.rested("the notification center", report: "the composition's presenter records nothing")
        }
        return try presenter.center.state().delivered.map(\.request)
    }

    /// Clicks the notification of `request` as macOS reports a default click to the notification center's delegate:
    /// the response decoded as `NotificationResponseDelegate` decodes it, handed to the composition's response router,
    /// which brings the window forward on its destination. Returns once the router handled it.
    func click(_ request: PresenterRequest) async {
        let router = composition.router
        let click = DeliveredResponse(
            identifier: request.identifier, category: .known(request.category), action: .defaultClick, activation: .present(request.activation.text))
        let operation: @MainActor () async -> Void = { _ = await router.handle(click) }
        await time.activity.root("capability.click", operation: operation).value
    }

    /// The Dock tile's badge as last set; nil before the Dock set one.
    func dockBadge() -> String? {
        (composition.dock?.tile as? RecordedDockTile)?.shown.last
    }

    /// Open Activity's Mentions view and read the visible row for the received event.
    func mentionLabel(for event: EventId) async throws -> String? {
        let window = try window
        await act { window.perform(.mentions) }
        func row() -> ActivityNotificationRowView? {
            window.window?.contentView?.descendants(of: ActivityNotificationRowView.self).first {
                !$0.isHiddenOrHasHiddenAncestor && $0.accessibilityIdentifier() == "activity-row-\(event.rawValue)"
            }
        }
        try await settle("the incoming mention in Activity") { row() != nil }
        return row()?.accessibilityLabel()
    }

    /// The shown timeline's message item of `event`, nil while it shows none.
    func shownMessage(_ event: EventId) throws -> MessageItem? {
        try window.timeline.displayed.lazy.compactMap { item -> MessageItem? in
            guard case .message(let message) = item.content, message.header.event == event else {
                return nil
            }
            return message
        }.first
    }
}
