internal import FabricAPI
internal import FabricTextLayout
internal import AppKit
internal import FabricCallMedia
package import FabricAccount
package import FabricCore
internal import FabricMedia
internal import FabricVoIP
internal import FabricSync
package import FabricPresentation
package import FabricRuntime
package import FabricStore
package import FabricUI
internal import os
internal import Foundation

/// The window's Settings window, health banner and authentication sheet (ES 1.8.11): Settings shows the shown account's
/// panes over the process's parts the composition handed over (`WindowProcessParts`), and each account's
/// authentication sheet is the window's form, a sign-in page in a sheet on the window that asked, while an operation
/// waits for the user.
extension MainWindowController {
    /// Opens Settings on `pane`, for `account` when the opener names one and else for the account this window shows, so
    /// Notifications and Privacy & Security show that account (3.24); asked before the process is open (during the
    /// launch), it opens as soon as the composition handed the process's parts over.
    package func openSettings(_ pane: SettingsPane, account: AccountKey? = nil, focus: SettingsFocus? = nil) {
        settingsModel.open(pane, focus: focus, account: account ?? session?.surface.key)
        showSettingsWindow(on: pane)
    }

    /// Opens Settings on the row of the account this window shows, on the tab it showed last (the account menu's and the
    /// profile menu's Settings…); Notifications while the window shows no account.
    func openShownAccountSettings() {
        settingsModel.openAccounts(preferring: session?.surface.key)
        showSettingsWindow(on: settingsModel.pane)
    }

    /// Builds Preferences once and opens the attached dialog at `pane`, or waits for the process's parts.
    func showSettingsWindow(on pane: SettingsPane) {
        guard let process = processParts else {
            settingsPending = true
            return
        }
        let controller = settings ?? SettingsWindowController(
            model: settingsModel, panes: SettingsPanes(window: settingsParts(process), settings: settingsModel), options: parts.displayOptions)
        settings = controller
        // Edit › Spelling and Grammar changes the same choice as Messages & Media › Typing: the row follows it.
        parts.formatting.spelling.observe(controller) { [weak self] in self?.settingsValuesChanged() }
        controller.showAccounts()
        controller.opened(pane)
        controller.columns.showSelectedPane()
        // The first open waits, briefly, for its pane's first reading, so it never opens on a loading line about to go.
        controller.panes.whenReady(pane) { [weak self, weak controller] in
            guard let self, let controller, self.settings === controller else { return }
            controller.columns.showSelectedPane()
            self.presentSettings(controller)
        }
    }

    /// Shows the built Preferences dialog.
    private func presentSettings(_ controller: SettingsWindowController) {
        guard let dialog = controller.window as? SheetWindow,
              showUtility(dialog, as: .settings, onEnd: { [weak controller] in controller?.dismissed() }) else {
            controller.dismissed()
            return
        }
    }

    /// Releases the main window for sign-in or setup after an account change.
    func dismissPreferences() {
        (settings?.window as? SheetWindow)?.dismissPresented(.cancel)
    }

    /// Account Information's Sign Out… (Remove Guest Account… for a guest): asks on the Settings window first, then
    /// signs the account out of this Mac (or removes the guest) through the process; a departure that could not start
    /// says so on the Settings window (3.24.2, 3.22.11). Sign Out… first reads from the account's store the message keys
    /// the sign-out loses, which the question names (EI 1.11): the wipe deletes every key this Mac holds.
    ///
    /// An account the window does not list as signed in (Settings listed it from a newer read of the registry, or it
    /// left) has no live scope to ask through: the window reads the registry first, then asks for an account it lists,
    /// and otherwise says on the Settings window that the account is not signed in or that the accounts cannot be read.
    package func askToLeave(_ account: AccountKey, guest: Bool) {
        guard let process = processParts else {
            return
        }
        let ui = accountScope(of: account)
        guard ui.isLive else {
            askToLeaveAfterReading(account, guest: guest, process: process)
            return
        }
        if let settings {
            guard settings.departing.insert(account).inserted else {
                return
            }
        }
        let user = (signedInAccounts.first { $0.key == account }?.userId ?? settings?.model.accounts.first { $0.key == account }?.userId)?.rawValue ?? account.rawValue
        guard !guest else {
            let removal = process.guestRemoval
            ui.spawn { [weak self] ui in
                let confirmation = await removal(account)
                self?.askToRemoveGuest(account, confirmation: confirmation, user: user, process: process, in: ui)
            }
            return
        }
        let surface = openedSessions().first { $0.surface.key == account }?.surface
        let readers = surface?.readers
        let outgoing = surface?.outgoing
        ui.spawn { [weak self] ui in
            var risk: SignOutRisk?
            if let readers {
                risk = await SignOutRisk.read(from: readers)
            }
            let unsent = await Self.unsent(of: outgoing)
            self?.askToSignOut(account, user: user, risk: risk, unsent: unsent, outgoing: outgoing, process: process, in: ui)
        }
    }

