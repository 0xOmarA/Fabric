package import FabricCore
package import FabricE2EE
internal import FabricProtocol
package import FabricStore
internal import FabricSync
internal import os

/// Who cannot read a message the account sent, and why (DESIGN 3.12's message menu, C48): the people of the room whose
/// devices this Mac withheld the message's key from (`m.room_key.withheld`, `end_to_end_encryption.md` lines 55 to 65), as
/// `WithheldShareRecord` keeps them past rotation. The message's More actions menu lists them under its delivery row, so
/// the sender learns it without a warning on every send: the row itself stays an ordinary sent message.
///
/// A device that received the key later (its owner signed it, or an Olm session became possible) is not listed, nor, while
/// the conversation's sharing choice is every device (`SharingPolicy.allDevices`), one refused as unverified. The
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
    /// These devices have not got the key yet for want of an encrypted channel (`m.no_olm`: no one-time key, or the claim
    /// did not answer): the key follows by itself once one can be set up.
    case unreachable(Int)
    /// The person's server did not answer when Fabric asked for their devices: the key follows when it answers.
    case serverUnreachable
    /// The person's devices were still on their way from their server when the message went: the key follows when they
    /// arrive.
    case devicesPending
    /// These devices were listed wrongly by the person's server (EI 1.14): Fabric sends them no key under any choice, and
    /// nothing the user does changes it.
    case listedWrongly(Int)
    /// The message was sent from this Mac while it is not verified: people whose apps hide messages from unverified devices
    /// don't see it until this Mac is verified (`end_to_end_encryption.md` lines 68 to 71; the owner's report 9). Carried
    /// by an entry naming the account itself, first in the list.
    case sentFromUnverifiedMac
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
        // With every device in force here, a device refused as unverified is owed the key from the index it was refused
        // (EI 1.18's catch-up): the menu says nothing of it.
        let everyDevice = try SharingPolicyStore.settings(of: room, in: snapshot).effective == .allDevices
        var order: [UserNid] = []
        var records: [UserNid: [WithheldShare]] = [:]
        // A device entitled to the key only from a later message never had this one to miss.
        for share in try WithheldShareRecord.devices(of: decrypted.session, in: snapshot) where share.counts(against: decrypted.index) {
            if records[share.user] == nil {
                order.append(share.user)
            }
            records[share.user, default: []].append(share)
        }
        var people: [UnreadablePerson] = []
        for nid in order {
            guard case .interned(let user) = try snapshot.identifier(of: nid), user != own.user, let shares = records[nid] else {
                continue
            }
            var refusals: [KeyRefusalReason] = []
            for share in shares {
                refusals.append(try Self.reason(of: share, user: user, trust: trust, snapshot: snapshot))
            }
            let name = try ConversationTrustRead.name(of: user, in: room, snapshot: snapshot)
            people += Self.reasons(refusals, everyDevice: everyDevice).map { UnreadablePerson(user: user, name: name, reason: $0) }
        }
        // Sent from this Mac while it is not verified: people whose apps hide messages from unverified devices don't see it.
        // The receivers judge the sending device as it stands, so the menu reads this Mac's trust now.
        if case .ownOutbound = decrypted.provenance,
            try trust.deviceTrust(of: own.user, device: own.device, in: snapshot) == .notCrossSigned
        {
            people.insert(UnreadablePerson(user: own.user, name: UserText(own.user.rawValue), reason: .sentFromUnverifiedMac), at: 0)
        }
        return people
    }

    /// What the menu says of one person's `refusals`: with every device in force (`everyDevice`), nothing of the devices
    /// refused as unverified, whose key the catch-up sends (EI 1.18).
    static func reasons(_ refusals: [KeyRefusalReason], everyDevice: Bool) -> [UnreadableReason] {
        var tally = ReasonTally()
        for reason in refusals where !(everyDevice && reason.isUnverified) {
            tally.count(reason)
        }
        return tally.reasons
    }

    /// Why `share`'s device did not get the key, as the record says; a row of version 7 (no reason recorded) is read from
    /// its code and today's trust, and a device list still on its way when the message went reads as the server not
    /// answering once its queries have failed since.
    static func reason(of share: WithheldShare, user: UserId, trust: TrustReader, snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KeyRefusalReason {
        switch share.reason {
        case .recordedBeforeReasons:
            guard share.code == .unverified, case .device(let device) = share.target else {
                return .noChannelYet
            }
            switch try trust.deviceTrust(of: user, device: device, in: snapshot) {
            case .identitylessDevice: return .ownerHasNoIdentity
            case .verified, .crossSignedUnverifiedUser: return .ownerNotVerified
            case .notCrossSigned, .deleted, .unknown, .keysConflict, .ownerIdentityChanged: return .deviceNotVerified
            }
        case .deviceListPending:
            return try trust.deviceListFailing(of: user, in: snapshot) ? .serverUnreachable : .deviceListPending
        case .deviceNotVerified, .ownerHasNoIdentity, .ownerNotVerified, .noChannelYet, .serverUnreachable, .listedWrongly:
            return share.reason
        }
    }
}

/// One person's reasons, counted: the reasons a person has, in the order the menu names them.
nonisolated struct ReasonTally {
    /// Devices they have not verified.
    var unsigned = 0
    /// Whether their app uses no verification.
    var identityless = false
    /// Whether the account shares only with people it verified, and not them.
    var unverifiedPerson = false
    /// Devices with no encrypted channel yet.
    var unreachable = 0
    /// Whether their server did not answer.
    var serverUnreachable = false
    /// Whether their devices were still on their way.
    var pending = false
    /// Devices their server listed wrongly.
    var listedWrongly = 0

    /// Counts one device's reason.
    mutating func count(_ reason: KeyRefusalReason) {
        switch reason {
        case .deviceNotVerified, .recordedBeforeReasons: unsigned += 1
        case .ownerHasNoIdentity: identityless = true
        case .ownerNotVerified: unverifiedPerson = true
        case .noChannelYet: unreachable += 1
        case .serverUnreachable: serverUnreachable = true
        case .deviceListPending: pending = true
        case .listedWrongly: listedWrongly += 1
        }
    }

    /// The reasons, one each: a person whose server did not answer has no devices Fabric knows to count.
    var reasons: [UnreadableReason] {
        var reasons: [UnreadableReason] = []
        if serverUnreachable {
            reasons.append(.serverUnreachable)
        } else if pending {
            reasons.append(.devicesPending)
        }
        if identityless {
            reasons.append(.noVerification)
        } else if unverifiedPerson {
            reasons.append(.unverifiedPerson)
        } else if unsigned > 0 {
            reasons.append(.unsignedDevices(unsigned))
        }
        if unreachable > 0 {
            reasons.append(.unreachable(unreachable))
        }
        if listedWrongly > 0 {
            reasons.append(.listedWrongly(listedWrongly))
        }
        return reasons
    }
}
