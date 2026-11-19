package import Foundation

/// Whether the system's AutoFill list may open beside the app's text fields (2026-11-17, row K11): the list AppKit's
/// AutoFill controller opens beside a password or user-name field ("Auto-Complete 2 Results", offering the person's
/// password manager and the system's Passwords), a window of its own (`SPRoundedWindow`) that asks for Touch ID or opens
/// the password manager when chosen.
///
/// The shipping app leaves it as the system has it (`system`): a person's passwords fill Fabric's sign-in as anywhere
/// else. A test copy (a bundle `scripts/bundle.sh --suite` assembled, whose launch reads `AppLaunchOptions.suite`) turns
/// it off (`off`), for every field it has, AppKit's and SwiftUI's alike: the list would stand on the owner's screen
/// beside the copy's window, offer his own password manager to a check that finds controls by name, and sit in front of
/// the sheet a row answers. It is turned off through the defaults AppKit's AutoFill reads (`NSAutoFillHeuristicsEnabled`,
/// which picks the fields, `NSAutoFillPanelEnabled`, the list, and `NSAutoFillSystemInsertMenuEnabled`, the AutoFill
/// items of a field's context menu, whose "Passwords…" a check that finds items by name could choose), set to false in
/// the process's volatile argument domain, the one a `-NSAutoFillPanelEnabled NO` launch argument fills: it outranks every
/// persistent domain, lives only as long as the process and is never written, so the person's own settings, the other
/// apps and the keychain see nothing. One switch covers every field the process has, so no field needs a setting of its
/// own. What is proven, and what is not (2026-11-17): row K11's Create Identity part, launched WITH these defaults as
/// real launch arguments as well (`scripts/suite-launch-arguments`), showed no AutoFill list while the password sheet
/// was up; whether this in-process setting alone keeps the list away is unproven (K11's
/// `FABRIC_K11_LAUNCH_ARGUMENTS=off` mode would show it and has not been run, since a failure puts the list on the
/// owner's screen). The content types Fabric's fields declare (`SetupField.contentType`, `PrefsSecureInput`'s `content`: user names,
/// passwords, new passwords, one-time codes, email addresses, telephone numbers) only tell that controller which list
/// to offer.
///
/// ```swift
/// options.autoFill.apply(to: .standard)   // as the app role starts, before any window
/// ```
nonisolated package enum SuiteAutoFillChoice: Sendable, Equatable {
    /// The system's AutoFill, as the shipping app has it.
    case system
    /// No AutoFill list beside any field: a test copy.
    case off

    /// The defaults AppKit's AutoFill reads before it offers the list or its context-menu items.
    package static let defaults = ["NSAutoFillHeuristicsEnabled", "NSAutoFillPanelEnabled", "NSAutoFillSystemInsertMenuEnabled"]

    /// Sets the choice in `defaults`: for `off`, both defaults false in the volatile argument domain, keeping the
    /// arguments the process was started with; for `system`, nothing.
    package func apply(to defaults: UserDefaults) {
        guard case .off = self else {
            return
        }
        var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        for key in Self.defaults {
            arguments[key] = false
        }
        // A volatile domain is replaced whole; setting one that exists raises, so the old one goes first.
        defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    }
}
