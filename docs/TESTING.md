# Testing rules (docs/TESTING.md)

Owner decision 18 (2026-10-27) sets these rules. Lint L17-L28 and the runner enforce them. A rule here is never relaxed to make a test pass.

## 1. The rules

1. **No flaky test exists.** A test that passed and failed on the same tree is deleted the same day when that tree is one of develop (or of a merge base), or a branch tree whose changes do not touch the code the test runs through (the outcome history's attribution says which).
   - Its ID goes into `scripts/test-verdicts.txt`. Any run that still discovers that ID fails.
   - If its behaviour matters, a new deterministic test is written under a **new name**. The verdict line then gets `replaced-by <new ID>`, filled in only after the new test passed admission and its mutation proof.
   - A flip seen only on a branch tree whose changes touch the code the test runs through blocks that branch; the branch fixes the cause (production race or its own test). It deletes nothing.
   - Not allowed: retries, rerun alone, longer timeouts, load exemptions, `Test.cancel` on a slow machine.
2. **No test waits on real time.** Timeouts, intervals, expiries, backoff, debounce and scheduling run on an injected clock that the test advances. This holds for Swift tests and for the Python peers and proxy under `Tests/Peers`.
3. **Leaks and growth are checked by exact counts** after N operations or N simulated hours (`ResourceCensus`, Activity's live tasks, clock sleepers, rows per table, open files, cache entries). Footprint, heap and slope readings never gate.
4. **Performance is checked by deterministic work counts** (statement steps, rows read, requests, decryptions, layout passes, bytes held). Prefer scale invariance: the same count at n and 10n. Wall-clock figures go only into `*ReportTests` and FabricBench, run by `scripts/test.sh report`, which never fails on a number.
5. **Crash safety is checked by in-process fault injection at every write point** (CrashScope `fail`/`halt`, CrashMatrix, TestVFS). Each store kind (account store, inbox, registry, agent.sqlite, ui.sqlite) has at most one real SIGKILL test. Lint L25 counts them.
6. **Time targets.**

   | Kind | Target | Ceiling |
   |---|---|---|
   | Unit test | well under 1 s | 10 s |
   | Integration, interop, system, ui, calls, process-class test | under 10 s | 60 s |
   | Whole `all` run | under 10 min | |
   | Lint | under 30 s | |

   Per-test times are measured only by serial runs (`--no-parallel`): `scripts/test.sh cost`, each bundle run serially, and the serial pass of `scripts/test.sh admit` (section 5), each test's own duration. Durations from parallel runs include queue time and are never gated. A test over target or over ceiling in `cost` becomes a slow work item; it is never marked flaky and never deleted for time.
7. **Server quirks are test cases.** A test whose Fabric path depends on server behaviour is tagged `.serverQuirks` and parameterised over `ServerFace` (`asIs`, `specMinimum`, `lazyEverywhere`, `hostile`, `skewedAge`). `FABRIC_PROXY_PROFILE`, whole-suite sweeps and the `long` suite do not exist.
8. **A rewrite never weakens what a test proves.** A slow test that proves nothing a fast test does not already prove may be deleted, but only after a mutation check shows the fast test catches the same defect.

## 2. Writing deterministic tests here

### Clock

- Every component takes `time: TimeSource` (or an `OpenedClock` built from it). No defaults: L18 forbids `= .system` and `= ContinuousClock()`.
- Tests build one `ManualTimeSource` (FabricTestTime) and pass it everywhere.
- `await time.advance(by:)` wakes due sleepers one at a time in (deadline, registration) order and returns when `time.activity` is quiescent: every tracked task has reached a tracked wait or finished. `sleepMachine(for:)` moves the continuous clock only.
- After an outside stimulus (a scripted response answered, a commit written), call `await time.settle()`.
- `clock.sleepers(atLeast:)` and `time.nextDeadline` are event-driven. Use them to advance exactly by a production bound.
- Read `sleeperCount == 0` at the end to prove timers were cancelled. Use `WakeOrder.reverse` where an outcome must not depend on same-deadline order.
- Every module's AsyncStream, continuation and Dispatch callback is a tracked wait, a declared external wait, or allowlisted (L23). A loop parked on anything else makes `advance` hang, which the hang report names.

### Waiting

- Wait on events: `CommitWait.until(feed:idle:_:)` (FabricTestStore: reads at every commit and fails at once when `idle` reports the work idle, for an `Activity` no busy task and no pending external wait), continuation waiters on doubles (`awaitRequest`, `untilCalls(n)`, `awaitHeld`), model `settled()` hooks, `JSONLinePeer` answers by id, proxy `await_pending` / `await_finished` / `await_parked`.
- The intent engine: `runUntilQuiescent()` starts the engine as a tracked task and returns once everything is at a wait, so a test asserts exact rows next; `watch(_:)` registers an outcome wait before the test acts; `stop()` ends the engine it started. `ChangeFeed.subscribed(atLeast:)` waits until the code under test listens before a test publishes (CR-W13-38).
- Absence is asserted only after `settle()`, or after advancing past the deadline and settling.
- No per-test `.timeLimit` (its clock starts before the test gets the main actor, so it counts queue time). The runner's no-progress watchdog is the only hang guard: no test finishes for 5 minutes. Its report names every unfinished test and its pending waits. A hang is a work item, never a flake verdict.

### Counters

- `ResourceCensus` (FabricCore, instance-scoped), `HeldBytes`, `WorkReading`, `ReadTransaction.statementSteps`, `SQLiteConnection` statement counters, the TestVFS sync ledger, `LayoutWorkMeter`. FabricHost exposes the census through the `census` control line.
- Assert exact deltas between snapshots. Allowlist only append-only tables, each with an exact expected delta.
- For scale invariance use `WorkScaling.expectIndependent(sizes: [n, 10 * n], tolerance: k)` or `expectAtMostLinear` (FabricTestStore) and assert `verdict.violations == []`. A `WorkReading`'s `pageRequests` is the pager's hits plus misses: the same at a cold and a warm cache. Its `commits` counts only on a connection whose WAL hook is observed (writers).

### Stores

- Unit fixtures get account stores from `StoreTemplates.createAccountStore` (FabricTestStore): one template per module set and build per process, made by the real `AccountStoreFile.create`, cloned per test (`AccountStoreFile.adopt`) and given a fresh StoreID (or the one login chose). Store creation tests keep `AccountStoreFile.create`.
- Test processes register TestVFS as the default SQLite VFS. It forwards every call except `xSync`, which it records in the sync ledger. Pragmas stay production. Durability is asserted through the ledger: a power-safe commit makes exactly one FULL sync of the WAL.
- Get a ledger with `TestStorage.world(at: root)` (FabricTestStore) before opening the store under `root`; only files opened afterwards join the world. Compare `world.ledger.since(before)`, never the whole ledger. Debug builds refuse a test-process store connection on any other VFS.
- Never run blocking store creation on the cooperative pool or the main actor.

### Crash injection

- Arm with `CrashPoints.withRules` (task-local `CrashScope`). The scope records its world: the root folder it owns. Process-wide arming exists only for spawned hosts.
- Actions: `fail` (the transaction throws and rolls back), `halt` (kill the crash world: clone the root at that instant, drop later effects), `pause` (park until released).
- Generic boundaries carry the file they write (`store.beforeCommit(path)`). In debug builds an out-of-scope reach of a boundary whose file lies under a live world's root is recorded as a fault of that world. A reach on another test's store is ignored. So parallel tests never trip each other.
- `CrashWorld(root:)` (FabricTestStore) is one simulated process per incarnation: `run(rules:_:)` runs the body in a scope over the root, `process.spawn` starts its tasks and `process.onEnd` closes its stores. A `halt` clones the root under the TestVFS world lock (no `-shm`, no `.lock` files), drops every later SQLite call of the incarnation, cancels its tasks and swaps the clone in for the successor, which opens the same paths.
- Doubles of state that outlives a process (the Keychain, a server, the notification center) check `CrashWorld.current` and drop the calls of a dead incarnation. `MemoryKeychain` (FabricTestStore; its `KeychainBackend` conformance is in FabricTestDoubles) does.
- `CrashMatrix.run` dry-runs twice to list every boundary, kills at each, runs the successor, then runs a double-kill pass. It fails when a boundary fires other than exactly once, when the two dry runs differ, when a named point the scenario declares is missing from the list (lost task-local propagation), or when its world recorded an out-of-scope fault.
- Disk full, I/O errors and power loss are TestVFS faults by I/O ordinal.
- `PowerCutMatrix.run` (FabricTestStore) cuts power at every durable instant of an operation: a dry run lists its calls, and a second run images the world just before and after every sync, truncate and delete, between steps and after the last call, under the models the caller picks (`allUnsyncedWritesLost`, `seededSubsetLost`, `tornSector`), without killing it (`SQLiteTestWorld.observe`, `snapshot`). A successor reads each distinct image and the oracle judges it against the steps that had returned. It fails when the two runs' calls differ or a cut never fires. State outside SQLite that survives the cut (a Keychain double) goes into the image through `captureOutside(into:)`.

### Servers

- In-process first: `MemoryHomeserver` (held requests, long polls on the test clock, request log, stateful routes each checked once against tuwunel in FabricInteropTests) and `InProcessPeer`. Every request parks until answered (`answer`, `fail`, `enqueue`, `answerAlways`, a route or `update`); a `/sync` with `since` is answered empty when the server clock passes its `timeout`. Wait for a request with `awaitRequest`, settle the server's source before advancing it (a long poll's deadline is a sleeper its arrival starts), and count with the log (`exchanges`, `count(matching:)`, `peakInFlight(matching:)`). Calls from a dead crash world are dropped. Quirk cases use `shape` (`unsignedAge`, `removing`, `lazyMembers`, `withoutDate`). A component that takes a `RequestSender` gets `sender(time:)` with its own source, which stamps its receipts; runtime and app compositions reach the server through `MemoryTransport`.
- For server behaviour instead of scripted answers, make a `ServerModel(server:)`: its routes keep accounts (`registerUser`, `registerGuest`, `addDevice`, `POST /register`), rooms and membership, idempotent sends, to-device queues, keys with one-time key counts, account data and a `/sync` built from them, and a write that concerns a parked `/sync` answers it at once. Callers are known by bearer token, or by the account key `bind(_:to:)` ties to an account. Guests get tuwunel's rules by default; `setGuestGate(.strict(GuestAccessOracle(specRoot:), advertising:))` refuses what the spec's list does not give them, and `setGuestUpgrade` emulates a server that upgrades guests. Each rule is checked once against tuwunel by `FakeServerModelInteropTests`; a new rule comes with its check there.
- The counterpart device is an `InProcessPeer` (no process, no Python): signed keys, one Megolm session per room (`rotate` for a new one), room keys over Olm, and exact `counts` (decrypted, failures, replays, waiting, keys shared and received, one-time keys claimed). It syncs with `timeout=0`, so every step completes without moving a clock.
- The sync engine's unit tests (FabricSyncTests) run `LocalEngine`: a template-cloned store, one `ManualTimeSource` for the engine and its receipts, and `ScriptedSyncServer`, whose script ends. A `/sync` it has no answer for parks until the test answers its `since` (`answer(since:with:)` resumes it) or the engine's stop cancels it; `endScript(afterRequests:)` ends a repeating script. `apply(through: token)` starts an engine, waits until its request from `token` parks and stops it as terminating, so a run's requests and commits are exactly the script's; a park from another `since`, the engine's own end or a backoff first (`sleeps: .fail`, or `.wake` to move the clock by exactly each backoff) fails the run at once. Lower `SegmentBudget` to cut a few dozen events into the units thousands make under the production budget.
- tuwunel only when tuwunel's behaviour is the subject. Get it through `ServerFarm.shared.tenant(configuration)` with unique users and `tenant.name(_:)`. Assert only tenant-owned entries on global surfaces.
- Each test gets its own proxy listener. `virtualLongPoll` is on by default: no tenant's request count depends on another tenant. Turning it off needs the allowlisted `.realLongPoll(reason:)` option, and the proxy's sync counters refuse to answer while it is off.
- Server timers (token expiry, long-poll timeout, `unsigned.age`, `Date`) run on the listener's virtual clock.

### Processes

- In-process rigs first. `HostRig` (several roles in one process) runs only against MemoryHomeserver, so every request is a tracked wait and `settle` sees everything.
- `ProcessRig` (real FabricHost, `--clock manual --signals relay`, tuwunel behind a listener) only for kernel lock semantics, the account store's real kill, lifecycle signals, cross-process visibility and launch environment. At most 3 hosts. Its `settle` waits until each host's `exchangesInFlight` equals the requests its listener reports parked on the virtual clock. A response tuwunel delivers is a stimulus; the Timeline waits for it before moving any clock.
- Unit targets spawn no processes outside `scripts/allow/L24.txt`.
- A test reads none of the machine's git configuration. The tooling tests start git, and the scripts that run it, only through `Tooling.run`, which drops every inherited `GIT_*` variable and sets `Tooling.gitIsolation` (no global or system file, no default ignore or attributes file, a fixed identity), so signing, hooks, templates and aliases of the user never reach a scratch repository.

### UI

- Windows use `defer: true`. Panels and sheets take `SurfacePresentation.offscreen(recorder)`. Frames come from the hand-driven frame source. Never `orderFront`, `NSApp.windows` or `NSPasteboard.general`. Renders use explicit pixel size, scale 2 and sRGB.
- Call surfaces take `SurfaceDisplay.held`; their dependencies have no default display, so none goes on screen by omission.
- No test turns the main run loop: a pass would run other tests' main-actor jobs inside it. Keys reach a field as the text system delivers them, `insertText` and `doCommand(by:)` on the first responder or its field editor, and the composer harness's `EventUndoManager` closes each simulated event's undo group itself.

## 3. Forbidden patterns (lint)

| Rule | Forbids |
|---|---|
| L17 | Real time in Swift test code: `Task.sleep`, `Thread.sleep`, `usleep`, `ContinuousClock()`/`.now`, `SuspendingClock()`, `TimeSource.system`, a real clock as a default, `SystemInstantClock()`, `Date()`, `DispatchTime.now`, system clock readings, `asyncAfter`, `Timer`, `RunLoop.run(until:)`, `.wait(timeout:)` |
| L18 | Real time in Sources (L17's patterns but `Date()`, which L4 keeps) outside `scripts/allow/L18.txt`, including default clocks |
| L19 | `eventually`, `eventuallyFinds`, `withinDeadline`, helpers taking timeout plus interval, `Task.yield` loops |
| L20 | Footprint/heap/rusage/stopwatch APIs and suite names with Budget, Soak, Footprint or ending in LongTests, outside `*ReportTests` and FabricBench |
| L21 | `FABRIC_PROXY_PROFILE`, quiet/alone markers, `MallocSpaceEfficient`, environment gates outside opt-in suites, any `.timeLimit` trait, `--no-parallel` in test.sh outside its serial flag `COST_SERIAL` (`cost` and admission's serial pass) |
| L22 | `addTask` in a loop of a non-discarding task group, plain or tracked (`withTrackedTaskGroup`, `withTrackedThrowingTaskGroup`), without `next()`/`waitForAll` |
| L23 | Untracked concurrency outside FabricCore/Time: raw task groups, `async let`, raw continuations, AsyncStream waits, Dispatch callbacks not declared external. Debt per module, zeroed by its clock package |
| L24 | `TuwunelInstance.start`, `Process()`, `posix_spawn`, `processExitsWith`, `.realLongPoll` outside the allowlist |
| L25 | Process-wide `CrashPoints.arm`, `terminate`, and any process kill in tests (`kill(` with SIGKILL, `ProcessController.kill`, `SystemHost.kill`, `ManagedProcess` kill) outside `scripts/allow/L25.txt`. Entries are tagged `store:<kind>` (at most one per store kind), `harness:` or `tooling:` |
| L26 | Window-server calls in UI and app-role tests |
| L27 | Test-only APIs (TestVFS, StoreTemplates, CrashScope test actions) referenced from production targets |
| L28 | Real time in `Tests/Peers/**/*.py`: `asyncio.sleep`, `time.sleep`, `time.time`, `time.monotonic`, `loop.time()` deadlines, `asyncio.wait_for`, `call_later`, outside the proxy's `clock.py` and `scripts/allow/L28.txt` |

The design-token rule that W14.1 added to BB 1.7 as L17 (CR-W14-31) before these numbers were set is L29: the lint engine (CR-W13-24) moved its module, fixtures and messages, and BB 1.7 renumbered its row.

Allowlists live in `scripts/allow/<rule>.txt`, one entry per line, each with a reason. Stale entries are findings. Migration debt lives in `scripts/debt/<rule>.txt` and can only shrink compared with develop (`lint.sh --gate`); the debt list a new rule brings with it is its seed. A debt entry's reason starts with the package that converts it (`path:symbol  # C-NET: why`), and `lint.sh --debt-owner <package>` lists that package's entries (exit 1 while any remain). The symbols of L17, L18, L19, L23 and L28 are `<class>#<n>`, the n-th site of that class in the file (printed with each finding): converting a site leaves the highest number stale, so its line is deleted.

## 4. The flake rule, mechanically

- Every `swift test` writes a Swift Testing event stream, and the run is judged from it, never from the console (ES 1.13.6 step 4a): a failed test, an issue recorded outside any test, a missing stream, a stream with fewer ended than started events, a discovered ID listed in `scripts/test-verdicts.txt`, and a `swift test` call that exited non-zero each fail the run. Classes for `cost` live in `scripts/test-classes.txt`, suite budgets (reported, never gating) in `scripts/test-budgets.txt`; `build/test-report.md` and `build/test-work-items.json` hold the results.
- `scripts/test-report.py` also records each test's outcome (passed or failed) in `.tools/test-history/history.sqlite` (SQLite, WAL, shared by every worktree through its `.tools` link), keyed by tree hash. Durations are stored for reports only. An outcome is recorded per finished iteration, and per case of a parameterized test whose stream carries case IDs, so one repeated run (`--repeat-until fail`) can already show a flip. A history that cannot be written fails the run (the report exits 2), so a run that recorded nothing never passes: an unwritable folder or database, a file that is not a database, or a database of another layout (`user_version`), which is refused and never rewritten.
- The tree hash names the code under test: `scripts/test.sh` computes it before it builds (`scripts/test.sh tree` prints it). A clean work tree's is `HEAD^{tree}`; a dirty one's is the tree a temporary copy of the index writes after `git add -A`, so equal content (tracked and untracked, unignored files) hashes equal in every worktree and a merge that reproduces a tree shares its history. The real index, HEAD and every tracked file stay as they were.
- A test that the run recorded and whose history on the tree holds both a passed and a failed outcome of one case under one suite variant (the call's label without `cost-`, so a serial and a parallel run compare while each locale stays its own) makes the run print `FLAKY` and fail, becomes a `flaky` work item and writes a verdict row into the history database. Unfinished (watchdog, crash) tests are recorded apart as hang items and a `cost` run's slow tests as slow items; neither ever counts toward FLAKY.
- Attribution: `develop` if a first-parent develop commit has the tree, or the merge base's tree shows the same test's flip in the history; the verdict then goes to the flake intake, which deletes the test and copies its line into the tracked `scripts/test-verdicts.txt` in the same change (reason class `flaky`, the develop commit, `pending <package>`). `branch` if the flip appears only on the branch tree: the branch is blocked and must make the code or its test deterministic; nothing is deleted. A later run of the same tree that includes the test fails again; a new tree starts a new history.
- `scripts/test.sh report flaky|slow|hang [--json]` reads the history without writing it: the verdicts with their attribution (and, for develop's, the line the intake copies), each slow test's count, largest and median own duration, and each hanging test's count and suites.
- Nothing appends to tracked files during a run.

## 5. Admission checks for a new or changed test

1. Lint is clean, including the L17-L28 grep of the changed files.
2. `scripts/test.sh admit [--base REF]` passes (CR-W13-47):
   - It selects tests whose own files changed since the merge base of HEAD and REF (default `develop`; uncommitted and untracked files included), through `scripts/affected.py --admit`: the enclosing suite of each test a changed Swift file of a test target declares (the outermost file-scope type or extension holding it, so the whole suite repeats together) and each file-scope test function. A test is new when the merge base's version of its file does not declare it. A changed file without tests (a helper) selects nothing, nor does a file inside a folder `Package.swift` excludes from its target (a fixture: data for another test, never compiled); the plan notes it as not admitted.
   - A change to a test-support module adds one 20-repetition run of that module's self-tests, never its importers. `scripts/support-self-tests.txt` declares them (`MODULE -> PATH... # why`, a test file or folder, or `none`). A changed `Sources/FabricTest*` or `Sources/Fabric*Testing` module without a line there is refused, so a new support module declares its self-tests.
   - Budget and LongTests suites are refused before anything is built (L20, rule 7). Opt-in tests (FabricPlatformChecks, Keychain and Gui names in a unit target) are listed as not run. CallsTests suites run in `calls`, WireBytes tests in `locale`.
   - The repetition pass: 20 repetitions (`--repeat-until fail`) of the enclosing suites and self-tests at the default width. The contention pass: 5 repetitions of the enclosing suites at 4x the CPU count (`SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH`). Any failed or unfinished iteration, and any outcome that differs between passes, refuses admission. The contention pass judges outcomes only, never time.
   - A serial pass (`--no-parallel`, 3 repetitions) of the enclosing suites: a new test whose median own duration is over its class target, or any test over its class ceiling (`scripts/test-classes.txt`), is refused. So is a test that fails or does not finish (the process crashed or hung inside it).
   - A test of a changed file that a pass did not run, ran skipped, or ran fewer times than the pass asks while nothing failed, is refused: its outcome or time cannot be judged. A skip alone is not refused for a test whose function or enclosing type `scripts/allow/L21.txt` lists for its file (an opt-in test, a child-process entry, a generator the owner runs by hand): skipped in every pass, it is listed as not run with the entry's reason, and skipped in one pass but finished in another, it is refused as an outcome that differs.
   - A pass that exits non-zero with no failed or unfinished test to blame (a crash after the last test, a build failure) never admits: the report fails the run on the exit status.
   - A later pass of a suite runs only when its earlier passes passed. Every iteration of every pass goes to the history (section 4), each under its suite's variant, so a flip between passes is also FLAKY on the tree. The report is `scripts/test-report.py --mode admit`: `build/admission-report.md`, `build/admission-work-items.json` and `<run>/admission-report.json`. A change with nothing to admit passes without building.
3. A mutation proof. The verifier names the production line each test guards, applies a minimal mutation, sees the test fail, and restores the line.
4. No assertion is weaker than in the test it replaces. A replacement maps every old `#expect` to an equal or stronger one. A replacement has a new name.

## 6. Check tiers per change

| Tier | Applies to | What runs |
|---|---|---|
| T0 | docs-only diff | `.tools/cr/alloc --check` and a review; no build |
| T1 | while fixing | incremental `swift build --build-tests` with zero warnings; the changed modules' test targets and changed suites |
| T2 | verifier, once | full lint, release build with warnings as errors, every affected target (`scripts/affected.py`; integration, system and interop narrowed by `scripts/area-map.json`), admission for changed tests. After the overhaul, a wide change (Package.swift, scripts/test.sh, scripts/lint.sh, FabricTest*, FabricCore) runs `all` |
| T3 | landing, merge candidate | `scripts/test.sh gate`: `scripts/lint.sh --gate` against the base, then `admit`, then `all` (under 10 min), one exit status, each step stopping the run when it fails; before the lock, rerun T2 for anything that landed in between |

During the overhaul T3 is replaced by the transition rule:

- Converted targets (listed in `.build/process/targets.json`) run in full at T2 and at landing, for every change, wide or not.
- Legacy targets run only as area-filtered runs for the areas the non-wide part of the diff maps to. A wide-only diff runs no legacy tests at T2.
- Cross-area regressions are left to the daily health run on develop, which bisects over merge commits.
- Coverage gaps are tracked files that map to source paths: the pending lines of `scripts/test-verdicts.txt` (deleted tests not yet replaced) and `scripts/coverage-suspended.txt` (the functional and count clauses of Budget suites that stop gating once `bench` leaves `all`, each with its replacement package; CR-W13-16). A change touching one of those paths waits for the replacement package or brings its own deterministic tests for those clauses. The daily health run runs the Budget half of `bench`, non-gating, and turns a functional failure into a fix item.
- A legacy test that fails on the branch runs once on the merge base. If it fails there too, it goes to flake intake. If it passes there, it blocks the change.

### Selecting the affected tests

`scripts/affected.py` (`scripts/test.sh affected [--base REF]` runs its selection; CR-W13-45) maps every path that differs from the merge base of HEAD and the base (default `develop`, uncommitted and untracked files included):

- Wide paths (`Package.swift`, `Package.resolved`, `scripts/test.sh`, `scripts/lint.sh`, `Sources/FabricTest*`, `Sources/FabricCore`) select only their own tests and are listed as wide. The caller applies the tier rule above.
- `docs/**` and Markdown outside `Sources/`, `Tests/` and `scripts/` run lint only.
- `Sources/<T>` selects every test target that depends on T, directly or not, through `Package.swift` (`swift package dump-package`, cached by the manifest's hash in `.build/affected/`) and the target edges of `scripts/test-runtime-edges.txt` (executables a test launches from the build products folder).
- The targets of `scripts/area-map.json` (integration, interop, system, ui, design) run only the areas whose modules or source folders the change touches. A module's own test target runs whole when no area names the folder. Any other target the graph reaches with no matching area is reported as narrowed out and left to the health run.
- A test file selects its area. A changed file without tests (support code) selects its whole target, and so does a file inside a folder `Package.swift` excludes from the target (a fixture its tests read), whatever it declares.
- The path edges of `scripts/test-runtime-edges.txt` add what reads a path at run time: peer folders, shared fixtures, scripts other tests run, `Localization`, `Packaging`. `none` marks a path nothing reads; `not-run` one only opt-in runs use.
- `scripts/**` selects FabricToolingTests, and lint's inputs also run lint. Any other path is unknown and runs everything.

Each suite of `scripts/test.sh` gets one `--filter` pattern: whole targets by module, areas by their test files' names, which end every test ID. FabricToolingTests checks the mapping against what the tests do: every test that launches a built executable, names a repository file in code or drives a peer must be selected by a change to it. A file counts as named when its path is a string literal of its own (or a folder an interpolated path is built under); a path that more literal text follows, such as the location in an expected lint finding or a line of a fixture's allow list, is text. When a test starts reading a new file, add the edge in the same change.

Interim tools, until E-AFFECTED and E-ADMIT-GATE land (P0-PROCESS, CR-W13-21). They live in the untracked, shared `.tools/process` and keep their state in the main checkout's `.build/process`:

- `verifykit tiers` prints a change's T1 and T2 checks under the transition rule. It reads `.build/process/targets.json`, which also holds the interim area map: the production folders each area folder of the four big targets is the primary test of. `scripts/area-map.json` is the checked-in successor of that map.
- `verifykit scan` greps the changed lines and changed `@Test` bodies for L17 to L21 and L28. It also refuses a test in a changed file that reuses an ID from `scripts/test-verdicts.txt`.
- `verifykit admit` and `verifykit select` are retired by `scripts/test.sh admit` and `scripts/affected.py --admit` (E-ADMIT-GATE, CR-W13-47). In a worktree whose `scripts/test.sh` has `admit`, they run those through the machine queue; only a branch that has not merged develop since then still gets the interim kit (20 repetitions of the enclosing suites and a serial pass judged on median and ceiling, no contention pass).
- `verifykit mutate-one` applies one mutation, runs once and restores the file byte for byte.
- `verifykit base-run` runs a legacy test that failed on the branch once on the merge base, in a detached worktree of the base. If it fails there too, it goes to `.build/run17/intake.jsonl`. If it passes there, or does not exist there, it blocks the change.
- `verifykit gaps` lists the pending verdict lines and suspended Budget lines whose source paths a change touches. Each pending verdict line is mapped through the tree of its first commit, where the deleted suite still exists.
- `health` is the daily health run. It runs on develop's tip at queue priority 0 in `.claude/worktrees/health`: the legacy `unit`, `ui`, `integration`, `interop` and `system` suites, and the Budget half of `bench`. `ui` holds FabricAppRoleTests since P0-RUNNER moved that target out of `unit`. `ui`, `integration`, `interop` and `system` run as filtered queue jobs of five area folders each, plus a last job that skips every suite the others name, so together the jobs run exactly the whole suite. A whole-suite job waits behind the agents' load limit and never starts. For the Budget half, bench.sh gets an empty `--measurements` folder, so no FabricBench scenario is built or timed. Nothing in it gates. `health bisect` skips a failing test that develop's `scripts/test-verdicts.txt` already lists: it is recorded as deleted and never probed. It runs each other failing test once on the previous run's commit, then searches the first-parent landings since then, probing each commit at most once. Since PROC-ORCH every run bisects its failures by itself (`health run --no-bisect` skips it), and `health auto`, which a timer may call as often as it likes, runs once a day. A failure that is already present goes to `.build/run17/intake.jsonl`. Otherwise the first failing landing gets a fix item: a blocking line of `.build/run17/elsewhere.jsonl` for the node that landing merged (`Merge <node>: <title>`). Each item is opened once; `.build/process/health/opened.jsonl` keeps their keys (kind, test, landing or tree). A Budget test's outcome depends on the machine's load, so the report marks its item as a lead for the replacement package, not a verdict on the landing, and opens nothing.
- `.build/process/leases.json` records the path leases. The exclusive infra paths are `Package.swift`, `scripts/test.sh`, `scripts/lint.sh`, `Sources/FabricTest*` and `Sources/FabricCore/Time`. A feature may add new test files in a folder that an overhaul package leases, but may not edit existing ones. `lease check` also reports the verdict and suspended-coverage paths a change touches.
- `land` lands one verified node into develop (PROC-ORCH, CR-W13-48). It holds the merge lock, a flock on `.build/process/merge.lock`, for the whole landing, so the landers of every workflow take turns. A node already on develop (its done marker in `.build/run17/done`, or its branch an ancestor of develop) is never merged again, so a restart redoes no landed node. The branch must be the verified commit, or descend from it only through merges of develop and docs-only commits. The commits a merge brings in from develop are not counted (each landed through its own verification); a merge counts by its hand resolution, the paths where its tree differs from git's automatic merge of its parents. A clean merge of develop, or one resolved in docs only (a renumbered change record), passes and gets the union recheck below; code resolved by hand goes back to the verifier. The merge (`Merge <node>: <title>`, `--no-ff`) is made in the lander's worktree `land-17`. A conflict, or a change-record number the merge duplicates, is handed back unmerged. A develop verdict of the outcome history whose test the change deletes gets its verdict line copied into `scripts/test-verdicts.txt` in the merge commit; nothing is copied for a test the change keeps. Then an incremental build with zero warnings runs, skipped for a docs-only merge. If develop moved since the verified commit, T2 runs again for the union of both sides: `scripts/test.sh affected --base <the develop commit the verifier saw>`, and lint when that selection does not lint. The release build stays with the verifier. A selection meaning everything stops instead of running every suite under the lock. The checks of one candidate tree run once (`.build/process/land/checks/<tree>.json`), and `--unrelated` names an old failed test that goes to intake rather than being run again. Then the main checkout fast-forwards, and the landing starts over if develop moved meanwhile. Last come the done marker, the ledger line and the removal of the node's worktree and branch.
- `ledger` reads the cost ledger, `.build/process/ledger.jsonl`. Each landed change has one line, computed from the queue's job records: the jobs whose label names the node or that ran in its worktree. A line holds queue wait (total, median and per class), machine minutes, verifier rounds, jobs per role, and the merge lock's wait and hold. `ledger report` prints the table. `ledger pressure` exits 1 when the median build wait of the last 10 changes passes 5 minutes, the signal to cut feature slots first. `ledger weekly` compares landings per day with the 2026-10-27 baseline. `ledger backfill` writes recovered lines for the nodes that landed before the ledger existed.
- `dag check --script <orchestrator script>` reads the node data the run-17 workflow inlines. Each `scripts/test.sh` chain package must wait, directly or not, on the one before it: P0-RUNNER, E-REPORT, E-HISTORY, E-AFFECTED, E-ADMIT-GATE, E-WATCHDOG, L-TOOLS, U-TOOLING, L-RULES-BOUNDARIES, E-RUNNER-FINAL. So two of them never run at once. The check also fails when a node waits on itself, or when more than one chain package has a branch and no done marker. With `--done <file>` it fails when a relaunch's done list leaves out a node develop already holds. `land done` prints that list. `dag groups --write` writes `.build/process/groups.json`: the chain, the slots, and the audit groups in order of their earliest wave-14 consumer.
