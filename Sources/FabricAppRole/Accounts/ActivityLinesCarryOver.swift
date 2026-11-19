package import FabricAccount
package import FabricCore
package import FabricSync

/// Carries this Mac's old per-conversation Show Joins and Leaves switches into the account's activity line choices,
/// once per account (DESIGN 3.8.8.6, the lead's word of 2026-11-16; the review of 2026-11-17).
///
/// A conversation whose switch was turned off gets Always Hide for the two kinds that switch hid, People joining and
/// leaving and Name and picture changes, unless the conversation's document already sets that kind (a choice made since,
/// here or on another Mac, wins); a switch that was on, or never turned, changes nothing, since every kind shows by
/// default. The person undoes it in the conversation's Activity sheet.
///
/// The record that it ran is written only when the server took every edit it made: an edit refused, or one still
/// waiting when the session ends, leaves the carry-over to run again at the next start (an edit already taken then
/// reads as set and changes nothing), and a refusal is said once (`refusedOnce`). A conversation whose document a
/// newer build wrote is left for a later run, when this build can read the document again. A guest has no account
/// data, so a guest's carry-over records nothing and is marked done; an account whose access this build cannot read (a
/// code a newer build wrote) is neither carried nor marked: it waits for an access it knows.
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
        switch capabilities.access {
        case .member:
            break
        case .guest:
            switches.markActivityLinesCarried(of: account)
            return .carried(rooms: [])
        case .unknown:
            return .notYet
        }
        var carried: [RoomId] = []
        var complete = true
        var refused = false
        var queued: [(room: RoomId, change: QueuedActivityLines)] = []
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
            case .queued(let change): queued.append((room, change))
            case .unchanged: break
            case .refused(.newerVersion): complete = false
            case .refused(.needsFullAccount), .failed: return .notYet
            }
        }
        for (room, change) in queued {
            switch await backend.follow(change) {
            case .accepted: carried.append(room)
            case .failed, .withdrawn:
                complete = false
                refused = true
            case .stoppedWaiting: return .notYet
            }
        }
        guard complete else {
            return refused ? .refused(carried: carried) : .notYet
        }
        switches.markActivityLinesCarried(of: account)
        return .carried(rooms: carried)
    }
}

/// What a carry-over did.
nonisolated package enum ActivityLinesCarryOutcome: Sendable, Equatable {
    /// It ran before for this account; nothing was recorded.
    case alreadyCarried
    /// It ran now and the server took every edit: these conversations got Always Hide.
    case carried(rooms: [RoomId])
    /// The server refused an edit; the ones it took are `carried`, and the carry-over runs again at the next start.
    case refused(carried: [RoomId])
    /// The store could not be read or written, the access is not known, or an edit still waits; it runs again later.
    case notYet
}
