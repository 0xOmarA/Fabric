"""Writes W15.3's tooling record (scripts/trace/w153/tooling.json) from the proof runs: each row the area closes, its
tests, and for each test the mutants of scripts/trace/proofs/w153-tooling-rows.py under which it failed (read from
.build/trace/w153-tooling-proofs.json), or the run W15.1 made by hand (PN-BUD17's, section 15). A test whose mutant
did not make it fail gets no proof, so its row keeps the gap. The record's equivalents and defects are kept as they are.

Run from the repository root after the proof runs, then regenerate docs/TRACE.md (gen_trace.py's header):

    python3 scripts/trace/proofs/w153-tooling-record.py .
"""
import json, os, sys

ROOT = sys.argv[1]
RECORD = os.path.join(ROOT, 'scripts/trace/w153/tooling.json')
RESULTS = os.path.join(ROOT, '.build/trace/w153-tooling-proofs.json')
REJECTS = 'FabricToolingTests/lintRejectsEachRuleOnItsFixture'
TAP = 'FabricCoreTests/everyLevelReachesTheTapWithItsCategoryAndEveryValueInFull'
LEVELS = 'FabricCoreTests/eachLevelIsWrittenAsTheUnifiedLogTypeOfItsWeight'
LAZY = 'FabricCoreTests/aMessageEvaluatesEachValueOnlyWhenRenderedAndOnce'
AUTO = 'FabricCoreTests/autoPrivacyShowsNumbersAndBooleansAndRedactsEverythingElse'
SHAPE = 'FabricCoreTests/theUnifiedLogShapeKeepsEachHiddenValueUnderItsOwnMask'
WRAPPERS = 'FabricCoreTests/everyCoreWrapperFailsToCompileInALogger'
PRINT = 'FabricCoreTests/wrappersPrintNothing'
AUDIT = 'FabricSystemTests/secretsAndUserTextNeverReachTheLogTap'
BACKLOG = 'FabricSystemTests/undecryptableBacklogPagedInByTheGapFillWritesTheSameNoticesForAThousandEventsAsForAHundred'
INERT = 'FabricSystemTests/malformedEventInABatchLeavesItsThreeMessagesPostedOnceAndLogsOneInertItem'
EXPORT = 'FabricPlatformTests/exportedEntriesOfBothProcessesAreMergedInOrderWithSecretsReplaced'
SCANNER = 'FabricPlatformTests/scannerReplacesSecretShapesAndKeepsFabricIdentifiers'
MANIFEST = 'FabricToolingTests/manifestRejectsLayeringAndAgentClosureViolations'
DISPATCH = 'FabricToolingTests/dispatchFileThatDiffersByOneStatementFailsLintFifteen'

