import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// A colleague signs out of a phone and signs in again under the same device ID, against tuwunel and nio (the owner's
/// report 9, 2026-11-22): the server stops listing the ID and then lists it with the new sign-in's keys. Other clients take
/// that as a new device; Fabric must too, and the new phone must read what alice sends.
@Suite(.scratchDirectory)
struct ReusedDeviceIdIntegrationTests {
    /// Bob's phone reads alice's first message, signs out (the server deletes the device), signs in again as the same
    /// device ID with a new store and new keys; alice's device sees both lists, and her next message reaches the new
    /// phone, which decrypts it. The store is read before the wait for that message, which has no deadline: a phone kept
    /// as the old device would get no key, and the test ends there instead of waiting for nothing.
    @Test
    func aDeviceIdSignedInAgainWithNewKeysGetsTheNextMessage() async throws {
        try await EncryptionScenario.with(policy: StoredSharingPolicy()) { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let laptop = try await scenario.nio(bob)
            try await laptop.syncOnce()
            let phoneID = try DeviceId("REUSEDPHONE")
            let firstLogin = try await Self.signIn(bob, as: phoneID, scenario: scenario)
            let firstPhone = try await scenario.nio(firstLogin)
            try await firstPhone.syncOnce()
            let room = try await scenario.encryptedRoom(createdBy: laptop)
            try await scenario.device.settle()
            let device = scenario.device
            _ = try await device.withEngine { engine in
                try await SendDriver(device: device, engine: engine).send(try .text("to the first phone"), to: room).sent()
            }
            try await firstPhone.syncOnce()
            _ = try await firstPhone.waitForMessage(body: "to the first phone")
            await firstPhone.stop()
            _ = try await scenario.server.request(
                RawAdminRequest(method: .post, path: "/_matrix/client/v3/logout", body: .object(JSONObject())), as: firstLogin
            ).requiring(status: 200..<300, path: "logout")
            try await device.sync()
            try await device.settle()
            let secondLogin = try await Self.signIn(bob, as: phoneID, scenario: scenario)
            let secondPhone = try await scenario.nio(secondLogin)
            try await secondPhone.syncOnce()

            // Act
            try await device.sync()
            try await device.settle()
            _ = try await device.withEngine { engine in
                try await SendDriver(device: device, engine: engine).send(try .text("to the phone signed in again"), to: room).sent()
            }
            let stored = try await device.store.read { snapshot throws(StoreFailure) -> [StoredDevice] in
                guard case .interned(let nid) = try snapshot.lookup(bob.userID) else {
                    return []
                }
                return try DeviceStore.devices(of: nid, in: snapshot).filter { $0.id == phoneID }
            }
            try #require(stored.map(\.conflict) == [.none], "the phone signed in again is kept as the old device: \(stored)")
            try await secondPhone.syncOnce()
            let read = try await secondPhone.waitForMessage(body: "to the phone signed in again")

            // Assert
            await secondPhone.stop()
            await laptop.stop()
            #expect(try read.data.decode(Bool.self, at: "decrypted"))
            #expect(stored.map(\.listing) == [.listed])
        }
    }

    /// Signs `account`'s user in again with its password as the device `device`.
    private static func signIn(_ account: TestAccount, as device: DeviceId, scenario: EncryptionScenario) async throws -> TestAccount {
        let login = try await scenario.server.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/login",
                body: [
                    "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(account.userID.rawValue)],
                    "password": .string(account.password), "device_id": .string(device.rawValue),
                ]),
            as: nil
        ).requiring(status: 200..<300, path: "login").document().root
        return TestAccount(
            userID: account.userID, deviceID: try login.decode(DeviceId.self, at: "device_id"),
            accessToken: try login.decode(String.self, at: "access_token"), password: account.password)
    }
}
