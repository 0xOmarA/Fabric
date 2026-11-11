import FabricTestScratchTesting
import Foundation
import Testing

/// The documents and tests of a scratch root for lint L43: a REQUIREMENTS.md with one section, a trace table and test
/// files, each written whole by a case.
enum TraceFixture {
    /// The section headings of REQUIREMENTS.md that L43 reads, without "Hard rules"; a document that is present must
    /// hold every one.
    static let otherSections = [
        "## Owner's requirements (verbatim intent)", "## Notifications", "## Owner decisions", "## Agent access",
        "## How research on other clients is used", "## Logging", "## Test rules (owner, 2026-10-27)",
    ]

    /// A REQUIREMENTS.md whose "Hard rules" section, the last one, holds `items`, one bullet each; the other sections
    /// L43 reads are empty.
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

/// Lint L43 (PLAN W15.1, BB 1.7): every requirement of the design documents has a row of docs/TRACE.md, and every test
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
        let result = try await root.lint(["--rules", "L43"])

        // Assert
        #expect(
            result.standardOutput
                == "L43 docs/TRACE.md:5: row REQ-HARD-1: `FabricCalcTests/subtractsTwoNumbers` names no test of Tests/FabricCalcTests (traceTableNamesOnlyExistingTests)\n")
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
        let missing = try await partial.lint(["--rules", "L43"])
        let complete = try await whole.lint(["--rules", "L43"])

        // Assert
        #expect(missing.standardOutput == "L43 docs/REQUIREMENTS.md:20: REQ-HARD-2 has no row in docs/TRACE.md (everyRequirementHasARow)\n")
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
        let result = try await root.lint(["--rules", "L43"])

        // Assert
        #expect(
            result.standardOutput == """
                L43 docs/TRACE.md:5: row REQ-HARD-1: `FabricDesignTests/rendersTheWindow` runs only in the design suite; write `FabricDesignTests/rendersTheWindow` (design)
                L43 docs/TRACE.md:6: row REQ-HARD-2: `FabricCalcTests/addsTwoNumbers` runs in a default suite; drop its (opt-in)
                L43 docs/TRACE.md:7: row REQ-HARD-3: `FabricCalcTests/neverRuns` is disabled, so it never runs (Tests/FabricCalcTests/CalcTests.swift:11)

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
        let result = try await root.lint(["--rules", "L43"])

        // Assert
        #expect(
            result.standardOutput == """
                L43 docs/TRACE.md:5: row REQ-HARD-1: `FabricCalcTests/checksIt` names 2 tests (Tests/FabricCalcTests/AddTests.swift:5, Tests/FabricCalcTests/SubTests.swift:5); name the suite, Target/Suite/test
                L43 docs/TRACE.md:6: row REQ-HARD-1 repeats the row on line 5
                L43 docs/TRACE.md:7: row REQ-HARD-2 names no test and no gap; name its tests or the package that owes them
                L43 docs/TRACE.md:8: row REQ-HARD-9 names no requirement of the design documents; delete it or fix its id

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

            ### 10.6 Queries

            | Query | Statement shape | Target (reported) | Protected by (gating count) |
            |-------|-----------------|-------------------|-----------------------------|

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
        let result = try await root.lint(["--rules", "L43"])

        // Assert
        #expect(
            result.standardOutput == """
                L43 docs/architecture/20-data-core.md:8: DC-B2 has no row in docs/TRACE.md (everyRequirementHasARow)
                L43 docs/architecture/20-data-core.md:23: DC-M2 has no row in docs/TRACE.md (everyRequirementHasARow)
                L43 docs/architecture/20-data-core.md:27: DC-PROP-sortKeyIsTotal has no row in docs/TRACE.md (everyRequirementHasARow)

                """)
        #expect(result.status == 1)
    }

    /// PN 2.3's modes are read as ES 2.3's are: an id with words after it (`U1 server counts`, `DESKTOP-01 ...`) is
    /// `PN-U1`, a cell that only lists modes (`MP1 to MP3, MP5`, `V7, V8`) is one requirement per mode at its line, a
    /// range included; and ES 1.10's id with a note after it (`ES-B18 (reporting)`) is `ES-B18`.
    @Test func traceRuleReadsEachModeOfAGroupedCellAndAnIdWithWordsOrANoteAfterIt() async throws {
        // Arrange
        let process = """
            # Fabric architecture 10: process and notifications

            ### 0.1 The decisions in one table

            | ID | Decision | Why (section) |
            |----|----------|---------------|

            ### 1.15 Budgets and agent resource limits

            | Metric | Budget | Protected by (gating count) |
            |--------|--------|-----------------------------|

            ### 2.2 Laws

            | Law | PN mechanism | Test |
            |-----|--------------|------|

            ### 2.3 Major modes of the domain reports

            | Mode | Mechanism | Test |
            |------|-----------|------|
            | N1 transient triggers | C1 | PN-S4 |
            | U1 server counts | C42 | PN-S31 |
            | MP1 to MP3, MP5 | C8, C11, C14, C10 | as above |
            | V7, V8 | ES (capture, TURN) | ES tests |
            | DESKTOP-01 secret-store failures | C99 | PN-S38 |

            ### 4.2 Tests

            | ID | Test | Scenario |
            |----|------|----------|

            """
        let edge = """
            # Fabric architecture 40: edge and surface

            ### 1.10 Performance budgets and the benchmark harness

            | ID | Metric | Protected by (gating count) |
            |----|--------|-----------------------------|
            | ES-B1 | Cold launch | Zero requests before the first frame |
            | ES-B18 (reporting) | First sign-in to a large account | ES-B16's count |

            ### 2.2 Laws in scope

            | Law | ES mechanism | Test |
            |-----|--------------|------|

            ### 2.3 Major modes of the ES domains

            | Mode | Mechanism | Test |
            |------|-----------|------|

            ### 4.3 Bundle and GUI acceptance

            | ID | Check |
            |----|-------|

            """
        let root = try TraceFixture.root(
            requirements: [],
            rows: [
                "| PN-N1 | Transient triggers | none | W15.3: no test |", "| PN-MP2 | C11 | none | W15.3: no test |",
                "| PN-V8 | TURN | none | W15.3: no test |", "| ES-B1 | Cold launch | none | W15.3: no test |",
            ],
            files: [
                "docs/architecture/10-process-and-notifications.md": process, "docs/architecture/40-edge-and-surface.md": edge,
            ])

        // Act
        let result = try await root.lint(["--rules", "L43"])

        // Assert
        #expect(
            result.standardOutput == """
                L43 docs/architecture/10-process-and-notifications.md:23: PN-U1 has no row in docs/TRACE.md (everyRequirementHasARow)
                L43 docs/architecture/10-process-and-notifications.md:24: PN-MP1 has no row in docs/TRACE.md (everyRequirementHasARow)
                L43 docs/architecture/10-process-and-notifications.md:24: PN-MP3 has no row in docs/TRACE.md (everyRequirementHasARow)
                L43 docs/architecture/10-process-and-notifications.md:24: PN-MP5 has no row in docs/TRACE.md (everyRequirementHasARow)
                L43 docs/architecture/10-process-and-notifications.md:25: PN-V7 has no row in docs/TRACE.md (everyRequirementHasARow)
                L43 docs/architecture/10-process-and-notifications.md:26: PN-DESKTOP-01 has no row in docs/TRACE.md (everyRequirementHasARow)
                L43 docs/architecture/40-edge-and-surface.md:8: ES-B18 has no row in docs/TRACE.md (everyRequirementHasARow)

                """)
        #expect(result.status == 1)
    }

    /// A budget whose test column says its design still owes a count test ("until a count test lands", "not yet
    /// gated", or the package that owes it, "(owed by run-17 S-CALLS)" as PN 1.15 and ES 1.10 write it) is never n/a:
    /// the row lists its tests or `none` and names the owed test in its Gap. A report-only budget stays n/a, and the
    /// words in a column that holds no tests (the report's) owe nothing.
    @Test func traceRuleRefusesNotApplicableWhileACountTestIsOwed() async throws {
        // Arrange
        let dataCore = """
            # Fabric architecture 20: data-core

            ## 17. Performance budgets

            | Operation | Target (reported) | Protected by (gating count) | Reported by |
            |-----------|-------------------|-----------------------------|-------------|
            | Room switcher keystroke | 16 ms | *Report only* until a count test lands (CR-W13-123) | `switcher.keystroke` |
            | Parse a 1 MB sync body | 5 ms | *Report only* | `sync.parse` |
            | Agent idle work | bounded | Idle wakeups only; an empty response's steps are not yet gated | `agent.idle` |
            | Decode an image | 15 ms | *Report only* | `media.decode`, report only until a count test exists |
            | Call ring | 1 s | A key inside the grace rings at the exact instant of the manual clock (owed by run-17 S-CALLS) | `call.ring` |

            ## 18. Failure-mode defenses

            ### 18.2 Laws

            | Law | DC mechanism | Test |
            |-----|--------------|------|

            ### 18.3 Major modes of DC's domains

            | Domain, mode | Mechanism | Test |
            |--------------|-----------|------|

            ### 20.4 Property and model tests

            ### 20.5 Static checks

            ### 10.6 Queries

            | Query | Statement shape | Target (reported) | Protected by (gating count) |
            |-------|-----------------|-------------------|-----------------------------|

            """
        let files = ["docs/architecture/20-data-core.md": dataCore]
        let notApplicable = try TraceFixture.root(
            requirements: [],
            rows: [
                "| DC-B1 | Keystroke | n/a: report only | |", "| DC-B2 | Parse | n/a: report only | |",
                "| DC-B3 | Idle work | n/a: report only | |", "| DC-B4 | Decode | n/a: report only | |",
                "| DC-B5 | Call ring | n/a: report only | |",
            ],
            files: files)
        let owed = try TraceFixture.root(
            requirements: [],
            rows: [
                "| DC-B1 | Keystroke | none | W15.3: the count test of a keystroke's rows (CR-W13-123) |",
                "| DC-B2 | Parse | n/a: report only | |",
                "| DC-B3 | Idle work | none | W15.3: the count test of an empty response's steps |",
                "| DC-B4 | Decode | n/a: report only | |",
                "| DC-B5 | Call ring | none | W15.3: the count of a ring inside the grace (run-17 S-CALLS) |",
            ],
            files: files)

        // Act
        let refused = try await notApplicable.lint(["--rules", "L43"])
        let accepted = try await owed.lint(["--rules", "L43"])

        // Assert
        #expect(
            refused.standardOutput == """
                L43 docs/TRACE.md:5: row DC-B1 is n/a, but its design still owes a count test ("until a count test"); write its tests or `none`, and the owed test in its Gap (traceRuleRefusesNotApplicableWhileACountTestIsOwed)
                L43 docs/TRACE.md:7: row DC-B3 is n/a, but its design still owes a count test ("not yet gated"); write its tests or `none`, and the owed test in its Gap (traceRuleRefusesNotApplicableWhileACountTestIsOwed)
                L43 docs/TRACE.md:9: row DC-B5 is n/a, but its design still owes a count test ("owed by run-17 S-CALLS"); write its tests or `none`, and the owed test in its Gap (traceRuleRefusesNotApplicableWhileACountTestIsOwed)

                """)
        #expect(refused.status == 1)
        #expect(accepted.standardOutput == "")
        #expect(accepted.status == 0)
    }

    /// The backbone's budget table (BB 9.1, the single source of every budget, below the section's table of laws) gives
    /// `BB-BUD<n>` by row and DC 10.6's queries `DC-Q<n>`: each without a row is a finding at its line, the laws above
    /// the budgets are none of them, and a row whose gating count is owed ("owed by run-17 S-CALLS", "until a count test
    /// lands") is never n/a, while a report-only query is. A 9.1 without its budget table is a finding.
    @Test func traceRuleReadsTheBackbonesBudgetTableAndTheDataCoresQueries() async throws {
        // Arrange
        let backbone = """
            # Fabric architecture 00: backbone

            ### 0.1 Design rules

            ### 1.2 Graph rules

            ### 1.7 Lint rules

            ### 9.1 The 24 laws

            | Law | Backbone mechanism | Left to |
            |-----|--------------------|---------|
            | 1 Acknowledge only what is durably processed | One acknowledging stream. | DC |

            Budgets: this table is the single source.

            | Budget | Value | Protected by (gating count) | Reported by |
            |--------|-------|-----------------------------|-------------|
            | Fence check | under 5 µs | `FenceCheckWorkTests`: the check's work is constant per transaction | FabricBench `store.fence` |
            | Call invite with key present to ring `add` | p95 1 s | A key inside the grace rings at the exact instant (owed by run-17 S-CALLS) | PN 1.15 report |

            ### 9.2 Critical failure modes closed by the backbone

            ## 11. Backbone acceptance tests

            """
        let dataCore = """
            # Fabric architecture 20: data-core

            ### 10.6 Queries

            | Query | Statement shape | Target (reported) | Protected by (gating count) |
            |-------|-----------------|-------------------|-----------------------------|
            | First page (launch) | `room_list_entry` ordered by `sort_key` | 5 ms | The same steps at three sizes (`firstPageStepsAreEqual`) |
            | Filtered list | the same with predicates | 10 ms | *Report only* until a count test lands (CR-W13-123) |
            | Section and space badges | `SUM(...)` over the same predicates | 5 ms | *Report only* (CR-W13-123): a badge sums every room it selects |

            ## 17. Performance budgets

            ### 18.2 Laws

            ### 18.3 Major modes of DC's domains

            ### 20.4 Property and model tests

            ### 20.5 Static checks

            """
        let root = try TraceFixture.root(
            requirements: [],
            rows: [
                "| BB-BUD2 | Call ring | n/a: report only | |", "| DC-Q1 | First page | none | W15.3: no test |",
                "| DC-Q2 | Filtered list | n/a: report only | |", "| DC-Q3 | Badges | n/a: report only | |",
            ],
            files: ["docs/architecture/00-backbone.md": backbone, "docs/architecture/20-data-core.md": dataCore])
        let lawsOnly = try LintRoot.make()
        try lawsOnly.write(
            "docs/architecture/00-backbone.md",
            backbone.replacingOccurrences(of: "| Budget | Value |", with: "| Item | Value |"))
        try lawsOnly.write("docs/TRACE.md", TraceFixture.trace([]))

        // Act
        let result = try await root.lint(["--rules", "L43"])
        let withoutBudgets = try await lawsOnly.lint(["--rules", "L43"])

        // Assert
        #expect(
            result.standardOutput == """
                L43 docs/TRACE.md:5: row BB-BUD2 is n/a, but its design still owes a count test ("owed by run-17 S-CALLS"); write its tests or `none`, and the owed test in its Gap (traceRuleRefusesNotApplicableWhileACountTestIsOwed)
                L43 docs/TRACE.md:7: row DC-Q2 is n/a, but its design still owes a count test ("until a count test"); write its tests or `none`, and the owed test in its Gap (traceRuleRefusesNotApplicableWhileACountTestIsOwed)
                L43 docs/architecture/00-backbone.md:19: BB-BUD1 has no row in docs/TRACE.md (everyRequirementHasARow)

                """)
        #expect(result.status == 1)
        #expect(
            withoutBudgets.standardOutput
                == "L43 docs/architecture/00-backbone.md:9: no table of the section has a first column headed \"Budget\" (BB-BUD...); L43 cannot read those requirements\n")
        #expect(withoutBudgets.status == 1)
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
        let result = try await renamed.lint(["--rules", "L43"])
        let nothing = try await bare.lint(["--rules", "L43"])

        // Assert
        #expect(result.standardOutput.contains("L43 docs/REQUIREMENTS.md:1: no section matches"))
        #expect(result.standardOutput.contains("(REQ-HARD-...); L43 cannot read those requirements\n"))
        #expect(result.status == 1)
        #expect(nothing.standardOutput == "")
        #expect(nothing.status == 0)
    }
}
