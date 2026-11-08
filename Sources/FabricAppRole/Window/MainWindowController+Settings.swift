internal import FabricTextLayout
internal import AppKit
internal import FabricCallMedia
internal import FabricCore
internal import FabricMedia
package import FabricPresentation
internal import FabricRuntime
package import FabricUI
internal import os

/// The window's Settings window, health banner and authentication sheet (ES 1.8.11): Settings shows the shown account's
/// panes over the process's parts the composition handed over (`WindowProcessParts`), and each account's
/// authentication sheet is the window's form window while an operation waits for the user.
extension MainWindowController {
    /// Opens Settings on `pane`, showing the shown account's panes; asked before the process is open (during the launch),
    /// it opens as soon as the composition handed the process's parts over.
    package func openSettings(_ pane: SettingsPane) {
        settingsModel.open(pane)
        guard let process = processParts else {
            settingsPending = true
            return
        }
        let controller = settings ?? SettingsWindowController(model: settingsModel, panes: SettingsPanes(window: settingsParts(process)))
        settings = controller
        controller.show(account: session?.settings)
        statistics.settingsOpened += 1
        if case .onScreen = parts.presentation {
            controller.showWindow(nil)
        }
    }

    /// What the Settings panes act through.
    private func settingsParts(_ process: WindowProcessParts) -> SettingsWindowParts {
        SettingsWindowParts(
            textSize: { [weak self] in self?.textLayout.style.textSize ?? .standard },
            applyTextSize: { [weak self] size in self?.applyTextSize(size) },
            mediaCaches: { [weak self] in self?.openedMediaCaches() ?? [] }, downloadLimit: downloadLimit,
            keepDownloadLimit: { [weak self] bytes in self?.parts.preferences.automaticDownloadLimit = bytes },
            callDevices: { [weak self] in self?.session?.calls.devices },
            cameras: SystemCameras(), captureAccess: SystemCaptureAccess(), systemSettings: parts.systemSettings, prompts: parts.prompts,
            settingsWindow: { [weak self] in self?.settings?.window },
            chooser: parts.chooser,
            openURL: { [weak self] url in self?.openExternal(url) },
            bannerActions: process.bannerActions, damagedFiles: process.damagedFiles, drafts: process.drafts, exporter: parts.exporter,
            time: parts.time)
    }

    /// The media caches of the accounts the window opened.
    private func openedMediaCaches() -> [DiskMediaCache] {
        openedSessions().map(\.surface.media.cache)
    }

    /// Opens `url` in the default browser while windows are on screen; off screen the recorder notes it.
    func openExternal(_ url: URL) {
        guard case .onScreen = parts.presentation else {
            if case .offscreen(let recorder) = parts.presentation {
                recorder.recordOpenedInBrowser(url)
            }
            statistics.externalLinksOpened += 1
            return
        }
        NSWorkspace.shared.open(url)
        statistics.externalLinksOpened += 1
    }

    /// Wires `session`'s Settings and health to the window: the authentication sheet as the form window, the card and the
    /// footer lines while the session is shown.
    func attach(_ session: AccountSession) {
        let account = session.surface.key
        session.calls.coordinator.showConversation = { [weak self] room in
            self?.showCallConversation(room, of: account)
        }
        session.calls.coordinator.screen = { [weak self] in
            self?.window?.screen?.visibleFrame
        }
        session.calls.coordinator.ringAnchor = { [weak self] in
            self?.ringAnchor() ?? .screen
        }
        session.settings.openPage = { [weak self] url in
            self?.openExternal(url)
        }
        session.settings.presentStage = { [weak self] stages in
            self?.statistics.authenticationSheets += 1
            self?.present(.authentication(stages), controller: FormHosting.authenticationStage(stages))
        }
        session.settings.dismissStage = { [weak self] stages in
            guard let self, case .authentication(let shown) = self.form?.kind, shown === stages else {
                return
            }
            self.closeForm()
        }
        session.health.changed = { [weak self, weak session] in
            guard let self, let session, self.session === session else {
                return
            }
            self.windowHealth.show(session)
        }
        session.health.connectivityChanged = { [weak self, weak session] in
            guard let self, let session, self.session === session else {
                return
            }
            self.refreshShell()
        }
    }
}

/// The process's parts the window's Settings and banners act through, handed over by the composition once the process
/// is open.
package struct WindowProcessParts {
    /// The banners' fixes.
    package let bannerActions: any BannerActions
    /// The damaged `ui.sqlite` files.
    package let damagedFiles: any DamagedUIStateAccess
    /// The draft store salvaged drafts go back into.
    package let drafts: any DraftRestoring
    /// What re-authentication runs through.
    package let reauthentication: ReauthenticationParts

    /// Parts of their values.
    package init(
        bannerActions: any BannerActions, damagedFiles: any DamagedUIStateAccess, drafts: any DraftRestoring, reauthentication: ReauthenticationParts
    ) {
        self.bannerActions = bannerActions
        self.damagedFiles = damagedFiles
        self.drafts = drafts
        self.reauthentication = reauthentication
    }
}
