package import AppKit
internal import FabricCallMedia
package import FabricCore
internal import FabricMedia
package import FabricPresentation
package import FabricUI
internal import FabricVoIP

/// The Settings window (DESIGN.md 3.24, ES 1.8.11): Slack's Preferences layout as a macOS Settings window, the system
/// sidebar with the account rows and the eight panes beside an opaque content column, 780 pt wide, its height kept.
///
/// | Row | Content |
/// |---|---|
/// | an account | Account Information, Devices and Server Settings over the account's profile, presence and sessions |
/// | Notifications | `NotificationSettingsModel` of the window's chosen account, once its facts were read |
/// | Appearance, Messages & Media, Calls, Advanced | `SettingsLocalModel` over the window's preferences |
/// | Privacy & Security | `PrivacyPaneModel` of the chosen account with its security models |
/// | Agents | `AgentsPaneModel` over the agent-access preference |
/// | Storage | the accounts' space and `StorageSettingsModel` over the damaged `ui.sqlite` files |
///
/// Each account's models are built once and kept while the window lives, so a pane keeps its state while the person
/// switches rows.
package final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    /// The settings model: the chosen row and whether the window is open.
    package let model: SettingsModel
    /// Builds the panes.
    package let panes: SettingsPanes
    /// The window's split.
    package let split: SettingsSplitController

    /// A Settings window over `model` whose panes come from `panes`.
    package init(model: SettingsModel, panes: SettingsPanes) {
        self.model = model
        self.panes = panes
        split = SettingsSplitController(
            model: model, content: SettingsColumnContent(pane: { [weak panes] pane in panes?.view(for: pane) ?? SettingsPaneViews.line(SettingsCopy.signInFirst) }, help: { anchor in
                NSHelpManager.shared.openHelpAnchor(NSHelpManager.AnchorName(anchor), inBook: nil)
            }),
            addAccount: { [weak panes] in panes?.addAccount() })
        let window = NSWindow(contentViewController: split)
        Self.configure(window)
        super.init(window: window)
        followTitle()
        window.delegate = self
    }

    /// The window became key: the pane list's selection takes `prefsNavSelected`.
    package func windowDidBecomeKey(_ notification: Notification) {
        split.list.keyState = .key
    }

    /// The window resigned key: the selection takes the unemphasised fill.
    package func windowDidResignKey(_ notification: Notification) {
        split.list.keyState = .notKey
    }

    /// The window closed.
    package func windowWillClose(_ notification: Notification) {
        model.close()
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// 3.24's window: titled, closable, resizable in height only, the full-size content under a transparent titlebar,
    /// no toolbar, minimise and zoom disabled, 780 by 640 pt, its frame autosaved.
    static func configure(_ window: NSWindow) {
        window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.toolbar = nil
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenNone)
        let width = SettingsColumnMetrics.windowWidth
        window.contentMinSize = NSSize(width: width, height: SettingsColumnMetrics.minimumHeight)
        window.contentMaxSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        window.setContentSize(NSSize(width: width, height: SettingsColumnMetrics.windowHeight))
        window.setFrameAutosaveName("FabricSettingsWindow")
        window.standardWindowButton(.miniaturizeButton)?.isEnabled = false
        window.standardWindowButton(.zoomButton)?.isEnabled = false
    }

    /// Keeps the window's title the chosen pane's name, which the Window menu, Mission Control and VoiceOver read; the
    /// title is read again once each change of the model has landed.
    private func followTitle() {
        window?.title = withObservationTracking {
            SettingsCopy.title(model.pane)
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.panes.later { self?.followTitle() }
            }
        }
    }

    /// The window's accounts changed (sign-in, sign-out, a guest's upgrade, a new name): the pane list follows.
    package func showAccounts() {
        panes.showAccounts()
    }
}

