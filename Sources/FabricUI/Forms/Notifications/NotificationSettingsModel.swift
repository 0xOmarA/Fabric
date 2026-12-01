package import FabricPresentation
package import FabricCore
package import FabricNotify
package import FabricRuntime

/// One change the notification pane can make (ES 1.8.11, PN 1.12): a push rule (through the shared-document lane), a
/// local preference of the account's ledger, or the device-wide background-delivery preference of the registry.
nonisolated package enum NotificationSettingsChange: Sendable, Equatable {
    /// A push-rule setting of the account.
    case rule(NotificationSettingChoice)
    /// "Notifications on this Mac".
    case deviceDelivery(DeviceDelivery)
    /// How much a notification shows.
    case privacy(NotificationPrivacy)
    /// Which receipt type Fabric sends.
    case receipts(ReceiptVisibility)
    /// A local Activity inclusion or badge choice.
    case activity(ActivitySourcePreference, enabled: Bool)
    /// Whether the background item exists at all; it lives in the registry, never in the UI database (R1-IC-15).
    case backgroundDelivery(BackgroundDeliveryPreference)
}

/// Why a change did not take effect.
nonisolated package enum NotificationSettingsFailure: Sendable, Equatable {
    /// A request failed.
    case connection(ConnectionNotice)
    /// The account's store or the registry could not be written.
    case storage
    /// The background item could not be registered or unregistered; ServiceManagement's code is kept.
    case registration(AgentRegistrationError)
}

/// How a change ended.
nonisolated package enum NotificationSettingsOutcome: Sendable, Equatable {
    /// It was applied.
    case applied
    /// It was not.
    case failed(NotificationSettingsFailure)
}

/// Applies the pane's changes: the app role submits the shared-document edits, writes the ledger's preferences and the
/// registry's preference, and lets the registrar reconcile.
nonisolated package protocol NotificationSettingsControlling: Sendable {
    /// Applies `change` and says how it ended.
    func apply(_ change: NotificationSettingsChange) async -> NotificationSettingsOutcome
}

/// What the pane says about the background item (PN 1.10.1, 1.2.3).
nonisolated package enum AgentStatusLine: Sendable, Equatable {
    /// The item runs this build.
    case running
    /// The registrar is starting or verifying it; the pane says Fabric is waiting for the helper.
    case waitingForHelper
    /// It cannot run, for this reason.
    case unavailable(DeliveryProblem)
    /// The user switched background delivery off.
    case off

    /// The line of the registry's preference, the registrar's progress and the agent's availability.
    package init(preference: BackgroundDeliveryPreference, registering: Bool, availability: AgentAvailability) {
        switch (preference, registering, availability) {
        case (.off, _, _): self = .off
        case (.on, true, _): self = .waitingForHelper
        case (.on, false, .available): self = .running
        case (.on, false, .unavailable(let problem)): self = .unavailable(problem)
        }
    }
}

/// One room that has a notification setting of its own.
nonisolated package struct RoomRuleEntry: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// Its name, when it has one.
    package let name: UserText?
    /// Its setting.
    package let setting: RoomNotificationSetting

    /// An entry of its parts.
    package init(room: RoomId, name: UserText?, setting: RoomNotificationSetting) {
        self.room = room
        self.name = name
        self.setting = setting
    }
}

