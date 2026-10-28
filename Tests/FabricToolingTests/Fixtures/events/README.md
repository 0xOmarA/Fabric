# Event-stream fixtures

`scripts/test-report.py` judges a run from Swift Testing's event stream (ES 1.13.6 step 4a, CR-W13-25). These
streams pin the format it reads to what `swift test` really writes with the toolchain in use (Xcode 27, Swift 6.4,
Testing library 2084, stream version `6.4.0`).

They are recorded, never written by hand: `recorder/` is a package with two test targets (`RecorderAlphaTests`,
`RecorderBetaTests`) whose tests cover each outcome the report derives, and `recorder/record.sh <build folder>` builds
it and rewrites the streams here. Run it through the machine queue with a build folder inside the worktree's scratch
path. It replaces the recorder's absolute folder with `/fixture/recorder`.

| File | Recorded run |
|---|---|
| `recorded-parallel.jsonl` | Both targets, in parallel, with `SWT_EXPERIMENTAL_EVENT_STREAM_FIELDS_ENABLED=1` as `scripts/test.sh` runs them: tests sharing a name across suites and modules, a parameterized test whose case `2` fails, a failing test, a disabled test, a known issue and a passing test |
| `recorded-stable.jsonl` | The same run without the experimental fields: parameterized cases carry no case ID |
| `recorded-no-match.jsonl` | A `--filter` that matches nothing: one run per bundle, no tests |

What the recordings showed, and the report relies on:

- SwiftPM launches one `swiftpm-testing-helper` per test bundle (one bundle per test target), each writing its own
  stream, and concatenates them: each bundle's `test` records, then its run from `runStarted` to `runEnded`.
- When a helper crashes (the recorder's `RECORDER_CRASH=1` run aborts inside `OutcomeTests/crashes()`), SwiftPM writes
  no stream at all, so a missing stream is how a crash shows. `record.sh` checks this is still so.
- Without the experimental fields, `testCaseStarted` and `testCaseEnded` carry no case ID, and the cases of one test run
  in parallel and interleave; with them, `_testCase.id` and `_testCase.displayName` identify each case.
- A parameterized test's own `testStarted` and `testEnded` carry no `iteration`; its cases and every other test's
  events do.

`RunnerReportTests` derives the other streams it needs from these in code (`EventStream`): a stream cut right after
`crashes()` started (what a helper's own stream holds when it dies), a bundle whose test ended two minutes later, an
issue recorded for one of the same-named tests, and an empty stream.
