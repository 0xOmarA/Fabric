internal import FabricCore
package import FabricPresentation

/// The sentences of the Settings window's pane list and headers (DESIGN.md 3.24).
nonisolated package enum SettingsCopy {
    /// The window's title while an account row is chosen.
    package static let accounts = "Accounts"
    /// The command row under the account rows.
    package static let addAccount = "Add Account…"
    /// A guest account's second line in the pane list.
    package static let guest = "Guest"
    /// The pane list's accessibility label.
    package static let paneList = "Settings sections"
    /// The help button's accessibility label.
    package static let help = "Help"
    /// The line the account-dependent parts show while no account is signed in.
    package static let signInFirst = "Sign in to change these settings."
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
        case .notifications: "Notifications"
        case .appearance: "Appearance"
        case .messagesAndMedia: "Messages & Media"
        case .calls: "Calls"
        case .privacyAndSecurity: "Privacy & Security"
        case .agents: "Agents"
        case .storage: "Storage"
        case .advanced: "Advanced"
        }
    }

    /// The symbol of a pane of the list (3.24's table).
    package static func symbol(_ kind: SettingsPaneKind) -> SymbolName {
        switch kind {
        case .notifications: .bell
        case .appearance: .paintbrush
        case .messagesAndMedia: .textBubble
        case .calls: .video
        case .privacyAndSecurity: .handRaised
        case .agents: .appConnectedToAppBelowFill
        case .storage: .internaldrive
        case .advanced: .gearshape
        }
    }

    /// The Fabric Help anchor each pane's help button opens.
    package static func helpAnchor(_ pane: SettingsPane) -> String {
        switch pane.row {
        case .account: "settings-accounts"
        case .pane(.notifications): "settings-notifications"
        case .pane(.appearance): "settings-appearance"
        case .pane(.messagesAndMedia): "settings-messages-and-media"
        case .pane(.calls): "settings-calls"
        case .pane(.privacyAndSecurity): "settings-privacy-and-security"
        case .pane(.agents): "settings-agents"
        case .pane(.storage): "settings-storage"
        case .pane(.advanced): "settings-advanced"
        }
    }

    /// An account tab's title (3.24.2).
    package static func tab(_ tab: AccountSettingsTab) -> String {
        switch tab {
        case .accountInformation: "Account Information"
        case .devices: "Devices"
        case .serverSettings: "Server Settings"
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

    /// What VoiceOver reads for an account row.
    package static func accessibilityLabel(_ account: SettingsAccount) -> String {
        account.isGuest ? "Guest account" : "\(name(of: account)), \(account.userId.rawValue), account"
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
