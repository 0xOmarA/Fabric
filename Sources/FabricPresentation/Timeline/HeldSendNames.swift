package import FabricCore
internal import FabricE2EE
package import FabricStore
internal import FabricSync
internal import os

/// Who the trust policy holds a room's sends back for (DESIGN 3.12.2 `blocked(.trustPolicy)`, C69): the room's
/// recipients whose identity changed since the account pinned or verified it, named as the room names them, so the
/// failure line can say "Not sent · Ava Chen has a new device". A verified identity that changed comes first, as the
/// policy's block names those people alone when there are any. The held message's Review Devices… and Send Anyway read
/// the same people, as user IDs, so they act on exactly the people the row names.
///
/// ```swift
/// let names = await HeldSendNames(room: room, account: me, reader: context.reader).current()
/// let people = try await HeldSendNames(room: room, account: me, reader: readers).people()
/// ```
nonisolated package struct HeldSendNames: Sendable {
    /// The room.
    let room: RoomId
    /// The account, never one of the people named.
    let account: UserId
    /// The store's readers.
    let reader: any SnapshotReading

    /// The people holding back the sends of `room` for `account`, read through `reader`.
    package init(room: RoomId, account: UserId, reader: any SnapshotReading) {
        self.room = room
        self.account = account
        self.reader = reader
    }

    /// The names, in the room's member order; empty when no one is held back or the store cannot be read now.
    @concurrent func current() async -> [UserText] {
        let room = room
        let account = account
        do {
            return try await reader.read { snapshot throws(StoreFailure) -> [UserText] in
                try Self.people(holding: room, account: account, in: snapshot).map { user throws(StoreFailure) in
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

    /// The people, as user IDs, in the order `current()` names them; empty when no one is held back.
    @concurrent package func people() async throws(StoreFailure) -> [UserId] {
        let room = room
        let account = account
        return try await reader.read { snapshot throws(StoreFailure) -> [UserId] in
            try Self.people(holding: room, account: account, in: snapshot)
        }.value
    }

    /// The recipients of `room` other than `account` whose identity changed: those whose verified identity changed when
    /// there are any, else those whose pinned identity changed unacknowledged; none while the room's recipients are not
    /// known.
    private static func people(holding room: RoomId, account: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [UserId] {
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
        return verifiedChanged.isEmpty ? unacknowledged : verifiedChanged
    }
}
