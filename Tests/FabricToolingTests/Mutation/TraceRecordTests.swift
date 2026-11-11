import FabricTestScratchTesting
import Foundation
import Testing

/// The files of a scratch root for W15.3's trace records: the areas file, one record per area and the Sources file the
/// records' mutants change.
enum TraceRecordFixture {
    /// `scripts/trace/w153-areas.json` giving each area its rows.
    static func areas(_ rows: KeyValuePairs<String, [String]>) -> String {
        "{\n" + rows.map { key, ids in "  \"\(key)\": [" + ids.map { "\"\($0)\"" }.joined(separator: ", ") + "]" }.joined(separator: ",\n") + "\n}\n"
    }

    /// A Sources file whose lines the records' mutants change.
    static let keys = """
        func keep(_ key: String) -> Bool {
            if key.isEmpty {
                return false
            }
            return key.count < 64
        }

        """

    /// A mutant of `keys`, as a record's proof or equivalent writes it.
    static func mutant(line: Int = 2, operator name: String = "negate-condition", before: String = "if key.isEmpty {",
                       after: String = "if !(key.isEmpty) {", file: String = "Sources/FabricSync/Keys.swift") -> String {
        "{\"file\": \"\(file)\", \"line\": \(line), \"operator\": \"\(name)\", \"before\": \"\(before)\", \"after\": \"\(after)\"}"
    }

    /// A proof that `test` failed under `mutant`.
    static func proof(_ test: String, _ mutant: String = mutant()) -> String {
        "{\"test\": \"\(test)\", \"mutant\": \(mutant), \"failed\": true}"
    }
}

/// The trace generator reads W15.3's records (scripts/trace/w153/<area>.json): a claimed row shows the record's tests,
/// and its Gap clears only once each test has a proof that is not stale.
@Suite(.scratchDirectory)
struct TraceRecordGeneratorTests {
    /// The backbone's acceptance table of the fixture, rows BB-A1 to BB-A6, and the tests of the fixture.
    static let files: [String: String] = [
        "docs/architecture/00-backbone.md": """
            # Backbone

            ## 11. Backbone acceptance tests

            | # | Test | Target | Counterparts | Asserts |
            |---|------|--------|--------------|---------|
            | BB-A1 | `lostRoomCreationIsFoundByItsKey` | FabricSyncTests | none | The room is found by its key. |
            | BB-A2 | `roomKeyIsKeptAcrossARestart` | FabricSyncTests | none | The key survives a restart. |
            | BB-A3 | `roomKeyIsCheckedOnOpening` | FabricSyncTests | none | The key is checked. |
            | BB-A4 | `roomKeyNeverLeavesTheDevice` | FabricSyncTests | none | The key stays on the device. |
            | BB-A5 | `roomKeyIsRotatedEveryWeek` | FabricSyncTests | none | The key is rotated. |
            | BB-A6 | `roomKeyIsSharedWithNewDevices` | FabricSyncTests | none | New devices get the key. |

            """,
        "Tests/FabricSyncTests/KeyTests.swift": TraceGeneration.suite(
            "KeyTests",
            [
                TraceGeneration.test("lostRoomCreationIsFoundByItsKey", doc: "A lost creation is found."),
                TraceGeneration.test("roomKeyIsKeptInTheStore", doc: "The key is in the store."),
                TraceGeneration.test("roomKeyIsKeptAcrossARestart", doc: "The key survives."),
                TraceGeneration.test("roomKeyIsCheckedOnOpening", doc: "The key is checked."),
                TraceGeneration.test("roomKeyIsRotatedEveryWeek", doc: "The key is rotated."),
                TraceGeneration.test("roomKeyIsSharedWithNewDevices", doc: "The key is shared."),
            ]),
        "Tests/FabricSyncTests/OtherKeyTests.swift": TraceGeneration.suite(
            "OtherKeyTests", [TraceGeneration.test("roomKeyIsKeptInTheStore", doc: "The other suite's store test.")]),
        "Sources/FabricSync/Keys.swift": TraceRecordFixture.keys,
        "scripts/trace/w153-areas.json": TraceRecordFixture.areas([
            "alpha": ["BB-A1", "BB-A2", "BB-A3", "BB-A4", "BB-A5"], "beta": ["BB-A6"],
        ]),
    ]

