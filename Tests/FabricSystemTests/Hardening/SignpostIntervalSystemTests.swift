import FabricCore
@testable import FabricHostKit
import FabricTestScratchTesting
import FabricTestServer
import Foundation
import Testing

// The check reads `SignpostTap`, which exists in debug builds only.
#if DEBUG
/// The logging rules' performance intervals (requirement 8; backbone 7.5): sync processing, database transactions and
/// decryption are begun by the code that does the work and ended, so they show on Instruments' timeline. Read from the
/// in-process `SignpostTap`, which hears every interval whatever `FABRIC_SIGNPOSTS` lets reach the unified log.
/// Timeline layout, image decoding and app launch run in the interface, which the rig has none of; they are begun in
/// `TextLayoutEngine`, `ImageDecoder` and `AppRole.run`.
@Suite(.scratchDirectory)
struct SignpostIntervalSystemTests {
    /// The app signs in, joins bob's encrypted room, receives his message (an Olm-carried room key, then a Megolm
    /// event) and replies (a room key shared over Olm): every interval of sync processing, the store's transaction and
    /// every decryption and key-sharing interval is begun and ended at least once.
    @Test func syncStoreAndDecryptionIntervalsAreBegunAndEndedWhereTheirWorkRuns() async throws {
        let records = try await SignpostTap.listen { tap in
            try await HostRig.with(named: "signposts") { rig in
                // Arrange
                let catchUp = try await CatchUpRig.make(in: rig, role: .app)
                let room = try await RigEncryptedRoom.make(catchUp)

                // Act
                _ = try await catchUp.bob.send(text: "signposted-message", in: room)
                try await catchUp.settlePresented()
                _ = try await catchUp.owner.submitText("signposted-reply", to: room, account: catchUp.account.key)
                try await rig.time.settle()
                _ = try await catchUp.bob.sync()
            }
            return tap.records
        }
        let begun = Set(records.compactMap { record -> SignpostInterval? in
            guard case .began(let interval) = record else { return nil }
            return interval
        })
        let ended = Set(records.compactMap { record -> SignpostInterval? in
            guard case .ended(let interval) = record else { return nil }
            return interval
        })
        let named: Set<SignpostInterval> = [
            .syncRequest, .syncParse, .syncNormalize, .syncPrepare, .syncCommit, .syncSegment, .storeTransaction, .cryptoToDevice,
            .cryptoMegolmBatch, .cryptoOlm, .cryptoKeyShare,
        ]

        // Assert
        #expect(named.subtracting(begun).isEmpty, "never begun: \(named.subtracting(begun).map(\.name))")
        #expect(named.subtracting(ended).isEmpty, "never ended: \(named.subtracting(ended).map(\.name))")
    }
}
#endif
