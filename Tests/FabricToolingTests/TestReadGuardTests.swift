import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// No test reads what the app produced in a way that traps when it is shorter than the test assumed, and no test crashes
/// a child into a crash report: `scripts/lib/test-read-guard.py` finds both, and this suite runs it. The patterns live
/// in the script alone, so this suite, the hand-in round (which runs its `changed` mode) and the lead's check (its `tree`
/// mode) can never disagree about what counts.
///
/// On 2026-11-15 six test processes ended on an index out of range or a table row out of range, each taking every other
/// test of its run with it and leaving a crash report on the Mac; on 2026-11-16 a test's `kill -ABRT` left 18 more. A
/// test reads such a collection through FabricTestScratchTesting's `checked(_:of:_:)` and `checkedRow(_:of:_:)`, or with
/// `.first`, `.last` and `#require`, which fail the test with a sentence instead.
///
/// The ceiling of reads by a bare name is a file (`scripts/lib/test-read-guard.ceiling`) that falls by itself: the branch
/// that removes such a read commits the lower number, and the repository's own check pins the ceiling to the count.
///
/// This file plants every pattern in its own strings, so the script leaves it out.
@Suite(.scratchDirectory)
struct TestReadGuardTests {
    /// What the script printed and how it ended.
    struct Run {
        /// Its exit status.
        let status: Int32
        /// Each finding as `path:line kind`, in the order printed.
        let findings: [String]
        /// Its last line, the counts.
        let summary: String
    }