/// Everything the notification pane shows for the account, read by the app role from the ledger, the push rules, the
/// registry and the runtime.
nonisolated package struct NotificationSettingsSnapshot: Sendable, Equatable {
    /// What the user should understand about the account's notifications.
    package let effective: EffectiveNotificationState
    /// "Notifications on this Mac".
    package let deviceDelivery: DeviceDelivery
    /// How much a notification shows.
    package let privacy: NotificationPrivacy
    /// Which receipt type is sent.
    package let receipts: ReceiptVisibility
    /// The background-delivery preference; its default (on) when it could not be read (`backgroundUnread`).
    package let background: BackgroundDeliveryPreference
    /// Whether the background-delivery preference could not be read, so `background` is its default, said under the
    /// switch rather than shown as the person's choice.
    package let backgroundUnread: Bool
    /// The background item's status line.
    package let agent: AgentStatusLine
    /// What group rooms notify for.
    package let groupRooms: GroupRoomsSetting
    /// Direct chats.
    package let directChats: SettingSwitch
    /// Calls.
    package let calls: SettingSwitch
    /// Invites.
    package let invites: SettingSwitch
    /// The keywords the account notifies for.
    package let keywords: [String]
    /// The rooms with a setting of their own.
    package let roomRules: [RoomRuleEntry]
    /// Whether another client switched every notification off (`.m.rule.master`).
    package let everythingOff: Bool
    /// The account’s Activity inbox preferences.
    package let activity: ActivitySources

    /// A snapshot of its parts.
    package init(
        effective: EffectiveNotificationState, deviceDelivery: DeviceDelivery, privacy: NotificationPrivacy, receipts: ReceiptVisibility,
        background: BackgroundDeliveryPreference, agent: AgentStatusLine, groupRooms: GroupRoomsSetting, directChats: SettingSwitch,
        calls: SettingSwitch, invites: SettingSwitch, keywords: [String], roomRules: [RoomRuleEntry] = [], everythingOff: Bool,
        backgroundUnread: Bool = false, activity: ActivitySources = ActivitySources()
    ) {
        self.effective = effective
        self.deviceDelivery = deviceDelivery
        self.privacy = privacy
        self.receipts = receipts
        self.background = background
        self.backgroundUnread = backgroundUnread
        self.agent = agent
        self.groupRooms = groupRooms
        self.directChats = directChats
        self.calls = calls
        self.invites = invites
        self.keywords = keywords
        self.roomRules = roomRules
        self.everythingOff = everythingOff
        self.activity = activity
    }
}

/// What went wrong with the last change.
nonisolated package enum NotificationSettingsNotice: Sendable, Equatable {
    /// The change was not applied, for this reason.
    case failed(NotificationSettingsChange, NotificationSettingsFailure)
    /// No answer in time; the change may still be applied in the background.
    case timedOut(NotificationSettingsChange)
    /// The account is not offered this change (a guest's push rules and receipts, ES 1.4.7); nothing was done.
    case needsFullAccount(AccountAction)
}

nonisolated extension NotificationSettingsNotice {
    /// Where the pane says it: under the row of the change it is about.
    package var place: NotificationNoticePlace {
        switch self {
        case .failed(let change, _), .timedOut(let change): NotificationNoticePlace(change)
        case .needsFullAccount: .pane
        }
    }

    /// The change Try Again applies again; none when the account is not offered it.
    package var retried: NotificationSettingsChange? {
        switch self {
        case .failed(let change, _), .timedOut(let change): change
        case .needsFullAccount: nil
        }
    }
}

/// Where the notification pane says what went wrong with a change (DESIGN 3.24, the inline error line of 2.11 part 1):
/// under the row the change was made on, which shows the value the app read back.
nonisolated package enum NotificationNoticePlace: Sendable, Hashable {
    /// Background delivery's checkbox.
    case backgroundDelivery
    /// "Notifications on this Mac".
    case deviceDelivery
    /// The preview choice.
    case privacy
    /// The banner that turns every notification back on.
    case everythingOff
    /// What group rooms notify for.
    case groupRooms
    /// Direct chats.
    case directChats
    /// Calls.
    case calls
    /// Invites.
    case invites
    /// The keywords' area.
    case keywords
    /// A conversation's row in Conversations with their own setting.
    case room(RoomId)
    /// No row of the pane: under the pane (receipts, which the Privacy pane draws, and an action the account is not
    /// offered).
    case pane
    case activity(ActivitySourcePreference)

    /// The row of `change`.
    package init(_ change: NotificationSettingsChange) {
        switch change {
        case .backgroundDelivery: self = .backgroundDelivery
        case .deviceDelivery: self = .deviceDelivery
        case .privacy: self = .privacy
        case .receipts: self = .pane
        case .activity(let key, _): self = .activity(key)
        case .rule(.room(let room, _)): self = .room(room)
        case .rule(.groupRooms): self = .groupRooms
        case .rule(.directChats): self = .directChats
        case .rule(.calls): self = .calls
        case .rule(.invites): self = .invites
        case .rule(.addKeyword), .rule(.removeKeyword): self = .keywords
        case .rule(.disableEverythingOff): self = .everythingOff
        }
    }
}

