import FabricCore
import FabricE2EE
import Foundation
import Testing

/// A key export's or import's failure is logged as `key export failed: \(cases: error)` (`ExportKeysJob`,
/// `ImportKeysJob`): the name of the file the person chose is user content and never part of the line, neither in what
/// the unified log shows in clear nor among its private values, which a Mac set to keep private data writes out.
struct KeyFileErrorLogTests {
    /// Export and import failures over a file the person named, made by the real writer and reader on a path that
    /// cannot be created or opened, render through the log facade's `\(cases:)` without the name, in full and in public.
    @Test func fileFailuresLogTheirCasesAndNeverTheFilesName() throws {
        // Arrange
        let name = "Alice's keys 2026.txt"
        let missing = URL(filePath: "/nonexistent-\(UUID().uuidString)/\(name)")
        var failures: [any Error] = []

        // Act
        do {
            _ = try KeyFileWriter(creating: missing)
        } catch {
            failures.append(KeyExportFailure.file(error))
        }
        do {
            _ = try KeyFileReader(opening: missing, pieceBytes: 16)
        } catch {
            failures.append(KeyImportFailure.file(error))
        }
        let full = failures.map { LogCases.fullText(of: $0) }
        let shown = failures.map { LogCases.publicText(of: $0) }

        // Assert
        #expect(failures.count == 2)
        #expect(full == ["file(unwritable)", "file(unreadable)"])
        #expect(shown == full)
        #expect((full + shown).allSatisfy { !$0.contains("Alice") && !$0.contains(".txt") })
    }
}
