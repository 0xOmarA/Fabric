package import AppKit
internal import FabricComponents
internal import FabricAccount
internal import FabricAPI
internal import FabricCallMedia
package import FabricCore
internal import FabricE2EE
internal import FabricRuntime
internal import FabricMedia
internal import FabricStore
internal import FabricSync
internal import FabricWork
internal import os
package import FabricPresentation
package import FabricUI
internal import FabricVoIP

/// The Settings window (DESIGN.md 3.24, ES 1.8.11): Slack's Preferences layout as a macOS Settings window, the pane
/// list with the account rows and the nine panes beside the content column on one opaque surface, 780 pt wide, its
/// height kept.
///
/// | Row | Content |
/// |---|---|
/// | an account | Account Information, Devices and Server Settings over the account's profile, presence and sessions |
/// | Notifications | `NotificationSettingsModel` of the window's chosen account, once its facts were read |
/// | Appearance, Messages & Media, Accessibility, Calls, Advanced | `SettingsLocalModel` over the window's preferences |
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
    /// The window's two columns.
    package let columns: SettingsColumnsController
    /// The accounts whose Sign Out… or Remove Guest Account… question is being prepared, asked or carried out: a second
    /// click meanwhile asks nothing, so one departure never asks twice or runs twice.
    package var departing: Set<AccountKey> = []

    /// A Settings window over `model` whose panes come from `panes`, drawn in `options`' contrast.
    package init(model: SettingsModel, panes: SettingsPanes, options: DisplayOptionsSource? = nil) {
        self.model = model
        self.panes = panes
        columns = SettingsColumnsController(
            model: model, content: SettingsColumnContent(pane: { [weak panes] pane in panes?.content(for: pane) ?? .line(SettingsCopy.signInFirst) }),
            contrast: SettingsContrast(options: options), addAccount: { [weak panes] in panes?.addAccount() })
        let window = SheetWindow(contentRect: SettingsWindowLayout.initialFrame,
            styleMask: [.borderless], backing: .buffered, defer: true)
        window.centeredSize = SettingsWindowLayout.initialFrame.size
        window.centeredInsets = SettingsWindowMetrics.overlayInsets
        window.scrimFade = (0.16, .default)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        let modal = SettingsModalController(columns: columns) { [weak window] in window?.performClose(nil) }
        window.contentViewController = modal
        modal.followSheets(of: window)
        SettingsWindowLayout.hideWindowButtons(of: window)
        window.canClose = { [weak modal] in modal?.sheetIsOver != true }
        super.init(window: window)
        modal.didLayout = { [weak window] in
            if let window {
                SettingsWindowLayout.hideWindowButtons(of: window)
            }
        }
        followPane()
        window.delegate = self
        for (command, kind) in SearchCallFileShortcuts.settingsPanes {
            window.shortcuts.register(command, isEnabled: { true }, perform: { [weak model, weak columns] in
                model?.select(kind.pane)
                columns?.showSelectedPane()
            })
        }
        window.shortcuts.register(SearchCallFileShortcuts.addAccountFromSettings, isEnabled: { true },
                                  perform: { [weak panes] in panes?.addAccount() })
        for (command, tab) in SearchCallFileShortcuts.accountSettingsTabs {
            window.shortcuts.register(command, isInScope: { [weak model] in
                if case .account? = model?.pane { return true }
                return false
            }, isEnabled: { true }, perform: { [weak model] in model?.selectTab(tab) })
        }
        for (command, action) in SearchCallFileShortcuts.sessionSettings {
            window.shortcuts.register(command, isInScope: { [weak model] in
                if case .account(_, .devices)? = model?.pane { return true }
                return false
            }, isEnabled: { [weak panes] in panes?.deviceShortcut(action) != nil }, repetition: .singlePress,
            perform: { [weak panes] in panes?.deviceShortcut(action)?() })
        }
        for (command, action) in SearchCallFileShortcuts.accountSettingsActions {
            window.shortcuts.register(command, isInScope: { [weak model] in
                if case .account(_, .accountInformation)? = model?.pane { return true }
                return false
            }, isEnabled: { [weak panes, weak window] in panes?.accountShortcut(action, on: window) != nil },
            repetition: .singlePress, perform: { [weak panes, weak window] in panes?.accountShortcut(action, on: window)?() })
        }
        for (command, pane, action) in SearchCallFileShortcuts.localSettings {
            window.shortcuts.register(command, isInScope: { [weak model] in model?.pane == pane },
                                      isEnabled: { [weak panes] in panes?.localShortcut(action) != nil },
                                      perform: { [weak panes] in panes?.localShortcut(action)?() })
        }
        for (command, action) in SearchCallFileShortcuts.notificationSettingsActions {
            window.shortcuts.register(command, isInScope: { [weak model] in model?.pane == .notifications },
                                      isEnabled: { [weak panes] in panes?.notificationShortcut(action) != nil },
                                      repetition: .singlePress, perform: { [weak panes] in panes?.notificationShortcut(action)?() })
        }
        for (command, action) in SearchCallFileShortcuts.privacySettingsActions {
            window.shortcuts.register(command, isInScope: { [weak model] in model?.pane == .privacyAndSecurity },
                                      isEnabled: { [weak panes] in panes?.privacyShortcut(action) != nil },
                                      repetition: .singlePress, perform: { [weak panes] in panes?.privacyShortcut(action)?() })
        }
        for (command, pane, action) in SearchCallFileShortcuts.settingsUtilities {
            window.shortcuts.register(command, isInScope: { [weak model] in model?.pane.row == .pane(pane) },
                                      isEnabled: { [weak panes] in panes?.utilityShortcut(action, in: pane) != nil },
                                      repetition: .singlePress, perform: { [weak panes] in panes?.utilityShortcut(action, in: pane)?() })
        }
        let focusedRecorder: () -> ShortcutRecorderButton? = { [weak window] in
            guard let recorder = window?.firstResponder as? ShortcutRecorderButton, !recorder.isHiddenOrHasHiddenAncestor else { return nil }
            return recorder
        }
        window.captureKey = { event in focusedRecorder()?.recordIfActive(event) == true }
        for action in ShortcutEditorRowAction.allCases {
            let control = { focusedRecorder()?.action(for: action) }
            window.shortcuts.register(action.command, isInScope: { focusedRecorder() != nil },
                                      isEnabled: { control() != nil }, repetition: .singlePress, perform: { control()?() })
        }
        // The accounts' photos reach the pane list's account rows as they arrive, and the ones already here at once.
        let list = columns.list
        panes.accountPhotosChanged = { [weak list] photos in list?.showPhotos(photos) }
        list.showPhotos(panes.shownAccountPhotos)
        model.beforeLeaving = { [weak panes] _ in
            // Switching panes removes ephemeral secrets from the window. A recovery key stays sealed on this Mac
            // until the person confirms saving it.
            panes?.dropShownAccountSecrets()
            return false
        }
    }

    /// The window became key: the pane list's selection takes `prefsNavSelected`, and the agent requests are read again,
    /// so a request that arrived (or was decided) while the person was elsewhere is listed and counted.
    package func windowDidBecomeKey(_ notification: Notification) {
        columns.list.keyState = .key
        panes.refreshCaptureFacts()
        panes.readAgents()
    }

    /// The window resigned key: the selection takes the unemphasised fill.
    package func windowDidResignKey(_ notification: Notification) {
        columns.list.keyState = .notKey
    }

    /// The window closed: a recovery key still shown (a quit, an account leaving) is dropped with it, never kept in
    /// memory for a window nobody sees.
    package func windowWillClose(_ notification: Notification) {
        dismissed()
    }

    /// Clears any account secrets and closes the Settings model when the sheet goes away.
    func dismissed() {
        guard model.presence != .closed else { return }
        panes.dropShownAccountSecrets()
        model.close()
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Follows the pane's title and clears the dim on Appearance so theme changes can be previewed.
    private func followPane() {
        let pane = withObservationTracking {
            model.pane
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.panes.later { self?.followPane() }
            }
        }
        window?.title = SettingsCopy.title(pane)
        (window as? SheetWindow)?.dimsWindow = pane != .appearance
    }

    /// The window's accounts changed (sign-in, sign-out, a guest's upgrade, a new name): the pane list follows.
    package func showAccounts() {
        panes.showAccounts()
    }

    /// Settings opened on `pane`: the app-wide rows read the window's values again, each open account's own profile is
    /// read again (what another device changed that no member event carries, `m.tz`, shows), the agent requests are read
    /// again for Agents and its count, and an agent request's notice selects its request.
    package func opened(_ pane: SettingsPane) {
        (window as? SheetWindow)?.dimsWindow = model.pane != .appearance
        panes.preferencesChanged()
        panes.rereadOwnProfiles()
        if case .account(let key, _) = pane {
            panes.accountModels(key)?.reopened()
        }
        if case .agents(let request) = pane {
            panes.selectRequest(request?.text)
        } else {
            panes.readAgents()
        }
    }
}

