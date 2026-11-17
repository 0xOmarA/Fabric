import FabricCore
import FabricCrypto
import FabricProtocol
@testable import FabricE2EE
import FabricStore
import FabricWork
import Testing

/// The per-send log line of key shares (EI 1.18): how many devices get the key and, by reason, how many do not, for the
/// message the send uses, with no user or device named.
struct SendShareTallyTests {
    /// Two devices get the key (one pending, one sent); of the refused, two unverified devices and one without a channel
    /// count against message 4, while a device refused only from message 6 and one that got the key from message 3 do
    /// not; the line names the counts by reason in their order, and no ID.
    @Test func theLineCountsDevicesByReasonForTheSendsMessage() throws {
        // Arrange
        let user = try UserNid(7)
        let rows = [
            KeyShareRow(user: user, device: try DeviceId("A"), progress: .pending, fromIndex: 0),
            KeyShareRow(user: user, device: try DeviceId("B"), progress: .sent(batch: IntentID.random()), fromIndex: 0),
            KeyShareRow(user: user, device: try DeviceId("C"), progress: .withheld(.unverified, notice: .notQueued), fromIndex: 0),
        ]
        let records = [
            WithheldShare(user: user, target: .device(try DeviceId("C")), code: .unverified, fromIndex: 0, reason: .deviceNotVerified),
            WithheldShare(user: user, target: .device(try DeviceId("D")), code: .unverified, fromIndex: 2, reason: .deviceNotVerified),
            WithheldShare(user: user, target: .device(try DeviceId("E")), code: .noOlm, fromIndex: 4, reason: .noChannelYet),
            WithheldShare(user: user, target: .device(try DeviceId("F")), code: .unverified, fromIndex: 6, reason: .deviceNotVerified),
            WithheldShare(user: user, target: .device(try DeviceId("G")), code: .unverified, fromIndex: 0, reason: .ownerNotVerified, readableFrom: 3),
        ]

        // Act
        let line = SendShareTally(rows: rows, records: records, index: MessageIndex(4)).line
        let quiet = SendShareTally(rows: rows, records: [], index: MessageIndex(4)).line

        // Assert
        #expect(line == "2 devices get the key; 3 do not: 2 unverified device, 1 no encrypted channel")
        #expect(quiet == "2 devices get the key; none refused")
    }

    /// Every refusal reason has its own words, and the refusals every device lets in are exactly the unverified ones.
    @Test func everyReasonHasItsWordsAndTheUnverifiedOnesAreTheChoices() {
        // Arrange
        let reasons = KeyRefusalReason.allCases

        // Act
        let words = Set(reasons.map(\.logName))
        let unverified = reasons.filter(\.isUnverified)

        // Assert
        #expect(words.count == reasons.count)
        #expect(unverified == [.recordedBeforeReasons, .deviceNotVerified, .ownerHasNoIdentity, .ownerNotVerified])
    }
}
