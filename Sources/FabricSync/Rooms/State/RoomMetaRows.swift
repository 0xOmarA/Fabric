internal import FabricCore
internal import FabricStore

// The decoded rows of the metadata, encryption and invite statements (`RoomMetaStatements.swift`).

/// The columns of `room_meta` the membership machine reads.
struct RoomMetaRow: Sendable, SQLRowDecodable {
    /// The decoded metadata.
    let meta: RoomMeta

    /// Decodes the row; a coverage whose reason column disagrees with its code is `corruptRow(.outOfRange)`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let ownMembership = try row.code(OwnMembership.self, 0)
        let rawMembershipEpoch = try row.int64(1)
        let rawRoomEpoch = try row.int64(2)
        let membershipEpoch: MembershipEpoch
        let roomEpoch: RoomEpoch
        do {
            membershipEpoch = try MembershipEpoch(rawMembershipEpoch)
        } catch {
            throw row.failure(1, .outOfRange)
        }
        do {
            roomEpoch = try RoomEpoch(rawRoomEpoch)
        } catch {
            throw row.failure(2, .outOfRange)
        }
        let live = try LiveEnd.decode(row, state: 3, epoch: 4)
        let stateCoverage = try RoomStateCoverage.decode(row, code: 5, reason: 6, commit: 7)
        let memberCoverage = try MemberCompleteness.decode(row, code: 8, commit: 9, reason: 10)
        meta = RoomMeta(
            ownMembership: ownMembership, membershipEpoch: membershipEpoch, roomEpoch: roomEpoch, live: live,
            stateCoverage: stateCoverage, memberCoverage: memberCoverage)
    }
}

/// The columns of `room_encryption`.
struct EncryptionRow: Sendable, SQLRowDecodable {
    /// The state code.
    let state: RoomEncryptionState
    /// The evidence code.
    let evidence: EncryptionEvidence
    /// The commit that recorded it.
    let commit: CommitSeq
    /// The algorithm text, present iff encrypted.
    let algorithm: String?
    /// The settings event, present iff encrypted.
    let settingsEvent: EventNid?
    /// The downgrade code.
    let downgrade: DowngradeObservation
    /// The rotation limits captured when the room became encrypted; both `specDefault` for other states.
    let rotation: MegolmRotation

    /// Decodes the eight columns.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        state = try row.code(RoomEncryptionState.self, 0)
        evidence = try row.code(EncryptionEvidence.self, 1)
        commit = try StoredCommit.decode(row, 2)
        algorithm = try row.optionalText(3)
        settingsEvent = try row.optionalInt64(4).map { raw throws(StoreFailure) in
            do {
                return try EventNid(raw)
            } catch {
                throw row.failure(4, .outOfRange)
            }
        }
        downgrade = try row.code(DowngradeObservation.self, 5)
        rotation = MegolmRotation(period: RotationSetting(try row.optionalInt64(6)), messages: RotationSetting(try row.optionalInt64(7)))
    }
}

/// The inviter column of `room_invite`.
struct InviterRow: Sendable, SQLRowDecodable {
    /// The inviter, present iff the stripped state named one.
    let inviter: UserId?

    /// Decodes the user ID; stored text that is no longer a user ID is `corruptRow(.outOfRange)`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        inviter = try row.optionalText(0).map { text throws(StoreFailure) in
            do {
                return try UserId(text)
            } catch {
                throw row.failure(0, .outOfRange)
            }
        }
    }
}
