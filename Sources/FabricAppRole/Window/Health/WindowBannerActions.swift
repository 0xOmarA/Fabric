internal import AppKit
internal import FabricAPI
internal import FabricCore
package import FabricNotify
internal import FabricPresentation
package import FabricRuntime
package import FabricUI
internal import os

/// The banners' and the notification pane's one-button fixes (ES 1.8.11) carried out through PN's platform API and the
/// window: Login Items through the registration's own System Settings call, the notification permission asked through
/// the interface role's authorization monitor (it asks only while the permission is undecided), Fabric's page in
/// System Settings › Notifications through the window's opener, Settings panes in the window's Settings, and
/// re-authentication through the window's sheet.
///
/// ```swift
/// let actions = WindowBannerActions(window: window, registration: registration, authorization: monitor, bundle: "app.fabric")
/// actions.perform(.openLoginItems)
/// ```
package final class WindowBannerActions: BannerActions {
    /// The window whose Settings and sheets the fixes open.
    private weak var window: MainWindowController?
    /// The background item, when this process registers one.
    private let registration: (any AgentRegistration)?
    /// The one notification permission's monitor.
    private let authorization: AuthorizationMonitor
    /// Fabric's bundle identifier, which names its page in System Settings › Notifications.
    private let bundle: String
    /// The fixes that run off the main actor.
    private let tasks = ModelTasks()
    /// The fixes carried out, in order (tests and diagnostics).
    package private(set) var performed: [BannerButton] = []

    /// Fixes over `window`, `registration` (nil when this process never registers an agent), `authorization` and the
    /// bundle `bundle`.
    package init(window: MainWindowController, registration: (any AgentRegistration)?, authorization: AuthorizationMonitor, bundle: String) {
        self.window = window
        self.registration = registration
        self.authorization = authorization
        self.bundle = bundle
    }

    /// Runs the first-run permission action and waits for macOS to answer.
    package func answerFirstRunNotificationPermission() async -> AuthorizationRequestOutcome {
        performed.append(.requestNotificationPermission)
        return await authorization.answerOnboarding()
    }

    /// Carries out `button`.
    package func perform(_ button: BannerButton) {
        if case .restricted(.locked, _)? = window?.session?.health.restriction {
            switch button {
            case .verifyThisMac, .setUpRecovery, .showRecoveryKey, .restoreFromRecoveryKey, .continueIdentitySetup:
                return
            default:
                break
            }
        }
        performed.append(button)
        switch button {
        case .openLoginItems:
            guard let registration else {
                Log.platform.notice("Login Items asked for in a process that registers no agent")
                return
            }
            tasks.spawn {
                await registration.openLoginItemsSettings()
            }
        case .requestNotificationPermission:
            let authorization = authorization
            tasks.spawn {
                await authorization.onboardingCompleted()
            }
        case .openNotificationPermissionSettings:
            window?.parts.systemSettings.open(.notifications(bundleIdentifier: bundle))
        case .showSettings(let pane):
            window?.openSettings(pane)
        case .reauthenticate:
            window?.presentReauthentication()
        case .reviewRetiredSession:
            if let window, let key = window.session?.surface.key {
                window.openSettings(.account(key, tab: .devices))
            }
        case .contactAdministrator(let url):
            window?.openExternal(url)
        case .showNotice(let room, let event):
            guard let account = window?.shownAccount else {
                return
            }
            window?.navigate(to: .event(account, room, event, .main))
        case .verifyThisMac:
            window?.openEncryptionReminder(.verifyThisMac)
        case .setUpRecovery:
            window?.openEncryptionReminder(.setUpRecovery)
        case .showRecoveryKey:
            window?.openEncryptionReminder(.showRecoveryKey)
        case .restoreFromRecoveryKey:
            window?.openEncryptionReminder(.restoreFromRecoveryKey)
        case .continueIdentitySetup:
            window?.openEncryptionReminder(.continueIdentitySetup)
        case .retryForward(let id):
            window?.session?.health.retryForward(id)
        }
    }
}