    /// Runs the script with `arguments` in `root`.
    static func guardRun(_ arguments: [String], in root: URL) async throws -> Run {
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"),
            arguments: ["-I", Tooling.script("lib/test-read-guard.py").path(percentEncoded: false)] + arguments + ["--root", root.path(percentEncoded: false)],
            currentDirectory: root)
        let lines = result.standardOutput.split(separator: "\n").map(String.init)
        let findings = lines.compactMap { line -> String? in
            let parts = line.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false)
            guard parts.count == 4 else {
                return nil
            }
            let kind = parts[2].trimmingCharacters(in: .whitespaces)
            return ["read", "bare", "crash"].contains(kind) ? "\(parts[0]):\(parts[1]) \(kind)" : nil
        }
        return Run(status: result.status, findings: findings, summary: lines.last ?? result.standardError)
    }

    /// The repository holds no unchecked read and no crashing child, and exactly as many reads by a bare name as its
    /// ceiling file says: more is a new trapping read, fewer a removed one whose branch did not commit the lower ceiling.
    @Test func theTreeHoldsNoTrappingReadAndNoCrashingChild() async throws {
        // Arrange
        let root = Tooling.repositoryRoot

        // Act
        let run = try await Self.guardRun(["tree", "--no-write"], in: root)

        // Assert
        #expect(run.status == 0, "\(run.findings.joined(separator: "\n"))\n\(run.summary)")
        #expect(run.summary.hasPrefix("test-read-guard: 0 unchecked reads, "), "\(run.summary)")
    }

    /// The whole-tree walk finds each kind of read and crash in planted files, and none of the checked or exempt forms:
    /// `#require`, `checked`, `checkedRow`, a line that checks `indices.contains(`, a dictionary's `rows[7]?`, a comment,
    /// SIGTERM, SIGKILL, an exit status, a call named in a string, and a file that installs the crash-file handler.
    @Test func theTreeWalkFindsEachKindAndNoCheckedOne() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "planted")
        try Self.plant(Self.plantedFiles, in: root)

        // Act
        let run = try await Self.guardRun(["tree", "--bare-ceiling", "0"], in: root)
        let withinTheCeiling = try await Self.guardRun(["tree", "--bare-ceiling", "1"], in: root)

        // Assert
        #expect(run.status == 1)
        #expect(
            run.findings.sorted() == [
                "Tests/PlantedTests/Planted.swift:1 read", "Tests/PlantedTests/Planted.swift:12 bare", "Tests/PlantedTests/Planted.swift:2 read",
                "Tests/PlantedTests/Planted.swift:3 read", "Tests/PlantedTests/Planted.swift:4 read", "Tests/PlantedTests/Planted.swift:5 read",
                "Tests/PlantedTests/Planted.swift:6 read", "Tests/PlantedTests/Shell.swift:1 crash", "Tests/PlantedTests/Shell.swift:2 crash",
                "Tests/PlantedTests/Shell.swift:5 crash", "Tests/PlantedTests/Shell.swift:6 crash", "Tests/PlantedTests/Shell.swift:8 crash",
                "scripts/acceptance/test_planted.py:1 crash",
            ], "\(run.findings)")
        #expect(!withinTheCeiling.findings.contains("Tests/PlantedTests/Planted.swift:12 bare"), "\(withinTheCeiling.findings)")
    }

    /// Between a base and a head, only the lines the change added are judged: a new read of each kind and a new crashing
    /// child are named by file and line, the old reads in the same file are not blamed on the change, a dictionary's
    /// optional read stays exempt, and a change without a new one passes.
    @Test func theChangedWalkNamesOnlyTheReadsAChangeAdded() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "changed")
        try await Self.git(["init", "-q", "-b", "develop"], in: root)
        try Self.plant(["Tests/PlantedTests/Old.swift": "let old = menu.items[2]\nlet oldBare = rows[3]\n"], in: root)
        try await Self.git(["add", "-A"], in: root)
        try await Self.git(["commit", "-q", "-m", "base"], in: root)
        try await Self.git(["switch", "-q", "-c", "change"], in: root)
        try Self.plant(
            [
                "Tests/PlantedTests/Old.swift": "let old = menu.items[2]\nlet oldBare = rows[3]\nlet fine = try checked(0, of: rows, \"rows\")\nlet new = stack.subviews[0]\n",
                "Tests/PlantedTests/New.swift": "let bare = cells[1]\nlet looked = rows[7]?.count\n",
                "scripts/acceptance/test_new.py": "os.kill(pid, signal.SIGSEGV)\n",
            ], in: root)
        try await Self.git(["add", "-A"], in: root)
        try await Self.git(["commit", "-q", "-m", "change"], in: root)
        try await Self.git(["switch", "-q", "-c", "clean", "develop"], in: root)
        try Self.plant(["Tests/PlantedTests/Clean.swift": "let fine = try #require(rows.first)\n"], in: root)
        try await Self.git(["add", "-A"], in: root)
        try await Self.git(["commit", "-q", "-m", "clean"], in: root)

        // Act
        let change = try await Self.guardRun(["changed", "--base", "develop", "--head", "change"], in: root)
        let clean = try await Self.guardRun(["changed", "--base", "develop", "--head", "clean"], in: root)

        // Assert
        #expect(change.status == 1)
        #expect(
            change.findings.sorted() == [
                "Tests/PlantedTests/New.swift:1 bare", "Tests/PlantedTests/Old.swift:4 read", "scripts/acceptance/test_new.py:1 crash",
            ], "\(change.findings)")
        #expect(clean.status == 0 && clean.findings.isEmpty, "\(clean.findings)")
    }

    /// The ceiling falls with the count: a tree with fewer bare reads than its ceiling file lowers the file to the count
    /// (and passes), the pinning run (`--no-write`) refuses the higher ceiling and writes nothing, and a read added past
    /// the lowered ceiling fails by name.
    @Test func theCeilingFallsWhenABareReadGoes() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "ceiling")
        let ceiling = root.appending(path: "scripts/lib/test-read-guard.ceiling")
        try Self.plant(["Tests/PlantedTests/Rows.swift": "let a = rows[0]\nlet b = cells[1]\n", "scripts/lib/test-read-guard.ceiling": "3\n"], in: root)

        // Act
        let pinned = try await Self.guardRun(["tree", "--no-write"], in: root)
        let pinnedLeft = try String(contentsOf: ceiling, encoding: .utf8)
        let lowered = try await Self.guardRun(["tree"], in: root)
        let loweredTo = try String(contentsOf: ceiling, encoding: .utf8)
        try Self.plant(["Tests/PlantedTests/Rows.swift": "let a = rows[0]\nlet b = cells[1]\nlet c = items[2]\n"], in: root)
        let above = try await Self.guardRun(["tree"], in: root)

        // Assert
        #expect(pinned.status == 1 && pinnedLeft == "3\n", "\(pinned.summary)")
        #expect(lowered.status == 0 && loweredTo == "2\n", "\(lowered.summary)")
        #expect(above.status == 1 && above.findings.contains("Tests/PlantedTests/Rows.swift:3 bare"), "\(above.findings)")
    }

    /// In a helper's folder, the changed walk of a change that removed a bare read writes the lower ceiling for the change
    /// to commit, and fails until it is committed with it.
    @Test func theChangedWalkLowersTheCeilingOfAChangeThatRemovedARead() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "changed-ceiling")
        let ceiling = root.appending(path: "scripts/lib/test-read-guard.ceiling")
        try await Self.git(["init", "-q", "-b", "develop"], in: root)
        try Self.plant(["Tests/PlantedTests/Rows.swift": "let a = rows[0]\nlet b = cells[1]\n", "scripts/lib/test-read-guard.ceiling": "2\n"], in: root)
        try await Self.git(["add", "-A"], in: root)
        try await Self.git(["commit", "-q", "-m", "base"], in: root)
        try await Self.git(["switch", "-q", "-c", "change"], in: root)
        try Self.plant(["Tests/PlantedTests/Rows.swift": "let a = try checked(0, of: rows, \"rows\")\nlet b = cells[1]\n"], in: root)

        // Act
        let first = try await Self.guardRun(["changed", "--base", "develop"], in: root)
        let written = try String(contentsOf: ceiling, encoding: .utf8)
        try await Self.git(["commit", "-q", "-am", "change"], in: root)
        let committed = try await Self.guardRun(["changed", "--base", "develop", "--head", "change"], in: root)

        // Assert
        #expect(first.status == 1 && written == "1\n", "\(first.summary)")
        #expect(committed.status == 0, "\(committed.summary)")
    }

    /// The planted tree: the first file's lines 1 to 6 are reads, 12 a read by a bare name, the rest checked or exempt;
    /// the second's lines 1, 2, 5, 6 and 8 crash a child, the rest do not; the third installs the crash-file handler.
    static let plantedFiles = [
        "Tests/PlantedTests/Planted.swift": """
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

            """,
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
        "Tests/PlantedTests/Handled.swift": """
            if (fabric_crash_file_install() != 0) { return 1; }
            abort();

            """,
        "scripts/acceptance/test_planted.py": """
            os.kill(pid, signal.SIGTRAP)
            os.kill(pid, signal.SIGTERM)

            """,
    ]

    /// Writes `files` under `root`.
    static func plant(_ files: [String: String], in root: URL) throws {
        for (path, text) in files {
            let file = root.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
    }

    /// Runs git with `arguments` in `root`, failing on a non-zero exit.
    static func git(_ arguments: [String], in root: URL) async throws {
        let result = try await Tooling.run(URL(filePath: "/usr/bin/git"), arguments: arguments, currentDirectory: root)
        try #require(result.status == 0, "git \(arguments.joined(separator: " ")): \(result.standardError)")
    }
}
