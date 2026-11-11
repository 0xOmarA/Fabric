# Trace table (docs/TRACE.md)

This table maps every requirement of Fabric's design documents to the tests that fail when it breaks (PLAN W15.1). It
covers the owner's requirements (REQUIREMENTS.md), the laws and critical failure modes (ARCHITECTURE.md 4.1 and 4.2,
PLAN 3), the rules of the architecture documents (BB design, graph and lint rules; PN and AA decisions; EI ground
rules; the laws as each subsystem document keeps them), the budgets of BB 9.1 (the single source of every budget) and
of PN, DC, EI and ES, DC 10.6's queries, the major failure modes of PN, DC, EI and ES, the property and static tests DC
names, every acceptance id of BB, PN, ES and AA, every operation of the spec (PLAN 2.1
and 2.3) and every spec module (PLAN 2.2). The redesigned interface's rows (DESIGN.md) are added after W14.15 lands,
in section 13.

Lint rule L43 (BB 1.7) keeps the table true. It reads the requirement ids from the documents
(`scripts/lint/lib/Lint/Trace.pm` lists the sources), so a requirement without a row is a finding at the
requirement's line (`everyRequirementHasARow`), and a row whose id no document defines is a finding here. Every test
a row names must be an `@Test` function of a file under `Tests/` (`traceTableNamesOnlyExistingTests`) that a default
suite of `scripts/test.sh` runs (`unit`, `integration`, `interop`, `calls`, `system`, `ui`, `locale`), or that
carries the gate the suites give it.

## How a row is written

