package import FabricAccount
package import FabricCore
internal import Observation

/// The Settings window's navigation (DESIGN.md 3.24, ES 1.8.11): which row of the pane list is chosen and on which tab
/// each account opened last, the window's one chosen account that the Account pop-ups of Notifications and Privacy &
/// Security show, the account rows of the pane list, its badges, and the row a destination asked to focus.
///
/// Destinations arrive from the menu, a banner's action, a health line, a notification or the account menu, also while
/// Settings is closed, so the model opens on the right pane before the window exists. The last chosen row and every
/// account's last tab are kept in `SettingsMemory`, so they come back after a relaunch.
///
/// ```swift
/// settings.showAccounts(rows)                    // the registry's order
/// settings.open(.account(key, tab: .devices))    // the account menu's Settings… on Devices
/// settings.chooseAccount(other)                  // the Account pop-up: the pane list follows
/// ```
package final class SettingsModel: Observable {
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// Where the chosen row and the tabs are kept.
    private let memory: any SettingsMemory
    /// The chosen row of the pane list.
    private var storedPane: SettingsPane
    /// The panes offered by ordinary Settings navigation.
    package let navigationPanes: [SettingsPaneKind]
    /// The account rows, in the registry's order.
    private var storedAccounts: [SettingsAccount] = []
    /// Whether the list of accounts could be read the last time it was asked for.
    private var storedReadable = true
    /// The sign-out notices.
    private var storedNotices: [SignOutNotice] = []
    /// The account last chosen in the pane list or a pop-up.
    private var storedChosen: AccountKey?
    /// The row a destination asked to focus, until the pane focused it.
    private var storedFocus: SettingsFocus?
    /// The pane list's badges.
    private var storedBadges = SettingsBadges.none
    /// Whether the window is open.
    private var storedPresence = SettingsPresence.closed
    /// Whether a password sheet waits for a form in the main window to close.
    private var storedWaitsForForm = false

    /// Show Main Window on the line that says a password sheet waits (`authenticationWaitsForForm`): brings the main
    /// window, and the form waited for, forward.
    package var showMainWindow: (() -> Void)?

    /// Settings over `memory`, opening on the row it kept, or on Notifications the first time.
    package init(memory: any SettingsMemory = MemorySettingsMemory(), channel: Channel = BuildIdentity.channel) {
        self.memory = memory
        navigationPanes = SettingsPaneKind.navigation(in: channel)
        storedPane = Self.restoredPane(from: memory, navigation: navigationPanes)
        if case .account(let account, _) = storedPane {
            storedChosen = account
        }
    }

    /// The chosen pane, its tab included for an account row.
    package var pane: SettingsPane {
        registrar.access(self, keyPath: \.pane)
        return storedPane
    }

    /// The account rows of the pane list, in the registry's order.
    package var accounts: [SettingsAccount] {
        registrar.access(self, keyPath: \.accounts)
        return storedAccounts
    }

    /// What the pane list says about server sign-outs, under the account rows (H-4): the ones Fabric keeps trying, with
    /// Stop Trying, and the ones it stopped, could not try or cannot end from this Mac, with Dismiss.
    package var signOutNotices: [SignOutNotice] {
        registrar.access(self, keyPath: \.signOutNotices)
        return storedNotices
    }

    /// Hears a press on a sign-out notice's button, with the notice's kind as it was drawn.
    package var signOutNoticePressed: ((AccountKey, SignOutNoticeKind) -> Void)?

    /// The person pressed the button of `account`'s sign-out notice, drawn as `kind`.
    package func pressSignOutNotice(_ account: AccountKey, kind: SignOutNoticeKind) {
        signOutNoticePressed?(account, kind)
    }

    /// Whether the list of accounts on this Mac could be read the last time it was asked for: while it cannot, the
    /// account rows are the last ones known and the pane list says the list can't be read (3.24), never that no
    /// account is signed in.
    package var accountsReadable: Bool {
        registrar.access(self, keyPath: \.accountsReadable)
        return storedReadable
    }

    /// The window's chosen account (3.24, "Rows that belong to one account"): the account row last chosen in the pane
    /// list or in an Account pop-up while it is still signed in, else the first account; none while no account is.
    package var chosenAccount: SettingsAccount? {
        registrar.access(self, keyPath: \.chosenAccount)
        return storedAccounts.first { $0.key == storedChosen } ?? storedAccounts.first
    }

    /// Whether Notifications and Privacy & Security head their per-account part with the Account pop-up: only with two
    /// or more accounts signed in.
    package var showsAccountPopUp: Bool {
        accounts.count >= 2
    }

    /// The row a destination asked to focus, until the pane reports it focused.
    package var focus: SettingsFocus? {
        registrar.access(self, keyPath: \.focus)
        return storedFocus
    }

    /// The pane list's badges.
    package var badges: SettingsBadges {
        registrar.access(self, keyPath: \.badges)
        return storedBadges
    }

    /// Whether the window is open.
    package var presence: SettingsPresence {
        registrar.access(self, keyPath: \.presence)
        return storedPresence
    }

    /// Whether an account operation's password sheet waits for a form holding what the person typed (New Room, Invite
    /// People, Report) to close in the main window (the fourth audit's S-B1): the form is never closed under the person,
    /// so the content column says what waits, with Show Main Window, and the sheet shows once the form closed.
    package var authenticationWaitsForForm: Bool {
        registrar.access(self, keyPath: \.authenticationWaitsForForm)
        return storedWaitsForForm
    }

    /// Says whether a password sheet waits for a form in the main window.
    package func setAuthenticationWaitsForForm(_ waits: Bool) {
        guard waits != storedWaitsForForm else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.authenticationWaitsForForm) {
            storedWaitsForForm = waits
        }
    }

    /// The tab `account`'s form opens on: the one it showed last, kept across relaunches, else Account Information.
    package func tab(of account: AccountKey) -> AccountSettingsTab {
        memory.tab(of: account) ?? .accountInformation
    }

    /// Opens Settings on `pane`, focusing `focus` once the pane shows. An account row's pane chooses its account; any
    /// other pane chooses `account`, the one the opener names or else the account of the main window that opened it
    /// (3.24, "When Settings opens, the chosen account is the one the opener names, else the account of the main window
    /// that was key last, else the first account"), so Notifications and Privacy & Security show that account.
    package func open(_ pane: SettingsPane, focus: SettingsFocus? = nil, account: AccountKey? = nil) {
        if let account, case .pane = pane.row {
            choose(account)
        }
        select(pane)
        registrar.withMutation(of: self, keyPath: \.focus) {
            storedFocus = focus
        }
        registrar.withMutation(of: self, keyPath: \.presence) {
            storedPresence = .open
        }
    }

    /// Opens Settings on `shown`'s row (the account menu's and the profile menu's Settings…), else on the window's chosen
    /// account's row, on the tab it showed last, focusing `focus`; with no account at all it opens Notifications.
    package func openAccounts(preferring shown: AccountKey?, focus: SettingsFocus? = nil) {
        guard let account = shown ?? chosenAccount?.key else {
            open(.notifications, focus: focus)
            return
        }
        open(.account(account, tab: tab(of: account)), focus: focus)
    }

    /// Asked before the shown pane gives way to another: true when it holds the change, which it makes later by calling
    /// `proceed` once the person agreed (Settings asks before a recovery key shown only once leaves the screen); false to
    /// let it go at once.
    package var beforeLeaving: ((_ proceed: @escaping @MainActor () -> Void) -> Bool)?

    /// Shows `pane` in the open window, once `beforeLeaving` lets the shown one go; meanwhile the pane list stays on the
    /// shown pane. An account row chooses its account and keeps its tab for the next opening.
    package func select(_ pane: SettingsPane) {
        if pane != storedPane, let hold = beforeLeaving, hold({ [weak self] in self?.show(pane) }) {
            registrar.withMutation(of: self, keyPath: \.pane) {}
            return
        }
        show(pane)
    }

    /// Shows `pane`.
    private func show(_ pane: SettingsPane) {
        if case .account(let account, let tab) = pane {
            memory.remember(tab, of: account)
            choose(account)
        }
        switch pane.row {
        case .pane(let kind) where !navigationPanes.contains(kind): break
        default: memory.lastRow = pane.row
        }
        registrar.withMutation(of: self, keyPath: \.pane) {
            storedPane = pane
        }
    }

    /// The pane list chose `row`: an account row opens on the tab its account showed last.
    package func select(_ row: SettingsPaneRow) {
        switch row {
        case .account(let account): select(.account(account, tab: tab(of: account)))
        case .pane(let kind): select(kind.pane)
        }
    }

    /// The shown account's header chose `tab`; nothing changes while a pane other than an account's shows.
    package func selectTab(_ tab: AccountSettingsTab) {
        guard case .account(let account, _) = pane else {
            return
        }
        select(.account(account, tab: tab))
    }

    /// An Account pop-up chose `account`: the window's chosen account, which the pane list's account row follows.
    package func chooseAccount(_ account: AccountKey) {
        choose(account)
    }

    /// A pane's row asks whether to take `row`'s focus: true when a destination asked for it and the row can take it.
    /// The request ends either way, so a request the row cannot take (the Status field while Show when I'm online is
    /// off) never lands on the same row of another account's form shown later.
    package func claimFocus(_ row: SettingsFocus, available: Bool) -> Bool {
        guard focus == row else {
            return false
        }
        focusHandled()
        return available
    }

    /// The pane focused the row a destination named.
    package func focusHandled() {
        registrar.withMutation(of: self, keyPath: \.focus) {
            storedFocus = nil
        }
    }

    /// The signed-in accounts changed (sign-in, sign-out, a guest's upgrade, a new display name): the account rows follow
    /// the registry's order, and a chosen account row whose account signed out gives way to the first account, or to
    /// Notifications when none is left. A `complete` list is the registry's answer; before it, the rows are only the
    /// accounts whose sessions are open, so an account missing from them has not signed out and its kept row stays chosen
    /// (a relaunch restores it once the registry answers). While the list cannot be read (`readable` false) the rows are
    /// the last ones known, which are never complete, and the pane list says so.
    package func showAccounts(_ accounts: [SettingsAccount], complete: Bool = true, readable: Bool = true) {
        registrar.withMutation(of: self, keyPath: \.accounts) {
            storedAccounts = accounts
        }
        if storedReadable != readable {
            registrar.withMutation(of: self, keyPath: \.accountsReadable) {
                storedReadable = readable
            }
        }
        registrar.withMutation(of: self, keyPath: \.chosenAccount) {}
        guard complete, case .account(let account, _) = storedPane, !accounts.contains(where: { $0.key == account }) else {
            return
        }
        select(accounts.first.map { .account($0.key, tab: tab(of: $0.key)) } ?? .notifications)
    }

    /// The sign-out notices the pane list draws under the account rows (H-4).
    package func showSignOutNotices(_ notices: [SignOutNotice]) {
        guard notices != storedNotices else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.signOutNotices) {
            storedNotices = notices
        }
    }

    /// `account` left this Mac (signed out or removed): its row goes at once and stops being the chosen account, and a
    /// chosen account row of it gives way to the first remaining account, or to Notifications when none is left, even
    /// while the other rows are not the registry's answer (it cannot be read, or has not answered yet).
    package func accountLeft(_ account: AccountKey) {
        if storedAccounts.contains(where: { $0.key == account }) {
            registrar.withMutation(of: self, keyPath: \.accounts) {
                storedAccounts.removeAll { $0.key == account }
            }
        }
        if storedChosen == account {
            registrar.withMutation(of: self, keyPath: \.chosenAccount) {
                storedChosen = nil
            }
        }
        guard case .account(account, _) = storedPane else {
            return
        }
        select(storedAccounts.first.map { .account($0.key, tab: tab(of: $0.key)) } ?? .notifications)
    }

    /// The pane list's badges changed.
    package func showBadges(_ badges: SettingsBadges) {
        guard badges != storedBadges else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.badges) {
            storedBadges = badges
        }
    }

    /// The window closed.
    package func close() {
        if case .pane(let kind) = storedPane.row, !navigationPanes.contains(kind) {
            show(Self.restoredPane(from: memory, navigation: navigationPanes))
        }
        registrar.withMutation(of: self, keyPath: \.presence) {
            storedPresence = .closed
        }
    }

    /// Restores the last choice available in the list, including when an older version remembered Agents.
    private static func restoredPane(from memory: any SettingsMemory, navigation: [SettingsPaneKind]) -> SettingsPane {
        guard let row = memory.lastRow else { return .notifications }
        if case .pane(let kind) = row, !navigation.contains(kind) { return .notifications }
        return pane(of: row, memory: memory)
    }

    /// Makes `account` the window's chosen account.
    private func choose(_ account: AccountKey) {
        guard storedChosen != account else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.chosenAccount) {
            storedChosen = account
        }
    }

    /// The pane a kept row opens: an account row on its kept tab.
    private static func pane(of row: SettingsPaneRow, memory: any SettingsMemory) -> SettingsPane {
        switch row {
        case .account(let account): .account(account, tab: memory.tab(of: account) ?? .accountInformation)
        case .pane(let kind): kind.pane
        }
    }
}

