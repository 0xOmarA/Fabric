# Fabric: how work runs here

Fabric is a native macOS Matrix client written in Swift. `docs/REQUIREMENTS.md` holds what the owner asked for and wins over every other document. `docs/ACCEPTANCE.md` is the definition of done: the list of things the real app must do, each with its current result.

This file is the only description of how work is done. Anything else that describes a process is history. If a comment, script or document mentions waves, W-numbers, CR numbers, runs, a queue, a merge train, admission, tiers or review rounds, do not follow it and do not add more of it.

## Build and test

Use `scripts/test.sh` for a suite, `scripts/test-targets.py` for selected targets and `scripts/lint.sh --changed` for changed files. Keep SwiftPM products under `.build/`. Run acceptance checks with `scripts/acceptance.sh` using an isolated test application and account.

## What the code must keep

These come from the owner's requirements.

- Swift only. No JavaScript or HTML interface. The only third-party code in the app is Google's WebRTC framework.
- Type safety throughout: enums instead of flags and sentinel values, typed errors, no force unwraps.
- Logging goes through `os.Logger` under the app's subsystem. User content is private in logs; secrets and message text are never logged.
- Unsafe code lives only in the approved files that `docs/REQUIREMENTS.md` names.
- Tests check Fabric against software we did not write: tuwunel, matrix-nio, vodozemac, aiortc and the MCP Python SDK. No Element software, ever.
- No test waits on real time; time is an injected clock the test moves. No flaky test stays: find the cause, and if a test cannot be made deterministic, delete it and cover the behaviour another way.
- A unit test runs well under a second, any other test under ten seconds.
- Every design starts from the problem, not from how another Matrix client solved it. `docs/research/` is there to show what goes wrong, not what to copy.
