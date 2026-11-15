package import FabricCore
package import FabricE2EE
internal import FabricProtocol
internal import FabricStore
internal import FabricSync
internal import os

/// Who cannot read a message the account sent, and why (DESIGN 3.12's message menu, C48): the people of the room whose
/// devices this Mac withheld the message's key from (`m.room_key.withheld`, `end_to_end_encryption.md` lines 55 to 65), as
/// `WithheldShareRecord` keeps them past rotation. The message's More actions menu lists them under its delivery row, so
/// the sender learns it without a warning on every send: the row itself stays an ordinary sent message.
///
/// A device that received the key later (its owner signed it, or an Olm session became possible) is not listed. The
/// account's own devices are not listed either: Settings and the health line speak of them.
nonisolated package struct UnreadablePerson: Sendable, Equatable {
    /// The person.
    package let user: UserId
    /// Their name in the room.
    package let name: UserText
    /// Why their devices cannot read it.
    package let reason: UnreadableReason

    /// A person from their parts.
    package init(user: UserId, name: UserText, reason: UnreadableReason) {
        self.user = user
        self.name = name
        self.reason = reason
    }
}

/// Why some of one person's devices cannot read a message.
nonisolated package enum UnreadableReason: Sendable, Equatable {
    /// These devices are ones the person has not verified (cross-signed): the person can verify them from a device they
    /// did verify, and the next message reaches them.
    case unsignedDevices(Int)
    /// The person's app publishes no cross-signing identity, and the account shares keys only with verified devices: the
    /// conversation's details can share with people who don't verify.
    case noVerification
    /// The account shares keys only with people it verified (`verifiedUsersOnly`), and has not verified this person: the
    /// user can verify them.
    case unverifiedPerson
    /// These devices have not got the key yet for want of an encrypted channel (`m.no_olm`, or another code): the key
    /// follows by itself once one can be set up.
    case unreachable(Int)
}

/// Reads who cannot read one of the account's messages, in one snapshot, off the main actor.
nonisolated package struct UnreadableDevicesRead: Sendable {
    /// The room.
    let room: RoomId
    /// This device of the account.
    let own: OwnDevice
    /// The store's readers.
    let reader: any SnapshotReading

    /// A read of `room`'s messages for `own` through `reader`.
    package init(room: RoomId, own: OwnDevice, reader: any SnapshotReading) {
        self.room = room
        self.own = own
        self.reader = reader
    }

    /// The people who cannot read `event`, in the order the key's shares were stored; none when everyone can, when the
    /// event is not an encrypted message this store decrypted, or when the store cannot be read now.
    @concurrent package func people(of event: EventId) async -> [UnreadablePerson] {
        let room = room
        let own = own
        do {
            return try await reader.read { snapshot throws(StoreFailure) -> [UnreadablePerson] in
                try Self.people(of: event, in: room, own: own, snapshot: snapshot)
            }.value
        } catch {
            Log.ui.error("who cannot read a sent message could not be read: \(cases: error)")
            return []
        }
    }

    /// The people who cannot read `event` in `snapshot`.
    static func people(of event: EventId, in room: RoomId, own: OwnDevice, snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [UnreadablePerson] {
        guard case .interned(let reference) = try snapshot.lookup(event), case .decrypted(let decrypted) = try DecryptedPayloadReader().read(reference.nid, in: snapshot)
        else {
            return []
        }
        let trust = TrustReader(device: own)
        var order: [UserNid] = []
        var devices: [UserNid: [WithheldShare]] = [:]
        for share in try WithheldShareRecord.devices(of: decrypted.session, in: snapshot) {
            if devices[share.user] == nil {
                order.append(share.user)
            }
            devices[share.user, default: []].append(share)
        }
        var people: [UnreadablePerson] = []
        for nid in order {
            guard case .interned(let user) = try snapshot.identifier(of: nid), user != own.user, let shares = devices[nid] else {
                continue
            }
            var unsigned = 0
            var identityless = false
            var unverifiedPerson = false
            var unreachable = 0
            for share in shares {
                guard share.code == .unverified else {
                    unreachable += 1
                    continue
                }
                switch try trust.deviceTrust(of: user, device: share.device, in: snapshot) {
                case .identitylessDevice: identityless = true
                case .verified, .crossSignedUnverifiedUser: unverifiedPerson = true
                case .notCrossSigned, .deleted, .unknown, .keysConflict, .ownerIdentityChanged: unsigned += 1
                }
            }
            let name = try ConversationTrustRead.name(of: user, in: room, snapshot: snapshot)
            if identityless {
                people.append(UnreadablePerson(user: user, name: name, reason: .noVerification))
            } else if unverifiedPerson {
                people.append(UnreadablePerson(user: user, name: name, reason: .unverifiedPerson))
            } else if unsigned > 0 {
                people.append(UnreadablePerson(user: user, name: name, reason: .unsignedDevices(unsigned)))
            }
            if unreachable > 0 {
                people.append(UnreadablePerson(user: user, name: name, reason: .unreachable(unreachable)))
            }
        }
        return people
    }
}