/// The models of the Settings panes, built on first use and kept while the window lives.
package final class SettingsPanes {
    /// The window parts the panes act through.
    private let window: SettingsWindowParts
    /// The window's navigation.
    private let settings: SettingsModel
    /// The app-wide rows, once built.
    private var builtLocal: SettingsLocalModel?
    /// The agents pane, once built.
    private var builtAgents: AgentsPaneModel?
    /// The storage pane's damaged files, once the pane was built.
    package private(set) var storageModel: StorageSettingsModel?
    /// The log export of Advanced, once built.
    private var logs: LogExportModel?
    /// Each account's models.
    private var accounts: [AccountKey: SettingsAccountModels] = [:]
    /// The background reads.
    private let tasks = ModelTasks()

    /// Panes acting through `window` for `settings`.
    package init(window: SettingsWindowParts, settings: SettingsModel) {
        self.window = window
        self.settings = settings
        showAccounts()
        measure()
    }

    /// The app-wide rows.
    package var local: SettingsLocalModel {
        if let builtLocal {
            return builtLocal
        }
        let actions = SettingsLocalActions(
            write: { [weak self] values in self?.write(values) }, clearMediaCache: { [weak self] in self?.clearMediaCache() },
            openPrivacySettings: { [weak self] pane in self?.openPrivacySettings(pane) })
        let made = SettingsLocalModel(values: window.preferences(), actions: actions)
        builtLocal = made
        return made
    }

    /// The agents pane.
    package var agents: AgentsPaneModel {
        if let builtAgents {
            return builtAgents
        }
        let made = AgentsPaneModel(facts: AgentsFacts(enabled: window.agentAccess(), apps: [], helperPath: window.helperPath)) { [weak self] action in
            self?.perform(action)
        }
        builtAgents = made
        return made
    }

    /// Runs `work` after the current change of the model has landed.
    func later(_ work: @escaping @MainActor () -> Void) {
        tasks.spawn { work() }
    }

    /// The signed-in accounts in the registry's order, as the pane list's rows.
    package func showAccounts() {
        let rows = window.sessions().map { session in
            SettingsAccount(
                key: session.surface.key, userId: session.surface.account.userId, displayName: Self.displayName(of: session).map(UserText.init),
                access: session.surface.account.access)
        }
        settings.showAccounts(rows)
    }

    /// Add Account…: the window's sign-in.
    func addAccount() {
        window.addAccount()
    }

    /// The rows of `pane`, read inside the column's body so the column follows every model it reads.
    package func view(for pane: SettingsPane) -> SettingsPaneBody {
        switch pane {
        case .account(let key, let tab):
            guard let models = models(of: key) else {
                return SettingsPaneViews.line(SettingsCopy.signInFirst)
            }
            switch tab {
            case .accountInformation: return SettingsPaneViews.accountInformation(models.form)
            case .devices: return SettingsPaneViews.devices(models.session.settings.sessions, open: window.openURL)
            case .serverSettings: return SettingsPaneViews.serverSettings(models.form)
            }
        case .notifications:
            guard let models = chosenModels() else {
                return SettingsPaneViews.line(SettingsCopy.signInFirst)
            }
            guard let notifications = models.notifications else {
                return SettingsPaneViews.line(models.notificationsLine)
            }
            return SettingsPaneViews.notifications(notifications, actions: window.bannerActions, settings: settings)
        case .appearance:
            return SettingsPaneViews.appearance(local)
        case .messagesAndMedia:
            return SettingsPaneViews.messagesAndMedia(local, everyAccountIsAGuest: !settings.accounts.isEmpty && settings.accounts.allSatisfy(\.isGuest))
        case .calls:
            return SettingsPaneViews.calls(local)
        case .privacyAndSecurity:
            guard let models = chosenModels() else {
                return SettingsPaneViews.line(SettingsCopy.signInFirst)
            }
            return SettingsPaneViews.privacy(models.privacy, settings: settings, chooser: window.chooser)
        case .agents:
            return SettingsPaneViews.agents(agents)
        case .storage:
            return SettingsPaneViews.storage(storage(), accounts: settings.accounts.map { account in
                StorageAccountFigures(account: account, used: models(of: account.key)?.used)
            })
        case .advanced:
            return SettingsPaneViews.advanced(local, logs: logExport(), chooser: window.chooser)
        }
    }

    /// The models of `key`'s account, once a pane built them.
    package func accountModels(_ key: AccountKey) -> SettingsAccountModels? {
        accounts[key]
    }

    /// The models of the window's chosen account.
    private func chosenModels() -> SettingsAccountModels? {
        settings.chosenAccount.flatMap { models(of: $0.key) }
    }

    /// The models of `key`'s account, built the first time.
    private func models(of key: AccountKey) -> SettingsAccountModels? {
        if let existing = accounts[key] {
            return existing
        }
        guard let session = window.sessions().first(where: { $0.surface.key == key }) else {
            return nil
        }
        let made = SettingsAccountModels(session: session, parts: window)
        accounts[key] = made
        made.start { [weak self] in self?.showAccounts() }
        return made
    }

    /// The storage pane's damaged files' model.
    private func storage() -> StorageSettingsModel {
        if let storageModel {
            return storageModel
        }
        let model = StorageSettingsModel(access: window.damagedFiles, drafts: window.drafts)
        storageModel = model
        model.load()
        return model
    }

    /// The log export of Advanced.
    private func logExport() -> LogExportModel {
        if let logs {
            return logs
        }
        let model = LogExportModel(exporter: window.exporter, time: window.time)
        logs = model
        return model
    }

    /// The app-wide rows changed: each goes to the window at once.
    func write(_ values: SettingsPreferenceValues) {
        window.keepPreferences(values)
        for session in window.sessions() {
            let cameras = window.cameras.cameras()
            if let index = values.camera, cameras.indices.contains(index) {
                session.calls.devices.select(.pinned(uniqueID: cameras[index].uniqueID))
            } else {
                session.calls.devices.select(.systemDefault)
            }
        }
    }

    /// Clear Media Cache…: asks first, then clears every opened account's cache and measures again.
    func clearMediaCache() {
        window.prompts.confirm(AppCopy.clearMediaCacheQuestion, on: window.settingsWindow()) { [weak self] answer in
            guard case .confirmed = answer, let self else {
                return
            }
            let caches = window.mediaCaches()
            tasks.spawn { [weak self] in
                await SettingsMediaCache.clear(caches)
                self?.measure()
            }
        }
    }

    /// Opens a capture permission's pane in System Settings.
    func openPrivacySettings(_ pane: CapturePrivacyPane) {
        window.systemSettings.open(pane == .camera ? .cameraPrivacy : .microphonePrivacy)
    }

    /// The agents pane's rows.
    func perform(_ action: AgentsAction) {
        switch action {
        case .enable(let on):
            window.keepAgentAccess(on)
            agents.show(AgentsFacts(enabled: on, apps: agents.facts.apps, helperPath: window.helperPath))
        case .copySetup(let target):
            window.copySetup(target)
        }
    }

    /// Reads the cameras, the capture permissions and the media cache's use, without asking for any permission.
    private func measure() {
        let cameras = window.cameras.cameras().map(\.name)
        let camera = Self.permission(window.captureAccess.authorization(for: .camera))
        let microphone = Self.permission(window.captureAccess.authorization(for: .microphone))
        local.show(SettingsMachineFacts(cameras: cameras, camera: camera, microphone: microphone, mediaCache: .measuring))
        let caches = window.mediaCaches()
        tasks.spawn { [weak self] in
            var total: Int64 = 0
            var failed = false
            for cache in caches {
                for pool in CachePool.allCases {
                    do {
                        total += try await cache.bytes(in: pool)
                    } catch {
                        failed = true
                    }
                }
            }
            self?.local.show(SettingsMachineFacts(cameras: cameras, camera: camera, microphone: microphone, mediaCache: failed ? .unreadable : .measured(total)))
        }
    }

    /// A capture authorisation in the pane's words.
    private static func permission(_ authorization: CaptureAuthorization) -> CapturePermissionState {
        switch authorization {
        case .authorized: .allowed
        case .denied: .notAllowed
        case .notDetermined: .notAsked
        }
    }

    /// The display name an account's profile holds, once read.
    private static func displayName(of session: AccountSession) -> String? {
        if case .loaded(let profile) = session.settings.profile.profile {
            return profile.displayName
        }
        return nil
    }
}
