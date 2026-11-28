import FabricAppRole
import FabricCrypto
import FabricE2EE
import FabricUI
import Testing

/// What Settings › Privacy & Security says of a key import's outcome (second audit F9): an import that stopped part-way
/// says why and how many keys it imported before, never "Something went wrong inside Fabric", which hid that some were;
/// an unreadable file that stopped it before any key is the file's failure, as before.
@MainActor
struct KeyImportResultTests {
    /// The file changed, or could no longer be read, after twelve keys were imported: each says so with the twelve; an
    /// unreadable file with nothing imported is the file's failure.
    @Test func anImportThatStoppedPartWaySaysWhatItImported() {
        // Arrange
        var merged = KeyImportCounts()
        merged.imported = 12

        // Act
        let changed = SecurityGateway.result(of: .failed(.fileChanged, mergedBefore: merged))
        let unreadable = SecurityGateway.result(of: .failed(.file(.readFailed), mergedBefore: merged))
        let unreadableAtOnce = SecurityGateway.result(of: .failed(.file(.unreadable), mergedBefore: KeyImportCounts()))
        let sentence = SecurityCopy.result(changed)

        // Assert
        #expect(changed == .failed(.importStopped(.fileChanged, importedBefore: merged)))
        #expect(unreadable == .failed(.importStopped(.fileUnreadable, importedBefore: merged)))
        #expect(unreadableAtOnce == .failed(.file))
        #expect(sentence.contains("12 keys were imported before it stopped"), "\(sentence)")
        #expect(!sentence.contains("inside Fabric"))
    }

    /// A key export the passphrase does not open is refused as a wrong passphrase, and a file that is no key export as
    /// a wrong file, each in its own words, and the import sheet keeps both for another try (C-238: one sentence named
    /// both causes and the sheet closed).
    @Test func aWrongPassphraseAndAWrongFileAreToldApartAndKeepTheSheet() {
        // Arrange
        let nothingMerged = KeyImportCounts()

        // Act
        let passphrase = SecurityGateway.result(of: .failed(.notAnIntactExport(.badMac), mergedBefore: nothingMerged))
        let file = SecurityGateway.result(of: .failed(.notAnIntactExport(.missingHeader), mergedBefore: nothingMerged))

        // Assert
        #expect(passphrase == .refused(.keyPassphraseWrong))
        #expect(file == .refused(.keyFileRejected))
        #expect(SecurityCopy.result(passphrase).contains("passphrase") && !SecurityCopy.result(passphrase).contains(" or "))
        #expect(!SecurityCopy.result(file).contains("passphrase"))
        #expect(SecurityInputSheetView.waitsForTheResult(.importKeys))
        #expect(SecurityInputSheetView.refusesTheEntry(passphrase) && SecurityInputSheetView.refusesTheEntry(file))
    }
}
