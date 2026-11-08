internal import FabricCore
internal import FabricE2EE
internal import FabricStore
internal import FabricSync
internal import os

/// Who the trust policy holds a room's sends back for (DESIGN 3.12.2 `blocked(.trustPolicy)`, C69): the room's
/// recipients whose identity changed since the account pinned or verified it, named as the room names them, so the
/// failure line can say "Not sent · Ava Chen has a new device". A verified identity that changed comes first, as the
/// policy's block names those people alone when there are any.
///
/// ```swift
/// let names = await HeldSendNames(room: room, account: me, reader: context.reader).current()
/// ```
nonisolated struct HeldSendNames: Sendable {
    /// The room.
    let room: RoomId
    /// The account, never one of the people named.
    let account: UserId
    /// The store's readers.
    let reader: any SnapshotReading

    /// The names, in the room's member order; empty when no one is held back or the store cannot be read now.
    @concurrent func current() async -> [UserText] {
        let room = room
        let account = account
        do {
            return try await reader.read { snapshot throws(StoreFailure) -> [UserText] in
                guard case .known(let recipients) = try RoomFacts(account: account).recipients(of: room, in: snapshot) else {
                    return []
                }
                var verifiedChanged: [UserId] = []
                var unacknowledged: [UserId] = []
                for user in recipients.joined + recipients.invited where user != account {
                    guard case .interned(let nid) = try snapshot.lookup(user), case .found(let pin) = try IdentityPins.pin(of: nid, in: snapshot) else {
                        continue
                    }
                    switch pin.state {
                    case .verifiedThenChanged: verifiedChanged.append(user)
                    case .changedUnacknowledged: unacknowledged.append(user)
                    case .pinned, .verified: break
                    }
                }
                return try (verifiedChanged.isEmpty ? unacknowledged : verifiedChanged).map { user throws(StoreFailure) in
                    switch try RoomSummaryRead.memberName(of: user, in: room, snapshot: snapshot) {
                    case .named(let name): name
                    case .notNamed: UserText(user.rawValue)
                    }
                }
            }.value
        } catch {
            Log.ui.error("the people a held message waits for could not be read: \(String(describing: error), privacy: .public)")
            return []
        }
    }
}
