import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// A device whose listing carries keys beside the two named for it, signed by its own key over all of them, against
/// tuwunel and nio (the owner's report 9, 2026-11-22): other clients ignore the extra keys and send the device the room's
/// keys, so Fabric must too, and the person reads what is sent on it.
@Suite(.scratchDirectory)
struct ListingWithExtraKeysIntegrationTests {
    /// Bob's only device uploads its keys again with an older Ed25519 and Curve25519 key beside its own, before alice's
    /// device first asks for his list; alice sends under the default choice. Bob's device is stored, nothing counts it
    /// as listed wrongly, and it decrypts the message. The store is read before the wait for the message, which has no
    /// deadline: a refused device would get no key, and the test ends there instead of waiting for nothing.
    @Test
    func aDeviceListingExtraKeysBesideItsOwnGetsTheKeyAndReads() async throws {
        try await EncryptionScenario.with(policy: StoredSharingPolicy()) { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let laptop = try await scenario.nio(bob)
            try await laptop.syncOnce()
            let extras: JSONValue = [
                "extra_keys": [
                    "ed25519:OLDLAPTOP": "lEuiRJBit0IG6nUf5pUzWTUEsRVVe/HJkoKuEww9ULI",
                    "curve25519:OLDLAPTOP": "3C5BFWi2Y8MaVvjM8M22DBmh24PmgR0nPvJOIArzgyI",
                ]
            ]
            _ = try await laptop.peer.send("ext_ei_upload_listing_extras", extras)
            let room = try await scenario.encryptedRoom(createdBy: laptop)
            try await scenario.device.settle()
            let device = scenario.device

            // Act
            _ = try await device.withEngine { engine in
                try await SendDriver(device: device, engine: engine).send(try .text("for a device with extra keys"), to: room).sent()
            }
            let stored = try await device.store.read { snapshot throws(StoreFailure) -> (devices: [String], listings: [WrongListing]) in
                guard case .interned(let nid) = try snapshot.lookup(bob.userID) else {
                    return ([], [])
                }
                return (try DeviceStore.devices(of: nid, in: snapshot).map(\.id.rawValue), try WrongListingStore.listings(of: nid, in: snapshot))
            }
            try #require(stored.devices == [bob.deviceID.rawValue], "bob's device is refused: \(stored.listings)")
            try await laptop.syncOnce()
            let read = try await laptop.waitForMessage(body: "for a device with extra keys")

            // Assert
            await laptop.stop()
            #expect(try read.data.decode(Bool.self, at: "decrypted"))
            #expect(stored.devices == [bob.deviceID.rawValue])
            #expect(stored.listings.isEmpty)
        }
    }
}
