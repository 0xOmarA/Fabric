package import FabricCore
package import FabricProtocol
package import FabricSync

/// The people's presence the list's one-to-one rows draw (C29, C34), taken from the account's ephemeral maps once per
/// change: the relay wakes for typing and receipts too, so `take(_:)` says whether any presence state the rows draw
/// changed, and the rows read their people's states from the one snapshot taken, never a snapshot each.
///
/// ```swift
/// var presence = ListPresence()
/// for await _ in relay.changes() where presence.take(relay.snapshot()) { list.presenceChanged() }
/// ```
nonisolated package struct ListPresence: Sendable, Equatable {
    /// Each person's presence state as last taken; a person with no report is absent.
    private var states: [UserId: String?] = [:]

    /// Nobody's presence.
    package init() {}

    /// Takes `maps`' presence and says whether a state the rows draw changed; typing, a receipt or a status message
    /// alone changes nothing.
    package mutating func take(_ maps: EphemeralMaps) -> Bool {
        let next = maps.presence.mapValues(\.state)
        guard next != states else {
            return false
        }
        states = next
        return true
    }

    /// `user`'s presence as last taken: nil when none was ever received.
    package func state(of user: UserId) -> PresenceState? {
        states[user].flatMap { $0 }.map(PresenceState.init(wireValue:))
    }
}
