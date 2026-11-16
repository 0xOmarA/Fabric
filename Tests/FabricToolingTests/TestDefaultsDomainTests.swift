import FabricTestScratchTesting
import Foundation
import Testing

/// No test leaves a defaults domain in the owner's `~/Library/Preferences`. A domain named like
/// `fabric.tests.<UUID>` is written there by `cfprefsd`, and removing it (`removePersistentDomain(forName:)`,
/// `defaults delete`) leaves its empty file behind for good: on 2026-11-15 the folder held 1,393 such files of three
/// tests. So every test that makes a named domain takes its name from `TestScratch.newDefaultsDomain(named:)`, a file
/// path in the test's scratch scope, and every Python test that writes defaults writes a domain of its own folder.
@Suite(.scratchDirectory)
struct TestDefaultsDomainTests {
    /// Every `UserDefaults(suiteName:)` of the tests and the test support takes a domain from
    /// `TestScratch.newDefaultsDomain`, inline or through a name bound to it in the same file. This file, whose samples
    /// name domains on purpose, is left out.
    @Test func everyTestDefaultsDomainLivesInTheTestsScratchScope() throws {
        // Arrange
        let root = Tooling.repositoryRoot
        let sources = try FileManager.default.contentsOfDirectory(
            at: root.appending(path: "Sources", directoryHint: .isDirectory), includingPropertiesForKeys: nil
        ).filter { $0.lastPathComponent.hasPrefix("FabricTest") }
        let files = try ([root.appending(path: "Tests", directoryHint: .isDirectory)] + sources).flatMap { try Self.swiftFiles(under: $0) }
            .filter { $0.lastPathComponent != "TestDefaultsDomainTests.swift" }

        // Act
        let found = try files.flatMap { file in
            try Self.unscopedDomains(in: String(contentsOf: file, encoding: .utf8)).map { "\(file.lastPathComponent): \($0)" }
        }

        // Assert
        #expect(files.count > 100)
        #expect(found == [])
    }

    /// The inspection finds a named domain, inline or through a name, and passes one taken from the scratch scope; so a
    /// test that goes back to a `fabric.tests.<UUID>` domain fails the check above.
    @Test func theInspectionFindsANamedDomain() {
        // Arrange
        let inline = "let defaults = try #require(UserDefaults(suiteName: \"fabric.tests.formatting.\\(UUID().uuidString)\"))"
        let named = "let suite = \"fabric-settings-\\(UUID().uuidString)\"\nlet defaults = try #require(UserDefaults(suiteName: suite))"
        let scoped = "let defaults = try #require(UserDefaults(suiteName: try TestScratch.newDefaultsDomain(named: \"settings\")))"
        let scopedByName = "let domain = try TestScratch.newDefaultsDomain(named: \"tooltip\")\nlet defaults = UserDefaults(suiteName: domain)"

        // Act
        let outcomes = [inline, named, scoped, scopedByName].map { Self.unscopedDomains(in: $0).count }

        // Assert
        #expect(outcomes == [1, 1, 0, 0])
    }

    /// The Python tests of the scripts write defaults only to a domain of their own folder (`self.domain`, a path
    /// under `self.base`), never to a named domain.
    @Test func pythonTestsWriteDefaultsOnlyInTheirOwnFolder() throws {
        // Arrange
        let scripts = Tooling.repositoryRoot.appending(path: "scripts", directoryHint: .isDirectory)
        let walk = try #require(FileManager.default.enumerator(at: scripts, includingPropertiesForKeys: nil))
        let tests = walk.compactMap { $0 as? URL }.filter { $0.pathExtension == "py" && $0.lastPathComponent.hasPrefix("test_") }

        // Act
        var writers: [String] = []
        var unscoped: [String] = []
        for test in tests {
            let text = try String(contentsOf: test, encoding: .utf8)
            let writes = text.components(separatedBy: "\n").filter { line in
                (line.contains("DEFAULTS, \"write\"") || line.contains("/usr/bin/defaults\", \"write\"")) && !line.contains("assert")
            }
            guard !writes.isEmpty else {
                continue
            }
            writers.append(test.lastPathComponent)
            let scoped = text.contains("self.domain = str(self.base / ")
            unscoped += writes.filter { !scoped || !$0.contains("\"write\", self.domain,") }.map { "\(test.lastPathComponent): \($0)" }
        }

        // Assert
        #expect(writers == ["test_kit_defaults.py"])
        #expect(unscoped == [])
    }

    /// The `UserDefaults(suiteName:)` calls of `source` whose domain is not taken from `TestScratch.newDefaultsDomain`.
    static func unscopedDomains(in source: String) -> [String] {
        let marker = "UserDefaults(suiteName: "
        let scopedNames = Set(
            source.components(separatedBy: "\n").compactMap { line -> String? in
                guard line.contains("= try TestScratch.newDefaultsDomain("), let declared = line.components(separatedBy: "let ").last else {
                    return nil
                }
                return declared.components(separatedBy: " =").first?.trimmingCharacters(in: .whitespaces)
            })
        return source.components(separatedBy: "\n").filter { line in
            guard let range = line.range(of: marker) else {
                return false
            }
            let argument = String(line[range.upperBound...])
            if argument.hasPrefix("try TestScratch.newDefaultsDomain(") {
                return false
            }
            let name = argument.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
            return !(argument.dropFirst(name.count).hasPrefix(")") && scopedNames.contains(String(name)))
        }.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// Every Swift file under `folder`.
    private static func swiftFiles(under folder: URL) throws -> [URL] {
        let walk = try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
        return walk.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    }
}