    /// A claimed row lists the record's tests in place of the generator's; its Gap clears when every test has a
    /// proof (a mutant it failed under, or a defect it caught), names the tests without one, and names a test whose
    /// proof no longer matches its file. An n/a record gives the n/a, a part of the design that is still missing (a
    /// test it names that no file declares) stays in the Gap, and a row no record claims is the generator's own.
    @Test func traceGeneratorTakesAClaimedRowsTestsFromItsRecordAndClearsItsGapOnlyWhenEachHasAProof() async throws {
        // Arrange
        var files = Self.files
        let store = "FabricSyncTests/KeyTests/roomKeyIsKeptInTheStore"
        files["scripts/trace/w153/alpha.json"] = """
            {
             "rows": {
              "BB-A1": {"tests": ["FabricSyncTests/lostRoomCreationIsFoundByItsKey", "\(store)"],
                        "proof": [\(TraceRecordFixture.proof("FabricSyncTests/lostRoomCreationIsFoundByItsKey"))]},
              "BB-A2": {"tests": ["FabricSyncTests/roomKeyIsKeptAcrossARestart", "\(store)"],
                        "proof": [\(TraceRecordFixture.proof("FabricSyncTests/roomKeyIsKeptAcrossARestart")),
                                  \(TraceRecordFixture.proof(store, TraceRecordFixture.mutant(line: 5, operator: "swap-comparison", before: "return key.count < 64", after: "return key.count <= 64")))]},
              "BB-A3": {"tests": ["FabricSyncTests/roomKeyIsCheckedOnOpening"],
                        "proof": [\(TraceRecordFixture.proof("FabricSyncTests/roomKeyIsCheckedOnOpening", TraceRecordFixture.mutant(line: 5, operator: "return-early-or-default", before: "return key.count < 32", after: "return false")))]},
              "BB-A4": {"na": "the design withdrew the row"},
              "BB-A5": {"tests": ["FabricSyncTests/roomKeyIsRotatedEveryWeek"],
                        "proof": [{"test": "FabricSyncTests/roomKeyIsRotatedEveryWeek", "defect": "rotation skipped a week", "failed": true}]}
             },
             "equivalents": [],
             "defects": [{"file": "Sources/FabricSync/Keys.swift", "test": "FabricSyncTests/roomKeyIsRotatedEveryWeek", "record": "the rotation skipped a week; it counts days now"}]
            }

            """

        // Act
        let rows = try await TraceGeneration.rows(files)

        // Assert
        #expect(
            rows["BB-A1"]
                == GeneratedTraceRow(
                    tests: ["FabricSyncTests/lostRoomCreationIsFoundByItsKey", store],
                    gap: "W15.3: no proof yet in its record (scripts/trace/w153/alpha.json) that `\(store)` fails when the row breaks"))
        #expect(rows["BB-A2"] == GeneratedTraceRow(tests: ["FabricSyncTests/roomKeyIsKeptAcrossARestart", store], gap: ""))
        #expect(
            rows["BB-A3"]
                == GeneratedTraceRow(
                    tests: ["FabricSyncTests/roomKeyIsCheckedOnOpening"],
                    gap: "W15.3: the proof of `FabricSyncTests/roomKeyIsCheckedOnOpening` in its record (scripts/trace/w153/alpha.json) no longer matches its file, which changed; prove it again"))
        #expect(
            rows["BB-A4"]
                == GeneratedTraceRow(
                    tests: [], gap: "W15.3: the design names `roomKeyNeverLeavesTheDevice`, which no test declares",
                    notApplicable: "the design withdrew the row"))
        #expect(rows["BB-A5"] == GeneratedTraceRow(tests: ["FabricSyncTests/roomKeyIsRotatedEveryWeek"], gap: ""))
        #expect(rows["BB-A6"] == GeneratedTraceRow(tests: ["FabricSyncTests/roomKeyIsSharedWithNewDevices"], gap: ""))
    }

    /// A record of a row its area does not own (another area's, so two records claim it, or no area's), of a row the
    /// table lacks, of an area the areas file does not name, a test that names no test or is not written as the table
    /// writes it, and a proof without a failed run, of a test file, of a test the row does not list, or of a defect the
    /// record does not list stop the generator, each said.
    @Test func traceGeneratorRefusesARecordOfARowItsAreaDoesNotOwnOrAProofItCannotRead() async throws {
        // Arrange
        var files = Self.files
        files["scripts/trace/w153/alpha.json"] = """
            {"rows": {"BB-A1": {"tests": ["FabricSyncTests/lostRoomCreationIsFoundByItsKey"]}}}

            """
        files["scripts/trace/w153/beta.json"] = """
            {
             "rows": {
              "BB-A1": {"tests": ["FabricSyncTests/lostRoomCreationIsFoundByItsKey"]},
              "BB-A6": {"tests": ["FabricSyncTests/noSuchTest", "FabricSyncTests/roomKeyIsKeptInTheStore", "FabricSyncTests/KeyTests/roomKeyIsSharedWithNewDevices"],
                        "proof": [{"test": "FabricSyncTests/roomKeyIsCheckedOnOpening", "mutant": \(TraceRecordFixture.mutant()), "failed": true},
                                  {"test": "FabricSyncTests/noSuchTest", "mutant": \(TraceRecordFixture.mutant(file: "Tests/FabricSyncTests/KeyTests.swift")), "failed": false},
                                  {"test": "FabricSyncTests/noSuchTest", "defect": "a defect", "failed": true}]},
              "BB-A9": {"tests": ["FabricSyncTests/lostRoomCreationIsFoundByItsKey"]}
             }
            }

            """
        files["scripts/trace/w153/gamma.json"] = "{\"rows\": {}}\n"

        // Act
        let refusal = await #expect(throws: TraceGenerationFailed.self) { try await TraceGeneration.rows(files) }

        // Assert
        let beta = "scripts/trace/w153/beta.json: row"
        #expect(
            refusal?.description
                == """
                gen_trace.py exited 1: gen_trace.py: the W15.3 records cannot be read:
                  \(beta) BB-A1: the row belongs to alpha, not beta
                  \(beta) BB-A6: `FabricSyncTests/noSuchTest` names no test of Tests/FabricSyncTests
                  \(beta) BB-A6: `FabricSyncTests/roomKeyIsKeptInTheStore` names 2 tests; write it Target/Suite/test
                  \(beta) BB-A6: write `FabricSyncTests/KeyTests/roomKeyIsSharedWithNewDevices` as `FabricSyncTests/roomKeyIsSharedWithNewDevices`
                  \(beta) BB-A6: proof[0]: `FabricSyncTests/roomKeyIsCheckedOnOpening` is not among the row's tests
                  \(beta) BB-A6: proof[1]: a proof is a run in which the test failed ("failed": true)
                  \(beta) BB-A6: proof[1]: the mutant is of a test file (Tests/FabricSyncTests/KeyTests.swift); a proof breaks the code the row guards
                  \(beta) BB-A6: proof[2]: the record's defects have no entry for `FabricSyncTests/noSuchTest`
                  \(beta) BB-A9: the table has no row BB-A9
                  scripts/trace/w153/gamma.json: no area of scripts/trace/w153-areas.json is called gamma

                """)
    }
}