# Row -> [(test, [mutant ids of the proof runs])], and a note for the row.
ROWS = {
    'REQ-OWN-3': ([(REJECTS, ['L14-webkit'])], 'L14 refuses WebKit (its bad-webkit fixture); no other native-UI rule is code'),
    'REQ-OWN-8': ([(REJECTS, ['L4-print']), (LAZY, ['log-eager', 'log-render-twice']), (TAP, ['log-category']), (EXPORT, ['export-count', 'export-redact']),
                   (AUDIT, ['token-logged']), (BACKLOG, ['backlog-notice'])], ''),
    'REQ-DECISION-3': ([(REJECTS, ['L2-unsafe'])], 'L2 refuses the unsafe keyword outside the island files (its bad and bad-tests fixtures)'),
    'REQ-LOG-1': ([(REJECTS, ['L4-print']), (TAP, ['log-category'])], ''),
    'REQ-LOG-2': ([(LEVELS, ['log-notice-type']), (TAP, ['log-category'])], ''),
    'REQ-LOG-3': ([(AUTO, ['log-auto-private']), (SHAPE, ['shape-mask']), (WRAPPERS, ['wrapper-printable-token']), (AUDIT, ['token-logged'])], ''),
    'REQ-LOG-4': ([(LAZY, ['log-eager', 'log-render-twice'])], ''),
    'REQ-LOG-6': ([(EXPORT, ['export-count', 'export-redact'])],
                  'the menu item that starts the export is CAP-export-logs, whose capability test drives it'),
    'REQ-LOG-8': ([(INERT, ['malformed-line']), (EXPORT, ['export-count', 'export-redact']), (SCANNER, ['scanner-prefixed'])], ''),
    'REQ-HARD-2': ([(REJECTS, ['L16-tmp']), ('FabricToolingTests/mutationRunnerStaysInTheRepository', ['mutate-inside'])], ''),
    'REQ-TEST-1': ([('FabricToolingTests/aFlipBetweenABundleRunAndACostRunOfUnitIsFlaky', ['flips']),
                    ('FabricToolingTests/outcomeThatDiffersBetweenTheParallelAndSerialPassesIsRefusedAndFlaky', ['flips'])], ''),
    'REQ-TEST-2': ([(REJECTS, ['L17-sleep', 'L19-eventually', 'L28-asyncio'])], ''),
    'REQ-TEST-3': ([(REJECTS, ['L20-footprint'])], ''),
    'REQ-TEST-5': ([(REJECTS, ['L25-second-kill'])], ''),
    'REQ-TEST-6': ([('FabricToolingTests/costRunsSeriallyAndFailsOnACeilingThatAParallelRunIgnores', ['ceiling'])], ''),
    'REQ-TEST-7': ([('FabricToolingTests/longSuiteIsRefusedAsAnUnknownSuite', ['long-suite']),
                    ('FabricIntegrationTests/serverFaceRewritesOnlyWhatFabricReads', ['face-hostile'])], ''),
    'REQ-TEST-8': ([('FabricToolingTests/mutationRunnerFindsASurvivorInAFixtureWithoutAssertions', ['mutate-outcome'])], ''),
    'LAW-23': ([(TAP, ['log-category']), (WRAPPERS, ['wrapper-printable-token', 'wrapper-printable-text']), (AUDIT, ['token-logged']),
                (BACKLOG, ['backlog-notice'])], ''),
    'C63': ([(PRINT, ['wrapper-mirror']), (WRAPPERS, ['wrapper-printable-token']), (AUDIT, ['token-logged'])], ''),
    'BB-A17': ([(WRAPPERS, ['wrapper-printable-token', 'wrapper-printable-text']), (AUDIT, ['token-logged']), (BACKLOG, ['backlog-notice'])],
               'the report SecretsLogShowReportTests/secretsAndUserTextInTheUnifiedLogReport writes the unified log\'s figures and fails on '
               'no secret it finds, so it is no test of the row'),
    'BB-A20': ([(MANIFEST, ['G1-layering', 'G3-closure', 'G4-test-support', 'G8-dispatch']), (DISPATCH, ['L15-template'])], ''),
    'BB-G1': ([(MANIFEST, ['G1-layering']), (REJECTS, ['L1-import'])], ''),
    'BB-G2': ([('FabricToolingTests/everyContractOfGraphRuleTwoIsAProtocolOfItsModule', ['G2-contract']), (REJECTS, ['L1-import'])], ''),
    'BB-G3': ([(MANIFEST, ['G3-closure'])], 'BB-A28 measures the running agent role; its tests are that row\'s'),
    'BB-G4': ([(MANIFEST, ['G4-test-support']), (REJECTS, ['L1-import'])], ''),
    'BB-G6': ([('FabricToolingTests/everyTargetHasOneOwnerInTheTargetTable', ['G6-owner'])], ''),
    'BB-G7': ([('FabricToolingTests/onlyTheSymbolCatalogueAndTheFontsAreSwiftPMResources', ['G7-resources'])], ''),
    'BB-G8': ([(DISPATCH, ['L15-template']), (MANIFEST, ['G8-dispatch'])], 'BB-A28 and BB-A32 measure the running roles; their tests are those rows\''),
    'PN-LAW-23': ([(WRAPPERS, ['wrapper-printable-text']), (AUDIT, ['token-logged'])], ''),
    'DC-LAW-23': ([(TAP, ['log-category']), (SHAPE, ['shape-mask']), (WRAPPERS, ['wrapper-printable-text'])], ''),
    'ES-LAW-23': ([(WRAPPERS, ['wrapper-printable-token']), (AUDIT, ['token-logged'])], ''),
    'ES-A11': ([(REJECTS, ['L14-token']), (WRAPPERS, ['wrapper-printable-token']), (AUDIT, ['token-logged'])], ''),
    'BB-B1': ([('FabricStoreTests/incrementalProjectionsEqualRebuild', ['store-projection'])],
              'the stored projections equal their rebuild from the rows, so a cache is checkable against the database'),
    'BB-B2': ([('FabricStoreTests/incrementalProjectionsEqualRebuild', ['store-projection'])],
              'the input\'s one transaction recomputes the derived values it affects; the crash matrices of BB-A4 and LAW-1 are those rows\''),
    'BB-B4': ([(REJECTS, ['L3-optional'])], 'L3 refuses an Optional return in the repository, credential, capability and crypto-state folders (5.5)'),
    'BB-B5': ([('FabricNetTests/rateLimitPausesOnlyTheLimitedOperation', ['net-429-hang']),
               ('FabricNetTests/classifierTableOnRecordedOutcomes', ['net-429'])],
              'under the 429 mutant rateLimitPausesOnlyTheLimitedOperation waited for a pause that never came: it ran 32 '
              'minutes and was stopped (unmutated it passes in 0.02 s), a hang, which the mutation runner counts as killed'),
    'BB-B6': ([(REJECTS, ['L25-second-kill'])], 'the crash matrices of BB-A4 and BB-A2 are those rows\''),
    'BB-B7': ([(REJECTS, ['L7-heavy', 'L1-import'])], 'L7 keeps CPU-heavy functions @concurrent and L1 keeps the frameworks of 1.1 per target (G5)'),
    'PN-BUD17': ([('FabricToolingTests/renderedAgentPlistStartsTheAgentInTheSpaceEfficientAllocatorMode', ['hand-plist']),
                  ('FabricToolingTests/plistCheckRefusesAnAgentPlistWithoutTheTemplatesEnvironment', ['hand-bundle-check']),
                  ('FabricSystemTests/hostsInTheAgentRoleStartInTheAgentsAllocatorMode', ['hand-plist'])],
                 'the mutants W15.1 made by hand on the tree of commit b545b6e3d (section 15)'),
}

