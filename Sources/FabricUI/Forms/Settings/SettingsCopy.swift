internal import FabricCore
package import FabricPresentation
internal import FabricStrings

/// The sentences of the Settings window's pane list and headers (DESIGN.md 3.24). The words the window's frame and its
/// pane list show come from `Localization/en.strings` in the user's language (ES 1.8.13).
nonisolated package enum SettingsCopy {
    /// The window's title while an account row is chosen.
    package static var accounts: String { L10n.settingsAccounts() }
    /// The name the window's modal header shows: "Preferences", as Slack's does (`preferences/003`).
    package static var windowTitle: String { L10n.settingsWindowTitle() }
    /// The modal header's close ×.
    package static var close: String { L10n.settingsClose() }
    /// The command row under the account rows.
    package static var addAccount: String { L10n.settingsAddAccount() }
    /// A guest account's second line in the pane list.
    package static var guest: String { L10n.settingsGuest() }
    /// The pane list's accessibility label.
    package static var paneList: String { L10n.settingsPaneList() }
    /// The line the account-dependent parts show while no account is signed in.
    package static let signInFirst = "Sign in to change these settings."
    /// The pane list's line under the account rows while the list of accounts on this Mac cannot be read.
    package static let accountsUnreadable = "Can't read the list of accounts right now. No account was signed out."
    /// The pane list's notice under the account rows for an account signed out of this Mac whose session the server still
    /// lists while Fabric keeps trying to end it (H-4).
    package static let unendedSession =
        "This Mac is signed out, but the server still lists its session. Fabric keeps trying. You can also remove it from Sessions on another device."

    /// The notice of the user whose address is `user`: the address over the sentence.
    package static func unendedSession(of user: String) -> String {
        user + "\n" + unendedSession
    }

    /// The content column's line while an operation's password sheet waits for a form with what the person typed to
    /// close in the main window (S-B1).
    package static let authenticationWaitsForForm = "Fabric needs your password to go on. First finish or close the form open in the main window."
    /// The button of that line, which brings the main window forward.
    package static let showMainWindow = "Show Main Window"

    /// The line an account's panes show while its data is opened on this Mac.
    package static let accountLoading = "Loading this account's settings…"
    /// The line an account's panes show when its data cannot be opened on this Mac.
    package static let accountUnavailable = "Fabric can't open this account's data on this Mac."
    /// The example card's caption (C69).
    package static let example = "Here's an example:"

    /// The window title and pane header of `pane`.
    package static func title(_ pane: SettingsPane) -> String {
        switch pane.row {
        case .account: accounts
        case .pane(let kind): title(kind)
        }
    }

    /// The name of a pane of the list.
    package static func title(_ kind: SettingsPaneKind) -> String {
        switch kind {
        case .notifications: L10n.settingsPaneNotifications()
        case .appearance: L10n.settingsPaneAppearance()
        case .messagesAndMedia: L10n.settingsPaneMessagesAndMedia()
        case .calls: L10n.settingsPaneCalls()
        case .privacyAndSecurity: L10n.settingsPanePrivacyAndSecurity()
        case .agents: L10n.settingsPaneAgents()
        case .storage: L10n.settingsPaneStorage()
        case .advanced: L10n.settingsPaneAdvanced()
        }
    }

    /// The symbol of a pane of the list (3.24's table).
    package static func symbol(_ kind: SettingsPaneKind) -> SymbolName {
        switch kind {
        case .notifications: .bell
        case .appearance: .paintbrush
        case .messagesAndMedia: .textBubble
        case .calls: .video
        case .privacyAndSecurity: .lock
        case .agents: .point3ConnectedTrianglepathDotted
        case .storage: .internaldrive
        case .advanced: .gearshape
        }
    }

    /// An account tab's title (3.24.2).
    package static func tab(_ tab: AccountSettingsTab) -> String {
        switch tab {
        case .accountInformation: "Account information"
        case .devices: "Devices"
        case .serverSettings: "Server settings"
        }
    }

    /// What VoiceOver reads for a pane row with `badge`.
    package static func accessibilityLabel(_ kind: SettingsPaneKind, badge: SettingsBadge?) -> String {
        switch (kind, badge) {
        case (.agents, .count(let count)): "\(title(kind)), \(count) \(count == 1 ? "request" : "requests") waiting"
        case (.privacyAndSecurity, .dot): "\(title(kind)), this Mac isn't verified"
        default: title(kind)
        }
    }

    /// What VoiceOver reads for an account row: its name, its user ID, and that it is an account; an account without a
    /// display name shows its user ID as its name, which the label reads once.
    package static func accessibilityLabel(_ account: SettingsAccount) -> String {
        guard !account.isGuest else {
            return "Guest account"
        }
        let name = name(of: account)
        return name == account.userId.rawValue ? "\(name), account" : "\(name), \(account.userId.rawValue), account"
    }

    /// The name an account row shows: its display name, else its user ID.
    package static func name(of account: SettingsAccount) -> String {
        account.displayName?.revealForDisplay() ?? account.userId.rawValue
    }

    /// The second line of an account row: the user ID, or "Guest".
    package static func detail(of account: SettingsAccount) -> String {
        account.isGuest ? guest : account.userId.rawValue
    }
}