/// Lint L43 checks W15.3's records in the checked tree: each claims only rows its area owns, names tests that exist
/// and gives proofs it can read, and the trace table shows what the records say.
@Suite(.scratchDirectory)
struct TraceRecordRuleTests {
    /// A root with four hard rules, two areas, the Sources file the mutants change, the tests and the table rows.
    static func root(rows: [String], records: [String: String]) throws -> LintRoot {
        var files = [
            "Tests/FabricCalcTests/CalcTests.swift": TraceFixture.tests(
                suite: "CalcTests", [" func addsTwoNumbers()", " func subtractsTwoNumbers()", "(.disabled(\"broken\")) func neverRuns()"]),
            "Tests/FabricCalcTests/OtherCalcTests.swift": TraceFixture.tests(suite: "OtherCalcTests", [" func subtractsTwoNumbers()"]),
            "Sources/FabricSync/Keys.swift": TraceRecordFixture.keys,
            "scripts/trace/w153-areas.json": TraceRecordFixture.areas([
                "alpha": ["REQ-HARD-1", "REQ-HARD-2", "REQ-HARD-3"], "beta": ["REQ-HARD-4"],
            ]),
        ]
        for (name, text) in records {
            files["scripts/trace/w153/\(name).json"] = text
        }
        return try TraceFixture.root(requirements: ["One.", "Two.", "Three.", "Four."], rows: rows, files: files)
    }