/// What the notification pane shows.
nonisolated package struct NotificationSettingsState: Sendable, Equatable {
    /// The account's settings as last read.
    package let snapshot: NotificationSettingsSnapshot
    /// The change in flight: its row shows the value asked for, locked, with "Saving…" under it.
    package let pending: NotificationSettingsChange?
    /// What went wrong with the last change.
    package let notice: NotificationSettingsNotice?
    /// The changes made while another was in flight, in the order they were made: each waits its turn and its row shows
    /// the value asked for meanwhile.
    package let waiting: [NotificationSettingsChange]

    /// The pane's state.
    package init(
        snapshot: NotificationSettingsSnapshot, pending: NotificationSettingsChange?, notice: NotificationSettingsNotice?,
        waiting: [NotificationSettingsChange] = []
    ) {
        self.snapshot = snapshot
        self.pending = pending
        self.notice = notice
        self.waiting = waiting
    }

    /// The value the pane shows for a row: the last change asked for it, in flight or waiting, else the snapshot's.
    package func shown<Value>(_ read: Value, _ pick: (NotificationSettingsChange) -> Value?) -> Value {
        ([pending].compactMap { $0 } + waiting).reversed().lazy.compactMap(pick).first ?? read
    }

    /// Whether a change of the row at `place` is in flight or waiting, so its row says "Saving…".
    package func saving(_ place: NotificationNoticePlace) -> Bool {
        ([pending].compactMap { $0 } + waiting).contains { NotificationNoticePlace($0) == place }
    }
}

