package import FabricCore
internal import FabricE2EE
package import FabricStore
internal import FabricSync
internal import os

/// Who the trust policy holds a room's sends back for (DESIGN 3.12.2 `blocked(.trustPolicy)`, C69): the room's
/// recipients whose identity changed since the account pinned or verified it, named as the room names them, so the
/// failure line can say "Not sent · Ava Chen's identity changed". Both tiers are named at once: the people whose verified
/// identity changed first (the policy's block names them alone while there are any), then those whose pinned identity
/// changed unacknowledged, so one Send Anyway can accept everyone the line names and the message goes. The row keeps the
/// people it named (`OutgoingEchoItem.heldPeople`), and Send Anyway accepts exactly those; Review Devices… reads them
/// again, as user IDs, when it is chosen.
///
/// ```swift
/// let reading = await HeldSendNames(room: room, account: me, reader: context.reader).current()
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

    /// The people with their names, in the order the failure line names them; none when no one is held back or the
    /// store cannot be read now.
    @concurrent func current() async -> [HeldPerson] {
        let room = room
        let account = account
        do {
            return try await reader.read { snapshot throws(StoreFailure) -> [HeldPerson] in
                try Self.people(holding: room, account: account, in: snapshot).map { held throws(StoreFailure) in
                    let name: UserText =
                        switch try RoomSummaryRead.memberName(of: held.user, in: room, snapshot: snapshot) {
                        case .named(let name): name
                        case .notNamed: UserText(held.user.rawValue)
                        }
                    return HeldPerson(user: held.user, name: name, verified: held.verified, master: held.master)
                }
            }.value
        } catch {
            Log.ui.error("the people a held message waits for could not be read: \(cases: error)")
            return []
        }
    }

    /// The people, as user IDs, in the order `current()` names them; empty when no one is held back.
    @concurrent package func people() async throws(StoreFailure) -> [UserId] {
        let room = room
        let account = account
        return try await reader.read { snapshot throws(StoreFailure) -> [UserId] in
            try Self.people(holding: room, account: account, in: snapshot).map(\.user)
        }.value
    }

    /// Resolves the first named holder only while this exact transaction and every shown identity still match.
    @concurrent package func reviewTarget(for transaction: TransactionId, shown: [HeldPerson]) async throws(StoreFailure) -> UserId? {
        guard let first = shown.first else { return nil }
        let room = room
        let account = account
        return try await reader.read { snapshot throws(StoreFailure) -> UserId? in
            guard case .found(let record) = try OutgoingRows.record(of: transaction, in: snapshot),
                record.room == room, record.phase == .blocked(.trustPolicy)
            else { return nil }
            let current = try Self.people(holding: room, account: account, in: snapshot)
            guard current.count == shown.count, shown.allSatisfy({ person in
                current.contains { $0.user == person.user && $0.master == person.master }
            }) else { return nil }
            return first.user
        }.value
    }

    /// The recipients of `room` other than `account` whose verified identity changed, in the room's member order.
    /// The list is empty until the room's recipients are known.
    private static func people(holding room: RoomId, account: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> [(user: UserId, verified: Bool, master: [UInt8])]
    {
        guard case .known(let recipients) = try RoomFacts(account: account).recipients(of: room, in: snapshot) else {
            return []
        }
        return try changed(among: recipients.joined + recipients.invited, account: account, in: snapshot)
    }

    /// Users other than `account` whose verified identity changed, with the replacement master key as read.
    static func changed(among users: [UserId], account: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> [(user: UserId, verified: Bool, master: [UInt8])]
    {
        var verifiedChanged: [(user: UserId, verified: Bool, master: [UInt8])] = []
        for user in users where user != account {
            guard case .interned(let nid) = try snapshot.lookup(user), case .found(let pin) = try IdentityPins.pin(of: nid, in: snapshot) else {
                continue
            }
            switch pin.state {
            case .verifiedThenChanged: verifiedChanged.append((user, true, pin.masterKey))
            case .changedUnacknowledged, .pinned, .verified: break
            }
        }
        return verifiedChanged
    }
}
