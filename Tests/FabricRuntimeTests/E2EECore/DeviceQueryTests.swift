import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import Testing

/// Applying `/keys/query` results (EI 1.14, C64): the dirty-generation guard against overlapping queries,
/// refused key changes and deleted devices.
@Suite(.scratchDirectory)
struct DeviceQueryTests {
    /// The signed device keys of a new device `device` of `user`, decoded as a query response lists them.
    private static func listed(_ user: UserId, _ device: DeviceId) throws -> Decoded<DeviceKeysObject> {
        let account = try DeviceIdentity.generate(for: OwnDevice(user: user, device: device, account: try AccountKey("00000000000000000000000000000000")))
        return Decoded<DeviceKeysObject>.decode(from: try JSONDocument.parse(account.deviceKeys).root)
    }

    /// A result for `user` listing `devices`.
    private static func result(_ user: UserId, _ devices: [DeviceId: Decoded<DeviceKeysObject>]) -> DeviceKeysQueryResult {
        DeviceKeysQueryResult(failedServers: [], devices: [user: devices], masterKeys: [:], selfSigningKeys: [:], userSigningKeys: [:])
    }

    /// A device the server stops listing and later lists again under the same ID with other keys is a new device under a
    /// reused ID (a re-login that keeps its device ID; the owner's report 9): it is stored with its new keys, listed and
    /// with no conflict, so it is a recipient again, as other clients take it; a key change while the device stays listed
    /// is still refused (the test above).
    @Test func aDeviceListedAgainWithNewKeysAfterItWasGoneIsANewDevice() async throws {
        // Arrange
        let unit = try await CoreUnitStore.make()
        let tracker = DeviceTracker(creator: unit.creator)
        let bob = try UserId("@bob:fabric.test")
        let phone = try DeviceId("PHONE")
        let laptop = try DeviceId("LAPTOP")
        let before = try Self.listed(bob, phone)
        let after = try Self.listed(bob, phone)
        let laptopListing = try Self.listed(bob, laptop)
        let answers = [
            Self.result(bob, [phone: before, laptop: laptopListing]), Self.result(bob, [laptop: laptopListing]),
            Self.result(bob, [phone: after, laptop: laptopListing]),
        ]
        try await unit.write { txn throws(StoreFailure) in _ = try tracker.track([bob], in: &txn) }

        // Act
        let summaries = try await unit.write { txn throws(StoreFailure) -> [DeviceQuerySummary] in
            var summaries: [DeviceQuerySummary] = []
            for answer in answers {
                summaries.append(try DeviceQueryApplication.apply(answer, to: try TrackedUserStore.pendingQueries(limit: 10, in: txn), validation: .never, in: &txn))
                _ = try tracker.markDirty([bob], in: &txn)
            }
            return summaries
        }
        let stored = try await unit.read { txn throws(StoreFailure) in
            guard case .interned(let nid) = try txn.lookup(bob) else { return [StoredDevice]() }
            return try DeviceStore.devices(of: nid, in: txn)
        }

        // Assert
        #expect(summaries.map(\.conflicts) == [0, 0, 0])
        #expect(stored.map(\.id) == [laptop, phone])
        #expect(stored.last?.listing == .listed)
        #expect(stored.last?.conflict == KeyConflict.none)
        guard case .valid(let new, _) = after, case .valid(let old, _) = before else {
            Issue.record("a listing did not decode")
            return
        }
        #expect(stored.last?.ed25519.base64 == new.ed25519Key)
        #expect(new.ed25519Key != old.ed25519Key)
    }