    /// The table rows of four rules that the records below claim or not.
    static let rows = [
        "| REQ-HARD-1 | One | `FabricCalcTests/addsTwoNumbers` |  |",
        "| REQ-HARD-2 | Two | `FabricCalcTests/addsTwoNumbers` | W15.3: no test yet |",
        "| REQ-HARD-3 | Three | none | W15.3: no test yet |",
        "| REQ-HARD-4 | Four | `FabricCalcTests/addsTwoNumbers` |  |",
    ]

    /// A table that shows its records is clean: a proved row with no gap, a row whose test has no proof yet with the
    /// generator's words for it, and an n/a row. A Tests cell other than the record's tests, an n/a the record does not
    /// give, and a Gap that does not name a test without a proof, or names one when every test is proved, are findings
    /// at the row, as is a test whose proof no longer matches its file.
    @Test func traceRuleRefusesATableThatDoesNotShowItsRecords() async throws {
        // Arrange
        let proved = TraceRecordFixture.proof("FabricCalcTests/addsTwoNumbers")
        let record = """
            {"rows": {
              "REQ-HARD-1": {"tests": ["FabricCalcTests/addsTwoNumbers"], "proof": [\(proved)]},
              "REQ-HARD-2": {"tests": ["FabricCalcTests/addsTwoNumbers", "FabricCalcTests/CalcTests/subtractsTwoNumbers"], "proof": [\(proved)]},
              "REQ-HARD-3": {"na": "the design withdrew the rule"}
            }}

            """
        let unproven = "W15.3: no proof yet in its record (scripts/trace/w153/alpha.json) that `FabricCalcTests/CalcTests/subtractsTwoNumbers` fails when the row breaks"
        let shown = try Self.root(
            rows: [
                "| REQ-HARD-1 | One | `FabricCalcTests/addsTwoNumbers` |  |",
                "| REQ-HARD-2 | Two | `FabricCalcTests/addsTwoNumbers`, `FabricCalcTests/CalcTests/subtractsTwoNumbers` | \(unproven) |",
                "| REQ-HARD-3 | Three | n/a: the design withdrew the rule |  |",
                "| REQ-HARD-4 | Four | `FabricCalcTests/addsTwoNumbers` |  |",
            ],
            records: ["alpha": record])
        let other = try Self.root(
            rows: [
                "| REQ-HARD-1 | One | `FabricCalcTests/addsTwoNumbers` | \(unproven) |",
                "| REQ-HARD-2 | Two | `FabricCalcTests/addsTwoNumbers`, `FabricCalcTests/CalcTests/subtractsTwoNumbers` |  |",
                "| REQ-HARD-3 | Three | none | W15.3: no test yet |",
                "| REQ-HARD-4 | Four | `FabricCalcTests/addsTwoNumbers` |  |",
            ],
            records: ["alpha": record])
        let fewer = try Self.root(
            rows: [
                "| REQ-HARD-1 | One | `FabricCalcTests/addsTwoNumbers` |  |",
                "| REQ-HARD-2 | Two | `FabricCalcTests/addsTwoNumbers` | \(unproven) |",
                "| REQ-HARD-3 | Three | n/a: another reason |  |",
                "| REQ-HARD-4 | Four | `FabricCalcTests/addsTwoNumbers` |  |",
            ],
            records: ["alpha": record])
        let stale = try Self.root(
            rows: Self.rows,
            records: ["alpha": """
                {"rows": {"REQ-HARD-1": {"tests": ["FabricCalcTests/addsTwoNumbers"],
                  "proof": [\(TraceRecordFixture.proof("FabricCalcTests/addsTwoNumbers", TraceRecordFixture.mutant(before: "if key.isBlank {")))]}}}

                """])

        // Act
        let clean = try await shown.lint(["--rules", "L43"])
        let gaps = try await other.lint(["--rules", "L43"])
        let cells = try await fewer.lint(["--rules", "L43"])
        let changed = try await stale.lint(["--rules", "L43"])

        // Assert
        let regenerate = "regenerate docs/TRACE.md (scripts/trace/gen_trace.py)"
        let file = "scripts/trace/w153/alpha.json"
        #expect(clean.standardOutput == "")
        #expect(clean.status == 0)
        #expect(
            gaps.standardOutput
                == """
                L43 docs/TRACE.md:5: row REQ-HARD-1: its Gap does not name the tests that its record \(file) has no proof of, or a stale one; \(regenerate)
                L43 docs/TRACE.md:6: row REQ-HARD-2: its Gap does not name the tests that its record \(file) has no proof of, or a stale one; \(regenerate)
                L43 docs/TRACE.md:7: row REQ-HARD-3: its Tests cell is not what its record \(file) lists; \(regenerate)

                """)
        #expect(gaps.status == 1)
        #expect(
            cells.standardOutput
                == """
                L43 docs/TRACE.md:6: row REQ-HARD-2: its Tests cell is not what its record \(file) lists; \(regenerate)
                L43 docs/TRACE.md:7: row REQ-HARD-3: its Tests cell is not what its record \(file) lists; \(regenerate)

                """)
        #expect(cells.status == 1)
        #expect(
            changed.standardOutput
                == "L43 docs/TRACE.md:5: row REQ-HARD-1: its Gap does not name the tests that its record \(file) has no proof of, or a stale one; \(regenerate)\n")
        #expect(changed.status == 1)
    }

    /// A record that is not JSON, of an area the areas file lacks, of a row of another area or of none the table has,
    /// naming a test that does not exist, is ambiguous or never runs, and a proof of a test the row does not list,
    /// without a failed run, of a test file, without its mutant's fields or of a defect the record does not list, is
    /// a finding at the record's line of that row.
    @Test func traceRuleRefusesARecordOfAnotherAreasRowOrAProofItCannotRead() async throws {
        // Arrange
        let root = try Self.root(
            rows: Self.rows,
            records: [
                "alpha": """
                    {"rows": {
                      "REQ-HARD-4": {"tests": ["FabricCalcTests/addsTwoNumbers"]},
                      "REQ-HARD-9": {"tests": ["FabricCalcTests/addsTwoNumbers"]},
                      "REQ-HARD-1": {"tests": ["FabricCalcTests/noSuchTest", "FabricCalcTests/subtractsTwoNumbers", "FabricCalcTests/neverRuns"],
                        "proof": [{"test": "FabricCalcTests/addsTwoNumbers", "mutant": \(TraceRecordFixture.mutant()), "failed": true},
                                  {"test": "FabricCalcTests/noSuchTest", "mutant": \(TraceRecordFixture.mutant(file: "Tests/FabricCalcTests/CalcTests.swift")), "failed": false},
                                  {"test": "FabricCalcTests/noSuchTest", "mutant": {"file": "Sources/FabricSync/Keys.swift"}, "failed": true},
                                  {"test": "FabricCalcTests/noSuchTest", "defect": "a defect", "failed": true}]},
                      "REQ-HARD-2": {"tests": []}
                    }}

                    """,
                "gamma": "{\"rows\": {}}\n",
                "beta": "{\"rows\": \n",
            ])

        // Act
        let result = try await root.lint(["--rules", "L43"])

        // Assert
        let alpha = "L43 scripts/trace/w153/alpha.json"
        #expect(
            result.standardOutput
                == """
                \(alpha):4: row REQ-HARD-1: `FabricCalcTests/noSuchTest` names no test of Tests/FabricCalcTests
                \(alpha):4: row REQ-HARD-1: `FabricCalcTests/subtractsTwoNumbers` names 2 tests; write it Target/Suite/test
                \(alpha):4: row REQ-HARD-1: `FabricCalcTests/neverRuns` is disabled, so it never runs
                \(alpha):4: row REQ-HARD-1: proof[0]: `FabricCalcTests/addsTwoNumbers` is not among the row's tests
                \(alpha):4: row REQ-HARD-1: proof[1]: a proof is a run in which the test failed ("failed": true)
                \(alpha):4: row REQ-HARD-1: proof[1]: the mutant is of a test file (Tests/FabricCalcTests/CalcTests.swift); a proof breaks the code the row guards
                \(alpha):4: row REQ-HARD-1: proof[2]: the mutant lacks line, operator, before, after
                \(alpha):4: row REQ-HARD-1: proof[3]: the record's defects have no entry for `FabricCalcTests/noSuchTest`
                \(alpha):9: row REQ-HARD-2: the row lists no test and no n/a reason
                \(alpha):2: row REQ-HARD-4: the row belongs to beta, not alpha
                \(alpha):3: row REQ-HARD-9: the table has no row REQ-HARD-9
                L43 scripts/trace/w153/beta.json:1: the record is not JSON (, or } expected while parsing object/hash)
                L43 scripts/trace/w153/gamma.json:1: no area of scripts/trace/w153-areas.json is called gamma

                """)
        #expect(result.status == 1)
    }
}

