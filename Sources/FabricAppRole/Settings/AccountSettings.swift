internal import AppKit
package import FabricAccount
internal import FabricAPI
package import FabricCore
package import FabricE2EE
internal import FabricNotify
package import FabricPresentation
package import FabricRuntime
internal import FabricStore
internal import FabricSync
package import FabricUI
package import Foundation
internal import os

/// The Settings panes of one account (ES 1.8.11) over FabricUI's models: Accounts' sessions and "Sign in another
/// device", Notifications and Security, built when the Settings window first shows them and kept for the account's session, so a pane keeps its
/// state while the user switches panes.
///
/// The pane models' backends run in the account's owner (`OwnerOperations`, `SecurityGateway`,
/// `NotificationSettingsBackend`); the one authentication sheet they share (`UIAStageModel`) is shown by the window
/// whenever an operation asks for the user's authentication (`presentStage`) and closed when it was answered.
///
/// Every pane model it builds counts its tasks in the account's census (`ChangeFeed.census`, the composition's): a pane
/// is built lazily, wherever it is first asked for (a menu command, a frame, a test's own task), and its work must still
/// be the composition's, so on a manual clock the clock's rest waits for a pane's load or action rather than for
/// whatever task happened to ask for the pane first (backbone 3.7, 6.4).
///
/// ```swift
/// let settings = AccountSettings(surface: surface, context: context, capabilities: capabilities, verify: { target in await verifications.request(target) })
/// SettingsPaneBody.devices(settings.sessions, open: open)
/// ```
package final class AccountSettings {
    /// The account's surface.
    private let surface: AccountSurface
    /// The process parts the panes read and write.
    private let context: SettingsContext
    /// Asks for a verification through the account's flows.
    private let verify: @Sendable (VerificationTarget) async -> VerificationRequestOutcome
    /// The authentication sheet every pane's operation asks through, each flow naming itself (`UIAStageModel.responder(for:)`).
    package let stages: UIAStageModel
    /// Shows the authentication sheet (the window's form sheet).
    package var presentStage: (UIAStageModel) -> Void = { _ in }
    /// Closes the authentication sheet.
    package var dismissStage: (UIAStageModel) -> Void = { _ in }
    /// Opens a page in the default browser: a browser step of an operation's authentication (the window's opener).
    package var openPage: (URL) -> Void = { _ in }
    /// The own profile's backend, once asked for.
    private var profileModel: ProfileSettings?
    /// The user's own profile as the server holds it, read once per occasion for the account's own name and Settings'
    /// profile alike (`GET /profile/{userId}`, R094): the account's name in the account menu, the profile menu and the
    /// rail (3.19, 3.3.4), never a room's nickname, which a member event of one room may state.
    package let ownProfile: OwnProfileReads
    /// The password and account-ending actions, once asked for.
    private var accountSecurityModel: AccountSecuritySettings?
    /// Email and phone, once asked for.
    private var contactsModel: ContactSettings?
    /// The identity server row, once asked for.
    private var identityServerModel: IdentityServerSettings?
    /// "Show when I'm online", once asked for.
    private var presenceModel: PresenceSetting?
    /// The own profile's wait for the Mac's time zone changes, once the profile was asked for.
    private var timeZoneChanges: SystemTimeZoneChanges?
    /// The sessions pane's model, once shown.
    private var sessionsModel: SessionsModel?
    /// The security pane's overview, once shown.
    private var securityOverview: SecurityModel?
    /// The security pane's actions, once shown.
    private var securityActionsModel: SecurityActionModel?
    /// "Sign in another device", once shown.
    private var loginTokenModel: LoginTokenModel?
    /// Whether the authentication sheet is shown.
    private var stageShown = false
    /// The panes' background work.
    private let tasks: ModelTasks
    /// The Notifications pane's following of its facts, from the pane's first opening until the account leaves.
    private let notificationFollow: ModelTasks
    /// Counts for tests and diagnostics.
    package private(set) var statistics = AccountSettingsStatistics()

    /// What the account may do: the panes leave a guest's rows that need a full account disabled (ES 1.4.7).
    private let capabilities: LiveCapabilities
    /// The stream standing of the window's accounts, whose `live` says this session's sync engine applied a response.
    private let freshness: FreshnessBoard

    /// The panes of `surface`'s account of `capabilities` over `context`; `verify` asks for a verification through the
    /// account's flows.
    package init(
        surface: AccountSurface, context: SettingsContext, capabilities: LiveCapabilities, freshness: FreshnessBoard = FreshnessBoard(),
        verify: @escaping @Sendable (VerificationTarget) async -> VerificationRequestOutcome
    ) {
        self.freshness = freshness
        tasks = ModelTasks(census: surface.feed.census)
        notificationFollow = ModelTasks(census: surface.feed.census)
        self.surface = surface
        self.capabilities = capabilities
        self.context = context
        self.verify = verify
        stages = UIAStageModel(time: context.environment.time)
        let sender = context.environment.network.sender
        let (user, key, readers) = (surface.account.userId, surface.key, surface.readers)
        let time = context.environment.time
        ownProfile = OwnProfileReads(
            feed: surface.feed, read: { await OwnProfileReads.profile(of: user, account: key, sender: sender) },
            stored: {
                do {
                    return try await readers.read { snapshot throws(StoreFailure) in
                        try StoredMemberNames.profile(of: user, preferring: nil, in: snapshot)
                    }.value
                } catch {
                    Log.ui.error("the own member events could not be read: \(cases: error)")
                    return nil
                }
            }, activations: .spaced(by: { time.continuousNow }), retries: .growing(on: time.continuous))
        followStages()
    }

    /// Reads the own profile again for `moment` (Settings opened, the app became active), for what no member event
    /// carries (`m.tz`), as `OwnProfileReads.reread(_:)` bounds it.
    package func reread(_ moment: OwnProfileRereading) {
        let reads = ownProfile
        tasks.spawn {
            await reads.reread(moment)
        }
    }

    /// This device.
    private var device: OwnDevice {
        OwnDevice(user: surface.account.userId, device: surface.account.deviceId, account: surface.key)
    }

    /// The account's operations in its owner, asking with the account's user and homeserver and opening browser steps'
    /// pages through the window (`openPage`).
    private var operations: OwnerOperations {
        OwnerOperations(
            owner: surface.owner, readers: surface.readers, feed: surface.feed,
            context: UIAContext(homeserver: surface.account.homeserver, user: .user(surface.account.userId.rawValue)),
            opener: SettingsPageOpener(settings: self))
    }

    /// What the account's server allows its account actions to do (owner decision 15, EI 1.34 "Account management
    /// policy"), over the account's stored server facts as the owner's operations read them: the panes read its policy so
    /// they offer only what the server supports, and send OAuth accounts to the account-management page.
    package var serverPermissions: ServerAccountPermissions {
        ServerAccountPermissions(stored: StoredPolicyFacts(readers: surface.readers, access: surface.account.access), sender: context.environment.network.sender, scope: .account(surface.key))
    }

    /// The account's plain reads (`GET /devices/{deviceId}`, `GET /account/3pid`) under its token.
    private var reads: AccountReads {
        AccountReads(
            context: OperationContext(
                sender: context.environment.network.sender, account: surface.key, user: surface.account.userId, homeserver: surface.account.homeserver,
                facts: StoredPolicyFacts(readers: surface.readers, access: surface.account.access)))
    }

    /// Reads the display name for an own device identified by the verification flow.
    package func verificationDeviceName(_ device: DeviceId) async -> String? {
        try? await reads.device(device, trace: .random()).displayName
    }

    /// Server administration of other users (`admin.yaml`), for W14.8's person panel and member rows: offered only where
    /// the server's `m.account_moderation` grants it and only for users of the account's own server.
    package var moderation: AdminModeration {
        AdminModeration.composed(
            owner: surface.owner, readers: surface.readers, feed: surface.feed, sender: context.environment.network.sender, account: surface.key,
            access: surface.account.access, user: surface.account.userId, homeserver: surface.account.homeserver, opener: SettingsPageOpener(settings: self))
    }

    /// Settings › Accounts' own profile (display name, photo, "Share my time zone"), for W14.9's Accounts form: read the
    /// first time it is asked for, following the account's own member events and the Mac's time zone (the context's
    /// `timeZone`) from then on.
    package var profile: ProfileSettings {
        if let profileModel {
            return profileModel
        }
        let model = ProfileSettings.composed(
            owner: surface.owner, readers: surface.readers, feed: surface.feed, sender: context.environment.network.sender, account: surface.key,
            access: surface.account.access, user: surface.account.userId, homeserver: surface.account.homeserver, staging: context.environment.paths.account(surface.key).stagingFolder,
            zone: context.timeZone.current, opener: SettingsPageOpener(settings: self), reads: ownProfile)
        profileModel = model
        model.startFollowing()
        followSystemTimeZone(of: model)
        return model
    }

    /// Ends the account's calls and waits for their hang-ups, bounded; the session sets it (its `AccountCalls`).
    package var endCalls: @MainActor @Sendable () async -> Void = {}

    /// Settings › Accounts' Change Password…, Sign Out of All Devices… and Deactivate Account…, for W14.9's Account
    /// Information form and W14.13's departure sheets: over the account's owner, the registry's session watch, the
    /// process's logout journal and the panes' authentication sheet, built the first time it is asked for and kept, so a
    /// departure's Cancel reaches the run it started; the account page opens through the window (`openPage`).
    package var accountSecurity: AccountSecuritySettings {
        if let accountSecurityModel {
            return accountSecurityModel
        }
        let model = AccountSecuritySettings.composed(
            owner: surface.owner, readers: surface.readers, feed: surface.feed, sender: context.environment.network.sender, account: surface.key,
            access: surface.account.access, user: surface.account.userId, homeserver: surface.account.homeserver, registry: context.environment.registry,
            signals: context.environment.signals, journal: context.journal, identity: surface.identity, stages: StageResponders(stages),
            opener: SettingsPageOpener(settings: self), time: context.environment.time, open: { [weak self] url in self?.openPage(url) })
        model.endCalls = { [weak self] in await self?.endCalls() }
        accountSecurityModel = model
        return model
    }

    /// Learns how the account signed in when its registry row does not say (a row written before Fabric recorded the
    /// method, DESIGN 3.24.2): the server's sign-in methods (`GET /login`) are read once, and a server that offers no
    /// password sign-in records `withoutPassword` on the row, whose re-read (`accountsChanged`) brings it to the account's
    /// session, so Change Password draws no Current Password from then on. A server that offers a password tells nothing,
    /// and a read that fails changes nothing; both leave the row as it is, and Change Password keeps asking. Returns the
    /// method the row recorded, if any.
    @discardableResult
    package func learnSignIn() async -> SignInMethod? {
        statistics.signInReads += 1
        let flows: LoginFlows
        do throws(NetworkFailure) {
            flows = try await context.environment.network.sender.read(
                GetLoginFlows(), scope: .anonymous(surface.account.homeserver),
                options: ReadOptions(base: SendOptions(priority: .userInitiated, trace: TraceID.random()))
            ).value
        } catch {
            Log.ui.notice("the server's sign-in methods could not be read: \(cases: error)")
            return nil
        }
        let learnt = SignInMethod(learntFrom: flows)
        guard learnt != .notRecorded else {
            return nil
        }
        do throws(RegistryFailure) {
            guard try await context.environment.registry.recordSignIn(surface.key, learnt) else {
                return nil
            }
        } catch {
            Log.ui.error("the account's sign-in method could not be recorded: \(cases: error)")
            return nil
        }
        return learnt
    }

    /// Settings › Accounts' Email and phone, for W14.9's card and sheets: the account's addresses, adding by code or
    /// link, removing, and "Let people find me", over the account's owner and the panes' authentication sheet, built the
    /// first time it is asked for and read then; a code goes only to the hosts the homeserver's discovery names.
    package var contacts: ContactSettings {
        if let contactsModel {
            return contactsModel
        }
        let discovery = context.discovery
        let homeserver = surface.account.homeserver
        let model = ContactSettings.composed(
            owner: surface.owner, readers: surface.readers, feed: surface.feed, sender: context.environment.network.sender, account: surface.key,
            access: surface.account.access, user: surface.account.userId, homeserver: homeserver, identity: surface.identity, stages: StageResponders(stages),
            opener: SettingsPageOpener(settings: self),
            hosts: {
                guard case .ready(let profile) = await discovery.discover(.url(homeserver)) else {
                    return ValidationHosts(homeserver: homeserver, identityServer: nil, issuer: nil)
                }
                return ValidationHosts(profile)
            },
            open: { [weak self] url in self?.openPage(url) },
            currentAccess: { [capabilities] in capabilities.current.tokenAccess == .member ? .member : .guest })
        contactsModel = model
        let subscription = surface.feed.subscribe([.accountData])
        tasks.spawn { [weak model] in
            await model?.refresh()
            // "Let people find me" follows the identity server choice as it changes (V1N-7).
            for await _ in subscription.wakeups {
                _ = subscription.drain()
                await model?.accountDataChanged()
            }
        }
        return model
    }

    /// Settings › Accounts › Server Settings' identity server (DESIGN 3.24.4): the account's choice from its account
    /// data, the homeserver's suggestion, changing it after a check and turning it off; built the first time it is asked
    /// for, read then, and following the account data from then on.
    package var identityServer: IdentityServerSettings {
        if let identityServerModel {
            return identityServerModel
        }
        let model = IdentityServerSettings(
            homeserverName: surface.account.userId.server.hostname, identity: surface.identity, permissions: serverPermissions,
            access: { [capabilities] in capabilities.current.tokenAccess == .member ? .member : .guest })
        identityServerModel = model
        let subscription = surface.feed.subscribe([.accountData])
        tasks.spawn { [weak model] in
            await model?.refresh()
            for await _ in subscription.wakeups {
                _ = subscription.drain()
                await model?.refresh()
            }
        }
        return model
    }

    /// Stops following what the panes follow for the account beyond a pane's own reads (the "Show when I'm online"
    /// choice and its status, and the Notifications pane's facts): the account left. A reading of the Notifications pane
    /// still in flight changes nothing once it finishes.
    package func stopFollowing() {
        presenceModel?.stopFollowing()
        notificationFollow.cancelAll()
        heldHealthSource?.heldHealthChanged = {}
    }

    /// The followers' tasks still running (tests check it returns to zero once stopped).
    package var runningFollowers: Int {
        (presenceModel?.runningTasks ?? 0) + notificationFollow.count
    }

    /// Settings › Accounts' "Show when I'm online", for every account (a guest's choice rides on `/sync`), following
    /// the stored choice from the first time it is asked for, and the Status field's message as the server reports it
    /// for the account's own user.
    package var presence: PresenceSetting {
        if let presenceModel {
            return presenceModel
        }
        let reads = surface.presence
        let user = surface.account.userId
        let board = freshness
        let key = surface.key
        let reports = OwnPresenceReports(
            user: user, ephemeral: surface.ephemeral, synced: { board.freshness(of: key) == .live }, syncChanges: { board.changes(of: key) }
        ) { joining in
            await reads.refresh(user, joining: joining)
        }
        let model = PresenceSetting(readers: surface.readers, feed: surface.feed, commands: surface.commands, reports: reports)
        presenceModel = model
        model.startFollowing()
        return model
    }

    /// Whether the own profile waits for the Mac's next time zone change now (tests and diagnostics: a change posted
    /// before the wait registered is one the profile never hears of).
    package var followsSystemTimeZone: Bool {
        timeZoneChanges?.isObserving ?? false
    }

    /// Keeps a shared time zone current: every change of the Mac's time zone, as the context's center posts it, is told
    /// to `model`.
    private func followSystemTimeZone(of model: ProfileSettings) {
        let changes = SystemTimeZoneChanges(center: context.timeZone.center)
        timeZoneChanges = changes
        tasks.spawn { [weak self, weak model] in
            while case .changed = await changes.next() {
                _ = await model?.systemTimeZoneChanged()
                self?.statistics.timeZoneChanges += 1
            }
        }
    }

    /// Dismisses Rename Device if the Devices pane has been built.
    package func closeDeviceSheet() {
        sessionsModel?.renameSheetDevice.value = nil
    }

    /// Settings › Accounts' sessions, loading the list the first time.
    package var sessions: SessionsModel {
        if let sessionsModel {
            return sessionsModel
        }
        let offer = OldSessionsOffer(
            own: device, registry: context.environment.registry, paths: context.environment.paths, homeserver: surface.account.homeserver,
            readers: surface.readers)
        let model = SessionsModel(
            manager: DeviceSessions(
                device: device, sender: context.environment.network.sender, operations: operations, offer: offer, commands: surface.commands,
                restrictions: surface.owner, permissions: serverPermissions, reads: reads, readers: surface.readers),
            stages: stages, capabilities: capabilities, time: context.environment.time, census: surface.feed.census)
        sessionsModel = model
        model.load()
        return model
    }

    /// Settings › Accounts' "Sign in another device": a login token behind the server's `m.get_login_token` capability,
    /// generated through the panes' authentication sheet; it follows the account's stored server facts from the first
    /// time it is asked for.
    package var loginTokens: LoginTokenModel {
        if let loginTokenModel {
            return loginTokenModel
        }
        let issuer = AccountLoginTokens(
            account: surface.key, homeserver: surface.account.homeserver, user: surface.account.userId, readers: surface.readers,
            feed: surface.feed, flows: context.discovery, pageOpener: SettingsPageOpener(settings: self))
        let model = LoginTokenModel(issuer: issuer, stages: stages, time: context.environment.time, census: surface.feed.census)
        loginTokenModel = model
        model.start()
        return model
    }

    /// Removes the visible sign-in code when the Devices pane is left.
    package func dismissLoginCode() {
        loginTokenModel?.dismiss()
    }

    /// Settings › Notifications: loading until the account's notification facts were first read, then the pane's model,
    /// which follows the store, the health board and the agent's state from then on.
    package private(set) var notifications = NotificationsPane.notStarted {
        didSet { notificationsChanged() }
    }
    /// Called when `notifications` changed (the pane's slot swaps its content).
    package var notificationsChanged: () -> Void = {}

    /// Starts reading the notification facts for the pane, once.
    package func startNotifications() {
        guard case .notStarted = notifications else {
            return
        }
        notifications = .loading
        followNotifications(facts: notificationFacts)
    }

    /// A retry wakes the existing reader without installing another family of observers.
    private var rereadNotificationFacts: (() -> Void)?

    /// Tries a new reading after the initial failure when the store may recover.
    package func retryNotifications() {
        guard case .unreadable(let failure) = notifications, failure == .transient || failure == .full,
            let rereadNotificationFacts
        else { return }
        notifications = .loading
        rereadNotificationFacts()
    }

    /// The account's notification facts for the pane: its delivery health is the one the window holds once the session
    /// linked its health banner (`followHeldHealth(of:)`), the board's before.
    package var notificationFacts: NotificationFacts {
        let health: NotificationHealthSource =
            if let banner = heldHealthSource {
                .held { [weak banner] in await MainActor.run { banner?.heldHealth ?? .healthy } }
            } else {
                .board
            }
        return NotificationFacts(
            user: surface.account.userId, account: surface.key, readers: surface.readers, board: context.environment.board,
            preferences: context.preferences, agent: context.agent, health: health)
    }

    /// The session's health banner, whose held delivery health the notifications pane says (`DeliveryNoticeHold`).
    private weak var heldHealthSource: AccountHealthBanner?

    /// Says the delivery health `banner` holds in the notifications pane, and re-reads the pane's facts when it changes,
    /// never at the board's every change: a health that came and went changes no sentence and causes no read.
    package func followHeldHealth(of banner: AccountHealthBanner) {
        heldHealthSource = banner
    }

    /// Settings › Security's overview (identity, recovery, flows), shared with the identity banner.
    package var security: SecurityModel {
        if let securityOverview {
            return securityOverview
        }
        let model = SecurityModel(device: device, reader: surface.readers, feed: surface.feed, scheduler: context.scheduler, time: context.environment.time)
        securityOverview = model
        return model
    }

    /// Whether Settings › Privacy & Security shows a recovery key made for the person, which is shown only that once.
    package var showsRecoveryKey: Bool {
        guard case .finished(_, let result)? = securityActionsModel?.state else {
            return false
        }
        return result.showsRecoveryKey
    }

    /// Drops a shown recovery key's text: the person pressed Done, or said they saved it before Settings closed or the
    /// pane changed.
    package func dropShownRecoveryKey() {
        if showsRecoveryKey {
            securityActionsModel?.dismiss()
        }
    }

    /// Settings › Security's actions.
    package var securityActions: SecurityActionModel {
        if let securityActionsModel {
            return securityActionsModel
        }
        let gateway = SecurityGateway(
            device: device, owner: surface.owner, readers: surface.readers, operations: operations, commands: surface.commands, feed: surface.feed,
            time: context.environment.time, verify: verify)
        let model = SecurityActionModel(
            account: surface.key, gateway: gateway, stages: stages, capabilities: capabilities, time: context.environment.time, census: surface.feed.census)
        securityActionsModel = model
        return model
    }

    /// Reads the notification facts now and at every commit of the account's feed, every change of the delivery health
    /// the window holds (the board's every change while no banner is linked) and every change of the agent's state; the
    /// first read builds the pane's model, later ones update it.
    private func followNotifications(facts: NotificationFacts) {
        let feed = surface.feed
        let board = context.environment.board
        let agent = context.agent
        let account = surface.key
        let backend = NotificationSettingsBackend(surface: surface, preferences: context.preferences)
        let commits = feed.subscribeToEveryCommit()
        let agents = agent.changes()
        let wake = WakeStream()
        rereadNotificationFacts = { wake.notify() }
        notificationFollow.spawn {
            for await _ in commits.wakeups {
                wake.notify()
            }
        }
        if let banner = heldHealthSource {
            banner.heldHealthChanged = { wake.notify() }
        } else {
            let health = board.changes()
            notificationFollow.spawn {
                for await snapshot in health where snapshot.account == account {
                    wake.notify()
                }
            }
        }
        notificationFollow.spawn {
            for await _ in agents {
                wake.notify()
            }
        }
        wake.notify()
        notificationFollow.spawn { [weak self] in
            for await _ in wake.stream {
                _ = commits.drain()
                let reading = await facts.snapshot()
                // The account may have left while the facts were read: its pane takes nothing more.
                guard let self, !Task.isCancelled else {
                    return
                }
                self.statistics.notificationReads += 1
                switch (reading, self.notifications) {
                case (.read(let snapshot), .ready(let model)):
                    model.update(snapshot)
                case (.read(let snapshot), .notStarted), (.read(let snapshot), .loading), (.read(let snapshot), .unreadable):
                    self.notifications = .ready(NotificationSettingsModel(
                            snapshot: snapshot, controller: backend, capabilities: self.capabilities, time: self.context.environment.time,
                            census: feed.census))
                case (.unreadable, .ready):
                    break
                case (.unreadable(let failure), .notStarted), (.unreadable(let failure), .loading), (.unreadable(let failure), .unreadable):
                    self.notifications = .unreadable(StoreUnavailability(failure))
                }
            }
        }
    }

    /// Shows the authentication sheet while an operation waits for the user's answer, and closes it afterwards.
    private func followStages() {
        let state = withObservationTracking {
            stages.state
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.tasks.onNextTurn { [weak self] in
                    self?.followStages()
                }
            }
        }
        switch state {
        case .asking, .acceptingTerms, .checking, .unconfirmed:
            guard !stageShown else {
                return
            }
            stageShown = true
            statistics.stagesShown += 1
            presentStage(stages)
        case .idle:
            guard stageShown else {
                return
            }
            stageShown = false
            dismissStage(stages)
        }
    }
}

