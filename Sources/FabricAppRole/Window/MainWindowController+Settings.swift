internal import FabricTextLayout
internal import AppKit
internal import FabricCallMedia
package import FabricCore
internal import FabricMedia
package import FabricPresentation
package import FabricRuntime
package import FabricUI
internal import os
package import Foundation

/// The window's Settings window, health banner and authentication sheet (ES 1.8.11): Settings shows the shown account's
/// panes over the process's parts the composition handed over (`WindowProcessParts`), and each account's
/// authentication sheet is the window's form window while an operation waits for the user.
extension MainWindowController {
    /// Opens Settings on `pane`; asked before the process is open (during the launch), it opens as soon as the
    /// composition handed the process's parts over.
    package func openSettings(_ pane: SettingsPane) {
        settingsModel.open(pane)
        guard let process = processParts else {
            settingsPending = true
            return
        }
        let controller = settings ?? SettingsWindowController(model: settingsModel, panes: SettingsPanes(window: settingsParts(process), settings: settingsModel))
        settings = controller
        controller.showAccounts()
        statistics.settingsOpened += 1
        if case .onScreen = parts.presentation {
            controller.showWindow(nil)
        }
    }

    /// What the Settings panes act through.
    private func settingsParts(_ process: WindowProcessParts) -> SettingsWindowParts {
        SettingsWindowParts(
            sessions: { [weak self] in (self?.openedSessions() ?? []).sorted { $0.surface.account.userId.rawValue < $1.surface.account.userId.rawValue } },
            preferences: { [weak self] in self?.settingsValues ?? .standard },
            keepPreferences: { [weak self] values in self?.keepSettingsValues(values) },
            mediaCaches: { [weak self] in self?.openedMediaCaches() ?? [] },
            accountFolder: process.accountFolder,
            cameras: SystemCameras(), captureAccess: SystemCaptureAccess(), systemSettings: parts.systemSettings, prompts: parts.prompts,
            settingsWindow: { [weak self] in self?.settings?.window },
            chooser: parts.chooser,
            openURL: { [weak self] url in self?.openExternal(url) },
            bannerActions: process.bannerActions, damagedFiles: process.damagedFiles, drafts: process.drafts, exporter: parts.exporter,
            time: parts.time,
            agentAccess: { true }, keepAgentAccess: { on in Self.keepAgentAccess(on, process: process) },
            helperPath: Bundle.main.bundlePath + "/Contents/Helpers/FabricAgent",
            copySetup: { _ in },
            addAccount: process.addAccount,
            accountAction: { _, _ in },
            departures: process.departures)
    }

    /// The app-wide rows' values: the window's text size and download limit with the rows kept for this run.
    private var settingsValues: SettingsPreferenceValues {
        var values = settings?.panes.local.values ?? .standard
        let points = textLayout.style.textSize.points
        values.textScale = TranscriptScale.allCases.min { abs($0.bodyPointSize - points) < abs($1.bodyPointSize - points) } ?? .standard
        values.downloadLimit = downloadLimit.bytes
        return values
    }

    /// Applies the app-wide rows' values to the window at once and keeps them.
    private func keepSettingsValues(_ values: SettingsPreferenceValues) {
        if let size = try? TextSize(points: Double(values.textScale.bodyPointSize)), size != textLayout.style.textSize {
            applyTextSize(size)
        }
        if values.downloadLimit != downloadLimit.bytes {
            downloadLimit.bytes = values.downloadLimit
            parts.preferences.automaticDownloadLimit = values.downloadLimit
        }
    }

    /// Keeps the agent-access preference in this Mac's preferences.
    private static func keepAgentAccess(_ on: Bool, process: WindowProcessParts) {
        guard let preferences = process.devicePreferences else {
            return
        }
        process.tasks.spawn {
            do {
                try await preferences.setAgentAccess(on ? .on : .off)
            } catch {
                Log.launch.error("agent access could not be kept: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// The media caches of the accounts the window opened.
    private func openedMediaCaches() -> [DiskMediaCache] {
        openedSessions().map(\.surface.media.cache)
    }

    /// Opens `url` in the default browser while windows are on screen; off screen the recorder notes it.
    private func openExternal(_ url: URL) {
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

    /// Wires `session`'s Settings and health banner to the window: the authentication sheet as the form window, the
    /// banner in the pane's banner area while the session is shown.
    func attach(_ session: AccountSession) {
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
            self.pane.showBanner(session.banner)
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
    /// This Mac's preferences (agent access), when the process opened them.
    package let devicePreferences: DevicePreferences?
    /// Opens the sign-in for another account (Settings' Add Account…).
    package let addAccount: () -> Void
    /// W14.13's departure consent, which Account Information's account-ending buttons open.
    package let departures: AccountDepartureSlot
    /// An account's folder on this Mac, which Storage measures.
    package let accountFolder: (AccountKey) -> URL?
    /// The tasks Settings' writes run in.
    package let tasks = ModelTasks()

    /// Parts of their values.
    package init(
        bannerActions: any BannerActions, damagedFiles: any DamagedUIStateAccess, drafts: any DraftRestoring, reauthentication: ReauthenticationParts,
        devicePreferences: DevicePreferences? = nil, addAccount: @escaping () -> Void = {}, departures: AccountDepartureSlot = AccountDepartureSlot(),
        accountFolder: @escaping (AccountKey) -> URL? = { _ in nil }
    ) {
        self.bannerActions = bannerActions
        self.damagedFiles = damagedFiles
        self.drafts = drafts
        self.reauthentication = reauthentication
        self.devicePreferences = devicePreferences
        self.addAccount = addAccount
        self.departures = departures
        self.accountFolder = accountFolder
    }
}