/// survivors.py's before and after table of section 15: per target, the sample before W15.3 and its reports after
/// (scripts/trace/mutation-sample/w153-<Target>.json), with the survivors a record documents as equivalent apart.
@Suite(.scratchDirectory)
struct SurvivorTableTests {
    /// A report of `mutants`, each `(target, file, line, outcome)` with a fixed operator and texts.
    static func report(_ mutants: [(String, String, Int, String)]) -> String {
        let entries = mutants.map { target, file, line, outcome in
            "{\"operator\": \"negate-condition\", \"line\": \(line), \"before\": \"if a {\", \"after\": \"if !(a) {\", \"file\": \"\(file)\", \"target\": \"\(target)\", \"outcome\": \"\(outcome)\", \"seconds\": 1}"
        }
        return "{\"seed\": \"1\", \"perFile\": 1, \"filesPerTarget\": 1, \"mutants\": [\(entries.joined(separator: ", "))]}\n"
    }

    /// A survivor of the before sample whose mutant the after sample killed at another line (edits above it moved it)
    /// is marked killed; one whose text the after sample has only as a survivor is not.
    @Test func survivorTableMarksABeforeSurvivorKilledWhereEditsMovedItsLine() async throws {
        // Arrange
        let root = try LintRoot.make()
        try root.write("Sources/FabricAlpha/File.swift", "let a = true\n")
        let mutant = { (line: Int, before: String, outcome: String) in
            "{\"operator\": \"negate-condition\", \"line\": \(line), \"before\": \"\(before)\", \"after\": \"!(\(before))\", \"file\": \"Sources/FabricAlpha/A.swift\", \"target\": \"FabricAlpha\", \"outcome\": \"\(outcome)\", \"seconds\": 1}"
        }
        let sample = "scripts/trace/mutation-sample"
        try root.write("\(sample)/sample-1.json", "{\"mutants\": [\(mutant(3, "a", "survived")), \(mutant(5, "b", "survived"))]}\n")
        try root.write("\(sample)/w153-FabricAlpha.json", "{\"mutants\": [\(mutant(8, "a", "killed")), \(mutant(9, "b", "survived"))]}\n")
        let output = root.url.appending(path: "survivors.md")

        // Act
        let run = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"),
            arguments: ["-I", "-B", Tooling.script("trace/survivors.py").path(percentEncoded: false), root.url.path(percentEncoded: false),
                        output.path(percentEncoded: false)])

