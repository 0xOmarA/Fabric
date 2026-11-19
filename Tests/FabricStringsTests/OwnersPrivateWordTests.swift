import Foundation
import Testing

/// The owner's private name for the lines no person wrote in a conversation is his word with the team, never the app's
/// (his instruction of 2026-11-16; DESIGN 3.8.8): no string a person reads, no accessibility label, no account data type,
/// no tool field and no log line uses it. The app's words are "activity lines" and each kind's own name.
struct OwnersPrivateWordTests {
    /// The word, spelled from its parts so this file does not hold it.
    static let word = "clut" + "ter"

    /// No key, value or comment of the base strings, and no file of the app's sources (its strings, labels, account data
    /// types, tool fields and log lines) or of its documents, holds the word in any case; the scan reads every such file,
    /// so a new one that uses the word fails here.
    @Test func noStringSourceOrDocumentUsesTheOwnersPrivateWord() throws {
        // Arrange
        let root = StringsFixtures.repositoryRoot
        let folders = ["Localization", "Sources", "docs"].map { root.appending(path: $0, directoryHint: .isDirectory) }
        let suffixes = [".strings", ".stringsdict", ".swift", ".md"]

        // Act
        var scanned = 0
        var holding: [String] = []
        for folder in folders {
            let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])?.compactMap { $0 as? URL } ?? []
            for file in files where suffixes.contains(where: file.lastPathComponent.hasSuffix) {
                guard let text = try? String(contentsOf: file, encoding: .utf8) else {
                    continue
                }
                scanned += 1
                if text.range(of: Self.word, options: .caseInsensitive) != nil {
                    holding.append(String(file.path().dropFirst(root.path().count)))
                }
            }
        }

        // Assert
        #expect(scanned > 500, "the scan read \(scanned) files")
        #expect(holding.isEmpty, "files holding the owner's private word: \(holding)")
    }
}
