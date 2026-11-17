import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// A device a server lists wrongly (EI 1.14), against tuwunel and nio with the fault proxy: the owner's report, where the
/// server listed under one device ID an object naming another device. Bob has a laptop and a phone, both nio; from the
/// first query alice's device makes, the proxy lists the laptop's own object under the phone's ID, so the phone is never
/// a device Fabric stores.
@Suite(.scratchDirectory)
struct WronglyListedDeviceIntegrationTests {
    /// Alice chooses every device and sends: the laptop decrypts; the phone gets no key and no notice; the store keeps the
    /// phone as listed wrongly with why, the message records it as not reached for that reason, and the conversation's
    /// statement counts it for bob, since nothing the user does changes it.
    @Test
    func aDeviceListedWronglyGetsNoKeyEvenUnderEveryDeviceAndIsCounted() async throws {
        try await EncryptionScenario.with(policy: StoredSharingPolicy()) { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let laptop = try await scenario.nio(bob)
            try await laptop.syncOnce()
            let phoneAccount = try await scenario.secondDevice(of: bob)
            let phone = try await scenario.nio(phoneAccount)
            try await phone.syncOnce()
            let query = try await scenario.server.request(
                RawAdminRequest(method: .post, path: "/_matrix/client/v3/keys/query", body: ["device_keys": .object(JSONObject(members: [JSONObject.Member(key: JSONKey(bob.userID.rawValue), value: .array([]))]))]),
                as: bob
            ).requiring(status: 200..<300, path: "keys/query").document().root
            let laptopObject = try query.member("device_keys").member(JSONKey(bob.userID.rawValue)).member(JSONKey(bob.deviceID.rawValue)).value()
            _ = try await scenario.proxy.addRule(
                ProxyMatch(method: .post, path: "^/_matrix/client/v3/keys/query$"),
                .rewrite([.set(path: "device_keys/\(bob.userID.rawValue)/\(phoneAccount.deviceID.rawValue)", value: laptopObject)]))
            let room = try await scenario.encryptedRoom(createdBy: laptop)
            try await scenario.device.settle()
            try await scenario.device.store.write { txn throws(StoreFailure) in try SharingPolicyStore.setAccount(.allDevices, in: &txn) }
            let device = scenario.device

            // Act
            let sent = try await device.withEngine { engine in
                try await SendDriver(device: device, engine: engine).send(try .text("for every device"), to: room).sent()
            }
            try await laptop.syncOnce()
            let readAtLaptop = try await laptop.waitForMessage(body: "for every device")
            try await phone.syncOnce()
            let toPhone = phone.peer.events(named: "to_device").compactMap { event in
                try? event.data.member("source").decode(String.self, at: "type")
            }
            let session = sent.encrypted.session.sessionId
            let stored = try await device.store.read { snapshot throws(StoreFailure) -> WrongListingRecorded in
                guard case .interned(let nid) = try snapshot.lookup(bob.userID) else {
                    return WrongListingRecorded(listings: [], withheld: [], devices: [])
                }
                let withheld = try WithheldShareRecord.devices(of: session, in: snapshot).map { share -> String in
                    if case .device(let id) = share.target { "\(id.rawValue):\(share.reason)" } else { "*:\(share.reason)" }
                }
                return WrongListingRecorded(
                    listings: try WrongListingStore.listings(of: nid, in: snapshot), withheld: withheld,
                    devices: try DeviceStore.devices(of: nid, in: snapshot).map(\.id.rawValue))
            }
            let statement = try await device.store.read { snapshot throws(StoreFailure) in
                try ConversationTrustRead.statement(of: room, own: device.own, in: snapshot)
            }

            // Assert
            await laptop.stop()
            await phone.stop()
            #expect(try readAtLaptop.data.decode(Bool.self, at: "decrypted"))
            #expect(!toPhone.contains("m.room_key.withheld"))
            #expect(!toPhone.contains("m.room.encrypted"))
            #expect(stored.devices == [bob.deviceID.rawValue])
            #expect(stored.listings == [WrongListing(device: phoneAccount.deviceID.rawValue, refusal: .deviceMismatch)])
            #expect(stored.withheld == ["\(phoneAccount.deviceID.rawValue):listedWrongly"])
            #expect(statement.wronglyListed.map(\.user) == [bob.userID])
            #expect(statement.wronglyListed.map(\.devices) == [1])
            #expect(statement.unsigned.isEmpty)
        }
    }
}

/// What alice's store holds after the send.
private struct WrongListingRecorded: Sendable {
    /// Bob's devices listed wrongly.
    let listings: [WrongListing]
    /// The session's withheld records, as `device:reason`.
    let withheld: [String]
    /// Bob's stored devices.
    let devices: [String]
}
