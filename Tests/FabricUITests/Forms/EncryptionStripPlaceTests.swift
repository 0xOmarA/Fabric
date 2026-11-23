import FabricCore
import Foundation
import Testing

@testable import FabricUI

/// A key export or import shows its spinner and result under Message keys, not above the whole encryption card
/// (C-238); every other action keeps the strip at the top.
@MainActor
struct EncryptionStripPlaceTests {
    /// A refused entry keeps the input-error ink; a failure after the action was accepted, or a success, does not.
    @Test func onlyARefusedEntryIsAnInputError() {
        // Arrange
        let importing = SecurityAction.importKeys(source: URL(filePath: "/exports/keys.txt"), passphrase: Passphrase("paper fox"))

        // Act
        let wrong = EncryptionCard.rejectedInput(.finished(importing, .refused(.recoveryInputWrong)))
        let file = EncryptionCard.rejectedInput(.finished(importing, .failed(.file)))
        let running = EncryptionCard.rejectedInput(.running(importing))

        // Assert
        #expect(wrong)
        #expect(!file && !running)
    }

    /// Running key transfers go under Message keys; idle, confirmation and other actions do not.
    @Test func keyTransfersShowUnderMessageKeys() {
        // Arrange
        let source = URL(filePath: "/exports/fabric-room-keys.txt")
        let importing = SecurityAction.importKeys(source: source, passphrase: Passphrase("paper fox lantern"))
        let exporting = SecurityAction.exportKeys(destination: source, passphrase: Passphrase("paper fox lantern"))

        // Act
        let runningImport = EncryptionCard.stripsInMessageKeys(.running(importing))
        let runningExport = EncryptionCard.stripsInMessageKeys(.running(exporting))
        let backup = EncryptionCard.stripsInMessageKeys(.running(.enableBackup))
        let confirming = EncryptionCard.stripsInMessageKeys(.confirming(.disableBackup))
        let idle = EncryptionCard.stripsInMessageKeys(.idle)

        // Assert
        #expect(runningImport && runningExport)
        #expect(!backup && !confirming && !idle)
    }
}
