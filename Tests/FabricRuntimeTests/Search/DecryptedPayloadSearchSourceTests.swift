import FabricE2EE
@testable import FabricRuntime
import FabricSearch
import Testing

/// N28F-14: search's view of a message this Mac cannot decrypt follows the transcript's. A damaged message (EI's
/// `invalid`) and one that reuses another message's key (`duplicateIndex`), which the transcript calls "Damaged", are
/// never readable; every other reason may still bring the key, and the message waits.
struct DecryptedPayloadSearchSourceTests {
    /// The two reasons no key fixes are never readable.
    @Test(arguments: [UndecryptableReason.duplicateIndex, .invalid(.badMac), .invalid(.malformedCiphertext), .invalid(.senderMismatch)])
    func aDamagedMessageIsNeverReadable(reason: UndecryptableReason) {
        // Arrange
        let read = DecryptedRead.undecryptable(reason)

        // Act
        let plaintext = DecryptedPayloadSearchSource.plaintext(of: read)

        // Assert
        #expect(plaintext == .neverReadable)
    }

    /// A message whose key may still come waits, as does an event with no record yet.
    @Test(arguments: [DecryptedRead.undecryptable(.keyNotYetReceived), .undecryptable(.sentBeforeThisDevice), .undecryptable(.awaitingBackup), .noRecord])
    func aMessageWhoseKeyMayComeWaits(read: DecryptedRead) {
        // Arrange
        let given = read

        // Act
        let plaintext = DecryptedPayloadSearchSource.plaintext(of: given)

        // Assert
        #expect(plaintext == .waiting)
    }
}