/// One signed-in account's row in the pane list (3.24): its key, user ID, display name and access, in the registry's
/// order. A guest's second line reads "Guest" in place of the user ID.
nonisolated package struct SettingsAccount: Sendable, Equatable {
    /// The account.
    package let key: AccountKey
    /// Its user ID.
    package let userId: UserId
    /// Its display name, when it has one.
    package let displayName: UserText?
    /// Whether it is a full account or a guest.
    package let access: AccountAccess

    /// A row of its parts.
    package init(key: AccountKey, userId: UserId, displayName: UserText?, access: AccountAccess) {
        self.key = key
        self.userId = userId
        self.displayName = displayName
        self.access = access
    }

    /// Whether the account is a guest (`guest_access.md`): its rows a guest cannot use are left out of every pane.
    package var isGuest: Bool {
        access == .guest
    }
}

/// The badges of the pane list (3.24, `settingsNavBadgesFollowTheirFacts`): the Agents row's count of pending requests
/// and the Privacy & Security row's dot while a signed-in full account's Mac is unverified. Nothing else has a badge.
nonisolated package struct SettingsBadges: Sendable, Equatable {
    /// The agent requests waiting for the user.
    package let pendingAgentRequests: Int
    /// Whether a signed-in full account's `SecurityOverview` reports this Mac unverified.
    package let macUnverified: Bool

    /// No request waits and every Mac is verified.
    package static let none = SettingsBadges(pendingAgentRequests: 0, macUnverified: false)

    /// Badges of their facts; a negative count is read as none.
    package init(pendingAgentRequests: Int, macUnverified: Bool) {
        self.pendingAgentRequests = max(0, pendingAgentRequests)
        self.macUnverified = macUnverified
    }

    /// The badge `kind`'s row carries.
    package func badge(of kind: SettingsPaneKind) -> SettingsBadge? {
        switch kind {
        case .agents: pendingAgentRequests > 0 ? .count(pendingAgentRequests) : nil
        case .privacyAndSecurity: macUnverified ? .dot : nil
        case .notifications, .appearance, .messagesAndMedia, .shortcuts, .accessibility, .calls, .storage, .sync, .softwareUpdates, .advanced: nil
        }
    }
}

