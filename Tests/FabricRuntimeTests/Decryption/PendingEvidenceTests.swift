import FabricCore
import FabricCrypto
@testable import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// The bound of `PendingEvidence` never leaves a session pending for good (EI 1.16 step 4, E4): notes are read by
/// owner, so the notes of a user whose list never arrives cannot fill another user's application, and a note
/// that keeps missing sinks behind newer ones of the same owner.
@Suite(.serialized, .scratchDirectory) struct PendingEvidenceTests {
    /// The per-user bound of the sinking test, small so it needs few sessions.
    static let bound = 16

    /// More notes than one application reads, all of a user whose device list never arrives and all sorting
    /// before the other user's note, leave the other user's session to be upgraded by its list, and stay noted.
    @Test func notesOfANeverListedUserDoNotDelayAnotherUsersUpgrade() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let bob = try UserId("@bob:fabric.test")
        let carol = try UserId("@carol:fabric.test")
        let phone = try DeviceId("PHONE")
        let secrets = try OlmAccountSecrets.generate()
        let creator = UnitCreator(user: bob, curve: secrets.identityKey.publicKey, ed25519: secrets.signingKey.publicKey)
        let session = try Megolm.newOutbound()
        let pending = SenderEvidence.pendingDevice(curve25519: creator.curve, claimedEd25519: creator.ed25519)
        _ = try await unit.deliver(session, creator: creator, provenance: .direct(pending))
        let stale = try (0...PendingEvidence.notesPerApplication).map { index in
            try FabricCore.MegolmSessionId(String(repeating: "+", count: 37) + Self.digits(index))
        }
        let carolNid = try await unit.write { txn throws(StoreFailure) in
            let nid = try txn.intern(carol)
            for id in stale {
                try PendingEvidence.note(id, owner: nid, in: &txn)
            }
            return nid
        }
        let listed = try Self.listing(of: bob, device: phone, secrets: secrets)
        try await Self.track(bob, in: unit)

        // Act
        let summary = try await Self.apply(listed, in: unit)

