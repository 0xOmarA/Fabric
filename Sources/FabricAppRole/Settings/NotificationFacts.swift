internal import FabricProtocol
package import FabricCore
internal import FabricJSON
package import FabricNotify
package import FabricRuntime
package import FabricStore
internal import FabricSync
package import FabricUI
internal import os

/// What one account's notifications are like (PN 1.10.1, 1.12), read for the notification pane and the quit sheet:
/// the push rules and the ledger's preferences from the account's reader snapshot, the delivery health from the
/// process's health board, the background-delivery preference from the registry and the agent's state from the
/// registrar's board. `EffectiveNotificationState` is computed from them here once, so the pane and the quit sheet name
/// the same state.
///
/// ```swift
/// let facts = NotificationFacts(user: me, account: key, readers: readers, board: environment.board, preferences: prefs, agent: agents)
/// if case .read(let snapshot) = await facts.snapshot() { model.update(snapshot) }
/// ```
nonisolated package struct NotificationFacts: Sendable {
    /// The account's user.
    private let user: UserId
    /// The account.
    private let account: AccountKey
    /// The account's UI reader pool.
    private let readers: ReaderPool
    /// The process's delivery health.
    private let board: HealthBoard
    /// Where the account's delivery health is read: the board's latest reading, or the window's held one.
    private let health: NotificationHealthSource
    /// The background-delivery preference.
    private let preferences: DevicePreferences
    /// The agent registration as last seen.
    private let agent: AgentStatusBoard

    /// The facts of `account` (whose user is `user`) over its `readers`, the process's `board`, `preferences` and `agent`.
    package init(
        user: UserId, account: AccountKey, readers: ReaderPool, board: HealthBoard, preferences: DevicePreferences, agent: AgentStatusBoard,
        health: NotificationHealthSource = .board
    ) {
        self.user = user
        self.account = account
        self.readers = readers
        self.board = board
        self.health = health
        self.preferences = preferences
        self.agent = agent
    }

    /// The notification pane's snapshot now.
    package func snapshot() async -> NotificationFactsReading {
        let stored: StoredNotificationFacts
        do {
            let user = user
            stored = try await readers.read { snapshot throws(StoreFailure) -> StoredNotificationFacts in
                let summary = try NotificationRulesReading.summary(of: user, in: snapshot)
                return StoredNotificationFacts(
                    summary: summary, preferences: try LedgerPreferences.read(in: snapshot), roomRules: try Self.roomRules(summary, user: user, in: snapshot),
                    activity: try ActivityPreferences.sources(in: snapshot))
            }.value
        } catch {
            Log.ui.error("the notification settings could not be read: \(cases: error)")
            return .unreadable(error)
        }
        let (background, backgroundUnread) = await backgroundPreference()
        let agentFacts = agent.agent(preference: background)
        let health: DeliveryHealth =
            switch self.health {
            case .board: await board.health(of: account)
            case .held(let read): await read()
            }
        let summary = stored.summary
        let everythingOff = summary.everythingOff
        let effective = EffectiveNotificationState(
            inputs: NotificationStateInputs(
                masterRule: everythingOff ? .enabled : .disabled, deviceDelivery: stored.preferences.delivery, accountHealth: health,
                background: background, agent: agentFacts.availability))
        return .read(
            NotificationSettingsSnapshot(
                effective: effective, deviceDelivery: stored.preferences.delivery, privacy: stored.preferences.privacy,
                receipts: stored.preferences.receipts, background: background,
                agent: AgentStatusLine(preference: background, registering: agentFacts.registering, availability: agentFacts.availability),
                groupRooms: summary.groupRooms, directChats: summary.directChats, calls: summary.calls, invites: summary.invites,
                keywords: summary.keywords, roomRules: stored.roomRules, everythingOff: everythingOff, backgroundUnread: backgroundUnread,
                activity: stored.activity))
    }

    /// The background-delivery preference: a code a newer build wrote reads as off, as the agent treats it. One that
    /// could not be read is its default (on), marked unread, never off: the pane says it could not read it, and the
    /// helper's problems are judged as for the default instead of hidden.
    private func backgroundPreference() async -> (BackgroundDeliveryPreference, unread: Bool) {
        do throws(StoreFailure) {
            return Self.background(.success(try await preferences.backgroundDelivery()))
        } catch {
            Log.ui.error("the background-delivery preference could not be read: \(cases: error)")
            return Self.background(.failure(error))
        }
    }

    /// The preference the pane shows for `reading`, and whether it could not be read.
    static func background(_ reading: Result<PreferenceReading, StoreFailure>) -> (BackgroundDeliveryPreference, unread: Bool) {
        switch reading {
        case .success(.known(let preference)): (preference, false)
        case .success(.unrecognized): (.off, false)
        case .failure: (.on, true)
        }
    }

    /// The rooms with a setting of their own: a room rule or a mute override, by room, with the room's name.
    private static func roomRules(_ summary: NotificationRuleSummary, user: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> [RoomRuleEntry]
    {
        let facts = RoomFacts(account: user)
        var entries: [RoomRuleEntry] = []
        for rule in summary.rooms {
            let name: UserText? =
                switch try facts.state("m.room.name", of: rule.room, in: snapshot) {
                case .content(let view): (try? view.decode(String.self, at: JSONKey("name"))).map(UserText.init)
                case .absent: nil
                }
            entries.append(RoomRuleEntry(room: rule.room, name: name, setting: rule.setting))
        }
        return entries
    }
}

/// The store's part of the facts, read in one snapshot.
nonisolated private struct StoredNotificationFacts: Sendable {
    /// What the push rules say.
    let summary: NotificationRuleSummary
    /// The ledger's preferences.
    let preferences: NotificationPreferences
    /// The rooms with a setting of their own.
    let roomRules: [RoomRuleEntry]
    let activity: ActivitySources
}

/// The notification facts, or why they could not be read.
nonisolated package enum NotificationFactsReading: Sendable, Equatable {
    /// The snapshot.
    case read(NotificationSettingsSnapshot)
    /// The account's store could not be read.
    case unreadable(StoreFailure)
}

/// Where `NotificationFacts` reads the account's delivery health.
nonisolated package enum NotificationHealthSource: Sendable {
    /// The health board's latest reading: the quit sheet's, which decides on what is true when the user quits.
    case board
    /// The health the window holds (`AccountHealthBanner.heldHealth`, `DeliveryNoticeHold`): the notifications pane's,
    /// which says what the window shows and never a health that came and went.
    case held(@Sendable () async -> DeliveryHealth)
}