/// The model of the notification pane (ES 1.8.11, PN 1.12): one change in flight at a time, each ending in `applied`, a
/// typed failure or a timeout, never in a switch that moved without the setting changing; a change made meanwhile waits
/// its turn instead of being dropped (C-74). While a change is in flight or waiting its row shows the value asked for
/// with "Saving…"; once it ends the pane shows the snapshot the app reads back, so a change that did not take effect is
/// visibly not applied.
///
/// ```swift
/// let model = NotificationSettingsModel(snapshot: snapshot, controller: controller)
/// model.apply(.backgroundDelivery(.off))
/// ```
package final class NotificationSettingsModel: StateModel<NotificationSettingsState> {
    /// How long a change may take before the pane says so.
    package static let limit = Duration.seconds(30)

    /// Applies the changes.
    private let controller: any NotificationSettingsControlling
    /// Bounds the change in flight.
    private let runner: AttemptRunner<NotificationSettingsOutcome>
    /// What the account may do: a guest changes only this Mac's preferences (ES 1.4.7, PN 1.3.7).
    private let capabilities: LiveCapabilities
    /// The changes waiting for the change in flight, keyword edits and rows alike, in the order they were made.
    private var waiting: [NotificationSettingsChange] = []

    /// A pane showing `snapshot`, applying changes through `controller`, for an account of `capabilities` (a full
    /// account's unless said otherwise), its change counted in `census` (the account's composition's when the
    /// composition builds it).
    package init(
        snapshot: NotificationSettingsSnapshot, controller: any NotificationSettingsControlling, capabilities: LiveCapabilities = LiveCapabilities(.member),
        time: TimeSource, census: ResourceCensus = .standalone()
    ) {
        self.controller = controller
        self.capabilities = capabilities
        runner = AttemptRunner(time: time, census: census)
        super.init(NotificationSettingsState(snapshot: snapshot, pending: nil, notice: nil))
        settles(on: runner)
    }

    /// The number of tasks still running (tests and diagnostics).
    package var runningTasks: Int {
        runner.runningTasks
    }

    /// How many late results were thrown away as stale (tests and diagnostics).
    package var discardedResults: Int {
        runner.discarded
    }

    /// Shows the newer settings the app read back.
    package func update(_ snapshot: NotificationSettingsSnapshot) {
        move(to: NotificationSettingsState(snapshot: snapshot, pending: state.pending, notice: state.notice, waiting: waiting))
    }

    /// The account action a change is: push-rule choices are the server's rules, receipts are sent to the server, and
    /// the rest are this Mac's own preferences.
    package static func action(of change: NotificationSettingsChange) -> AccountAction {
        switch change {
        case .rule(.room): .setRoomNotificationLevel
        case .rule: .pushRules
        case .receipts: .receiptsAndTyping
        case .deviceDelivery, .privacy, .backgroundDelivery, .activity: .localNotificationSettings
        }
    }

    /// Whether `change` is offered: a row whose change is not is drawn disabled with the reason as help text.
    package func availability(of change: NotificationSettingsChange) -> ActionAvailability {
        capabilities.availability(of: Self.action(of: change))
    }

    /// Whether the account is offered `action` (the rows of one kind share it).
    package func availability(of action: AccountAction) -> ActionAvailability {
        capabilities.availability(of: action)
    }

    /// Applies the keyword field's edits in order (3.24.5): an edit made while another change is in flight waits for it
    /// instead of being dropped, so pasting two keywords or deleting two tokens keeps every edit.
    package func applyKeywords(_ edits: [NotificationSettingChoice]) {
        waiting.append(contentsOf: edits.map { .rule($0) })
        startWaiting()
    }

    /// The number of keyword edits still waiting (tests and diagnostics).
    package var waitingKeywordEdits: Int {
        waiting.filter { NotificationNoticePlace($0) == .keywords }.count
    }

    /// Starts the next waiting change while nothing is in flight; a change the account is not offered ends at once with
    /// its notice, and the next one follows.
    private func startWaiting() {
        while state.pending == nil, !waiting.isEmpty {
            start(waiting.removeFirst())
        }
    }

    /// The action of the current notification button or option, with the pane's enabling.
    package func shortcutAction(_ action: NotificationSettingsShortcut, bannerActions: any BannerActions) -> (() -> Void)? {
        guard state.pending == nil else { return nil }
        let shown = state.snapshot
        let change: NotificationSettingsChange
        switch action {
        case .enableAll:
            guard shown.everythingOff else { return nil }
            change = .rule(.disableEverythingOff)
        case .toggleDevice: change = .deviceDelivery(shown.deviceDelivery == .on ? .off : .on)
        case .toggleBackground: change = .backgroundDelivery(shown.background == .on ? .off : .on)
        case .fixBackground:
            guard case .unavailable(let problem) = shown.agent, let fix = BannerContent.button(for: problem) else { return nil }
            return { bannerActions.perform(fix) }
        case .openSystem:
            return { bannerActions.perform(.openNotificationPermissionSettings) }
        case .privacyFull: change = .privacy(.full)
        case .privacySender: change = .privacy(.senderOnly)
        case .privacyHidden: change = .privacy(.hidden)
        case .allGroupMessages: change = .rule(.groupRooms(.everyMessage))
        case .groupMentions: change = .rule(.groupRooms(.mentionsAndKeywordsOnly))
        case .toggleDirect: change = .rule(.directChats(shown.directChats == .on ? .off : .on))
        case .toggleCalls: change = .rule(.calls(shown.calls == .on ? .off : .on))
        case .toggleInvites: change = .rule(.invites(shown.invites == .on ? .off : .on))
        case .retry:
            guard let retry = state.notice?.retried, availability(of: retry) == .offered else { return nil }
            return { [weak self] in self?.tryAgain() }
        }
        guard availability(of: change) == .offered else { return nil }
        return { [weak self] in self?.apply(change) }
    }

    /// Applies `change`, or, while another is in flight, keeps it waiting its turn in place of an earlier waiting change
    /// of the same row (keyword edits each keep their own turn); a change the account is not offered ends with its notice.
    package func apply(_ change: NotificationSettingsChange) {
        guard state.pending == nil else {
            let place = NotificationNoticePlace(change)
            if place != .keywords {
                waiting.removeAll { NotificationNoticePlace($0) == place }
            }
            waiting.append(change)
            move(to: NotificationSettingsState(snapshot: state.snapshot, pending: state.pending, notice: state.notice, waiting: waiting))
            return
        }
        start(change)
    }

    /// Sends `change`, unless the account is not offered it.
    private func start(_ change: NotificationSettingsChange) {
        guard case .offered = availability(of: change) else {
            move(to: NotificationSettingsState(
                snapshot: state.snapshot, pending: nil, notice: .needsFullAccount(Self.action(of: change)), waiting: waiting))
            return
        }
        move(to: NotificationSettingsState(snapshot: state.snapshot, pending: change, notice: nil, waiting: waiting))
        let controller = controller
        runner.start(limit: Self.limit, operation: { await controller.apply(change) }) { [weak self] end in
            self?.ended(change, end)
        }
    }

    /// Try Again on the pane's notice: applies its change again.
    package func tryAgain() {
        guard let change = state.notice?.retried else {
            return
        }
        apply(change)
    }

    /// Settles the change in flight.
    private func ended(_ change: NotificationSettingsChange, _ end: RunEnd<NotificationSettingsOutcome>) {
        let notice: NotificationSettingsNotice? =
            switch end {
            case .finished(.applied): nil
            case .finished(.failed(let failure)): .failed(change, failure)
            case .timedOut: .timedOut(change)
            }
        move(to: NotificationSettingsState(snapshot: state.snapshot, pending: nil, notice: notice, waiting: waiting))
        startWaiting()
    }
}
