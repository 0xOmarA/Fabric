package import AppKit
internal import FabricAPI
package import FabricCore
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
    /// Each account's rooms the badge counts, as last read.
    private var badgeRooms: [AccountKey: [BadgeRoom]] = [:]
    /// The accounts the composition's last applied read of the registry left out (`accountsLeft(keeping:)`): not listed
    /// while it leaves them out, whatever a read of the Dock's own that started before their departure or a registry
    /// the Dock cannot read keeps. A later applied read that lists one again (the read that left it out had read the
    /// registry before it signed in) gives it back, and the Dock reads again to list it.
    private var departed: Set<AccountKey> = []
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
        let sessions = window?.openedSessions() ?? []
        return DockMenuBuilder.menu(DockMenuContent.entries(facts), actions: actions, locale: locale) { key in
            let session = sessions.first { $0.surface.key == key }
            return (session?.ownPhoto, session?.avatars)
        }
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
    /// value, never dropping to none as if no account were signed in. An account the composition's last applied read
    /// left out is not listed.
    private func readAll() async {
        var read: [DockAccount] = []
        var rooms: [AccountKey: [BadgeRoom]] = [:]
        guard let rows = await process.listedAccounts().accounts else {
            accountsReadable = false
            reads += 1
            return
        }
        accountsReadable = true
        for row in rows where !departed.contains(row.key) {
            let (account, badgeRooms) = await self.read(row)
            read.append(account)
            rooms[row.key] = badgeRooms
        }
        show(failureOrder.stamp(read.filter { !departed.contains($0.key) }), rooms: rooms)
        reads += 1
    }

    /// The registry lists `remaining` as signed in (the composition read it): every other account leaves the menu and
    /// the badge at once, and stays out even while the Dock's own read of the registry fails and would keep it. An
    /// account an earlier applied read left out that `remaining` lists again (that read had read the registry before
    /// the account signed in) is read again, so a stale read never hides a signed-in account for good.
    package func accountsLeft(keeping remaining: Set<AccountKey>) {
        let returning = departed.intersection(remaining)
        departed.subtract(returning)
        let leaving = Set(accounts.map(\.key)).union(badgeRooms.keys).subtracting(remaining)
        departed.formUnion(leaving)
        if !leaving.isEmpty {
            show(accounts.filter { !departed.contains($0.key) }, rooms: badgeRooms)
        }
        if !returning.isEmpty {
            refresh()
        }
    }

    /// Lists `listed` in the menu, and sets the badge and each account's badge from `rooms` of those accounts.
    private func show(_ listed: [DockAccount], rooms: [AccountKey: [BadgeRoom]]) {
        let kept = Set(listed.map(\.key))
        accounts = listed
        badgeRooms = rooms.filter { kept.contains($0.key) }
        window?.accountBadges = badgeRooms.mapValues(DockBadge.value)
        let value = DockBadge.value(listed.flatMap { badgeRooms[$0.key] ?? [] })
        if value != badge {
            badge = value
            tile.show(badge: value.label)
        }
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
            Log.ui.error("the Dock could not read an account's store: \(cases: error)")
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
            // The press is the window's newest navigation now; a destination chosen while the store is read wins.
            let navigation = window?.startNavigation()
            tasks.spawn { [weak self] in
                let message = await Self.oldestUndelivered(in: room, of: account, process: process)
                if let navigation {
                    self?.window?.showUndelivered(room, of: account, message: message, navigation: navigation)
                }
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
            Log.ui.error("the Dock could not read a conversation's undelivered messages: \(cases: error)")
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
