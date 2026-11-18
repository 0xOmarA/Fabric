import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// A send while a server lists one of bob's devices wrongly (EI 1.14): with every device chosen, his phone, listed rightly,
/// gets the key, which vodozemac reads; the wrongly listed ID gets no key and no notice, and the session's record names it
/// as listed wrongly from the first message it missed, which later messages keep.
@Suite(.scratchDirectory)
struct WronglyListedSharingTests {
    /// The room.
    static let room = try! RoomId("!wrong:fabric.test")
    /// The recipient.
    static let bob = try! UserId("@bob:fabric.test")
    /// Bob's phone, listed rightly.
    static let phone = try! DeviceId("BOBPHONE")

    /// Two messages go, the second after one more message: the record keeps index 0 for ODD.
    @Test func everyDeviceSendsNothingToAWronglyListedDeviceAndTheMessageNamesIt() async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let unit = try await EncryptionUnit.create(room: Self.room, members: [Self.bob], policy: FixedSharingPolicy(.allDevices))
            try await unit.addDeviceWithSession(Self.phone, of: Self.bob)
            try await unit.markListsFresh([Self.bob])
            try await unit.core.write { txn throws(StoreFailure) in
                try WrongListingStore.replace(
                    [WrongListing(device: "ODD", refusal: .deviceMismatch)], of: Self.bob, nid: try txn.intern(Self.bob), in: &txn)
            }

            // Act
            let session = try await unit.preparedSession(Self.room, send: IntentID.random())
            _ = try await unit.encrypt(try .text("one"), in: Self.room, with: session)
            let again = try await unit.preparedSession(Self.room, send: IntentID.random())
            let payloads = try await unit.toDevicePayloads()
            let records = try await unit.core.read { txn throws(StoreFailure) in try WithheldShareRecord.devices(of: session.sessionId, in: txn) }

            // Assert
            #expect(again == session)
            #expect(try await unit.shareStates(of: session) == [Self.phone.rawValue: 2])
            #expect(payloads.compactMap(\.message.plaintextTargets).isEmpty)
            let keys = payloads.compactMap(\.message.roomKey)
            #expect(keys.count == 1)
            let inbound = try await oracle.send("inbound_group_new", ["session_key": .string(keys.first ?? "")])
            #expect(try inbound.decode(Bool.self, at: "accepted"))
            #expect(records.map(\.target) == [.device(try DeviceId("ODD"))])
            #expect(records.map(\.reason) == [.listedWrongly])
            #expect(records.map(\.fromIndex) == [0])
        }
    }
}
