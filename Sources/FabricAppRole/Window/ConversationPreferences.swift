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

    /// The key of one switch.
    private static func key(_ setting: ConversationSwitch, room: RoomId, account: AccountKey) -> String {
        "\(setting.rawValue)|\(account.rawValue)|\(room.rawValue)"
    }
}

/// A conversation's switch that is a setting of this Mac.
nonisolated package enum ConversationSwitch: String, Sendable, CaseIterable {
    /// Send Read Receipts: off sends private receipts (`m.read.private`) and no typing notifications.
    case readReceipts
    /// Show Joins and Leaves: off hides the joins, leaves and profile changes that would fold into a run.
    case joinsAndLeaves
}