    /// Asks the sign-out question with `unsent`, the send queue's count read as the question is shown, and reads the count
    /// again at the press: when more would be discarded than the question said, it is asked again with the new count;
    /// otherwise the sign-out goes ahead, and what it discards is the count read at the press, so a send that completed
    /// while the question was open is not among them (H-2).
    private func askToSignOut(
        _ account: AccountKey, user: String, risk: SignOutRisk?, unsent: UnsentSends, outgoing: OutgoingRepository?,
        process: WindowProcessParts, in ui: AccountUIScope
    ) {
        let shown = settings
        ui.confirm(AppCopy.signOutQuestion(user, risk: risk, unsent: unsent), on: shown?.window) { [weak self, weak ui] answer in
            guard let self, let ui, case .confirmed = answer else {
                shown?.departing.remove(account)
                return
            }
            ui.spawn { [weak self] ui in
                let atPress = await Self.unsent(of: outgoing)
                guard let self else {
                    return
                }
                guard !atPress.exceeds(unsent) else {
                    Log.ui.notice("more sends wait than the sign-out question said; it is asked again")
                    askToSignOut(account, user: user, risk: risk, unsent: atPress, outgoing: outgoing, process: process, in: ui)
                    return
                }
                if case .counted(let count) = atPress, count > 0 {
                    Log.ui.notice("the sign-out discards \(count, privacy: .public) unsent sends")
                }
                answered(.confirmed, toLeave: account, as: .signOut, user: user, process: process, shown: shown, in: ui)
            }
        }
    }

    /// The send queue's count of what has not reached the server (`OutgoingRepository.unsentCount`), or `unreadable`
    /// without an open session or when the store cannot be read.
    private static func unsent(of outgoing: OutgoingRepository?) async -> UnsentSends {
        guard let outgoing else {
            return .unreadable
        }
        do {
            return .counted(try await outgoing.unsentCount())
        } catch {
            Log.ui.error("the unsent sends could not be counted for the sign-out question: \(cases: error)")
            return .unreadable
        }
    }

    /// Sign Out… of `account`, which the window does not list as signed in: the registry is read into the window, then
    /// the account is asked about once it is listed, and otherwise the Settings window says why nothing is asked.
    private func askToLeaveAfterReading(_ account: AccountKey, guest: Bool, process: WindowProcessParts) {
        statistics.departureListingReads += 1
        let refresh = process.refreshAccounts
        tasks.spawn { [weak self] in
            let read = await refresh()
            guard let self else {
                return
            }
            guard self.accountScope(of: account).isLive else {
                self.refuseLeaving(read == .unreadable ? AppCopy.accountsUnreadable : AppCopy.accountNotSignedIn)
                return
            }
            self.askToLeave(account, guest: guest)
        }
    }

    /// Says on the Settings window why Sign Out… asks nothing: the account is not signed in on this Mac, or the list of
    /// accounts cannot be read; it names no account.
    private func refuseLeaving(_ reason: String) {
        Log.ui.notice("Sign Out… asked nothing: the account is not listed as signed in")
        parts.prompts.inform(reason, on: settings?.window)
    }

