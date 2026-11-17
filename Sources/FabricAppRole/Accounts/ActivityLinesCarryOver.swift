package import FabricAccount
package import FabricCore
package import FabricSync

/// Carries this Mac's old per-conversation Show Joins and Leaves switches into the account's activity line choices,
/// once per account (DESIGN 3.8.8.6, the lead's word of 2026-11-16).
///
/// A conversation whose switch was turned off gets Always Hide for the two kinds that switch hid, People joining and
/// leaving and Name and picture changes, unless the conversation's document already sets that kind (a choice made since,
/// here or on another Mac, wins); a switch that was on, or never turned, changes nothing, since every kind shows by
/// default. The person undoes it in the conversation's Activity sheet. The record that the carry-over ran is kept
/// beside the switches and goes with them when the account signs out; it is written only once every conversation's
/// edit was recorded, so a carry-over the store could not take runs again at the next launch. A guest has no account
/// data, so a guest's carry-over records nothing and is marked done.
///
/// The switches themselves stay until the message list reads the new choices (DESIGN 3.8.8, the list's step), so the
/// list shows what it showed before.
///
/// ```swift
/// let outcome = await ActivityLinesCarryOver.run(for: account, switches: conversations, backend: surface.activityLines, capabilities: capabilities)
/// ```
nonisolated package enum ActivityLinesCarryOver {
    /// The kinds the old switch hid.
    package static let kinds: [ActivityLineKind] = [.joinsAndLeaves, .profileChanges]

    /// Runs the carry-over of `account`'s `switches` through `backend`, as an account of `capabilities`.
    package static func run(
        for account: AccountKey, switches: ConversationPreferences, backend: ActivityLinesBackend, capabilities: AccountCapabilities
    ) async -> ActivityLinesCarryOutcome {
        guard !switches.carriedActivityLines(of: account) else {
            return .alreadyCarried
        }
        guard capabilities.availability(of: .chooseActivityLines) == .offered else {
            switches.markActivityLinesCarried(of: account)
            return .carried(rooms: [])
        }
        var carried: [RoomId] = []
        for room in switches.rooms(turnedOff: .joinsAndLeaves, account: account) {
            let read: ConversationChoices
            do {
                read = try await backend.conversation(room)
            } catch {
                return .notYet
            }
            let missing = kinds.filter { read.conversation.overrides[$0] == nil }
            let changes = Dictionary(uniqueKeysWithValues: missing.map { ($0, ActivityLineOverride?.some(.alwaysHide)) })
            switch await backend.set(changes, in: room, capabilities: capabilities) {
            case .queued(let change):
                backend.leave(change)
                carried.append(room)
            case .unchanged, .refused(.newerVersion): break
            case .refused(.needsFullAccount), .failed: return .notYet
            }
        }
        switches.markActivityLinesCarried(of: account)
        return .carried(rooms: carried)
    }
}

/// What a carry-over did.
nonisolated package enum ActivityLinesCarryOutcome: Sendable, Equatable {
    /// It ran before for this account; nothing was recorded.
    case alreadyCarried
    /// It ran now: these conversations got Always Hide recorded.
    case carried(rooms: [RoomId])
    /// The store could not be read or written; it runs again at the next launch.
    case notYet
}
