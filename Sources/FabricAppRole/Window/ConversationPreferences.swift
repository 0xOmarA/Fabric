package import FabricAccount
package import FabricCore
internal import Foundation
internal import Synchronization

/// A conversation's own switches in its details that are settings of this Mac (DESIGN.md 3.13.2): Send Read Receipts,
/// the conversation's override of Settings' "Send read receipts", which also covers typing notifications [D17]; and
/// Show Joins and Leaves, which overrides whether the transcript shows joins, leaves and profile changes (3.8.2,
/// 3.8.8). A switch never turned in a conversation has no value there, and the account's setting decides. It also
/// keeps, per conversation, the devices the composer's line about devices their owners have not verified covered when
/// the person closed it (DESIGN 3.11.8): the line stays closed until a device joins them.
///
/// The switches are read where they act, off the main actor too: the receipt sink picks the receipt type of a read
/// (`InboxReceipts`), the account's composing commands drop the typing notifications of a conversation that sends no
/// receipts, and the session builds each timeline with the activity lines its conversation leaves out.
///
/// ```swift
/// preferences.set(.readReceipts, of: room, account: account, to: false)
/// if preferences.value(.readReceipts, of: room, account: account) == false { sendPrivateReceipt() }
/// ```
nonisolated package final class ConversationPreferences: Sendable {
    /// The defaults key of the switches of the running app.
    private static let defaultsKey = "FabricConversationSwitches"
    /// The defaults key of the closed lines about devices their owners have not verified.
    private static let dismissalsKey = "FabricTrustLineDismissals"
    /// The kind part of a closed line's key.
    private static let dismissalKind = "unverifiedDevicesLine"

    /// The values, by `kind|account|room`.
    private let values: Mutex<[String: Bool]>
    /// Keeps the values after each change.
    private let persist: @Sendable ([String: Bool]) -> Void
    /// The devices each closed line covered ("user|device"), by `unverifiedDevicesLine|account|room`.
    private let dismissals: Mutex<[String: [String]]>
    /// Keeps the closed lines after each change.
    private let persistDismissals: @Sendable ([String: [String]]) -> Void
    /// The accounts whose line about this Mac not being verified was closed in this launch; kept in memory only.
    private let thisMacClosed = Mutex<Set<AccountKey>>([])

    /// Switches holding `values` and closed lines holding `dismissals`, each change kept through `persist` and
    /// `persistDismissals`.
    private init(
        values: [String: Bool], dismissals: [String: [String]], persist: @escaping @Sendable ([String: Bool]) -> Void,
        persistDismissals: @escaping @Sendable ([String: [String]]) -> Void
    ) {
        self.values = Mutex(values)
        self.persist = persist
        self.dismissals = Mutex(dismissals)
        self.persistDismissals = persistDismissals
    }

    /// Switches held in memory only, none set: in-process tests and previews.
    package static func memory() -> ConversationPreferences {
        ConversationPreferences(values: [:], dismissals: [:], persist: { _ in }, persistDismissals: { _ in })
    }

    /// The running app's switches, in its standard user defaults beside the window's other settings.
    package static func standardDefaults() -> ConversationPreferences {
        let stored = UserDefaults.standard.dictionary(forKey: defaultsKey)?.compactMapValues { $0 as? Bool } ?? [:]
        let closed = UserDefaults.standard.dictionary(forKey: dismissalsKey)?.compactMapValues { $0 as? [String] } ?? [:]
        return ConversationPreferences(
            values: stored, dismissals: closed,
            persist: { values in UserDefaults.standard.set(values, forKey: defaultsKey) },
            persistDismissals: { closed in UserDefaults.standard.set(closed, forKey: dismissalsKey) })
    }

    /// The devices ("user|device") the line about devices their owners have not verified covered when the person closed
    /// it in `room` of `account`; empty while it was never closed there.
    package func closedUnverifiedDevices(of room: RoomId, account: AccountKey) -> Set<String> {
        let key = Self.dismissalKey(room: room, account: account)
        return dismissals.withLock { Set($0[key] ?? []) }
    }

    /// Whether the person closed the line about this Mac not being verified in this launch, for `account`.
    package func thisMacLineClosed(account: AccountKey) -> Bool {
        thisMacClosed.withLock { $0.contains(account) }
    }

    /// Records that the person closed the line about this Mac not being verified: it stays closed in every conversation of
    /// `account` until the next launch, and is never written down (the lead's decision of 2026-11-22).
    package func closeThisMacLine(account: AccountKey) {
        thisMacClosed.withLock { _ = $0.insert(account) }
    }

    /// Records that the person closed the line in `room` of `account` while it covered `devices`.
    package func closeUnverifiedDevicesLine(of room: RoomId, account: AccountKey, covering devices: Set<String>) {
        let key = Self.dismissalKey(room: room, account: account)
        let kept = dismissals.withLock { dismissals in
            dismissals[key] = devices.sorted()
            return dismissals
        }
        persistDismissals(kept)
    }

    /// The key of one conversation's closed line.
    private static func dismissalKey(room: RoomId, account: AccountKey) -> String {
        "\(dismissalKind)|\(account.rawValue)|\(room.rawValue)"
    }

    /// Applies `change` to the closed lines and keeps them, unless it changed nothing.
    private func changeDismissals(_ change: (inout [String: [String]]) -> Void) {
        let kept: [String: [String]]? = dismissals.withLock { dismissals in
            let before = dismissals
            change(&dismissals)
            return dismissals == before ? nil : dismissals
        }
        if let kept {
            persistDismissals(kept)
        }
    }

    /// The value `room` of `account` holds for `setting`, nil while it was never turned there.
    package func value(_ setting: ConversationSwitch, of room: RoomId, account: AccountKey) -> Bool? {
        let key = Self.key(setting, room: room, account: account)
        return values.withLock { $0[key] }
    }

    /// Turns `setting` of `room` of `account` to `value`.
    package func set(_ setting: ConversationSwitch, of room: RoomId, account: AccountKey, to value: Bool) {
        let key = Self.key(setting, room: room, account: account)
        let kept = values.withLock { values in
            values[key] = value
            return values
        }
        persist(kept)
    }

    /// The rooms of `account` whose `setting` was turned off on this Mac.
    package func rooms(turnedOff setting: ConversationSwitch, account: AccountKey) -> [RoomId] {
        let prefix = "\(setting.rawValue)|\(account.rawValue)|"
        return values.withLock { values in
            values.compactMap { key, value in
                guard !value, key.hasPrefix(prefix) else {
                    return nil
                }
                return try? RoomId(String(key.dropFirst(prefix.count)))
            }
        }
        .sorted { $0.rawValue < $1.rawValue }
    }

    /// Whether `account`'s Show Joins and Leaves switches were carried into its activity line choices
    /// (`ActivityLinesCarryOver`, DESIGN 3.8.8.6), which happens once per account.
    package func carriedActivityLines(of account: AccountKey) -> Bool {
        values.withLock { $0[Self.carriedKey(account)] } == true
    }

    /// Records that `account`'s switches were carried; the record goes with the account's switches when it signs out.
    package func markActivityLinesCarried(of account: AccountKey) {
        change { $0[Self.carriedKey(account)] = true }
    }

    /// The key of the carry-over's record: the switches' key shape with no room, so `keep(stages:)` drops it with the
    /// account.
    private static func carriedKey(_ account: AccountKey) -> String {
        "activityLinesCarried|\(account.rawValue)|"
    }

    /// Drops every switch of `room` of `account`: the conversation was forgotten, so nothing of it stays on this Mac.
    package func forget(_ room: RoomId, account: AccountKey) {
        let gone = Set(ConversationSwitch.allCases.map { Self.key($0, room: room, account: account) })
        change { values in
            for key in gone {
                values[key] = nil
            }
        }
        let closed = Self.dismissalKey(room: room, account: account)
        changeDismissals { $0[closed] = nil }
    }

    /// Keeps the switches of the registry's accounts (`stages`, each account's stage) that are signed in or still
    /// signing in, and drops every other account's: an account signed out, signing out, retired or removed from the
    /// registry takes its conversations' switches (whose room IDs name their servers) with it, after its store was wiped.
    package func keep(stages: [AccountKey: AccountStage]) {
        let kept = Set(Self.keptAccounts(stages).map(\.rawValue))
        change { values in
            values = values.filter { key, _ in Self.account(ofKey: key).map(kept.contains) ?? false }
        }
        changeDismissals { dismissals in
            dismissals = dismissals.filter { key, _ in Self.account(ofKey: key).map(kept.contains) ?? false }
        }
    }

    /// The accounts of `stages` whose state this Mac keeps outside their stores (their conversations' switches, drafts,
    /// last selection, Settings' tab): those signed in or still signing in.
    package static func keptAccounts(_ stages: [AccountKey: AccountStage]) -> Set<AccountKey> {
        Set(stages.filter { keepsSwitches($0.value) }.keys)
    }

    /// Whether an account at `stage` keeps its conversations' switches.
    private static func keepsSwitches(_ stage: AccountStage) -> Bool {
        switch stage {
        case .active, .softLoggedOut, .creating, .unknown: true
        case .retired, .loggingOut: false
        }
    }

    /// Applies `change` to the values and keeps them, unless it changed nothing.
    private func change(_ change: (inout [String: Bool]) -> Void) {
        let kept: [String: Bool]? = values.withLock { values in
            let before = values
            change(&values)
            return values == before ? nil : values
        }
        if let kept {
            persist(kept)
        }
    }

    /// The key of one switch.
    private static func key(_ setting: ConversationSwitch, room: RoomId, account: AccountKey) -> String {
        "\(setting.rawValue)|\(account.rawValue)|\(room.rawValue)"
    }

    /// The account part of a switch's key.
    private static func account(ofKey key: String) -> String? {
        let parts = key.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
        return parts.count == 3 ? String(parts[1]) : nil
    }
}

/// A conversation's switch that is a setting of this Mac.
nonisolated package enum ConversationSwitch: String, Sendable, CaseIterable {
    /// Send Read Receipts: off sends private receipts (`m.read.private`) and no typing notifications.
    case readReceipts
    /// Show Joins and Leaves: off hides the joins, leaves and profile changes that would fold into a run.
    case joinsAndLeaves
}