        // Assert
        #expect(run.status == 0)
        let lines = try String(contentsOf: output, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(lines.contains("- `Sources/FabricAlpha/A.swift:3` negate-condition: `a` -> `!(a)` Killed in the after sample (W15.3)."))
        #expect(lines.contains("- `Sources/FabricAlpha/A.swift:5` negate-condition: `b` -> `!(b)`"))
    }

    /// The table lists every Sources target with its before counts and its after counts; a target without an after
    /// report is not sampled yet. A later report of the same mutant (`w153-<Target>-2.json`) replaces the earlier
    /// outcome, a survivor a record lists among its equivalents counts apart and is listed with its reason, and each
    /// survivor of the before sample says that the after sample killed it.
    @Test func survivorTableShowsEachTargetBeforeAndAfterWithDocumentedEquivalentsApart() async throws {
        // Arrange
        let root = try LintRoot.make()
        for target in ["FabricAlpha", "FabricBeta", "FabricGamma"] {
            try root.write("Sources/\(target)/File.swift", "let a = true\n")
        }
        let sample = "scripts/trace/mutation-sample"
        try root.write(
            "\(sample)/sample-1.json",
            Self.report([("FabricAlpha", "Sources/FabricAlpha/A.swift", 3, "survived"), ("FabricBeta", "Sources/FabricBeta/B.swift", 4, "killed")]))
        try root.write(
            "\(sample)/w153-FabricAlpha.json",
            Self.report([
                ("FabricAlpha", "Sources/FabricAlpha/A.swift", 3, "survived"), ("FabricAlpha", "Sources/FabricAlpha/A.swift", 9, "survived"),
                ("FabricAlpha", "Sources/FabricAlpha/C.swift", 2, "not-viable"),
            ]))
        try root.write("\(sample)/w153-FabricAlpha-2.json", Self.report([("FabricAlpha", "Sources/FabricAlpha/A.swift", 3, "killed")]))
        try root.write("\(sample)/w153-FabricBeta.json", Self.report([("FabricBeta", "Sources/FabricBeta/B.swift", 7, "survived")]))
        try root.write(
            "scripts/trace/w153/alpha.json",
            """
            {"rows": {}, "equivalents": [{"file": "Sources/FabricAlpha/A.swift", "line": 9, "operator": "negate-condition",
              "before": "if a {", "after": "if !(a) {", "why": "a is always true there"}]}

            """)
        let output = root.url.appending(path: "survivors.md")

        // Act
        let run = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"),
            arguments: ["-I", "-B", Tooling.script("trace/survivors.py").path(percentEncoded: false), root.url.path(percentEncoded: false),
                        output.path(percentEncoded: false)])