        // Assert
        #expect(summary.upgradedEvidence == 1)
        #expect(
            try await Self.provenance(of: session, in: unit)
                == .direct(.device(phone, curve25519: creator.curve, ed25519: creator.ed25519)))
        #expect(try await Self.notes(of: carolNid, in: unit) == stale.count)
    }

    /// A user's notes that its list does not resolve (a device deleted before it was ever listed) sink behind a
    /// note of the same user that sorts after all of them, so the next list upgrades that session although the
    /// stale notes alone fill one application's bound.
    @Test func unresolvedNotesSinkBehindANewerSessionOfTheSameUser() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let bob = try UserId("@bob:fabric.test")
        let phone = try DeviceId("PHONE")
        let secrets = try OlmAccountSecrets.generate()
        let creator = UnitCreator(user: bob, curve: secrets.identityKey.publicKey, ed25519: secrets.signingKey.publicKey)
        let deleted = try UnitCreator.of(bob)
        let session = try Self.session(startingWith: "z")
        let stale = try Self.sessions(Self.bound, sortingBefore: session)
        let copies = try stale.map { try PendingCopy.of($0, by: deleted) } + [try PendingCopy.of(session, by: creator)]
        try await Self.deliverPending(copies, in: unit)
        let identity = try UnitCrossSigning.create(for: bob)
        let keys = try identity.deviceKeys(phone, secrets: secrets, crossSigned: false)
        let bobNid = try await unit.write { txn throws(StoreFailure) in
            try identity.install([keys], in: &txn)
            return try txn.intern(bob)
        }

        // Act
        let upgraded = try await unit.write { txn throws(StoreFailure) in
            let first = try PendingEvidence.listsArrived(for: [bobNid: bob], notesPerUser: Self.bound, in: &txn)
            let second = try PendingEvidence.listsArrived(for: [bobNid: bob], notesPerUser: Self.bound, in: &txn)
            return [first, second]
        }

        // Assert
        #expect(upgraded == [0, 1])
        #expect(
            try await Self.provenance(of: session, in: unit)
                == .direct(.device(phone, curve25519: creator.curve, ed25519: creator.ed25519)))
        #expect(try await Self.notes(of: bobNid, in: unit) == stale.count)
    }

    /// `index` as six decimal digits.
    static func digits(_ index: Int) -> String {
        let text = String(index)
        return String(repeating: "0", count: max(0, 6 - text.count)) + text
    }

    /// A new outbound session whose ID starts with `prefix`.
    static func session(startingWith prefix: String) throws -> MegolmOutboundState {
        while true {
            let candidate = try Megolm.newOutbound()
            if candidate.sessionId.value.hasPrefix(prefix) {
                return candidate
            }
        }
    }

    /// `count` new outbound sessions whose IDs sort before `bound`'s.
    static func sessions(_ count: Int, sortingBefore bound: MegolmOutboundState) throws -> [MegolmOutboundState] {
        var found: [MegolmOutboundState] = []
        while found.count < count {
            let candidate = try Megolm.newOutbound()
            if Array(candidate.sessionId.value.utf8).lexicographicallyPrecedes(Array(bound.sessionId.value.utf8)) {
                found.append(candidate)
            }
        }
        return found
    }

    /// Delivers the sessions of `deliveries` in one transaction as direct keys whose device list has not arrived,
    /// each from its own creating device.
    static func deliverPending(_ deliveries: [PendingCopy], in unit: DecryptionUnit) async throws {
        let decryption = unit.decryption
        let room = unit.room
        try await unit.write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            let inbound = try deliveries.map { copy throws(StoreFailure) in
                InboundCopy(
                    state: copy.state, room: roomNid,
                    sender: InboundSender(curve: copy.creator.curve, user: try txn.intern(copy.creator.user), claimedEd25519: copy.creator.ed25519),
                    provenance: .direct(.pendingDevice(curve25519: copy.creator.curve, claimedEd25519: copy.creator.ed25519)),
                    sharedHistory: .notShared)
            }
            _ = try decryption.deliver(inbound, in: &txn)
        }
    }

    /// A `/keys/query` answer listing `device` of `user` with `secrets`.
    static func listing(of user: UserId, device: DeviceId, secrets: OlmAccountSecrets) throws -> DeviceKeysQueryResult {
        let keys = try UnitCrossSigning.create(for: user).deviceKeys(device, secrets: secrets, crossSigned: false)
        return DeviceKeysQueryResult(
            failedServers: [], devices: [user: [device: .valid(keys, keys.received ?? RawJSON(bytes: keys.jsonValue().encoded()))]],
            masterKeys: [:], selfSigningKeys: [:], userSigningKeys: [:])
    }

    /// Starts tracking `user`, so a query for it is pending.
    static func track(_ user: UserId, in unit: DecryptionUnit) async throws {
        let tracker = DeviceTracker(creator: unit.creator)
        try await unit.write { txn throws(StoreFailure) in _ = try tracker.track([user], in: &txn) }
    }

    /// Applies `result` to the pending queries in one transaction.
    static func apply(_ result: DeviceKeysQueryResult, in unit: DecryptionUnit) async throws -> DeviceQuerySummary {
        try await unit.write { txn throws(StoreFailure) in
            try DeviceQueryApplication.apply(result, to: try TrackedUserStore.pendingQueries(limit: 10, in: txn), validation: .never, in: &txn)
        }
    }

    /// How many sessions of `owner` are noted.
    static func notes(of owner: UserNid, in unit: DecryptionUnit) async throws -> Int {
        try await unit.read { snapshot throws(StoreFailure) in
            try JobMarks.next(job: PendingEvidence.job(for: owner), limit: 2 * PendingEvidence.notesPerApplication, in: snapshot).count
        }
    }

    /// The stored provenance of `session`.
    static func provenance(of session: MegolmOutboundState, in unit: DecryptionUnit) async throws -> SessionProvenance? {
        try await unit.read { snapshot throws(StoreFailure) in
            guard case .found(let stored) = try InboundMegolmStore.session(session.sessionId, in: snapshot) else {
                return nil
            }
            return try SessionProvenance(stored: stored.provenance)
        }
    }
}

/// One inbound copy to deliver and the device that created it.
struct PendingCopy: Sendable {
    /// The inbound state.
    let state: MegolmInboundState
    /// The creating device.
    let creator: UnitCreator

    /// Fabric's own inbound copy of `session` from index 0, created by `creator`.
    static func of(_ session: MegolmOutboundState, by creator: UnitCreator) throws -> PendingCopy {
        PendingCopy(
            state: try Megolm.inbound(importing: try Megolm.export(Megolm.inbound(fromOutbound: session), at: MessageIndex(0))), creator: creator)
    }
}