/// The models of the Settings panes, built on first use and kept while the window lives.
///
/// The pane list's account rows are the registry's signed-in accounts in its order (3.24, `settingsAccountRowsFollowTheRegistry`),
/// read again whenever the window's accounts change; an account whose session is not open yet has its session opened
/// when one of its panes is shown. The badges follow every open full account's security overview and the agent's
/// pending requests.
///
/// An account's models are registered with its UI scope (`AccountUIScope`, `.settingsPanes`) when they are built: when
/// the account leaves, its sheets close, its models, the session opened for its panes and its figures go, and its row
/// leaves the pane list at once (`forget(_:)`), before the registry is read again and whether or not it can be read, so
/// no pane or sheet of it is ever drawn over another account's model.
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
    /// The sessions opened for a pane (`SettingsWindowParts.openSession`), kept so their panes draw from them.
    private var openedForPanes: [AccountKey: AccountSession] = [:]
    /// Each account store's own report (the space it uses, the encrypted share, the retention and the budget), read from
    /// its store when Storage lists it, again whenever Storage is chosen, and shown as the person chose while that is
    /// recorded.
    private var retention: [AccountKey: ObservedValue<StorageFigure>] = [:]
    /// The newest report read started for each account: an older read that ends later never replaces a newer one's
    /// answer (a read started before a repair would otherwise say "couldn't measure" after Try Again measured it).
    private var retentionReads: [AccountKey: Int] = [:]
    /// The agent reads started, so only the newest one's answer is shown.
    private var agentReads = 0
    /// The approval sheets (by `AgentApproval.code`) whose answer is being written: a second answer meanwhile (an
    /// Escape that lands while Allow is written) is ignored, so the first answer is the one written.
    private var answering: Set<String> = []
    /// The activity sheet's reads started, so only the newest one's answer is shown.
    private var activityReads = 0
    /// The current activity page source, supplied by the window.
    package var activityPage: (AgentActivityRequest, [RegisteredAccount]) async -> AgentActivityPage?
    /// Where the Agents pane's changes are written, the window's agent parts (a test writes through its own).
    package var agentChanges: SettingsAgentParts
    /// The most recent request for the device cache’s usage.
    private var mediaReads = ReadOrder()
    /// The Review… reads started, so only the newest one's sheet is shown: the sheet names its program, and a review of
    /// another program started after it is the one the person asked for last.
    private var reviewReads = 0
    /// Runs once a Review… read answered and before its sheet is shown (`review`); nothing in the app. Tests hold an
    /// earlier review's read here, as a busy Mac or a slow store would, and let a later one land first.
    package var reviewRead: @MainActor () async -> Void = {}
    /// The registry's signed-in accounts as last read, in its order; nil until the first read answered.
    private var rows: [RegisteredAccount]?
    /// Whether the registry could be read the last time: while it cannot, the rows last read stay and the pane list says
    /// the list can't be read (3.24).
    package private(set) var accountsReadable = true
    /// The accounts whose sessions are being opened for a pane.
    private var opening: Set<AccountKey> = []
    /// The accounts whose sessions could not be opened.
    private var unopenable: Set<AccountKey> = []
    /// Changes when a session a pane waited for opened or failed to, so the column draws it.
    private let sessionsOpened = ObservedValue(0)
    /// The badges' observation, so only the newest one follows.
    private var badgeGeneration = 0
    /// The account names' observation, so only the newest one follows.
    private var nameGeneration = 0
    /// Each open account's photo subscription: the photo followed, its token, and the session whose avatar source holds it.
    private var photoFollows: [AccountKey: (photo: MxcUri, token: MediaInterestToken, session: AccountSession)] = [:]
    /// Each account's photo, once it arrived.
    private var accountPhotos: [AccountKey: CGImage] = [:]
    /// Hears every change of the accounts' photos: the window gives them to the pane list's account rows (the owner's R6).
    package var accountPhotosChanged: @MainActor ([AccountKey: CGImage]) -> Void = { _ in }
    /// The accounts' photos that arrived so far.
    package var shownAccountPhotos: [AccountKey: CGImage] {
        accountPhotos
    }
    /// The background reads, counted in the window's activity.
    private let tasks: ModelTasks

    /// Panes acting through `window` for `settings`.
    package init(window: SettingsWindowParts, settings: SettingsModel) {
        self.window = window
        self.settings = settings
        activityPage = window.agents.activity
        agentChanges = window.agents
        tasks = ModelTasks(census: ResourceCensus(activity: window.time.activity))
        showAccounts()
        measure()
        readAgents()
        followPane()
    }

    /// The app-wide rows.
    package var local: SettingsLocalModel {
        if let builtLocal {
            return builtLocal
        }
        let actions = SettingsLocalActions(
            write: { [weak self] previous, next in self?.window.keepPreferences(previous, next) }, clearMediaCache: { [weak self] in self?.clearMediaCache() },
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
        let made = AgentsPaneModel(facts: AgentsFacts(access: .reading, apps: .reading, helperPath: window.helperPath)) { [weak self] action in
            self?.perform(action)
        }
        builtAgents = made
        return made
    }

    /// Runs `work` after the current change of the model has landed.
    func later(_ work: @escaping @MainActor () -> Void) {
        tasks.spawn { work() }
    }

    /// The longest Preferences waits to open for the chosen account's first reading of its pane's settings.
    static let firstReadWait = Duration.milliseconds(150)
    /// The open waiting for its pane's first reading, if any; a newer open replaces it.
    private var waitingOpen: (@MainActor () -> Void)?
    /// The number of the latest open, so an earlier open's wait never ends a later one's.
    private var opens = 0

    /// Calls `show` once `pane`'s first reading landed (at most `firstReadWait`), starting the panes' reads for the open accounts.
    package func whenReady(_ pane: SettingsPane, _ show: @escaping @MainActor () -> Void) {
        for session in openSessions() { _ = figure(of: session.surface.key) }
        waitingOpen = nil
        opens += 1
        let number = opens
        let key: AccountKey? = if case .account(let key, _) = pane { key } else { settings.chosenAccount?.key }
        guard let key, openSessions().contains(where: { $0.surface.key == key }),
            case .ready(let models) = paneState(of: key), let reading = firstRead(of: pane, in: models), reading()
        else {
            show()
            return
        }
        waitingOpen = show
        followFirstRead(reading, open: number)
        let clock = OpenedClock.continuous(of: window.time)
        tasks.spawn { [weak self] in
            try? await clock.sleep(for: Self.firstReadWait)
            self?.openWaiting(number)
        }
    }

    /// Whether `pane`'s rows of `models` still wait for their first reading; nil for a pane drawn whole at once.
    private func firstRead(of pane: SettingsPane, in models: SettingsAccountModels) -> (@MainActor () -> Bool)? {
        switch pane {
        case .account(_, .accountInformation):
            { [weak models] in models?.formReading ?? false }
        case .notifications:
            { [weak models] in models.map { Self.isReading($0.notificationState) } ?? false }
        case .messagesAndMedia where window.activityLinesOffered:
            { [weak models] in models?.activityLines.facts == .reading }
        default: nil
        }
    }

    /// Opens the waiting Preferences of open `number` once `reading` says the first reading ended (or could not).
    private func followFirstRead(_ reading: @escaping @MainActor () -> Bool, open number: Int) {
        let pending = withObservationTracking {
            reading()
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.later {
                    guard let self, self.opens == number, self.waitingOpen != nil else { return }
                    self.followFirstRead(reading, open: number)
                }
            }
        }
        if !pending { openWaiting(number) }
    }

    /// Opens the Preferences waiting, once, if it is still open `number`'s.
    private func openWaiting(_ number: Int) {
        guard opens == number else { return }
        let open = waitingOpen
        waitingOpen = nil
        open?()
    }

    /// Whether the notification settings are still being read for the first time.
    private static func isReading(_ state: NotificationsPane) -> Bool {
        switch state {
        case .notStarted, .loading: true
        case .ready, .unreadable: false
        }
    }

    /// The window's values changed elsewhere (View › Bigger, a relaunch's stored values): the app-wide rows show them
    /// without writing.
    package func preferencesChanged() {
        local.show(window.preferences())
    }

    /// A request's notice opened Agents (or the person chose a row of the card): the card selects `code`'s row, read
    /// again.
    package func selectRequest(_ code: String?) {
        showAgents { $0.selectedRequest = code }
        readAgents()
    }

    /// The signed-in accounts as the pane list's rows: at once from what the panes know, then from the registry. A
    /// registry that cannot be read leaves the rows last read (or, before any read, the open sessions) and the pane
    /// list says the list can't be read; it never empties the rows nor moves a chosen account row away.
    package func showAccounts() {
        publishAccounts()
        followLinkPreviewReach()
        let read = window.accounts
        let readNotices = window.signOutNotices
        let act = window.signOutNoticeAction
        settings.signOutNoticePressed = { [weak self] account, kind in
            self?.tasks.spawn { [weak self] in
                await act(account, kind)
                self?.showAccounts()
            }
        }
        tasks.spawn { [weak self] in
            let reading = await read()
            let notices = await readNotices()
            guard let self else {
                return
            }
            self.settings.showSignOutNotices(notices)
            switch reading {
            case .listed(let rows):
                self.rows = rows
                self.accountsReadable = true
            case .unreadable:
                self.accountsReadable = false
            }
            self.publishAccounts()
        }
    }

    /// The pane list's rows: the registry's accounts in its order, each with its open session's display name and access
    /// (which follows a guest's upgrade); before the registry's first answer, the open sessions, which do not yet say
    /// that a kept account row's account signed out. While the registry cannot be read the rows are not the registry's
    /// answer, so they are published as incomplete.
    private func publishAccounts() {
        let opened = openSessions()
        let rows: [SettingsAccount] =
            if let rows = self.rows {
                rows.map { row in
                    let session = opened.first { $0.surface.key == row.key }
                    return SettingsAccount(
                        key: row.key, userId: row.userId, displayName: session.flatMap(Self.displayName),
                        access: session.map(SettingsAccountModels.access) ?? row.access)
                }
            } else {
                opened.map { session in
                    SettingsAccount(
                        key: session.surface.key, userId: session.surface.account.userId, displayName: Self.displayName(of: session),
                        access: SettingsAccountModels.access(of: session))
                }
            }
        settings.showAccounts(rows, complete: self.rows != nil && accountsReadable, readable: accountsReadable)
        followBadges()
        followNames(of: opened)
        followPhotos(of: opened)
    }

    /// Follows the own photo (`AccountSession.ownPhoto`) of every open account through its avatar source, as Account
    /// Information follows it, at the account row's 20 pt (40 pixels): a photo that arrives is handed to the pane list;
    /// one that changed or went releases its subscription, and an account that is no longer open is let go.
    private func followPhotos(of sessions: [AccountSession]) {
        var next: [AccountKey: (photo: MxcUri, token: MediaInterestToken, session: AccountSession)] = [:]
        for session in sessions {
            let key = session.surface.key
            let photo = session.ownPhoto
            if let follow = photoFollows[key], follow.photo == photo, follow.session === session {
                next[key] = follow
                continue
            }
            if let follow = photoFollows[key] {
                follow.session.avatars.release(follow.token)
                accountPhotos[key] = nil
            }
            guard let photo else {
                continue
            }
            let token = session.avatars.subscribe(photo, pixels: Int(SettingsListMetrics.avatarSize * 2)) { [weak self] image in
                guard let self, self.photoFollows[key]?.photo == photo else {
                    return
                }
                self.accountPhotos[key] = image
                self.accountPhotosChanged(self.accountPhotos)
            }
            next[key] = (photo, token, session)
        }
        for (key, follow) in photoFollows where next[key] == nil {
            follow.session.avatars.release(follow.token)
            accountPhotos[key] = nil
        }
        photoFollows = next
        accountPhotosChanged(accountPhotos)
    }

    /// Publishes the rows again when an open session's own name is read or changes (`AccountSession.ownName`, the
    /// account menu's and the rail's name, read once for them and Settings), so the list names an account as soon as its
    /// profile was read, whichever pane is open, and follows a rename made elsewhere.
    private func followNames(of sessions: [AccountSession]) {
        nameGeneration += 1
        let generation = nameGeneration
        for session in sessions {
            session.startFollowingOwnName()
        }
        let names = withObservationTracking {
            sessions.map { ($0.ownName, $0.ownPhoto) }
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.later {
                    guard let self, self.nameGeneration == generation else {
                        return
                    }
                    self.publishAccounts()
                }
            }
        }
        _ = names
    }

    /// Reads every open account's own profile again, as Settings opens.
    package func rereadOwnProfiles() {
        for session in openSessions() {
            session.settings.reread(.settingsOpened)
        }
    }

    /// The open sessions: the window's, and those opened for a pane.
    private func openSessions() -> [AccountSession] {
        let shown = window.sessions()
        return shown + openedForPanes.values.filter { session in !shown.contains { $0.surface.key == session.surface.key } }
    }

    /// Reads agent access and the apps again when the person chooses Agents, so the pane and its count are current, and
    /// reads the accounts' store reports again when the person chooses Storage, so its figures are current.
    private func followPane() {
        let pane = withObservationTracking {
            settings.pane
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.later {
                    guard let self else {
                        return
                    }
                    switch self.settings.pane {
                    case .notifications:
                        if let account = self.settings.chosenAccount, case .ready(let models) = self.paneState(of: account.key) {
                            models.session.settings.retryNotifications()
                        }
                    case .agents: self.readAgents()
                    case .storage:
                        self.rereadStoreReports()
                        // Opening Storage again lists the damaged files again after a failed list (C-272).
                        self.storageModel?.reloadIfListingFailed()
                    default: break
                    }
                    self.followPane()
                }
            }
        }
        _ = pane
    }

    /// Add Account…: the window's sign-in.
    func addAccount() {
        window.addAccount()
    }

    /// The rows of `pane`, read inside the column's body so the column follows every model it reads.
    package func content(for pane: SettingsPane) -> SettingsPaneBody {
        switch pane {
        case .account(let key, let tab):
            guard case .ready(let models) = paneState(of: key) else {
                return .line(waitingLine(for: key))
            }
            switch tab {
            case .accountInformation:
                models.readUpgradeState()
                return .accountInformation(models.form, settings: settings)
            case .devices:
                let parts = window
                let accountSettings = models.session.settings
                let code = SignInCodePresentation(
                    account: models.session.surface.account.userId.rawValue, model: accountSettings.loginTokens,
                    copy: parts.copySecret, announce: { words in
                        guard parts.screenReader.state == .running, let view = parts.settingsWindow()?.contentView else { return }
                        parts.poster.announce(words, priority: .medium, from: view)
                    })
                let ui = models.session.ui
                return .devices(
                    accountSettings.sessions, confirm: { [weak ui] question, answer in
                        guard let ui, ui.isLive else {
                            answer(false)
                            return
                        }
                        ui.confirm(Self.settingsConfirmation(question, shortcuts: .deviceSignOut), on: parts.settingsWindow()) { answer($0 == .confirmed) }
                    }, signInCode: code, open: parts.openURL)
            case .serverSettings: return .serverSettings(models.form)
            }
        case .notifications:
            guard let account = settings.chosenAccount else {
                return .line(SettingsCopy.signInFirst)
            }
            guard case .ready(let models) = paneState(of: account.key) else {
                return .line(waitingLine(for: account.key))
            }
            switch models.notificationState {
            case .notStarted, .loading:
                return .notificationReadState(.loading, settings: settings)
            case .unreadable(let failure):
                let canRetry = failure == .transient || failure == .full
                return .notificationReadState(
                    .unavailable, settings: settings, retry: canRetry ? { [weak models] in models?.session.settings.retryNotifications() } : nil)
            case .ready(let notifications):
                return .notifications(notifications, actions: window.bannerActions, settings: settings)
            }
        case .appearance:
            return .appearance(local, themes: window.themes)
        case .messagesAndMedia:
            return .messagesAndMedia(local, activity: activitySectionChoice(), settings: settings)
        case .shortcuts:
            return .keyboardShortcuts
        case .accessibility:
            return .accessibility(local)
        case .calls:
            return .calls(local)
        case .privacyAndSecurity:
            guard let account = settings.chosenAccount else {
                return .line(SettingsCopy.signInFirst)
            }
            guard case .ready(let models) = paneState(of: account.key) else {
                return .line(waitingLine(for: account.key))
            }
            return .privacy(models.privacy, settings: settings, chooser: window.chooser, avatars: models.session.avatars) {
                [weak session = models.session] dialog, parent, ended in
                session?.ui.attach(dialog, to: parent, as: .form, trackDismissal: true, ended: ended) != nil
            }
        case .agents:
            return .agents(agents)
        case .storage:
            return .storage(
                storage(), accounts: storageFigures(),
                remeasure: { [weak self] key in self?.remeasure(key) },
                warning: window.storageWarning(), bannerActions: window.bannerActions,
                confirm: confirmDamagedStoreRemoval,
                picture: { [weak self] key in
                    guard let session = self?.openSessions().first(where: { $0.surface.key == key }) else {
                        return (nil, nil)
                    }
                    return (session.ownPhoto, session.avatars)
                })
        case .sync:
            guard let account = settings.chosenAccount else {
                return .line(SettingsCopy.signInFirst)
            }
            guard case .ready(let models) = paneState(of: account.key) else {
                return .line(waitingLine(for: account.key))
            }
            return .sync(models.session.syncPage, settings: settings)
        case .softwareUpdates:
            return .softwareUpdates(window.softwareUpdates, open: window.openURL)
        case .advanced:
            return .advanced(local, logs: logExport(), chooser: window.chooser)
        }
    }

    /// Asks before removing an app-wide damaged UI store file from this Mac.
    private func confirmDamagedStoreRemoval(_ question: PromptQuestion, _ answer: @escaping @MainActor (Bool) -> Void) {
        let confirmation = Self.settingsConfirmation(question, shortcuts: .damagedFileRemoval)
        window.prompts.confirm(confirmation, on: window.settingsWindow()) { answer($0 == .confirmed) }
    }

    /// Carries the pane's complete prompt into the window's presenter.
    private static func settingsConfirmation(_ question: PromptQuestion, shortcuts: Confirmation.ShortcutContext? = nil) -> Confirmation {
        Confirmation(
            message: question.title, detail: question.detail, confirmTitle: question.confirm,
            destructive: question.destructive, defaultButton: question.defaultButton, reach: question.reach, shortcuts: shortcuts)
    }

    /// Looks up the displayed Privacy and Security control in its current account.
    func privacyShortcut(_ shortcut: PrivacySettingsShortcut) -> (() -> Void)? {
        guard let key = settings.chosenAccount?.key, let model = accounts[key]?.privacy else { return nil }
        return model.shortcutAction(shortcut)
    }

    /// Looks up the displayed notification option without opening another account.
    func notificationShortcut(_ shortcut: NotificationSettingsShortcut) -> (() -> Void)? {
        guard let key = settings.chosenAccount?.key, let model = accounts[key]?.notifications else { return nil }
        return model.shortcutAction(shortcut, bannerActions: window.bannerActions)
    }

    /// Looks up the button on the account form already being shown.
    func accountShortcut(_ shortcut: AccountSettingsShortcut, on host: NSWindow?) -> (() -> Void)? {
        guard case .account(let key, .accountInformation) = settings.pane, let form = accounts[key]?.form else { return nil }
        return form.shortcutAction(shortcut, on: host)
    }

    /// Looks up the selected control on the open account's Devices tab.
    func deviceShortcut(_ shortcut: SessionSettingsShortcut) -> (() -> Void)? {
        guard case .account(let key, .devices) = settings.pane, let models = accounts[key] else { return nil }
        let ui = models.session.ui
        let host = window.settingsWindow()
        return models.session.settings.sessions.shortcutAction(shortcut, open: window.openURL) { [weak ui, weak host] question, answer in
            guard let ui, ui.isLive else {
                answer(false)
                return
            }
            ui.confirm(Self.settingsConfirmation(question, shortcuts: .deviceSignOut), on: host) { answer($0 == .confirmed) }
        }
    }

    /// The action of the visible local preference control.
    func localShortcut(_ action: LocalSettingsShortcut) -> (() -> Void)? {
        builtLocal?.shortcutAction(action, themes: window.themes)
    }

    /// Resolves the controls on the Settings pane that is already open.
    func utilityShortcut(_ action: SettingsUtilityShortcut, in pane: SettingsPaneKind) -> (() -> Void)? {
        if pane == .agents, let agents = builtAgents, let control = agents.shortcutAction(action) {
            return { agents.perform(control) }
        }
        if pane == .storage {
            return storageShortcut(action)
        }
        return nil
    }

    /// Resolves Storage's actions for the current account and an unambiguous file choice.
    private func storageShortcut(_ action: SettingsUtilityShortcut) -> (() -> Void)? {
        switch action {
        case .remeasureStorage:
            guard let key = settings.chosenAccount?.key, retention[key]?.value.reading == .unmeasured else { return nil }
            return { [weak self] in self?.remeasure(key) }
        case .recoverKeptDrafts, .removeDamagedFile:
            guard let storageModel, storageModel.state.activity == .idle else { return nil }
            let files = storageModel.state.files
            let focus = storageModel.focusedFile.value
            guard let file = files.first(where: { $0.name == focus }) ?? (files.count == 1 ? files.first : nil) else { return nil }
            switch action {
            case .recoverKeptDrafts: return { storageModel.recoverDrafts(from: file) }
            default: return { [weak self] in
                guard let self else { return }
                storageModel.askToRemove(file, confirm: self.confirmDamagedStoreRemoval)
            }
            }
        default:
            return nil
        }
    }

    /// Storage's figures: each listed account with its store's own report (`StorageReport`: the space the store uses and
    /// its encrypted share), once read; an account whose store cannot be opened says so (3.24.11,
    /// `storageFiguresComeFromTheStore`) and one whose report could not be read says so with Try Again.
    package func storageFigures() -> [StorageAccountFigures] {
        settings.accounts.map { account in
            StorageAccountFigures(account: account, store: storeReading(of: account.key))
        }
    }

    /// What Storage shows of `key`'s store: its report once read, measuring until then, unmeasured when the read failed,
    /// unavailable when its session could not be opened.
    private func storeReading(of key: AccountKey) -> StorageStoreReading {
        if let figure = figure(of: key) {
            return figure.reading
        }
        _ = sessionsOpened.value
        return unopenable.contains(key) ? .unavailable : .measuring
    }

    /// Try Again under a report that could not be read: measures `key`'s store again.
    package func remeasure(_ key: AccountKey) {
        guard let figure = retention[key], let session = openSessions().first(where: { $0.surface.key == key }) else {
            return
        }
        figure.value = StorageFigure(reading: .measuring)
        reread(retentionOf: session, into: figure)
    }

    /// `key`'s store's figure as last read: read the first time Storage lists the account, once its session is open (it
    /// is opened for this, as for any of its panes), and drawn again when the facts arrive.
    private func figure(of key: AccountKey) -> StorageFigure? {
        if let figure = retention[key] {
            return figure.value
        }
        _ = sessionsOpened.value
        guard let session = openSessions().first(where: { $0.surface.key == key }) else {
            open(key)
            return nil
        }
        let figure = ObservedValue(StorageFigure(reading: .measuring))
        retention[key] = figure
        reread(retentionOf: session, into: figure)
        return figure.value
    }

    /// Reads `session`'s store's report into `figure`, off the main actor; a report that cannot be read is said, with Try
    /// Again, never left "Measuring…" for good.
    private func reread(retentionOf session: AccountSession, into figure: ObservedValue<StorageFigure>) {
        let readers = session.surface.readers
        let key = session.surface.key
        let mine = (retentionReads[key] ?? 0) + 1
        retentionReads[key] = mine
        tasks.spawn { [weak self] in
            let measured = await StorageFigure.report(readers)
            guard self?.retentionReads[key] == mine else {
                return
            }
            switch measured {
            case .some(let facts): figure.value = StorageFigure(reading: .measured(facts))
            case .none: figure.value = StorageFigure(reading: .unmeasured)
            }
        }
    }

    /// The selected account's activity section, including the opening and unavailable states used in Settings.
    package func activitySectionChoice() -> ActivityLinesSectionChoice {
        guard window.activityLinesOffered else { return .notOffered }
        guard let account = settings.chosenAccount else { return .noAccount }
        return switch paneState(of: account.key) {
        case .opening: .account(.waiting(SettingsCopy.accountLoading))
        case .unavailable: .account(.waiting(SettingsCopy.accountUnavailable))
        case .ready(let models): .account(.ready(models.activityLines))
        }
    }

    /// The models of `key`'s account, once a pane built them.
    package func accountModels(_ key: AccountKey) -> SettingsAccountModels? {
        accounts[key]
    }

    /// The line an account's pane shows until its session opened: loading while it opens, or why it cannot.
    private func waitingLine(for key: AccountKey) -> String {
        unopenable.contains(key) ? SettingsCopy.accountUnavailable : SettingsCopy.accountLoading
    }

    /// Where `key`'s panes stand: its models, built the first time; an account whose session is not open has it opened
    /// (once, however often its panes draw meanwhile) and its panes say so until it is, or say it cannot be.
    package func paneState(of key: AccountKey) -> SettingsAccountPaneState {
        _ = sessionsOpened.value
        if let existing = accounts[key] {
            return .ready(existing)
        }
        guard let session = openSessions().first(where: { $0.surface.key == key }) else {
            if unopenable.contains(key) {
                return .unavailable
            }
            open(key)
            return .opening
        }
        let made = SettingsAccountModels(session: session, parts: window)
        let registered = session.ui.own(.settingsPanes) { [weak self, weak made] in
            made?.closeSheets()
            self?.forget(key)
        }
        guard registered != nil else {
            return .unavailable
        }
        accounts[key] = made
        made.start { [weak self] in self?.publishAccounts() }
        // Devices' list and Messages & media's activity rows start reading now, so each has them when first chosen.
        _ = session.settings.sessions
        if window.activityLinesOffered { _ = made.activityLines }
        return .ready(made)
    }

    /// `key`'s account left (its scope tore down): its models, the session opened for its panes, its figures and its
    /// row go at once, and a chosen row of it gives way to the next account (`SettingsModel.accountLeft(_:)`).
    package func forget(_ key: AccountKey) {
        accounts[key] = nil
        openedForPanes[key] = nil
        retention[key] = nil
        retentionReads[key] = nil
        opening.remove(key)
        unopenable.remove(key)
        rows?.removeAll { $0.key == key }
        settings.accountLeft(key)
        sessionsOpened.value += 1
        publishAccounts()
    }

    /// Opens `key`'s session for its panes, once; the panes draw again when it opened or could not be.
    private func open(_ key: AccountKey) {
        guard !unopenable.contains(key), opening.insert(key).inserted else {
            return
        }
        let openSession = window.openSession
        tasks.spawn { [weak self] in
            let session = await openSession(key)
            guard let self else {
                return
            }
            opening.remove(key)
            if let session, session.ui.isLive {
                openedForPanes[key] = session
            } else if session == nil {
                unopenable.insert(key)
            }
            sessionsOpened.value += 1
            publishAccounts()
        }
    }

    /// Reads every listed account's store report again: when Storage is chosen and after Clear Media Cache (3.24.11), the
    /// last figures showing until the new ones arrive.
    private func rereadStoreReports() {
        let sessions = openSessions()
        for (key, figure) in retention {
            if let session = sessions.first(where: { $0.surface.key == key }) {
                reread(retentionOf: session, into: figure)
            }
        }
    }

    /// The storage pane's damaged files' model.
    private func storage() -> StorageSettingsModel {
        if let storageModel {
            return storageModel
        }
        let model = StorageSettingsModel(access: window.damagedFiles, drafts: window.drafts, time: window.time)
        storageModel = model
        model.load()
        return model
    }

    /// The log export of Advanced.
    private func logExport() -> LogExportModel {
        if let logs {
            return logs
        }
        let model = LogExportModel(exporter: window.exporter, time: window.time, poster: window.poster, screenReader: window.screenReader)
        logs = model
        return model
    }

    /// Clears the shown recovery keys and sign-in codes when the window closes or another pane is chosen.
    package func dropShownAccountSecrets() {
        for models in accounts.values {
            models.session.settings.dropShownRecoveryKey()
            models.session.settings.dismissLoginCode()
        }
    }

    /// Clear Media Cache…: asks first, then clears the cache of every account signed in on this Mac, opened or not, as
    /// the question says "from this Mac", and reads the figures again; a cache that could not be cleared is said under
    /// the row with Try Again (fourth audit S-C7).
    func clearMediaCache() {
        guard local.facts.mediaCache != .clearing else { return }
        window.prompts.confirm(AppCopy.clearMediaCacheQuestion, on: window.settingsWindow()) { [weak self] answer in
            guard case .confirmed = answer, let self, local.facts.mediaCache != .clearing else {
                return
            }
            _ = mediaReads.begin()
            local.showMediaCache(.clearing)
            let caches = window.mediaCaches
            tasks.spawn { [weak self] in
                let cleared = await SettingsMediaCache.clear(await caches())
                self?.measure(notCleared: !cleared)
                self?.rereadStoreReports()
            }
        }
    }

    /// Opens a capture permission's pane in System Settings.
    func openPrivacySettings(_ pane: CapturePrivacyPane) {
        window.systemSettings.open(pane == .camera ? .cameraPrivacy : .microphonePrivacy)
    }

    /// The agents pane's rows: an access change shows at once and goes back to the stored value, saying so, when it
    /// could not be kept.
    func perform(_ action: AgentsAction) {
        switch action {
        case .enable(let on):
            let stored = agents.facts.access
            showAgents {
                $0.access = .known(on)
                $0.accessWriteFailed = false
            }
            let keep = window.agents.keepAccess
            tasks.spawn { [weak self] in
                guard await !keep(on) else {
                    return
                }
                self?.showAgents {
                    $0.access = stored
                    $0.accessWriteFailed = true
                }
            }
        case .reread:
            showAgents { $0.accessWriteFailed = false }
            readAgents()
        case .copySetup(let target):
            window.copyText(AgentsCopy.setup(target: target, helperPath: window.helperPath))
        case .choose(let row):
            showAgents {
                if $0.selectedRequest != row {
                    $0.agentNotStarted = false
                }
            }
            selectRequest(row)
        case .review(let code):
            review(code) { parts, code, listed in await parts.approval(code, listed) }
        case .reviewAbilities(let client):
            review(client) { parts, client, listed in await parts.abilities(client, listed) }
        case .allow(let code, let choice):
            answer(code, choice: choice) { parts, accounts in await parts.allow(code, choice, accounts) }
        case .deny(let code):
            if let shown = agents.facts.approval, shown.code == code, shown.subject == .newAbilities {
                closeReview(code)
            } else {
                answer(code) { parts, accounts in await parts.deny(code, accounts) }
            }
        case .setScope(let client, let scope):
            change { parts, _ in await parts.setScope(client, scope) }
        case .setPushes(let client, let pushes):
            change { parts, _ in await parts.setPushes(client, pushes) }
        case .setAsk(let client, let kind, let on):
            change { parts, _ in await parts.setAsk(client, kind, on) }
        case .answerStep(let step, let account, let allow):
            answerStep(step, account: account, allow: allow)
        case .ask(let confirmation):
            showAgents {
                $0.confirming = confirmation
                $0.changeFailed = false
            }
        case .cancelConfirmation:
            showAgents { $0.confirming = nil }
        case .confirm(let confirmation):
            confirm(confirmation)
        case .showActivity(let filter):
            // Show Activity… is answered before the sheet opens: the sheet's search field becomes the first responder as
            // the sheet's window becomes key, and inside an assistive press that made AppKit answer the client AXError
            // -25205 although the sheet opened (F5). A sheet opened again starts with no search.
            DispatchQueue.main.async { [weak self] in
                self?.openActivity(filter: filter, search: "")
            }
        case .filterActivity(let filter):
            openActivity(filter: filter, search: agents.facts.activity?.search ?? "")
        case .searchActivity(let words):
            showAgents {
                $0.activity?.search = words
                $0.activity?.searchedPages = 0
            }
            searchOlderActivity()
        case .moreActivity:
            if let shown = agents.facts.activity, let cursor = shown.cursorForMore {
                showAgents {
                    $0.activity?.loadingMore = true
                    $0.activity?.failedMore = false
                }
                readActivity(filter: shown.filter, before: cursor)
            }
        case .closeActivity:
            activityReads += 1
            showAgents {
                $0.activity = nil
                if $0.confirming == .clearHistory {
                    $0.confirming = nil
                }
            }
        case .showInConversation(let place):
            // The sheet closes as Done closes it, then the main window opens the account's conversation (C-279).
            perform(.closeActivity)
            window.showConversation(place.account, place.room)
        }
    }

    /// The alert's destructive button: writes `confirmation`'s change only while its alert is the one shown, so a
    /// change is never written without the person's answer (DESIGN.md 3.24.13).
    private func confirm(_ confirmation: AgentsConfirmation) {
        guard agents.facts.confirming == confirmation else {
            return
        }
        showAgents { $0.confirming = nil }
        switch confirmation {
        case .remove(let client, _):
            change { parts, accounts in await parts.remove(client, accounts) } then: { facts in
                if facts.selectedRequest == client {
                    facts.selectedRequest = nil
                }
            }
        case .forgetAll:
            change { parts, accounts in await parts.forgetAll(accounts) } then: { facts in
                facts.selectedRequest = nil
            }
        case .clearHistory:
            change { parts, accounts in await parts.clearActivity(accounts) } then: { [weak self] facts in
                self?.activityReads += 1
                facts.activity?.rows = .listed([], more: false)
                facts.activity?.loadingMore = false
                facts.activity?.failedMore = false
            }
        }
    }

    /// Writes one change of the pane with `write` for the signed-in accounts: kept, `then` edits the facts; not kept, the
    /// pane says so. Either way the apps are read again, so the pane shows what is stored (audit T-28).
    private func change(
        _ write: @escaping (SettingsAgentParts, [AccountKey]) async -> Bool, then edit: @escaping (inout AgentsFacts) -> Void = { _ in }
    ) {
        let parts = agentChanges
        let accounts = window.accounts
        showAgents { $0.changeFailed = false }
        tasks.spawn { [weak self] in
            let listed = await accounts().accounts ?? []
            let kept = await write(parts, listed.map(\.key))
            guard let self else {
                return
            }
            showAgents {
                $0.changeFailed = !kept
                if kept {
                    edit(&$0)
                }
            }
            // The pane then shows what is stored, after a write that failed too, so a box never stays as clicked when
            // the change was not kept (audit T-28).
            readAgents()
        }
    }

    /// Shows the activity sheet on `filter`'s first page, read again, with `search` in its search field.
    private func openActivity(filter: String?, search: String) {
        showAgents {
            var activity = AgentActivityFacts(filter: filter, apps: $0.activity?.apps ?? [], rows: .reading)
            activity.search = search
            $0.activity = activity
            $0.changeFailed = false
        }
        readActivity(filter: filter, before: .max)
    }

    /// Reads the activity page of `filter` older than `before` (the newest page for `Int64.max`); only the newest
    /// read's answer is shown, and a later page is added under the rows shown.
    private func readActivity(filter: String?, before: Int64) {
        activityReads += 1
        let read = activityReads
        let activityPage = activityPage
        let accounts = window.accounts
        tasks.spawn { [weak self] in
            let listed = await accounts().accounts ?? self?.rows ?? []
            let page = await activityPage(AgentActivityRequest(filter: filter, before: before), listed)
            guard let self, activityReads == read else {
                return
            }
            showAgents {
                guard var snapshot = $0.activity, snapshot.filter == filter else { return }
                snapshot.loadingMore = false
                if let page {
                    let previous = before == .max ? [] : snapshot.entries
                    snapshot.apps = page.apps
                    snapshot.rows = .listed(previous + page.entries, more: page.more && !page.entries.isEmpty)
                } else if before == .max {
                    snapshot.rows = .unreadable
                } else {
                    snapshot.failedMore = true
                }
                $0.activity = snapshot
            }
            if page != nil {
                searchOlderActivity()
            }
        }
    }

    /// Reads the next older page for the search while no row read so far holds its words (C-278), counting the page so
    /// a search stops by itself after `AgentActivityFacts.searchPageLimit` pages.
    private func searchOlderActivity() {
        guard let shown = agents.facts.activity, shown.searchReadsOlder, let cursor = shown.cursorForMore else {
            return
        }
        showAgents {
            $0.activity?.loadingMore = true
            $0.activity?.failedMore = false
            $0.activity?.searchedPages += 1
        }
        readActivity(filter: shown.filter, before: cursor)
    }

    /// Don't Allow on a review of new abilities: nothing is written, so the app keeps its grants and the new tools stay
    /// withheld (AA 4.2); the sheet closes unless its Allow is being written.
    private func closeReview(_ code: String) {
        guard !answering.contains(code) else {
            return
        }
        showAgents {
            $0.approval = nil
            $0.approvalFailed = false
            $0.approvalSaving = false
            $0.submittedApproval = nil
        }
    }

    /// Review…: reads the sheet with `code` (a request's, through `parts.approval`, or an app's new abilities', through
    /// `parts.abilities`) as it draws it, for the signed-in accounts, and shows it; a request no longer waiting shows
    /// none and the apps are read again, and one waiting while the agent has published no catalog shows none and says
    /// the agent hasn't started yet (AA 4.3). Only the newest Review…'s read shows its sheet.
    private func review(_ code: String, _ read: @escaping (SettingsAgentParts, String, [RegisteredAccount]) async -> AgentApprovalReading) {
        guard !answering.contains(code) else { return }
        reviewReads += 1
        let number = reviewReads
        let parts = window.agents
        let accounts = window.accounts
        tasks.spawn { [weak self] in
            let listed = await accounts().accounts ?? []
            let reading = await read(parts, code, listed)
            await self?.reviewRead()
            guard let self, self.reviewReads == number else {
                return
            }
            let approval: AgentApproval? =
                switch reading {
                case .sheet(let sheet): sheet
                case .notWaiting, .agentNotStarted: nil
                }
            showAgents {
                $0.approval = approval
                $0.approvalFailed = false
                $0.approvalSaving = false
                $0.submittedApproval = nil
                $0.agentNotStarted = reading == .agentNotStarted
            }
            if reading == .notWaiting {
                readAgents()
            }
        }
    }

    /// Writes the approval sheet's answer for `code` with `write`, one answer per sheet at a time: a second answer while
    /// one is written (Escape during an in-flight Allow) is ignored, so it never overwrites the first. A kept answer, or
    /// one that finds the request already answered, closes the sheet and reads the apps again; one that could not be
    /// kept leaves the sheet open, saying so, and may be given again.
    private func answer(_ code: String, choice: AgentApprovalChoice? = nil, _ write: @escaping (SettingsAgentParts, [AccountKey]) async -> AgentAnswerOutcome) {
        guard agents.facts.approval?.code == code, answering.insert(code).inserted else { return }
        showAgents {
            $0.approvalSaving = true
            $0.approvalFailed = false
            $0.submittedApproval = choice
        }
        let parts = window.agents
        let accounts = window.accounts
        tasks.spawn { [weak self] in
            let listed = await accounts().accounts ?? []
            let outcome = await write(parts, listed.map(\.key))
            guard let self else {
                return
            }
            answering.remove(code)
            showAgents {
                guard $0.approval?.code == code else { return }
                $0.approvalSaving = false
                switch outcome {
                case .kept, .alreadyAnswered:
                    $0.approval = nil
                    $0.approvalFailed = false
                    $0.submittedApproval = nil
                    $0.selectedRequest = nil
                case .failed:
                    $0.approvalFailed = true
                }
            }
            if outcome != .failed {
                readAgents()
            }
        }
    }

    /// Reads agent access and the apps, for the pane and the Agents row's count; only the newest read's answer is shown.
    /// While the registry cannot be read, the apps are read for the accounts read last. Once the agent has published its
    /// catalog, "Fabric's agent hasn't started yet." goes (AA 4.3).
    package func readAgents() {
        agentReads += 1
        let read = agentReads
        let parts = window.agents
        let accounts = window.accounts
        tasks.spawn { [weak self] in
            let access = await parts.access()
            let listed = await accounts().accounts ?? self?.rows ?? []
            let apps = await parts.apps(listed)
            let steps = await parts.steps(listed)
            let started = await parts.agentStarted()
            guard let self, agentReads == read else {
                return
            }
            showAgents {
                $0.access = access
                $0.apps = apps
                $0.steps = steps
                if started {
                    $0.agentNotStarted = false
                }
            }
        }
    }

    /// Allow or Don't Allow on an ask (AA 4.7): the answer is recorded with its MAC while the ask waits; the card then reads
    /// the asks again, so an answered one leaves it, and says so when the answer could not be written, or did nothing
    /// because the app withdrew the ask, it lapsed or it was answered already.
    private func answerStep(_ step: String, account: String, allow: Bool) {
        guard let key = try? AccountKey(account) else {
            return
        }
        let parts = window.agents
        showAgents {
            $0.stepAnswerFailed = false
            $0.stepAnswerEnded = nil
        }
        tasks.spawn { [weak self] in
            let answered = await parts.answerStep(step, key, allow)
            guard let self else {
                return
            }
            showAgents {
                $0.stepAnswerFailed = answered == .failed
                if case .ended(let ended) = answered {
                    $0.stepAnswerEnded = ended
                }
            }
            readAgents()
        }
    }

    /// Changes the agents pane's facts with `edit`; the Agents row's count follows.
    private func showAgents(_ edit: (inout AgentsFacts) -> Void) {
        var facts = agents.facts
        edit(&facts)
        agents.show(facts)
        followBadges()
    }

    /// The pane list's badges: the pending agent requests, and the dot while an open full account's overview reports this
    /// Mac unverified; read again whenever an overview or an account's access changes.
    private func followBadges() {
        badgeGeneration += 1
        let generation = badgeGeneration
        let keys = Set(settings.accounts.map(\.key))
        let sessions = openSessions().filter { keys.contains($0.surface.key) }
        let unverified = withObservationTracking {
            sessions.contains { session in
                session.capabilities.current.tokenAccess == .member && Self.isUnverified(session.settings.security.content)
            }
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.later {
                    guard let self, self.badgeGeneration == generation else {
                        return
                    }
                    self.followBadges()
                }
            }
        }
        settings.showBadges(SettingsBadges(pendingAgentRequests: builtAgents?.facts.pendingRequests ?? 0, macUnverified: unverified))
    }

    /// Whether `content` reports this Mac unverified.
    private static func isUnverified(_ content: SecurityContent) -> Bool {
        switch content {
        case .loaded(let overview), .failedKeeping(let overview, _):
            if case .thisDeviceUnverified = overview.identity {
                return true
            }
            return false
        case .loading, .failed:
            return false
        }
    }

    /// Shows whether the link preview rows have anything to set, as the window now knows the accounts and their servers:
    /// read again each time Settings shows, so a server learnt to offer no previews takes the rows away.
    private func followLinkPreviewReach() {
        var facts = local.facts
        facts.linkPreviews = window.linkPreviewReach()
        local.show(facts)
    }

    /// Refreshes the camera choices and privacy rows when Settings returns from another app.
    package func refreshCaptureFacts() {
        var facts = local.facts
        readCaptureFacts(into: &facts)
        local.show(facts)
    }

    /// Reads the device choices and permissions without requesting access.
    private func readCaptureFacts(into facts: inout SettingsMachineFacts) {
        facts.cameras = window.cameras.cameras()
        facts.camera = Self.permission(window.captureAccess.authorization(for: .camera))
        facts.microphone = Self.permission(window.captureAccess.authorization(for: .microphone))
    }

    /// Reads device facts immediately and then measures only the media cache’s use.
    private func measure(notCleared: Bool? = nil) {
        var measuring = local.facts
        readCaptureFacts(into: &measuring)
        measuring.linkPreviews = window.linkPreviewReach()
        if measuring.mediaCache == .clearing, notCleared == nil {
            local.show(measuring)
            return
        }
        let read = mediaReads.begin()
        measuring.mediaCache = .measuring
        measuring.mediaCacheNotCleared = notCleared ?? false
        local.show(measuring)
        let mediaCaches = window.mediaCaches
        tasks.spawn { [weak self] in
            let caches = await mediaCaches()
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
            guard let self, mediaReads.isLatest(read) else { return }
            local.showMediaCache(failed ? .unreadable : .measured(total))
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

    /// The account's display name: the one Settings' own profile read holds (fresh after a rename made here), else the
    /// session's own name, which the account menu and the rail read once the runtime runs; none while neither was read.
    private static func displayName(of session: AccountSession) -> UserText? {
        if case .loaded(let profile) = session.settings.profile.profile, let name = profile.displayName {
            return UserText(name)
        }
        return session.ownName
    }
}

/// Where an account's Settings panes stand (3.24): its models once its session is open; opening while the session a
/// pane asked for opens; unavailable when it could not be opened.
package enum SettingsAccountPaneState {
    /// The account's models.
    case ready(SettingsAccountModels)
    /// Its session is being opened.
    case opening
    /// Its session could not be opened.
    case unavailable
}