        // Assert
        #expect(run.status == 0)
        let lines = try String(contentsOf: output, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(lines.contains("- `Sources/FabricAlpha/A.swift:3` negate-condition: `if a {` -> `if !(a) {` Killed in the after sample (W15.3)."))
        let table = lines.drop { !$0.hasPrefix("| Target | Mutants before") }.prefix { !$0.isEmpty }
        #expect(
            Array(table)
                == [
                    "| Target | Mutants before | Survived before | Mutants after | Killed after | Survived after | Equivalent | Not viable after | Hangs after | Not run after |",
                    "|--------|----------------|-----------------|---------------|--------------|----------------|------------|------------------|-------------|---------------|",
                    "| FabricAlpha | 1 | 1 | 3 | 1 | 0 | 1 | 1 | 0 | 0 |",
                    "| FabricBeta | 1 | 0 | 1 | 0 | 1 | 0 | 0 | 0 | 0 |",
                    "| FabricGamma | not sampled |  | not sampled yet | | | | | | |",
                    "| All | 2 | 1 | 4 | 1 | 1 | 1 | 1 | 0 | 0 |",
                ])
        #expect(lines.contains("- `Sources/FabricBeta/B.swift:7` negate-condition: `if a {` -> `if !(a) {`"))
        #expect(lines.contains("Survivors of the after sample that no record documents (1 of 2 targets sampled again):"))
        #expect(lines.contains("- `Sources/FabricAlpha/A.swift:9` negate-condition: `if a {` -> `if !(a) {` (alpha): a is always true there"))
    }
}
