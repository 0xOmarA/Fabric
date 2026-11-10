import FabricTestScratchTesting
import Foundation
import Testing

/// A row of the trace table the generator writes: its tests (`Target/test`, without a gate) and its Gap cell.
struct GeneratedTraceRow: Equatable, CustomStringConvertible {
    /// The tests of the Tests cell in the generator's order; empty for `none` and `n/a`.
    let tests: [String]
    /// The Gap cell, empty when the row has no gap.
    let gap: String
    /// The reason of an `n/a: <reason>` Tests cell, nil for any other.
    var notApplicable: String? = nil

    var description: String { "tests \(tests), gap \"\(gap)\"" + (notApplicable.map { ", n/a \"\($0)\"" } ?? "") }
}

/// A failure of the trace generator's run on a fixture root.
struct TraceGenerationFailed: Error, CustomStringConvertible {
    /// The step that failed and what it wrote to standard error.
    let description: String
}

/// The trace generator (scripts/trace/dump.pl, then scripts/trace/gen_trace.py) run on a fixture root.
enum TraceGeneration {
    /// A Swift Testing file of suite `suite`, each test written whole after `@Test` with its doc comment, and the
    /// suite's own doc comment `doc` when given.
    static func suite(_ suite: String, doc: String? = nil, _ tests: [String]) -> String {
        "import Testing\n\n\(doc.map { "/// \($0)\n" } ?? "")@Suite\nstruct \(suite) {\n\(tests.joined(separator: "\n\n"))\n}\n"
    }

    /// One test with its doc comment and an Arrange, Act, Assert body holding `body`.
    static func test(_ name: String, doc: String, body: String = "") -> String {
        "    /// \(doc)\n    @Test func \(name)() async throws {\n        // Arrange\n        // Act\n        \(body)\n        // Assert\n    }"
    }

    /// The rows the generator writes for a root holding `files`, by row id.
    static func rows(_ files: [String: String]) async throws -> [String: GeneratedTraceRow] {
        let root = try LintRoot.make()
        for (path, text) in files {
            try root.write(path, text)
        }
        let rootPath = root.url.path(percentEncoded: false)
        let dump = try await Tooling.run(
            URL(filePath: "/usr/bin/perl"), arguments: [Tooling.script("trace/dump.pl").path(percentEncoded: false), rootPath])
        guard dump.status == 0 else {
            throw TraceGenerationFailed(description: "dump.pl exited \(dump.status): \(dump.standardError)")
        }
        try root.write(".build/trace/dump.json", dump.standardOutput)
        let output = root.url.appending(path: ".build/trace/TRACE.gen.md").path(percentEncoded: false)
        let generated = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"),
            arguments: ["-I", "-B", Tooling.script("trace/gen_trace.py").path(percentEncoded: false), rootPath, output])
        guard generated.status == 0 else {
            throw TraceGenerationFailed(description: "gen_trace.py exited \(generated.status): \(generated.standardError)")
        }
        var rows: [String: GeneratedTraceRow] = [:]
        for line in try String(contentsOfFile: output, encoding: .utf8).split(separator: "\n") where line.hasPrefix("| ") {
            let cells = line.dropFirst().dropLast().split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard cells.count == 4, cells[0] != "Row" else { continue }
            // `Target/test` (gate), ...: the reference between the backticks of each entry.
            let tests = cells[2].hasPrefix("`")
                ? cells[2].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).split(separator: "`").first.map(String.init) ?? "" }
                : []
            let reason = cells[2].hasPrefix("n/a: ") ? String(cells[2].dropFirst(5)) : nil
            rows[cells[0]] = GeneratedTraceRow(tests: tests, gap: cells[3], notApplicable: reason)
        }
        return rows
    }
}

