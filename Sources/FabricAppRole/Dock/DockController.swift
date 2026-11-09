package import AppKit
internal import FabricAPI
internal import FabricCore
internal import FabricPresentation
package import FabricRuntime
internal import FabricStore
internal import FabricUI
internal import os

/// The Dock tile's badge and menu (DESIGN.md 3.28, PN 1.11.2), kept by the UI role.
///
/// After every commit of an account store, every change of the registry and every lock or unlock, it reads each
/// signed-in account's store in one snapshot (`DockReads`) and keeps what the menu lists; the badge is the sum over
/// every account (`DockBadge.value`), set through `NSDockTile.badgeLabel`, and Fabric draws nothing else on the tile.
/// Reads never overlap: a change during a read asks for one more read when it ends. The Not Delivered section is
/// ordered across accounts by the read that first showed each failure (`DockFailureOrder`).
///
/// `applicationDockMenu(_:)` asks for the menu synchronously, so `menu()` builds it from the last read, with New
/// Message enabled exactly when File › New Message is now (3.29).
///
/// ```swift
/// let dock = DockController(process: process, window: window, tile: SystemDockTile(), locale: locale)
/// dock.start()
/// NSApplication.shared.delegate.applicationDockMenu = { dock.menu() }
/// ```
package final class DockController {
    /// The process whose accounts the Dock lists.
    private let process: AppProcess
    /// The main window, which the items open.
    private weak var window: MainWindowController?
    /// Where the badge goes.
    package let tile: any DockTileShowing
    /// The locale names are formatted in.
    private let locale: Locale
    /// The listeners.
    private let tasks = ModelTasks()
    /// Whether a read runs, and whether another was asked for meanwhile.
    private var reading = DockReadState.idle
    /// The Not Delivered section's order across accounts.
    private var failureOrder = DockFailureOrder()
    /// The accounts as last read, in the account menu's order.
    package private(set) var accounts: [DockAccount] = []
    /// The badge as last set.
    package private(set) var badge = BadgeValue.hidden
    /// Whether the list of accounts could be read the last time: while it cannot, the accounts and the badge stay as
    /// last read and the menu says the list can't be read.
    package private(set) var accountsReadable = true
    /// Reads completed (tests and diagnostics).
    package private(set) var reads = 0

    /// A controller over `process`'s accounts that opens items in `window` and shows the badge on `tile`.
    package init(process: AppProcess, window: MainWindowController, tile: any DockTileShowing, locale: Locale) {
        self.process = process
        self.window = window
        self.tile = tile
        self.locale = locale
    }

    /// Reads once now, then after every store commit, registry change and restriction change.
    package func start() {
        let signals = process.signals.incoming()
        let restrictions = process.restrictions.changes()
        tasks.spawn { [weak self] in
            for await signal in signals {
                switch signal {
                case .storeCommitted, .accountsChanged: self?.refresh()
                default: break
                }
            }
        }
        tasks.spawn { [weak self] in
            for await _ in restrictions {
                self?.refresh()
            }
        }
        refresh()
    }

    /// Asks for a read; a read already running is followed by one more.
    package func refresh() {
        switch reading {
        case .idle:
            reading = .running(again: false)
            tasks.spawn { [weak self] in
                await self?.readUntilCurrent()
            }
        case .running:
            reading = .running(again: true)
        }
    }

    /// The Dock menu from the last read.
    package func menu() -> NSMenu {
        let facts = DockMenuFacts(accounts: accounts, newMessageEnabled: window?.canPerform(.newMessage) ?? false, accountsReadable: accountsReadable)
        let actions = DockMenuActions(
            open: { [weak self] account, room, section in self?.open(room, of: account, from: section) },
            showMentions: { [weak self] account in self?.showMentions(of: account) },
            newMessage: { [weak self] in self?.newMessage() })
        return DockMenuBuilder.menu(DockMenuContent.entries(facts), actions: actions, locale: locale)
    }

    /// Reads until no change arrived during the last read.
    private func readUntilCurrent() async {
        while true {
            await readAll()
            guard case .running(again: true) = reading else {
                reading = .idle
                return
            }
            reading = .running(again: false)
        }
    }

    /// Reads every signed-in account and applies the badge. A registry that cannot be read changes neither the accounts
    /// nor the badge: the menu lists the accounts read last and says the list can't be read, and the badge keeps its
    /// value, never dropping to none as if no account were signed in.
    private func readAll() async {
        var read: [DockAccount] = []
        var rooms: [BadgeRoom] = []
        var badges: [AccountKey: BadgeValue] = [:]
        guard let rows = await process.listedAccounts().accounts else {
            accountsReadable = false
            reads += 1
            return
        }
        accountsReadable = true
        for row in rows {
            let (account, badgeRooms) = await self.read(row)
            read.append(account)
            rooms += badgeRooms
            badges[row.key] = DockBadge.value(badgeRooms)
        }
        accounts = failureOrder.stamp(read)
        window?.accountBadges = badges
        let value = DockBadge.value(rooms)
        if value != badge {
            badge = value
            tile.show(badge: value.label)
        }
        reads += 1
    }

    /// One account's entry and badge rooms: none of its conversations while it is locked or its store unreadable.
    private func read(_ row: RegisteredAccount) async -> (DockAccount, [BadgeRoom]) {
        let user = row.userId
        if case .restricted(.locked, _) = process.restrictions.restriction(of: row.key) {
            return (DockAccount(key: row.key, user: user, name: user.rawValue, standing: .locked, mentions: [], undelivered: []), [])
        }
        guard case .readers(let readers) = await process.runtime.accounts.readers(for: row.key) else {
            return (DockAccount(key: row.key, user: user, name: user.rawValue, standing: .storeUnavailable, mentions: [], undelivered: []), [])
        }
        do {
            let found = try await DockReads.read(user: user, account: row.key, readers: readers, locale: locale)
            let account = DockAccount(
                key: row.key, user: user, name: found.name ?? user.rawValue, standing: .readable, mentions: found.mentions, undelivered: found.undelivered)
            return (account, found.badge)
        } catch {
            Log.ui.error("the Dock could not read an account's store: \(String(describing: error), privacy: .public)")
            return (DockAccount(key: row.key, user: user, name: user.rawValue, standing: .storeUnavailable, mentions: [], undelivered: []), [])
        }
    }

    /// Activates Fabric and opens `room` of `account` in the main window, switching its account first when needed; from
    /// Not Delivered, at the conversation's oldest message still not delivered, read from the account's store.
    private func open(_ room: RoomId, of account: AccountKey, from section: DockSection) {
        window?.parts.activator.activateForDestination()
        window?.bringForward()
        switch section {
        case .mentions:
            window?.navigate(to: .room(account, .room(room), via: []))
        case .notDelivered:
            let process = self.process
            tasks.spawn { [weak self] in
                let message = await Self.oldestUndelivered(in: room, of: account, process: process)
                self?.window?.showUndelivered(room, of: account, message: message)
            }
        }
    }

    /// The oldest message of `room` still not delivered, none while the account's store cannot be read.
    private static func oldestUndelivered(in room: RoomId, of account: AccountKey, process: AppProcess) async -> DockUndeliveredMessage? {
        guard case .readers(let readers) = await process.runtime.accounts.readers(for: account) else {
            return nil
        }
        do {
            return try await DockReads.oldestUndelivered(in: room, readers: readers)
        } catch {
            Log.ui.error("the Dock could not read a conversation's undelivered messages: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// Activates Fabric, brings the main window forward and opens `account`'s Mentions view.
    private func showMentions(of account: AccountKey) {
        window?.parts.activator.activateForDestination()
        window?.showMentions(of: account)
    }

    /// Starts a new message in the main window, as File › New Message does.
    private func newMessage() {
        window?.parts.activator.activateForDestination()
        window?.bringForward()
        window?.perform(.newMessage)
    }
}

/// Whether the controller reads.
private enum DockReadState {
    /// No read runs.
    case idle
    /// A read runs; `again` when a change arrived meanwhile.
    case running(again: Bool)
}

/// Where the Dock badge is shown.
package protocol DockTileShowing {
    /// Shows `badge` on the tile, nothing when it is empty.
    func show(badge: String)
}

/// The application's Dock tile.
package struct SystemDockTile: DockTileShowing {
    /// A tile writer.
    package init() {}

    /// Sets `NSDockTile.badgeLabel`, the system's red badge.
    package func show(badge: String) {
        NSApplication.shared.dockTile.badgeLabel = badge.isEmpty ? nil : badge
    }
}

/// A tile that keeps what it was shown (offscreen windows, tests).
package final class RecordedDockTile: DockTileShowing {
    /// Every badge shown, in order.
    package private(set) var shown: [String] = []

    /// An empty record.
    package init() {}

    /// Records `badge`.
    package func show(badge: String) {
        shown.append(badge)
    }
}