| Cell | Holds |
|------|-------|
| Row | The requirement's id: the document's own id (`BB-A4`, `PN-S3`, `C12`, `AA-T5`, `ES-PERF-04`), or the id L43 derives: `REQ-<SECTION>-<n>` for the n-th item of a REQUIREMENTS.md section; `LAW-<n>`; `BB-B<n>`, `BB-G<n>`, `BB-L<n>` for the rules of BB 0.1, 1.2 and 1.7; `<DOC>-LAW-<n>` for law n as a subsystem document keeps it; `<DOC>-B<n>` and `<DOC>-M<n>` for the n-th row of a budget or major-mode table whose rows carry no id, but `BB-BUD<n>` for BB 9.1's budgets (`BB-B<n>` are BB 0.1's design rules) and `PN-BUD<n>` for PN 1.15's (PLAN 0's `PN-B1` to `PN-B27` are PN's backbone issues); `DC-Q<n>` for the n-th query of DC 10.6; `PN-<mode>` for PN 2.3's modes (`PN-N1`, `PN-U1`, `PN-MP10`, `PN-V1`, `PN-DESKTOP-01`), one row per mode of a cell that groups them (`MP1 to MP9, MP11`); `EI-E<n>` for EI 1.2; `DC-PROP-<test>` and `DC-STATIC-<test>` for the tests DC 20.4 and 20.5 name; `OP-<operationId>` and `OP-identity-<operationId>` for the manifest's operations; `MOD-<module>` for PLAN 2.2; `CAP-<name>` for the capabilities of section 12. A bare `C<n>` is always PLAN 3's failure mode; DESIGN.md's shared component n will be `DS-C<n>` (section 13). |
| Requirement | A short form of the requirement; the document holds the full text. |
| Tests | The tests that fail when the requirement breaks, as `Target/test`, or `Target/Suite/test` where the name is not unique in its target; Target is the folder under `Tests/` (`Platform` for the platform checks). A test that no default suite runs carries its gate: (design), (platform), (keychain), (gui), (report) or (opt-in) for an `.enabled(if:)` trait. `n/a: <reason>` marks a rule that no code can break, or a budget its design measures only in the release report and says no count bounds (a budget whose design says a count test is still owed, "*Report only* until a count test lands" or "(owed by run-17 S-CALLS)", is never n/a: its Gap names the owed test and the package that owes it); `none` marks a row with no test yet. |
| Gap | Empty only when every test is one the design names for the row (or a lint rule's own fixture and rule tests) and it exists. A row whose tests this trace mapped by hand never has an empty Gap: no document maps a requirement of REQUIREMENTS.md or a design rule of BB 0.1 (whose table has no test column) to tests, so this trace took them from the rows that implement it, and a graph rule's BB-A20, which edits the rule's `precondition`s, is this trace's choice, not BB 1.2's; W15.3 confirms them. A test cell that names a variant of another row ("PN-S18 variant") names a test of its own, so the row lists none of that row's tests and its Gap names the variant. Otherwise the package that closes the gap and what is missing: `W15.2:` for a capability test through the production composition, `W15.3:` for a missing test, a test the design names that no file declares, or tests this trace found another way (a doc comment that cites the id, a name or symbol search, the endpoint type an operation's test builds), which W15.3 confirms fail on breakage (by a mutant) or replaces. |

W15.3 closes the gaps with records. Each of its areas writes one, `scripts/trace/w153/<area>.json`, for rows it owns
(`scripts/trace/w153-areas.json` gives each area its rows): per row, the tests that fail when the row breaks and, for
each test, the mutant it failed under (file, line, operator, before, after) or the defect it caught, or an n/a reason
where the design itself withdraws or defers the row; and the equivalent mutants and fixed defects of the area. The
generator takes a claimed row's Tests cell from its record. Its Gap keeps only what the design still says is missing (a
test it names that no file declares, a report scenario no test records, a test it owes) and the tests without a proof,
or whose proof is stale because the mutated text is no longer in its file. L43 refuses a record that claims a row its
area does not own, names a test that does not exist or does not run, or gives a proof without a failed run, and a table
that does not show what the records say.

This trace (W15.1) took each row's tests from, in order: the tests the documents name in the row (a name in the table's
test column, "Test", "Regression tests", a budget's "Protected by", a rule's "Enforced by" or ES 4.3's "Check", is a
test the row requires, so one that no file declares is a gap; a table without that column, such as PN 0.1's decisions or
PN 1.15's agent resource limits, names no test; a suite that only says where named tests live adds none of its tests:
one in brackets after a named test, as in `offlineReadsFlushedByTheAgentMemberAfterQuit` (`ReadElsewhereSystemTests`,
`HostRig`), after "`name` in", in brackets after prose that places tests the row names (ES-S6's "against tuwunel
(`AgentBundleGuiTests`)"), or written with a possessive and a scenario (AA-P16's `AgentAccessReportTests`'
`access.idle`); a suite narrowed to report scenarios (AA 14's `AgentAccessReportTests` (`access.connect`, ...), or
`call.setup` in `CallSetupReportTests`) gives the tests that record them, and a scenario none of them records is a gap;
a suite with rows of the row's kind in the bracket after it (PN-S4's `LedgerCrashPointTests` (PN-S59)) is theirs; and a
suite named whole, such as DC 20.5's `StatementPlanTests`, gives the row's share of it: the tests whose doc comment
cites the row when some do (BB-A19's `ServerFactsInteropTests`, PN-S12's `ReadElsewhereSystemTests`), otherwise every
test but those whose doc comment cites another row of the row's kind), the tests whose documentation comment cites the
row's id, the rows the row refers to (ARCHITECTURE.md's matrices name BB-A and PN rows): every test of each row its test
column names, whatever the row's own count, found as that row found it, and, for a row with fewer than two tests of its
own, every test of each row its prose only mentions, which carries a W15.3 gap (a referenced row gives its own tests,
those its rows name and those whose doc comment cites it, not those of the rows it names in turn; no count limits what a
row lists). A test column names a row when its id stands on its own: alone or in a list of ids (`BB-A4, BB-A5`), in a
bracket of its own after prose ("no such thread (BB-A28)"), as "C59 tests", or as a budget's count ("ES-B16's count",
"ES-B1's other counts", BB 9.1's "the Main thread row's count"). An id whose own words name part of that row's tests
and no test of it hands the row that part: a narrower noun ("C52 wake test"), "<noun> tests of <id>" (ES 2.1's C75:
"thumbnail and key-query tests of C51") or a possessive before a noun other than a count (BB-A7's "PN-S3's cases at
`sync.afterParse` ...", PN-S46's "PN-T14's quarantine, repair and coalescing interleavings", PN-BUD6's "BB-A23's held
commit"). Since the design does not say which of them it means, the row lists every test of that row, whatever its own
count, with the W15.3 gap for tests of a row its text mentions. An id that only says where a named test or scenario
lives, or gives context, is only a mention, like the prose's: a possessive before a named test, or before a noun that a
test or suite of its clause names (PN-S3's `handoverAtEveryPipelinePointLosesAndDuplicatesNothing`, PN-S28b's report
(`AgentSoakGuiReportTests`)), any of the forms above followed by the test it means ("C52 wake test (`name`)"), an id
beside a named test in one bracket ((BB-A6, `handoversKeepAtMostOneSyncInFlight`)) or right before one (PN-S28c
`idleHoursLeaveNoResidue`), an id after a named scenario or test in its clause (`app.mediaScroll` ... is its report
(ES-S4); `AppGuiReportTests` runs the `app.*` scenarios of ES-B1, ...), and any id in a bracket that opens after a
named test or scenario, or in a bracket inside one, wherever it sits in that bracket and in any of the forms above
(ES law 14's `CallSystemTests/skewedLiveRingEndsAtItsLifetimeLessItsBoundedAge` (with PN, PN-S18), C80's
`AgentBundleGuiTests/headlessRoleHoldsNoAppOnlyStateIdleAndAfterACatchUp` (class and thread censuses; also ES-S6 of
4.3), C41's `handoverAtEverySendPointNeverReusesAnIndexOrChain` (C8's, above: ...)).
For the rest, a search: lint rules by their fixtures and every test of the rule test files that names the
rule, operations by the tests that build their endpoint type, modules and some decisions by test name or by the types
the decision names, PN-BUD17 by the setting it states. The requirements of REQUIREMENTS.md and BB 0.1's design rules
take the tests of the rows this trace maps them to by hand, the graph rules G1, G3, G4 and G8 also take BB-A20's, and
BB 9.1's timeline window, whose test column says only "DC, ES tests (counts)", takes those of DC 18.3's "Timeline:
unbounded memory", with a W15.3 gap each. A budget whose design still owes its count test lists no test its gating
cell names only to say why none protects it yet (DC 10.6's filtered list and the plan check it is not among). A budget whose only tests are reports carries a gap: a report fails on its scenario's functional
check, never on its figure; a budget the design measures only in its report ("*Report only*", or ES-B19's "never gated")
lists those reports without it. Four kinds of test never enter a row by citation or search: a test that cites one of
DESIGN.md's C-numbers (its doc comment says "DESIGN" or writes `[C14]`; or, in an interface target, it cites C28 to C70,
DESIGN's current components, as "C40's", at its start or beside words of that component's name; or, in FabricUITests and
FabricDesignTests, it cites one of those without the words of PLAN 3's mode of that number), the test support's own
tests (`scripts/support-self-tests.txt`, the capability tests' own `Tests/FabricCapabilityTests/Support/`, and the
fault-injection rule's `armedFailRuleMakesOnlyItsOccurrenceFail`), the
lint engine's tests, and the generated suites of AA 17.5's generic tests (`Generic/Generated/`, which the AA-G rows
name). A row of section 12 lists the capability tests (`FabricCapabilityTests`) whose suite's doc comment names it
("trace row CAP-send"; in a suite that names several, the test whose name starts with the row's capability), and only a
capability without one, or a part of one that none drives, carries the W15.2 gap. Section 14 counts the gaps; they are
W15.3's work list, and section 12 is W15.2's.