/// Opens a parked operation's browser step through the window that shows the account's Settings, read when the user
/// clicks Continue in Browser, so a window attached after the panes were built still opens it.
nonisolated private struct SettingsPageOpener: BrowserPageOpener {
    /// The account's Settings; gone once its session closed, when nothing opens.
    weak var settings: AccountSettings?

    /// Opens `url` through `settings.openPage` on the main actor.
    func open(_ url: URL) async {
        await MainActor.run { [settings] in
            settings?.openPage(url)
        }
    }
}

/// The process parts the Settings panes read and write.
package struct SettingsContext {
    /// The runtime's environment: the request coordinator, the health board, the registry.
    package let environment: RuntimeEnvironment
    /// The background-delivery preference.
    package let preferences: DevicePreferences
    /// The agent registration as last seen.
    package let agent: AgentStatusBoard
    /// The window's frames, which the security overview's live query applies on.
    package let scheduler: any FrameScheduling
    /// Discovers a homeserver's sign-in methods.
    package let discovery: SignInFlows
    /// The Mac's time zone and its changes, which the own profile's shared `m.tz` follows.
    package let timeZone: SystemTimeZone
    /// The process's logout journal, which a departure enters once it succeeded.
    package let journal: any LogoutJournalEntry

    /// The parts of their values.
    package init(
        environment: RuntimeEnvironment, preferences: DevicePreferences, agent: AgentStatusBoard, scheduler: any FrameScheduling, discovery: SignInFlows,
        timeZone: SystemTimeZone, journal: any LogoutJournalEntry
    ) {
        self.environment = environment
        self.preferences = preferences
        self.agent = agent
        self.scheduler = scheduler
        self.discovery = discovery
        self.timeZone = timeZone
        self.journal = journal
    }
}

