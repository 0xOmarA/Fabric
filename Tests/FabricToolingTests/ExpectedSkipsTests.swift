import Foundation
import Testing

/// scripts/expected-skips.txt: the tests a check may skip, each with the reason it does not run there. scripts/test.sh
/// fails a run that skips any other test (scripts/test-report.py `--expected-skips`), so the list is what the checks
/// leave unproven; every entry must still name a test, or a renamed test would leave a stale entry that allows nothing
/// and hides that the old name is gone.
@Suite
struct ExpectedSkipsTests {
    /// Every entry names a test function that exists in its target's folder: a type of the entry's suite name holding a
    /// function of the entry's name, and no entry lacks its reason.
    @Test func everyEntryNamesAnExistingTestWithItsReason() throws {
        // Arrange
        let allowed = try ExpectedSkips.read()

        // Act
        var tests: [String: Set<String>] = [:]
        let missing = try allowed.keys.sorted().filter { try !ExpectedSkips.exists($0, in: &tests) }
        let unexplained = allowed.filter { $0.value.trimmingCharacters(in: .whitespaces).isEmpty }.map(\.key)

        // Assert
        #expect(allowed.count > 0)
        #expect(missing.isEmpty, "\(missing)")
        #expect(unexplained.isEmpty, "\(unexplained)")
    }

    /// The existence check finds a real test and refuses a made-up one in the same suite, so an empty `missing` above
    /// means something.
    @Test func existenceCheckTellsARealTestFromAMadeUpOne() throws {
        // Arrange
        let real = "FabricToolingTests.ExpectedSkipsTests/everyEntryNamesAnExistingTestWithItsReason()"
        let madeUp = "FabricToolingTests.ExpectedSkipsTests/noSuchTest()"

        // Act
        let found = try ExpectedSkips.exists(real)
        let invented = try ExpectedSkips.exists(madeUp)

        // Assert
        #expect(found)
        #expect(!invented)
    }
}

/// The allow-list, read as scripts/test-report.py reads it.
enum ExpectedSkips {
    /// The entries: test ID without location, and its reason.
    static func read() throws -> [String: String] {
        let text = try String(contentsOf: Tooling.script("expected-skips.txt"), encoding: .utf8)
        var entries: [String: String] = [:]
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) where !line.hasPrefix("#") {
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            entries[parts[0]] = parts.count == 2 ? parts[1] : ""
        }
        return entries
    }

    /// Whether `id` (`Module.Suite/name(labels:)`) names a function `name` declared in a type `Suite` of the module's
    /// test folder (`Tests/<Module>`; the platform checks' is `Tests/Platform`). `tests` keeps each folder's tests once
    /// read, so a list of many entries reads each folder once.
    static func exists(_ id: String, in tests: inout [String: Set<String>]) throws -> Bool {
        guard let slash = id.firstIndex(of: "/"), let dot = id[..<slash].firstIndex(of: ".") else {
            return false
        }
        let module = String(id[..<dot])
        let suite = String(id[id.index(after: dot)..<slash])
        let name = String(id[id.index(after: slash)...].prefix { $0 != "(" })
        let folder = module == "FabricPlatformChecks" ? "Tests/Platform" : "Tests/\(module)"
        if tests[folder] == nil {
            // Only files that declare a test are parsed.
            tests[folder] = Set(
                try ScreenRuleSource.swiftFiles(under: folder).filter { $0.text.contains("@Test") }.flatMap { file in
                    SwiftDeclarations(file.text).functions.filter(\.isTest).map { "\(SwiftDeclarations.lastComponent($0.type) ?? "")/\($0.name)" }
                })
        }
        return tests[folder]?.contains("\(suite)/\(name)") == true
    }

    /// `exists(_:in:)` with a cache of its own.
    static func exists(_ id: String) throws -> Bool {
        var tests: [String: Set<String>] = [:]
        return try exists(id, in: &tests)
    }
}
