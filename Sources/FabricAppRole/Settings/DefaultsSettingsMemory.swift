package import FabricCore
package import FabricPresentation
package import Foundation

/// Settings' chosen row and each account's last tab in the app's user defaults (DESIGN.md 3.24, "Restoration"), beside
/// the window's other settings, as the text codes `SettingsMemoryCode` writes, so a code an older or newer build wrote
/// reads as nothing kept.
///
/// ```swift
/// let memory = DefaultsSettingsMemory(defaults: .standard)
/// memory.lastRow = .pane(.calls)
/// ```
package final class DefaultsSettingsMemory: SettingsMemory {
    /// The key of the chosen row.
    private static let rowKey = "FabricSettingsRow"
    /// The key of the tabs, a dictionary of account key to tab code.
    private static let tabsKey = "FabricSettingsTabs"
    /// The defaults.
    private let defaults: UserDefaults

    /// A memory in `defaults`.
    package init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// The row chosen last.
    package var lastRow: SettingsPaneRow? {
        get {
            defaults.string(forKey: Self.rowKey).flatMap(SettingsMemoryCode.row)
        }
        set {
            defaults.set(newValue.map(SettingsMemoryCode.code), forKey: Self.rowKey)
        }
    }

    /// The tab `account` showed last.
    package func tab(of account: AccountKey) -> AccountSettingsTab? {
        (defaults.dictionary(forKey: Self.tabsKey)?[account.rawValue] as? String).flatMap(SettingsMemoryCode.tab)
    }

    /// Keeps `tab` for `account`.
    package func remember(_ tab: AccountSettingsTab, of account: AccountKey) {
        var tabs = defaults.dictionary(forKey: Self.tabsKey) ?? [:]
        tabs[account.rawValue] = SettingsMemoryCode.code(of: tab)
        defaults.set(tabs, forKey: Self.tabsKey)
    }

    /// Forgets the tab of every account but `accounts`, and the chosen row when it is another account's.
    package func keepOnly(_ accounts: Set<AccountKey>) {
        let kept = Set(accounts.map(\.rawValue))
        if let tabs = defaults.dictionary(forKey: Self.tabsKey) {
            let remaining = tabs.filter { kept.contains($0.key) }
            if remaining.count != tabs.count {
                defaults.set(remaining, forKey: Self.tabsKey)
            }
        }
        if case .account(let account) = lastRow, !kept.contains(account.rawValue) {
            lastRow = nil
        }
    }
}