/// Counts of one account's Settings panes.
nonisolated package struct AccountSettingsStatistics: Sendable, Equatable {
    /// Notification snapshots read and shown.
    package var notificationReads = 0
    /// Times the authentication sheet was shown.
    package var stagesShown = 0
    /// Changes of the Mac's time zone the own profile was told of and finished handling.
    package var timeZoneChanges = 0
    /// Reads of the server's sign-in methods for a row that records none (`learnSignIn`).
    package var signInReads = 0
}

/// One wakeup stream several tasks notify: a wakeup while one is pending coalesces with it. Its reader's wait is a
/// tracked wait (backbone 3.7).
nonisolated private final class WakeStream: Sendable {
    /// The wakeups.
    let stream: TrackedStream<Void>
    /// Their continuation.
    private let continuation: TrackedStream<Void>.Continuation

    /// An empty stream.
    init() {
        let pair = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        stream = pair.stream
        continuation = pair.continuation
    }

    /// Wakes the reader.
    func notify() {
        continuation.yield(())
    }
}

/// Where the notification pane stands.
package enum NotificationsPane {
    /// Not shown yet.
    case notStarted
    /// The account's notification facts are being read for the first time.
    case loading
    /// The pane's model.
    case ready(NotificationSettingsModel)
    /// The account's store could not be read.
    case unreadable(StoreUnavailability)
}

