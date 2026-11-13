import FabricE2EE
import Testing

/// A key export's or import's failure is logged with `String(describing:)` as public (`key export failed: …`, backbone
/// 7.2): the name of the file the user chose is user content and never part of it.
struct KeyFileErrorLogTests {
    /// Export and import failures over a file the user named print their cases and not the name.
    @Test func fileFailuresPrintTheirCasesAndNotTheFilesName() {
        // Arrange
        let name = "Alice's keys 2026.txt"
        let failures: [any Error] = [KeyExportFailure.file(.unwritable(name)), KeyImportFailure.file(.unreadable(name))]

        // Act
        let printed = failures.map { String(describing: $0) }

        // Assert
        #expect(printed == ["file(unwritable)", "file(unreadable)"])
    }
}
