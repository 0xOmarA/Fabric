import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The record of who a message's key was withheld from (`withheld_share`, encryption store version 7), against tuwunel
/// and nio: it is what a sent message's menu reads to say which people's devices cannot read it, so it must name the
/// device the sharing policy refused, outlive the session's `key_share` rows when the session rotates, and let go of a
/// device that receives the key later. The order of events is forced: each step settles before the next starts.
@Suite(.scratchDirectory)
struct WithheldShareRecordIntegrationTests {
    /// Bob signs his laptop and not his phone. Alice's first message withholds its key from the phone (`m.unverified`)
    /// and the record names the phone; the session then rotates, and the record of the first session still names the
    /// phone though its shares are gone. Bob signs the phone: Alice's next message shares the current session with it
    /// late, from that message on: the phone decrypts it, and the current session's record keeps naming the phone for the
    /// message before (marked readable from the third), while the first session's record keeps it whole (the phone never
    /// got that key).
    @Test
    func theRecordNamesTheRefusedDeviceOutlivesRotationAndKeepsItForMessagesBeforeALateShare() async throws {
        try await EncryptionScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let laptop = try await scenario.nio(bob)
            try await laptop.syncOnce()
            _ = try await laptop.peer.send("ext_ei_xsign_bootstrap", .object(JSONObject()))
            _ = try await laptop.peer.send("ext_ei_xsign_sign_device", ["device_id": .string(bob.deviceID.rawValue)])
            let phoneAccount = try await scenario.secondDevice(of: bob)
            let phone = try await scenario.nio(phoneAccount)
            try await phone.syncOnce()
            let room = try await scenario.encryptedRoom(createdBy: laptop)
            try await scenario.device.settle()
            let device = scenario.device
            let refusedPhone = [RecordedRefusal(device: phoneAccount.deviceID.rawValue, code: WithheldCode.unverified.wireValue, reason: .deviceNotVerified)]

            // Act
            let first = try await device.withEngine { engine in
                try await SendDriver(device: device, engine: engine).send(try .text("before the rotation"), to: room).sent()
            }
            let recordedFirst = try await Self.record(of: first.encrypted.session, in: device.store)
            try await Self.retire(room, in: device.store)
            let second = try await device.withEngine { engine in
                try await SendDriver(device: device, engine: engine).send(try .text("after the rotation"), to: room).sent()
            }
            let sharesOfFirst = try await EncryptionInspection.shares(of: first.encrypted.session, in: device.store)
            let firstAfterRotation = try await Self.record(of: first.encrypted.session, in: device.store)
            let recordedSecond = try await Self.record(of: second.encrypted.session, in: device.store)
            _ = try await laptop.peer.send("ext_ei_xsign_sign_device", ["device_id": .string(phoneAccount.deviceID.rawValue)])
            try await EncryptionInspection.markDirty(bob.userID, device: device)
            try await device.settle()
            let third = try await device.withEngine { engine in
                try await SendDriver(device: device, engine: engine).send(try .text("once the phone is signed"), to: room).sent()
            }
            try await phone.syncOnce()
            let readByPhone = try await phone.waitForMessage(body: "once the phone is signed")
            let secondAfterSigning = try await Self.record(of: second.encrypted.session, in: device.store)
            let firstAfterSigning = try await Self.record(of: first.encrypted.session, in: device.store)
            let secondShare = try await device.store.read { txn throws(StoreFailure) in
                try WithheldShareRecord.devices(of: second.encrypted.session.sessionId, in: txn).first
            }

            // Assert
            await laptop.stop()
            await phone.stop()
            #expect(recordedFirst == refusedPhone)
            #expect(second.encrypted.session.sessionId != first.encrypted.session.sessionId)
            #expect(sharesOfFirst.isEmpty)
            #expect(firstAfterRotation == refusedPhone)
            #expect(recordedSecond == refusedPhone)
            #expect(third.encrypted.session.sessionId == second.encrypted.session.sessionId)
            #expect(try readByPhone.data.decode(Bool.self, at: "decrypted"))
            #expect(
                secondAfterSigning
                    == [
                        RecordedRefusal(
                            device: phoneAccount.deviceID.rawValue, code: WithheldCode.unverified.wireValue, reason: .deviceNotVerified,
                            readableFrom: third.encrypted.index)
                    ])
            #expect(secondShare?.counts(against: MessageIndex(second.encrypted.index)) == true)
            #expect(secondShare?.counts(against: MessageIndex(third.encrypted.index)) == false)
            #expect(firstAfterSigning == refusedPhone)
        }
    }

    /// The devices `session`'s key was withheld from, as the record keeps them.
    static func record(of session: OutboundSessionRef, in store: E2EEStore) async throws -> [RecordedRefusal] {
        try await store.read { txn throws(StoreFailure) in
            try WithheldShareRecord.devices(of: session.sessionId, in: txn).map { share in
                let device: String =
                    switch share.target {
                    case .device(let id): id.rawValue
                    case .allDevices: "*"
                    }
                return RecordedRefusal(device: device, code: share.code.wireValue, reason: share.reason, readableFrom: share.readableFrom)
            }
        }
    }

    /// Marks `room`'s outbound session retiring, as a rotation trigger does; the next send replaces it.
    static func retire(_ room: RoomId, in store: E2EEStore) async throws {
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(RetireOutbound.room, try txn.intern(room), effect: .bookkeeping)
        }
    }
}

/// One device in the record, by ID, with the code its notice carried.
struct RecordedRefusal: Equatable, Sendable {
    /// The device.
    let device: String
    /// The withheld code.
    let code: String
    /// Why, as recorded.
    let reason: KeyRefusalReason
    /// From which index the device got the key later, if it did.
    var readableFrom: UInt32? = nil
}

/// Marks a room's outbound session retiring.
private enum RetireOutbound: StoreStatement {
    /// By room.
    case room

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL: `retirement` 2 is `SessionRetirement.retiring`.
    var sql: StaticString { "UPDATE outbound_megolm SET retirement = 2 WHERE room_nid = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
