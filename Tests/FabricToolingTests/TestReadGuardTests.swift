import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// No test reads what the app produced in a way that traps when it is shorter than the test assumed, and no test crashes
/// a child into a crash report (`crashSignals`). On 2026-11-15 six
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
///   `rows`, `cells`, `accessibilityChildren()` (a line that checks `indices.contains(` itself is left alone, and so is a
///   subscript read as an optional, `rows[7]?`, a dictionary's);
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
                // A subscript read as an optional (`rows[7]?`) is a dictionary's, which answers nil and never traps.
                code.matches(of: pattern).filter { code[$0.range.upperBound...].first != "?" }
                    .map { "\(parts[0]):\(parts[1]): \(code[$0.range]): \(instead)" }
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

    /// What ends a child in a way that makes macOS write a crash report on the owner's Mac, as `grep -E` and `Regex` read it:
    /// SIGABRT, SIGSEGV, SIGBUS, SIGILL or SIGTRAP sent by name or number (`kill -ABRT`, `kill -s SEGV`, `kill(pid,
    /// SIGBUS)`, `raise(SIGILL)`, Python's `signal.SIGTRAP`), and `abort()`, `os.abort()`, `__builtin_trap()` and
    /// `fatalError(`. On 2026-11-16 a test's `sh -c "kill -ABRT $$"` left 18 `bash-…ips` reports there. A death by a
    /// signal is shown with SIGTERM or SIGKILL, or a crash with an exit status, none of which writes a report.
    static let crashSignals =
        #"kill +-(s +)?(SIG)?(ABRT|SEGV|BUS|ILL|TRAP|6|11|10|4|5)\b|\b(kill|raise|pthread_kill|killpg)\([^)]*\bSIG(ABRT|SEGV|BUS|ILL|TRAP)\b|signal\.SIG(ABRT|SEGV|BUS|ILL|TRAP)\b|\bos\.abort\(|(^|[^A-Za-z_.])abort\(\)|__builtin_trap\(|\bfatalError\("#

    /// The call that installs the project's crash-file handler (`Sources/FabricCrashFile`), under which a child may crash
    /// on purpose: the handler writes the crash file and exits, and macOS writes no report.
    static let crashFileHandler = "fabric_crash_file_install("

    /// Every line under `root`'s `Tests` and the runners' Python tests (`scripts/**/test_*.py`) that ends a child with a
    /// signal that writes a crash report, outside a file that installs the crash-file handler, as `path:line: text`.
    static func crashingChildren(under root: URL) async throws -> [String] {
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/grep"),
            arguments: ["-rnE", "--include=*.swift", "--include=*.py", "--include=*.sh", "--include=*.m", "--include=*.c", crashSignals, "Tests", "scripts"],
            currentDirectory: root)
        guard result.status <= 1 else {
            throw ToolingError.scratchSetupFailed("grep: \(result.standardError)")
        }
        let pattern = try Regex(crashSignals)
        return try result.standardOutput.split(separator: "\n").compactMap { line -> String? in
            let parts = line.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
            let path = String(parts[0])
            let isTest = path.hasPrefix("Tests/") || (path.hasPrefix("scripts/") && path.split(separator: "/").last?.hasPrefix("test_") == true)
            guard parts.count == 3, isTest, path != ownFile, !path.hasPrefix(fixtures) else {
                return nil
            }
            let code = parts[2].components(separatedBy: "//").first ?? ""
            // A call named inside a string (another guard's list) crashes nothing; a `kill` in a string is a shell command.
            guard let found = code.firstMatch(of: pattern),
                code[found.range].hasPrefix("kill") || code[..<found.range.lowerBound].last != "\""
            else {
                return nil
            }
            guard try !String(contentsOf: root.appending(path: path), encoding: .utf8).contains(crashFileHandler) else {
                return nil
            }
            return "\(path):\(parts[1]): \(code[found.range])"
        }
    }

    /// No test ends a child with a signal that makes macOS write a crash report, but under the crash-file handler.
    @Test func noTestCrashesAChildIntoACrashReport() async throws {
        // Arrange
        let root = Tooling.repositoryRoot

        // Act
        let found = try await Self.crashingChildren(under: root)

        // Assert
        #expect(found.isEmpty, "\(found.count) children ended into a crash report:\n\(found.joined(separator: "\n"))")
    }

    /// The walk finds each way of crashing a child in planted tests, and lets SIGTERM, SIGKILL, an exit status and a file
    /// that installs the crash-file handler through.
    @Test func theWalkFindsEachCrashingSignalAndLetsTheHandlerThrough() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "planted-crashes")
        let files = [
            "Tests/PlantedTests/Shell.swift": """
                let a = CrashLaunch(arguments: ["-c", "kill -ABRT $$"])
                let b = CrashLaunch(arguments: ["-c", "kill -11 $$"])
                let c = CrashLaunch(arguments: ["-c", "kill -TERM $$"])
                let d = CrashLaunch(arguments: ["-c", "kill -KILL $$; exit 3"])
                kill(child, SIGBUS)
                fatalError("planted")
                let named = ["precondition(", "fatalError("]
                let shell = ["-c", "kill -SEGV $$"]

                """,
            "scripts/acceptance/test_planted.py": """
                os.kill(pid, signal.SIGTRAP)
                os.kill(pid, signal.SIGTERM)

                """,
            "Tests/PlantedTests/Handled.swift": """
                if (fabric_crash_file_install() != 0) { return 1; }
                abort();

                """,
        ]
        for (path, text) in files {
            let file = root.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }

        // Act
        let found = try await Self.crashingChildren(under: root).map { $0.split(separator: ":").prefix(2).joined(separator: ":") }.sorted()

        // Assert
        #expect(found == [
            "Tests/PlantedTests/Shell.swift:1", "Tests/PlantedTests/Shell.swift:2", "Tests/PlantedTests/Shell.swift:5", "Tests/PlantedTests/Shell.swift:6",
            "Tests/PlantedTests/Shell.swift:8",
            "scripts/acceptance/test_planted.py:1",
        ])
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
            let n = rows[7]?.count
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
