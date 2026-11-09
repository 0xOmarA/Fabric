import FabricTestScratchTesting
import Foundation
import Testing

/// A row of the trace table the generator writes: its tests (`Target/test`, without a gate) and its Gap cell.
struct GeneratedTraceRow: Equatable, CustomStringConvertible {
    /// The tests of the Tests cell in the generator's order; empty for `none` and `n/a`.
    let tests: [String]
    /// The Gap cell, empty when the row has no gap.
    let gap: String

    var description: String { "tests \(tests), gap \"\(gap)\"" }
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
            rows[cells[0]] = GeneratedTraceRow(tests: tests, gap: cells[3])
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

    /// Section 12 lists each capability's capability tests (FabricCapabilityTests): those whose suite names its row, and
    /// in a suite that names several rows the test whose name starts with the row's capability. Only a capability
    /// without one carries the W15.2 gap, and a narrower test of the behaviour elsewhere is never a capability's. A
    /// capability test whose suite names a row section 12 lacks stops the generator.
    @Test func traceGeneratorListsTheCapabilityTestsOfEachCapability() async throws {
        // Arrange
        let files = [
            "Tests/FabricCapabilityTests/Messages/SendReceiveCapabilityTests.swift": TraceGeneration.suite(
                "SendReceiveCapabilityTests", doc: "Send and receive through the app as it ships (trace rows CAP-send and CAP-receive).",
                [
                    TraceGeneration.test("sendFromTheComposerReachesNioAndTuwunel", doc: "Alice sends from the composer."),
                    TraceGeneration.test("receiveFromNioShowsInTheOpenTimeline", doc: "Bob sends from nio."),
                ]),
            "Tests/FabricCapabilityTests/Messages/EditCapabilityTests.swift": TraceGeneration.suite(
                "EditCapabilityTests", doc: "Edits through the app as it ships (trace row CAP-edit).",
                [
                    TraceGeneration.test("editInPlaceReachesNioAndTuwunel", doc: "Alice edits her message."),
                    TraceGeneration.test("editFromNioReplacesTheTextInTheOpenTimeline", doc: "Bob edits his message."),
                ]),
            "Tests/FabricIntegrationTests/SendPathTests.swift": TraceGeneration.suite(
                "SendPathTests", [TraceGeneration.test("sendsTheMessageThroughTheRuntime", doc: "The runtime sends.")]),
        ]
        var unknown = files
        unknown["Tests/FabricCapabilityTests/Teleport/TeleportCapabilityTests.swift"] = TraceGeneration.suite(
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
        await #expect(throws: TraceGenerationFailed.self) { try await TraceGeneration.rows(unknown) }
    }
}