/// A pane row's badge.
nonisolated package enum SettingsBadge: Sendable, Equatable {
    /// A count pill (C29).
    case count(Int)
    /// An 8 pt dot in `accent`.
    case dot
}

/// A row a destination names, which the pane scrolls into view and focuses (3.24, `settingsDestinationsLandOnTheirRow`).
nonisolated package enum SettingsFocus: Sendable, Equatable {
    /// Account Information's Status field (the profile menu's Status…).
    case statusField
    /// Privacy & Security's This Mac row (3.14's Settings badge for an unverified Mac).
    case thisMac
}

/// Whether the Settings window is open.
package enum SettingsPresence: Equatable {
    /// Closed.
    case closed
    /// Open.
    case open
}

/// Where the Settings window keeps the chosen row and each account's last tab, so they come back after a relaunch
/// (3.24 "Restoration"). The app keeps them in its user defaults; tests keep them in memory.
@MainActor
package protocol SettingsMemory: AnyObject {
    /// The row chosen last.
    var lastRow: SettingsPaneRow? { get set }
    /// The tab `account`'s form showed last.
    func tab(of account: AccountKey) -> AccountSettingsTab?
    /// `account`'s form now shows `tab`.
    func remember(_ tab: AccountSettingsTab, of account: AccountKey)
    /// Forgets the tab, and the chosen row, of every account but `accounts`: nothing of an account that left is kept.
    func keepOnly(_ accounts: Set<AccountKey>)
}