    /// A query issued before the user was marked dirty again stores its devices but leaves the list dirty;
    /// the next query, carrying the new generation, makes it fresh. A later listing that presents other keys
    /// for a known device ID keeps the first keys and marks the conflict, and a device no longer listed is
    /// kept as deleted.
    @Test func overlappingQueryLeavesListDirtyAndKeyChangesAreRefused() async throws {
        // Arrange
        let unit = try await CoreUnitStore.make()
        let tracker = DeviceTracker(creator: unit.creator)
        let bob = try UserId("@bob:fabric.test")
        let phone = try DeviceId("PHONE")
        let laptop = try DeviceId("LAPTOP")
        let first = Self.result(bob, [phone: try Self.listed(bob, phone), laptop: try Self.listed(bob, laptop)])
        let substituted = Self.result(bob, [phone: try Self.listed(bob, phone)])
        try await unit.write { txn throws(StoreFailure) in _ = try tracker.track([bob], in: &txn) }
        let issued = try await unit.read { txn throws(StoreFailure) in try TrackedUserStore.pendingQueries(limit: 10, in: txn) }

        // Act
        let summaries = try await unit.write { txn throws(StoreFailure) in
            _ = try tracker.markDirty([bob], in: &txn)
            let overlapped = try DeviceQueryApplication.apply(first, to: issued, validation: .never, in: &txn)
            let reissued = try TrackedUserStore.pendingQueries(limit: 10, in: txn)
            let current = try DeviceQueryApplication.apply(first, to: reissued, validation: .at(ServerInstant(milliseconds: 5)), in: &txn)
            _ = try tracker.markDirty([bob], in: &txn)
            let changed = try DeviceQueryApplication.apply(
                substituted, to: try TrackedUserStore.pendingQueries(limit: 10, in: txn), validation: .never, in: &txn)
            return [overlapped, current, changed]
        }

        // Assert
        #expect(summaries.map(\.stillDirty) == [1, 0, 0])
        #expect(summaries.map(\.fresh) == [0, 1, 1])
        #expect(summaries.map(\.conflicts) == [0, 0, 1])
        let devices = try await unit.read { txn throws(StoreFailure) in
            guard case .interned(let nid) = try txn.lookup(bob) else { return [StoredDevice]() }
            return try DeviceStore.devices(of: nid, in: txn)
        }
        #expect(devices.map(\.id) == [laptop, phone])
        #expect(devices.map(\.listing) == [.deleted, .listed])
        #expect(devices.map(\.conflict) == [.none, .serverChangedKeys])
        guard case .valid(let original, _) = first.devices[bob]?[phone] else {
            Issue.record("the first listing did not decode")
            return
        }
        #expect(devices.last?.ed25519.base64 == original.ed25519Key)
    }

    /// The spec's /keys/query race (end_to_end_encryption.md, "Tracking the device list for a user"): a query issued
    /// at generation G that completes after a query of G+1 already made the list fresh writes nothing, so the device
    /// only the newer list holds is neither marked deleted nor changed, and the list stays fresh at G+1.
    @Test func staleDeviceQueryNeverOverwritesANewerList() async throws {
        // Arrange
        let unit = try await CoreUnitStore.make()
        let tracker = DeviceTracker(creator: unit.creator)
        let bob = try UserId("@bob:fabric.test")
        let phone = try DeviceId("PHONE")
        let laptop = try DeviceId("LAPTOP")
        let older = Self.result(bob, [phone: try Self.listed(bob, phone)])
        let newer = Self.result(bob, [phone: try Self.listed(bob, phone), laptop: try Self.listed(bob, laptop)])
        let issued = try await unit.write { txn throws(StoreFailure) in
            _ = try tracker.track([bob], in: &txn)
            return try TrackedUserStore.pendingQueries(limit: 10, in: txn)
        }
        try await unit.write { txn throws(StoreFailure) in
            _ = try tracker.markDirty([bob], in: &txn)
            let reissued = try TrackedUserStore.pendingQueries(limit: 10, in: txn)
            _ = try DeviceQueryApplication.apply(newer, to: reissued, validation: .at(ServerInstant(milliseconds: 7)), in: &txn)
        }
        let before = try await unit.read { txn throws(StoreFailure) in try Self.state(of: bob, in: txn) }

        // Act
        let summary = try await unit.write { txn throws(StoreFailure) in
            try DeviceQueryApplication.apply(older, to: issued, validation: .at(ServerInstant(milliseconds: 9)), in: &txn)
        }

        // Assert
        let after = try await unit.read { txn throws(StoreFailure) in try Self.state(of: bob, in: txn) }
        #expect(summary.stillDirty == 1)
        #expect(summary.stored == 0)
        #expect(after.devices.map(\.id) == [laptop, phone])
        #expect(after.devices.map(\.listing) == [.listed, .listed])
        #expect(after.devices.map(\.ed25519) == before.devices.map(\.ed25519))
        #expect(after.isFresh)
        #expect(after.tracked?.generation == before.tracked?.generation)
        #expect(after.tracked?.generation != issued.first?.generation)
        #expect(after.tracked?.validation == .at(ServerInstant(milliseconds: 7)))
    }

