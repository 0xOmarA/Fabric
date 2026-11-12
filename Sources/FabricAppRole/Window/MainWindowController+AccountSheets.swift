package import FabricCore
package import FabricPresentation
internal import os

/// The window fills Account Information's two slots (DESIGN 3.30.5, 3.22.11): Sign Out of All Devices… and Deactivate
/// Account… open their consent on the Settings window, and a guest's Create Account… (from Account Information or from
/// any place that offers it) opens Settings on the guest's Account Information with Create an Account over it.
extension MainWindowController: AccountDeparturePresenting, GuestUpgradePresenting {
    /// Shows the consent for `action` of `account` on the Settings window that drew its button.
    package func present(_ action: AccountDepartureAction, for account: AccountKey) {
        guard let models = settings?.panes.accountModels(account) else {
            Log.ui.fault("a departure consent was asked for an account whose Settings are not open")
            return
        }
        models.presentDeparture(action)
    }

    /// Opens Settings on `account`'s Account Information and shows Create an Account there.
    package func presentUpgrade(of account: AccountKey) {
        openSettings(.account(account, tab: .accountInformation), account: account)
        guard case .ready(let models)? = settings?.panes.paneState(of: account) else {
            Log.ui.notice("Create an Account waits for the guest's session to open")
            return
        }
        models.presentUpgrade()
    }
}