    /// Asks before removing the guest `account` as where it stands calls for (ES 1.4.7): a signed-in guest with the
    /// "Leave conversations" checkbox, on by default; a guest whose upgrade is unresolved with the sentence that says how
    /// to sign in to an account that may already exist, and no checkbox; nothing while its upgrade is still running
    /// (Remove Guest Account… is disabled then).
    private func askToRemoveGuest(
        _ account: AccountKey, confirmation: GuestRemovalConfirmation, user: String, process: WindowProcessParts, in ui: AccountUIScope
    ) {
        let server = user.firstIndex(of: ":").map { String(user[user.index(after: $0)...]) } ?? user
        switch confirmation {
        case .unavailable:
            settings?.departing.remove(account)
        case .guest:
            let shown = settings
            ui.confirm(AppCopy.removeGuestQuestion, option: AppCopy.leaveConversationsOption, on: shown?.window) { [weak self, weak ui] answer, leave in
                guard let self, let ui else {
                    shown?.departing.remove(account)
                    return
                }
                answered(answer, toLeave: account, as: .removeGuest(leaveConversations: leave), user: user, process: process, shown: shown, in: ui)
            }
        case .interruptedUpgrade:
            ask(
                AppCopy.removeInterruptedGuestQuestion(user: user, server: server), toLeave: account, as: .removeGuest(leaveConversations: false),
                user: user, process: process, in: ui)
        case .oldSession, .endedGuest, .notAGuest:
            ask(AppCopy.removeGuestQuestion, toLeave: account, as: .removeGuest(leaveConversations: false), user: user, process: process, in: ui)
        }
    }

    /// Asks `question` on the Settings window for the account of `ui` and, once confirmed, has the process take `account`
    /// off this Mac as `departure` says; the account can be asked about again once the question is cancelled or the
    /// departure has run, and the question goes if the account leaves another way first.
    private func ask(
        _ question: Confirmation, toLeave account: AccountKey, as departure: LeaveKind, user: String, process: WindowProcessParts,
        in ui: AccountUIScope
    ) {
        let shown = settings
        ui.confirm(question, on: shown?.window) { [weak self, weak ui] answer in
            guard let self, let ui else {
                shown?.departing.remove(account)
                return
            }
            answered(answer, toLeave: account, as: departure, user: user, process: process, shown: shown, in: ui)
        }
    }

    /// The person answered the departure question of `account`: once confirmed, the process takes it off this Mac, and a
    /// departure that could not start is said for the account of `ui`.
    private func answered(
        _ answer: PromptAnswer, toLeave account: AccountKey, as departure: LeaveKind, user: String, process: WindowProcessParts,
        shown: SettingsWindowController?, in ui: AccountUIScope
    ) {
        guard case .confirmed = answer else {
            shown?.departing.remove(account)
            return
        }
        statistics.departuresConfirmed += 1
        let leave = process.leaveAccount
        tasks.spawn { [weak self, weak ui] in
            let left = await leave(account, departure)
            shown?.departing.remove(account)
            guard !left else {
                return
            }
            let failed = if case .removeGuest = departure { AppCopy.removeGuestFailed } else { AppCopy.signOutFailed(user) }
            ui?.inform(failed, on: self?.settings?.window)
        }
    }

    /// The window's text size, download limit or camera changed outside Settings: its app-wide rows follow.
    func settingsValuesChanged() {
        settings?.panes.preferencesChanged()
    }

