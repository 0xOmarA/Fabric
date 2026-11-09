import FabricTestScratchTesting
import Foundation
import Testing

/// The documents and tests of a scratch root for lint L41: a REQUIREMENTS.md with one section, a trace table and test
/// files, each written whole by a case.
enum TraceFixture {
    /// The section headings of REQUIREMENTS.md that L41 reads, without "Hard rules"; a document that is present must
    /// hold every one.
    static let otherSections = [
        "## Owner's requirements (verbatim intent)", "## Notifications", "## Owner decisions", "## Agent access",
        "## How research on other clients is used", "## Logging", "## Test rules (owner, 2026-10-27)",
    ]

    /// A REQUIREMENTS.md whose "Hard rules" section, the last one, holds `items`, one bullet each; the other sections
    /// L41 reads are empty.
    static func requirements(_ items: [String]) -> String {
        """
        # Requirements

        \(otherSections.joined(separator: "\n\n"))

        ## Hard rules

        \(items.map { "- \($0)" }.joined(separator: "\n"))

        """
    }

    /// A trace table holding `rows`, each `| id | requirement | tests | gap |` already written.
    static func trace(_ rows: [String]) -> String {
        """
        # Trace table

        | Row | Requirement | Tests | Gap |
        |-----|-------------|-------|-----|
        \(rows.joined(separator: "\n"))

        """
    }

    /// A Swift Testing file declaring `tests`, each as written after `@Test`, in suite `suite`, preceded by `suiteTraits`
    /// on the suite.
    static func tests(suite: String, suiteTraits: String = "", _ tests: [String]) -> String {
        let bodies = tests.map { "    @Test\($0) {\n        // Arrange\n        // Act\n        // Assert\n    }" }
        return "import Testing\n\n@Suite\(suiteTraits)\nstruct \(suite) {\n\(bodies.joined(separator: "\n\n"))\n}\n"
    }

    /// A root with REQUIREMENTS.md items, a trace table and test files.
    static func root(requirements items: [String], rows: [String], files: [String: String]) throws -> LintRoot {
        let root = try LintRoot.make()
        try root.write("docs/REQUIREMENTS.md", requirements(items))
        try root.write("docs/TRACE.md", trace(rows))
        for (path, text) in files {
            try root.write(path, text)
        }
        return root
    }
}

