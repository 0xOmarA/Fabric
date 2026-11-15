import FabricCore
import FabricE2EE
import FabricProtocol
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Why each device did not get a sent message's key, as `withheld_share` records it in the transaction that withholds it
/// (module version 8): the reason the menu says, the first message index the device was entitled to, and one row for all
/// the devices of a user whose device list had not arrived, told apart by whether their server failed to answer.
@Suite(.serialized, .scratchDirectory)
struct WithheldShareReasonsTests {
    /// The session.
    static let session = try! MegolmSessionId("c2Vzc2lvbiB3aXRoIHJlYXNvbnM")
    /// The room.
    static let room = try! RoomId("!reasons:example.org")
    /// A user whose server did not answer the device query.
    static let bob = try! UserId("@bob:silent.example")
    /// A user whose device list is still on its way.
    static let carol = try! UserId("@carol:example.org")
    /// A user who publishes no cross-signing identity.
    static let dave = try! UserId("@dave:example.org")

    /// Dave's phone.
    static let phone = try! DeviceId("PHONE")
    /// Dave's tablet.
    static let tablet = try! DeviceId("TABLET")

    /// A row as the test compares it.
    struct Row: Equatable {
        /// The device, "*" for all of a user's devices.
        let device: String
        /// The reason.
        let reason: KeyRefusalReason
        /// The first index.
        let fromIndex: UInt32
        /// From which index it got the key later.
        var readableFrom: UInt32? = nil
    }

    /// The record of the session, by user.
    static func rows(_ store: CryptoStore) async throws -> [UserId: [Row]] {
        try await CryptoStore.read(try store.readers()) { (snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [UserId: [Row]] in
            var rows: [UserId: [Row]] = [:]
            for share in try WithheldShareRecord.devices(of: Self.session, in: snapshot) {
                guard case .interned(let user) = try snapshot.identifier(of: share.user) else {
                    continue
                }
                let device: String =
                    switch share.target {
                    case .device(let id): id.rawValue
                    case .allDevices: "*"
                    }
                rows[user, default: []].append(Row(device: device, reason: share.reason, fromIndex: share.fromIndex, readableFrom: share.readableFrom))
            }
            return rows
        }
    }

    /// Bob's list failed and Carol's has not arrived when the send stops waiting: each gets one row for all devices, Bob's
    /// saying his server did not answer, Carol's that her devices are on their way. Dave publishes no identity, so his
    /// phone is withheld as having no verification, and his tablet, with no encrypted channel, as waiting for one; each
    /// row keeps the index the device was entitled to the key from. Carol's list then arrives and her row goes; Dave's
    /// tablet gets the key late from the index it was owed and its row goes; his phone gets it only from index 6 (allowed
    /// later, from the next message on), so its row stays, readable from 6; Bob's stays.
    @Test func eachRowSaysWhyAndGoesWhenTheKeyCanFollow() async throws {
        // Arrange
        let store = try await CryptoStore.fresh()
        let writer = try await store.writer()
        try await CryptoStore.write(writer) { txn throws(StoreFailure) in
            for user in [Self.bob, Self.carol] {
                _ = try TrackedUserStore.track(user, nid: try txn.intern(user), in: &txn)
            }
            for query in try TrackedUserStore.pendingQueries(limit: 10, in: txn) where query.user == Self.bob {
                try TrackedUserStore.recordFailure(query, in: &txn)
            }
        }

        // Act
        try await CryptoStore.write(writer) { txn throws(StoreFailure) in
            for user in [Self.bob, Self.carol] {
                try DeferredRecipientStore.insert(DeferredRecipient(user: try txn.intern(user), fromIndex: 3), session: Self.session, room: Self.room, in: &txn)
            }
            let dave = try txn.intern(Self.dave)
            try KeyShareStore.insert(
                KeyShareRow(user: dave, device: Self.phone, progress: .withheld(.unverified, notice: .notQueued), fromIndex: 2),
                session: Self.session, room: Self.room, in: &txn)
            try KeyShareStore.insert(
                KeyShareRow(user: dave, device: Self.tablet, progress: .withheldRetrying(notice: .notQueued), fromIndex: 2),
                session: Self.session, room: Self.room, in: &txn)
        }
        let recorded = try await Self.rows(store)
        try await CryptoStore.write(writer) { txn throws(StoreFailure) in
            try DeferredRecipientStore.delete(user: try txn.intern(Self.carol), session: Self.session, room: Self.room, in: &txn)
            try KeyShareStore.update(
                KeyShareRow(user: try txn.intern(Self.dave), device: Self.tablet, progress: .encrypted(batch: IntentID.random()), fromIndex: 2),
                session: Self.session, room: Self.room, in: &txn)
            try KeyShareStore.update(
                KeyShareRow(user: try txn.intern(Self.dave), device: Self.phone, progress: .encrypted(batch: IntentID.random()), fromIndex: 6),
                session: Self.session, room: Self.room, in: &txn)
        }
        let after = try await Self.rows(store)
        await writer.release()

        // Assert
        #expect(recorded[Self.bob] == [Row(device: "*", reason: .serverUnreachable, fromIndex: 3)])
        #expect(recorded[Self.carol] == [Row(device: "*", reason: .deviceListPending, fromIndex: 3)])
        #expect(
            recorded[Self.dave] == [
                Row(device: "PHONE", reason: .ownerHasNoIdentity, fromIndex: 2), Row(device: "TABLET", reason: .noChannelYet, fromIndex: 2),
            ])
        #expect(after[Self.bob] == recorded[Self.bob])
        #expect(after[Self.carol] == nil)
        #expect(after[Self.dave] == [Row(device: "PHONE", reason: .ownerHasNoIdentity, fromIndex: 2, readableFrom: 6)])
    }
}
