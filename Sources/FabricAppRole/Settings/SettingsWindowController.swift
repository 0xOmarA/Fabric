package import AppKit
package import FabricCore
package import FabricCallMedia
package import FabricMedia
package import FabricPresentation
package import FabricTextLayout
package import FabricUI
internal import FabricVoIP

/// The Settings window (ES 1.8.11): FabricUI's settings root over a `SettingsModel`, every pane a view over its own
/// subsystem's model.
///
/// | Pane | Content |
/// |---|---|
/// | Accounts | the shown account's sessions (`SessionsModel` over `DeviceSessions`) with its account-management links |
/// | Notifications | `NotificationSettingsModel` over `NotificationSettingsBackend`, once the account's facts were read |
/// | Security | `SecurityModel` and `SecurityActionModel` over `SecurityGateway` |
/// | Appearance | the timeline's text size |
/// | Media | the media caches' use and Clear Media Cache |
/// | Calls | the camera of the next call and the capture permissions |
/// | Storage | `StorageSettingsModel` over the damaged `ui.sqlite` files and the draft store |
/// | Advanced | Export Logs |
///
/// An account's panes say that one must sign in while no account is shown. Each pane's controller is built once per
/// shown account and kept while the window lives, so a pane keeps its state when the user switches panes; showing
/// another account rebuilds the window's content.
package final class SettingsWindowController: NSWindowController {
    /// The settings model: the selected pane and whether the window is open.
    package let model: SettingsModel
    /// Builds the panes.
    package let panes: SettingsPanes

    /// A Settings window over `model` whose panes come from `panes`.
    package init(model: SettingsModel, panes: SettingsPanes) {
        self.model = model
        self.panes = panes
        let window = NSWindow(contentViewController: Self.content(model: model, panes: panes))
        window.title = AppCopy.settingsTitle
        window.styleMask = [.titled, .closable, .resizable]
        window.setFrameAutosaveName("FabricSettingsWindow")
        window.isReleasedWhenClosed = false
        super.init(window: window)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows the panes of `account` (nil: no account is shown).
    package func show(account: AccountSettings?) {
        guard panes.account !== account else {
            return
        }
        panes.account = account
        window?.contentViewController = Self.content(model: model, panes: panes)
    }

    /// The window's content over `panes`.
    private static func content(model: SettingsModel, panes: SettingsPanes) -> NSViewController {
        FormHosting.settings(model) { [weak panes] pane in
            panes?.controller(for: pane) ?? PaneSlotController(text: AppCopy.paneNeedsAccount)
        }
    }
}

/// The controllers of the Settings panes, built on first use and kept until the shown account changes.
package final class SettingsPanes {
    /// The window parts the panes act through.
    private let window: SettingsWindowParts
    /// The shown account's panes; nil while no account is shown.
    package var account: AccountSettings? {
        didSet {
            built = [:]
        }
    }
    /// The controllers built so far.
    private var built: [SettingsPane: NSViewController] = [:]
    /// The storage pane's model, once the pane was built.
    package private(set) var storageModel: StorageSettingsModel?

    /// Panes acting through `window`.
    package init(window: SettingsWindowParts) {
        self.window = window
    }

    /// The controller of `pane`, built once.
    package func controller(for pane: SettingsPane) -> NSViewController {
        if let existing = built[pane] {
            return existing
        }
        let made = make(pane)
        built[pane] = made
        return made
    }

    /// Builds the controller of `pane`.
    private func make(_ pane: SettingsPane) -> NSViewController {
        switch pane {
        case .accounts:
            guard let account else {
                return PaneSlotController(text: AppCopy.paneNeedsAccount)
            }
            return sessionsSlot(of: account)
        case .notifications:
            guard let account else {
                return PaneSlotController(text: AppCopy.paneNeedsAccount)
            }
            return notificationsSlot(of: account)
        case .security:
            guard let account else {
                return PaneSlotController(text: AppCopy.paneNeedsAccount)
            }
            return FormHosting.securitySettings(overview: account.security, actions: account.securityActions, chooser: window.chooser)
        case .appearance:
            return AppearancePaneController(current: window.textSize(), apply: window.applyTextSize)
        case .media:
            return MediaPaneController(
                caches: window.mediaCaches(), prompts: window.prompts, host: window.settingsWindow, limit: window.downloadLimit,
                keepLimit: window.keepDownloadLimit)
        case .calls:
            guard let devices = window.callDevices() else {
                return PaneSlotController(text: AppCopy.paneNeedsAccount)
            }
            return CallsPaneController(devices: devices, cameras: window.cameras.cameras(), access: window.captureAccess, systemSettings: window.systemSettings)
        case .storage:
            let model = StorageSettingsModel(access: window.damagedFiles, drafts: window.drafts)
            storageModel = model
            model.load()
            return FormHosting.storage(model)
        case .advanced:
            return FormHosting.logExport(LogExportModel(exporter: window.exporter, time: window.time), chooser: window.chooser)
        }
    }

    /// The sessions pane: the account's sessions at once, shown again with the account-management links once the
    /// homeserver's discovery found an OAuth account (the model, and so the list, is the same).
    private func sessionsSlot(of account: AccountSettings) -> NSViewController {
        let slot = PaneSlotController(text: "")
        let opener = window.openURL
        let show: (PaneSlotController) -> Void = { [weak account] slot in
            guard let account else {
                return
            }
            slot.show(form: FormHosting.sessions(account.sessions, links: account.links, open: { url in opener(url) }))
        }
        account.linksChanged = { [weak slot] in
            guard let slot else {
                return
            }
            show(slot)
        }
        _ = slot.view
        show(slot)
        return slot
    }

    /// The notification pane's slot: a line while the account's facts are read, then the form.
    private func notificationsSlot(of account: AccountSettings) -> NSViewController {
        let slot = PaneSlotController(text: AppCopy.notificationsLoading)
        let actions = window.bannerActions
        let apply: (PaneSlotController, NotificationsPane) -> Void = { slot, state in
            switch state {
            case .notStarted, .loading: slot.show(text: AppCopy.notificationsLoading)
            case .unreadable: slot.show(text: AppCopy.notificationsUnreadable)
            case .ready(let model):
                if slot.form == nil {
                    slot.show(form: FormHosting.notificationSettings(model, actions: actions))
                }
            }
        }
        account.notificationsChanged = { [weak slot, weak account] in
            guard let slot, let account else {
                return
            }
            apply(slot, account.notifications)
        }
        _ = slot.view
        account.startNotifications()
        apply(slot, account.notifications)
        return slot
    }
}

/// What the Settings panes act through: the window's text size, the opened accounts' media caches and call devices, the
/// panels, prompts and System Settings opener, the storage pane's file access and drafts, the log exporter, and the
/// window's clocks its forms time their waits on.
package struct SettingsWindowParts {
    /// The text size now.
    package let textSize: () -> TextSize
    /// Applies a text size to the window.
    package let applyTextSize: (TextSize) -> Void
    /// The media caches of the opened accounts.
    package let mediaCaches: () -> [DiskMediaCache]
    /// The window's automatic download limit.
    package let downloadLimit: AutomaticDownloadLimit
    /// Keeps a chosen automatic download limit in the window's preferences.
    package let keepDownloadLimit: (Int64) -> Void
    /// The shown account's call devices.
    package let callDevices: () -> CallDeviceChoice?
    /// The connected cameras.
    package let cameras: any CameraListing
    /// The capture permissions.
    package let captureAccess: any CaptureAccessProvider
    /// Opens System Settings panes.
    package let systemSettings: any SystemSettingsOpening
    /// Asks the window's questions.
    package let prompts: any WindowPrompting
    /// The Settings window, which the panes' questions are asked on.
    package let settingsWindow: () -> NSWindow?
    /// The open and save panels.
    package let chooser: any FileChoosing
    /// Opens a web page (an account-management link) in the default browser.
    package let openURL: (URL) -> Void
    /// The banners' fixes, which the notification pane's buttons share.
    package let bannerActions: any BannerActions
    /// The damaged `ui.sqlite` files.
    package let damagedFiles: any DamagedUIStateAccess
    /// The draft store salvaged drafts go back into.
    package let drafts: any DraftRestoring
    /// Writes the log file of Export Logs.
    package let exporter: any LogExporting
    /// The role's clocks (`InterfaceParts.time`), which the Advanced pane's export times its wait on.
    package let time: TimeSource
}
