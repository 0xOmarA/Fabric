import FabricAppRole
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
}