    /// What the Settings panes act through.
    private func settingsParts(_ process: WindowProcessParts) -> SettingsWindowParts {
        var made = SettingsWindowParts(
            sessions: { [weak self] in self?.openedSessions() ?? [] },
            accounts: process.accounts,
            signOutNotices: process.signOutNotices,
            signOutNoticeAction: process.signOutNoticeAction,
            signOutRisk: process.signOutRisk,
            openSession: process.openSession,
            linkPreviewReach: { [weak self] in self?.linkPreviewReach ?? .offered },
            preferences: { [weak self] in self?.settingsValues ?? .standard },
            themes: themes.model,
            keepPreferences: { [weak self] previous, next in self?.keepSettingsValues(from: previous, to: next) },
            mediaCaches: { [weak self] in await self?.signedInMediaCaches() ?? [] },
            cameras: parts.capture.cameras, captureAccess: parts.capture.access, systemSettings: parts.systemSettings, prompts: parts.prompts,
            settingsWindow: { [weak self] in self?.settings?.window },
            chooser: parts.chooser,
            openURL: { [weak self] url in self?.openExternal(url) },
            bannerActions: process.bannerActions, damagedFiles: process.damagedFiles, drafts: process.drafts, exporter: parts.exporter,
            time: parts.time, poster: parts.poster, screenReader: parts.screenReader,
            agents: SettingsAgentParts.over(process.devicePreferences, apps: process.agentApps, approvals: process.agentApprovals, activity: process.agentActivity),
            helperPath: parts.agentHelperPath,
            copyText: { [weak self] text in
                guard let pasteboard = self?.pane.pasteboard else {
                    return
                }
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
            },
            copySecret: { [weak self] secret in self?.copySecret(secret) },
            addAccount: process.addAccountFromSettings,
            leaveAccount: { [weak self] account, guest in self?.askToLeave(account, guest: guest) },
            departures: process.departures, guestUpgrades: process.guestUpgrades, upgradeGuest: process.upgradeGuest, guestRemoval: process.guestRemoval)
        made.softwareUpdates = softwareUpdates
        made.activityLinesOffered = parts.activityLinesOffered
        made.showConversation = { [weak self] account, room in
            let destination = Destination.room(account, .room(room), via: [])
            self?.navigate(to: destination)
            self?.bringForward(toShow: destination)
        }
        made.storageWarning = { [weak self] in self?.windowHealth.storageWarning }
        return made
    }

    /// Whether Settings offers the link preview rows: for the accounts the window opened, with their token access and
    /// what their servers showed of previews.
    private var linkPreviewReach: LinkPreviewReach {
        let accounts = openedSessions().map { session in
            (account: session.surface.key, access: session.capabilities.current.tokenAccess)
        }
        return LinkPreviewReach.of(accounts, support: linkPreviewSource.support)
    }

    /// The app-wide rows' values, including the step nearest the window's text size.
    private var settingsValues: SettingsPreferenceValues {
        let points = textLayout.style.textSize.points
        let scale = TranscriptScale.allCases.min { abs($0.bodyPointSize - points) < abs($1.bodyPointSize - points) } ?? .standard
        return SettingsPreferenceValues(
            textScale: scale, downloadLimit: downloadLimit.bytes, camera: parts.preferences.pinnedCamera, linkPreviews: linkPreviewSettings.settings,
            correctsSpelling: parts.formatting.spelling.choices.correctsAutomatically, animatedImagePreference: parts.preferences.animatedImagePreference,
            appearance: parts.preferences.appearance, showsOneClickReactions: parts.preferences.showsOneClickReactions,
            showsMessageReceipts: parts.preferences.showsMessageReceipts, quickReactions: parts.preferences.quickReactions)
    }

    /// Keeps changes to the app-wide rows. Writing only changed
    /// rows keeps the text size set by View › Bigger when someone changes another setting.
    private func keepSettingsValues(from previous: SettingsPreferenceValues, to next: SettingsPreferenceValues) {
        if previous.appearance != next.appearance {
            parts.preferences.appearance = next.appearance
            parts.applyAppearance(next.appearance)
        }
        if previous.textScale != next.textScale, let size = try? TextSize(points: Double(next.textScale.bodyPointSize)) {
            applyTextSize(size)
        }
        if previous.downloadLimit != next.downloadLimit {
            downloadLimit.bytes = next.downloadLimit
            parts.preferences.automaticDownloadLimit = next.downloadLimit
        }
        if previous.linkPreviews != next.linkPreviews {
            linkPreviewSettings.settings = next.linkPreviews
            parts.preferences.linkPreviewSettings = next.linkPreviews
            timeline.linkPreviewSettingsChanged()
            threadCard.timeline.linkPreviewSettingsChanged()
        }
        if previous.correctsSpelling != next.correctsSpelling {
            // Every box follows the one choice at once, and the choice keeps itself (`InterfaceParts.formatting`).
            parts.formatting.spelling.choices.correctsAutomatically = next.correctsSpelling
        }
        if previous.showsOneClickReactions != next.showsOneClickReactions {
            parts.preferences.showsOneClickReactions = next.showsOneClickReactions
            recentReactions.oneClick = next.showsOneClickReactions
        }
        if previous.quickReactions != next.quickReactions {
            parts.preferences.quickReactions = next.quickReactions
            recentReactions.quick = next.quickReactions
        }
        if previous.showsMessageReceipts != next.showsMessageReceipts {
            parts.preferences.showsMessageReceipts = next.showsMessageReceipts
            timeline.showsMessageReceipts = next.showsMessageReceipts
            threadCard.timeline.showsMessageReceipts = next.showsMessageReceipts
            threadsTab?.showsMessageReceipts = next.showsMessageReceipts
            threadsPage?.threads.showsMessageReceipts = next.showsMessageReceipts
        }
        if previous.animatedImagePreference != next.animatedImagePreference {
            parts.preferences.animatedImagePreference = next.animatedImagePreference
            parts.displayOptions.animatedImagePreference = next.animatedImagePreference
        }
        if previous.camera != next.camera {
            selectCallCamera(Self.cameraChoice(next.camera))
        }
    }

