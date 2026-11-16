import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// No test reads what the app produced in a way that traps when it is shorter than the test assumed. On 2026-11-15 six
/// test processes ended that way (an index out of range, a table row out of range), each taking every other test of
/// its run with it, losing the issue its wait had already recorded, and leaving a crash report on the Mac. A test reads
/// such a collection through FabricTestScratchTesting's `checked(_:of:_:)` and `checkedRow(_:of:_:)`, or with `.first`,
/// `.last` and `#require`, which fail the test with a sentence instead.
///
/// The walk finds with `grep`, in every Swift file under `Tests` (the lint fixtures excepted), each line that outside a
/// comment holds:
///
/// - `.first!` or `.last!`;
/// - a subscript by a number, or by `….count - n`, of a collection a view, menu or window hands out: `subviews`,
///   `arrangedSubviews`, `items`, `itemArray`, `windows`, `orderedWindows`, `children`, `sublayers`, `tableColumns`,
///   `rows`, `cells`, `accessibilityChildren()` (a line that checks `indices.contains(` itself is left alone);
/// - `NSTableView.view(atColumn:row:makeIfNecessary:)` or `rowView(atRow:makeIfNecessary:)` at a row given as a number,
///   which raise for a row past the table's last.
///
/// The same collections read by a bare name (`rows[3]` of a local copy, `items[0]` of an array handed back) are counted
/// too. There were 115 on 2026-11-16, spread over tests other work was changing that night; the count may only go down
/// (`bareReadsCeiling`), so no new one comes in while the old ones are rewritten.
@Suite(.scratchDirectory)
struct TestReadGuardTests {
    /// This file, which names the patterns it looks for.
    static let ownFile = "Tests/FabricToolingTests/TestReadGuardTests.swift"
    /// The lint's planted sources, which hold force unwraps on purpose.
    static let fixtures = "Tests/FabricToolingTests/Fixtures/"
    /// The reads, as `grep -E` and Swift's `Regex` both read them, with what each one should be instead.
    static let reads: [(pattern: String, instead: String)] = [
        (#"\.(first|last)!"#, "use try #require(….first) or #require(….last)"),
        (
            #"(\.(subviews|arrangedSubviews|items|itemArray|windows|orderedWindows|children|sublayers|tableColumns|rows|cells)|accessibilityChildren\(\)\??)\[([0-9]+|[A-Za-z0-9_.()?! ]*\.count - [0-9]+)\]"#,
            "read it with try checked(n, of: …, \"what it is\")"
        ),
        (
            #"(view\(atColumn: *[^,]+, *row|rowView\(atRow): *[0-9]+ *[,)]"#,
            "give the row as try checkedRow(n, of: table.numberOfRows, \"which table\")"
        ),
    ]

    /// The collections of `reads` read by a bare name rather than as a member.
    static let bareReads: [(pattern: String, instead: String)] = [
        (
            #"(^|[^.A-Za-z0-9_])(subviews|arrangedSubviews|items|itemArray|windows|orderedWindows|children|sublayers|tableColumns|rows|cells)\[([0-9]+|[A-Za-z0-9_.()?! ]*\.count - [0-9]+)\]"#,
            "read it with try checked(n, of: …, \"what it is\")"
        )
    ]

    /// The most reads by a bare name the test targets may hold: the count of 2026-11-16, to be lowered as they go.
    static let bareReadsCeiling = 115

    /// Every read of `kinds` under `root/Tests` that traps on a shorter collection, as `path:line: read: what to do
    /// instead`.
    static func uncheckedReads(under root: URL, of kinds: [(pattern: String, instead: String)] = reads) async throws -> [String] {
        let joined = kinds.map(\.pattern).joined(separator: "|")
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/grep"), arguments: ["-rnE", "--include=*.swift", joined, "Tests"], currentDirectory: root)
        guard result.status <= 1 else {
            throw ToolingError.scratchSetupFailed("grep: \(result.standardError)")
        }
        let patterns = try kinds.map { (try Regex($0.pattern), $0.instead) }
        return result.standardOutput.split(separator: "\n").flatMap { line -> [String] in
            let parts = line.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, String(parts[0]) != ownFile, !parts[0].hasPrefix(fixtures) else {
                return []
            }
            let code = parts[2].components(separatedBy: "//").first ?? ""
            guard !code.contains("indices.contains(") else {
                return []
            }
            return patterns.flatMap { pattern, instead in
                code.matches(of: pattern).map { "\(parts[0]):\(parts[1]): \(code[$0.range]): \(instead)" }
            }
        }
    }

    /// No test in the repository reads a collection the app produced in a way that traps; a failure lists every one found.
    @Test func noTestReadsAViewsRowsInAWayThatTraps() async throws {
        // Arrange
        let root = Tooling.repositoryRoot

        // Act
        let found = try await Self.uncheckedReads(under: root)

        // Assert
        #expect(found.isEmpty, "\(found.count) unchecked reads in the test targets:\n\(found.joined(separator: "\n"))")
    }

    /// Reads by a bare name do not grow past the ceiling; a failure lists every one found.
    @Test func readsByABareNameDoNotGrow() async throws {
        // Arrange
        let root = Tooling.repositoryRoot

        // Act
        let found = try await Self.uncheckedReads(under: root, of: Self.bareReads)

        // Assert
        #expect(found.count <= Self.bareReadsCeiling, "\(found.count) reads by a bare name, above \(Self.bareReadsCeiling):\n\(found.joined(separator: "\n"))")
    }

    /// The walk finds each kind of read in a planted test file, and none of the checked forms beside them, so the
    /// repository's empty answer means it looked.
    @Test func theWalkFindsEachKindOfReadAndNoCheckedOne() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "planted")
        let folder = root.appending(path: "Tests/PlantedTests", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let planted = """
            let a = rows.first!
            let b = menu.items[2].title
            let c = stack.arrangedSubviews[stack.arrangedSubviews.count - 1]
            let d = table.view(atColumn: 0, row: 3, makeIfNecessary: false)
            let e = table.rowView(atRow: 0, makeIfNecessary: true)
            let f = button.accessibilityChildren()?[1]
            let g = try #require(rows.first)
            let h = try checked(2, of: menu.items, "the menu")
            let i = table.view(atColumn: 0, row: try checkedRow(3, of: table.numberOfRows, "the table"), makeIfNecessary: false)
            let j = rows.indices.contains(1) ? rows[1] : nil
            let k = values[0]
            let m = rows[3]
            // let l = menu.items[2]

            """
        try planted.write(to: folder.appending(path: "Planted.swift"), atomically: true, encoding: .utf8)

        // Act
        let found = try await Self.uncheckedReads(under: root)
        let bare = try await Self.uncheckedReads(under: root, of: Self.bareReads)

        // Assert
        #expect(found.map { $0.split(separator: ":").prefix(2).joined(separator: ":") } == (1...6).map { "Tests/PlantedTests/Planted.swift:\($0)" })
        #expect(bare.map { $0.split(separator: ":").prefix(2).joined(separator: ":") } == ["Tests/PlantedTests/Planted.swift:12"], "\(bare)")
        #expect(found.first?.hasSuffix(": .first!: use try #require(….first) or #require(….last)") == true, "\(found)")
    }
}
