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
}