    /// Keeps the next-call camera in the shared app preference, whether it came from Settings or a call.
    func selectCallCamera(_ choice: CameraChoice) {
        parts.preferences.pinnedCamera = switch choice {
        case .systemDefault: nil
        case .pinned(let id): id
        }
        for session in openedSessions() {
            session.calls.devices.select(choice)
        }
        settingsValuesChanged()
    }

    /// The camera choice of a pinned camera's `uniqueID`.
    static func cameraChoice(_ pinned: String?) -> CameraChoice {
        pinned.map { .pinned(uniqueID: $0) } ?? .systemDefault
    }

    /// The media caches of every account signed in on this Mac: the opened accounts' own, and one over the folder of each
    /// account no window opened yet (`unopenedMediaCaches`).
    private func signedInMediaCaches() async -> [DiskMediaCache] {
        let opened = openedSessions().map(\.surface.media.cache)
        return opened + (await unopenedMediaCaches())
    }

    /// Opens `url` through the parts' link opener (the default browser, a test copy's recorder) while windows are on
    /// screen; off screen the recorder notes it.
    func openExternal(_ url: URL) {
        guard case .onScreen = parts.presentation else {
            if case .offscreen(let recorder) = parts.presentation {
                recorder.recordOpenedInBrowser(url)
            }
            statistics.externalLinksOpened += 1
            return
        }
        parts.links.open(url)
        statistics.externalLinksOpened += 1
    }

    /// Shows `stages`' sheet on the window that asked (DESIGN.md 3.22.10): Settings while it is open.
    private func presentStage(_ stages: UIAStageModel, of session: AccountSession) {
        statistics.authenticationSheets += 1
        let server = session.surface.account.userId.server.rawValue
        let controller = FormHosting.authenticationStage(stages, server: server, options: parts.displayOptions)
        present(.authentication(stages), in: session.ui, controller: controller, on: operationWindow)
    }

    /// Shows the password sheet that waited for the form just closed, while its account is still here and the stage
    /// still asks.
    func presentHeldStage() {
        guard form == nil, let held = heldStage else {
            return
        }
        dropHeldStage()
        guard let session = held.session, session.ui.isLive, held.stages.state != .idle else {
            return
        }
        presentStage(held.stages, of: session)
    }

    /// Forgets the waiting password sheet, and Settings stops saying it waits.
    private func dropHeldStage() {
        heldStage = nil
        settingsModel.setAuthenticationWaitsForForm(false)
    }

    /// The window an account operation asked from: the Settings window while it is open (every operation that waits for
    /// the person's authentication starts in one of its panes), else this window.
    var operationWindow: NSWindow? {
        if let settings, case .open = settings.model.presence, let settingsWindow = settings.window {
            return settingsWindow
        }
        return window
    }