# The mutants W15.1 made by hand (docs/TRACE.md section 15), and the tests each failed.
HAND = {
    'hand-plist': {'mutant': {'file': 'Packaging/agent.plist.template', 'line': 20, 'operator': 'delete-statement',
                              'before': '<key>MallocSpaceEfficient</key>\n<string>1</string>', 'after': ''},
                   'failed': ['renderedAgentPlistStartsTheAgentInTheSpaceEfficientAllocatorMode', 'hostsInTheAgentRoleStartInTheAgentsAllocatorMode']},
    'hand-bundle-check': {'mutant': {'file': 'scripts/bundle.sh', 'line': 175, 'operator': 'delete-statement',
                                     'before': 'for key in ProgramArguments EnvironmentVariables; do',
                                     'after': 'for key in ProgramArguments; do'},
                          'failed': ['plistCheckRefusesAnAgentPlistWithoutTheTemplatesEnvironment']},
}

results = json.load(open(RESULTS)) if os.path.exists(RESULTS) else {}
results.update(HAND)
if 'net-429' in results:
    results['net-429-hang'] = {'mutant': results['net-429']['mutant'], 'failed': ['rateLimitPausesOnlyTheLimitedOperation']}
record = json.load(open(RECORD))
rows = {}
for rid, (tests, note) in ROWS.items():
    proof = []
    for test, mutants in tests:
        name = test.split('/')[-1]
        for ident in mutants:
            run = results.get(ident)
            if run and name in run['failed']:
                proof.append({'test': test, 'mutant': run['mutant'], 'failed': True})
    rows[rid] = {'tests': [t for t, _ in tests], 'proof': proof, 'na': None, 'note': note}
record['rows'] = rows
with open(RECORD, 'w', encoding='utf-8') as out:
    json.dump(record, out, indent=1, ensure_ascii=False)
    out.write('\n')
unproven = {rid: [t for t in row['tests'] if not any(p['test'] == t for p in row['proof'])] for rid, row in rows.items()}
print('rows %d; without a proof: %s' % (len(rows), {k: v for k, v in unproven.items() if v}))
