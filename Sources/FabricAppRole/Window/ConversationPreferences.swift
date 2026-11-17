package import FabricAccount
package import FabricCore
internal import Foundation
internal import Synchronization

/// A conversation's own switches in its details that are settings of this Mac (DESIGN.md 3.13.2): Send Read Receipts,
/// the conversation's override of Settings' "Send read receipts", which also covers typing notifications [D17]; and
/// Show Joins and Leaves, which overrides how the transcript shows membership churn (3.8.2). A switch never turned in a
/// conversation has no value there, and the account's setting decides.
///
/// The switches are read where they act, off the main actor too: the receipt sink picks the receipt type of a read
/// (`InboxReceipts`), the account's composing commands drop the typing notifications of a conversation that sends no
/// receipts, and the session builds each timeline with its conversation's churn.
///
/// ```swift
/// preferences.set(.readReceipts, of: room, account: account, to: false)
/// if preferences.value(.readReceipts, of: room, account: account) == false { sendPrivateReceipt() }
/// ```
nonisolated package final class ConversationPreferences: Sendable {
    /// The defaults key of the switches of the running app.
    private static let defaultsKey = "FabricConversationSwitches"

    /// The values, by `kind|account|room`.
    private let values: Mutex<[String: Bool]>
    /// Keeps the values after each change.
    private let persist: @Sendable ([String: Bool]) -> Void

    /// Switches holding `values`, each change kept through `persist`.
    private init(values: [String: Bool], persist: @escaping @Sendable ([String: Bool]) -> Void) {
        self.values = Mutex(values)
        self.persist = persist
    }

    /// Switches held in memory only, none set: in-process tests and previews.
    package static func memory() -> ConversationPreferences {
        ConversationPreferences(values: [:]) { _ in }
    }

    /// The running app's switches, in its standard user defaults beside the window's other settings.
    package static func standardDefaults() -> ConversationPreferences {
        let stored = UserDefaults.standard.dictionary(forKey: defaultsKey)?.compactMapValues { $0 as? Bool } ?? [:]
        return ConversationPreferences(values: stored) { values in
            UserDefaults.standard.set(values, forKey: defaultsKey)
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
    }

    /// Keeps the switches of the registry's accounts (`stages`, each account's stage) that are signed in or still
    /// signing in, and drops every other account's: an account signed out, signing out, retired or removed from the
    /// registry takes its conversations' switches (whose room IDs name their servers) with it, after its store was wiped.
    package func keep(stages: [AccountKey: AccountStage]) {
        let kept = Set(Self.keptAccounts(stages).map(\.rawValue))
        change { values in
            values = values.filter { key, _ in Self.account(ofKey: key).map(kept.contains) ?? false }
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