    /// Wires `session`'s Settings and health to the window: the authentication sheet as the form, a sheet on the window
    /// that asked (`operationWindow`) headed by the account's server, the card and the footer lines while the session is shown.
    func attach(_ session: AccountSession) {
        let account = session.surface.key
        readKnownPeople(of: session)
        presentAskedVerifications(of: session)
        session.calls.coordinator.showConversation = { [weak self] room in
            self?.showCallConversation(room, of: account)
        }
        session.calls.coordinator.openCameraPrivacy = { [weak self] in
            self?.parts.systemSettings.open(.cameraPrivacy)
        }
        session.calls.coordinator.verifyPeer = { [weak self, weak session] user, name, room in
            guard let self, let session, session.ui.isLive else { return }
            showCallConversation(room, of: account)
            verify(user, name: name, in: session)
        }
        session.calls.coordinator.screen = { [weak self] in
            self?.window?.screen?.visibleFrame
        }
        session.calls.coordinator.ringAnchor = { [weak self] in
            self?.ringAnchor() ?? .screen
        }
        session.calls.coordinator.placeRingsInScene = { [weak self] in
            guard let self else { return false }
            self.placeRingMirrors()
            return true
        }
        session.settings.openPage = { [weak self] url in
            self?.openExternal(url)
        }
        session.settings.presentStage = { [weak self, weak session] stages in
            guard let self, let session, session.ui.isLive else {
                return
            }
            // A form holding what the person typed (New Room, Invite People, Report) is never closed under them by
            // another sheet (the fourth audit's S-B1): the stage waits, Settings says so with Show Main Window, and the
            // stage shows once the form closed.
            if self.form?.kind.holdsTypedText == true {
                self.heldStage = HeldStage(stages: stages, session: session)
                self.statistics.stagesHeldForForms += 1
                self.settingsModel.setAuthenticationWaitsForForm(true)
                return
            }
            self.presentStage(stages, of: session)
        }
        session.settings.dismissStage = { [weak self] stages in
            guard let self else {
                return
            }
            if self.heldStage?.stages === stages {
                self.dropHeldStage()
            }
            guard case .authentication(let shown) = self.form?.kind, shown === stages else {
                return
            }
            self.closeForm()
        }
        session.health.changed = { [weak self, weak session] in
            guard let self, let session else { return }
            self.lockDetachedActivity(for: session)
            if self.session === session { self.windowHealth.show(session) }
        }
        session.health.connectivityChanged = { [weak self, weak session] in
            guard let self, let session, self.session === session else {
                return
            }
            self.refreshShell()
            self.refreshAdministrationReachability(for: session)
            // The footer leaves the list's offline to the network path's own line while the path is gone (3.20.2).
            self.windowHealth.refresh()
        }
    }
}

/// Whether a read of the registry into the window could read it.
nonisolated package enum AccountsRefresh: Sendable, Equatable {
    /// The registry was read: the window lists its signed-in accounts as of this read or a newer one.
    case read
    /// The registry cannot be read now: the window keeps the accounts it listed.
    case unreadable
}

