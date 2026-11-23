import FabricCore
import Foundation
import Testing

@testable import FabricUI

/// A key export or import shows its spinner and result under Message keys, not above the whole encryption card
/// (C-238); every other action keeps the strip at the top.
@MainActor
struct EncryptionStripPlaceTests {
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