/// The Settings memory of one process run, for tests and for a window without user defaults.
package final class MemorySettingsMemory: SettingsMemory {
    /// The row chosen last.
    package var lastRow: SettingsPaneRow?
    /// Each account's last tab.
    private var tabs: [AccountKey: AccountSettingsTab] = [:]

    /// An empty memory.
    package init() {}

    /// The tab `account` showed last.
    package func tab(of account: AccountKey) -> AccountSettingsTab? {
        tabs[account]
    }

    /// Keeps `tab` for `account`.
    package func remember(_ tab: AccountSettingsTab, of account: AccountKey) {
        tabs[account] = tab
    }

    /// Forgets every other account's tab and row.
    package func keepOnly(_ accounts: Set<AccountKey>) {
        tabs = tabs.filter { accounts.contains($0.key) }
        if case .account(let account) = lastRow, !accounts.contains(account) {
            lastRow = nil
        }
    }
}

/// The text codes the kept rows and tabs are stored as, so a value written by one build reads back in the next and an
/// unknown code reads as nothing kept.
nonisolated package enum SettingsMemoryCode {
    /// The code of `row`: `account:<key>` or the pane's name.
    package static func code(of row: SettingsPaneRow) -> String {
        switch row {
        case .account(let account): "account:" + account.rawValue
        case .pane(let kind): code(of: kind)
        }
    }

    /// The row `code` names, or nothing for a code this build does not know.
    package static func row(_ code: String) -> SettingsPaneRow? {
        if code.hasPrefix("account:") {
            return (try? AccountKey(String(code.dropFirst("account:".count)))).map(SettingsPaneRow.account)
        }
        return SettingsPaneKind.allCases.first { self.code(of: $0) == code }.map(SettingsPaneRow.pane)
    }

    /// The code of `tab`.
    package static func code(of tab: AccountSettingsTab) -> String {
        switch tab {
        case .accountInformation: "accountInformation"
        case .devices: "devices"
        case .serverSettings: "serverSettings"
        }
    }

    /// The tab `code` names, or nothing for a code this build does not know.
    package static func tab(_ code: String) -> AccountSettingsTab? {
        AccountSettingsTab.allCases.first { self.code(of: $0) == code }
    }

    /// The code of a pane of the list.
    private static func code(of kind: SettingsPaneKind) -> String {
        switch kind {
        case .notifications: "notifications"
        case .appearance: "appearance"
        case .messagesAndMedia: "messagesAndMedia"
        case .shortcuts: "shortcuts"
        case .accessibility: "accessibility"
        case .calls: "calls"
        case .privacyAndSecurity: "privacyAndSecurity"
        case .agents: "agents"
        case .storage: "storage"
        case .sync: "sync"
        case .softwareUpdates: "softwareUpdates"
        case .advanced: "advanced"
        }
    }
}

/// One value that views observe: the Settings composition keeps what it reads (an account's notification pane, the
/// space its store uses) in boxes, so a pane drawn from them follows each change.
///
/// ```swift
/// let used = ObservedValue<Int64?>(nil)
/// used.value = 1_048_576
/// ```
package final class ObservedValue<Value>: Observable {
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The value.
    private var stored: Value

    /// A box holding `value`.
    package init(_ value: Value) {
        stored = value
    }

    /// The value; setting it tells the views that read it.
    package var value: Value {
        get {
            registrar.access(self, keyPath: \.value)
            return stored
        }
        set {
            registrar.withMutation(of: self, keyPath: \.value) {
                stored = newValue
            }
        }
    }
}