/// How Account Information's account-ending button takes an account off this Mac, once confirmed (Sign Out… or Remove
/// Guest Account…).
nonisolated package enum LeaveKind: Sendable, Equatable {
    /// Sign Out…: the logout journal signs the account out of this Mac.
    case signOut
    /// Remove Guest Account…: the guest is removed, leaving its conversations first when the person kept "Leave
    /// conversations" checked.
    case removeGuest(leaveConversations: Bool)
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
    /// The apps that use Fabric, when the process can read them (Settings › Agents).
    package let agentApps: AgentAppsReader?
    /// The approval sheet's reader and writer, when the process can write grants (Settings › Agents, AA 4.4, 4.5).
    package let agentApprovals: AgentApprovals?
    /// The activity log's reader, when the process can read it (Settings › Agents, AA 11).
    package let agentActivity: AgentActivityReader?
    /// The registry's signed-in accounts, in its order, or that the registry cannot be read now.
    package let accounts: () async -> AccountsReading
    /// What Settings says about server sign-outs (`AppProcess.signOutNotices`).
    package var signOutNotices: () async -> [SignOutNotice]
    /// A press on a sign-out notice's button: Stop Trying on one Fabric keeps trying, Dismiss on the others.
    package var signOutNoticeAction: (AccountKey, SignOutNoticeKind) async -> Void
    /// Reads which message keys a sign-out would lose from an account's store (`SignOutRisk.read`), nil when the store
    /// cannot answer; a test makes the read fail here.
    package var signOutRisk: @Sendable (ReaderPool) async -> SignOutRisk? = { await SignOutRisk.read(from: $0) }
    /// Reads the registry's signed-in accounts into the window, as at a change of the registry (its rows, its UI scopes,
    /// the departures it finds), and says whether the registry could be read.
    package let refreshAccounts: () async -> AccountsRefresh
    /// Opens an account's session without showing it (Settings' panes of an account the window has not shown).
    package let openSession: (AccountKey) async -> AccountSession?
    /// Opens the sign-in for another account from the main window.
    package let addAccount: () -> Void
    /// Opens the same sign-in form on the Settings window.
    package let addAccountFromSettings: () -> Void
    /// Takes an account off this Mac as the person confirmed it (signs it out, or removes the guest and leaves its
    /// conversations when asked to); whether the departure started.
    package let leaveAccount: (AccountKey, LeaveKind) async -> Bool
    /// What a guest's removal question says and offers (ES 1.4.7).
    package let guestRemoval: (AccountKey) async -> GuestRemovalConfirmation
    /// W14.13's departure consent, which Account Information's account-ending buttons open.
    package let departures: AccountDepartureSlot
    /// W14.11's Create an Account sheet, which a guest's Account Information opens.
    package let guestUpgrades: GuestUpgradeSlot
    /// Runs one upgrade attempt of a guest (the process runtime's `GuestUpgrade`); nil where the process offers none.
    package let upgradeGuest: ((AccountKey, Passphrase, any UIAResponder) async -> GuestUpgradeOutcome)?
    /// The tasks Settings' writes run in.
    package let tasks = ModelTasks()

    package init(
        bannerActions: any BannerActions, damagedFiles: any DamagedUIStateAccess, drafts: any DraftRestoring, reauthentication: ReauthenticationParts,
        devicePreferences: DevicePreferences? = nil, agentApps: AgentAppsReader? = nil, agentApprovals: AgentApprovals? = nil,
        agentActivity: AgentActivityReader? = nil, accounts: @escaping () async -> AccountsReading = { .listed([]) },
        signOutNotices: @escaping () async -> [SignOutNotice] = { [] },
        signOutNoticeAction: @escaping (AccountKey, SignOutNoticeKind) async -> Void = { _, _ in },
        refreshAccounts: @escaping () async -> AccountsRefresh = { .unreadable },
        openSession: @escaping (AccountKey) async -> AccountSession? = { _ in nil }, addAccount: @escaping () -> Void = {},
        addAccountFromSettings: (() -> Void)? = nil,
        leaveAccount: @escaping (AccountKey, LeaveKind) async -> Bool = { _, _ in false },
        guestRemoval: @escaping (AccountKey) async -> GuestRemovalConfirmation = { _ in .guest(leaveConversations: .offered) },
        departures: AccountDepartureSlot = AccountDepartureSlot(),
        guestUpgrades: GuestUpgradeSlot = GuestUpgradeSlot(),
        upgradeGuest: ((AccountKey, Passphrase, any UIAResponder) async -> GuestUpgradeOutcome)? = nil
    ) {
        self.bannerActions = bannerActions
        self.damagedFiles = damagedFiles
        self.drafts = drafts
        self.reauthentication = reauthentication
        self.devicePreferences = devicePreferences
        self.agentApps = agentApps
        self.agentApprovals = agentApprovals
        self.agentActivity = agentActivity
        self.accounts = accounts
        self.signOutNotices = signOutNotices
        self.signOutNoticeAction = signOutNoticeAction
        self.refreshAccounts = refreshAccounts
        self.openSession = openSession
        self.addAccount = addAccount
        self.addAccountFromSettings = addAccountFromSettings ?? addAccount
        self.leaveAccount = leaveAccount
        self.guestRemoval = guestRemoval
        self.departures = departures
        self.guestUpgrades = guestUpgrades
        self.upgradeGuest = upgradeGuest
    }
}

extension MainWindowController {
    /// Puts `secret` (a recovery key) on the window's pasteboard as a secret (`SecretCopies`).
    package func copySecret(_ secret: String) {
        secretCopies.copy(secret, to: pane.pasteboard, tasks: tasks, time: parts.time)
    }
}