/// Lint L41 (PLAN W15.1, BB 1.7): every requirement of the design documents has a row of docs/TRACE.md, and every test
/// a row names exists, is unambiguous and runs in a default suite or carries its gate.
@Suite(.scratchDirectory)
struct TraceTableRuleTests {
    /// A row that names a test no file declares is a finding at the row; the row's other test, which exists, is not.
    @Test func traceTableNamesOnlyExistingTests() async throws {
        // Arrange
        let root = try TraceFixture.root(
            requirements: ["Never use the owner's client."],
            rows: ["| REQ-HARD-1 | No owner client | `FabricCalcTests/addsTwoNumbers`, `FabricCalcTests/subtractsTwoNumbers` | |"],
            files: ["Tests/FabricCalcTests/CalcTests.swift": TraceFixture.tests(suite: "CalcTests", [" func addsTwoNumbers()"])])

        // Act
        let result = try await root.lint(["--rules", "L41"])

        // Assert
        #expect(
            result.standardOutput
                == "L41 docs/TRACE.md:5: row REQ-HARD-1: `FabricCalcTests/subtractsTwoNumbers` names no test of Tests/FabricCalcTests (traceTableNamesOnlyExistingTests)\n")
        #expect(result.status == 1)
    }

    /// A requirement without a row is a finding at the requirement's line, and a table with a row for each is clean.
    @Test func everyRequirementHasARow() async throws {
        // Arrange
        let calc = ["Tests/FabricCalcTests/CalcTests.swift": TraceFixture.tests(suite: "CalcTests", [" func addsTwoNumbers()"])]
        let items = ["Never use the owner's client.", "Builds stay in the repository."]
        let partial = try TraceFixture.root(
            requirements: items, rows: ["| REQ-HARD-1 | No owner client | `FabricCalcTests/addsTwoNumbers` | |"], files: calc)
        let whole = try TraceFixture.root(
            requirements: items,
            rows: [
                "| REQ-HARD-1 | No owner client | `FabricCalcTests/addsTwoNumbers` | |",
                "| REQ-HARD-2 | Builds stay | none | W15.3: no test yet |",
            ],
            files: calc)

        // Act
        let missing = try await partial.lint(["--rules", "L41"])
        let complete = try await whole.lint(["--rules", "L41"])

        // Assert
        #expect(missing.standardOutput == "L41 docs/REQUIREMENTS.md:20: REQ-HARD-2 has no row in docs/TRACE.md (everyRequirementHasARow)\n")
        #expect(missing.status == 1)
        #expect(complete.standardOutput == "")
        #expect(complete.status == 0)
    }

    /// A test only an opt-in suite runs needs its gate after the reference, a test of a default suite must not carry
    /// one, and a disabled test is refused because it never runs; a value among a test's arguments is no trait.
    @Test func traceTableNeedsTheGateOfATestNoDefaultSuiteRuns() async throws {
        // Arrange
        let root = try TraceFixture.root(
            requirements: ["One.", "Two.", "Three.", "Four."],
            rows: [
                "| REQ-HARD-1 | One | `FabricDesignTests/rendersTheWindow` | |",
                "| REQ-HARD-2 | Two | `FabricCalcTests/addsTwoNumbers` (opt-in) | |",
                "| REQ-HARD-3 | Three | `FabricCalcTests/neverRuns` | |",
                "| REQ-HARD-4 | Four | `FabricDesignTests/rendersTheWindow` (design), `FabricOptTests/runsWhenAsked` (opt-in), `FabricCalcTests/takesEachMode` | |",
            ],
            files: [
                "Tests/FabricCalcTests/CalcTests.swift": TraceFixture.tests(
                    suite: "CalcTests",
                    [
                        " func addsTwoNumbers()", "(.disabled(\"waits for a fix\")) func neverRuns()",
                        "(arguments: [Mode.enabled, Mode.disabled]) func takesEachMode(mode: Mode)",
                    ]),
                "Tests/FabricDesignTests/WindowTests.swift": TraceFixture.tests(suite: "WindowTests", [" func rendersTheWindow()"]),
                "Tests/FabricOptTests/OptTests.swift": TraceFixture.tests(
                    suite: "OptTests", suiteTraits: "(.enabled(if: Owner.isPresent))", [" func runsWhenAsked()"]),
            ])

        // Act
        let result = try await root.lint(["--rules", "L41"])

        // Assert
        #expect(
            result.standardOutput == """
                L41 docs/TRACE.md:5: row REQ-HARD-1: `FabricDesignTests/rendersTheWindow` runs only in the design suite; write `FabricDesignTests/rendersTheWindow` (design)
                L41 docs/TRACE.md:6: row REQ-HARD-2: `FabricCalcTests/addsTwoNumbers` runs in a default suite; drop its (opt-in)
                L41 docs/TRACE.md:7: row REQ-HARD-3: `FabricCalcTests/neverRuns` is disabled, so it never runs (Tests/FabricCalcTests/CalcTests.swift:11)

                """)
        #expect(result.status == 1)
    }

    /// A row whose id no document defines, a repeated row, a row with neither tests nor a gap and a name two suites of
    /// one target declare are findings; the suite-qualified name of that test is not.
    @Test func traceTableRefusesStaleRepeatedEmptyAndAmbiguousRows() async throws {
        // Arrange
        let root = try TraceFixture.root(
            requirements: ["One.", "Two."],
            rows: [
                "| REQ-HARD-1 | One | `FabricCalcTests/checksIt` | |",
                "| REQ-HARD-1 | One again | `FabricCalcTests/AddTests/checksIt` | |",
                "| REQ-HARD-2 | Two | none | |",
                "| REQ-HARD-9 | Gone | `FabricCalcTests/SubTests/checksIt` | |",
            ],
            files: [
                "Tests/FabricCalcTests/AddTests.swift": TraceFixture.tests(suite: "AddTests", [" func checksIt()"]),
                "Tests/FabricCalcTests/SubTests.swift": TraceFixture.tests(suite: "SubTests", [" func checksIt()"]),
            ])

        // Act
        let result = try await root.lint(["--rules", "L41"])

        // Assert
        #expect(
            result.standardOutput == """
                L41 docs/TRACE.md:5: row REQ-HARD-1: `FabricCalcTests/checksIt` names 2 tests (Tests/FabricCalcTests/AddTests.swift:5, Tests/FabricCalcTests/SubTests.swift:5); name the suite, Target/Suite/test
                L41 docs/TRACE.md:6: row REQ-HARD-1 repeats the row on line 5
                L41 docs/TRACE.md:7: row REQ-HARD-2 names no test and no gap; name its tests or the package that owes them
                L41 docs/TRACE.md:8: row REQ-HARD-9 names no requirement of the design documents; delete it or fix its id

                """)
        #expect(result.status == 1)
    }

    /// The data-core document's rows without ids (budgets of 17, domain modes of 18.3) are numbered within their
    /// section, header rows left out, and the tests 20.4 and 20.5 name in their text are requirements by name; each one
    /// without a row is a finding at its line.
    @Test func traceRuleNumbersTheRowsAndReadsTheTestNamesOfTheDataCoreDocument() async throws {
        // Arrange
        let dataCore = """
            # Fabric architecture 20: data-core

            ## 17. Performance budgets

            | Operation | Target (reported) | Protected by (gating count) | Reported by |
            |-----------|-------------------|-----------------------------|-------------|
            | Parse a 1 MB sync body | 5 ms | *Report only* | `sync.parse` |
            | Room list first page query | 5 ms | `RoomListVolumeTests` | `store.transaction` |

            ## 18. Failure-mode defenses

            ### 18.2 Laws

            | Law | DC mechanism | Test |
            |-----|--------------|------|
            | 1 Acknowledge only what is durably processed | Backbone 2.6. | BB-A4 |

            ### 18.3 Major modes of DC's domains

            | Domain, mode | Mechanism | Test |
            |--------------|-----------|------|
            | Sync: state from timeline replay | 6.6. | `oldMemberEventInTimelineDoesNotRevertName` |
            | Sync: limited sync clears timeline | 7.3. | `limitedSyncKeepsAnchorEchoesAndAddsOneGap` |

            ### 20.4 Property and model tests

            `mergeMatchesReferenceModel` (the merge against a model), `sortKeyIsTotal`, with `liveEnd` merges and the
            `MergeSweepTool`; `mergeMatchesReferenceModel` once more.

            ### 20.5 Static checks

            `StatementPlanTests` and the `RoomNaming.displayName` check.

            """
        let root = try TraceFixture.root(
            requirements: [],
            rows: [
                "| DC-B1 | Parse | n/a: a report | |", "| DC-LAW-1 | Acknowledge | n/a: BB-A4's | |",
                "| DC-M1 | State from replay | none | W15.3: no test |",
                "| DC-PROP-mergeMatchesReferenceModel | Merge model | none | W15.3: no test |",
                "| DC-STATIC-StatementPlanTests | Plans | none | W15.3: no test |",
            ],
            files: ["docs/architecture/20-data-core.md": dataCore])

        // Act
        let result = try await root.lint(["--rules", "L41"])

        // Assert
        #expect(
            result.standardOutput == """
                L41 docs/architecture/20-data-core.md:8: DC-B2 has no row in docs/TRACE.md (everyRequirementHasARow)
                L41 docs/architecture/20-data-core.md:23: DC-M2 has no row in docs/TRACE.md (everyRequirementHasARow)
                L41 docs/architecture/20-data-core.md:27: DC-PROP-sortKeyIsTotal has no row in docs/TRACE.md (everyRequirementHasARow)

                """)
        #expect(result.status == 1)
    }

    /// A requirements document whose section heading was renamed is a finding, so the trace never loses its rows
    /// silently; a root without any of the documents has nothing to trace.
    @Test func traceRuleReportsASourceSectionThatIsMissing() async throws {
        // Arrange
        let renamed = try LintRoot.make()
        try renamed.write("docs/REQUIREMENTS.md", "# Requirements\n\n## Rules that are hard\n\n- One.\n")
        try renamed.write("docs/TRACE.md", TraceFixture.trace([]))
        let bare = try LintRoot.make()
        try bare.write("Tests/FabricCalcTests/CalcTests.swift", TraceFixture.tests(suite: "CalcTests", [" func addsTwoNumbers()"]))

        // Act
        let result = try await renamed.lint(["--rules", "L41"])
        let nothing = try await bare.lint(["--rules", "L41"])

        // Assert
        #expect(result.standardOutput.contains("L41 docs/REQUIREMENTS.md:1: no section matches"))
        #expect(result.standardOutput.contains("(REQ-HARD-...); L41 cannot read those requirements\n"))
        #expect(result.status == 1)
        #expect(nothing.standardOutput == "")
        #expect(nothing.status == 0)
    }
}