    /// Bob is tracked and never queried; the loop's query is issued at his generation G, and a `device_lists.changed`
    /// moves him to G+1 while it is in flight. Its answer, listing his phone, is the newest list there is: the phone is
    /// stored and listed, his list still waits for a query at G+1, and a Megolm session whose room key arrived before
    /// the phone was stored (pending sender evidence) now names the phone, so his first message is not shown as from
    /// an unverified device for one more round trip.
    @Test func answerOvertakenByADirtyMarkStillListsANewUsersDevices() async throws {
        // Arrange
        let unit = try await DecryptionUnit.make()
        let tracker = DeviceTracker(creator: unit.creator)
        let bob = try UserId("@bob:fabric.test")
        let phone = try DeviceId("PHONE")
        let secrets = try OlmAccountSecrets.generate()
        let creator = UnitCreator(user: bob, curve: secrets.identityKey.publicKey, ed25519: secrets.signingKey.publicKey)
        let session = try Megolm.newOutbound()
        _ = try await unit.deliver(
            session, creator: creator, provenance: .direct(.pendingDevice(curve25519: creator.curve, claimedEd25519: creator.ed25519)))
        let answer = try PendingEvidenceTests.listing(of: bob, device: phone, secrets: secrets)
        try await PendingEvidenceTests.track(bob, in: unit)
        let issued = try await unit.read { txn throws(StoreFailure) in try TrackedUserStore.pendingQueries(limit: 10, in: txn) }
        try await unit.write { txn throws(StoreFailure) in _ = try tracker.markDirty([bob], in: &txn) }
        let marked = try DirtyGeneration(try #require(issued.first).generation.value + 1)

        // Act
        let summary = try await unit.write { txn throws(StoreFailure) in
            try DeviceQueryApplication.apply(answer, to: issued, validation: .never, in: &txn)
        }

        // Assert
        let after = try await unit.read { txn throws(StoreFailure) in try Self.state(of: bob, in: txn) }
        let pending = try await unit.read { txn throws(StoreFailure) in try TrackedUserStore.pendingQueries(limit: 10, in: txn) }
        #expect(summary.stored == 1)
        #expect(summary.stillDirty == 1)
        #expect(summary.upgradedEvidence == 1)
        #expect(after.devices.map(\.id) == [phone])
        #expect(after.devices.map(\.listing) == [.listed])
        #expect(after.tracked?.generation == marked)
        #expect(!after.isFresh)
        #expect(pending.map(\.user) == [bob])
        #expect(pending.map(\.generation) == [marked])
        #expect(
            try await PendingEvidenceTests.provenance(of: session, in: unit)
                == .direct(.device(phone, curve25519: creator.curve, ed25519: creator.ed25519)))
    }

    /// `user`'s stored devices and tracking row.
    private static func state(of user: UserId, in source: borrowing ReadTransaction) throws(StoreFailure) -> TrackedState {
        guard case .interned(let nid) = try source.lookup(user) else {
            return TrackedState(devices: [], tracked: nil)
        }
        let tracked: TrackedUserRecord? =
            switch try TrackedUserStore.user(nid, in: source) {
            case .found(let record): record
            case .confirmedAbsent: nil
            }
        return TrackedState(devices: try DeviceStore.devices(of: nid, in: source), tracked: tracked)
    }
}

/// One user's stored devices and tracking row.
private struct TrackedState: Sendable {
    /// The devices, by ID.
    let devices: [StoredDevice]
    /// The tracking row, if any.
    let tracked: TrackedUserRecord?

    /// Whether the row says the list is fresh.
    var isFresh: Bool {
        guard case .fresh = tracked?.listState else {
            return false
        }
        return true
    }
}