/// The trace generator (PLAN W15.1, scripts/trace/gen_trace.py) on fixture roots: a suite the documents name lists
/// only the tests it points to, a row's variant and a hand-mapped rule carry a W15.3 gap.
@Suite(.scratchDirectory)
struct TraceGeneratorTests {
    /// A suite that says where named tests live adds none of its other tests: in brackets after prose that places
    /// them (ES 4.3's "against tuwunel (`AgentBundleGuiTests`)"). A suite named whole gives the tests whose doc comment
    /// cites the row when some do (BB-A19's `ServerFactsInteropTests`, PN-S12's `ReadElsewhereSystemTests`), and a row
    /// that names those rows (law 3, PN 2.3's N4) inherits only them.
    @Test func traceGeneratorListsOnlyTheTestsASuiteMentionPointsTo() async throws {
        // Arrange
        let files = [
            "docs/ARCHITECTURE.md": """
                # Architecture

                ### 4.1 Laws

                | Law | Mechanism | Regression tests |
                |-----|-----------|------------------|
                | 3 Durable, idempotent, resumable work | Inbox and intents | BB-A19 |

                """,
            "docs/architecture/00-backbone.md": """
                # Backbone

                ## 11. Backbone acceptance tests

                | # | Test | Target | Counterparts | Asserts |
                |---|------|--------|--------------|---------|
                | BB-A19 | `lostRoomCreationIsFoundByItsKey` (`LostResponseVerificationTests`) | FabricSyncTests | a scripted server; the server's keeping of the key checked once against tuwunel by `ServerFactsInteropTests` | Fabric finds the room by its key. |

                """,
            "docs/architecture/10-process-and-notifications.md": """
                # Process and notifications

                ### 2.3 Major modes of the domain reports

                | Mode | Mechanism | Test |
                |------|-----------|------|
                | N4 counts withdrawn elsewhere | C42 | PN-S12 |

                ### 4.2 Tests

                | # | Test | Asserts |
                |---|------|---------|
                | PN-S12 | `ReadElsewhereSystemTests` on the `HostRig` (the PN-S12 scenario) | The agent withdraws what the quit app posted. |

                """,
            "docs/architecture/40-edge-and-surface.md": """
                # Edge and surface

                ### 4.3 Bundle and GUI acceptance

                | ID | Check |
                |----|-------|
                | ES-S6 | PN-P7 (`BundleRoleTests/headlessRoleHoldsNoAppOnlyState` and the report `BundleReportTests/headlessRoleFootprintReport`) run on the bundle against tuwunel (`BundleRoleTests`); the footprint while a data job runs is a figure of the report run (`BundleReportTests`, `scripts/test.sh report`) |

                """,
            "Tests/FabricSyncTests/LostResponseVerificationTests.swift": TraceGeneration.suite(
                "LostResponseVerificationTests", [TraceGeneration.test("lostRoomCreationIsFoundByItsKey", doc: "A lost creation is found.")]),
            "Tests/FabricInteropTests/ServerFactsInteropTests.swift": TraceGeneration.suite(
                "ServerFactsInteropTests",
                [
                    TraceGeneration.test("repeatedKickOfAUserWhoLeftIsRefused", doc: "A repeated kick is refused."),
                    TraceGeneration.test("creationContentKeyIsKeptInTheCreateEvent", doc: "The key is kept in the create event (BB-A19)."),
                ]),
            "Tests/FabricSystemTests/ReadElsewhereSystemTests.swift": TraceGeneration.suite(
                "ReadElsewhereSystemTests",
                [
                    TraceGeneration.test("readElsewhereWithdrawsInEveryLayout", doc: "PN-S10: a receipt withdraws the notification."),
                    TraceGeneration.test("agentMemberWithdrawsWhatTheQuitAppPosted", doc: "PN-S12: the agent withdraws what the app posted."),
                    TraceGeneration.test("localCountsIgnoreInjectedServerCounts", doc: "PN-S31: the server's counts are ignored."),
                ]),
            "Tests/FabricSystemTests/BundleRoleTests.swift": TraceGeneration.suite(
                "BundleRoleTests",
                [
                    TraceGeneration.test("headlessRoleHoldsNoAppOnlyState", doc: "The headless role holds no app-only state."),
                    TraceGeneration.test("agentNoticesAnUpdateOnDisk", doc: "PN-S36: an update on disk is noticed."),
                ]),
            "Tests/FabricSystemTests/BundleReportTests.swift": TraceGeneration.suite(
                "BundleReportTests",
                [
                    TraceGeneration.test("headlessRoleFootprintReport", doc: "The headless role's footprint."),
                    TraceGeneration.test("dataJobFootprintReport", doc: "The footprint while a data job runs."),
                ]),
        ]

        // Act
        let rows = try await TraceGeneration.rows(files)

        // Assert
        #expect(
            rows["ES-S6"]
                == GeneratedTraceRow(tests: ["FabricSystemTests/headlessRoleHoldsNoAppOnlyState", "FabricSystemTests/headlessRoleFootprintReport"], gap: ""))
        #expect(
            rows["BB-A19"]
                == GeneratedTraceRow(
                    tests: ["FabricSyncTests/lostRoomCreationIsFoundByItsKey", "FabricInteropTests/creationContentKeyIsKeptInTheCreateEvent"], gap: ""))
        #expect(
            rows["LAW-3"]
                == GeneratedTraceRow(
                    tests: ["FabricSyncTests/lostRoomCreationIsFoundByItsKey", "FabricInteropTests/creationContentKeyIsKeptInTheCreateEvent"], gap: ""))
        #expect(rows["PN-S12"] == GeneratedTraceRow(tests: ["FabricSystemTests/agentMemberWithdrawsWhatTheQuitAppPosted"], gap: ""))
        #expect(rows["PN-N4"] == GeneratedTraceRow(tests: ["FabricSystemTests/agentMemberWithdrawsWhatTheQuitAppPosted"], gap: ""))
    }

    /// A report suite narrowed to scenarios (AA 14's `AgentAccessReportTests` (`access.connect`, ...)) gives the tests
    /// that record them, never `access.connectedIdle`'s for `access.connect`; a scenario none records is a W15.3 gap;
    /// and a suite written with a possessive and a scenario (AA-P16's `AgentAccessReportTests`' `access.idle`) is a
    /// location that adds nothing.
    @Test func traceGeneratorMapsAReportScenarioToTheTestThatRecordsIt() async throws {
        // Arrange
        let files = [
            "docs/architecture/50-agent-access.md": """
                # Agent access

                ### 0.4 Platform probes

                | # | Probe | Pass | If it fails |
                |---|-------|------|-------------|
                | AA-P16 | `idleListenerAddsNoWakeupOrThread` | No added thread; the footprint A/B is AA-B1's report (`AccessReportTests`' `access.idle`), never this check's. | recorded |

                ## 14. Budgets

                | # | Budget (product target) | Protected by (counted test) | Reported by |
                |---|-------------------------|-----------------------------|-------------|
                | AA-B3 | Waiting: no added wakeups | `pendingWaitsWakeOnlyForTheirDeadlines`: the sleepers are the deadlines | `AccessReportTests` (`access.waiting`) |
                | AA-B11 | Connection cost: 16 connections cost at most 2 MB | `connectionsHoldAFixedCensusEach`: each connection adds the same census | `AccessReportTests` (`access.connect`, the footprint of 16 connections) |

                """,
            "Tests/FabricSystemTests/AccessCountTests.swift": TraceGeneration.suite(
                "AccessCountTests",
                [
                    TraceGeneration.test("idleListenerAddsNoWakeupOrThread", doc: "The idle listener adds no wakeup."),
                    TraceGeneration.test("pendingWaitsWakeOnlyForTheirDeadlines", doc: "Waits wake only for their deadlines."),
                    TraceGeneration.test("connectionsHoldAFixedCensusEach", doc: "Each connection holds the same census."),
                ]),
            "Tests/FabricSystemTests/AccessReportTests.swift": TraceGeneration.suite(
                "AccessReportTests",
                [
                    TraceGeneration.test("idleAgentWithAndWithoutAccessReport", doc: "The idle agent.", body: "record(\"access.idle.cpu\")"),
                    TraceGeneration.test("connectedIdleClientsReport", doc: "Four idle clients.", body: "record(\"access.connectedIdle.cpu\")"),
                    TraceGeneration.test(
                        "sixteenConnectionsFootprintReport", doc: "Sixteen connections.", body: "record(\"access.connect.footprint\")"),
                ]),
        ]

        // Act
        let rows = try await TraceGeneration.rows(files)

        // Assert
        #expect(
            rows["AA-B11"]
                == GeneratedTraceRow(
                    tests: ["FabricSystemTests/connectionsHoldAFixedCensusEach", "FabricSystemTests/sixteenConnectionsFootprintReport"], gap: ""))
        #expect(
            rows["AA-B3"]
                == GeneratedTraceRow(
                    tests: ["FabricSystemTests/pendingWaitsWakeOnlyForTheirDeadlines"],
                    gap: "W15.3: the design names the report scenario `access.waiting` of `AccessReportTests`, which none of its tests records"))
        #expect(rows["AA-P16"] == GeneratedTraceRow(tests: ["FabricSystemTests/idleListenerAddsNoWakeupOrThread"], gap: ""))
    }

    /// A test cell that names a variant of another row ("PN-S18 variant") names a test no file declares: the row lists
    /// none of that row's tests and its Gap names the variant.
    @Test func traceGeneratorGivesAVariantRowAGapNotThatRowsTests() async throws {
        // Arrange
        let files = [
            "docs/architecture/10-process-and-notifications.md": """
                # Process and notifications

                ### 2.3 Major modes of the domain reports

                | Mode | Mechanism | Test |
                |------|-----------|------|
                | V3 ringing does not stop | Stop on every outcome | PN-S18 |
                | V6 glare and busy | ES resolves glare; PN shows `callWaiting` while busy | PN-S18 variant |

                ### 4.2 Tests

                | # | Test | Asserts |
                |---|------|---------|
                | PN-S18 | `ringEndsExactlyOnAnswerCancelOrLifetime` | The ring ends on an answer, a cancel or its lifetime. |

                """,
            "Tests/FabricIntegrationTests/RingMatrixTests.swift": TraceGeneration.suite(
                "RingMatrixTests", [TraceGeneration.test("ringEndsExactlyOnAnswerCancelOrLifetime", doc: "The ring ends.")]),
        ]

        // Act
        let rows = try await TraceGeneration.rows(files)

        // Assert
        #expect(rows["PN-V3"] == GeneratedTraceRow(tests: ["FabricIntegrationTests/ringEndsExactlyOnAnswerCancelOrLifetime"], gap: ""))
        #expect(
            rows["PN-V6"]
                == GeneratedTraceRow(
                    tests: [], gap: "W15.3: the design's test is a PN-S18 variant that no test declares; that row's own tests are not this mode's"))
    }

    /// A row whose tests this trace mapped by hand carries the W15.3 hand gap: a design rule of BB 0.1, whose table has
    /// no test column, and a graph rule that takes BB-A20's tests, which its Enforced-by cell does not name.
    @Test func traceGeneratorGivesEveryHandMappedRuleTheHandGap() async throws {
        // Arrange
        let files = [
            "docs/ARCHITECTURE.md": """
                # Architecture

                ### 4.1 Laws

                | Law | Mechanism | Regression tests |
                |-----|-----------|------------------|
                | 1 Acknowledge only what is durably processed | One acknowledging stream | `ackOnlyAfterTheBatchCommits` |

                """,
            "docs/architecture/00-backbone.md": """
                # Backbone

                ### 0.1 Design rules

                | Rule | Meaning |
                |------|---------|
                | B2. One transaction per external input | Each input is applied by one fenced write transaction. |

                ### 1.2 Graph rules

                | Rule | Statement | Enforced by |
                |------|-----------|-------------|
                | G1 | A target depends only on targets of strictly lower level. | `precondition` in `Package.swift` (F11). |

                ## 11. Backbone acceptance tests

                | # | Test | Target | Counterparts | Asserts |
                |---|------|--------|--------------|---------|
                | BB-A4 | `syncBatchMatrixHoldsAtEveryBoundary` | FabricIntegrationTests | none | Each batch is one transaction. |
                | BB-A20 | `manifestRejectsLayeringViolations` | FabricToolingTests | none | A layering violation fails the manifest. |

                """,
            "Tests/FabricIntegrationTests/BatchTests.swift": TraceGeneration.suite(
                "BatchTests",
                [
                    TraceGeneration.test("syncBatchMatrixHoldsAtEveryBoundary", doc: "Each batch is one transaction."),
                    TraceGeneration.test("ackOnlyAfterTheBatchCommits", doc: "The position moves after the commit."),
                ]),
            "Tests/FabricToolingTests/LayeringTests.swift": TraceGeneration.suite(
                "LayeringTests", [TraceGeneration.test("manifestRejectsLayeringViolations", doc: "A layering violation fails.")]),
        ]

        // Act
        let rows = try await TraceGeneration.rows(files)

        // Assert
        #expect(
            rows["BB-B2"]
                == GeneratedTraceRow(
                    tests: ["FabricIntegrationTests/syncBatchMatrixHoldsAtEveryBoundary", "FabricIntegrationTests/ackOnlyAfterTheBatchCommits"],
                    gap: "W15.3: no document names this requirement's tests; this trace took those of BB-A4, LAW-1 by hand; confirm each fails when it breaks"))
        #expect(
            rows["BB-G1"]
                == GeneratedTraceRow(
                    tests: ["FabricToolingTests/manifestRejectsLayeringViolations"],
                    gap: "W15.3: BB 1.2 does not name BB-A20 for the rule; this trace took its tests by hand, since the rule's `precondition`s are what BB-A20 edits; confirm each fails when it breaks"))
    }

    /// A row takes every test of each row its test column names, whatever its own count: PLAN 3's C23 names two tests
    /// of its own in DC 18.1 and BB-A9 and BB-A14 in ARCHITECTURE 4.2, and lists all of theirs, as law 12 lists all four
    /// of BB-A14's. A lint rule lists every rule test that names it. No count limits a row.
    @Test func traceGeneratorGivesARowEveryTestOfTheRowsItsTestColumnNames() async throws {
        // Arrange
        let files = [
            "docs/PLAN.md": """
                # Plan

                ## 3. Failure-mode regression tests by package

                | Mode | Package |
                |------|---------|
                | C23 | W5.1 |

                """,
            "docs/ARCHITECTURE.md": """
                # Architecture

                ### 4.1 Laws

                | Law | Mechanism | Regression tests |
                |-----|-----------|------------------|
                | 12 Every derived value can be rebuilt | Projections rebuild from primary data | BB-A14 |

                ### 4.2 Critical failure modes

                | Mode | Mechanism | Regression tests |
                |------|-----------|------------------|
                | C23 No self-healing | Anomaly detectors, chunked per-room repair | BB-A9, BB-A14 |

                """,
            "docs/architecture/00-backbone.md": """
                # Backbone

                ### 1.7 Lint rules

                | Rule | Forbids |
                |------|---------|
                | L7 Sample rule | Something the rule forbids. |

                ## 11. Backbone acceptance tests

                | # | Test | Target | Counterparts | Asserts |
                |---|------|--------|--------------|---------|
                | BB-A9 | `quarantinedRoomRepairsWithinOneCycle` | FabricIntegrationTests | tuwunel | A quarantined room is repaired. |
                | BB-A14 | `rebuildEqualsIncrementalForEveryProjection`, `auditDigestsMatchAfterRepair`, `repairedRoomKeepsItsReceipts`, `repairedRoomKeepsItsDrafts` | FabricIntegrationTests | none | A rebuild equals the incremental projection. |

                """,
            "docs/architecture/20-data-core.md": """
                # Data core

                ### 18.1 Critical failure modes

                | Mode | Failure | Fabric mechanism | Why | Regression test |
                |------|---------|------------------|-----|-----------------|
                | C23 | No self-healing | The repair intent | Element repaired per symptom | BB-A14, `corruptedNameEncryptionCountRepairedWithinOneCycle` [T], `backPaginationOfTheSeededStateHistoryMatchesTuwunel` [T N] |

                """,
            "Tests/FabricIntegrationTests/RepairTests.swift": TraceGeneration.suite(
                "RepairTests",
                [
                    TraceGeneration.test("quarantinedRoomRepairsWithinOneCycle", doc: "A quarantined room is repaired."),
                    TraceGeneration.test("rebuildEqualsIncrementalForEveryProjection", doc: "A rebuild equals the projection."),
                    TraceGeneration.test("auditDigestsMatchAfterRepair", doc: "The audit's digests match."),
                    TraceGeneration.test("repairedRoomKeepsItsReceipts", doc: "Receipts survive a repair."),
                    TraceGeneration.test("repairedRoomKeepsItsDrafts", doc: "Drafts survive a repair."),
                    TraceGeneration.test("corruptedNameEncryptionCountRepairedWithinOneCycle", doc: "A corrupted count is repaired."),
                    TraceGeneration.test("backPaginationOfTheSeededStateHistoryMatchesTuwunel", doc: "The history matches tuwunel's."),
                ]),
            "Tests/FabricToolingTests/LintSampleRuleTests.swift": TraceGeneration.suite(
                "LintSampleRuleTests",
                ["first", "second", "third", "fourth", "fifth", "sixth"].map {
                    TraceGeneration.test("\($0)SampleRuleCaseIsFound", doc: "A case of the rule.", body: "let rule = \"L7\"")
                }),
        ]
        let bbA14 = [
            "FabricIntegrationTests/rebuildEqualsIncrementalForEveryProjection", "FabricIntegrationTests/auditDigestsMatchAfterRepair",
            "FabricIntegrationTests/repairedRoomKeepsItsReceipts", "FabricIntegrationTests/repairedRoomKeepsItsDrafts",
        ]

        // Act
        let rows = try await TraceGeneration.rows(files)

        // Assert
        #expect(
            rows["C23"]
                == GeneratedTraceRow(
                    tests: [
                        "FabricIntegrationTests/corruptedNameEncryptionCountRepairedWithinOneCycle",
                        "FabricIntegrationTests/backPaginationOfTheSeededStateHistoryMatchesTuwunel",
                        "FabricIntegrationTests/quarantinedRoomRepairsWithinOneCycle",
                    ] + bbA14, gap: ""))
        #expect(rows["LAW-12"] == GeneratedTraceRow(tests: bbA14, gap: ""))
        #expect(
            rows["BB-L7"]
                == GeneratedTraceRow(
                    tests: ["fifth", "first", "fourth", "second", "sixth", "third"].map { "FabricToolingTests/\($0)SampleRuleCaseIsFound" },
                    gap: ""))
    }

    /// A suite right after a named test says where that test lives and adds none of its other tests, in square brackets
    /// (DC 18.3's `scrolling...` [unit, `TimelineModelWindowTests`: ...]) and after "in" (`name` in `Suite`); a suite
    /// named whole gives every one of its tests, however many it holds.
    @Test func traceGeneratorTakesASuiteAfterANamedTestAsWhereItLives() async throws {
        // Arrange
        let files = [
            "docs/architecture/20-data-core.md": """
                # Data core

                ### 18.3 Major modes of DC's domains

                | Domain, mode | Mechanism | Test |
                |--------------|-----------|------|
                | Timeline: unbounded memory | Windows of at most 400 rows. | `scrollingUpGrowsTheWindowToFourHundredRowsThenMovesIt` [unit, `TimelineModelWindowTests`: the window never holds more than 400 rows] |

                """,
            "docs/architecture/10-process-and-notifications.md": """
                # Process and notifications

                ### 4.2 Tests

                | # | Test | Asserts |
                |---|------|---------|
                | PN-S5 | `awakeOutageIsCaughtUpOnce` in `OutageSystemTests` | An awake outage is caught up once. |
                | PN-S40 | `CatchUpMatrixTests` | Every catch-up holds. |

                """,
            "Tests/FabricPresentationTests/TimelineModelWindowTests.swift": TraceGeneration.suite(
                "TimelineModelWindowTests",
                [
                    TraceGeneration.test("scrollingUpGrowsTheWindowToFourHundredRowsThenMovesIt", doc: "The window grows, then moves."),
                    TraceGeneration.test("jumpingToTheLiveEdgeResetsTheWindow", doc: "A jump resets the window."),
                ]),
            "Tests/FabricSystemTests/OutageSystemTests.swift": TraceGeneration.suite(
                "OutageSystemTests",
                [
                    TraceGeneration.test("awakeOutageIsCaughtUpOnce", doc: "An awake outage is caught up once."),
                    TraceGeneration.test("outageLongerThanTheHorizonIsSummarised", doc: "A long outage is summarised."),
                ]),
            "Tests/FabricSystemTests/CatchUpMatrixTests.swift": TraceGeneration.suite(
                "CatchUpMatrixTests",
                ["One", "Two", "Three", "Four", "Five", "Six", "Seven"].map {
                    TraceGeneration.test("catchUpOfRoom\($0)HoldsItsEpisode", doc: "A catch-up holds its episode.")
                }),
        ]

        // Act
        let rows = try await TraceGeneration.rows(files)

        // Assert
        #expect(rows["DC-M1"] == GeneratedTraceRow(tests: ["FabricPresentationTests/scrollingUpGrowsTheWindowToFourHundredRowsThenMovesIt"], gap: ""))
        #expect(rows["PN-S5"] == GeneratedTraceRow(tests: ["FabricSystemTests/awakeOutageIsCaughtUpOnce"], gap: ""))
        #expect(
            rows["PN-S40"]
                == GeneratedTraceRow(
                    tests: ["Five", "Four", "One", "Seven", "Six", "Three", "Two"].map { "FabricSystemTests/catchUpOfRoom\($0)HoldsItsEpisode" },
                    gap: ""))
    }

    /// A budget whose gating cell names the package that still owes its count ("(owed by run-17 S-CALLS)", PN 1.15's
    /// call ring) owes a count test: its Gap names the test and the package, never "no test found".
    @Test func traceGeneratorNamesThePackageThatOwesABudgetsCount() async throws {
        // Arrange
        let files = [
            "docs/architecture/10-process-and-notifications.md": """
                # Process and notifications

                ### 1.15 Budgets and agent resource limits

                | Metric | Budget | Protected by (gating count) | Reported by |
                |--------|--------|-----------------------------|-------------|
                | Call invite with key present to ring add | p95 1 s | A key inside the grace rings at the exact instant of the manual clock (owed by run-17 S-CALLS) | the release report |

                """
        ]

        // Act
        let rows = try await TraceGeneration.rows(files)

        // Assert
        #expect(
            rows["PN-BUD1"]
                == GeneratedTraceRow(
                    tests: [],
                    gap: "W15.3: the design owes a count test (run-17 S-CALLS): A key inside the grace rings at the exact instant of the manual clock (owed by run-17 S-CALLS)"))
    }

    /// A row id in a test column gives that row's tests only when it stands on its own: in its own bracket after prose
    /// (PN 1.15's "no such thread (BB-A28)"), as a budget's count ("ES-B16's count", "`name` and ES-B16's other
    /// counts"). An id that says where a named test or scenario lives, or gives context, is a mention as the prose's
    /// are, so a row with two tests of its own lists none of its tests and one with fewer lists them with the W15.3 gap:
    /// a possessive before a named test (BB-A6's "PN-S3's `handover...`", C78's "ES-B14's count (`name`)"), an id
    /// beside a named test in one bracket ("(BB-A6, `name`)") or right before one ("cycles: PN-S28c `name`"), and an id
    /// after a named scenario or test in its clause ("`app.mediaScroll` is its report (ES-S4)", "`AppGuiReportTests`
    /// runs the `app.*` scenarios of ES-B14 and ES-B16"). So is any id in a bracket that opens after a named test,
    /// wherever it sits in that bracket or in a bracket inside it (ES law 14's "`name` (with PN, PN-S18)", C80's
    /// "`name` (class and thread censuses; also ES-S6 of 4.3)" and "`name` (over handovers; the census of the agent
    /// (PN-S28))"), so law 14 and C80 list only their own two tests each. An id with a narrower noun ("I C52 wake
    /// test") hands the row part of its tests, so a row without tests of its own lists them with that gap too (the
    /// next test has the rest).
    @Test func traceGeneratorTakesARowIdInATestColumnAsItsTestsOnlyWhenItStandsOnItsOwn() async throws {
        // Arrange
        let files = [
            "docs/PLAN.md": """
                # Plan

                ## 3. Failure-mode regression tests by package

                | Mode | Package |
                |------|---------|
                | C52 | W5.1 |
                | C78 | W12.1 |
                | C80 | W12.1 |
                | C83 | W12.1 |

                """,
            "docs/ARCHITECTURE.md": """
                # Architecture

                ### 4.1 Laws

                | Law | Mechanism | Regression tests |
                |-----|-----------|------------------|

                ### 4.2 Critical failure modes

                | Mode | Mechanism | Regression tests |
                |------|-----------|------------------|
                | C52 Sleep and wake | Network epochs | `wakeCancelsBlackHoledLongPollAndReissues` |
                | C78 Work proportional to history | Rows are O(visible) | ES-B14's count (`inlineImageInterestFollowsTheRows`); `app.mediaScroll` is its report (ES-S4); `mediaSourceLifetimeEndsWithItsWindow` |
                | C80 Agent leaks | Three layers | `AgentBundleGuiTests/headlessRoleHoldsNoAppOnlyStateIdleAndAfterACatchUp` (class and thread censuses; also ES-S6 of 4.3), `handoversLeaveNoResidueInTheAgent` (over handovers; the census of the agent (PN-S28)) |
                | C83 Cold launch O(account) | One indexed query | `firstFrameMakesZeroRequests` and ES-B16's other counts |

                """,
            "docs/architecture/00-backbone.md": """
                # Backbone

                ## 11. Backbone acceptance tests

                | # | Test | Target | Counterparts | Asserts |
                |---|------|--------|--------------|---------|
                | BB-A6 | `handoversKeepAtMostOneSyncInFlight`; every case of PN-S3's `handoverAtEveryPipelinePointLosesAndDuplicatesNothing` asserts the same bound | FabricSystemTests | none | One sync in flight. |
                | BB-A28 | `agentRoleCreatesNoAppOnlyState` | FabricSystemTests | none | No app-only state. |

                """,
            "docs/architecture/10-process-and-notifications.md": """
                # Process and notifications

                ### 1.15 Budgets and agent resource limits

                | Metric | Budget | Protected by (gating count) | Reported by |
                |--------|--------|-----------------------------|-------------|
                | App quit to the agent's first batch | p95 1 s | The agent owns at the next generation (BB-A6, `handoversKeepAtMostOneSyncInFlight`) and replaces a dead app (`deadAppIsReplacedByTheStandingAgent`) | the release report |
                | Agent memory | flat census | Equal after N and 2N cycles: PN-S28c `idleHoursLeaveNoResidue`; the composition back at its baseline (`compositionIsBackAtItsBaselineAfterAQuit`) | the release report |
                | Headless role | under 25 MB | No WebRTC or UI class and no such thread (BB-A28) | the release report |

                ### 4.2 Tests

                | # | Test | Asserts |
                |---|------|---------|
                | PN-S3 | `handoverAtEveryPipelinePointLosesAndDuplicatesNothing` | Nothing is lost or duplicated. |
                | PN-S18 | `ringEndsExactlyOnAnswerCancelOrLifetime`, `ringEndsAtOnceOnAnAnswerElsewhereOrAHangup` | The ring ends. |
                | PN-S28 | `handoversLeaveNoResidue`, `handoverResidueCensusIsAtItsBaseline` | Handovers leave no residue. |
                | PN-S28c | `idleHoursLeaveNoResidue` | Idle hours leave no residue. |

                """,
            "docs/architecture/40-edge-and-surface.md": """
                # Edge and surface

                ### 1.10 Performance budgets

                | ID | Metric | Protected by (gating count) |
                |----|--------|-----------------------------|
                | ES-B14 | Media scroll | Interest follows the rows (`inlineImageInterestFollowsTheRows`) |
                | ES-B16 | One application per frame | `catchUpAppliesAtMostOnceToTheUIPerFrame` |
                | ES-B18 (reporting) | First sign-in | The main-thread clause is ES-B16's count |

                ### 2.2 Laws in scope

                | Law | ES mechanism | Test |
                |-----|--------------|------|
                | 14 Monotonic time, server freshness | Breakers on ContinuousClock | S `CallSystemTests/skewedLiveRingEndsAtItsLifetimeLessItsBoundedAge` (with PN, PN-S18); U `ClassifierTests/retryAfterHttpDateUsesServerDate` |

                ### 2.3 Major modes of the ES domains

                | Mode | Mechanism | Test |
                |------|-----------|------|
                | DESKTOP-03 sleep and network changes | Network epochs | I C52 wake test |

                ### 4.3 Bundle and GUI acceptance

                | ID | Check |
                |----|-------|
                | ES-S4 | `AppGuiReportTests` runs the `app.*` scenarios of ES-B14 and ES-B16 on the bench bundle; the gating counts are 1.10's tests |
                | ES-S6 | `headlessRoleOwnsNoWindowAndRunsProhibited` on the bench bundle |

                """,
            "Tests/FabricSystemTests/HandoverTests.swift": TraceGeneration.suite(
                "HandoverTests",
                [
                    TraceGeneration.test("handoversKeepAtMostOneSyncInFlight", doc: "One sync in flight."),
                    TraceGeneration.test("handoverAtEveryPipelinePointLosesAndDuplicatesNothing", doc: "Every point."),
                    TraceGeneration.test("everyPointAHandoverReachesHasHandoverCases", doc: "PN-S3: every point has its cases."),
                    TraceGeneration.test("deadAppIsReplacedByTheStandingAgent", doc: "A dead app is replaced."),
                    TraceGeneration.test("agentRoleCreatesNoAppOnlyState", doc: "No app-only state."),
                    TraceGeneration.test("idleHoursLeaveNoResidue", doc: "No residue."),
                    TraceGeneration.test("heldLinesLeaveTheCensusAtItsBaseline", doc: "PN-S28c: held lines leave no residue."),
                    TraceGeneration.test("compositionIsBackAtItsBaselineAfterAQuit", doc: "The composition is back at its baseline."),
                    TraceGeneration.test("handoversLeaveNoResidueInTheAgent", doc: "No residue in the agent."),
                    TraceGeneration.test("handoversLeaveNoResidue", doc: "No residue."),
                    TraceGeneration.test("handoverResidueCensusIsAtItsBaseline", doc: "The census is at its baseline."),
                ]),
            "Tests/FabricSystemTests/Sample/CallSystemTests.swift": TraceGeneration.suite(
                "CallSystemTests",
                [
                    TraceGeneration.test("skewedLiveRingEndsAtItsLifetimeLessItsBoundedAge", doc: "A skewed ring ends on time."),
                    TraceGeneration.test("ringEndsAtOnceOnAnAnswerElsewhereOrAHangup", doc: "The ring ends at once."),
                ]),
            "Tests/FabricNetTests/Sample/ClassifierTests.swift": TraceGeneration.suite(
                "ClassifierTests", [TraceGeneration.test("retryAfterHttpDateUsesServerDate", doc: "Retry-After uses the server's date.")]),
            "Tests/FabricIntegrationTests/Sample/RingTests.swift": TraceGeneration.suite(
                "RingTests", [TraceGeneration.test("ringEndsExactlyOnAnswerCancelOrLifetime", doc: "The ring ends exactly.")]),
            "Tests/FabricSystemTests/Sample/AgentBundleGuiTests.swift": TraceGeneration.suite(
                "AgentBundleGuiTests",
                [
                    TraceGeneration.test("headlessRoleHoldsNoAppOnlyStateIdleAndAfterACatchUp", doc: "No app-only state."),
                    TraceGeneration.test("headlessRoleOwnsNoWindowAndRunsProhibited", doc: "No window."),
                ]),
            "Tests/FabricIntegrationTests/WakeTests.swift": TraceGeneration.suite(
                "WakeTests",
                [
                    TraceGeneration.test("wakeCancelsBlackHoledLongPollAndReissues", doc: "A wake cancels the long poll."),
                    TraceGeneration.test("errorSequenceKeepsSyncing", doc: "C52: an error sequence keeps syncing."),
                ]),
            "Tests/FabricUITests/TimelineTests.swift": TraceGeneration.suite(
                "TimelineTests",
                [
                    TraceGeneration.test("inlineImageInterestFollowsTheRows", doc: "Interest follows the rows."),
                    TraceGeneration.test("inlineImagesDecodeAtDisplaySize", doc: "ES-B14: images decode at display size."),
                    TraceGeneration.test("mediaSourceLifetimeEndsWithItsWindow", doc: "A source ends with its window."),
                    TraceGeneration.test("catchUpAppliesAtMostOnceToTheUIPerFrame", doc: "One application per frame."),
                    TraceGeneration.test("firstFrameMakesZeroRequests", doc: "The first frame makes no request."),
                ]),
            "Tests/FabricSystemTests/AppGuiReportTests.swift": TraceGeneration.suite(
                "AppGuiReportTests",
                [
                    TraceGeneration.test("appMediaScrollReport", doc: "The media scroll.", body: "record(\"app.mediaScroll\")"),
                    TraceGeneration.test("appColdLaunchReport", doc: "The cold launch.", body: "record(\"app.coldLaunch\")"),
                ]),
        ]

        // Act
        let rows = try await TraceGeneration.rows(files)

        // Assert
        let mentioned = "W15.3: tests of a row its text mentions; confirm each fails when it breaks"
        #expect(
            rows["BB-A6"]
                == GeneratedTraceRow(
                    tests: ["FabricSystemTests/handoversKeepAtMostOneSyncInFlight", "FabricSystemTests/handoverAtEveryPipelinePointLosesAndDuplicatesNothing"],
                    gap: ""))
        #expect(
            rows["PN-BUD1"]
                == GeneratedTraceRow(
                    tests: ["FabricSystemTests/handoversKeepAtMostOneSyncInFlight", "FabricSystemTests/deadAppIsReplacedByTheStandingAgent"], gap: ""))
        #expect(
            rows["PN-BUD2"]
                == GeneratedTraceRow(tests: ["FabricSystemTests/idleHoursLeaveNoResidue", "FabricSystemTests/compositionIsBackAtItsBaselineAfterAQuit"], gap: ""))
        #expect(rows["PN-BUD3"] == GeneratedTraceRow(tests: ["FabricSystemTests/agentRoleCreatesNoAppOnlyState"], gap: ""))
        #expect(
            rows["ES-DESKTOP-03"]
                == GeneratedTraceRow(
                    tests: ["FabricIntegrationTests/wakeCancelsBlackHoledLongPollAndReissues", "FabricIntegrationTests/errorSequenceKeepsSyncing"],
                    gap: mentioned))
        #expect(
            rows["ES-S4"] == GeneratedTraceRow(tests: ["FabricSystemTests/appColdLaunchReport", "FabricSystemTests/appMediaScrollReport"], gap: ""))
        #expect(
            rows["C78"]
                == GeneratedTraceRow(
                    tests: ["FabricUITests/inlineImageInterestFollowsTheRows", "FabricUITests/mediaSourceLifetimeEndsWithItsWindow"], gap: ""))
        #expect(rows["ES-B18"] == GeneratedTraceRow(tests: ["FabricUITests/catchUpAppliesAtMostOnceToTheUIPerFrame"], gap: ""))
        #expect(
            rows["C83"]
                == GeneratedTraceRow(tests: ["FabricUITests/firstFrameMakesZeroRequests", "FabricUITests/catchUpAppliesAtMostOnceToTheUIPerFrame"], gap: ""))
        #expect(
            rows["ES-LAW-14"]
                == GeneratedTraceRow(tests: ["FabricSystemTests/skewedLiveRingEndsAtItsLifetimeLessItsBoundedAge", "FabricNetTests/retryAfterHttpDateUsesServerDate"], gap: ""))
        #expect(
            rows["C80"]
                == GeneratedTraceRow(
                    tests: ["FabricSystemTests/headlessRoleHoldsNoAppOnlyStateIdleAndAfterACatchUp", "FabricSystemTests/handoversLeaveNoResidueInTheAgent"], gap: ""))
    }

    /// A row id whose own words in a test column name part of that row's tests and no test of it hands the row those
    /// tests: a row with two tests of its own lists every test of the named row too, with the W15.3 gap for tests of a
    /// row its text mentions. The forms: "<noun> tests of <id>" (ES 2.1's C75: "I thumbnail and key-query tests of
    /// C51", and law 5's "the wake tests of C52"), "<id>'s <noun>" other than a count (BB-A7's "PN-S3's cases at
    /// `sync.afterParse` ...", PN-S46's "PN-T14's quarantine, repair and coalescing interleavings") and a narrower noun
    /// ("I C52 wake test"). The same words with the test they mean named after them only locate it, so the row lists
    /// that test alone: "the key-query tests of C51 (`name`)", "PN-S28b's report (`name`)", "C52 wake test (`name`)".
    /// In a bracket that opens after a named test they only say what that test covers, so C41's "`name` (C8's, above:
    /// ...)" hands it none of C8's tests.
    @Test func traceGeneratorGivesARowTheTestsOfARowItsTestColumnHandsItPartOfWithTheMentionsGap() async throws {
        // Arrange
        let files = [
            "docs/PLAN.md": """
                # Plan

                ## 3. Failure-mode regression tests by package

                | Mode | Package |
                |------|---------|
                | C8 | W5.1 |
                | C41 | W5.1 |
                | C51 | W5.1 |
                | C52 | W5.1 |
                | C53 | W5.1 |
                | C54 | W5.1 |
                | C75 | W12.1 |
                | C76 | W12.1 |
                | C80 | W12.1 |

                """,
            "docs/ARCHITECTURE.md": """
                # Architecture

                ### 4.1 Laws

                | Law | Mechanism | Regression tests |
                |-----|-----------|------------------|
                | 5 A wake is a new network epoch | Network epochs | `lawWakeEpochIsCountedOnce`, `lawWakeEpochIsLoggedOnce`; the wake tests of C52 |

                ### 4.2 Critical failure modes

                | Mode | Mechanism | Regression tests |
                |------|-----------|------------------|
                | C8 Handover loses or duplicates | One owner | `everyCutSendIsSentOnce`, `everyCutSendIsSentByItsFinisher` |
                | C41 Megolm index reuse | Only the owner encrypts | `handoverAtEverySendPointNeverReusesAnIndexOrChain` (C8's, above: each cut send is sent once, by whichever owner finished it), `replayedEventShownOnceNeverFlagged` |
                | C51 Missing retries | Breakers | `deadRemoteServerYieldsAtMostTwoKeyQueries`, `thumbnailAnswering500IsRequestedAtMostFiveTimesPerHour` |
                | C52 Sleep and wake | Network epochs | `wakeCancelsBlackHoledLongPollAndReissues`, `interfaceChangeReissuesTheLongPollAtOnce` |
                | C53 Lost wake | Epochs | `epochChangeNeverRestartsAFlowingBody`, `wakeCancelsTheRequestIssuedBeforeSleep`; I C52 wake test |
                | C54 Missed wake | Epochs | `epochCountsEachInterfaceChange`, `epochLogsEachWakeOfTheMac`; C52 wake test (`wakeCancelsBlackHoledLongPollAndReissues`) |
                | C75 Request storms | Admission | S `idleRequestsAreExactlyOneLongPollPerPeriod`; I `paginateLineFillsTheVisibleGap`; I thumbnail and key-query tests of C51 |
                | C76 Retry storms | Admission | `retryStormIsPausedByTheBreaker`, `retryStormIsLoggedOnlyOnce`; the key-query tests of C51 (`deadRemoteServerYieldsAtMostTwoKeyQueries`) |
                | C80 Agent leaks | Three layers | `headlessRoleHoldsNoAppOnlyState`, `handoversLeaveNoResidueInTheAgent`, with the footprint over hours as PN-S28b's report (`agentFootprintStaysFlatOverHours`) |

                """,
            "docs/architecture/00-backbone.md": """
                # Backbone

                ## 11. Backbone acceptance tests

                | # | Test | Target | Counterparts | Asserts |
                |---|------|--------|--------------|---------|
                | BB-A7 | `newOwnerDecryptsARotatedRoomKeyAroundAYield`, `agentReceivedOlmSessionUsedByAppAfterHandover`; the Olm steps of a batch are PN-S3's cases at `sync.afterParse` and `e2ee.afterToDevice` | FabricSystemTests | none | The new owner decrypts. |

                """,
            "docs/architecture/10-process-and-notifications.md": """
                # Process and notifications

                ### 4.2 Tests

                | # | Test | Asserts |
                |---|------|---------|
                | PN-T14 | `horizonEligibilityIsPlacementOnce`, `mentionRacingABootstrapChunkIsNotifiedOnce` | Each mention once. |
                | PN-S3 | `handoverAtEveryPipelinePointLosesAndDuplicatesNothing`, `everyPointAHandoverReachesHasHandoverCases` | Nothing is lost. |
                | PN-S28b | `agentFootprintStaysFlatOverHours`, `agentFootprintStaysFlatAfterACatchUp` | A flat footprint. |
                | PN-S46 | `mentionsPlacedByARepairAndALiveSegmentAreNotifiedOnce` and `quarantinedMentionIsNotifiedOnceByAFill` and PN-T14's quarantine, repair and coalescing interleavings (CR-W13-84) | Each mention once. |

                """,
            "Tests/FabricIntegrationTests/Sample/StormTests.swift": TraceGeneration.suite(
                "StormTests",
                [
                    TraceGeneration.test("deadRemoteServerYieldsAtMostTwoKeyQueries", doc: "Two key queries at most."),
                    TraceGeneration.test("thumbnailAnswering500IsRequestedAtMostFiveTimesPerHour", doc: "Five requests an hour."),
                    TraceGeneration.test("idleRequestsAreExactlyOneLongPollPerPeriod", doc: "One long poll."),
                    TraceGeneration.test("paginateLineFillsTheVisibleGap", doc: "The gap is filled."),
                    TraceGeneration.test("retryStormIsPausedByTheBreaker", doc: "The breaker pauses."),
                    TraceGeneration.test("retryStormIsLoggedOnlyOnce", doc: "One log line."),
                ]),
            "Tests/FabricIntegrationTests/Sample/WakeTests.swift": TraceGeneration.suite(
                "WakeTests",
                [
                    TraceGeneration.test("wakeCancelsBlackHoledLongPollAndReissues", doc: "A wake cancels the long poll."),
                    TraceGeneration.test("interfaceChangeReissuesTheLongPollAtOnce", doc: "An interface change reissues."),
                    TraceGeneration.test("epochChangeNeverRestartsAFlowingBody", doc: "A flowing body is kept."),
                    TraceGeneration.test("wakeCancelsTheRequestIssuedBeforeSleep", doc: "The old request is cancelled."),
                    TraceGeneration.test("epochCountsEachInterfaceChange", doc: "Each change counts."),
                    TraceGeneration.test("epochLogsEachWakeOfTheMac", doc: "Each wake is logged."),
                    TraceGeneration.test("lawWakeEpochIsCountedOnce", doc: "The epoch counts once."),
                    TraceGeneration.test("lawWakeEpochIsLoggedOnce", doc: "The epoch is logged once."),
                ]),
            "Tests/FabricSystemTests/Sample/HandoverTests.swift": TraceGeneration.suite(
                "HandoverTests",
                [
                    TraceGeneration.test("newOwnerDecryptsARotatedRoomKeyAroundAYield", doc: "The new owner decrypts."),
                    TraceGeneration.test("agentReceivedOlmSessionUsedByAppAfterHandover", doc: "The session is used."),
                    TraceGeneration.test("handoverAtEveryPipelinePointLosesAndDuplicatesNothing", doc: "Every point."),
                    TraceGeneration.test("everyPointAHandoverReachesHasHandoverCases", doc: "Every point has its cases."),
                    TraceGeneration.test("headlessRoleHoldsNoAppOnlyState", doc: "No app-only state."),
                    TraceGeneration.test("handoversLeaveNoResidueInTheAgent", doc: "No residue."),
                    TraceGeneration.test("agentFootprintStaysFlatOverHours", doc: "Flat over hours."),
                    TraceGeneration.test("agentFootprintStaysFlatAfterACatchUp", doc: "Flat after a catch-up."),
                    TraceGeneration.test("everyCutSendIsSentOnce", doc: "Each cut send is sent once."),
                    TraceGeneration.test("everyCutSendIsSentByItsFinisher", doc: "The owner that finished it sends it."),
                    TraceGeneration.test("handoverAtEverySendPointNeverReusesAnIndexOrChain", doc: "No index is reused."),
                    TraceGeneration.test("replayedEventShownOnceNeverFlagged", doc: "A replay is shown once."),
                ]),
            "Tests/FabricNotifyTests/Sample/WriterOrderTests.swift": TraceGeneration.suite(
                "WriterOrderTests",
                [
                    TraceGeneration.test("horizonEligibilityIsPlacementOnce", doc: "Placement once."),
                    TraceGeneration.test("mentionRacingABootstrapChunkIsNotifiedOnce", doc: "Once against a chunk."),
                    TraceGeneration.test("mentionsPlacedByARepairAndALiveSegmentAreNotifiedOnce", doc: "Once in any order."),
                    TraceGeneration.test("quarantinedMentionIsNotifiedOnceByAFill", doc: "Once by a fill."),
                ]),
        ]
        let c51 = ["FabricIntegrationTests/deadRemoteServerYieldsAtMostTwoKeyQueries", "FabricIntegrationTests/thumbnailAnswering500IsRequestedAtMostFiveTimesPerHour"]
        let c52 = ["FabricIntegrationTests/wakeCancelsBlackHoledLongPollAndReissues", "FabricIntegrationTests/interfaceChangeReissuesTheLongPollAtOnce"]

        // Act
        let rows = try await TraceGeneration.rows(files)

        // Assert
        let mentioned = "W15.3: tests of a row its text mentions; confirm each fails when it breaks"
        #expect(
            rows["C75"]
                == GeneratedTraceRow(
                    tests: ["FabricIntegrationTests/idleRequestsAreExactlyOneLongPollPerPeriod", "FabricIntegrationTests/paginateLineFillsTheVisibleGap"] + c51,
                    gap: mentioned))
        #expect(
            rows["LAW-5"]
                == GeneratedTraceRow(
                    tests: ["FabricIntegrationTests/lawWakeEpochIsCountedOnce", "FabricIntegrationTests/lawWakeEpochIsLoggedOnce"] + c52, gap: mentioned))
        #expect(
            rows["BB-A7"]
                == GeneratedTraceRow(
                    tests: [
                        "FabricSystemTests/newOwnerDecryptsARotatedRoomKeyAroundAYield", "FabricSystemTests/agentReceivedOlmSessionUsedByAppAfterHandover",
                        "FabricSystemTests/handoverAtEveryPipelinePointLosesAndDuplicatesNothing", "FabricSystemTests/everyPointAHandoverReachesHasHandoverCases",
                    ], gap: mentioned))
        #expect(
            rows["PN-S46"]
                == GeneratedTraceRow(
                    tests: [
                        "FabricNotifyTests/mentionsPlacedByARepairAndALiveSegmentAreNotifiedOnce", "FabricNotifyTests/quarantinedMentionIsNotifiedOnceByAFill",
                        "FabricNotifyTests/horizonEligibilityIsPlacementOnce", "FabricNotifyTests/mentionRacingABootstrapChunkIsNotifiedOnce",
                    ], gap: mentioned))
        #expect(
            rows["C53"]
                == GeneratedTraceRow(
                    tests: ["FabricIntegrationTests/epochChangeNeverRestartsAFlowingBody", "FabricIntegrationTests/wakeCancelsTheRequestIssuedBeforeSleep"] + c52,
                    gap: mentioned))
        #expect(
            rows["C76"]
                == GeneratedTraceRow(
                    tests: [
                        "FabricIntegrationTests/retryStormIsPausedByTheBreaker", "FabricIntegrationTests/retryStormIsLoggedOnlyOnce",
                        "FabricIntegrationTests/deadRemoteServerYieldsAtMostTwoKeyQueries",
                    ], gap: ""))
        #expect(
            rows["C80"]
                == GeneratedTraceRow(
                    tests: [
                        "FabricSystemTests/headlessRoleHoldsNoAppOnlyState", "FabricSystemTests/handoversLeaveNoResidueInTheAgent",
                        "FabricSystemTests/agentFootprintStaysFlatOverHours",
                    ], gap: ""))
        #expect(
            rows["C54"]
                == GeneratedTraceRow(
                    tests: [
                        "FabricIntegrationTests/epochCountsEachInterfaceChange", "FabricIntegrationTests/epochLogsEachWakeOfTheMac",
                        "FabricIntegrationTests/wakeCancelsBlackHoledLongPollAndReissues",
                    ], gap: ""))
        #expect(
            rows["C41"]
                == GeneratedTraceRow(
                    tests: ["FabricSystemTests/handoverAtEverySendPointNeverReusesAnIndexOrChain", "FabricSystemTests/replayedEventShownOnceNeverFlagged"],
                    gap: ""))
    }

    /// BB 9.1's budget table, the single source of every budget, gives `BB-BUD<n>` rows (its laws above are not
    /// budgets) whose tests are those of their "Protected by" cell; one that names another row of the table by its name
    /// ("the Main thread row's count") takes that row's tests, and one that only points at a subsystem's tests ("DC, ES
    /// tests (counts)") takes those of the subsystem's row by hand, with the W15.3 hand gap. DC 10.6's queries give
    /// `DC-Q<n>`: a query whose count test is owed lists no test the words after "until a count test lands" name, and a
    /// report-only query that no scenario measures says so.
    @Test func traceGeneratorReadsTheBackbonesBudgetsAndTheDataCoresQueries() async throws {
        // Arrange
        let files = [
            "docs/architecture/00-backbone.md": """
                # Backbone

                ### 9.1 The 24 laws

                | Law | Backbone mechanism | Left to |
                |-----|--------------------|---------|
                | 20 Every resource has an owner | Byte-capped caches (`FenceCheckWorkTests`). | PN |

                | Budget | Value | Protected by (gating count) | Reported by |
                |--------|-------|-----------------------------|-------------|
                | Fence check | under 5 µs | `FenceCheckWorkTests`: the check's statement work is constant per transaction | FabricBench `store.fence` |
                | Main thread | no store call on the main actor | At most one application per frame (`catchUpAppliesAtMostOnceToTheUIPerFrame`) | signposts |
                | Timeline window | at most 400 items, pages of 100 | DC, ES tests (counts) | |
                | *Reported:* first sign-in | first 60 rooms in 10 s | The main-thread clause is the Main thread row's count; no other clause gates | the release report |
                | Store size per event | at most 3× raw bytes | none: a storage figure, not work | DC storage report |

                """,
            "docs/architecture/20-data-core.md": """
                # Data core

                ### 10.6 Queries

                | Query | Statement shape | Target (reported) | Protected by (gating count) |
                |-------|-----------------|-------------------|-----------------------------|
                | Filtered list | the first page with predicates | 10 ms | *Report only* until a count test lands (CR-W13-123): `room_list_entry` is not among the tables the plan check refuses to scan (`StatementPlanTests/hotStatementsNeverScanLargeTables`) |
                | First page (launch) | `room_list_entry` ordered by `sort_key` | 5 ms | The same steps at three sizes (`firstPageStepsAreEqualAtThreeSizes`) |
                | Section badges | `SUM(...)` over the predicates | 5 ms | *Report only* (CR-W13-123): a badge sums every room it selects; no report scenario measures it yet |

                ### 18.3 Major modes of DC's domains

                | Domain, mode | Mechanism | Test |
                |--------------|-----------|------|
                | Timeline: unbounded memory | Windows of at most 400 rows (backbone 9.1). | `scrollingUpGrowsTheWindowToFourHundredRows` |

                """,
            "Tests/FabricStoreTests/Sample/FenceCheckWorkTests.swift": TraceGeneration.suite(
                "FenceCheckWorkTests",
                [
                    TraceGeneration.test("fenceCheckSeeksTheOwnershipRowByItsIntegerKey", doc: "The check seeks one row."),
                    TraceGeneration.test("writesRunOnlyTheirTransactionControlScripts", doc: "Writes run only their scripts."),
                ]),
            "Tests/FabricSyncTests/Sample/StatementPlanTests.swift": TraceGeneration.suite(
                "StatementPlanTests",
                [
                    TraceGeneration.test("hotStatementsNeverScanLargeTables", doc: "No hot statement scans a large table."),
                    TraceGeneration.test("firstPageStepsAreEqualAtThreeSizes", doc: "The first page's steps are equal."),
                ]),
            "Tests/FabricUITests/TimelineTests.swift": TraceGeneration.suite(
                "TimelineTests",
                [
                    TraceGeneration.test("catchUpAppliesAtMostOnceToTheUIPerFrame", doc: "One application per frame."),
                    TraceGeneration.test("scrollingUpGrowsTheWindowToFourHundredRows", doc: "The window grows to 400 rows."),
                ]),
        ]

        // Act
        let rows = try await TraceGeneration.rows(files)

        // Assert
        #expect(
            rows["BB-BUD1"]
                == GeneratedTraceRow(
                    tests: ["FabricStoreTests/fenceCheckSeeksTheOwnershipRowByItsIntegerKey", "FabricStoreTests/writesRunOnlyTheirTransactionControlScripts"],
                    gap: ""))
        #expect(rows["BB-BUD2"] == GeneratedTraceRow(tests: ["FabricUITests/catchUpAppliesAtMostOnceToTheUIPerFrame"], gap: ""))
        #expect(
            rows["BB-BUD3"]
                == GeneratedTraceRow(
                    tests: ["FabricUITests/scrollingUpGrowsTheWindowToFourHundredRows"],
                    gap: "W15.3: the design names only \"DC, ES tests (counts)\" for the row; this trace took the tests of DC-M1 (DC 18.3's mode whose windows of at most 400 rows cite backbone 9.1) by hand; confirm each fails when it breaks"))
        #expect(rows["BB-BUD4"] == GeneratedTraceRow(tests: ["FabricUITests/catchUpAppliesAtMostOnceToTheUIPerFrame"], gap: ""))
        #expect(
            rows["BB-BUD5"]
                == GeneratedTraceRow(tests: [], gap: "", notApplicable: "report only by the design (no count bounds it); the release report measures it"))
        #expect(rows["BB-BUD6"] == nil)
        #expect(
            rows["DC-Q1"]
                == GeneratedTraceRow(
                    tests: [],
                    gap: "W15.3: the design owes a count test (CR-W13-123): Report only until a count test lands (CR-W13-123): room_list_entry is not among the tables the plan check refuses to scan …"))
        #expect(rows["DC-Q2"] == GeneratedTraceRow(tests: ["FabricSyncTests/firstPageStepsAreEqualAtThreeSizes"], gap: ""))
        #expect(
            rows["DC-Q3"]
                == GeneratedTraceRow(tests: [], gap: "", notApplicable: "report only by the design (no count bounds it); no report scenario measures it yet"))
    }

    /// Section 12 lists each capability's capability tests (FabricCapabilityTests): those whose suite names its row, and
    /// in a suite that names several rows the test whose name starts with the row's capability. Only a capability
    /// without one carries the W15.2 gap, and a narrower test of the behaviour elsewhere is never a capability's. A
    /// capability test whose suite names a row section 12 lacks stops the generator; a test of the capability tests'
    /// own support (`Support/`, a double's self-test) is no capability's and stops nothing.
    @Test func traceGeneratorListsTheCapabilityTestsOfEachCapability() async throws {
        // Arrange
        let files = [
            "Tests/FabricCapabilityTests/Sample/SendReceiveCapabilityTests.swift": TraceGeneration.suite(
                "SendReceiveCapabilityTests", doc: "Send and receive through the app as it ships (trace rows CAP-send and CAP-receive).",
                [
                    TraceGeneration.test("sendFromTheComposerReachesNioAndTuwunel", doc: "Alice sends from the composer."),
                    TraceGeneration.test("receiveFromNioShowsInTheOpenTimeline", doc: "Bob sends from nio."),
                ]),
            "Tests/FabricCapabilityTests/Sample/EditCapabilityTests.swift": TraceGeneration.suite(
                "EditCapabilityTests", doc: "Edits through the app as it ships (trace row CAP-edit).",
                [
                    TraceGeneration.test("editInPlaceReachesNioAndTuwunel", doc: "Alice edits her message."),
                    TraceGeneration.test("editFromNioReplacesTheTextInTheOpenTimeline", doc: "Bob edits his message."),
                ]),
            "Tests/FabricIntegrationTests/SendPathTests.swift": TraceGeneration.suite(
                "SendPathTests", [TraceGeneration.test("sendsTheMessageThroughTheRuntime", doc: "The runtime sends.")]),
            "Tests/FabricCapabilityTests/Support/SampleEngineDoubleTests.swift": TraceGeneration.suite(
                "SampleEngineDoubleTests", doc: "The engine double the send capability tests drive.",
                [TraceGeneration.test("sendEngineDoubleEndsEveryStreamItHandsOut", doc: "The double ends its streams.")]),
        ]
        var unknown = files
        unknown["Tests/FabricCapabilityTests/Sample/TeleportCapabilityTests.swift"] = TraceGeneration.suite(
            "TeleportCapabilityTests", doc: "Teleporting (trace row CAP-teleport).",
            [TraceGeneration.test("teleportFromTheMenuReachesNio", doc: "Alice teleports.")])

        // Act
        let rows = try await TraceGeneration.rows(files)

        // Assert
        #expect(rows["CAP-send"] == GeneratedTraceRow(tests: ["FabricCapabilityTests/sendFromTheComposerReachesNioAndTuwunel"], gap: ""))
        #expect(rows["CAP-receive"] == GeneratedTraceRow(tests: ["FabricCapabilityTests/receiveFromNioShowsInTheOpenTimeline"], gap: ""))
        #expect(
            rows["CAP-edit"]
                == GeneratedTraceRow(
                    tests: ["FabricCapabilityTests/editInPlaceReachesNioAndTuwunel", "FabricCapabilityTests/editFromNioReplacesTheTextInTheOpenTimeline"],
                    gap: ""))
        #expect(rows["CAP-react"] == GeneratedTraceRow(tests: [], gap: "W15.2: no capability test drives it through the production composition"))
        let refusal = await #expect(throws: TraceGenerationFailed.self) { try await TraceGeneration.rows(unknown) }
        #expect(refusal?.description.contains("its suite names CAP-teleport, which section 12 has no row for") == true)
    }
}
