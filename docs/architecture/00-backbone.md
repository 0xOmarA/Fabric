# Fabric architecture 00: the backbone

Status: binding. This file fixes the cross-cutting contracts that the four
subsystem designs (`10-process-and-notifications.md`, `20-data-core.md`,
`30-e2ee-and-identity.md`, `40-edge-and-surface.md`) build on. A subsystem
design may add detail inside these contracts; it may not contradict them.
Changing a contract follows section 10.5.

Integration revision (2026-10-03): every "Backbone issues" request of the four
subsystem documents and every break of the adversarial reviews has been
decided, and the accepted changes are applied in place below. The reviews and
their resolutions are in git history
(`git show 840fb559f:docs/architecture/attacks/`). The entry point to the whole
design is `docs/ARCHITECTURE.md`.

Round-two revision (2026-10-03): the round-two breaks assigned to the backbone
and data-core, the owner's signing decision (one Apple Development certificate)
and the verified single-bundle agent model (the agent is the headless role of
the app's own executable) are applied in place, as are the backbone changes
the other round-two resolutions requested.

Round-three revision (2026-10-03): the round-three breaks whose primary target
is the backbone or data-core are fixed in place. Mechanisms were removed or made
stricter rather than patched: role dispatch has one canonical specification
(1.4.1) that refuses rather than falls back; spill files are process scratch
that no committed row depends on (2.1); a yield waits only for a response that
is already receiving bytes (3.3); a quarantined delta's gap reaches the
response's end and its receipts are applied at once (2.7); failed intents
never block their successors (4.2).

Inputs: `docs/REQUIREMENTS.md`, `docs/research/FAILURE-MODES.md` (Laws 1 to 24, critical modes
C1 to C106), the domain reports under `docs/research/failure-modes/`, the
Matrix v1.19 spec in `.tools/matrix-spec`, and facts verified on this machine
(section 0.3). The v1 draft (in git history) was mined for verified facts
only; no mechanism here is inherited from it or from any Element client or SDK.

Contents

0. Ground rules, Swift conventions, verified facts
1. SwiftPM target graph
2. Core data flow
3. Ownership: one fenced writer across the app and the agent
4. Durable intents: commands, intents, steps, retry policy
5. Typed failures and explicit uncertainty
6. Concurrency rules
7. Observability
8. Parsing and identifiers
9. Laws and critical failure modes the backbone closes
10. Subsystem interfaces
11. Backbone acceptance tests
Appendix. Superseded facts

---

## 0. Ground rules, Swift conventions, verified facts

### 0.1 Design rules

| Rule | Meaning |
|------|---------|
| B1. The database is the model | Every fact Fabric acts on lives in SQLite. Memory holds bounded working sets and caches whose validity is checkable (3.5). |
| B2. One transaction per external input | A sync response, a command import, a recorded network outcome, a pagination page: each is applied by exactly one fenced write transaction that also recomputes every derived value it affects (2.3). |
| B3. Commit before act | No side-effecting request leaves the process unless the exact bytes it carries, and every local state change it depends on, are already committed (4.4). |
| B4. Uncertainty is a type | Unknown, unavailable and absent are distinct enum cases at every boundary (5.5). |
| B5. Classify once, decide once | Every failure is classified into one `FailureClass` at the boundary where it happens; one policy function decides what follows (5.1, 4.6). |
| B6. Kill-safety equals crash-safety | Every process may be killed at any instruction. Correctness never depends on cleanup code running. |
| B7. The main thread only draws | Enforced by target boundaries and API shape, not by discipline (6.2). |

### 0.2 Swift conventions (the owner's CLAUDE.md, applied to Swift)

| Convention | Swift form |
|-----------|-----------|
| Enums over flags | No `Bool` stored property, parameter or column distinguishes cases; use an enum (even two-case). Sets of enum cases replace option sets. |
| No sentinels | `Optional` only where absence is certain: a key absent from a decoded object, or, inside an implementation, a row not found by a successful query (a repository's API reports that as a domain case such as `.confirmedAbsent`). Everywhere else a domain enum (5.5). No `0`, `-1`, `""` placeholders in Swift or SQL; SQL `NULL` only where the Swift side is such an `Optional`. |
| Typed errors | Every throwing function uses typed throws, `throws(SomeError)`. `any Error` appears only where a platform API forces it, and is classified on the next line. |
| Validated newtypes | Constrained values have `init(_:) throws(TypeError)`. No unchecked initialisers outside test-support targets. |
| No tuples in signatures | Parameters and returns use named structs; tuples only inside closures. |
| Narrow access | `package` is the widest level. Nothing is `public`. `private`/`internal` by default. |
| Doc comments | Every declaration has `///`. A symbol-graph check fails the run on a missing comment (lint L6, 1.7). |
| No crash paths | No `!` unwrap, `try!`, `as!`, implicitly unwrapped optionals, `fatalError`, `precondition` outside tests and `Package.swift`. |
| File order | Type, its extensions, private helpers, the file's error type, then nothing else. Files split by responsibility. |
| Explicit generics | `decode(RoomId.self)` and `Knowledge<RoomEncryption>.unknown(...)` rather than type annotations on the left. |
| Tests | Swift Testing only. Every test body contains exactly `// Arrange`, `// Act`, `// Assert`. Names state scenario and outcome (`fencedWriterRejectsCommitAfterGenerationBump`). Assertions check returned data, never just success. |
| Concurrency | No `@unchecked Sendable`, no `nonisolated(unsafe)`, no `DispatchQueue.main.sync`, no locks across `await`. |
| Memory safety | `.strictMemorySafety()` on every target; `unsafe` only in the island files of 1.6. |

### 0.3 Platform requirements

| Reference | Requirement |
|---|---|
| F1 | Ownership uses `flock`; a suspended owner is never displaced (3.2). |
| F2 | The lock alone is not enough; every write transaction checks a fencing generation in the database (3.2). |
| F3 | Power-loss durability needs `fullfsync=1` set explicitly (2.4). Every file keeps `checkpoint_fullfsync=1`: a checkpoint whose database pages are not flushed before the WAL restarts can tear the b-tree on power loss, so a file that may lose its last commits must still never be corrupted (2.4). |
| F4 | Durability cannot be raised mid-transaction, so durability is a fixed property of each database file, chosen at open by its `StoreDurability` class (2.4). Power-safe commits are paid only where a power cut could otherwise lose crypto state, acknowledged data or user commands, and the user-visible echo never waits for one (2.4, 4.2). |
| F5 | Cross-process cache invalidation and read-only readers (3.4, 3.5). |
| F6 | The fencing protocol of 3.2. |
| F7 | Every connection disables double-quoted strings (C7). |
| F8 | WebRTC is a path binary target under `.tools/vendor/` (1.4). |
| F9 | The `Fabric` executable carries both rpaths (1.4). |
| F10 | `scripts/fetch-webrtc.sh` downloads and verifies; no URL binary targets (1.4). |
| F11 | The target graph rules are checked by every build (1.3), through the manifest's `require`, which exits and never traps. |
| F12 | Manifest settings of 1.3. |
| F13 | Store executors are an island file; cross-process wakeups use `DistributedNotificationCenter` (1.6, 2.5). |
| F14 | Secrets and user text are unloggable by construction (7.3). |
| F15 | The contract shapes below are buildable. |
| F16 | `scripts/test.sh` wraps the flag (1.5). |
| F20 | The first acquisition of a new boot session runs the identity gate, marks every outbound Megolm session retiring and jumps the one-time-key counter; rollback detection at any time is the custody watermark mirrored into the Keychain item (EI 1.7). There is no custody epoch. |
| F21 | A first-byte deadline must include server compute time for requests that compute (5.1, ES 1.2.1); event age carries federation clock skew and is evidence, never a deadline (3.7). |
| F18 | The app and the agent share one device's transaction namespace (4.5); acknowledgement is the next `since` (2.6). |
| F22 | One binary can serve both roles: linking app-only code costs the headless role nothing as long as no app-only code runs, which the role libraries and the role dispatch of 1.2 (G3, G8, L15) enforce and BB-A28 measures. |
| F23 | One bundle, one bundle identifier, one notification permission and one delivered list for both roles; the agent is the app executable in its headless role (1.4); every real bundle is signed with the Apple Development identity (1.4). |
| F25 | SwiftPM stays the build system and `swift test` runs every core suite; Instruments profiling and UI automation are an optional layer (1.5). |

## 1. SwiftPM target graph

One package at the repository root, tools version 6.2, `platforms:
[.macOS(.v26)]`. Every target has a level; a target depends only on strictly
lower levels, and the manifest itself refuses to evaluate otherwise.

### 1.1 Targets

Owners: **PN** process-and-notifications, **DC** data-core, **EI**
e2ee-and-identity, **ES** edge-and-surface. "Frozen API" means the API shape is
fixed by this document and changes only through 10.5; the owner subsystem implements it.

| L | Target | Kind | Owner | Responsibility | Depends on | Frameworks allowed |
|---|--------|------|-------|----------------|-----------|--------------------|
| 0 | `FabricJSON` | library | DC, frozen API | Tape parser over `Data`, `JSONView`, `RawJSON`, `JSONValue` (byte-exact keys, lossless numbers), canonical JSON, `JSONDecodable`/`JSONEncodable` (and `JSONCodable`, both) with typed throws, `Decoded<T>` (8.2). | none | Foundation (`Data` only) |
| 0 | `FabricSQLite` | library, unsafe island | DC | The only code touching the SQLite C API: connections, statements, typed binding, transactions, serial executors, DQS off, result-code mapping; and, for test processes only, the test VFS (`SQLiteTestVFS`: a non-flushing shim over the unix VFS with sync ledger, I/O-ordinal faults and power-loss images; ES 1.13.5, CR-W13-31); the sealed-page file layer of the search file (`SealedPageVFS`, AES-GCM per page, DC 2.8). | none | SQLite3, Dispatch, CryptoKit |
| 0 | `FabricOrdering` | library | DC (2026-11-18) | Equality and order by a key (`KeyedEquatable`, `KeyedComparable`), with `==` and `<` written once: an explicit operator in a library makes every declaration edit there recompile every file above it that uses the operator (lint L51, its one exception). | none | none |
| 0 | `WebRTC` | binary target | ES | Google WebRTC M154 XCFramework, path `.tools/vendor/WebRTC.xcframework`. | none | n/a |
| 1 | `FabricWebRTCAudio` | headers target | ES | The `RTCAudioDevice` protocols of WebRTC M154, which the framework's macOS slice compiles but whose header it leaves out, declared again (the delegate marked `NS_SWIFT_SENDABLE`) so FabricCallMedia's `SilentAudioDevice` can be a factory's audio device; one `.m` file that only imports the header, no code. App only. | WebRTC | Foundation, AudioUnit |
| 0 | `FabricTestScratch` | test support | DC | Scratch folders of tests inside the repository (CR-W0-11): one folder per test process under `<repository>/.build/test-scratch/` (or `FABRIC_TEST_SCRATCH_ROOT`, which `scripts/test.sh` sets to a folder of its run), guarded by a `flock` on a lock file opened close-on-exec (`O_CLOEXEC`, so no child ever inherits it) and held for the life of the process; the first use sweeps the folders of processes that are gone, touching only entries named `<pid>-<8 hex digits>` (with `.lock` or the staging `.<name>.lock-new`), so a root shared with other tools keeps everything else; `withScratchDirectory(named:)` scopes delete their folder when they return, throw or are cancelled, and `TestScratch.folder()`/`newFolder(named:)` hand out folders of the innermost scope. Linked by every test target, `FabricTestHarness`, `FabricTestStore`, `FabricTestDoubles` and `FabricBench`. | none | Foundation, os, Synchronization, System |
| 0 | `FabricTestBeeps` | test support (C), test targets only | ES | The AppKit beep guard of every test process (ES E5; docs/TESTING.md section 2 "Devices"): one Objective-C file whose constructor runs as the test bundle loads, before any test, and, in a process with AppKit, replaces the responder chain's three beeping ends (`noResponderFor:` for a key down, `doCommandBySelector:` and `insertText:` with no responder left) with recorders and sets AppKit's alert type to none; each recorded beep goes to `fabric_test_appkit_beep`, which FabricTestScratchTesting defines. A second file, the window guard (`FabricTestWindows.m`), installs the same way: when the run asks for the built-in display (`FABRIC_WINDOW_SCREEN=builtin`) and another display is attached, NSWindow's ordering and frame calls and NSMenu's pop-ups report a visible window whose AppKit frame touches another display, or a menu about to pop up there, with its class, level and frame, to `fabric_test_window_off_screen`, which FabricTestScratchTesting defines to fail the test (`TestWindows`). The same file places what a test process shows (2026-11-16): under the same conditions, a window about to be ordered in, a visible window that moves, and the host of a sheet as the sheet begins (shown or not) take a frame on the built-in display by `WindowScreenPlacement`'s rule (`fabric_test_windows_placed`), so SwiftUI's sheet windows and alerts begun on a host that never showed, alerts run as panels and system popups such as the password AutoFill list open there in AppKit's own coordinates; a window that never shows keeps its frame. `fabric_test_windows_stand_in` lets the placement's tests judge by stand-in displays. Objective-C runtime only, no AppKit import. | none | Foundation, Objective-C runtime |
| 0 | `FabricTestSearchQuality` | test support, test code only | DC (the search yardstick, 2026-11-16) | The search yardstick: a company's chat generated from a seed (people with look-alike names, channels, direct conversations, threads, files, edits, deletions, seven languages, typing mistakes; 10,000, 100,000 or 1,000,000 messages), the graded questions written into it with their truth (`QueryBook`, by the statements of `docs/research/search-spec-proposal.md`), and `SearchEngineUnderTest`, the one small protocol an engine, today's or a prototype, is measured behind. Swift standard library and Foundation only, so a prototype in test code adopts it without importing production search code. Never in the bundle. | none | Foundation |
| 0 | `FabricCrashFile` | library (C), app | PN | The test copy's crash file (1.6.1): handlers for the fatal signals that write the crashing frame, the stack and the images to `crash-<role>-<pid>.txt` in `FABRIC_DATA_ROOT` and to standard error with async-signal-safe calls, then `_exit` with 96 plus the signal, so a test copy never dies of a signal and macOS neither reports it nor shows its Problem Reporter window; and `fabric_crash_file_trap`, the trap instruction a crash point's `trap` rule executes. Debug builds only: a release build compiles the file to nothing. One C file, no Swift. | none | libc (`signal`, `execinfo`, `dlfcn`) |
| 1 | `FabricTestScratchTesting` | test support, test targets only | DC | The `.scratchDirectory` Swift Testing trait: a `withScratchDirectory` scope around every test case it applies to (CR-W0-11); the `.reportRun` condition and `ReportRun`/`ReportFigure` of the non-gating `*ReportTests` suites (CR-W13-26); `AppKitBeeps`, FabricTestBeeps' reporter: a recorded AppKit beep is an issue of the test whose action made it unless the test expects it (`AppKitBeeps.expecting`). The only test-support target that imports `Testing`, which is why no executable links it. | FabricTestScratch, FabricTestBeeps | Foundation, Synchronization, Testing |
| 1 | `FabricCore` | library, frozen API | DC | Identifiers and byte identity (8.5), `Knowledge` and the uncertainty enums (5.5), `FailureClass` and `RetryPolicy` (5.1, 4.6), secret and user-text wrappers (7.3), time sources and `ServerInstant` (3.7), the time kernel (`Activity`, tracked groups and waits, `WakeSignal`, `SystemSleep`, `OpenedClock`, `Stopwatch`, `MachineInstant`, `JitterSource`; 3.7, CR-W13-19, CR-W13-37), the resource census (`ResourceCensus`, `LiveCounter`, `LiveToken`, `HeldBytes`, `RunTally`, `CensusSnapshot`; 6.4, CR-W13-27, CR-W13-145), `TraceID`, `CommitSeq`, `OwnershipGeneration`, `AccountKey`, `AttentionFacts` and beside it the `InputIdleSource` protocol (system-wide input idle time, 2.3), `SyncBatchKind`, `ObservationWindow`, `DestructiveConsent`, `ReadEvidence`, `NotificationIdentifier` (the value carried by `CommandOrigin`, 4.3; PN defines its encoding), `LaunchRole` and `LaunchArgumentError` (the role dispatch of the bundled executable, 1.4.1), the `Log`/`Signposts` facade (7), `FabricPaths` and `AccountFolder` (the folders inside an account directory or an account's cache directory, which never create it, 3.1), generated `BuildIdentity`, debug `CrashPoint`, the one rule for names other people choose (`DisplayNames`: what is drawn, and when two names look alike, hostile-input A8), and `TestCrashFile`, which installs the test copy's crash file in a debug build of the tests channel (1.6.1). | FabricJSON, FabricCrashFile | Foundation, os, Synchronization |
| 1 | `FabricMCPRelay` | library | AA | The relay pump the bridge and the test host share (AA 2.2, 3.2): stdin and stdout lines in 256 KiB chunks, the inbound line bound, the agent-directed retain journal, reconnect and replay, pre-computed drop answers, `BridgeFrame`, `AgentFrame`, `CloseReason` and the `RelayUpstream` protocol (CR-W12-48, CR-W12-65). | none | Foundation |
| 2 | `FabricProtocol` | library | DC (folder `Crypto/` owned by EI) | Matrix data model: room versions and their rules, event envelopes per location, every content type with open enums, relations, redaction algorithms, power levels, push-rule data model, sync wire models, to-device and key wire models. | implicit only | Foundation |
| 2 | `FabricCrypto` | library | EI | Pure primitives and protocols: X25519/Ed25519/HKDF/HMAC/AES (CryptoKit + CommonCrypto), Olm, Megolm, SAS, SSSS, backup cipher, attachment cipher, QR codec. No I/O, no state. | implicit only | CryptoKit, CommonCrypto |
| 2 | `FabricStore` | library, frozen API | DC | Store engine: file layout, open and migrate (module schemas), role locks and `OwnershipLease`, `FencedWriter`, `ReaderPool`, `WriteTransaction` and the commit pipeline (2.3), projection registry, `ChangeFeed`, sealed-column codec over a `SealingKeyProvider`, command inbox database (4.2). Knows no Matrix semantics beyond identifiers. | FabricSQLite | Foundation, CryptoKit (sealing), os (logging), Synchronization (Mutex) |
| 2 | `FabricComponents` | library, MainActor default | ES | Shared AppKit and SwiftUI components, the account-scoped person picture, and the offscreen component gallery. App only. | implicit only | AppKit, SwiftUI, CoreImage |
| 2 | `FabricTestHarness` | test support | DC (core: tuwunel, nio, fault proxy, port reservation, `CrashPoint` driver); ES (folders `Calls/`, `Auth/`, `Media/`: aiortc peer, OAuth browser stand-in, ES faults; `Design/`: the design harness of DESIGN.md 5, CR-W14-14); EI (`Peers/EI/`); PN (`Peers/PN/`) | Spawns tuwunel through `ServerFarm` (template clones; a test is a tenant with unique users and names, CR-W13-56), matrix-nio, vodozemac and aiortc peers over JSON lines with stdin lifelines (one nio peer host per test process, CR-W13-61), and the multiplexed fault proxy: one listener per test, virtual long polls by default and server timers (token expiry, long-poll timeout, `unsigned.age`, `Date`) on the listener's virtual clock (CR-W13-60, CR-W13-66); its profiles (`spec-minimum`, `lazy-everywhere`, `hostile`, `skewed-age`) are cases of the tests whose path depends on a server quirk, never a whole-suite sweep (docs/TESTING.md rule 7). Imports no Fabric code above `FabricCore`. | FabricTestScratch | Foundation, Network |
| 2 | `FabricTestTime` | test support | DC | The manual clocks and time sources every test drives instead of real time (docs/TESTING.md, CR-W13-18): `ManualClock`, `ManualTimeSource` (3.7, CR-W13-29) and the event waiters `CountWaiters`, `EventLatch` and `ClockFreeLatch`. Linked by every test target and by `FabricTestStore`, `FabricTestServer` and `FabricTestDoubles`, so any test can inject one clock into the code under test; it never imports `Testing` (G4). | implicit only (FabricCore) | Foundation, os, Synchronization |
| 2 | `FabricMCP` | library | AA | The protocol, with no Fabric domain knowledge (AA 2.2): JSON-RPC 2.0 framing and codec, `MCPMethod`, both eras, `MCPSession`, listen streams and legacy subscriptions, `SealedToken`, `MCPHandler`, `MCPListener` and `MCPConnection` (CR-W12-48). | FabricMCPRelay | Foundation, CryptoKit |
| 3 | `FabricAPI` | library | ES | `Endpoint` protocol and all 166 operations, `MatrixErrorKind` (52 codes + `M_UNKNOWN_POS`), UIA types, `NetworkFailure` (5.1), the `RequestSender`, `TransferSender` and `CredentialSource` protocols, the only media URL builder, and the staging writer both media preparers share (`Staging/`, CR-W12-60, CR-W12-101). | FabricProtocol, FabricCrypto | Foundation |
| 3 | `FabricWork` | library, frozen API | DC | Durable intent engine: command import, intents, steps, lanes, dependencies, verification, resume, application of `RetryPolicy` (4). | FabricStore | Foundation, os (logging only) |
| 3 | `FabricPush` | library | PN | Pure push-rule evaluator, spec default rules (generated Swift), `PushEvaluationContext`, notify/highlight/sound decisions, `PushContextSource` protocol. | FabricProtocol | Foundation |
| 3 | `FabricRichText` | library | ES | One HTML tokenizer and sanitiser into a typed document tree; projections to attributed text, plain text (notifications, previews, search, accessibility), Markdown-to-HTML for the composer; reply-fallback stripping; mention and link detection. | FabricProtocol | Foundation |
| 3 | `FabricStringsBase` | library | ES | The part of the strings that seldom changes: `L10nResolver` (base-language fallback, translations validated against the asking key's base, keyed on the key's text), the single-pass positional `L10nFormatter`, templates and plural forms, and `L10nKeyed`, which every generated key list conforms to (ES 1.8.13). The modules that show a few strings (FabricNotify, FabricAgentRole) depend on it alone and get their own generated key file with only the keys listed for them in `Localization/module-keys` (G9). | FabricCore implicit | Foundation, os, Synchronization |
| 4 | `FabricStrings` | library | ES | The generated list of every key (`L10nKey`) and the typed `L10n` functions, used by the window (FabricUI, FabricAppRole); it changes with every new string, so only the window depends on it (G9). Re-exports FabricStringsBase. | FabricStringsBase | Foundation, os |
| 3 | `FabricTestStore` | test support | DC | Store support for tests: template-cloned stores (`StoreTemplates`), the test VFS, commit waits (`CommitWait.until(feed:idle:_:)`, failing at `Activity.idle()`), crash worlds (`CrashWorld`, `CrashMatrix`; CR-W13-32), the shared Keychain double (`MemoryKeychain`, with items and statuses of its own because FabricAccount sits above it) and work-count helpers (CR-W13-18, CR-W13-28). Below `FabricTestDoubles` so that every `<Library>Tests` target whose library reaches `FabricStore` links it (1.5). | FabricStore, FabricSQLite, FabricTestScratch, FabricTestTime | Foundation, os, Synchronization |
| 3 | `FabricMCPTesting` | test support | AA | The protocol-only handler that drives FabricMCP without the agent-access server, for the test host and the platform probe. | FabricMCP | Foundation |
| 3 | `FabricMCPBridge` | executable `fabric-mcp`, bundled at `Contents/Helpers/` | AA | `main.swift` and `XPCRelayUpstream`, about 200 lines (AA 3.2). | FabricMCPRelay | Foundation, XPC, Dispatch |
| 4 | `FabricNet` | library | ES | URLSession transport and the single `RequestCoordinator` (single flight, negative cache, per-server breakers, per-operation 429 pause (keyed by `RequestScope` and `OperationID`; `RateClass` is only the concurrency pool, ES 1.3.5), connectivity gate, first-byte and idle deadlines, byte-progress reporting, resumable transfers); classification into `NetworkFailure`; implements `RequestSender`, `TransferSender`. | FabricAPI, FabricProtocol | Foundation, Network, CryptoKit (single-flight body digests), Security (a test copy's trusted authority for loopback servers, `ServerTrust`: anchors added to one presented chain, never the Mac's trust settings or a keychain) |
| 4 | `FabricE2EE` | library | EI | Crypto state machine over `WriteTransaction`: device tracking, OTK and fallback lifecycle, Olm and Megolm session management, key distribution and withheld, forwarding, decryption service and undecryptable index, cross-signing, verification, SSSS, backup, trust, history sharing; `CryptoIngest`, `EncryptionService`, `RoomFactsSource` (declared here, implemented by DC). | FabricCrypto, FabricProtocol, FabricStore, FabricWork, FabricAPI | Foundation |
| 4 | `FabricAccount` | library, unsafe island files | EI | Secret store (Keychain), credential storage and the owner-only token refresher, discovery, login (password, OAuth, SSO, UIA), account registry, store identity binding, rollback and copy detection (host UUID, boot session), logout journal; implements `CredentialSource` and `SealingKeyProvider`; declares `WebAuthenticator`. | FabricAPI, FabricStore, FabricWork, FabricCrypto, FabricProtocol | Foundation, Security |
| 4 | `FabricVoIP` | library | ES | Call signalling state machine (`m.call.*`), glare, call-state projection (ring facts, answered elsewhere), TURN credential cache, `CallMediaEngine` protocol. No WebRTC import. | FabricProtocol, FabricStore, FabricWork, FabricAPI | Foundation |
| 4 | `FabricMedia` | library | ES | Media repository for display: one fetch state machine per resource, thumbnail and download cache (app-only SQLite index), ImageIO decoding at display size, animated frames, attachment decryption on download; declares `OutgoingMediaReader` (implemented by DC). | FabricAPI, FabricCrypto, FabricProtocol, FabricSQLite | Foundation, ImageIO, AVFoundation, UniformTypeIdentifiers, CoreGraphics, CoreVideo, CryptoKit |
| 4 | `FabricTextLayout` | library, unsafe island file | ES | Core Text layout and measurement off the main thread. | FabricRichText, FabricProtocol | CoreText, CoreGraphics |
| 4 | `FabricTestServer` | test support | ES | In-process server support for tests: the memory homeserver (`MemoryHomeserver` with its request log, long polls on its own manual clock, scripted answers, stateful routes and response shaping; CR-W13-43), in-process peers and their routes (CR-W13-18). Below `FabricTestDoubles` so that every `<Library>Tests` target whose library reaches `FabricAPI` links it (1.5). | FabricAPI, FabricCrypto, FabricProtocol, FabricTestTime | Foundation, os, Synchronization |
| 5 | `FabricSync` | library | DC | Sync engine (classic `/v3/sync`), normalisation, batch pipeline, room state, timeline with persisted gaps, pagination, membership completeness, summaries, receipts and unread projections, relations index, outgoing room events including media upload steps and the attachment preparation core (CR-W12-60, CR-W12-101), per-room repair, shared-document (account data and state) editor; implements `RoomFactsSource`, `PushContextSource`. | FabricE2EE, FabricCrypto, FabricWork, FabricStore, FabricAPI, FabricProtocol, FabricPush, FabricRichText | Foundation, ImageIO, CoreGraphics, UniformTypeIdentifiers |
| 5 | `FabricSearch` | library | DC | Search index projection in the account store (FTS5), coverage tracking, back-fill jobs, query engine. | FabricStore, FabricWork, FabricRichText, FabricProtocol, FabricSQLite | Foundation |
| 5 | `FabricCallMedia` | library | ES | `CallMediaEngine` over WebRTC. App only. | FabricVoIP, FabricProtocol, WebRTC, FabricWebRTCAudio | Foundation, AVFoundation, CoreMedia, CoreVideo, ScreenCaptureKit |
| 6 | `FabricSearchEngine` | library | DC | The search engine under construction (`Engine/`: index contracts, tokens, match plans, records, text columns; `Analysis/`: the search analyser, index tokens and term alternatives over the system's word splitter and word forms; the reader and writer as they land). The seam (`Seam/`), the query language (`Language/`) and the value types an answer carries (`MatchGrade`, `MatchSpan`, `RankingBound`, the message kinds, in `Query/SearchAnswerValues.swift`) stay in FabricSearch, split from FabricSearch so its daily interface changes rebuild only it and FabricSearchTests, where its tests live beside the search fixtures; nothing above FabricSearch depends on it (G10). | FabricSearch (also imported into every file, so a file moved from FabricSearch compiles as it is), FabricStore, FabricRichText | Foundation, NaturalLanguage |
| 7 | `FabricSearchWiring` | library | DC | The search file's engine behind the search seam (`SearchFileEngines`, the one conformance to FabricSearch's `SearchFileEngineMaking`): each account's engine reads the owner's search file in one snapshot of the account store with the file attached, through the engine's reader, and answers in the seam's types (`docs/research/search-spec-proposal.md#the-search-engine-contract`). The one node that depends on FabricSearchEngine, and only FabricAppRole and FabricAgentRole depend on it, each handing it to the seam with the switch's choice (G10); its tests live in FabricSearchTests. | FabricSearchEngine, FabricSearch, FabricNotify, FabricSync, FabricStore, FabricCore | |
| 6 | `FabricNotify` | library | PN | Notification ledger projection (horizon eligibility, arrival classification, catch-up policy, focus suppression, withdrawal, presented rows), `PresentationReconciler` (the owner's poster, 3.6), `NotificationPresenter` protocol, delivery-health model. | FabricSync, FabricE2EE, FabricVoIP, FabricPush, FabricRichText, FabricStringsBase, FabricWork, FabricStore, FabricProtocol | Foundation |
| 7 | `FabricRuntime` | library | PN | Process roles (`ProcessRuntime(role:)`), `OwnershipCoordinator` (acquire, yield, handover policy), `AccountRuntime` composition (registers projections, intent kinds, command handlers; wires protocols to implementations), supervision, startup state machine, delivery watchdog, OS-event protocols. Shared by both roles and the test host. | FabricNotify, FabricSync, FabricSearch, FabricE2EE, FabricAccount, FabricNet, FabricVoIP, FabricWork, FabricStore, FabricAPI, FabricPush, FabricProtocol | Foundation |
| 8 | `FabricPlatform` | library | PN | macOS adapters: `UNUserNotificationCenter` presenter, `SMAppService` registration, `NSWorkspace` sleep/wake/session, `NWPathMonitor`, `DistributedNotificationCenter` process signals, holder verification with `NSRunningApplication`, system input idle (`SystemInputIdle` over `CGEventSource`, implements `InputIdleSource`), `OSLogStore` exporter, the one-fix location source (`CoreLocationSource`, implements `LocationSource`, CR-W14-48). | FabricRuntime, FabricNotify, FabricStore | AppKit (NSWorkspace, NSApplication, NSRunningApplication only), CoreGraphics (`CGEventSource` input idle only), UserNotifications, ServiceManagement, OSLog, Network, CoreLocation (`CoreLocationSource` only) |
| 8 | `FabricPresentation` | library, MainActor default | ES | `@Observable` view models, item builders, formatters, search and settings models, and the sign-in and session models with their base `StateModel` (`Auth/`, `Forms/`), which the window shows and the test host drives without the window (G11). No AppKit. (The attention publisher lives in FabricUI; the receipt gate is PN's, in FabricRuntime.) | FabricOrdering, FabricRuntime, FabricNotify (CR-W7-19), FabricSync, FabricSearch, FabricE2EE, FabricAccount, FabricWork, FabricStore, FabricProtocol, FabricAPI, FabricVoIP, FabricMedia, FabricRichText, FabricTextLayout | Foundation, Observation |
| 8 | `FabricAgentAccess` | library | AA | The agent-access server (AA 2.2, 5): `AccessServer` (implements FabricMCP's `MCPHandler`), the tool definition (`AccessTool`, `QueryTool`, scope rules, gates, effects), the catalog with its build-time checks and the generated production index, the dispatch pipeline, `AccessRateLimiter`, `ToolError` and its wire forms; as built so far by W12.7 (CR-W12-102). Inside G3's closure: no Presentation, UI, TextLayout, Media, CallMedia, WebRTC or AppRole. | FabricMCP, FabricRuntime, FabricNotify, FabricSync, FabricSearch, FabricE2EE, FabricAccount, FabricNet, FabricVoIP, FabricWork, FabricPush, FabricStore, FabricAPI, FabricProtocol, FabricRichText, FabricCrypto | Foundation, os |
| 8 | `FabricTestDoubles` | test support | each owner, own folder | `FakeRequestSender` (a required `time:`; held requests are tracked waits, CR-W13-29), `MemoryTransport` (FabricNet's `HTTPTransport` over `MemoryHomeserver`s, CR-W13-43; with `.urlLoading` collection each answer goes through FabricNet's `AnswerCollection`, CR-W13-133), `TestClock` and `TestTimeSource` (type aliases of FabricTestTime's `ManualClock` and `ManualTimeSource`), `RecordingPresenter`, `EphemeralSecretStore`, synthetic sync bytes, crash-point driver, the `KeychainBackend` conformance of FabricTestStore's `MemoryKeychain` (CR-W13-32). | FabricRuntime and every target whose protocol it fakes, FabricTestScratch, FabricTestTime, FabricTestStore, FabricTestServer | Foundation, Synchronization |
| 9 | `FabricUI` | library, MainActor default | ES | AppKit and SwiftUI views, Core Text drawing, accessibility, `ASWebAuthenticationSession` (`WebAuthenticator`), `AttentionPublisher` (publishes `AttentionFacts`). | FabricComponents, FabricPresentation, FabricPlatform, FabricAccount, FabricRichText, FabricTextLayout, FabricMedia, FabricCallMedia, FabricVoIP, FabricProtocol, FabricStore, FabricWork, FabricSync, FabricStrings, FabricAPI | AppKit, SwiftUI, QuartzCore, AVKit, QuickLookUI, AuthenticationServices, CoreImage, Accessibility (the Auto-play animated images setting, DESIGN C42) |
| 9 | `FabricAgentRole` | library | PN | The headless role of the one `Fabric` executable (`AgentRole.run()`): it creates no `NSApplication` (PN 1.2.4), installs signal handling, runs the main run loop and `ProcessRuntime(role: .agent)`. Everything the agent process executes is reachable from here and nothing else (G3). | FabricPlatform, FabricRuntime | Foundation |
| 9 | `FabricAgentAccessFixtures` | test support | AA | The fixture tools, resources, event kinds, command kinds with their registrations and the fixture read model of AA 7, as `FixtureCatalog.entries`, which `FabricHost --agent-access fixtures` composes after production's (AA 17.3; CR-W12-48, CR-W12-110). Linked only by `FabricHostKit` and the tests; Package.swift's G3 and G4 checks keep it out of the agent role and the bundle. | FabricAccount, FabricAgentAccess, FabricMCP, FabricRuntime, FabricTestDoubles, FabricAPI, FabricStore, FabricSync, FabricWork | Foundation |
| 10 | `FabricAppRole` | library, MainActor default | ES | The app role: `AppRole.run()` and the app role's composition root (runtime in role `.app` plus UI), called by the role dispatch of `Fabric`. | FabricComponents, FabricUI, FabricPresentation, FabricPlatform, FabricRuntime, FabricAccount, FabricAPI, FabricCallMedia, FabricE2EE, FabricNet, FabricNotify, FabricRichText, FabricStore, FabricStrings, FabricSync, FabricTextLayout, FabricVoIP, FabricWork, FabricSearch, FabricProtocol, FabricMedia | AppKit |
| 10 | `FabricHostKit` | test support | PN | Everything the test host is made of (1.5, PN 4.4): its environment, control lines, probes, provisioning, surface, `HostMember` (one host composed and run) and `HostProcess` (one member on the process's platform), so the `FabricHost` executable and an in-process rig of several members compose the same host. `HostPlatform` holds the parts a process and a rig member differ in: the `ProcessIdentity` (pid and instance) written into lock holder records, created stores and signals; the signals (`HostSignals` or the rig's bus); the lock holder probe; the lifeline (standard input and `SIGTERM`, and the process exits at the end; or in process, where `HostMember.run()` returns once every task of the host ended). Its `signIn` and session lines drive FabricUI's production sign-in model and sessions component (CR-W12-30), so it links FabricUI; its window lines (preview, directory, profile, message search) use the panes' components, so it links FabricSearch too. Linked only by `FabricHost`, `FabricHostTests` and `FabricSystemTests` (CR-W13-102). | FabricRuntime, FabricPlatform, FabricTestDoubles, FabricPresentation (the sign-in and session models it drives; never FabricUI, G11), FabricSearch | Foundation, Network |
| 11 | `FabricHost` | executable, test only | PN | Headless runtime in role `.app` or `.agent` with JSON-lines control, used by system tests (1.5). Never bundled. It holds only its entry point, which hands the command line to FabricHostKit's `HostEntry` and exits with the status it answers; it links the WebRTC run paths FabricHostKit's FabricUI needs (CR-W13-102). | FabricHostKit | Foundation |
| 10 | `FabricBench` | executable, test only | DC (benchmarks per owner folder) | Release-mode benchmarks of the 9.1 rows for the non-gating release report (9, Law 22; CR-W13-26). | FabricRuntime, FabricTestDoubles, FabricTextLayout, FabricMedia, FabricRichText, FabricNet, FabricAPI, FabricSync, FabricStore, FabricProtocol, FabricE2EE, FabricCrypto, FabricAccount, FabricWork, FabricTestScratch | Foundation |
| 10 | `FabricPlatformProbe` | executable, test only | PN | The wave-0 platform probes (PLAN W0.7) that need code of their own (post a probe notification, write the Keychain item); bundled only by the `platform` suite under PN's scratch identifier, with its own `main.swift` and its own `--platform-probe=<name>` argument. It is never part of the production bundle, and it adds no role to `Fabric`: probes about the two roles start the production `Fabric` executable (1.4.1). It reaches notifications and the Keychain only through FabricPlatform and FabricAccount, so G5 holds; it names the values of the FabricPlatform adapters it re-runs PN-P1 to PN-P6 through (registration status, presenter requests, process classification, activation launches, process signals) from FabricRuntime, FabricNotify and FabricStore. | FabricPlatform, FabricAccount, FabricRuntime, FabricNotify, FabricStore, FabricMCP, FabricMCPTesting, FabricUI (W14.16's glass probe shell, `GlassShellRole`, built from FabricUI's design system; CR-W14-52; FabricUI links WebRTC through FabricCallMedia, so the probe carries the WebRTC run paths and its platform bundle carries `Contents/Frameworks/WebRTC.framework`, CR-W14-56) | Foundation, AppKit (run loop and activation policy; the glass probe shell's window, toolbar and glass views), QuartzCore (the shell's display link, CR-W14-56), os, UserNotifications, ServiceManagement, Security (wave-0 probes; W10.1 re-runs them through the production adapters) |
| 10 | `FabricTestDriver` | executable, test only | PN | The platform suite's Accessibility driver (PN 4.2, ES 1.13.7, PLAN W0.7): an `LSUIElement` application in its own bundle `build/Fabric Test Driver.app` (`app.fabric.mac.testdriver`, signed by `scripts/bundle.sh sign`), started through LaunchServices and reached over JSON-lines files; it clicks banners, answers the permission prompt, switches System Settings and Control Center items and reports Dock, menu-bar and switcher presence, so no platform check needs the owner beyond one Accessibility grant and, for the glass checks, one Screen Recording grant (CR-W14-52); for the glass checks it also switches Reduce Transparency, Increase Contrast, the Liquid Glass tint and the sidebar icon size, journaled and restored (CR-W14-56). Never part of the production bundle; no Fabric target depends on it. | implicit only | Foundation, os, AppKit (run loop, `NSWorkspace`, `NSRunningApplication`), ApplicationServices (Accessibility API; out-pointer calls in its island file, 1.6), CoreGraphics (window list, key events, the session's screen-lock state), ScreenCaptureKit, ImageIO and UniformTypeIdentifiers (`capture`: one window by its number, written as PNG; CR-W14-52) |
| 11 | `Fabric` | executable | PN | The one bundled executable. `Sources/Fabric/main.swift` (created by PLAN W0.7) is the role dispatch of 1.4.1 (G8, lint L15): `LaunchRole.select(CommandLine.arguments)` (FabricCore) chooses `AppRole.run()` when no role argument is present, or `AgentRole.run()` for exactly `--fabric-role=agent`, which only the launchd plist passes (1.4); any other role-like argument is refused with a `fault` log and `EX_USAGE`, never read as the app role. Links WebRTC through FabricAppRole. | FabricAppRole, FabricAgentRole | none (references only `LaunchRole`, `AgentRole` and `AppRole`) |

### 1.2 Graph rules

| Rule | Statement | Enforced by |
|------|-----------|-------------|
| G1 | A target depends only on targets of strictly lower level and imports only its direct dependencies. `FabricCore` and `FabricJSON` are implicit direct dependencies of every target at level 2 or above ("implicit" in 1.1); the dependency column lists the others. | `require` in `Package.swift` (F11); lint L1 for imports. |
| G2 | A contract that a lower level consumes and a higher level implements is a protocol declared at the lowest consuming level (`RequestSender` in FabricAPI, `ProcessSignals` in FabricStore, `RoomFactsSource` in FabricE2EE, `PushContextSource` in FabricPush, `SealingKeyProvider` in FabricStore, `CredentialSource` in FabricAPI, `NotificationPresenter` in FabricNotify, `CallMediaEngine` in FabricVoIP, `WebAuthenticator` in FabricAccount). Concrete wiring happens only in composition roots: `FabricRuntime`, `FabricPlatform`, the executables. | Review; a cross-level `import` fails G1. |
| G3 | The transitive closure of the `FabricAgentRole` library excludes `FabricPresentation`, `FabricUI`, `FabricComponents`, `FabricTextLayout`, `FabricMedia`, `FabricCallMedia`, `WebRTC`, `FabricWebRTCAudio`, `FabricAppRole`, `FabricTestHarness`, `FabricTestDoubles`, `FabricTestScratch`, `FabricTestScratchTesting`, `FabricTestBeeps`, `FabricTestTime`, `FabricTestStore`, `FabricTestServer`, `FabricTestSearchQuality`, `FabricHostKit`. Because the agent is a role of the one `Fabric` executable (1.4), the closure rule binds the code the agent role can call, not the binary: the binary links app-only code, which is inert in the agent role (F22) because nothing reachable from `AgentRole.run()` can name it. | `require` on the computed closure; BB-A28 measures the running role. |
| G4 | The closure of the bundled executable `Fabric` (and with it the closures of `FabricAppRole` and `FabricAgentRole`) excludes test-support targets. `FabricHost`, `FabricBench`, `FabricPlatformProbe` and `FabricTestDriver` are the only other executables; they are test executables and are never part of the production bundle (only the `platform` suite bundles `FabricPlatformProbe`, under PN's scratch identifier, and `FabricTestDriver`, in its own bundle). `FabricHostKit`, the test host's library, is test support like the `FabricTest*` targets. Test-support targets never import `Testing`, except `FabricTestScratchTesting`, which only test targets link (CR-W0-11). | `require`; lint L1. |
| G8 | Role dispatch happens before any other code: `Sources/Fabric/` holds only `main.swift`, which is the checked-in dispatch template of 1.4.1 (select the role with `LaunchRole.select`, call one `run()`); no global, no initialiser and no import other than the two role libraries exists in the executable target (`LaunchRole` comes from FabricCore, an implicit dependency, G1), so nothing app-only can run before or instead of the role choice. Swift globals are lazy, so app-only state is created only when `AppRole.run()` reaches it. | Lint L15 (byte comparison with the template); BB-A28, BB-A32. |
| G5 | Framework imports per target follow the last column of 1.1. In particular: SQLite3 only in FabricSQLite; CommonCrypto only in FabricCrypto; Security only in FabricAccount; `URLSession` only in FabricNet and FabricTestHarness; AppKit/SwiftUI only in FabricUI, FabricPlatform, FabricAppRole, FabricPlatformProbe, FabricTestDriver and FabricAgentRole (the agent role: run loop and activation policy only); ApplicationServices (the Accessibility API) only in FabricTestDriver; UserNotifications, ServiceManagement and CoreLocation only in FabricPlatform; CoreText only in FabricTextLayout; WebRTC only in FabricCallMedia. | Lint L1 (`import` scan per target directory). |
| G6 | Each target has one owner. Another subsystem changes it only by requesting the change from its owner. Shared test targets are split into owner folders. | The Owner column of 1.1; review. |
| G7 | No SwiftPM resources but two: FabricUI's asset catalogue of DESIGN.md 2.8's custom symbols and FabricTextLayout's Lato faces with their licence (DESIGN.md principle 19), which only an asset catalogue and font files can carry. Tables (SAS emoji, HTML entities, push default rules, build identity) are generated Swift checked in with a stamp test. | `onlyTheSymbolCatalogueAndTheFontsAreSwiftPMResources` (`ManifestGraphTests`, the evaluated manifest's resources). |
| G9 | A new string for the window rebuilds only the window: no module below it depends on FabricStrings, the generated list of every key, directly or through another module (FabricNotify, FabricAgentRole, FabricPresentation, FabricAgentAccess, FabricRuntime, FabricPlatform), and FabricHostKit, which reaches it through FabricUI, does not depend on it directly. A module that shows a few strings takes them from its own generated key file (`Localization/module-keys`, `scripts/gen-strings.rb`) over FabricStringsBase. | The manifest's preconditions; `manifestKeepsTheModulesBelowTheWindowOffEveryKey` (`ManifestGraphTests`); L1 for imports. |
| G10 | Nothing above FabricSearch reaches the search file's engine but the processes' composition: only FabricSearchWiring, the search seam's one conformance that builds the search file's engine, depends on FabricSearchEngine, and only FabricAppRole and FabricAgentRole depend on the wiring; no other target reaches either, directly or through another module (the executable `Fabric` reaches them through the roles). An engine interface change rebuilds the engine, the wiring, the roles and the executable, never the runtime, the presentation, the window, the agent's access or the test host. The runtime and every window reach the new engine only through the seam (FabricSearch). | The manifest's preconditions; `manifestKeepsTheLayersAboveSearchOffTheEngine` (`ManifestGraphTests`); L1 for imports. |
| G11 | The test host never reaches FabricUI: it drives the production sign-in and session models (`SignInComposition`, `SignInModel`, `DeviceSessions` and what they need), which live in FabricPresentation, so a change to the window's views rebuilds neither the host nor FabricHostTests and FabricSystemTests. | The manifest's preconditions; `manifestKeepsTheTestHostOffTheWindow` (`ManifestGraphTests`); L1 for imports. |

### 1.3 Manifest shape

```swift
// swift-tools-version: 6.2
import PackageDescription

/// Settings applied to every target so the conventions of 0.2 are compiler-enforced (F12).
let strict: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("InternalImportsByDefault"),
    .enableUpcomingFeature("MemberImportVisibility"),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .strictMemorySafety(),
    .treatAllWarnings(as: .error),
]

/// What a node becomes in the package.
enum NodeKind {
    /// A library target with `strict` settings.
    case library
    /// A library target whose declarations default to the main actor.
    case mainActorLibrary
    /// A library linked only by tests, the host and the benchmark.
    case testSupport
    /// An executable target with its default isolation and linker settings.
    case executable(TargetIsolation, linker: [LinkerSetting])
    /// A prebuilt XCFramework at a path inside the package.
    case binary(path: String)
}

/// Default actor isolation of a target's declarations.
enum TargetIsolation {
    /// No default isolation (`strict` settings).
    case none
    /// `.defaultIsolation(MainActor.self)` added to `strict`.
    case mainActor
}

/// One target of the graph with its level and direct dependencies.
struct Node {
    /// Target name.
    let name: String
    /// Layer; dependencies must have a strictly lower level (G1).
    let level: Int
    /// Target kind.
    let kind: NodeKind
    /// Direct dependencies by name.
    let deps: [String]
}

/// The graph of 1.1, one row per target.
let nodes: [Node] = [
    Node(name: "FabricJSON", level: 0, kind: .library, deps: []),
    Node(name: "FabricSQLite", level: 0, kind: .library, deps: []),
    Node(name: "WebRTC", level: 0, kind: .binary(path: ".tools/vendor/WebRTC.xcframework"), deps: []),
    Node(name: "FabricCore", level: 1, kind: .library, deps: ["FabricJSON"]),
    // ... every row of 1.1 ...
    Node(name: "FabricAgentRole", level: 9, kind: .library, deps: ["FabricPlatform", "FabricRuntime"]),
    Node(name: "FabricAppRole", level: 10, kind: .mainActorLibrary,
         deps: ["FabricUI", "FabricPresentation", "FabricPlatform", "FabricRuntime", "FabricAccount", "FabricAPI",
                "FabricCallMedia", "FabricE2EE", "FabricNet", "FabricNotify", "FabricRichText", "FabricStore",
                "FabricStrings", "FabricSync", "FabricTextLayout", "FabricVoIP", "FabricWork", "FabricSearch",
                "FabricProtocol", "FabricMedia"]),
    Node(name: "Fabric", level: 11, kind: .executable(.none, linker: [
        .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path",
                      "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
    ]), deps: ["FabricAppRole", "FabricAgentRole"]),
]

/// Dependencies every target at level 2 or above gets without listing them (G1).
let implicitDeps = ["FabricCore", "FabricJSON"]

/// Direct dependencies of a node, implicit ones included.
func directDeps(_ node: Node) -> [String] {
    node.level >= 2 ? node.deps + implicitDeps : node.deps
}

/// Lookup by name.
let byName = Dictionary(uniqueKeysWithValues: nodes.map { ($0.name, $0) })

/// Every target reachable from `root`.
func closure(of root: String) -> Set<String> {
    var seen: Set<String> = []
    var stack = [root]
    while let next = stack.popLast() {
        guard seen.insert(next).inserted, let node = byName[next] else { continue }
        stack.append(contentsOf: directDeps(node))
    }
    return seen
}

/// Ends the evaluation with `message` unless `condition` holds: writes it and exits with status 1 (F11), never a
/// trap, which the system would report as a crash.
func require(_ condition: Bool, _ message: String) {
    guard !condition else { return }
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

for node in nodes {
    for dep in directDeps(node) {
        require(byName[dep] != nil, "unknown dependency \(node.name) -> \(dep)")
        require(byName[dep].map { $0.level < node.level } ?? false, "layering violation: \(node.name) -> \(dep)")  // G1
    }
}
let agentForbidden: Set<String> = ["FabricPresentation", "FabricUI", "FabricTextLayout", "FabricMedia",
                                   "FabricCallMedia", "WebRTC", "FabricAppRole",
                                   "FabricTestHarness", "FabricTestDoubles", "FabricTestScratch",
                                   "FabricTestScratchTesting", "FabricTestTime", "FabricTestStore",
                                   "FabricTestServer"]
require(closure(of: "FabricAgentRole").isDisjoint(with: agentForbidden),
        "agent role reaches app-only code")                                                        // G3
let testSupport: Set<String> = ["FabricTestHarness", "FabricTestDoubles", "FabricTestScratch", "FabricTestScratchTesting",
                                "FabricTestTime", "FabricTestStore", "FabricTestServer"]
require(closure(of: "Fabric").isDisjoint(with: testSupport), "bundled executable links test support") // G4
require(byName["Fabric"]?.deps.sorted() == ["FabricAgentRole", "FabricAppRole"],
        "the executable only dispatches roles")                                                    // G8

// Targets are generated from `nodes`; test targets are appended: one `<Library>Tests` per library,
// plus FabricIntegrationTests, FabricInteropTests, FabricSystemTests, FabricDesignTests (1.5). Every test target
// links FabricTestScratch, FabricTestScratchTesting and FabricTestTime; a `<Library>Tests` target also links
// FabricTestStore when the library's closure holds FabricStore and FabricTestServer when it holds FabricAPI.
```

`Package.swift` refuses a broken graph through `require`, which writes the
rule's message and exits with status 1: a manifest failure is a build failure,
which is the point, and never a trap, which the system would report as a crash
(F11). The manifest tests check that it holds no `precondition`, `fatalError`,
`assert` or forced lookup. The orchestrator owns `Package.swift`; owners
request rows.

### 1.4 Executables, bundle and WebRTC

```
build/Fabric.app/Contents/
  Info.plist                                   CFBundleIdentifier = BuildIdentity.bundleIdentifier (default app.fabric.mac);
                                               FabricBuildID = 32 hex digits, random per assembly (PN 1.2.2)
  MacOS/Fabric                                 the one executable, both roles: app role when no role argument
                                               is present, headless agent role with --fabric-role=agent (1.4.1)
  Frameworks/WebRTC.framework                  linked by the one executable; mapped in both roles, used only
                                               by the app role (F22); signed with the app's identity
  Resources/Assets.car, Resources/AppIcon.icns, Resources/Sounds/fabric-ring.caf, Resources/<lang>.lproj/Localizable.strings
                                               (Assets.car: the icon, AccentColor named by NSAccentColorName, and
                                               FabricUI's custom symbols; no SwiftPM resource bundle, CR-W14-55)
  Library/LaunchAgents/<bundle id>.agent.plist BundleProgram = Contents/MacOS/Fabric,
                                               ProgramArguments = ["Contents/MacOS/Fabric", "--fabric-role=agent"]
                                               (canonical, 1.4.1; other keys: PN 1.2.1)
```

There is no nested agent bundle and no `Contents/Library/LoginItems`: a nested
bundle with its own identifier can never obtain notification permission (F23,
PN F-PN11 in its appendix). Both roles therefore run the same executable under one bundle
identifier, one signature, one notification permission (granted once by the
user to the app) and one delivered-notification list. They are two processes, distinguished only by their launch arguments: the
app role is what Finder, the Dock and LaunchServices start; the agent role is
what launchd starts from the plist. The agent role never creates
`NSApplication`, so LaunchServices does not know it as an application: it never
shows a Dock icon, menu bar or window, and a Finder or Dock open starts the app
role (PN 1.2.4, row A14; before 2026-11-13 it set activation policy
`.prohibited`, which the wave-0 check of F24 confirmed kept it out of view but
left it an application the Dock counted as Fabric running). Resources (icon, ring
sound, localised strings) exist once and serve both roles.

The channel (`release` with identifier `app.fabric.mac`, `development` with
`app.fabric.mac.dev`) selects the bundle identifier, the launchd label, the
Keychain service prefix and the data root (`Fabric` or `Fabric Dev`, 3.1), so
two channels never share stores, Keychain items or notifications. Each channel
needs the user's notification permission once; `app.fabric.mac.dev` is already
authorised on the owner's Mac (F23).

- `scripts/fetch-webrtc.sh` (ES) downloads
  `https://github.com/stasel/WebRTC/releases/download/154.0.0/WebRTC-M154.xcframework.zip`,
  verifies SHA-256 `a2bcdda93578c82452ceb6e49d54a2746e1bcb4caf7c2fa601ffac8028b58c16`,
  and unpacks to `.tools/vendor/WebRTC.xcframework`. `scripts/test.sh` and
  `scripts/bundle.sh` run it first (no-op when present). URL binary targets
  are not used (F10).
- The `Fabric` executable carries the two rpaths of F9: `@executable_path`
  (framework beside the binary in `.build/`, for `swift run` and tests) and
  `@executable_path/../Frameworks` (bundle).
- `scripts/bundle.sh` (PN, sourcing ES's `scripts/bundle-app.sh` for the app
  side) assembles the one bundle, renders `Info.plist` from one `Identity.plist`
  and the launchd plist from `Packaging/agent.plist.template` (only its label
  and bundle identifier come from `Identity.plist`, 1.4.1), copies WebRTC into `Contents/Frameworks`, and signs
  inside out (WebRTC, then the app) with exactly one signing rule: the owner's
  free Apple Development certificate (Personal Team, issued through Xcode's
  Accounts settings, private key in the login keychain), named by its SHA-1 in
  `Identity.plist`: `codesign --sign <sha1> --identifier <bundle id>`, no
  `--timestamp`, the app with the hardened runtime (`--options runtime`) and
  the entitlements of `Packaging/Fabric.entitlements` (CR-W12-58, CR-W12-88).
  After signing, `bundle.sh` reads
  `codesign -dr -` and fails unless the designated requirement shows the
  identifier (`identifier "<bundle id>"`), `anchor apple generic` and a leaf
  certificate (the identity's `leaf[subject.CN]`, with the developer
  intermediate's marker OID, F23) and contains no `cdhash`: that requirement is
  identical for every rebuild, so the Keychain ACL written at the first
  sealing-key creation keeps matching and both roles read the item silently
  after every rebuild (F23, EI custody). The first signing on a Mac may ask
  once for access to the certificate's private key; the owner answers "Always
  Allow". Ad-hoc signing is used only for unit-test bundles whose secret store
  is `EphemeralSecretStore`; a production or `gui`-suite bundle that is not
  signed with the Apple Development identity fails `scripts/bundle.sh`. No
  self-signed identity exists: an untrusted certificate breaks notification
  authorisation and Keychain writes (F23, PN F-PN14). The `Fabric` executable
  runs with the hardened runtime, so `DYLD_INSERT_LIBRARIES` and other `DYLD_*`
  variables are ignored and library validation admits only code of the
  signing team or Apple; `WebRTC.framework` is re-signed with the same
  identity, so it loads without `disable-library-validation` (probe AA-P5's
  main-executable leg, AA 0.4). `Packaging/Fabric.entitlements` holds exactly
  the three resource entitlements a hardened process is refused without:
  `com.apple.security.device.audio-input` and `com.apple.security.device.camera`
  (calls) and `com.apple.security.personal-information.location` (location
  sharing); `bundle.sh` fails a bundle whose app lacks the runtime flag or
  carries any other entitlement set. One exception exists, for one test: a
  `gui`-suite bundle assembled, signed or verified with `--debuggable` adds
  exactly `com.apple.security.get-task-allow`, because `heap` reads only the
  readonly memory of a hardened process without it and BB-A28's bundle variant
  reads the agent's heap; `bundle.sh` refuses `--debuggable` for every other
  bundle (production, unit-test, audit, other suites), and every other `gui`
  test, ES-S8 among them, runs on the production signature (CR-W12-88). An
  ad-hoc unit-test bundle's app is not hardened: library validation refuses an
  ad-hoc framework in an ad-hoc hardened process (neither has a Team ID). The agent-access helper keeps its
  own hardened runtime and no entitlements (AA 3.2).
- Processes started directly from the development shell can read the login
  keychain; tests that write it launch the signed bundle through
  LaunchServices (`open`) or launchd, never as a bare binary (F24 until W0.7
  answers it).
- `BuildIdentity.bundleIdentifier` is generated from `Identity.plist` and is the
  logging subsystem for every process (7.1).

### 1.4.1 Role dispatch (canonical)

This subsection is the only specification of how the one executable chooses
its role. PN, ES, PLAN and the tests cite it and do not restate the spelling
(attacks R3-INTEGRITY-05, R3-NOTIFICATIONS-02). The rule is strict: the app
role is chosen only when no role argument is present, and anything that looks
like a role argument but is not exactly the agent argument is refused, so a
mismatch between the plist and the parser fails loudly at launch instead of
starting a UI from launchd that `KeepAlive` would relaunch.

| Item | Canonical value |
|------|-----------------|
| Agent argument | `--fabric-role=agent`: one `argv` element, byte-exact, lower case. There is no app argument: the app role is the absence of any role argument, because Finder, the Dock, LaunchServices and notification clicks never pass arguments. |
| launchd plist | `BundleProgram = Contents/MacOS/Fabric`, `ProgramArguments = ["Contents/MacOS/Fabric", "--fabric-role=agent"]`; the `ProgramArguments` array is a literal in the checked-in template `Packaging/agent.plist.template`, never assembled from variables; `scripts/bundle.sh` (PN) renders only the label and the bundle identifier and fails unless `plutil -extract ProgramArguments` of the rendered plist equals the template's array. The template also carries `EnvironmentVariables` (`MallocSpaceEfficient=1`, the agent's allocator mode, PN 1.2.1, 1.15), which `bundle.sh` checks the same way. |
| Parser | `LaunchRole.parse(_:)` and `LaunchRole.select(_:)` in FabricCore (DC owns the type, PN calls it). FabricCore is an implicit dependency of every target (G1), so the executable depends only on the two role libraries (G8). |
| Template | `scripts/templates/main.swift`, byte-compared by lint L15: `switch LaunchRole.select(CommandLine.arguments) { case .agent: AgentRole.run(); case .app: AppRole.run() }` with the imports `FabricAgentRole` and `FabricAppRole`, and nothing else. |
| Libraries | `FabricAgentRole` (level 9, PN) provides `AgentRole.run()`; `FabricAppRole` (level 10, ES) provides `AppRole.run()`. |
| Other executables | `FabricHost` (test only) has its own option `--host-role=app\|agent` parsed by its own control parser (deliberately not `--role`, so no Fabric executable accepts the old spelling); launchd never starts it and it never calls `LaunchRole`. `FabricPlatformProbe` (test only) has its own `--platform-probe=<name>`. Neither adds a case to `LaunchRole`, in any channel or build configuration. |
| Test-suite arguments | `--self-test <case>` (ES-S2 of ES 4.3, EI 4.2 keychain suite), `--perf-scenario` and `--perf-root` (ES 1.10) and the agent role's suite environment values (`FABRIC_DATA_ROOT`, `FABRIC_KEYCHAIN_RUN`, `FABRIC_DATA_JOB`; `AgentLaunchOptions`) are read by `AppRole.run()` or `AgentRole.run()` after dispatch, and only in bundles that `scripts/bundle.sh` assembles for a test suite (`gui`, `platform`, `keychain`, bench); a production bundle ignores them. None is role-like, so `LaunchRole.parse` ignores them and they can never select or refuse a role. A suite bundle's app role also turns the system's AutoFill list off for every field, through AppKit's two AutoFill defaults set false in the process's volatile argument domain, never written (`SuiteAutoFillChoice`, row K11 2026-11-17); the shipping app keeps the system's. No value changes a role's clocks: each role's composition root chooses `TimeSource.system`, and tests compose the role's parts on a manual source (CR-W13-73). |

```swift
/// The role the bundled `Fabric` executable runs, chosen once by `main.swift` before any other code
/// (FabricCore; G8, lint L15). Exactly two cases in every build and channel.
package enum LaunchRole: Sendable, Hashable {
    /// The app role: `AppRole.run()` (FabricAppRole). Selected only when no role argument is present.
    case app
    /// The headless agent role: `AgentRole.run()` (FabricAgentRole). Selected only by `agentArgument`.
    case agent
}

extension LaunchRole {
    /// The one argument that selects the agent role; the launchd plist passes exactly this element.
    package static let agentArgument = "--fabric-role=agent"
    /// Pure and unit-tested. Ignores `arguments[0]`. An element is role-like when, after removing every
    /// leading `-`, its ASCII-lowercased text starts with `fabric-role` or `role`, or equals `agent`.
    /// No role-like element: `.app`. Exactly one, byte-equal to `agentArgument`: `.agent`. Anything else
    /// (another value, another spelling, `--fabric-role agent` as two elements, `--role agent`, a
    /// repeated argument) throws; nothing role-like is ever read as the app role. Other elements (for
    /// example `-NSDocumentRevisionsDebugMode YES` added by Xcode) are ignored.
    package static func parse(_ arguments: [String]) throws(LaunchArgumentError) -> LaunchRole
    /// What `main.swift` calls: `parse`, and on a thrown error a `fault` log on `Log.launch` (the
    /// argument position, the text `.private`) followed by `exit(EX_USAGE)`, before any role code runs.
    package static func select(_ arguments: [String]) -> LaunchRole
}

/// Why role selection refused the process arguments (FabricCore).
package enum LaunchArgumentError: Error, Sendable, Equatable {
    /// A role-like element that is not exactly `LaunchRole.agentArgument`.
    case unrecognizedRoleArgument(position: Int)
    /// More than one role-like element.
    case repeatedRoleArgument(positions: [Int])
}
```

`ProcessRole` (3.2) is a different type: it names the holder of a lock or
lease and has the third case `host`; it is never parsed from arguments.

### 1.5 Tests

| Target | Content | Counterparts |
|--------|---------|--------------|
| `<Library>Tests` (one per library) | Unit tests, no network, no processes. Each links its library, the scratch facility and `FabricTestTime`, plus `FabricTestStore` when the library's closure holds `FabricStore` and `FabricTestServer` when it holds `FabricAPI` (CR-W13-18); `FabricTestDoubles` (level 8) stays out of reach of most of them. | none, or spec vectors |
| `FabricSearchQualityTests` | The search yardstick (`FabricTestSearchQuality`) run on the 10,000-message corpus in `unit`: the corpus's own checks, today's engine behind the protocol, the hard rules and the deliberately worse engines; `FABRIC_SEARCH_YARDSTICK_SIZES=100k` (the lead's check) or `1m` (on request) adds the larger corpora. | none (the corpus is generated) |
| `FabricIntegrationTests` | One `FabricRuntime` against tuwunel; folders per owner. | tuwunel |
| `FabricInteropTests` | Fabric against matrix-nio, vodozemac primitives, aiortc. | nio, vodozemac, aiortc |
| `FabricDesignTests` | Wave 14's verification harness (DESIGN.md 5.2 to 5.6): `DesignScene`, the production app role composed in process over FabricNet's real request code (`DesignWire`) to the `MemoryHomeserver` worlds of `example.org` and `example.net`, with the corpus's `InProcessPeer`s, all on one `ManualTimeSource`; signed in through the sign-in form; it starts no process and opens no socket (CR-W14-58). Offscreen renders with sidecars, the audits of DESIGN.md 5.5 and critic packets. The check that the corpus's scripted answers keep tuwunel's shape is `designCorpusScriptsMatchTuwunel` in `FabricInteropTests`. Run by `scripts/test.sh design`, not part of `all` (CR-W14-14). | none |
| `FabricSystemTests` | Several roles on one root (`.app` and `.agent`): ownership, handover, notifications, log export. In process first: `HostRig` runs its members (each a production `ProcessRuntime` with in-memory host output, its own crash scope bound to the rig root) against `MemoryHomeserver` and `InProcessPeer`, so every request is a tracked wait and the rig's `settle` sees everything; a commit or request after `settle` and before the next stimulus fails the rig. `ProcessRig` (real `FabricHost` processes, `--clock manual --signals relay` and one shared `--clock-epoch`, at most 3 hosts at once (one that quit or was killed no longer counts; CR-W13-159), tuwunel behind a per-test proxy listener) only for kernel lock semantics, the account store's one real kill (lint L25), lifecycle signals, cross-process visibility and the launch environment; its `settle` repeats until the hosts' `exchangesInFlight` sum equals the requests the one per-test listener reports parked on the virtual clock, the listener's open count equals that sum and no relayed signal is queued, and a response tuwunel delivers in between is a stimulus the host consumes before any clock moves (PN 4.4, CR-W13-97). BB-A28 additionally runs the built `Fabric` executable in its agent role. It links `FabricHostKit`, so its in-process rig composes several hosts as `HostMember`s in the test process (docs/TESTING.md 2 "Processes"; CR-W13-102). | `MemoryHomeserver`, `InProcessPeer`; tuwunel and nio for `ProcessRig` |
| Optional Instruments and UI automation layer (F25) | `scripts/test.sh profile` (dispatching to `scripts/profile.sh`) records FabricBench scenarios and BB-A22/BB-A28 under `xctrace` (Time Profiler, Allocations, os_signpost) and reports the signpost intervals of 7.5 and the agent role's allocations beside the 9.1 targets, failing on no figure (docs/TESTING.md rule 4); `scripts/test.sh gui-automation` (dispatching to `scripts/gui-automation.sh`) drives the signed bundle with an XCUITest runner generated under `.tools/` and built with `xcodebuild`. Neither replaces a Swift Testing suite, and no budget depends on it: they add evidence where a budget or a GUI flow benefits from a trace. | tuwunel, nio |

`scripts/test.sh` (ES, ES 1.13.6) wraps `swift test` with the Testing plugin flag (F16, still passed when only the command line tools are selected),
`--cache-path .tools/swiftpm-cache`, the WebRTC fetch, and an isolated root per
test process (`--root <tmp>`). Temporary files stay in the repository (CR-W0-11): the runner exports `TMPDIR` and
`FABRIC_TEST_SCRATCH_ROOT` into a folder `.build/test-tmp/run-XXXXXXXX/` of its run for lint, every `swift build`,
`swift test` and bench call, and deletes that folder when the run ends. It holds a `flock` on the folder's `run.lock`
through descriptor 9, which every tool it starts inherits, so the lock lives as long as any process of the run; a
later run deletes a run folder only when that lock and every process lock of its `test-scratch` folder are free
(a runner killed with `SIGKILL` leaves its tools running, and pids are reused), sweeping and creating under
`.build/test-tmp/.runs.lock`. Before deleting a run folder, its own at the end or an abandoned one, the runner
force-detaches every volume mounted below it (a disk-full test's image stays attached when its test process is
killed, and a folder holding a mount point cannot be deleted; BB CR-W13-3). Outcomes come only from Swift Testing's
event stream (each `swift test` call writes one, paired started and ended events per test and per case; a missing,
truncated or unbalanced stream and an issue outside any test fail the run), never from the console, and the report records outcomes only: durations of parallel runs
include queue time and gate nothing (CR-W13-25). The one timing gate is `scripts/test.sh cost`, which runs each bundle
serially (`--no-parallel`) and judges each test's own duration against its class target and ceiling in
`scripts/test-classes.txt`: over the target is a slow work item, over the ceiling fails the
cost run; a slow test is never flaky and never deleted for time. No test has a time limit: every `swift test` call
runs under a no-progress watchdog that fires when no test ends for 5 minutes, ends the call and writes a hang report
naming every unfinished test with the waits the harness journals for it (`PendingWaits`); a hang is a work item,
never an outcome (CR-W13-62). A call stopped while its test process starved (the stall watch's verdict: threads could
run and the machine's load reached its processors) is no hang: its unfinished tests run once more when processors
are free (a tenth of the processor time idle, or after 180 s), and that one rerun judges them. Tests take their folders from `FabricTestScratch` (lint L16); without
`FABRIC_RUN_DIR` the harness's run folder lies in the test process's scratch folder. No automated test registers an `SMAppService`
item or touches the login keychain except the opt-in `scripts/test.sh
keychain` suite, which deletes what it creates.

### 1.6 Unsafe islands

`unsafe` appears only in these files (lint L2 allowlist, one entry per file). It plays the part of Rust's `unsafe`: the
compiler checks less in one place, and the code there keeps memory safe by hand. A file is listed only when a C or
Objective-C interface leaves no safe form on the toolchain; it holds those calls behind functions that take and return
plain Swift values, and its row says why the call is needed and what keeps it safe (the file's `Safety:` doc paragraph
says the same).

| File | Why it is needed | What keeps it safe |
|------|------------------|--------------------|
| `Sources/FabricSQLite/SQLiteConnection.swift` | SQLite's C API takes and returns raw pointers and opaque handles: the connection's `sqlite3*` handle, its open, scripts, prepares, hooks and result-code mapping. | The `sqlite3*` handle belongs to this connection alone, which is not `Sendable` and runs on its store actor's serial queue, so no two threads use it; `lifecycle` closes it once, after `close()` has finalized every statement prepared on it, and every call after that fails as `misuse` instead of touching the freed handle. |
| `Sources/FabricSQLite/SQLiteStatement.swift` | SQLite's C API: a prepared `sqlite3_stmt*`, its typed binding, steps and column reads through pointers. | The `sqlite3_stmt*` lives from its prepare until `finalize()`, which runs once and before its connection closes; text and blob columns are copied into Swift values before the next step, and bound text and blobs are passed as `SQLITE_TRANSIENT`, so SQLite copies them before the bind returns. |
| `Sources/FabricSQLite/SQLiteTestVFS.swift` | The test VFS implements `sqlite3_vfs` and `sqlite3_io_methods` as C callbacks over the unix VFS, lays its context and the wrapped unix file out in the memory SQLite allocates for each file, and reads the loaded image list (`_dyld_get_image_name`) to tell a test process (CR-W13-31). | Each open file's shim context and wrapped unix file lie in the `szOsFile` bytes SQLite allocates for that file, which registration sizes as the shim's header plus the unix VFS's own `szOsFile`, and every callback reaches them only through the `sqlite3_file` SQLite passes for that file. |
| `Sources/FabricSQLite/SealedPageVFS.swift` | The search file's sealed-page layer (DC 2.8) implements `sqlite3_vfs` and `sqlite3_io_methods` as C callbacks over the default VFS, lays its context and the wrapped file out in the memory SQLite allocates for each file, and copies pages between SQLite's buffers and the Swift arrays the sealing code works on. | Each open file's context and wrapped file lie in the `szOsFile` bytes SQLite allocates for that file, sized at registration as the layer's header plus the base VFS's `szOsFile`; every buffer SQLite passes is read or written only for the `amount` bytes SQLite states (the sealing code returns exactly that many, checked before the copy); every array handed to the base VFS goes with its own count; the page and frame arithmetic and the cipher are safe Swift in `SealedPages.swift`. |
| `Sources/FabricSQLite/FTS5Bridge.swift` | FTS5's extension API is C only: the search file's tokenizer `fabric` (`fts5_tokenizer` callbacks over the column text's bytes) and auxiliary function `fabric_instances` (`Fts5ExtensionApi.xInstCount`/`xInst`), registered per connection through the `fts5_api` pointer `SELECT fts5(?1)` hands back via `sqlite3_bind_pointer` (search engine options 4.5). | Every pointer FTS5 hands a callback is used only inside that callback; the tokenizer reads at most `nText` bytes of `pText` and gives `xToken` sub-ranges of that same buffer; the function's result is built in a Swift array and handed to SQLite as `SQLITE_TRANSIENT`; the `fts5_api` pointer is used only during registration, whose tokenizer table and names FTS5 copies; the tokenizer instance FTS5 hands back is a constant never dereferenced. |
| `Sources/FabricStore/Isolation/StoreExecutors.swift` | Custom serial executors for the writer and reader actors (`asUnownedSerialExecutor()`, F13), so blocking SQLite calls never occupy the cooperative pool. | An `UnownedSerialExecutor` does not keep its queue alive, so each store actor holds its `StoreQueue` in a stored constant for its whole life, and the queue holds its dispatch queue. |
| `Sources/FabricCrypto/Primitives/CommonCryptoShim.swift` | AES-CBC, AES-CTR and PBKDF2 take raw pointers. | Every pointer comes from `withUnsafeBytes` of a Swift array and goes to CommonCrypto with that array's own count, every output array is allocated at the full size the call may write before it runs, and no pointer outlives its closure. |
| `Sources/FabricCrypto/Primitives/SharedSecretBytes.swift` | CryptoKit `SharedSecret` exposes bytes only through `withUnsafeBytes` (Olm's triple Diffie-Hellman). | The bytes are copied out inside the closure, so the buffer CryptoKit lends never outlives it. |
| `Sources/FabricAccount/Keychain/KeychainCalls.swift` | `SecItemCopyMatching`/`SecItemAdd` result out-pointers. | `SecItemCopyMatching` writes into a local `CFTypeRef?` that outlives the call, and Swift owns the object it returns; the item's bytes go straight into `SecretBytes`. |
| `Sources/FabricAccount/Platform/HostIdentity.swift` | `gethostuuid()` and `sysctlbyname("kern.bootsessionuuid")` take raw buffers (EI H1, F20). | `gethostuuid` writes the 16 bytes of a local `uuid_t`, and `sysctlbyname` is told the size of its local buffer and writes no more than that. |
| `Sources/FabricTextLayout/CoreTextBridge.swift` | Core Text out-pointer and buffer APIs; and the fonts every thread shares (`FontTable`): Apple documents Core Text's font objects (`CTFont`, `CTFontDescriptor`) as safe to use from several threads at once and its layout objects (typesetter, framesetter, line, run, frame) as not, but Swift marks none `Sendable`, so a lock cannot hand a font to another thread without its retained pointer (`KeptFont`). | Every buffer Core Text fills is a local array sized from the run's glyph count or a local value, read only inside its call; the colour is narrowed to `CGColor` and a run's font to `CTFont` only after the type identifier says so; a run delegate's reference is retained once and released once, by the delegate's own deallocation callback or at once when Core Text refuses the delegate; and a kept font is retained once and never released, so its pointer names a live font for the life of the process, and only `CoreTextBridge.keep(_:)` makes one, from a `CTFont`: only fonts go through `KeptFont`, never a layout object (`FontTableTests` shows eight threads sharing one font made once). |
| `Sources/FabricCallMedia/Capture/SyntheticFrameSource.swift` | `CVPixelBufferCreate` out-pointer and pixel writes for test frames (ES E4), and the unsafe read of `dataY` that reads the frame-counter picture back from received I420 frames (CR-W8-1). | Writes stay inside the locked buffer this file created: rows are `bytesPerRow` apart and each fill ends within the row's `width` × 4 bytes; reads touch only the 3 × 3 patches around the centres of the four coded bands' cells, which the size guard (at least two pixels per cell, `strideY` at least the width) keeps inside the `strideY` × `height` luma plane. |
| `Sources/FabricCore/Process/ProcessKernelCalls.swift` | `proc_pid_rusage(getpid(), RUSAGE_INFO_V4)` fills a `rusage_info_v4` through a pointer rebound to `rusage_info_t`, and `proc_pidinfo(PROC_PIDTBSDINFO)` fills a `proc_bsdinfo` through a pointer; no other interface answers a process's physical footprint, parent or start time. One copy of each call for the whole package (`ProcessKernel`): the app's own footprint for `app.memory` and `app.mediaScroll` (`AppFootprint`, ES 1.10, CR-W12-10), the test host's for its `footprint` control line (`OwnFootprint`, CR-W11-13), a test process's for the report suites (`ProcessFootprint`, CR-W13-94), the agent-access client measurement's parent pid and start time (`SystemProcessTable`, AA 3.5) and the harness's process status (`ProcessStatus`, CR-W13-22). `proc_pidpath` and `sysctl(KERN_PROCARGS2)` write a process's executable path and arguments into a local buffer through a pointer; no other interface answers them for a process LaunchServices does not know, as the headless role is: `RunningProcessProbe` confirms a holder with them before anything signals it (PN 1.2.3, 1.3.3; `ProcessKernel.executablePath(of:)`, `ProcessKernel.arguments(of:)`). The figures leave as plain values; each reader folds its own high-water mark. The host's live heap (`OwnHeap`) is read with `mstats()`, which returns its figures by value and needs no island. | Each call fills a local structure of exactly the type its flavor writes, `proc_pidinfo` is told that structure's size, and an answer shorter than the structure counts as none. `proc_pidpath` and `sysctl` are told the size of the local buffer they write, and only the bytes they report written are read; `ProcessArguments` parses the arguments as plain bytes. |
| `Sources/FabricCore/Names/ConfusableSkeletonIsland.swift` | UTS #39's confusable skeleton, which tells names that look alike apart (`DisplayNames.key`, hostile-input A8), is computed by the system's ICU in `uspoof_getSkeletonUTF8`; `libicucore` exports it and the SDK declares it in no header, and no framework offers it, so `uspoof_open`, `uspoof_getSkeletonUTF8` and `uspoof_close` are found by name with `dlsym` in `/usr/lib/libicucore.A.dylib` and called through C function pointers. | Each symbol is cast to the C signature ICU's `uspoof.h` gives it; the input is a Swift array lent for the call with its own count, the output a Swift array allocated at the capacity the call is told, a too-small buffer is answered with the length needed and the call repeated once, and the checker is opened and closed within one call, so no pointer outlives it. |
| `Sources/FabricSync/Send/Media/Prepare/CipherDataIsland.swift` | Core Graphics offers the decrypting `CGDataProvider` and the encrypting `CGDataConsumer` that keep a picture's rewrite without its location from ciphertext to ciphertext only as C callbacks over raw buffers (AA 7.7, CR-W12-101; ES 1.5.7). The location checks that read the staged result back (`LocationGate`, FabricAPI) and the hand rewrite of a container (`ContainerStrip`) need no unsafe code. | The info pointer is a box retained once when the provider or consumer is made and released once by its release callback, and each callback reads or writes at most the `count` bytes Core Graphics hands it. |
| `Sources/FabricAccount/CodeIdentity/ProcessCodeCalls.swift` | `SecCodeCopyGuestWithAttributes`, `SecCodeCopyStaticCode`, `SecCodeCopySigningInformation` and `SecRequirementCreateWithString` return through out-pointers (`CodeSigningCalls`): the agent-access client measurement (AA 3.5; CR-W12-49). `SystemProcessTable`, which reads their results, is outside the island. | Each out-pointer is a local optional that outlives its call, and Swift owns the object Security returns through it. |
| `Sources/FabricMCPRelay/Files/RelayFileCalls.swift` | `open` with `O_NOFOLLOW` and `O_NONBLOCK`, `fstat` on the open descriptor and `lstat` of its resolved path take C strings and out-pointers: the bridge's `FileInput` transfers check what they read, and no path makes them wait (AA 3.2 step 6; CR-W12-66, CR-W12-67). Every check on their results is in `PosixRelayFiles`, outside the island. | The path becomes a C string that lives only for its call, and `fstat` and `lstat` fill a local `stat` that the file copies into plain values. |
| `Sources/FabricMCPBridge/OwnSignature.swift` | `SecCodeCopySelf`, `SecCodeCopyStaticCode` and `SecCodeCopySigningInformation` return through out-pointers: the bridge's own team, from which it builds its requirement on the agent (AA 3.2; CR-W12-66). | Each out-pointer is a local optional that outlives its call, and Swift owns the object Security returns through it. |
| `Sources/FabricCallMedia/Engine/SilentAudioIsland.swift` | WebRTC's `getPlayoutData` and `deliverRecordedData` blocks take a Core Audio callback's `AudioBufferList`, render flags and time stamp by pointer; the silent audio device hands them its 10 ms buffers (ES 1.6.6). | The `AudioBufferList` points into a Swift array that `withUnsafeMutableBytes` holds for the length of the block call and states that array's byte count, and the flags and time stamp are locals that outlive the call. |
| `Sources/FabricTestDriver/Accessibility/AccessibilityCalls.swift` | `AXUIElementCopyAttributeValue`, `AXUIElementCopyActionNames`, `AXUIElementCopyAttributeNames` and `AXUIElementCopyElementAtPosition` out-pointers, and the narrowing of a `CFTypeRef` to `AXUIElement`, which a checked cast cannot express (test-only driver, ES 1.13.7; CR-W0-10). | Each out-pointer is a local that outlives its call, Swift owns the objects returned through them, and a value is narrowed to `AXUIElement` only after its type identifier says it is one. |
| `Sources/FabricTestDriver/Capture/CaptureColourIsland.swift` | `SCStreamConfiguration.colorSpaceName` is a `CFString` property imported as an unsafe construct, and the `CGColorSpace.sRGB` name is a C global; the driver's `capture` asks ScreenCaptureKit for sRGB pixels, because its default tags Display P3 pixels with the display's profile and the glass checks compare captures with sRGB colours (test-only driver, ES 1.13.7; CR-W14-56). | The property is `assign` and keeps the name without retaining it; `CGColorSpace.sRGB` is a constant that lives as long as the process. |
| `Sources/FabricUI/Accessibility/AccessibilityNotificationIsland.swift` | `NSAccessibility.post(element:notification:)` re-posts `focusedUIElementChanged` for a replaced row view (ES 1.8.5, R1-P16); the SDK marks the `NSAccessibility` namespace unsafe, its C functions are obsoleted in Swift, and the safe `AccessibilityNotification` has no focus-changed notification (CR-W11-8). The SDK also marks `AccessibilitySettings` unsafe, including its animated images setting and change notification. | The SDK marks the whole `NSAccessibility` namespace unsafe; this call passes only an element its caller holds for the length of the call and a notification name, and keeps no pointer. The animated images accessors return a Boolean and a notification name. |
| `Sources/FabricUI/Frame/DisplayIdentity.swift` | Core Graphics display UUID for window restoration. | A valid NSScreen display number goes to the create function. The wrapper consumes its retained CFUUID once and returns its string value. |
| `Sources/FabricPlatform/SuiteDriver/MenuPopUpIsland.swift` | The in-app acceptance driver's `press-pick` (`MenuBuiltAtPress`) chooses an item of a menu a control builds when it is pressed (an AppKit action that pops a menu up, SwiftUI's `Menu`), which exists only inside AppKit's pop-up call; a test copy that is not frontmost cannot leave that call's tracking loop, and AppKit tells nobody of the menu before it tracks, so the island replaces the implementations of `-[NSMenu popUpMenuPositioningItem:atLocation:inView:]` and `+[NSMenu popUpContextMenu:withEvent:forView:]` (with and without a font) through the Objective-C runtime. | Installed on the main thread only when a `press-pick` request arrives, which only the socket of a started `SuiteDriverListener` answers (the suite mark, an identifier no person runs, a data root of its own), so a person's copy never replaces anything; `MenuBuiltAtPressGateTests` compares the three methods' implementations before and after: unchanged for a copy without the mark and for every other driver command, replaced by `press-pick`, and only `press-pick` reaches the install in the sources. Each replacement is a block of the method's exact signature that keeps the implementation it replaced, read before it is replaced and never released, and calls it with the same arguments for every menu the driver did not ask for (tested over a stand-in, never AppKit's tracking); one request takes at most the first menu within 5 s of its press. No pointer is kept past a call. |
| `Sources/FabricUI/Focus/KeyViewLinkIsland.swift` | AppKit declares a view's `nextKeyView` as an `assign` property, imported as `unowned(unsafe)`, and offers no safe setter; the main window links its key-view loop in DESIGN.md 3.32.5's order (`KeyViewLoop`), which AppKit's own recalculation, ordered by geometry alone, cannot give. | Both calls take views their caller holds for the length of the call and keep no reference. The link is AppKit's own: it keeps each link's reverse (`previousKeyView`) and takes a view out of the loop when the view is deallocated, so a link never names a freed view; `KeyViewLoop` also clears the link of every view that is no longer one of the window's stops each time the window relinks its loop. |
| `Sources/FabricUI/Media/RenderedPeakIsland.swift` | The media playback check (`MediaPlaybackCheck.play`, CR-W12-88) measures the loudest sample an offline `AVAudioEngine` rendered, so a render of silence does not count as played; `AVAudioPCMBuffer` hands its samples out only through `floatChannelData`'s pointers before macOS 27, and its macOS 27 span accessors are marked unsafe on the mutable buffer (ES 1.6.6). | The channel pointers are read only inside `peak(of:)`, while its caller holds the buffer, and never past the `frameLength` × `stride` samples `renderOffline` filled. |
| `Sources/FabricMedia/Attachments/QuarantineAttributeIsland.swift` | The received-file mark (`ReceivedFileMark`, hostile-input audit A5) writes `com.apple.quarantine` on every received file Fabric writes where the person or another app can open it; Foundation's safe form goes through Launch Services, which also adds a row to the person's quarantine events database for every file, so the attribute is written with `setxattr`, whose path and value are pointers. | The path and the value are Swift values converted for the call alone, and nothing keeps a pointer after `setxattr` returns. |
| `Sources/FabricTestHarness/Process/KernelCallsIsland.swift` | `waitid(P_PID, …, WNOWAIT)` fills a `siginfo_t` while it blocks until a child stops or continues (`ProcessController.stop` and `resume` await the kernel's report instead of polling); `clonefile(2)` and `strerror` take and return C strings (template clones in one call, no `cp` spawned); `proc_listchildpids` fills a buffer of process identifiers and `kevent` takes a `struct kevent` (`ProcessForkWatch`: a process's children, and a wait for its next `NOTE_FORK` registered before they are listed, CR-W13-67). `connect`, `poll`, `send`, `recv`, `getsockname` and `setsockopt` take a `sockaddr_in`, a `pollfd`, byte buffers and option values through pointers (`LoopbackConnection`: the raw loopback clients `StrayRequest` and `RawUpload` connect on a BSD socket of their own, since Network.framework fails every connection of a process to a port one of its listeners accepted a connection from with `EADDRINUSE`). `mmap`/`munmap` of anonymous pages that a test writes and gives back (`TransientPages`): a peak the current footprint drops below, which memory from the Swift allocator cannot make because the system allocator keeps a freed large block (CR-W0-16). The values leave the file as the plain enums of `KernelCallOutcomes.swift` (CR-W13-22). | Every pointer argument is a local value or array buffer that outlives its call and goes with its own size (a send with the count left after its offset), and the anonymous mapping of `TransientPages` is touched only within its `bytes` before `munmap`. |
| `Tests/FabricComponentsTests/CenteredText/CaretIsland.swift` | The component library's centring check reads where a field editor on TextKit 1 (a secure field's, the toolbar search's token editor) stands its insertion point; `firstRect(forCharacterRange:actualRange:)` is the only call that answers it, and it takes a range pointer. | The range pointer is passed as nil; the call runs on the main actor while the test holds the window, the field and its editor. |
| `Tests/FabricDesignTests/Support/ViewTreeIsland.swift` | AppKit declares a view's `nextKeyView` and `window` as `assign` properties, imported as `unowned(unsafe)`, and `NSAttributedString` enumerates its attribute runs through a block with a stop pointer: the design harness records each view's next key view and the runs of text it draws in a render's sidecar (DESIGN.md 5.4 step 6), and a fixture builds a key-view loop (CR-W14-14); the menu pictures' bitmap context (`CGContext(data:)`), a title's paragraph style and a field editor's first line rect take pointer arguments, passed as nil. A text view's runs come from `attributedString()`, which needs no island. | The `assign` properties are read and written on the main actor while the test holds the window and every view it reads or links, so none of them names a freed object; the bitmap context gets no data pointer and owns its memory; the unmanaged result of `perform(_:with:)` is discarded unread; range pointers are passed as nil; and the enumeration's stop pointer is never written. |
| `Tests/Platform/AgentAccess/Probes/ForgingClientCalls.swift` | The source text of the platform legs' forging client's calls that take pointers, compiled beside its main with the package's strict settings (`AccessProbePrograms.strictSettings`): `kevent` watches the parent's `NOTE_EXEC` through a `struct kevent` and `proc_pidpath` fills a buffer with the parent's executable path, so the client sends its hello only once its parent has replaced itself with another program (AA-P13), and `PropertyListSerialization`'s only reader takes the format as an out-pointer (the hello it forges, AA-P11). Lint reads multi-line string literals line by line, so the text sits in a file of its own and the client's main holds no unsafe code. | The `kevent` structures and the path buffer are locals that outlive their calls, `proc_pidpath` is told the buffer's size, and the format out-pointer is nil. |

### 1.6.1 The test copy's crash file

A test copy that crashes must not put macOS's "<app> quit unexpectedly" window on the screen of the person at the Mac,
and its row must say that it crashed. macOS shows that window for a process of an application bundle that dies of a
fatal signal: the death makes a crash report (`~/Library/Logs/DiagnosticReports`, `.ips`), and the report the window.
Since 2026-11-23 a gui test copy's `Info.plist` declares `LSUIElement` (`app_mark_suite_accessory` in
`scripts/bundle-app.sh`), so that its launch never brings it forward: LaunchServices decides that at check-in, before
the app's first statement, and beside another test copy in front it brought every launch forward (row D12 failed on a
keystroke meant for that other copy). The copy makes itself a regular application at once (`InstanceGate`), so it is
one when it could crash; the handler below does not depend on either, and nothing here assumes macOS treats a crash of
such a copy differently from any other (the lead's decision of 2026-11-23; no copy was crashed unguarded to find out). The process's role at the time
of the crash does not matter; the report of 2026-11-13 06:21:57 says `Role: Background`, and its window was shown.
Nothing global is changed to stop it: the crash reporter's settings stay the person's, and the release channel crashes
as macOS crashes any app.

In a debug build of the tests channel, each role's first statement (`AppRole.run()`, `AgentRole.run()`) calls
`TestCrashFile.installInTestsChannel()`, which installs `FabricCrashFile`'s handlers for `SIGSEGV`, `SIGBUS`, `SIGILL`,
`SIGTRAP`, `SIGABRT`, `SIGFPE` and `SIGSYS` on an alternate stack. A handler writes, with async-signal-safe calls only
(`open`, `write`, `backtrace`, `backtrace_symbols_fd`, `dladdr`), one line naming the signal, the role, the process and
the fault address, the interrupted frame, the stack and each image's load address, to `crash-<role>-<pid>.txt` in
`FABRIC_DATA_ROOT` and to standard error, then ends the process with `_exit(96 + signal)`. A process that exits makes no
crash report, so no window. The acceptance runner reads the files of a row's data roots, and macOS's reports for the
row's identity since the row began (for a crash that bypassed the handler: a guard exception, `SIGKILL`, a stack
overflow off the main thread), names the frames with `atos` (which reads the image file and attaches to nothing), fails
the row with "the app crashed" and the top frames, notes any new Problem Reporter window, and counts crashed rows.

A release build compiles `FabricCrashFile` to nothing and `installInTestsChannel()` to an empty function, and a debug
build of a real channel installs nothing; the owner's build check (`scripts/preview/check.py`) confirms on the release
binary that neither the handler, its installer, its text nor the trap action is there.

### 1.7 Lint rules

`scripts/lint.sh` (DC) runs in `scripts/test.sh`: every rule but L6 before the build (`--skip-rules L6`), and L6 right
after the debug build, on the symbol graphs that build wrote (`--rules L6 --symbol-graphs`); any finding fails the run
(CR-W13-77). A full lint run's target is under 30 s on this Mac (docs/TESTING.md rule 6), which the engine's
read-once design keeps; the time is reported, never gated (CR-W13-95). `scripts/lint.sh` parses its arguments, takes the locks below and execs one engine,
`scripts/lint/engine.pl`, with one module per rule in `scripts/lint/rules/` (CR-W13-24). The engine walks `Sources/`
and `Tests/` once (Swift files, and Python files under `Tests/` for rules that scan the peers; `Fixtures/` folders are
excluded by their path inside the checked root), a fixed number of forked workers read every file once and hand it to
each rule that examines it, and findings print in a fixed order (rule, check, path, line). The only processes a run
starts besides its workers are the tools of the selected rules, all started before the scan and run beside it: one
`swift package dump-package` (L1; `--package-json FILE` hands in a description instead), the incremental debug
`swift build` when no `--symbol-graphs` folder is given and one `jq` per share of the targets' graphs, at most eight
at once (L6), `swift format dump-configuration` and one `swift format lint --parallel` (L10), `scripts/generate-catalog-index.sh
--check` and `scripts/generate-tool-case-index.sh --check` (L38), and `git` (`--changed`, `--gate`): a number that never depends on the number of files; it prints `lint: read N files once, started K tools`
on standard error. A worker that dies, an unreadable file, a failed tool, a rule that examined fewer files than it
selected, a rule that examined no file while the folder it guards holds Swift files, a `Sources/` folder the package
description has no target for (L1), and a `Sources/` target without its symbol graph, a graph folder that does not
exist, or graphs that place symbols but none in their target's folder (L6) are internal errors (exit 70), never a
clean run; an unknown rule id, in `--rules` or `--skip-rules`, is a usage error (exit 64). Every debug build of a
`Sources/` target writes the target's symbol graph (private symbols and extension blocks included, synthesised
members left out) into the package's `.build/symbolgraphs`: the flags are swift settings of `Package.swift`
(`symbolGraphSettings`, debug configuration only), so a bare `swift build` and the runner's build compile alike, and
test targets go without them. `scripts/lib/swift-flags.sh` holds the options of the debug build that
`scripts/test.sh` and a standalone `scripts/lint.sh` (which runs that build itself when it selects L6 without
`--symbol-graphs`) share, and names the graph folder. The path lists of L5, L7, L8, L12 and L16 (`scripts/*-allowlist.txt`,
`scripts/task-roots.txt`) keep their format. A rule that declares lists reads `scripts/allow/<rule>.txt` and
`scripts/debt/<rule>.txt`, one `path[:symbol]  # reason` per line, where an entry lifts the rule's findings in that
file (with that symbol): an entry without a reason, an entry that lifts nothing (stale) and a folder entry for a rule
of files are findings of the rule. A rule may name the owners of its debt: each debt entry's reason then starts with
one of them and a colon (`path:symbol  # C-NET: why`). `--changed` hands per-file rules only the files
that differ from the base's merge base (untracked ones included), while whole-tree rules (L11, L13) still read what
they need. Allowlist files are owned by DC; owners request entries. Run on its own or by the runner, it keeps
its scratch files in a folder `.build/lint-tmp/run-XXXXXXXX/` of the repository it belongs to, points `TMPDIR` into
that folder for every tool it starts (so SwiftPM's `TemporaryDirectory.*` folders and lock files of its `swift package`
calls stay there), and deletes it at exit; it holds the folder's `run.lock` on descriptor 7, which its tools inherit,
and a later run deletes a folder whose lock is free or that has no lock, sweeping and creating under
`.build/lint-tmp/.runs.lock` (CR-W0-11). The engine deletes its folder with `run.lock` last and tolerates entries
that a concurrent sweep removed first, so a sweep never takes a folder still in use and the deletion never changes
the run's exit status (`scripts/lint/lib/Lint/RunFolder.pm`, CR-W13-24).

| Rule | Checks |
|------|--------|
| L1 Imports | Every `import` in `Sources/<Target>/` is a direct dependency of that target (from one `swift package dump-package`, read in the engine) or a framework allowed for it in 1.1; test-support targets do not import `Testing`; a `Sources/` folder without a target in the description is an internal error. |
| L2 Unsafe | The `unsafe` keyword appears only in the island files of 1.6. |
| L3 Uncertainty | No `package func` under `Repositories/`, `Credentials/`, `Capabilities/` or `CryptoState/` folders returns an `Optional` (5.5). |
| L4 Forbidden APIs | `print`, `debugPrint`, `NSLog`, `os_log`; `Date()`/`Date.now` outside FabricPresentation, FabricUI and log export; `localizedLowercase`, `lowercased(with:)`, `uppercased(with:)`, `capitalized(with:)`, `NumberFormatter`, `DateFormatter`, `Locale.current` outside FabricPresentation and FabricUI; `String(format:)` outside them; `URLSession` outside FabricNet and FabricTestHarness. |
| L5 Allowlists | Calls of `reveal…` and `withSecretBytes` only in files listed in `scripts/reveal-allowlist.txt` (7.3); `DestructiveConsent(` only in `scripts/consent-allowlist.txt` (5.4). |
| L6 Doc comments | The symbol graphs the debug build writes (`-emit-symbol-graph`, `-symbol-graph-minimum-access-level private`, `-symbol-graph-skip-synthesized-members`, `-emit-extension-block-symbols`, into `.build/symbolgraphs`; read by `lint.sh --rules L6 --symbol-graphs`): every symbol whose location is in the module's own sources has a doc comment (compiler-synthesised memberwise initialisers excluded); a `Sources/` target without a graph, or whose graphs hold symbols but locate none in its own sources (symbols without a `location` count too, so graphs that lost the key fail), is an internal error. The compiler never deletes an extension graph (`<T>@<Other>.symbols.json`) once T stops extending Other, so a hit of an extension graph counts only while its file still holds the symbol's name on that line (`extension` for an extension block). |
| L7 `@concurrent` | An `async` free or static function whose name contains `parse`, `decode`, `decrypt`, `layout`, `measure` or `index` is `@concurrent` or listed in `scripts/concurrent-allowlist.txt` with a reason. |
| L8 Task roots | `Task {` and `Task.detached` appear only in files listed in `scripts/task-roots.txt`. |
| L9 Tests | Each `@Test` body contains exactly the comments `// Arrange`, `// Act`, `// Assert` in that order and no other `//` comments; test names do not start with `test`. |
| L10 Crash and isolation escapes | `swift format lint --strict --parallel --debug-disable-pretty-print` with `NeverForceUnwrap`, `NeverUseForceTry`, `NeverUseImplicitlyUnwrappedOptionals` (parse failures count; the pretty-printer is off because none of its findings belong to the rule; the lines are put in path, line and column order); no `@unchecked Sendable`, `nonisolated(unsafe)`, `DispatchQueue.main.sync`, `fatalError(` or `precondition(` in `Sources/`. |
| L11 Statement plans | Every `sql:` literal is prepared against a freshly migrated store; statements tagged `hot` must not `SCAN` a table of `scripts/large-tables.txt` (DC 2.2). |
| L12 Read evidence | `ReadEvidence(` initialisers only in files of `scripts/read-evidence-allowlist.txt` (PN 1.11.3). |
| L13 Lane parking | A registration-time check (run by `FabricRuntimeTests`) rejects any intent kind whose `userParking` is `.mayPark` in a lane whose `LaneClass` is `.automatic` (4.3). |
| L14 Edge strings | `_matrix/media` only in `MediaLocator.swift`; `access_token=` nowhere; no WebKit; SwiftUI controls labelled (ES 6.4 ES1 to ES4). |
| L16 Scratch folders | In `Tests/` and in the source targets `FabricTestScratch`, `FabricTestScratchTesting`, `FabricTestHarness`, `FabricTestDoubles`, `FabricTestTime`, `FabricTestStore`, `FabricTestServer`, `FabricTestSearchQuality`, `FabricBench`, `FabricHost`, `FabricHostKit`, `FabricTestDriver` and `FabricPlatformProbe`, no API of the system temporary folder in code (`temporaryDirectory` as in `FileManager.default.temporaryDirectory` or `URL.temporaryDirectory`, `NSTemporaryDirectory`, `itemReplacementDirectory`, `mkdtemp`, `mkstemp`, `mkostemp`, `tmpfile`, `tmpnam`, `tempnam`, `confstr`), no `DARWIN_USER_TEMP_DIR`, no read of `TMPDIR` (`getenv("TMPDIR")`, `environment["TMPDIR"]` other than an assignment, `environment["TMPDIR", default: ...]`, a key compared with `"TMPDIR"` by `==`, `!=`, `~=` or `case`; setting it for a child, `environment["TMPDIR"] = folder`, `"TMPDIR": folder` in a dictionary literal or `merging`, or `updateValue(folder, forKey: "TMPDIR")`, points the child into a scratch folder and stays allowed), no shell `mktemp` in a string literal without a template of its own (nothing but options up to the end of the string or the command) or with `-t`/`--tmpdir`, no shell expansion of `TMPDIR` (`$TMPDIR`, `${TMPDIR}`, `${TMPDIR:-...}`) in a string literal outside the files of `scripts/tmpdir-allowlist.txt` (tests of the `TMPDIR` a tool hands its children, whose stand-ins read it because that value is what they check), and no system temporary path (`/tmp`, `/var/tmp`, `/var/folders`, with or without `/private`) anywhere inside a string literal, multi-line, raw and interpolated ones included, so shell commands and scripts count (an interpolation counts as an unknown part of a path: `"\(scope.path)/tmp"`, a tmp folder inside a scratch scope, is no system path, `"/tmp\(name)"` is one); Python counterparts under `Tests/` may not name those paths outside comment lines (their `tempfile` follows the `TMPDIR` the harness sets to their run folder). Their folders come from `FabricTestScratch` (CR-W0-11). Production modules may use the temporary folder (FabricMedia's decrypted attachments, ES 1.5.6), but their tests inject a root inside the scratch facility. |
| L17 Real time in test code | In Swift files under `Tests/`, no sleep (`Task.sleep`, `Thread.sleep`, `usleep`, `nanosleep`, Darwin's `sleep(n)`), no real clock built or read (`ContinuousClock()`, `SuspendingClock()`, their `.now`, `TimeSource.system`, `time: .system`, `DispatchTime.now`, `mach_absolute_time`, `clock_gettime`, `CFAbsoluteTimeGetCurrent`, `CACurrentMediaTime`, `systemUptime`), no real clock as a default (`= ContinuousClock()`, `TimeSource = .system`), no wall clock (`Date()`, `Date.now`), no scheduling on the real clock (`asyncAfter`, `Timer`, `makeTimerSource`, `RunLoop.current.run`, a run until a `Date`, `CFRunLoopRunInMode`) and no `.wait(timeout:)` (`docs/TESTING.md` 2; `scripts/lint/lib/Lint/RealTime.pm`). Each finding names its site as `<class>#<n>`, the n-th line of that class in the file; `scripts/allow/L17.txt` holds the report suites (`*ReportTests`), the opt-in platform checks and the tests of the system clock adapter itself, and `scripts/debt/L17.txt` the sites each run-17 package converts (CR-W13-36). |
| L18 Real time in Sources | In `Sources/`, the patterns of L17 except the wall clock (L4 keeps `Date()`), outside `scripts/allow/L18.txt`: the clock adapters (`FabricCore/Time`'s `Time.swift`, `SystemSleep.swift`, `Stopwatch.swift`; the relay's `SystemRelayClock`), the composition roots that choose the system clock (`AppSystem.swift`) and the harness, driver and bench files that wait on the real world by design. A component takes its time from the injected `TimeSource` or `OpenedClock` and has no default clock. `scripts/debt/L18.txt` names the clock package (C-*, H-CLOCK) of each remaining site (CR-W13-36). |
| L19 Deadline polling | In Swift files under `Tests/` and in the test-code targets of `Sources/` (`FabricTest*`, FabricBench, FabricHost, FabricHostKit, FabricTestDriver, FabricPlatformProbe), no call or declaration of `eventually`, `eventuallyFinds` or `withinDeadline`, no function taking both a timeout and an interval (its parameter list read over several lines), and no `Task.yield()` inside a `for`, `while` or `repeat` loop (a keyword is a loop statement only outside the parentheses and brackets of its block, so the argument labels of `label(for name:)` and `prefix(while:)` open no loop while a typed `for value: Int in values` does; the body is the first `{` after the keyword outside the header's parentheses and brackets, so a closure in the header, as in `while let next = queue.first(where: { $0.ready }) {`, never hides the body; one finding per line); tests wait on events (`docs/TESTING.md` 2). Allowlist `scripts/allow/L19.txt` (report suites), debt `scripts/debt/L19.txt` (CR-W13-36). |
| L28 Real time in the Python peers | In `Tests/Peers/**/*.py`, outside the proxy's clock `Tests/Peers/proxy/clock.py` and `scripts/allow/L28.txt` (the calls peer's media pacing for the real WebRTC engine; seed scripts that run only at template build), no `asyncio.sleep`, `time.sleep`, `time.time`, `time.monotonic`, `time.perf_counter`, event-loop clock (`loop.time()`, `asyncio.get_running_loop().time()`), real-time function imported by name, `asyncio.wait_for`/`asyncio.timeout`, or `call_later`/`call_at`; matched on code with comments and string literals (docstrings included) blanked. `scripts/debt/L28.txt` names the converting package of each site (CR-W13-36). |
| L29 Design tokens (numbered L17 until CR-W13-24) | In `Sources/FabricUI/` and `Sources/FabricAppRole/`, outside `Sources/FabricUI/Design/`, no literal colour, font size or SF Symbol name for a role of DESIGN.md section 2: AppKit's named colours (`NSColor.systemRed`, a bare `.secondaryLabelColor`, `NSColor.white`), `NSColor` or `CGColor` built from number literals, SwiftUI's `Color.red`, `Color(red:)` and `.foregroundStyle(.red)` (the hierarchical `.secondary` styles stay allowed: they are the system's own); `ofSize:`, `pointSize:`, `.system(size:` and `withSize(` with a number literal; a string literal passed as `systemSymbolName:`, `systemImage:`, `systemName:` or `symbolName:`. Each goes through `FabricColor`, `FabricFont`, `FabricMetric` or `FabricSymbol`; surfaces wave 14 has not redesigned yet read `LegacyStyle` (DESIGN.md 2.1, 5.5; CR-W14-31). |
| L20 Measurement in gating tests | In `Tests/` and the test-support targets `FabricTestScratch`, `FabricTestScratchTesting`, `FabricTestHarness`, `FabricTestDoubles`, `FabricTestTime`, `FabricTestStore`, `FabricTestServer`, `FabricMCPTesting`, `FabricTestDriver` and `FabricTestSearchQuality`, outside `*ReportTests.swift` files, `Tests/FabricBenchTests/` and `Sources/FabricBench/`, no footprint, heap or rusage reading (an identifier that names `Footprint`, `phys_footprint`, `OwnHeap`, `heapInUse`, `proc_pid_rusage`, `getrusage`, `rusage_info_*`, `RUSAGE_*`, the `ri_*` fields, `task_info`, `mach_task_basic_info`, `task_vm_info*`, `resident_size`, `malloc_zone_statistics`, `mstats` or `mallinfo`; `/usr/bin/footprint`, `vmmap`, `heap` or `leaks`), no stopwatch (`Stopwatch`, a clock's `measure {`), and no suite type whose name ends in `Tests` and says `Budget`, `Soak` or `Footprint`, or ends in `LongTests` (docs/TESTING.md rules 3 and 4). A finding's symbol is the API or suite it names (CR-W13-35). |
| L21 Run markers | In the same test code, no `FABRIC_PROXY_PROFILE`, `MallocSpaceEfficient`, `FABRIC_QUIET` or `FABRIC_ALONE`, `runAlone`, `runsAlone`, `rerunAlone` or `quietMachine`, and no `.quiet`, `.alone`, `.long` or `.soak` tag; no `.timeLimit` trait of any value (the runner's no-progress watchdog is the only hang guard); no `.enabled(if:)` or `.disabled(if:)` outside `scripts/allow/L21.txt`, which lists the opt-in suites (keychain, gui, platform, report), the child-process entry points their parent tests start and the generators the owner runs by hand; in `scripts/test.sh`, no `--no-parallel` outside `COST_SERIAL=(--no-parallel)`, the serial flag of `cost` (with `--changed`, judged only when the runner changed). A finding's symbol is the marker, the declaration a trait applies to, or the `case` label or function of test.sh (CR-W13-35). |
| L22 Task-group loops | In `Sources/` and `Tests/`, an `addTask` or `addTaskUnlessCancelled` on a `withTaskGroup`, `withThrowingTaskGroup`, `withTrackedTaskGroup` or `withTrackedThrowingTaskGroup` group (a tracked group of 3.7 wraps a plain one and holds ended children the same way) inside a loop has the group drained (`next()`, `nextResult()`, `waitForAll()`, `reduce`, `for await` over the group): inside that loop when it runs over an async sequence (`for await`, `for try await`, a `while` whose condition awaits), anywhere in the group's body for any other loop; otherwise the group is a discarding one, since a plain group keeps every ended child until it is drained (CR-W13-14). The finding names the discarding group the file may use: `withTrackedDiscardingTaskGroup` in `Sources/` outside `Sources/FabricCore/Time/` (L23), `withDiscardingTaskGroup` elsewhere. A finding's symbol is the function it stands in (CR-W13-35). |
| L23 Untracked concurrency (CR-W13-34) | In `Sources/`, outside `Sources/FabricCore/Time/` (which builds the tracked primitives of 3.7), no wait a manual clock cannot see, matched on the code view: a raw task group (`withTaskGroup`, `withThrowingTaskGroup`, `withDiscardingTaskGroup`, `withThrowingDiscardingTaskGroup`; use `withTrackedTaskGroup` and its siblings), `async let`, a raw continuation (`with{Checked,Unsafe}{,Throwing}Continuation`; use `TrackedContinuation` or `ExternalWait`), a line naming `AsyncStream` or `AsyncThrowingStream` other than its `.Continuation` (a plain stream's consumer parks untracked; use `TrackedStream`), and a system callback (`asyncAfter`, DispatchSource `set{Event,Cancel,Registration}Handler`, URLSession `dataTask(`/`downloadTask(`/`uploadTask(`/`webSocketTask(`/`streamTask(`, `func urlSession(`, `data(for:)`/`bytes(for:)`/`download(for:)`/`upload(for:)`, NotificationCenter `addObserver(` and `notifications(named:)`, NSWorkspace `openApplication(at:`, `open(..., configuration:`, `recycle(`, `duplicate(`) outside the arguments and trailing closure of an `ExternalWait.wait(` call. A finding's symbol is `<kind>#<n>`, the n-th line of its kind (`task-group`, `async-let`, `continuation`, `async-stream`, `callback`) in the file. `scripts/allow/L23.txt` lists the test harness, test driver and bench files, which wait on real processes and the system clock by design; `scripts/debt/L23.txt` holds every other site, owned by the clock package that converts its module (C-NET, C-SYNC, C-RT-A, C-RT-B, C-WORK-STORE, C-ACCOUNT-E2EE, C-MEDIA-VOIP-NOTIFY, C-UI, C-APP, C-AGENT, H-CLOCK). |
| L24 Spawns and servers (rule module from run-17 L-RULES-BOUNDARIES, CR-W13-95, CR-W13-119) | In `Tests/` and the test-code targets of `Sources/`, no `TuwunelInstance.start`, `Process()`, `Process.run`, `posix_spawn`, `processExitsWith`, `NSWorkspace` application launch (`openApplication(at:)`, `open(_:withApplicationAt:)`) and no `.realLongPoll(reason:)` listener option outside `scripts/allow/L24.txt`, and no `FABRIC_MAX_SERVERS` in test code or `scripts/test.sh` at all (CR-W13-86): a unit target spawns no process, a test reaches tuwunel only through `ServerFarm.shared.tenant(_:)`, and a proxy listener's long polls stay virtual (docs/TESTING.md 2 "Servers" and "Processes"). Every entry carries a tag: `harness:` (the harness's own process and server machinery and its self-tests), `tooling:` (tests of the runner, lint, the scratch facility and the scripts), `oracle:` (an independent counterpart), `real-process:` (the subject is a property of real processes), `own-server:` (a server the test stops, damages or reconfigures, or the farm cannot share) or `opt-in:`. Fixtures that still start a server per scenario are debt in `scripts/debt/L24.txt`, owned by I-GUEST and S-PORT-REST. |
| L25 Crash arming and process kills (rule module from run-17 L-RULES-BOUNDARIES, CR-W13-95, CR-W13-119) | In `Tests/` and the test paths of `FabricTestHarness`, no process-wide crash arming (`CrashPoints.arm`, `CrashPoints.parse` of rule text, the test host's `crashAt` control command), no `terminate` rule (`action: .terminate`, `CrashPointRule.terminating`, `=terminate` rule text) and no process kill (the system call `kill(pid, signal)` with `SIGKILL`, every other call of a kill verb whatever its arguments: `ProcessController.kill`, `SystemHost.kill`, a test's own `kill(pid)` or `kill(signal:)`; a `ManagedProcess` kill, `Process.terminate` outside a `defer` or `deinit`) outside `scripts/allow/L25.txt`; the body of a parameterless `func kill()` is the verb, its callers are the findings, while a kill verb with parameters is judged in its body and at its callers. A `--changed` run judges the `store:` entries when the allowlist or `StoreFileKind.swift` changed. Every entry carries a tag: `store:<kind>` names the one real `SIGKILL` test of a `StoreFileKind` (`accountStore`, `inbox`, `registry`, `agentStatus`, `uiState`), and the rule counts them, so a second entry for one kind or a kind the enum lacks is a finding (docs/TESTING.md rule 5); `harness:` for the harness's own process verbs and the self-tests of the lifeline, the process controller and the crash points; `tooling:` for the runner's and the scratch facility's stand-in tests; `opt-in:` for the platform suite; `real-process:` for a test whose subject is a real process ending. Every other crash test halts a crash world in process (DC 20.3). L25's migration debt is paid: `scripts/debt/L25.txt` holds no entry (CR-W13-156). |
| L26 Window server in tests (rule module from run-17 L-RULES-BOUNDARIES, CR-W13-95, CR-W13-119) | In test code outside the opt-in suites (`Tests/Platform/`, `Tests/XCUI/`, `Sources/FabricTestDriver/`), no window ordered on screen (`orderFront`, `orderFrontRegardless`, `makeKeyAndOrderFront`, `orderWindow`), no modal session or sheet (`runModal`, `beginSheet`, `beginSheetModal`, `beginCriticalSheet`), no `NSApp.windows`, `orderedWindows`, `keyWindow`, `mainWindow`, `NSApp.activate`, `activate(ignoringOtherApps:)`, `NSApp.run` or `finishLaunching`, no `NSPasteboard.general`, no `defer: false`, no `NSScreen.main` or `NSScreen.screens` and no `CGWindowListCopyWindowInfo`, `CGWindowListCreateImage` or `CGMainDisplayID` outside `scripts/allow/L26.txt` (tags `witness:`, a reading that proves nothing reached the screen, and `opt-in:`): windows use `defer: true`, panels and sheets `SurfacePresentation.offscreen(_:)`, frames the hand-driven frame source (docs/TESTING.md 2 "UI"). |
| L27 Test-only APIs in production (rule module from run-17 L-RULES-BOUNDARIES, CR-W13-95, CR-W13-119) | No production target (every `Sources/` target but the test-support targets, FabricHost, FabricHostKit, FabricBench and FabricPlatformProbe; a new target is production) names the test VFS and its worlds (`SQLiteTestVFS`, `SQLiteTestWorld`, `SQLiteFaultRule`, `SQLiteIOFault`, `SQLiteSyncLedger`, `PowerLossModel`, `PowerLossTracking`), the store templates (`StoreTemplates`, `StoreTemplateFailure`) or a crash scope's test actions (`CrashScopeRule`, `CrashScopeAction`, `CrashPause`, `CrashPoints.withRules`), or imports a test-support module, outside `scripts/allow/L27.txt`: `shim:` entries are the files that declare that machinery in FabricSQLite and FabricCore, `test-process:` entries the debug-only test-process checks of the test VFS (`SQLiteConnection`, `ConnectionOpener`). The crash worlds' production hooks (`CrashPoints.scope`, `WorldHeldLock`, `CrashBoundary`) are no test actions. |
| L30 Account directories (CR-W13-71) | In `Sources/` outside the test-code targets (`FabricTest*`, FabricBench, FabricHost, FabricHostKit, FabricTestDriver, FabricPlatformProbe), no folder creation (a `createDirectory(` call, whatever its `withIntermediateDirectories:`, and POSIX `mkdir(` or `mkdirat(`, matched on the code view) outside the functions `scripts/allow/L30.txt` lists: `AccountFolder.create` (FabricCore), which makes the folders inside `accounts/<AccountKey>/` one level at a time and never the account directory itself, the store's creation (`AccountStoreFile`), the acquisition's making of the account's cache directory (`FileLeaseAcquirer`, under the lease), and the functions that create folders outside the account directories (the data root, the temporary folder). So neither a creation with missing parents nor a single level that is the account directory itself can bring a retired directory back (3.1). Each finding names the innermost function, initialiser, deinitialiser, subscript or computed property whose body holds it, the symbol of an allowlist entry (`scripts/lint/rules/L30.pm`); a creation in no such body (a stored property's closure initialiser, a `lazy var`, an observer of a stored property) is named `-`, so an entry never lifts code placed after its function (CR-W13-116). |
| L31 Scenarios (agent access AA-L1; CR-W12-110, CR-W12-113) | For every `enum` or `struct` of `Sources/FabricAgentAccess/Tools/*.swift` that conforms to `QueryTool`, `PagedTool`, `CommandTool` or `OperationTool` (each of which the generated catalog lists, L38), `Tests/FabricSystemTests/AgentAccess/Tools/<Type>ToolTests.swift` exists, names the tool's wire name in a string literal (comments do not count; the name is the one declared in that type's own body or an extension of it, so each tool of a file is checked against its own) and registers its `ToolCase` (`extension <Type>ToolTests: ToolCaseProvider` or `struct <Type>ToolTests: ToolCaseProvider`). The rule reads the whole tree whichever files changed. |
| L32 Reveal (agent access AA-L2; CR-W12-110) | No `reveal...(` or `withSecretBytes` call in `Sources/FabricAgentAccess/Tools/`, whatever `scripts/reveal-allowlist.txt` says, and no file of `Sources/FabricAgentAccess/` but `Wire/TextValues.swift` on that allowlist. |
| L33 Tool text (agent access AA-L3; CR-W12-110) | In `Sources/FabricAgentAccess/Tools/` and `Sources/FabricAgentAccessFixtures/`, every `static let` or `static var` named `title` is a `StaticString` and every one named `description` a `ToolDescription`, each initialised by one string literal (on its line or the next) with no interpolation; a description holds at most 1,200 characters. |
| L34 Descriptors only (agent access AA-L4; CR-W12-110) | A file of `Tests/FabricSystemTests/AgentAccess/` that imports `FabricAgentAccess` does so without `@testable` and names, of the types `Sources/FabricAgentAccess/` declares, only `AccessCatalog`, `AccessToolDescriptor`, `GateFact`, `RaiseDescriptor`, `RoomGateDescriptor`, `EventKindDescriptor` and `ResourceDescriptor`. The rule reads the whole tree whichever files changed. |
| L35 One composition (agent access AA-L5; CR-W12-110) | In `Sources/`, `AccessServer` is constructed only inside `AgentAccess.compose` (`Sources/FabricAgentAccess/Composition/AgentAccess.swift`), and `AgentAccess.compose` is called only by `Sources/FabricAgentRole/AgentAccessComposition.swift` and `Sources/FabricHostKit/AgentAccess/HostAgentAccessServer.swift`. |
| L36 Consent and grants (agent access AA-L6; CR-W12-108, CR-W12-110) | No file of `Sources/FabricAgentAccess/`, `Sources/FabricAgentRole/` or `Sources/FabricPlatform/AgentAccess/` names `AccessGrantWriter` or `StepConsentSubmitter` in code; none but `Sources/FabricPlatform/AgentAccess/KeychainGrantAnchorWriter.swift` names `KeychainGrantAnchorWriter` or `GrantAnchorWriting`; and the only path with a `FabricAgentAccess` or `AgentAccess` folder on `scripts/consent-allowlist.txt` is `Sources/FabricRuntime/AgentAccess/AppSide/StepConsentSubmitter.swift`. |
| L37 Engine seam (agent access AA-L7; CR-W12-110) | `Sources/FabricAgentAccess/Tools/` and `Events/Kinds/` name no `DatabaseReader` and no type whose name ends in `Row`, hold no string literal that starts with an upper-case `SELECT`, `INSERT`, `UPDATE`, `DELETE`, `CREATE`, `REPLACE` or `WITH` and a space (a one-line literal, or a multi-line `"""` literal, raw or not, whose first non-blank content line does, the form most of the store's SQL takes), and construct no `VisibleRoom`. |
| L38 Generated indexes (agent access AA-L8; CR-W12-110) | `Sources/FabricAgentAccess/Catalog/Generated/ProductionCatalogIndex.swift` equals what `scripts/generate-catalog-index.sh` writes and `Tests/FabricSystemTests/AgentAccess/Support/Generated/ToolCaseIndex.swift` what `scripts/generate-tool-case-index.sh` writes; the rule runs both with `--check` (from the repository lint belongs to, over the checked root's folders) and a stale index is one finding naming it. `scripts/test.sh` runs both generators before it builds, and `scripts/bundle.sh` the catalog's. |
| L39 Reference leak (CR-W14-58; numbered L39 since agent access holds L31 to L38) | No tracked file carries one of the reference captures the design is judged against into the repository (DESIGN.md principle 19, 4.4, 5.5): a tracked path under `.build/design-refs/` (a forced add), a tracked file whose content is a file of the references (the same git blob hash, so a renamed copy is caught) and a tracked file named like the `file` of an entry of any `index.json` there are findings. The references are the folder `FABRIC_DESIGN_REFS` names (lint's own tests), else `.build/design-refs/` of the checked root, else that of the repository's main working tree; a Mac without them has no captures to leak and only the path rule applies. One `git ls-files -s`, one `git rev-parse` and one `git hash-object --stdin-paths` per run (`scripts/lint/rules/L31.pm`). |
| L40 Account presentations (DESIGN.md 3.19) | In `Sources/FabricAppRole/` and `Sources/FabricUI/`, every window put on screen (`showWindow`, `orderFront`, `makeKeyAndOrderFront`, `orderFrontRegardless`, `orderWindow`), sheet or modal session (`beginSheet`, `beginSheetModal`, `beginCriticalSheet`, `runModal`, `presentAsSheet`, `presentAsModalWindow`), popover (`show(relativeTo:)`, `present(_:asPopoverRelativeTo:)`), SwiftUI presentation (`.sheet`, `.alert`, `.popover`, `.confirmationDialog`, `.fileImporter`, `.fileExporter`, `.fullScreenCover`, `.inspector` with `isPresented:` or `item:`) and question of the window's prompts (`prompts.confirm`, `inform`, `chooseReaction`, `askForPerson`) and sheet begun through the window's sheets (`sheets.begin`) or through the helpers that name a sheet (`.begin(on:)`, `SheetWindow.begin(`, `presentSheet(`) goes through the account's `AccountUIScope`, which registers it and closes it when the account leaves; a call outside a function `scripts/allow/L40.txt` lists with a tagged reason (`scope:`, `owned:`, `app:`, `files:`, `unshown:`) is a finding named by its function. |
| L41 Real devices in tests (ES 1.6.6, E5; docs/TESTING.md section 2 "Devices") | Test code (`Tests/`, the test-support targets and FabricHostKit) names none of the shipping app's device choices (`CallMediaConfiguration.app`, `configuration: .app`, `audio: .system`, `devices: .system`, `AppLaunchOptions.production.devices`, `SystemAlertSounds(`), no media viewer on screen (`MediaViewing(`, `AVMediaViewers(` or `QuickLookPresenter(` with `.onScreen`), no WebRTC factory of its own (`RTCPeerConnectionFactory(`), no sound output (`NSSound`, `NSBeep(`, `AVAudioPlayer`, `AVPlayer(`, `AVAudioEngine(`, `AudioServicesPlay…Sound`, the speech synthesizers), no capture or its prompts (`AVCaptureDevice`, `SCStream(`, `SCShareableContent`, `SCScreenshotManager`, `SCContentSharingPicker`, `CGRequestScreenCaptureAccess(`, Fabric's adapters over them) and no real notifications (`UNUserNotificationCenter`, `UserNotificationPresenter(`); a name outside a function `scripts/allow/L41.txt` lists with a tagged reason (`witness:`, `stand-in:`, `approved:`) is a finding named by its function (`scripts/lint/rules/L41.pm`). |
| L42 Capability subjects (PLAN W15.2) | In `Tests/FabricCapabilityTests/` and `Sources/FabricTestHarness/Capability/`, an initialiser call or static factory (`open`, `start`, `launch`, `production`, `make…`, `create…`, `build…`, `compose…`) of a type declared by a production target of `Sources/` (not test support, FabricHostKit, FabricAgentAccessFixtures or an executable other than `Fabric`) that the scanned files do not declare themselves is a finding named by the type, also through a module-qualified name, a production type's nested type, an implicit member with a declared type or the scanned files' own typealias; the rule follows the tests into the test-support libraries they link and reports a reached helper's construction at the helper's line. `scripts/allow/L42.txt` lists the composition roots and boundary values a capability test or a helper it reaches may build, folder-wide by type, each tagged `root:`, `boundary:` or `value:` (`scripts/lint/rules/L42.pm`). |
| L45 Input and focus (the product owner's rule of 2026-11-09; docs/TESTING.md section 2 "UI") | In every source of `Sources/`, `Tests/` and `scripts/` (Swift, C, Objective-C, shell, Python and AppleScript, outside `Fixtures/` and `scripts/research/`), with no allowlist: a global input post (an event posted to a tap, `CGEventPost`, `postToPSN`, a keyboard event built to post, `IOHIDPostEvent`, a pointer warp, an AppleScript keystroke or click); XCUI's clicks and keys anywhere and an XCUI launch or activation in `Tests/XCUI/`, outside the functions of a class of `Tests/XCUI/` whose `setUp` throws `XCTSkip` under `FABRIC_WINDOW_SCREEN=builtin` before it launches; a LaunchServices `open` without `-g`; `.activates = true` in test code and the platform probe. The merge gate lints the whole tree on every change, so these hold where no test the change selects reads the code (`scripts/lint/rules/L45.pm`). |
| L48 Numbers from the wire (hostile-input audit A10) | In the production targets of `Sources/` (not the test-support targets, FabricBench, FabricHostKit or FabricAgentAccessFixtures), a line that decodes an integer from JSON (`Int64.self` or another fixed width, `.int64()`, or in a wire model `HintField.read(` into a property declared `HintField<Int64>`) goes through `WireNumber` (FabricCore) or `HintField.readCount` on the same line when it is in a wire model (`Sources/FabricProtocol/`, `Sources/FabricAPI/`, whose generated models get it from `scripts/gen-endpoints.rb`) or, anywhere else, decodes a member the wire names (a snake_case key, `age`, `ts`). `WireNumber` brings a count into 0 to a billion, a duration into 0 to a century, a timestamp into 1970 to 9999 (unknown outside it, or pinned to the edge for `origin_server_ts`, which every event carries), and any other integer into canonical JSON's range, so no arithmetic on a number a server sent can trap. `scripts/allow/L48.txt` lifts one member or function of one file whose value the app wrote itself or another bound already holds (`scripts/lint/rules/L48.pm`). |
| L49 Unloggable secrets (BB 7.3, F14) | Every type of a shipped module that holds a secret (a stored member or enum case naming `SecretBytes`, a FabricCore secret wrapper, a CryptoKit private or symmetric key, or another such type, read from the debug build's symbol graphs by `scripts/lib/secret-holders.jq`) fails to compile in `os.Logger` and in `Log`, checked by `scripts/check-unloggable.sh` against the build's modules; a type no snippet can name must declare no printable conformance. It runs after the debug build (`lint.sh`'s own, or `test.sh all`'s second lint half); with `--changed` only when a Swift file under `Sources` differs from the base (`scripts/lint/rules/L49.pm`). |
| L50 Moved test folders | No Swift file lies under a test folder that `scripts/moved-test-folders.txt` lists as moved (`old  new` per line, written by `scripts/split-sync-tests.py` when it splits a test target): such a file would compile in the old target or in none, so its tests would run in the wrong bundle or not at all; the finding names the file's new place. Without the list the rule finds nothing (`scripts/lint/rules/L50.pm`). |
| L51 Component tokens | In the UI, AppRole and text-layout targets, use named design tokens for visual literals. The design directory defines tokens, and `scripts/debt/component-style.tsv` counts existing uses as they migrate. |
| L52 Component ownership | The owner files in `docs/design/component-inventory.json` implement each registered component. Other files use its entry points. The rule checks the catalogue's bypass patterns. |
| L15 Role dispatch | `Sources/Fabric/` contains exactly `main.swift` (created by PLAN W0.7), byte-identical to `scripts/templates/main.swift` (G8, 1.4.1): it references only `LaunchRole`, `AgentRole` and the app entry `AppRole`, so the role is dispatched before any UI type is named: `switch LaunchRole.select(CommandLine.arguments) { case .agent: AgentRole.run(); case .app: AppRole.run() }` and nothing else. |

---

## 2. Core data flow

### 2.1 Pipeline and boundary types

```
URLSession (FabricNet, sync lane; long poll or computed request, 5.1 deadlines; bytes reported as liveness, 6.4)
  │  body in memory up to 4 MiB, beyond that spilled to accounts/<key>/staging/spill/sync.json (one fixed name)
  ▼
FetchedSync { request: SyncRequest(since: SyncToken?, filter: FilterRef, timeout, issuedAtCommit: CommitSeq),
              body: SyncBody(.memory | .file), receivedAt: ContinuousClock.Instant, window: ObservationWindow, trace }
  │  @concurrent JSONStreamReader over the body       grammar-strict, content-lenient (8.1); pass 1 indexes the
  │                                                    byte ranges of every top-level section and room (and of each
  │                                                    room's state array), pass 2 yields head sections first, then
  │                                                    rooms, whatever their order in the bytes
  ▼
NormalizedSegment(s) { since, nextBatch, kind: SyncBatchKind, continuity: SyncContinuity,
                       issuedAtCommit, part: .head (to-device, device lists, key counts, account data)
                       | .rooms([RoomId: RoomDelta]) bounded by SegmentBudget }
  │  prepare per segment (concurrent per room, reader snapshot at StoreVersion v)
  │    pre-decrypt with inbound sessions already stored; plain-text extraction; content hashes
  ▼
PreparedSegment { segment, preparedAt: StoreVersion, preDecrypted: [EventKey: PreDecryption], ... }
  │  FencedWriter.write(origin: .syncBatch(trace, kind, segment, position)) { txn in ... }   one transaction per segment (2.2)
  │    every segment: fence check, position must still equal `since`
  │    head segment(s): to-device (E2EE) → key metadata (E2EE) → account data (push rules first)
  │    room segments: per room inside a savepoint: state, timeline and gaps, receipts, redactions, decryption,
  │                   then that segment's projections by stage over its DirtySet
  │    final segment: remaining cross-room work, then position := nextBatch
  ▼
Committed<SyncBatchOutcome> { value, record: CommitRecord(commitSeq, generation, changes: DirtySet) } per segment
  │  ChangeFeed.publish(record) in process; ProcessSignals.storeCommitted(account) to other processes
  ├─▶ FabricPresentation (MainActor): mailbox drained once per frame, re-query readers for dirty scopes
  ├─▶ PresentationReconciler (FabricNotify, owner): presented rows vs the delivered list → NotificationPresenter (3.6)
  ├─▶ IntentEngine (FabricWork): newly runnable intents
  └─▶ Deferred drains (search indexing, bulk re-decryption)
Next /sync: since = the position read back from the store after this commit (2.6).
```

| Boundary | Type | Defined in | Produced by | Consumed by |
|----------|------|-----------|-------------|-------------|
| Network to parse | `FetchedSync` | FabricSync | sync engine via `RequestSender` | streaming parser |
| Parse to normalise | `SyncSectionView` (one section or room at a time) | FabricProtocol | `JSONStreamReader` + lenient decode | normaliser |
| Normalise to prepare | `NormalizedSegment` (carries `issuedAtCommit` and `continuity`, EI R6) | FabricProtocol (shape), FabricSync (builder) | normaliser | prepare stage, `CryptoIngest` |
| Prepare to commit | `PreparedSegment` | FabricSync | prepare stage (with `DecryptionService.preDecrypt`) | `FencedWriter.write` body |
| Commit to consumers | `CommitRecord` | FabricStore | `FencedWriter` | `ChangeFeed` subscribers |
| Store to UI | repository value structs (`RoomListPage`, `TimelineWindow`, ...) | owning subsystem | `ReaderPool` queries | view models |
| Store to OS notifications | presented rows (`notify_presented`) | FabricNotify | ledger projection | the owner's `PresentationReconciler` (3.6) |

`PreparedSegment` results computed against snapshot `v` are reused at commit
only if still valid: a pre-decryption records `SessionObservation.found(rowVersion)`
or `SessionObservation.absent`; the commit re-decrypts inside the transaction
when the row version changed, and always re-looks-up the session when the
snapshot found none (a session can be inserted by a concurrent import between
`v` and the transaction, attack R1-B15). Crypto state is never mutated outside the
transaction.

`SegmentBudget` (FabricSync, fixed values, `SegmentBudget.standard`): a head
segment holds at most 100 to-device events; a room segment holds at most 100
rooms, 100 events (timeline and state together) or 128 KiB of event bytes,
whichever comes first (values pinned by
`ProductionBoundsTests/segmentBoundsAreBackboneTwoPointOnesValues`; lowered from
500, 2,000 and 2 MiB when BB-A22's measurements showed those units stretched
past 200 ms on a busy machine, CR-W13-124). A typical
incremental response is one head plus one room segment, and when both fit one
budget they are one transaction (the common case keeps "one transaction per
sync response").

Oversized rooms (attack R2-PERFORMANCE-01). One room's delta can exceed the
budget on its own: a join of a 40,000-member room delivers its complete state
(about 16 MB) because incremental requests do not lazy-load members (2.6), a
tuwunel skeleton or bootstrap chunk carries every member of an encrypted room,
and a long catch-up can carry thousands of other users' receipts. Such a room
is applied as state parts followed by one final part:

- A state part holds at most 500 state events of the room or 512 KiB of their
  event bytes, whichever comes first, and nothing else (no timeline event, no
  own membership event, no own receipt, no room account data), read from the
  room's indexed state array, and also other users' receipts of the room
  (presentation-only, 2.3 `othersReceipts`) in groups of at most 500. Each
  state part is its own fenced transaction of the response
  (`BatchSegment.partial`), an upsert per key, so re-applying it after a kill
  changes nothing. The per-member crypto work belongs to the part that carries
  the member events: each state part calls EI's
  `CryptoIngest.applyMembershipChanges` over its own member events (idempotent
  per user), so no part, the final one included, tracks more than one part's
  members (attack R3-PERFORMANCE-06). The first part marks the room's state and
  member coverage as being applied (DC 6.7), so readers never take a
  half-applied member list as complete.
- The final part holds everything the ledger and the counts read: the rest of
  the state, the own membership event, the timeline, own receipts, redactions
  and room account data, then the room's projections. Deletion of keys absent
  from a complete snapshot happens only here (DC 6.6).

No event of the room is placed before its final part, so the notification
ledger still sees the room's whole reduced delta in one transaction (Law 7,
2.2). Memory is bounded by one part: the reader materialises at most 500
state events or 512 KiB of them at a time from the spill file. Bootstrap chunks
and the `afterContinuityLoss` skeleton use the same applier, so every path that
can deliver a complete member list is bounded the same way.

Spill files are process scratch (attacks R2-INTEGRITY-15, R3-INTEGRITY-06,
R3-PERFORMANCE-03, R3-PERFORMANCE-07). A body larger than 4 MiB
(`SpillThreshold.standard`, FabricAPI; every composition root uses it, and a
test lowers it through `SpillLocation.accounts(_:above:)` and
`SyncEngineParts.bootstrapSpill` so kilobytes take the path megabytes take,
CR-W13-111) is written to
`staging/spill/` under one fixed name per concurrent reader, as
`<name>.partial` renamed when complete. FabricNet takes each delivery of body
bytes as the `NSData` URLSession hands over, whose regions are the network
buffers read since the last delivery, and keeps or writes those regions one by
one: bridging a delivery to `Data` would first join it into one block as large
as the delivery, several megabytes at a time while a catch-up response arrives
at local speeds (9.1, BB-A22).

| Name | Reader | At most one because |
|------|--------|---------------------|
| `sync.json` | the acknowledging stream | one request in flight per account (2.6) |
| `bootstrap.json` | the app's bootstrap job (DC 6.5) | one chunk in flight |
| `intent-<intent id>.json` | the steps of one intent that read its large fetch (DC 6.9 `fetchState`, `applyState`) | one large read per intent at a time |

No committed row refers to a spill file, and every reader treats a missing
file as "not fetched yet": the stream re-requests from the stored `since`, a
bootstrap chunk re-runs from `pending`, and an intent step that finds its file
missing returns to the step that fetches it (DC 6.9 `snapshotMissing`). That is
what makes deletion safe at any moment: `LeaseAcquirer` empties `staging/spill/`
at every acquisition (3.2 step 4), the stream deletes `sync.json` after the
final segment, the bootstrap job deletes `bootstrap.json` after a chunk's last
part, and an intent's file is deleted after the commit of the transaction that
consumed it or ended the intent. A retry overwrites the same name, so a
process that crashes on every attempt reuses one file: the stream's and the
bootstrap job's bound holds even if no deletion ever runs (B6), and an
intent's file outlives its consuming commit only if a crash comes between the
commit and the deletion, until the next acquisition. Detecting such a crash
loop is PN's (6.4).

### 2.2 Batch ordering and segments (Law 1, Law 7)

A sync response is applied as one or more segments (2.1 `SegmentBudget`), each
one fenced transaction, in this order: head segments, room segments, and the
final segment (the last room segment, or the head when the response has no
rooms). The order is the order of application, not of the bytes: tuwunel
serialises `rooms` before `account_data` and `to_device` (attack
R2-PERFORMANCE-10), so a spilled body is first indexed (2.1, pass 1) and the
head sections are applied before any room. An in-memory body is indexed by its
tape the same way. Four rules make segmentation safe:

- The position changes only in the final segment. Every segment checks that
  the stored token still equals `request.since`; so the position is never ahead
  of any effect (Law 1).
- Every segment is idempotent: to-device re-delivery is filtered by `olm_seen`
  (EI 1.16), every room write is an upsert by natural identity, and the timeline
  merge treats already placed events as evidence (DC 7.3). If the process stops
  after segment k of n (crash, kill, yield, power loss), the next owner
  re-requests from the same `since` and re-applies everything; segments already
  committed change nothing and produce no second notification candidate,
  because candidacy is decided by first placement (PN 1.7.3).
- Law 7 holds per room: everything of a room's delta that the ledger and the
  counts read (timeline, own receipts, redactions, hangups, own membership,
  room account data) is always inside one segment, the room's final part; only
  state events and other users' receipts of an oversized room may precede it
  in state parts (2.1).
- No state is keyed by a response or its trace (attack R2-INTEGRITY-07).
  Catch-up limits (the per-room and per-episode caps, the one catch-up sound)
  live in the ledger's `notify_episode` row, keyed by the request's
  `SyncPositionDigest` (carried by `CommitOrigin.syncBatch`, 2.3): the digest
  of its `since`, or for a skeleton the digest of the continuity epoch it
  starts, so a re-request after a yield or kill, by any owner, continues the
  same episode instead of resetting it, and two skeletons of different
  continuity losses never share one (attacks R3-INTEGRITY-07,
  R3-NOTIFICATIONS-07). Catch-up candidates stay pending until the final segment,
  which ranks the whole response at once over the durable pending rows that
  earlier segments (and an earlier owner's interrupted response of the same
  `since`) wrote with their rooms. Live candidates and rings are presented in
  their own segment, never waiting for the final one; rings always carry their
  own sound and use no catch-up budget. The episode row ends when its response
  is applied and its gap work is done, not in the final segment (PN 1.7.4,
  1.7.5). So a yield, kill or power cut between segments leaves nothing
  orphaned and never resets a limit.

A `SIGTERM` stop waits for the segment in flight, never for the rest of the
response. A yield cancels a request that has received no response byte
(whatever its timeout profile) and finishes a response that is receiving bytes
before it releases (3.3). An oversized room is applied in parts bounded by
events and bytes (2.1), so a transaction never exceeds the 200 ms segment
target by design (attacks R1-P3, R2-PERFORMANCE-01, R2-PERFORMANCE-03,
R3-PERFORMANCE-06).

Order of work:

1. Fence check (3.2), then the position check: the stored token must equal
   `request.since`; otherwise the transaction aborts with
   `StoreFailure.positionMoved`, the response is dropped and the engine
   re-requests from the stored position (2.6).
2. To-device events strictly in server order (`CryptoIngest.applyToDevice`):
   Olm read-modify-write, room keys, withheld notices, verification and secret
   events. Anything needing the network becomes an intent in this transaction;
   processing never awaits the network (C40).
3. Device-list changes, key counts, fallback-key report (`CryptoIngest.applyKeyMetadata`).
4. Account data, push rules first, so this batch's events are evaluated
   against the rules the batch itself delivered.
5. Rooms, each inside `SAVEPOINT room`: state replacement from the declared
   snapshot, timeline append and gap records, receipts, redactions, then
   decryption of the room's encrypted events (pre-decrypted results or
   in-transaction for sessions created in step 2). Call-starting events are
   flagged for priority in the ledger. An oversized room's state parts (2.1)
   are separate transactions before the segment holding its final part.
6. Projections, stage by stage, over the dirty set of steps 2 to 5 of this
   segment (2.3). The notification ledger therefore sees each room's whole
   delta reduced: receipts, redactions, hangups, answers and leaves are already
   applied when it decides.
7. Final segment only: new position. Every segment: `commit_seq + 1`, `COMMIT`.

### 2.3 The commit pipeline

The only way to change any fenced store is `FencedWriter.write`. Inside it,
the only way to mutate is `WriteTransaction`. Mutation methods (declared by
each subsystem as `WriteTransaction` extensions over its own statements) must
state a `StatementEffect` for every statement they execute (there is no
default), which records the scopes they change in the transaction's
`DirtySet`. At the end of the body the writer runs every registered projection
whose inputs intersect the dirty set, in stage order, inside the same
transaction, then commits and publishes. A subsystem cannot commit a change
without the projections that depend on it, because the commit path is not
reachable otherwise; a wrongly declared effect is caught by the projection
audit (BB-A9), which compares incremental results with a rebuild. The body is a
synchronous `@Sendable` closure: nothing inside a transaction can `await`, so
no transaction is ever held across a network request, a lock wait or a call
into another actor, and a transaction captures only `Sendable` values (F15).

```swift
/// Which derived values an input change can invalidate. Closed set; additions via 10.5.
package enum InputKind: Sendable, Hashable, CaseIterable {
    /// Room current-state map (DC).
    case roomState
    /// Own and others' membership, member-list completeness (DC).
    case membership
    /// Timeline order, chunks and gaps (DC).
    case timeline
    /// The user's own read receipts and read markers (DC). Input of counts and the ledger.
    case receipts
    /// Other users' receipts (DC). Read only by presentation; no projection declares it, so a
    /// busy room's receipt traffic never recomputes counts (attack R1-P5).
    case othersReceipts
    /// Redactions applied (DC).
    case redactions
    /// Relation index rows and effective content (derived, DC).
    case relations
    /// Global and room account data other than push rules (DC).
    case accountData
    /// Push rules (DC).
    case pushRules
    /// Outgoing items: commands imported, intent state of room sends (DC, Work).
    case outgoing
    /// Decryption results and the undecryptable index (EI).
    case decryption
    /// Device lists, cross-signing, trust and verification state (EI).
    case trust
    /// Secret storage and backup configuration (EI).
    case keyBackup
    /// Room summaries: name, avatar, preview, activity key (derived, DC).
    case summary
    /// Unread and highlight counts (derived, DC).
    case unreadCounts
    /// Call state (derived, ES).
    case callState
    /// Notification ledger operations (derived, PN).
    case notificationLedger
    /// Room-list order (derived, DC).
    case roomListOrder
    /// Space graph (derived, DC).
    case spaceGraph
    /// Search coverage marks (derived, DC).
    case searchCoverage
    /// Store health records (storage, room health, quarantine).
    case health
    /// What Fabric knows about the account's homeserver (`ServerFacts`, ES 1.2.5); read by the
    /// window's media repository, declared by no projection (CR-W4-9).
    case serverFacts
}

/// The smallest scope a change applies to.
package enum DirtyScope: Sendable, Hashable {
    /// Account-wide.
    case account
    /// One room.
    case room(RoomId)
    /// One event in a room.
    case event(RoomId, EventId)
    /// One thread.
    case thread(RoomId, root: EventId)
    /// One user (device lists, trust).
    case user(UserId)
}

/// Inputs changed inside one transaction; also the published change set.
package struct DirtySet: Sendable, Equatable {
    /// Marks per kind.
    package private(set) var marks: [InputKind: Set<DirtyScope>]
    /// Records a change.
    package mutating func mark(_ kind: InputKind, _ scope: DirtyScope)
    /// Scopes changed for one kind.
    package func scopes(of kind: InputKind) -> Set<DirtyScope>
}

/// Why a transaction runs; projections read it, logs carry it. The origin never decides whether an
/// event can notify: eligibility is first placement after the room's notification horizon, whatever
/// the origin (PN 1.7.3); the origin only supplies classification evidence and focus context.
package enum CommitOrigin: Sendable, Equatable {
    /// One segment of one sync response: whether it is the final segment (`BatchSegment`) and the request's
    /// `SyncPositionDigest` (its `since`, or for a skeleton the continuity epoch it starts), which key the
    /// ledger's catch-up episode (2.2, PN 1.7.5).
    case syncBatch(TraceID, SyncBatchKind, BatchSegment, position: SyncPositionDigest)
    /// One back- or forward-pagination page, `/context` island or `/relations` page.
    case pagination(TraceID, PaginationPurpose)
    /// Commands moved from the inbox into intents.
    case commandImport(TraceID)
    /// A step of an intent, or the record of its remote outcome.
    case intent(IntentID, TraceID)
    /// A chunk of deferred work (re-decryption, indexing, migration job, bootstrap chunk).
    case job(JobName, TraceID)
    /// Ownership acquisition (generation bump).
    case ownership
}

/// Which request of the acknowledging stream a sync response answers (FabricCore; set by the sync engine).
package enum SyncBatchKind: Sendable, Equatable {
    /// A request without `since`.
    case skeleton(SkeletonKind)
    /// A request carrying `since`, with what the engine observed since the previous response.
    case incremental(ObservationWindow)
}

/// Why a skeleton was requested.
package enum SkeletonKind: Sendable, Equatable {
    /// First sync of a new store: establishes notification horizons; nothing notifies.
    case initialLogin
    /// After a continuity loss on an existing store: new latest events notify by their evidence.
    case afterContinuityLoss
}

/// How long the events of a response can have waited at the homeserver before this process received
/// them. Measured on `ContinuousClock` (counts sleep): inside one `SyncEngine` instance, or from the
/// machine receipt stored with `since` (its boot session and the machine's continuous clock since boot,
/// one clock for every process until a reboot; DC 6.3 step 4, CR-W13-4). The window itself is never
/// persisted.
package enum ObservationWindow: Sendable, Equatable {
    /// `since` came from a response this engine instance received, or from one whose stored machine
    /// receipt is of this boot session; `span` is the time from that response's receipt to this
    /// response's receipt, an upper bound on every event's wait.
    case continuous(span: Duration)
    /// No receipt of the response that produced `since` bounds it: another boot session, a receipt
    /// that was never stamped, or one ahead of this response's: no bound.
    case unobserved
}

/// The identity of a sync request's starting point (FabricCore; set by the sync engine): SHA-256 of the
/// `since` it carried, or, for a skeleton (no `since`), SHA-256 of the ASCII string "skeleton" followed by
/// the 8-byte big-endian `sync_position.continuity_epoch` the skeleton starts (DC 6.8). A re-request from
/// the same position after a yield, kill or crash has the same digest, so the ledger continues the same
/// catch-up episode (PN 1.7.5); every continuity loss increments the epoch, so the skeletons of two
/// continuity losses never share an episode (attack R3-INTEGRITY-07).
package struct SyncPositionDigest: Sendable, Hashable {
    /// The 32 digest bytes.
    package let bytes: [UInt8]
}

/// Which part of a segmented response a transaction applies (2.2); `final` is the final-segment flag.
package enum BatchSegment: Sendable, Equatable {
    /// A head or room segment that does not advance the position.
    case partial(index: Int)
    /// The last segment; advances the position.
    case final(index: Int)
}

/// Why a pagination page was fetched (FabricCore; set by DC's pagination controller).
package enum PaginationPurpose: Sendable, Equatable {
    /// Older history the user scrolled towards (before the notification horizon, or in a visible gap).
    case visibleGap(RoomId)
    /// The notification gap fill of a gap recorded after the horizon (DC `sync.notificationGapFill`).
    case notificationGapFill
    /// Exact unread counts (app only).
    case unreadPrefetch
    /// Search coverage back-fill (app only).
    case searchBackfill
    /// A focused view around an event (`/context`, permalinks, server search results).
    case focus
}

/// Ambient values a projection may read besides persisted data (FabricStore).
package struct CommitContext: Sendable, Equatable {
    /// What the app showed, with instants, read at BEGIN (`lastInput` refreshed from `InputIdleSource`);
    /// `.none` in the agent and the host's agent role.
    package let attention: AttentionFacts
    /// The process's continuous clock (`TimeSource.continuousNow`) read at BEGIN; every recency predicate
    /// is evaluated against it.
    package let now: ContinuousClock.Instant
    /// When the response this transaction applies was received.
    package let receivedAt: ContinuousClock.Instant
}

/// Raw attention facts published by the app (FabricCore; FabricUI's `AttentionPublisher` writes them,
/// FabricRuntime carries them). Recency is never published: consumers evaluate it against their own
/// clock reading, so a fact can never go stale because nothing republished it (attack R1-B2). Before it
/// evaluates, each consumer (FabricRuntime at `BEGIN`, the `ReceiptGateDriver` at each evaluation)
/// refreshes `AppAttention.lastInput` to the later of the published instant and
/// `now − InputIdleSource.idleNow()` (PN 1.3.6).
package enum AttentionFacts: Sendable, Equatable {
    /// No app UI in this process.
    case none
    /// The app's window, session, input and timeline facts.
    case app(AppAttention)
}

/// The app's attention facts.
package struct AppAttention: Sendable, Equatable {
    /// App active, main window key, not occluded, not miniaturised.
    package let window: WindowAttention
    /// Login session active and unlocked, and at least one display awake (`SessionAttention.inactive`
    /// covers a locked or switched-away session and every display asleep).
    package let session: SessionAttention
    /// The last user input anywhere in the login session, refreshed by the consumer from
    /// `InputIdleSource` (not only input in a Fabric window).
    package let lastInput: InputHistory
    /// The visible timeline, if any.
    package let timeline: TimelineView
}

/// Last user input in the login session.
package enum InputHistory: Sendable, Equatable {
    /// No input since launch.
    case none
    /// The instant of the last input event.
    case last(ContinuousClock.Instant)
}

/// System-wide time since the last user input in this login session (FabricCore, beside
/// `AttentionFacts`; FabricPlatform's `SystemInputIdle` implements it over `CGEventSource`, which needs no
/// permission; tests drive a double). Read by each attention consumer at evaluation (PN 1.3.6).
package protocol InputIdleSource: Sendable {
    /// Time since the last keyboard, pointer or trackpad input anywhere in the session, read now.
    func idleNow() -> Duration
}

/// What timeline the key window shows.
package enum TimelineView: Sendable, Equatable {
    /// No timeline visible.
    case none
    /// One account's room timeline or thread, with its live-edge state and visible rows.
    case showing(VisibleTimeline)
}

/// A visible timeline (rows at least 50% inside the viewport). `WindowAttention`, `SessionAttention`,
/// `LiveEdgeVisibility`, `VisibleRowFact` and the two predicates over these facts, `isFocused(account:
/// room:thread:at:)` (focus suppression, 5 minutes input recency) and `isSeen(row:at:)` (receipts, 120 s
/// input recency, 1 s dwell), are declared beside them in FabricCore and specified in PN 1.7.9 and 1.11.3.
package struct VisibleTimeline: Sendable, Equatable {
    /// Account, room and thread shown.
    package let account: AccountKey
    /// The room.
    package let room: RoomId
    /// The thread or main timeline.
    package let thread: ThreadSelection
    /// Whether the newest row of the timeline is visible.
    package let liveEdge: LiveEdgeVisibility
    /// Each visible row with the instant it became at least half visible without interruption.
    package let rows: [VisibleRowFact]
}

/// Which timeline of a room.
package enum ThreadSelection: Sendable, Hashable {
    /// The main timeline.
    case main
    /// One thread.
    case thread(root: EventId)
}

/// The only mutation handle. Not copyable, not Sendable: it cannot escape the writer.
package struct WriteTransaction: ~Copyable {
    /// The generation verified at BEGIN.
    package let generation: OwnershipGeneration
    /// Why this transaction runs.
    package let origin: CommitOrigin
    /// Ambient values projections may read (attention facts, the BEGIN instant, the receipt instant).
    package let context: CommitContext
    /// Inputs changed so far.
    package private(set) var dirty: DirtySet
    /// Runs one statement of a schema module, recording the scope it changes.
    package mutating func execute<S: StoreStatement>(
        _ statement: S, _ bindings: S.Bindings, effect: StatementEffect
    ) throws(StoreFailure)
    /// Runs a query; reads see this transaction's own writes.
    package func query<S: StoreQuery>(_ statement: S, _ bindings: S.Bindings) throws(StoreFailure) -> [S.Row]
    /// Isolates one room's work: on a thrown failure, rolls back to the savepoint, discards the dirty marks
    /// recorded inside it, and rethrows.
    package mutating func isolated<Value>(
        _ scope: DirtyScope, _ body: (inout WriteTransaction) throws(StoreFailure) -> Value
    ) throws(StoreFailure) -> Value
}

/// What a statement does to derived values. Every write states it; there is no default.
package enum StatementEffect: Sendable, Equatable {
    /// The statement changes inputs of these kinds at these scopes.
    case changes([InputKind: Set<DirtyScope>])
    /// The statement writes only bookkeeping no projection reads (intent attempts, quarantine).
    case bookkeeping
}

/// A consistent read-only snapshot on a reader connection (any process).
package struct ReadTransaction: ~Copyable {
    /// The store version the snapshot shows.
    package let version: StoreVersion
    /// Runs a query against the snapshot.
    package func query<S: StoreQuery>(_ statement: S, _ bindings: S.Bindings) throws(StoreFailure) -> [S.Row]
}

/// Read-only connections with their own serial executors. Built with the account's `SealingKeyProvider`,
/// so a `ReadTransaction` unseals sealed columns through the same codec as the writer (DC 22, row 22.8).
package struct ReaderPool: Sendable {
    /// Runs body on one snapshot; returns the value with the version it reflects.
    package func read<Value: Sendable>(
        _ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value
    ) async throws(StoreFailure) -> Versioned<Value>
}

/// A store version: generation and commit counter.
package struct StoreVersion: Sendable, Hashable, Comparable {
    /// The ownership generation at the time.
    package let generation: OwnershipGeneration
    /// The commit counter at the time.
    package let commitSeq: CommitSeq
    /// Orders by commit counter, which is monotonic across generations.
    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.commitSeq < rhs.commitSeq }
}

/// A value with the store version it was read at.
package struct Versioned<Value: Sendable>: Sendable {
    /// The value.
    package let value: Value
    /// The version.
    package let version: StoreVersion
}

/// Where a projection runs; a projection reads only primary data and earlier stages.
package enum ProjectionStage: Int, Sendable, Comparable {
    /// Per-event derived data (relations, effective content).
    case perEvent = 1
    /// Per-room aggregates (summary, unread counts, call state).
    case perRoom = 2
    /// Cross-room (notification ledger, room-list order, space graph).
    case crossRoom = 3
    /// Durable marks for deferred work (search indexing).
    case deferredMarks = 4
    /// Orders stages.
    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// A derived value maintained in the same transaction as its inputs (Law 4).
package protocol Projection: Sendable {
    /// Stable name, used in logs and audits.
    static var name: ProjectionName { get }
    /// Pipeline stage.
    static var stage: ProjectionStage { get }
    /// Inputs that invalidate it.
    static var inputs: Set<InputKind> { get }
    /// The derived kind it writes, so later stages and subscribers see it.
    static var output: InputKind { get }
    /// Recomputes for the dirty scopes; O(changed rows), never O(account).
    func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure)
    /// Recomputes a scope from primary data only (repair and the projection audit, 11).
    func rebuild(_ scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure)
}

/// The fenced single writer of one store in one process.
package actor FencedWriter {
    /// Created only by consuming a lease (3.2).
    package init(store: StoreLocation, lease: consuming OwnershipLease, registry: ProjectionRegistry,
                 sealing: any SealingKeyProvider, feed: ChangeFeed) throws(StoreFailure)
    /// BEGIN IMMEDIATE, fence check, body, projections by stage, commit_seq + 1, COMMIT, publish.
    /// Any thrown failure rolls the whole transaction back. `flush` lowers one commit's durability, never raises
    /// it (2.4, CR-W13-175).
    package func write<Value: Sendable>(
        _ origin: CommitOrigin, context: CommitContext, flush: CommitFlush = .durable,
        _ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value
    ) throws(StoreFailure) -> Committed<Value>
}

/// How one commit reaches the disk (2.4): as the file's durability promises, or with no sync of its own.
package enum CommitFlush: Sendable, Hashable {
    /// The file's own: a power-safe file's commit syncs its log in full.
    case durable
    /// `synchronous=NORMAL` for this transaction: power-safe once a later commit synced the log.
    case deferred
}

/// A value together with the record of the commit that produced it.
package struct Committed<Value: Sendable>: Sendable {
    /// The body's result.
    package let value: Value
    /// The commit.
    package let record: CommitRecord
}

/// What one commit changed; the unit of the change feed.
package struct CommitRecord: Sendable, Equatable {
    /// Store-wide commit counter after this commit; monotonic across generations.
    package let commitSeq: CommitSeq
    /// The generation that wrote it.
    package let generation: OwnershipGeneration
    /// Why it ran.
    package let origin: CommitOrigin
    /// Every input and derived kind it changed, by scope.
    package let changes: DirtySet
}
```

Projection registration and rules:

| Projection | Owner | Stage | Inputs | Output |
|------------|-------|-------|--------|--------|
| `RelationsIndex` (edits, reactions, threads, effective content) | DC | perEvent | timeline, decryption, redactions, outgoing | relations |
| `RoomSummary` (name, avatar, latest displayable event, activity key, encryption state, send-queue state) | DC | perRoom | roomState, membership, timeline, decryption, relations, redactions, outgoing, accountData | summary |
| `UnreadCounts` (local push evaluation, lower bounds across gaps) | DC | perRoom | timeline, decryption, receipts, pushRules, membership, redactions, relations | unreadCounts |
| `CallState` | ES | perRoom | timeline, decryption, redactions, membership, roomState | callState |
| `NotificationLedger` | PN | crossRoom | timeline, decryption, receipts, redactions, pushRules, membership, callState, summary, unreadCounts, trust, outgoing | notificationLedger |
| `NotificationAlertSources` (verification and not-sent alerts, registered after `NotificationLedger`; CR-W8-4) | PN | crossRoom | trust, outgoing | notificationLedger |
| `RoomListOrder` | DC | crossRoom | summary, unreadCounts, membership | roomListOrder |
| `SpaceGraph` | DC | crossRoom | roomState, accountData, summary | spaceGraph |
| `SearchIndex` | DC | deferredMarks | timeline, decryption, relations, redactions, summary, membership | searchCoverage |

- Decryption results and the undecryptable index are primary data, written by
  `CryptoIngest` during the batch (2.2 steps 2 and 5) and by re-decryption jobs,
  which mark `decryption`. Everything that shows decrypted content declares
  `decryption` as an input, so a late key updates every surface (summary,
  counts, ledger, search) in the transaction that decrypted the waiting
  events (C87). The inline re-decryption budget is per transaction, not per
  key: a transaction decrypts at most 200 waiting events in total across all
  the keys it imports (notification-relevant events first, EI's
  `NotificationRelevance`), and everything beyond becomes `redecrypt_mark`
  work for the re-decryption job's chunks (attack R2-PERFORMANCE-11: 400
  forwarded keys in one head segment would otherwise mean 80,000 inline
  decryptions).
- A projection writes only its own tables and reads primary data plus outputs
  of strictly earlier stages; projections of one stage never read each other.
  Marking an input whose consumers sit at or before the current stage throws
  `StoreFailure.projectionOrder` (a Fabric bug, logged at `fault`).
- A projection's `apply` is bounded by its dirty scopes and is incremental: it
  applies the delta of its inputs (for example, counts add newly placed events
  after the read position and subtract events a moved own receipt covers). It is
  never "rebuild the room" (attack R1-P5): `rebuild` is reserved for the audit and
  for repair. Work that cannot be bounded (indexing a back-filled history,
  re-decrypting thousands of events, recounting after a push-rule change) is a
  deferred projection: its `apply` writes durable work marks and sets an
  uncertainty flag on the affected rows, and a deferred job (4.1) drains the
  marks in transactions under 50 ms.
- `SearchIndex` may index inline within a per-transaction cap (64 events,
  10 ms); the rest are marks (DC 14.4).
- Every projection implements `rebuild(scope)` (writes, inside a transaction)
  and `digest(scope, snapshot)` (pure, over a reader snapshot). The projection
  audit compares the digest of a rebuild computed off the writer with the digest
  of the stored rows; only a mismatch writes, through `rebuild` in chunks of at
  most 50 ms with a `room_epoch` check (attack R1-P6). Test BB-A9 runs the audit after
  every integration scenario; in production it runs in the app when idle
  (`appOnly`), never in the agent. Per-room repair (DC 6.9) uses `rebuild`,
  which is how "clear cache and reload" is replaced by a local, scoped
  recomputation (C23).
- The ledger's decision journal (candidate existence and placement, arrival
  class, focus suppression, grace and ring outcomes) is recorded when it
  happens and is kept as recorded by `rebuild`; the audit compares the derived
  layer and checks the consistency of the presented rows (PN 1.7.11).

### 2.4 Durability

Durability is a fixed property of each database file, chosen when the file is
opened from its kind (neither pragma can be raised for a transaction already in
progress, F4, so no transaction can decide mid-way to be power-safe). One
commit may lower it, never raise it: `FencedWriter.write(_:context:flush:_:)`
with `CommitFlush.deferred` sets `synchronous=NORMAL` before its `BEGIN` and
the file's level again after its `COMMIT`, so the commit makes no sync of its
own and survives power loss once a later commit synced the log or a
checkpoint copied it; a power cut before then loses it whole, never a part of
it and never an earlier commit. SQLite still syncs the header of a log it
restarts after a checkpoint copied every frame. Only a commit whose loss its
owner recovers by itself may defer: the reconciler's record of a pass, whose
adds a lost record leaves in the delivered list (PN 1.8.3, 1.8.4; CR-W13-175).

```swift
/// How a database's commits survive failures (FabricStore; fixed per `StoreFileKind`).
package enum StoreDurability: Sendable, Equatable {
    /// WAL, `synchronous=FULL`, `fullfsync=1`, `checkpoint_fullfsync=1`: a commit survives power loss.
    case powerSafe
    /// WAL, `synchronous=NORMAL`, `fullfsync=0`, `checkpoint_fullfsync=1`: a commit survives a process
    /// crash or kill; the last commits may be lost on power loss, never corrupted, because every
    /// checkpoint flushes the database pages with `F_FULLFSYNC` before the WAL can restart (F3).
    case crashSafe
}

/// What happens when a database file is found corrupt (FabricStore; fixed per `StoreFileKind`, 5.2).
package enum CorruptionPolicy: Sendable, Equatable {
    /// User data, crypto state or commands: read-only salvage, never replaced (5.2, 5.4).
    case salvageReadOnly
    /// Bookkeeping or UI state that holds no crypto state and that its owner can rebuild from the account
    /// store and the OS: the damaged file is renamed aside (`<name>.corrupt-<n>`, kept, never deleted
    /// automatically) and a new empty file is created, then the owning subsystem's recovery runs (PN, ES).
    case recreate
}
```

| Database | Durability | Corruption | Why |
|----------|-----------|------------|-----|
| `store.sqlite` (account store) | `powerSafe` | `salvageReadOnly` | Holds Olm/Megolm successors, the acknowledging position, credentials and the notification ledger, and the presented notification rows the owner's reconciler converges on (PN 1.8); every transaction before an irrevocable external effect (acknowledging to-device by the next `since`, releasing ciphertext, publishing keys) must survive power loss. |
| `inbox.sqlite` | `powerSafe` | `salvageReadOnly` | A command must survive power loss once the composer has been cleared (C32). The echo never waits for this commit (4.2), so its cost is invisible. |
| `registry.sqlite` | `powerSafe` | `salvageReadOnly` | Logout journal and retirement stages (EI 1.8). |
| `agent.sqlite`, `ui.sqlite` | `crashSafe` | `recreate` | Status rows, transient `activation_request` rows (`agent.sqlite`, PN 1.8.7) and UI state (drafts written at most every 2 s); losing the last second on power loss is acceptable; both are rebuilt by their writer (PN 1.10.2, ES 1.8.14). |

The sync batch transaction already pays one power-safe commit per segment;
the ledger's decisions ride in it, so a notification costs no additional
power-safe flush, and the reconciler records up to 64 adds in one commit per
pass, after the adds, with a deferred flush, so a slow disk never holds the
owner's writer for a sync of the record's (PN 1.8.3, 1.8.4; BB-A23). Every transaction that precedes an
irrevocable external effect is power-safe by construction because it is in
`store.sqlite`. `checkpoint_fullfsync=1` on crash-safe files costs one full
flush per checkpoint (at most one per 4,000 WAL pages, DC 2.1), never per
commit, so the commits of `agent.sqlite` and `ui.sqlite` stay cheap (BB-A23;
attack R2-INTEGRITY-05).

### 2.5 The change feed

- In the process that owns a store, `FencedWriter` publishes each
  `CommitRecord` to that store's `ChangeFeed`.
- In a process that only reads the store, a `CrossProcessCommitWatcher`
  publishes a coarse record (`changes` = every kind at `.account` scope) when
  `store_meta.commit_seq` advances. It reads on every
  `ProcessSignals.storeCommitted(account)` wakeup (`DistributedNotificationCenter`,
  F13), on activation, on wake, on role change, and every 5 minutes as a safety
  net (no sub-minute idle timers, Law 20 budget).
- Subscribers get a `ChangeSubscription`: a `Mutex`-guarded pending list plus a
  `bufferingNewest(1)` wakeup stream (F15). Consumers drain everything at once
  and coalesce, so a burst of 300 commits during catch-up produces one UI
  application per frame (Law 21). The wakeup stream is a `TrackedStream` (3.7):
  a subscriber parked on it is idle for a manual clock, and a publish counts it
  busy before it runs (CR-W13-38). `subscribed(atLeast:)` waits until that many
  subscriptions are live, so a test publishes only once the code under test
  listens.
- A subscriber that only needs to know that a commit it waits for came holds a
  `CommitLatch` (`latch(setBy:)`, CR-W13-138): one flag, set by the first
  record its test accepts, and one wakeup, never the records, so a watch held
  across any number of commits nobody drains keeps a constant amount (a send's
  share wait, DC 12.4). `cancel()` leaves the feed while a wait still holds it,
  which ends that wait. `heldRecordCount` sums the records the live
  subscriptions hold undrained, so tests count what a held watch keeps after N
  commits.
- There is no persisted change log, and no consumer in the design keeps a
  cursor over another file: a consumer of derived rows (the owner's
  presentation reconciler) converges on rows in the same store, read in a
  snapshot (3.6).
- The owner posts `storeCommitted` at most once per 100 ms per account
  (trailing edge). A lost wakeup costs latency, never correctness. The poster
  subscribes when it is made, so a commit made before its loop starts is
  posted too (CR-W13-38).
- `ProcessSignals.incoming()` hands out a `TrackedStream`; implementations fan
  out through FabricStore's `TrackedFanOut`, which the intent engine's
  `WorkConditions.events()` also uses (CR-W13-38).
- A subscription receives only the signals posted after `incoming()`, so a
  consumer subscribes before it reads what they announce. The process runtime
  subscribes its signals and, under a `LoopbackSignals`, the platform's when
  its run starts, before it first reads the registry; its helpers read those
  streams. A sign-in that commits after the first read of the account set and
  posts `accountsChanged` before the helpers ran is then still heard, and its
  account gets an ownership loop at once rather than at the next safety pass
  (CR-W13-146). The agent role does the same for its lifecycle: `AgentMain`
  subscribes this process's signals and the platform's (`StandingSignals`)
  right after composition, and `AgentTasks.run` starts the lifecycle, whose
  first read of the standing comes after them. An agent serving with no
  account that reads its standing before a sign-in commits then still hears
  the sign-in. With background delivery on it starts a runtime; with delivery
  off and agent access on its standing moves from `serving(.noAccounts)` to
  `serving(.onDemand)`, and no runtime runs until agent work demands the
  account (CR-W13-146 item 4).

```swift
/// Delivery of commit records to in-process subscribers, from the writer or the watcher.
package final class ChangeFeed: Sendable {
    /// Publishes one record to every subscriber.
    package func publish(_ record: CommitRecord)
    /// Registers a subscriber; it owns the returned subscription and cancels it in deinit.
    package func subscribe(_ interest: Set<InputKind>) -> ChangeSubscription
    /// Returns once at least `count` subscriptions are live, `cancelled` when the caller is cancelled first (CR-W13-38).
    package func subscribed(atLeast count: Int) async -> ActivityWaitEnd
    /// Registers a latch set by the first later record `sets` accepts; it keeps no record (CR-W13-138).
    package func latch(setBy sets: @escaping @Sendable (CommitRecord) -> Bool) -> CommitLatch
    /// The records the live subscriptions hold undrained, summed (tests and diagnostics, CR-W13-138).
    package var heldRecordCount: Int { get }
}

/// One subscriber's coalescing mailbox.
package final class ChangeSubscription: Sendable {
    /// At most one buffered wakeup; waiting for one is a tracked wait (3.7, CR-W13-38).
    package let wakeups: TrackedStream<Void>
    /// Takes every pending record.
    package func drain() -> [CommitRecord]
}

/// A subscriber that keeps only whether a commit it waits for came (CR-W13-138).
package final class CommitLatch: Sendable {
    /// One wakeup once it is set; a tracked wait (3.7); it ends when the latch leaves the feed.
    package let wakeups: TrackedStream<Void>
    /// Whether a record its test accepted was published since it was registered.
    package var isSet: Bool { get }
    /// Leaves the feed now and ends the wakeups, as its release does.
    package func cancel()
}

/// Payload-free wakeups between Fabric processes (declared in FabricStore, implemented in
/// FabricPlatform over `DistributedNotificationCenter`, wired by FabricRuntime). Data never
/// travels in a signal; receivers read the stores.
package protocol ProcessSignals: Sendable {
    /// Posts a signal to every Fabric process of this user.
    func post(_ signal: ProcessSignal)
    /// Signals posted by other processes; waiting for one is a tracked wait (3.7, CR-W13-38).
    func incoming() -> TrackedStream<ProcessSignal>
}

/// The closed set of wakeups (additions through 10.5).
package enum ProcessSignal: Sendable, Hashable {
    /// An account store committed (coalesced to one per 100 ms).
    case storeCommitted(AccountKey)
    /// A command was written to an account's inbox.
    case commandsSubmitted(AccountKey)
    /// The app asks the owner of an account to yield (3.3).
    case yieldRequested(AccountKey)
    /// An owner released an account's lock.
    case ownershipReleased(AccountKey)
    /// The registry changed (login, logout stage).
    case accountsChanged
    /// The agent's registration, authorisation or health changed (PN).
    case agentStatusChanged
    /// The headless role wrote an `activation_request` row in `agent.sqlite` (PN 1.8.7).
    case activationRequested
    /// The app asks the agent to perform one interactive sealing-key read while the user is present (EI 1.6).
    case sealingAccessRequested(AccountKey)
    /// The app asks the agent to write its log entries for an export (PN 1.14).
    case logExportRequested
}
```

The set is append-only once implemented: an older process ignores a case it
does not know (decoded as `unknown`), so a newer app never breaks an older
agent. The round-two revision removed, before implementation, the four cases
that existed only to coordinate two bundles or a separate poster
(`posterHandoffRequested` and `posterCommitted`: the account's owner is its
only poster and there is no poster store, 3.6; `agentAuthorizationRequested`:
both roles share the permission the user grants the app; and
`agentReplacementRequested`: both roles share one delivered list, so no sweep
of another bundle's notifications exists, F23).

### 2.6 The one acknowledging stream

- Fabric acknowledges the device's sync streams through exactly one position:
  the classic `/v3/sync` `since` token, stored in one row of the account store
  as `SyncToken` (tagged with `SyncProtocol.classicV3`, so no other protocol's
  token can be passed in). Sliding sync (MSC4186, not part of v1.19) is never
  used for the acknowledging stream.
- An acknowledging request is a `/sync` that carries `since`. At most one is in
  flight per account across all processes (only the owner's `SyncEngine`, which
  exists only from a `FencedWriter`, issues it). A `/sync` without `since`
  acknowledges nothing (DC D1) and is issued only by the owner, for the skeleton
  of a new stream and for bootstrap chunks (DC 6.5).
- The sync engine reads `since` from the store for every request and never
  keeps it in memory across commits. The next request is issued only after the
  previous response's final segment committed, and every commit of the account
  store is power-safe (2.4). The server deletes to-device messages only when it
  sees the next `since` (F18), so acknowledgement follows durable processing by
  construction.
- The position changes only in the final segment of a response (2.2), inside
  the fenced transaction. A cancelled long poll acknowledges nothing.
- Both processes use the same filter definition except that the agent's
  excludes `m.presence` and `m.typing`, which are ephemeral and never needed
  later, and each role sends its own `set_presence` (`offline` for the agent,
  so an always-running agent never makes the user look online). Every other
  event type, all state, account data, receipts, to-device events, device lists
  and key counts reach whichever process owns sync, so passing the shared
  position between processes never skips data the other needs. Incremental
  requests use `lazy_load_members: false` in both roles, so state deltas carry
  every membership change, also across limited timelines, and member coverage
  survives gaps (DC 6.7, attack R1-P10); only the skeleton and bootstrap chunks
  lazy-load members. Two consequences are designed, not left to chance: a
  join can deliver a room's complete member list in one response, which is
  applied in bounded state parts (2.1); and in a room whose member list was
  never complete, a sender whose member event the store lacks is resolved on
  demand from the server (DC 9.3, attack R2-PERFORMANCE-02), because an
  incremental response never re-sends an unchanged member event. Volume
  parameters are identical in both roles, so the agent produces no extra gaps.
- Store creation (login) and the first sync are app-only. A store is created as
  `creating`, renamed into place as `awaitingFirstSync`, and becomes
  `initialized` in the skeleton's final segment (DC 22, row 22.5); the agent acquires
  ownership only of stores whose `store_meta.lifecycle` is `initialized`.

### 2.7 Fault isolation inside one transaction

| Unit | Mechanism | Result |
|------|-----------|--------|
| JSON document | Only broken grammar fails the document (8.1). | Engine retries with backoff; after 5 identical failures it reports `SyncHealth.unreadableResponses` and keeps retrying at the maintenance cap. |
| Item (event, state event, account-data entry, receipt, to-device event) | Per-item decode into `Decoded<T>` (8.2). | A malformed item is stored inert with its raw bytes and renders as unsupported; it never throws. |
| Room | `txn.isolated(.room(id))` savepoint around steps 5 and the room's projections. | On a thrown `StoreFailure` other than `fenced`, `diskFull`, `io`, `corrupt`: roll back to the savepoint (with its dirty marks). Then apply the delta's residue, the parts the server never sends again (own receipts, room account data including `m.fully_read`, invite or knock stripped state), through their normal paths in a second `txn.isolated(.room(id))` savepoint: a receipt naming an event that is not placed keeps that event and resolves when the event is placed (DC 11.1), so the events read elsewhere are known to be read before any of them is placed (attack R3-INTEGRITY-03). Only if that savepoint throws too is the latest value per key of the residue upserted into `quarantine_item`. Then, in the outer transaction, treat the room's delta as a batch whose timeline was not delivered at all: seal the room's live end and insert a gap at it with cause `quarantined` (when a gap already ends the main sequence, that gap keeps its ID and takes the new tokens instead, DC 7.3), backward token = the response's `next_batch` (valid as `from` for `dir=b`, DC D19), never the batch's `prev_batch`, which points before the timeline that was not placed, and forward token = `since` when the live end was continuous (DC 6.9, 7.3). The gap therefore covers every event of the delta, also when its fill runs before any later batch for the room (attack R3-INTEGRITY-01). Upsert the room's `quarantine` row; mark room health `degraded(reason)`, enqueue a `repairRoom` intent (DC), and let the ledger record one `quarantinedActivity` alert for the room (PN 1.7.3); continue. The batch commits and the position advances. Nothing received is lost: the timeline events stay on the server behind the gap, which the next batch can never close over (the live end is sealed) and which the ledger's notification gap fill and any pagination fetch in server order, placing each event once at its true position with the residue's receipts already stored and resolved in the placing transaction, so read events are suppressed and unread ones are evaluated exactly once (attacks R1-B14, R2-INTEGRITY-02); repair replays any `quarantine_item` rows through the normal paths, recomputes the room and deletes its quarantine rows only when it succeeds. |
| Transaction | `fenced`, `diskFull`, `io`, `corrupt` propagate out of every savepoint. | The whole transaction rolls back; policy per 5.2. |

---

## 3. Ownership: one fenced writer across the app and the agent

### 3.1 Files and their writer roles

Root: `~/Library/Application Support/Fabric/` for the release channel and
`~/Library/Application Support/Fabric Dev/` for the development channel
(`FabricPaths(root:)`, PN 1.2.1; tests pass a temporary root). `accounts/` is
marked `isExcludedFromBackup`. Nothing except re-downloadable media lives in
`Caches`.

| Path | Class | Writer | Readers | Durability (2.4) | Correctness guard |
|------|-------|--------|---------|------------------|-------------------|
| `accounts/<AccountKey>/store.sqlite` (+ `-wal`, `-shm`) | fenced single-writer | the account owner (holder of `owner.lock`) | any Fabric process, `query_only=1` | powerSafe | `ownership.generation` checked in every transaction |
| `accounts/<AccountKey>/owner.lock` | role lock | | | | `flock`; holder record (pid, role, build, instance id) for diagnostics and escalation |
| `accounts/<AccountKey>/inbox.sqlite` | multi-writer append | any Fabric process inserts; the owner deletes imported rows | owner, UI (pending echoes) | powerSafe | `command_id` primary key plus the account store's `imported_command` tombstone (4.2); version rule of 3.8 |
| `accounts/<AccountKey>/staging/` | write-once files | command producers (prepared media staged only as `AttachmentCipher` ciphertext under random names, ES 1.5.7: no plaintext of an outgoing file is ever written); owner (`staging/spill/`: large response bodies under one fixed name per concurrent reader, process scratch that no committed row depends on, 2.1) | owner | n/a | atomic rename; `staging/spill/` emptied by `LeaseAcquirer` at every acquisition (3.2 step 4), which is safe because every reader of a spill file refetches when it is missing (2.1); staged media no live send, room photo or hold refers to deleted by the owner's `StagedMediaSweep` (20-data-core 12.5) |
| `app.lock`, `agent.lock` | role locks | | | | `flock` |
| `agent.sqlite` | single-writer | the agent singleton (holder of `agent.lock`) | app | crashSafe | `agent.lock`; version rule of 3.8; agent access's tables (`access_operation`, `access_step`, `access_request` with one MAC per registered account, `access_quota`, `access_activity` with its sealed details, `access_control_applied`; AA 4.3, 11, 12.1; CR-W12-51, CR-W12-108) are the agent's too, and no row holds a local instant (Law 14): quota days and activity times are on the account's homeserver clock |
| `registry.sqlite` | multi-writer, compare-and-set | app (login, preferences, logout start with a removed guest's `pending_guest_leave` rows, a guest's `access` change to `member` and the upgrade's other registry transitions, among them the one compare-and-set that makes a row that `replaces` a guest `active` and retires that guest when it is still an ownable guest, and `CreationRecovery`'s finish or undo of every row an earlier process left `creating`, at each app launch before any acquisition, and of a creation that failed in the same session (never one still running), read from the creation transaction's own row and never applied to a store that cannot be read, EI 1.8, 1.9, 1.36); agent (only the transitions of EI 1.8: logout journal steps after `stoppingOwners`, `active → softLoggedOut` and `active → retired(reason)` from its own custody or refresh verdicts, where a rejection during a guest's upgrade is `softLoggedOut(.upgradeInterrupted)`) | all | powerSafe | per-row transitions guarded by `WHERE stage_seq = expected`; version rule of 3.8 (a guest's logout steps are stored under their own stage codes, which older builds decode as unknown and never advance, EI 1.11); PN's `device_preference` table (background delivery, registration stamp) lives here; agent access's module `agent_access` (`access_module`, `access_client`, `access_grant`, `access_control`, `access_control_mac`) is written by the app's `AccessGrantWriter` alone, every write of a client, a grant or a control request moving `access_module.generation` by compare-and-set, each grant body sealed under its account's sealing key with its client, account and generation bound, and each account's grant set anchored in the Keychain item `agent-access.grant-anchor` (staged as `next`, rows written, promoted to `current`; AA 4.3, CR-W12-51, CR-W12-108) |
| `ui.sqlite` | single-writer | the running app (holder of `app.lock`) | app | crashSafe | `app.lock`; a damaged file is renamed aside, never deleted (ES 1.8.14) |
| `~/Library/Caches/Fabric/<AccountKey>/` | account cache directory | the account owner, under its lease, at every acquisition when missing (`FileLeaseAcquirer`); the logout wipe removes it (EI 1.11) | app | n/a | made only under the lease, so never again after the wipe (below) |
| `~/Library/Caches/Fabric/<AccountKey>/media/` | content-addressed cache | the app's media repository | app | n/a | atomic rename; never needed for correctness; made inside the account cache directory, never with it |

Only the store's creation makes `accounts/<AccountKey>/` (with
`staging/spill/`, `AccountStoreFile`). Two things remove it: the logout
journal's wipe, by moving it to its tombstone (EI 1.11), and `CreationRecovery`'s
undo of a creation that never committed (EI 1.9). Nothing else creates it, in
any role. `owner.lock` is created only in a directory that exists (3.2).
Opening `inbox.sqlite` fails `io(code: 14)` when the directory is missing
(`StoreFileKind.folder` is `accountDirectory` for the account store and the
inbox). Every folder inside it (`staging/`, `staging/spill/`,
`staging/profile-photo/`) is an `AccountFolder` (FabricCore), whose `create`
makes the missing levels one at a time, each without its parent, and fails
`accountDirectoryMissing` once the directory left, even when the wipe lands
between two levels. The writers outside the owner use it (the composer's
`MediaPreparer`, Settings' `ProfilePhotoStaging`), and so do the owner's (the
bootstrap and state snapshot spill files, history bundles). A `/sync` body's
spill goes through the `AccountFolder` its `SpillPlan` carries (FabricNet), and
a download's file goes into a folder its caller made: the response collector
creates no folder of its own. Lint L30 refuses, in the production targets, every
other folder creation (`createDirectory`, whatever its
`withIntermediateDirectories:`, and `mkdir`) outside the functions
`scripts/allow/L30.txt` lists: `AccountFolder.create`, the store's creation,
and the functions that create folders outside the account directories (1.7). A
process that comes late (a response, a staged picture, a prepared file or a
wipe lease after another process's wipe) therefore never brings a retired
account directory back (CR-W13-71).

The account's cache directory `<caches>/<AccountKey>/` follows the same rule.
Only the owner makes it, after the generation bump of every acquisition when it
is missing (the first acquisition after the store's creation, or one after the
user or the system emptied the caches), so it is made under the lease that the
logout wipe takes before it retires the account directory, and no acquisition
succeeds once that directory is gone. The media cache (`DiskMediaCache`, ES
1.5.3) makes `media/` and its import folder `media/tmp/` as `AccountFolder`s of
that directory (`AccountPaths.mediaFolder`), and fails a write as storage `io`
with nothing made when the directory is missing. The wipe moves the directory
to `<caches>/.wipe-<AccountKey>` in one rename before deleting it (EI 1.11), so
a fetch still running in a window after a logout never leaves the account's
media or `media-index.sqlite` on disk (CR-W13-116).

`AccountKey` is the first 32 hex digits of SHA-256(user ID, 0x00, device ID).
A new device login is a new key and a new directory; a store is bound to one
(user, device) forever (Law 10, implemented by EI).

### 3.2 Ownership lock and fencing generation

```swift
/// Which process kind holds a lock or lease (holder records, `ownership.holder_role`). Never parsed from
/// process arguments: the bundled executable's role is `LaunchRole` (1.4.1).
package enum ProcessRole: String, Sendable, Hashable {
    /// The Fabric app.
    case app
    /// The background agent.
    case agent
    /// The headless test host.
    case host
}

/// Proof that this process owns one fenced store. Not copyable; consumed by `FencedWriter`.
/// Releasing it (deinit of the writer) closes the descriptor, which releases the `flock`.
package struct OwnershipLease: ~Copyable, Sendable {
    /// The store it covers.
    package let store: StoreLocation
    /// The generation this acquisition wrote.
    package let generation: OwnershipGeneration
    /// The process role that holds it.
    package let role: ProcessRole
}

/// Acquires leases; blocking waits run on a dedicated thread, never the cooperative pool.
package protocol LeaseAcquirer: Sendable {
    /// Waits for the lock, then bumps the generation in a power-safe transaction.
    func acquire(_ store: StoreLocation, as role: ProcessRole, wait: LockWait)
        async throws(OwnershipFailure) -> OwnershipLease
}

/// How long to wait for the kernel lock.
package enum LockWait: Sendable, Equatable {
    /// Fail at once if held.
    case immediate
    /// Block until released.
    case untilReleased
}

/// Why a lease could not be acquired.
package enum OwnershipFailure: Error, Sendable, Equatable {
    /// Another process holds the lock.
    case heldBy(HolderRecord)
    /// The store's schema is newer than this build; never written.
    case schemaTooNew(SchemaVersion)
    /// The store is not initialised (agent only).
    case storeNotInitialized
    /// The account directory is not at its path (the logout journal's wipe
    /// moved it away, EI 1.11); nothing was created, held or written.
    case accountDirectoryMissing
    /// The store could not be opened.
    case store(StoreFailure)
}
```

Acquisition, in order (DC implements in FabricStore; PN decides when):

1. Open `owner.lock` with `FileHandle(forUpdatingAtPath:)` and `flock(fd,
   LOCK_EX)` (or `LOCK_EX | LOCK_NB`). `flock` takes integers only, so no
   `unsafe` is needed. The lock file is created when missing, its folder
   never: `accounts/<AccountKey>/` exists from the store's creation until the
   logout journal's wipe moves it to its tombstone under this lock (EI 1.11),
   and an acquisition must not bring a retired directory back. A missing
   directory fails `accountDirectoryMissing`, both when the file is opened and
   once the lock is held (a wait for the wipe's lock ends on the tombstone's
   file, which is unlocked and closed again at once) (CR-W13-71).
2. Write the holder record into the lock file.
3. Open the writer connection and read `schema_module` without writing. If any
   module is newer than this build, or its `min_reader_build` is above this
   build, close the connection, release the lock and fail `schemaTooNew`:
   nothing was written.
4. `BEGIN IMMEDIATE; UPDATE ownership SET generation = generation + 1,
   holder_role = ?, holder_pid = ?, holder_build = ?,
   acquired_commit = (SELECT commit_seq FROM store_meta); COMMIT` (durable
   against power loss, 2.4). Read back the new generation. Then delete every
   file under `staging/spill/` (2.1): an earlier owner can no longer write
   (it released the lock, or it is fenced from here on), and no committed row
   depends on a spill file.
5. Return the `OwnershipLease`. The caller consumes it into a `FencedWriter`,
   runs pending migrations of older modules through that writer (each a fenced
   transaction, 3.8), and only then builds the owner-only components (3.4) from
   the store.

Every write transaction begins with `BEGIN IMMEDIATE` and `SELECT generation
FROM ownership WHERE id = 1`. A value different from the writer's generation
rolls back and throws `StoreFailure.fenced`; the writer enters a permanent
`revoked` state in which every later `write` throws `fenced` without touching
the database, and the runtime tears down every owner-only component for that
account (3.5). Because the check runs while holding SQLite's write lock, no
stale writer can commit after a newer generation committed, even when the
kernel lock was bypassed (F2): the lock file deleted, two roots aliasing one
store, a bug that keeps a writer alive after release.

```sql
-- FabricStore core module (account store).
CREATE TABLE store_meta (
  id            INTEGER PRIMARY KEY CHECK (id = 1),
  store_id      BLOB    NOT NULL,             -- 16 random bytes, fixed at creation
  commit_seq    INTEGER NOT NULL,             -- +1 in every write transaction
  lifecycle     INTEGER NOT NULL              -- StoreLifecycle: 1 creating, 2 awaitingFirstSync, 3 initialized, 4 retired
) STRICT;

CREATE TABLE ownership (
  id               INTEGER PRIMARY KEY CHECK (id = 1),
  generation       INTEGER NOT NULL,          -- fencing token
  holder_role      TEXT    NOT NULL,          -- ProcessRole raw value
  holder_pid       INTEGER NOT NULL,
  holder_build     INTEGER NOT NULL,
  acquired_commit  INTEGER NOT NULL
) STRICT;

CREATE TABLE schema_module (                -- present in every Fabric database (3.8)
  module            TEXT    PRIMARY KEY,      -- SchemaModuleID: core, work, sync, e2ee, notify, search, voip, account, edge, ...
  version           INTEGER NOT NULL,
  min_reader_build  INTEGER NOT NULL,         -- builds below this must not read the module's tables
  min_writer_build  INTEGER NOT NULL          -- builds below this must not write them (multi-writer databases, 3.8)
) STRICT, WITHOUT ROWID;

CREATE TABLE quarantine (                   -- one row per quarantined scope (2.7)
  scope          TEXT    PRIMARY KEY,         -- DirtyScope encoding, e.g. room:!id
  first_commit   INTEGER NOT NULL,            -- commit of the first quarantined delta since the last repair
  last_commit    INTEGER NOT NULL,
  deltas         INTEGER NOT NULL,            -- quarantined deltas since the last successful repair
  failure        TEXT    NOT NULL,            -- StoreFailure case name of the first failure
  first_raw      BLOB    NOT NULL             -- the first failing delta as received, for diagnosis (sealed when
                                              -- encrypted-room content); later deltas are not kept: the server holds
                                              -- their timeline behind the quarantine gap
) STRICT, WITHOUT ROWID;

CREATE TABLE quarantine_item (              -- latest value per key of what the server does not send again, only
                                            -- when applying it in its own savepoint failed too (2.7)
  scope          TEXT    NOT NULL,
  item_key       TEXT    NOT NULL,            -- owner-defined key (DC 6.9): own receipt per type and thread,
                                              -- room account data per type, stripped state
  raw            BLOB    NOT NULL,            -- sealed when encrypted-room content
  commit_seq     INTEGER NOT NULL,
  PRIMARY KEY (scope, item_key)
) STRICT, WITHOUT ROWID;
```

Quarantine is bounded by keys, not by time or deltas: a room that faults on
every batch keeps one `quarantine` row and at most one `quarantine_item` per
key, so no cap ever has to delete what a repair still needs; rows are deleted
only by that room's successful repair or by forgetting the room.

### 3.3 Roles and handover

Priority: the app owns every account while it runs and is able to; the agent
owns an account only while no app instance holds `app.lock`.

```swift
/// One account's ownership state in one process (published, logged at notice).
package enum OwnershipState: Sendable, Equatable {
    /// Not owner; reading only. The reason says why.
    case observing(ObservingReason)
    /// Waiting for the kernel lock.
    case acquiring
    /// Owner with this generation.
    case owning(OwnershipGeneration)
    /// Finishing the in-flight transaction before releasing.
    case yielding(YieldReason)
}

/// Why a process is not the owner.
package enum ObservingReason: Sendable, Equatable {
    /// The other role has priority (agent while the app runs).
    case lowerPriority
    /// Another process holds the lock and has been asked to yield.
    case waitingForYield
    /// The store cannot be owned by this build or right now.
    case blocked(OwnershipFailure)
}

/// Why an owner releases.
package enum YieldReason: Sendable, Equatable {
    /// A higher-priority process asked.
    case requested
    /// The process is quitting.
    case terminating
    /// The writer was fenced.
    case fenced
    /// Logout of this account.
    case loggingOut
    /// The account's access changed (a guest became a full account, EI 1.36): the owner is torn down and the
    /// same process acquires again at once with the new profile (PN 1.3.2).
    case accessChanged
    /// The registry retired the account while this process owned it (a revoked device, EI 1.11): `/sync` work stops as
    /// for `requested`, the reconciler's last pass runs, and no process owns the account again (PN 1.3.2; CR-W12-30).
    case retired
}
```

| Event | Sequence |
|-------|----------|
| App launches, agent owns | The app role of the same executable takes `app.lock` (`LOCK_EX`, retried every 20 ms and once more at the end of 500 ms of the role's continuous clock because the agent probes it with `LOCK_SH`; each attempt is non-blocking and the waits are sleeps on the injected clock (CR-W13-50); still failing means a duplicate launch or an `ActivationRelay` activator (PN 1.8.7): it yields activation to the running UI and exits, forwarding no URL). App renders from readers immediately. Registration reconciliation runs before any acquisition (PN 1.2.3; it replaces an agent of another build first). Per account: `LOCK_NB` on `owner.lock` fails, so it posts `yieldRequested(account)` and waits on the lock in a dedicated thread. The yielding owner cancels at once every `/sync` request that has received no response byte, whatever its timeout profile (an idle long poll, or a computed request still waiting): nothing yet proves that the server is working or that the connection is alive, and a cancelled request acknowledges nothing; the app's own first request starts a fresh compute, which costs at most the compute time already spent, because the server drops an abandoned request's work with its connection (attacks R3-PERFORMANCE-01, R3-PERFORMANCE-10). A response that is receiving bytes it finishes (download, every segment, final position) and then releases, because its server compute is already paid (attack R2-PERFORMANCE-03); meanwhile the app works as a reader and its commands are imported by the finishing owner (ES 1.3.7). Either way it finishes the segment in flight and any in-flight token refresh (EI 1.10, at most 5 s), stops the reconciler's loop together with its background work (the intent engine, the deferred-job drain and the app's bootstrap finish the step or chunk in hand and start nothing, so a catch-up's backlog never shares the store with what follows and the next owner resumes it from the store, DC 5.5), runs one last reconciler pass (at most 1 s of the owner's continuous clock, bounded by the reconciler itself, 3.6; CR-W13-50), lets EI's lease-scoped `CustodyMirror` finish its in-flight Keychain watermark write (EI 1.7), tears down owner components, closes the writer (releasing the lock) and returns to `observing(.lowerPriority)`. The app acquires and syncs from the stored position. |
| Agent does not yield | Escalation counts awake time (`SuspendingClock`, so a sleep in between never triggers it) since the yielding owner's last liveness (a response byte or a commit, 6.4), not since the request; the threshold is twice the idle deadline (2 × 60 s, ES 1.2.1) while it finishes a response that is receiving bytes, and 10 s otherwise (a yielding owner keeps no request that has received no byte). Past it, the app reads the holder record (pid, role `agent`, build, instance id) and confirms with it and `NSRunningApplication` that the pid runs this bundle's executable with activation policy `.prohibited`, the headless role (PN 1.2.4, 1.3.3; F24 records the wave-0 check that `NSRunningApplication` resolves the headless role), and sends `SIGTERM`. The agent's signal source (dedicated queue) requests a stop, and the role's stop bound (`StopBound`, armed beside the role's main task before composition, so a request during composition counts from its arrival) calls `_exit(0)` 5 s of awake time later regardless. The bound sleeps on the role's clock and resumes on the cooperative pool, which the agent keeps free: its blocking calls run on custom executors (SQLite, F13) or dedicated threads (lease waits, 3.2); it is the only end of a hung agent on this path, since the app sends no `SIGKILL` (C11). The kernel releases the lock; launchd restarts the agent, which sees `app.lock` held and observes. A stopped (`SIGSTOP`) agent handles `SIGTERM` only when continued, so it keeps ownership while stopped: no timeout ever transfers ownership from a live holder (C11). |
| App quits | Every route (⌘Q, Quit Fabric, the Dock's Quit, a script's quit event, log out) reaches `FabricApplication.terminate(_:)` before AppKit's own check, which refuses while any sheet is open and asks nothing. A quit of Fabric takes down what loses nothing (the verification sheet through its own close, which cancels its flow at the other device, the cancel recorded before the accounts yield; first-run pages, details, menus, cards, informing messages, a form holding nothing); a sheet still holding work or a choice comes to the front with "Quit Fabric?" over it, saying what is lost there, and Quit ends every sheet. Log out, restart and shut down end every sheet without asking. Then `applicationShouldTerminate`: the quit sheet when background delivery is unavailable (PN 1.10.4); yield every account (`terminating`): the yielding owner runs one last reconciler pass (at most 1 s) before closing the writer, and nothing about notifications is transferred (3.6, PN 1.8.5); then exit; the agent's blocked `flock(app.lock, LOCK_SH)` returns. The quit always ends: the quit sheet's facts are read for at most 2 s (`AppComposition.quitQuestionReadBound`), after which the app quits without asking; once the quit is decided AppKit is answered when every account yielded, or 10 s later (`QuitReply.bound`, above the quit's documented worst case of about 8 s, PN 1.3), when the process ends without waiting, as after a crash, and the agent takes the accounts over. Only the person's answer to a question shown is waited for without a bound. |
| App crashes or is killed | The kernel releases `app.lock` and every `owner.lock`. Uncommitted work rolls back (B6). |
| Agent standby | A dedicated thread blocks in `flock(app.lock, LOCK_SH)` (zero CPU), one thread for every account of the process (`AppStandby`; a wait that ends early leaves it to the next), releases it at once, takes each `owner.lock` (blocking), re-checks `flock(app.lock, LOCK_SH \| LOCK_NB)`; if an app started meanwhile, it releases and goes back to standby. While owning it repeats the non-blocking check before every request and at every segment boundary, and a positive check is handled exactly like `yieldRequested` (a request without a byte is cancelled, a response receiving bytes is finished), so a lost `yieldRequested` costs at most the request or response in flight (the escalation row bounds it), never a server compute the app then waits for twice. While it stands by, a change of the plan or the registry (never the app's commits) ends the account's wait, so its state says at once that it is out of scope or not ownable rather than `lowerPriority` until the app quits. |
| Acquisition guard and logout wipe (any role) | After `owner.lock` is held and before the writer is constructed, the coordinator re-reads the account's registry stage and releases the lock unless the stage is `active` or `softLoggedOut`, so a thread that blocked before `stoppingOwners` never becomes owner of a logging-out account. A read of the stage that fails releases the lock too; like every transient failure on the way to a lease (the registry row, the custody check's binding read, the lease's store open, the owner's first store work, each failing `busy`, `io` or with a full disk), it is tried again after 4.6's `mustSucceed` backoff as well as at the next change, never taken for a stage, a key or a lock nobody read (PN 1.3.2; CR-W13-163). A store failure on that way is shown as `storageUnavailable` with its 5.2 class (a full disk `.full`, `busy` and `io` `.unavailable`); an unreadable registry row is logged at `error` only, since the registry belongs to the process (CR-W9-17). The agent counts a crash-loop start (PN 1.10.2) only once the owner is built, so a start that fails in the process and is retried never counts. At `stoppingOwners` every owner of the account yields with `YieldReason.loggingOut` on the `accountsChanged` that carries the stage: it cancels its `/sync` work at once, runs no reconciler last pass, lets `CustodyMirror` finish and releases the lock, which the re-check keeps from being taken again. The logout journal's wipe obtains its lease through the coordinator (`acquireForWipe`), which consumes the process's own lease when it still owns the account and otherwise asks the holder to yield (`loggingOut`); the wipe never opens `owner.lock` a second time in the same process (F1; EI 1.11, attack R2-INTEGRITY-13). Under that lease the journal removes the account's delivered notifications (PN `NotificationWipe.removeDelivered(account:)`, no store write) and only then deletes the directory, so no owner exists to present after the removal (EI 1.11, attack R3-NOTIFICATIONS-10). |
| Agent crashes | launchd restarts it; the kernel released its locks. |
| Fenced writer | The process stops all owner components for that account, logs `fault` with both generations, and re-enters `observing`. |
| Sleep / wake | Ownership is unchanged; the owner cancels the idle long poll on sleep and restarts it on wake (PN 1.3.6). |

No release marker or other record of how an owner left exists: the next owner
classifies what it receives from the evidence it can measure itself (the
observation window of 2.3 and event ages, PN 1.7.5), so a stale record can
never disable catch-up limits (attacks R1-IC-03, R1-B4). The machine receipt
stored with the position (DC 6.3 step 4, CR-W13-4) is no such record: it says
when the response that produced the position was received, on the one
continuous clock of the machine, which is the same fact for every next owner
and can only grow older; a night nobody owned the account makes the window
from it a night long, and a reboot voids it.

### 3.4 What owners and readers may do

Capabilities are types, not checks:

| Capability | Who | How it is obtained |
|-----------|-----|--------------------|
| Mutate a fenced store | owner | `FencedWriter`, constructible only from a consumed `OwnershipLease`. |
| Olm and Megolm state changes, encryption, OTK generation, key sharing, verification transitions, decryption with session mutation | owner | every such API in FabricE2EE takes `inout WriteTransaction`. |
| Execute intents (every side-effecting request) | owner | `IntentEngine.init(writer:)`. |
| Refresh tokens | owner | `TokenRefresher.init(writer:)` (EI) takes the account's `FencedWriter` as proof of ownership. |
| Run the sync request | owner | `SyncEngine.init(writer:)`. |
| Read committed data, render, compute view models | any process | `ReaderPool` (`query_only=1`); readers never decrypt (decrypted payloads are persisted by the owner). |
| Submit user and agent actions | any process | `CommandSubmitter` writes the command inbox (4.2). |
| Authenticated idempotent reads that touch neither store nor crypto (media downloads into the cache, profile lookups for display) | any process | `RequestSender` with the stored access token; on a rejected token a reader waits for the owner's refresh (credential generation change) and never refreshes (C57). |

### 3.5 Caches and their invalidation

| Cache kind | Rule |
|-----------|------|
| Mutable crypto state (Olm account and sessions, outbound Megolm sessions, OTK pools, private keys) | Never cached across transactions. Read inside the transaction that uses it. |
| Immutable values keyed by row version (inbound Megolm session material at a version, interned identifier maps, decoded room-version rules) | `VersionedCache<Key, Value>`: an entry is valid only for the row version it was built from; lookups present the current version. Every `VersionedCache` and every other in-memory cache is an LRU with a byte limit fixed at construction (agent: 2 MiB total across all caches of an account; app: per cache, set by its owner), so no cache grows with processed events (attack R1-P8). |
| Owner-side caches of other persisted state | Stored properties of lease-scoped components (writer, engines). Changes staged in a transaction are applied to the cache only after `COMMIT` succeeds and discarded on rollback. The cache dies with the component when the lease ends, so no cache can outlive its generation. |
| Reader-side caches (view models, the app's interned names, summaries) | Keyed by `StoreVersion(generation, commitSeq)`. At each read transaction the reader compares `PRAGMA data_version`; a change triggers reading `commit_seq` and `generation`; a generation change drops every cache of that store; a commit change applies the in-process `ChangeFeed` records, or drops everything when only the cross-process coarse record is available. |
| Credentials | Read through `CredentialSource`, keyed by `CredentialGeneration`; a 401 for an older generation re-reads instead of refreshing (EI). |
| Push rules, room context for evaluation | Read inside the ledger transaction; not cached. |

### 3.6 The poster role

The account's owner (3.3) is its only poster: no other process presents,
updates or withdraws that account's notifications (the logout wipe and PN's
prefix sweep only remove, PN 1.8.5). The ledger writes `notify_presented` rows
in the transaction that decides (2.3), so they are in the account store:
power-safe and fenced. The owner's `PresentationReconciler`, a lease-scoped
owner component, converges the operating system on those rows. Each pass reads
the delivered list first and a store snapshot second, removes what is
delivered but not listed in the rows (`D − L`), marks rows recorded as
delivered that the delivered list no longer shows as dismissed (reported to the
ledger), adds pending rows ring-first, and records the outcomes in one commit
per pass. Both roles are one bundle identifier (1.4, F23), so there is one
delivered list and one notification permission (`.authorized` or
`.provisional` required, PN 1.8.1) for both roles: whichever process owns the
account sees, updates and withdraws every Fabric notification, including those
the other role added before a handover. Delivery choreography, dismissal
tracking and health notices are PN's design (PN 1.8); the backbone fixes only:
presentation decisions are projection rows committed with their inputs (2.3),
the reconciler acts only on rows of the same store and keeps no cursor over
another file (2.5), a yielding owner runs one last pass before its writer
closes, except when it yields with `YieldReason.loggingOut`, whose
notifications are only removed (PN 1.3.2, 1.8.5); and the reconciler is the
only component that adds: ring re-alerts are ledger decisions it adds after
reading the delivered list (PN 1.8.3, 1.9).

### 3.7 Time

| Purpose | Clock |
|---------|-------|
| Request deadlines, backoff, retry delays, observation deadlines, wakeup coalescing, the observation window of a sync response (2.3) | `ContinuousClock` (counts sleep: after wake, expired deadlines fire at once, which is what a stale request or a retry wants; a window that spans a sleep is long, which is what classification wants). |
| Awake-time measurements: watchdog staleness, yield escalation (3.3), attention recency evaluated at use (2.3) | `SuspendingClock` for awake-time staleness; `ContinuousClock` instants for attention facts within one process. |
| Event age (notification classification, catch-up limits) | `EventAge`: the server's `unsigned.age` at receipt, clamped below at zero and, when the response has a `continuous` observation window, above at its span; `Knowledge<EventAge>.unknown(.notReportedByServer)` when absent, never zero. Age is evidence for classification only: tuwunel computes it from the sending server's clock (F21), so it never sets a deadline. |
| Persisted deadlines (ring end, fallback-key retention, verification expiry, one-repair-per-hour, the access-token refresh schedule: `credentials.refresh_due_at` and `expires_at`, EI 1.10) | `ServerInstant`: milliseconds on the user's homeserver clock, taken from the HTTP `Date` header of a response (`Received.serverDate`, ES 1.3.2) or derived from it; comparisons use the newest `Date` seen. Federation skew never enters because only the homeserver's own clock is used. |
| Display and diagnostics | `Date`, only in FabricPresentation, FabricUI and log export (lint L4). |

Persisted state never contains a local clock instant: only `ServerInstant`
values (homeserver clock) and counts. One exception, decided by the lead on
2026-11-16 for search's frecency (spec R7, R12): the local times this Mac's own
clock gives when the person opens a conversation or a person, at most the last
ten per conversation and per person, stored only inside the sealed search file
(`use_conversation.openings`, `use_person.openings`, DC 3.6), never sent
anywhere, deleted at sign-out and when the person clears recent searches; they
only rank results, never decide a deadline or a retry. Retry state persists attempt counts and
the last failure class; a restarted engine recomputes delays from its own
clock. Every clock is injected through `TimeSource` from the composition
root that chose it, and no component has a default clock (lint L18: no
`= .system`, no `= ContinuousClock()`); tests use one `ManualTimeSource`
(FabricTestTime; `TestTimeSource` in FabricTestDoubles is its type alias)
and pass it everywhere. Homeserver time in tests is the in-process
`MemoryHomeserver`'s own manual clock, or, where tuwunel's behaviour is the
subject, its proxy listener's virtual clock, which stamps every answer's `Date`
and rewrites `unsigned.age` (`FaultProxy.setServerTime(age:date:)`, ES 1.13.3,
CR-W13-66); no test waits for a server's real time (CR-W13-92, CR-W13-96).

The `ContinuousClock.Instant` values that cross components (`Received.receivedAt`,
`CommitContext.now`, attention facts, receipt-gate readings) are the process's
continuous clock read through `TimeSource.continuousNow`, never
`ContinuousClock.now`: an observation window is two receipts' difference and a
ring's time since receipt is a later transaction's `now` minus an earlier
receipt, so every one of them must move with the clock a test or a host drives
(CR-W6-4). A clock that states its readings (`ContinuousInstantClock`: the
system clock and `ManualClock`, which a manual `FabricHost` uses for every one
of its clocks) gives every `TimeSource` over it the same instants; any other
clock is anchored once per `TimeSource` value (`ContinuousReading`). Request
deadlines and receipts share the process's clocks: the coordinator stamps
receipts on `CoordinatorConfiguration.receipts` and times its deadlines on
`time`, both the system clocks in the app and the agent and both the one
`ManualTimeSource` in a manual host, whose real-time backstops are off (PN 4.4;
the accelerated agent clock is gone, CR-W13-73, CR-W13-87). Durations that
measure real work (segment transaction times) are read through `Stopwatch`: they
are diagnostics, not decisions about time that passed. Work budgets are counts,
never times: a repair chunk stops after 2,000 keys (DC 6.9, CR-W13-37), so its
boundaries are the same on every machine and in every run.

**Time kernel (FabricCore/Time, CR-W13-19).** `TimeSource.activity` says
whether the process's tasks are counted: `.untracked` with the system clocks
(every hook is one branch), a tracked `Activity` with a manual test clock. A
tracked task (`Activity.root`, a child of `withTrackedTaskGroup`,
`withTrackedThrowingTaskGroup`, `withTrackedDiscardingTaskGroup` or
`withTrackedThrowingDiscardingTaskGroup`) carries a task-local label and is
busy from its creation until it parks at a tracked wait, and busy again from the
moment its waker takes it; `activity.quiescent()` returns when none is busy, so
a manual clock wakes one sleeper and knows its work is done without yields or
polling. The tracked waits are `WakeSignal` (moved from FabricRuntime),
`TrackedStream` (an `AsyncStream` with the same buffering policies,
`finish()` and `onTermination`), `TrackedContinuation`, a tracked group's
`next()` and end of scope, and the external waits `ExternalWait` (a declared
source outside the tracked tasks: a request in flight, a platform callback) and
`SystemSleep` (moved from FabricNet); an external wait leaves its task idle and
lists its source in the snapshot. `activity.idle()` is the stronger state: no
task busy and none parked at an external wait, so nothing more happens without a
new stimulus; it answers `ActivityWaitEnd` (`reached`, or `cancelled` when the
waiting task was cancelled first), and FabricTestStore's
`CommitWait.until(feed:idle:_:)` fails at it (CR-W13-28). A manual clock settles
at quiescence, never at idleness, so time never waits for the outside. A test
host's `settle` (PN 4.4) sits between the two: it holds only while every
external wait is one that only something outside the process ends (a request on
the wire, `net.exchange`; the agent's standby on `app.lock`,
`runtime.appStandby`; a lease acquisition blocked on another holder's
`owner.lock`, `store.lockHolder`), never while local blocking work runs
(`store.lock`, `keychain.lane`), which ends on its own. A wait for another
process is therefore its own external wait, entered only once a non-blocking
attempt found the lock held, and a waker that publishes in a count the end of
what its waiters waited on (the coordinator's `net.inFlight`) first claims them
(`TrackedResumer.claim(returning:)`: busy at once, resumed after the count
falls), so the count never falls while a task that has its answer is still
parked (CR-W13-87). The other end of an exchange is just as tight: the
coordinator hands a request to its transport (`HTTPTransport.start`) on the
calling task itself, after the exchange joined the in-flight table and before
the caller registers its `net.exchange` wait, so no host reads as settled while
a request it started has not reached its transport (lint L8 and L23 leave
FabricNet no untracked hop to put in between). Since a host counts as settled
while its requests are on the wire, a rest of an in-process world compares the
exchanges the coordinator has on the wire with the requests its world holds,
and fails loudly when they differ (the rest rule, CR-W13-168). It covers
exactly these rests, CR-W13-168's closed list (ES 1.13): HostRig's whole settle
and every wake of its advances (`RigTime`, equal counts); a member's own settle
(`RigHost.settle()`, and so `abandon()`, `bringToEnd(.leave)`, the handover
pair's `present(on:)` before it moves the member's clock and its settle around
a cut), where the member may have no more on the wire than the server holds,
since another member's task may be handing an answer back; every wait of the
app scene (`AppScene`); every round of the crash matrices' Mac's settle and of
its quit (`LifecycleProcess.settle(until:)`, `quit()`), over every process of
the incarnation; and FabricHostTests' composed hosts and rig members at a
`settle` or `advanceClock` line, a settle or advance through
`ComposedHost.quiescence`, a quit (`RunningHost.quit()`) and the settle after
one (`ComposedHost.settleAfterQuit`, `StartedMember.settleAfterQuit`). No other
rest holds it: a clock moved or an activity awaited straight on the primitive
(`ManualTimeSource`, `Activity.quiescent()`) is checked only at the family's
next covered rest; the fixtures over tuwunel or nio rest beside a real socket;
FabricNet's own fixtures answer from the test's transport double. The design
scene (`DesignScene` over `DesignWire`, DESIGN.md 5.2) holds it at every settle
and rest since PLAN row W14.17b (CR-W14-63 (11)).
The process rig's timeline does not fail: it compares the two per host and
reads both again while they differ, since a request or an answer in a real
socket ends on its own and a bound on it would need real time; when they never
meet, the runner's no-progress watchdog stops the run and its report names the
waits still pending (ES 1.13.6 step 4c, 1.13.8; CR-W13-168). The rule
that keeps the count honest: the
parker registers its wait and then parks, inside the primitive's critical
section; the waker unparks the task inside the critical section that takes the
waiter, before resuming it; a group parent awaiting `next()` parks only when no
ended child is unconsumed, and the child whose end lets it go unparks it before
its own count ends. The count therefore never reads zero while a wake is in
flight. `ActivitySnapshot` (busy, live, retained, quiescences, imbalances,
running, parked, external) is the hang report and the exact live-task count of
leak checks. `retained` counts the ended children of tracked non-discarding
groups that no `next()` has taken: the standard group still holds each one, so
a loop that adds children and never drains them grows it by one a child while
`live` stays flat, and a discarding group never counts one (CR-W13-105). Raw task groups, `async let`, raw continuations and unstructured tasks
inherit the task-local mark, so they are forbidden outside FabricCore/Time (lint
L23); work on a dedicated thread, an actor hop or a raw continuation stays busy.
`OpenedClock` (a clock of `TimeSource` opened once, readings as `ClockReading`
since its origin, `wait(until:or:since:)` returning `TimedWake`) replaces the
per-module opened clocks and the sleep-versus-signal task-group races; on the
system continuous clock it sleeps through `SystemSleep`. `Stopwatch` is the one
real-time reading for diagnostics: its `DiagnosticDuration` is reported, never
compared or asserted. `MachineInstant` reads the machine's raw monotonic clock
next to the continuous instant, for FabricSync's `MachineClock.system` receipt
stamps (2.3); a host or a test on a manual clock stamps with
`MachineClock.manual(epoch:bootSession:)` instead (CR-W13-37). `JitterSource` (moved from FabricWork) is the injectable
backoff jitter. `WakeSignal`, `SystemSleep` and `JitterSource` exist only in
FabricCore, and every `TimeSource` names its activity (`.untracked` for the
system clocks and for clocks a test steps by hand without tracking): the
forwarding aliases and the two-clock initializer went once the clock packages
had migrated (CR-W13-81). `Activity.current` is the calling
task's activity (its ledger when it is tracked, `.untracked` otherwise): a
component that races its caller's waits but holds no clock of its own (EI's
account departure) opens its group there, so a tracked caller parks at
`next()` instead of staying busy behind untracked children (CR-W13-39); a
component that fans out inside its caller's task without holding a `TimeSource`
(FabricNet's `ServerFactsJob`) counts its children there too (CR-W13-40).
FabricAccount and FabricE2EE read and sleep only through `OpenedClock` and wait
only on tracked waits; a Keychain call's answer from its item's thread and a
mirror job's end are `ExternalWait`s, and `EncryptionContext` takes its
`TimeSource` explicitly (CR-W13-39).
FabricRuntime measures and sleeps through `OpenedClock` (`MeasuredClock` is
gone): the app lock's retries, the owner wait of `OwnerAccess`, the teardown's
refresh settle and the guest upgrade's commit stamps run on the environment's
`TimeSource`; the yielding owner's last pass is bounded once, by the
reconciler on that clock; `RuntimeEnvironment.machine` carries the receipt
stamper (`MachineStamping.hostBootSession` in production roots, `.clock` with
`MachineClock.manual` on a manual clock), so `OwnerParts` no longer builds it;
the role lock's blocking waits on their dedicated thread are `ExternalWait`s
(CR-W13-50). Every task FabricRuntime starts is a tracked task with a label
(CR-W13-57): the process runtime's helpers (`process.<helper>`) and account
loops (`ownership.account`), the owner's loops (`owner.*`) and their supervision
(`loop.<name>`, its restart and progress waits), the coordinator's lease and
yield races, the health noticer, the ledger's deadlines, the startup phases and
their bounds, and `AbandonableWork`, whose work is a root of the caller's
activity and whose waiter parks at a tracked continuation. A race of a signal
against a deadline is `OpenedClock.wait`. The runtime's fan-outs are
`TrackedFanOut`s, so ownership changes, health, registration states,
restriction signals and work conditions are `TrackedStream`s, as are
`SystemEvents.events()` and the stream `NetworkControl.follow(_:)` takes; a
production `ProcessRuntime` on a manual clock settles once it owns its accounts
with nothing running.

**Manual test clock (FabricTestTime, CR-W13-29).** A test builds one
`ManualTimeSource` (two `ManualClock`s and one tracked `Activity`) and passes
its `timeSource` to everything it composes. A sleep on a `ManualClock` is a
tracked wait labelled with the sleeping task's label. `advance(by:order:)`
(awake time: both clocks) and `sleepMachine(for:order:)` (the continuous clock
only) wake the sleepers whose deadlines they pass one at a time: each step
moves the clocks to the earliest due deadline (by distance from each clock's own
position, the earlier registration first, or the later one with
`WakeOrder.reverse`), wakes that one sleeper and awaits
`activity.quiescent()`, so the woken sleeper reads exactly its deadline and
everything it set in motion has reached its next tracked wait before the next
one wakes; a five-minute loop runs exactly twelve passes per simulated hour.
`settle()` awaits quiescence after an outside stimulus. `sleepers(atLeast:)`
(resumed by the sleeper that makes the count), `nextDeadline` (the exact
advance that wakes the next sleeper), `sleepers` and `sleeperCount` replace the
yield loop of `waitForSleepers`, which is deleted. `holdWakeups()` keeps every
wakeup by deadline or by cancellation until `releaseWakeups()`, which delivers
them one at a time with quiescence after each. `report` (`ClockReport`) is the
hang report: what the driver waits for (the sleeper it woke last), the tracked
tasks busy without having reached a tracked wait, the parked ones, the external
waits and the sleepers. A clock made alone (`ManualClock()`) counts its own
activity. The waiters `CountWaiters`, `EventLatch` and `ClockFreeLatch` are
tracked waits resumed by the event itself, for doubles' "until n calls" and for
gates a test opens by hand. `FakeRequestSender` takes its `time:` without a
default, and a route scripted with `enqueueHold(for:)` keeps its request pending
as a tracked wait until `answerPending(_:with:)`. Several sources that stand for
separate processes and a server (a `HostRig`'s members and its
`MemoryHomeserver`) move as one timeline with `ManualTimeline.advance(_:by:order:settle:)`
(CR-W13-107): each `TimelineMove` names a source and whether its machine is awake
(both clocks) or asleep (the continuous clock); each step moves every listed
clock to the earliest due deadline across all of them, wakes that one sleeper and
awaits the caller's `settle`, which sees the quiescence of every source, so a
woken task never runs while another source's clock reads an earlier instant. A
tie goes to the source listed first (`.reverse`: last), then by registration
within the source.

**Interface clocks (FabricUI, FabricPresentation, FabricTextLayout,
CR-W13-41).** No interface type has a default clock. Every form model,
`AttemptRunner`, `HealthBannerModel`, `RoomPreviewModel` and the composer
(`ComposerConfiguration.time`, which also stamps composing signals through
`TimeSource.continuousNow`) takes a `TimeSource` and sleeps on its
`OpenedClock.continuous(of:)`. A deadline, a grace period and a response wait
run as tracked tasks of `time.activity` (`ModelTasks.spawn(tracked:_:_:)`), so a
test that moves a manual clock past them reads the ended state when `advance`
returns; the work a form waits for (an operation, a draft save) stays an
ordinary task, except on a tracked activity: a `ModelTasks` root whose census
carries a tracked activity (a composition on a manual clock), or, for a root
with a standalone census, the activity of the task that made it
(`Activity.current`), spawns every task as a root of that activity, so a test's
clock and its rest see the model's jobs; production's activity is untracked and
its model tasks stay plain tasks, which clear any tracked mark they would inherit
(`Activity.outsideTracking`), so a model built before a manual clock's composition
never parks the slot of the tracked task that spawns its work (CR-W13-91).
An observation's re-arm after a change (an `onChange` that reads the changed
value again) runs on a later main-actor turn as a task of the follower's
`ModelTasks` (`onNextTurn(_:)`), never a `DispatchQueue.main` hop, which no
census sees: on a manual clock's activity the re-read is a tracked task, so the
clock's rest waits for the follower to apply the change; in production it is a
plain main-actor task run after the work already queued. FabricAppRole's
followers re-arm this way (`AccountSettings`' stage follower, `AccountSession`'s
standing follower, `EventShownWatch`, `AccountHealthBanner`'s two observations,
the window commands' and the reauthentication sheet's model followers), and the
quit sheet's decision wait (`app.quitDecision`, an external wait) re-watches as
`app.quitDecision.watch` roots of the activity the quit runs in (CR-W13-91).
`ModelTasks` counts a task until its operation returns, a
cancelled one included, and `untilRunning(atMost:)` and `settled()` are tracked
waits resumed by the task ends; `AttemptRunner.operationSettled()` waits for the
operation alone, never its deadline, and `StateModel.settled()` waits for the
runners and task roots a model registers with `settles(on:)`. `StateModel.change(from:)`,
the composer's `sendsSettled()` and `autocompleteSettled()` are tracked
continuations that also end when their waiting task is cancelled
(`TrackedContinuation.wait(endingOnCancelWith:_:)`, CR-W13-152); the user's answer to a UIA stage and the system browser sheet are
external waits (`ui.uiaStage`, `ui.webAuthentication`). The freshness board's
and the restriction board's change streams are `TrackedStream`s; the text
layout's measuring group is tracked in the caller's activity (`Activity.current`,
CR-W13-39). NotificationCenter observers are registered only through
`NotificationObservation` (FabricPresentation): synchronous main-actor handlers,
during the post for AppKit's main-thread notifications and on the main queue for
the others, on which no task waits (the one L23 allowlist entry of these
modules). Panels and sheets take `SurfacePresentation` (`onScreen`,
`offscreen(SurfaceRecorder)`), the app role's `InterfaceParts.presentation` (the
former `WindowPresentation`): off screen the quick switcher, the autocomplete
popup and the composer's sheets are recorded and never ordered, focus still
moves into the switcher's field, and a test answers a recorded sheet through the
same completion as the user's click. The main window, and every window the
account's scope opens, is placed on the display the run asks for
(`WindowScreenPlacement`) whether it is shown or kept off screen: the main window
as it is made (`MainWindowController.init`) and again when presented, so what the
system attaches to its focused field, such as the text input bubble beside the
insertion point, opens there and never on the display someone works on.

```swift
/// Clocks a component may use; production values are the system clocks.
package struct TimeSource: Sendable {
    /// Continues during sleep: deadlines, backoff, observation windows.
    package let continuous: any Clock<Duration>
    /// Stops during sleep: awake-time measurements.
    package let suspending: any Clock<Duration>
    /// The tracked tasks of the process: `.untracked` with the system clocks (CR-W13-19).
    package let activity: Activity
    /// The continuous clock's reading as a `ContinuousClock` instant (CR-W6-4).
    package var continuousNow: ContinuousClock.Instant { get }
}

/// A continuous clock whose readings are also `ContinuousClock` instants (CR-W6-4).
package protocol ContinuousInstantClock: Clock<Duration> {
    var continuousInstant: ContinuousClock.Instant { get }
}

/// Whether tracked tasks are counted (FabricCore, CR-W13-19).
package enum Activity: Sendable {
    case untracked
    case tracked(ActivityLedger)
    package static func tracked() -> Activity
    package func quiescent() async
    /// Quiescent with no external wait pending (CR-W13-28).
    package func idle() async -> ActivityWaitEnd
    /// Quiescent with every external wait on one of `sources` (CR-W13-87).
    package func quiescent(waitingOnlyOn sources: Set<String>) async -> ActivityWaitEnd
    package var snapshot: ActivitySnapshot? { get }
    /// The quiescence count and whether `condition` holds, without labels (CR-W13-107).
    package func reading(_ condition: ActivityCondition) -> ActivityReading?
    package func root<Success: Sendable>(_ label: String, priority: TaskPriority?,
        operation: sending @escaping @isolated(any) () async -> Success) -> Task<Success, Never>
}

/// A clock of `TimeSource` opened once (FabricCore, CR-W13-19).
package struct OpenedClock: Sendable {
    package init(_ clock: any Clock<Duration>, activity: Activity)
    package var now: ClockReading { get }
    package func elapsed() -> Duration
    package func sleep(until deadline: ClockReading) async throws(CancellationError)
    package func wait(until deadline: ClockReading, or signal: WakeSignal, since generation: Int) async -> TimedWake
}

/// A point on the homeserver's clock (FabricCore); persisted as milliseconds.
package struct ServerInstant: Sendable, Hashable, Comparable {
    /// Milliseconds since the Unix epoch on the homeserver's clock.
    package let milliseconds: Int64
    /// Orders by milliseconds.
    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.milliseconds < rhs.milliseconds }
}
```

### 3.8 Schema evolution under ownership

- Each schema module owns its tables and a monotonic integer version in
  `schema_module`. Migrations are numbered, transactional, idempotent, run only
  from known versions, and run only under an `OwnershipLease` (so the agent of
  an older build can never write a store a newer app migrated: acquisition
  fails `schemaTooNew`, C12).
- A schema step must finish in under 100 ms on a 100,000-event store (a
  report figure; what gates is that a step's SQLite steps do not grow with the
  events, `FixtureMigrationTests`, DC 17); larger data transforms are deferred
  jobs after the first frame (C24, C84).
- A module version unknown to the build, or `min_reader_build` above the
  build, makes the store read-only for that build: never written, never
  deleted.
- New stores are created as `store.sqlite.creating`, brought to the current
  versions, renamed into place with `lifecycle = awaitingFirstSync`, and become
  `initialized` in the skeleton's final segment (C7, DC 22, row 22.5). Test
  support alone clones such a store instead (`AccountStoreFile.adopt`: a copy of
  a created, never-owned store made under the same `.creating` name, with only
  its identity and ownership rows rewritten to the creation values, CR-W13-28);
  production always creates.
- Multi-writer and cross-process databases that are not fenced (`inbox.sqlite`,
  `registry.sqlite`, `agent.sqlite`) carry the same `schema_module` table and obey
  extra rules, because an old agent process can outlive an update (PN 1.4,
  attack R1-IC-09). Agent access follows them: `agent.sqlite`'s module `agent` reaches version 4 and
  `registry.sqlite` gains the module `agent_access` at version 1, each new table created empty by its step and
  read by no older build (CR-W12-51, CR-W12-108):
  - Additive evolution only: a new build adds tables, adds columns with a
    `DEFAULT` that encodes an enum case, and adds enum codes; it never renames,
    drops or repurposes. Readers decode unknown codes into an open enum case
    (`AccountStage.unknown(code)`, `CommandKind.unknown`), never into a default
    and never into `corruptRow`, so an old reader sees "not for this build".
  - The inbox never refuses an old writer (attack R2-INTEGRITY-08). Its module
    pins `min_writer_build` at 0 (a stamp test fails any build that raises it):
    every column added later has a default meaning "written by an older build",
    every command row carries its kind and payload version, and every build
    keeps the decoders of every command kind and payload version written by any
    build it can still meet (fixtures of every released kind and version decode
    in CI, DC 5.6). So a notification reply typed into an old agent process is
    always committed to the power-safe inbox, with its `command_id`, and is
    imported exactly once through the `imported_command` tombstone (4.2); no
    side table, second import path or deleter exists.
  - For the other non-fenced databases, a writer whose build is below
    `min_writer_build` does not write and reports the typed failure; a build
    raises `min_writer_build` only when an old writer's rows would be wrong,
    never for additions. The old process then shows `agentOutdated` (PN 1.4)
    and the new app performs the transition.

---

## 4. Durable intents: commands, intents, steps, retry policy

### 4.1 Concepts

| Term | Meaning |
|------|---------|
| Command | A user or agent action, durably recorded in the command inbox by any process before any feedback (send a message, mark read, join, answer a call, reset cross-signing). |
| Intent | A persisted, resumable unit of must-succeed or multi-step work in a fenced store, executed only by its owner. Created by importing a command, by a projection, or by another intent. |
| Step | One stage of an intent. A local step runs inside a fenced transaction; a remote step performs exactly one request built only from committed payload, outside any transaction, and its outcome is recorded by a following local transaction. |
| Lane | Ordering scope. Intents in a serial lane run strictly one at a time in lane order; a parked or failed head blocks the lane until retried or cancelled (C54), unless its kind hands the failure to the work's owner (`IntentKind.failing`, CR-W7-9). |
| Dependency | Intent B waits for A. `mustSucceedFirst` (B runs after A succeeded) or `mustAttemptFirst` (B runs once A completed one attempt, used where a slow remote server must not block a room, C31). |
| Deferred job | An internal intent with only local steps that drains durable work marks in chunks (re-decryption after a backup import, search back-fill, data migrations, pruning). |

Rule: every request with a server-side side effect is issued by the intent
engine. The exceptions are `/sync` (2.6), login before a store exists (EI,
recorded in the registry), token refresh (owner-only `TokenRefresher`, whose
in-flight state is persisted in the credentials row, EI 1.10), the post-wipe
server logout (run from the registry journal by `RegistryJournalRunner` in the
app or the agent under the `mustSucceed` profile, because the account store no
longer exists, EI 1.11), and idempotent reads.

### 4.2 Schemas

```sql
-- inbox.sqlite (multi-writer append; FabricStore owns the schema)
CREATE TABLE command (
  seq         INTEGER PRIMARY KEY,          -- arrival order; lane order within a lane
  command_id  BLOB    NOT NULL UNIQUE,      -- 16 random bytes; becomes the intent_id
  kind        TEXT    NOT NULL,             -- CommandKindID raw value (open set)
  payload_version INTEGER NOT NULL,         -- version of the kind's payload encoding; decoders are kept for every
                                            -- version a build can meet, so the inbox never refuses a writer (3.8)
  lane        TEXT,                         -- LaneKey encoding, NULL for independent
  payload     BLOB    NOT NULL,             -- sealed JSON of the command envelope: its CommandOrigin (4.3) and the
                                            -- kind's payload
  origin      TEXT    NOT NULL,             -- ProcessRole raw value of the writing process
  trace       BLOB    NOT NULL,             -- TraceID
  written_at  INTEGER,                      -- v2: this Mac's wall clock at the writing, Unix ms (InboxStamp, U-A-1)
  written_boot BLOB,                        -- v2: kern.bootsessionuuid of written_mono
  written_mono INTEGER,                     -- v2: the machine's continuous clock since boot at the writing, ms
  written_build BLOB                        -- v2: the writing build's stamp
) STRICT;                                   -- NULL stamp: written by a build before v2, which keeps writing the inbox
-- The importer holds a person's act (a bounded kind, IntentKind.connectivityBound) whose row has no stamp or another
-- build's, parked noConnection with its bound's mark at the unknown act instant (IntentBoundMark.unknownAct), so its row
-- says "written in an older version of Fabric" and it goes only by Send Now; a row of this build starts the act's wait
-- at its writing on the continuous clock, not at its import. An older build is never refused the inbox (its writer
-- floor stays pinned, R2-INTEGRITY-08): the lead withdrew, 2026-11-17, a rule that a version 1 build refuse a newer
-- inbox, since holding its unstamped rows loses nothing it wrote and sends nothing unasked.

-- account store, schema module "work"
CREATE TABLE intent (
  intent_id        BLOB    PRIMARY KEY,
  kind             TEXT    NOT NULL,         -- IntentKindID raw value
  idempotency_key  BLOB    NOT NULL,         -- kind-scoped natural key (4.5); unique among live rows (index below)
  lane             TEXT,                     -- LaneKey encoding, NULL for independent
  lane_seq         INTEGER,                  -- order inside the lane
  state            INTEGER NOT NULL,         -- IntentState code
  step             TEXT    NOT NULL,         -- current Step raw value
  payload_version  INTEGER NOT NULL,         -- version of the kind's payload and step encoding (attack R3-INTEGRITY-10)
  payload          BLOB    NOT NULL,         -- sealed; includes prepared request bytes and txn IDs
  attempts         INTEGER NOT NULL,         -- attempts of the current step
  last_failure     TEXT,                     -- FailureClass case name; NULL before any failure
  park_reason      TEXT,                     -- ParkReason when state = parked
  terminal_reason  TEXT,                     -- TerminalReason when state = failed
  created_commit   INTEGER NOT NULL,
  trace            BLOB    NOT NULL,
  CHECK ((state = 3) = (park_reason IS NOT NULL)),
  CHECK ((state = 5) = (terminal_reason IS NOT NULL)),
  CHECK ((lane IS NULL) = (lane_seq IS NULL))
) STRICT;

CREATE TABLE intent_dependency (
  intent_id   BLOB    NOT NULL,
  depends_on  BLOB    NOT NULL,
  kind        INTEGER NOT NULL,              -- DependencyKind code
  PRIMARY KEY (intent_id, depends_on)
) STRICT, WITHOUT ROWID;

CREATE INDEX intent_runnable ON intent (state, lane, lane_seq);
CREATE UNIQUE INDEX intent_live_key ON intent (idempotency_key) WHERE state NOT IN (5, 6);
```

`IntentState` codes: 1 `pending`, 2 `awaitingObservation`, 3 `parked`,
4 `succeeded`, 5 `failed`, 6 `cancelled`. Succeeded intents are deleted in the
transaction that records success unless the kind keeps them for display;
failed and parked ones stay until the user acts (they are what "failed to
send" and "needs your attention" render from).

The idempotency key is unique only among rows that are not `failed` or
`cancelled` (`intent_live_key`), so `INSERT ... ON CONFLICT DO NOTHING` still
never queues the same live work twice, while a terminal row kept for display
never blocks its successor: a failed repair, receipt or key share is followed
by a new intent with the same key when its trigger fires again (attack
R3-INTEGRITY-06). Exactly-once import of a command does not depend on the key
at all; it rests on the `imported_command` tombstone below.

```sql
-- account store, schema module "work": import tombstones (attack R1-IC-10)
CREATE TABLE imported_command (
  command_id      BLOB    PRIMARY KEY,      -- the inbox row's command_id
  imported_commit INTEGER NOT NULL
) STRICT, WITHOUT ROWID;
```

Import: the owner reads inbox rows in `seq` order (up to 256), and in one
fenced transaction skips every `command_id` present in `imported_command`,
runs each remaining kind's `CommandHandler` (which creates intents and local
echo rows with `INSERT ... ON CONFLICT DO NOTHING` on `intent_id` and
`idempotency_key`) and inserts the `imported_command` row; then it deletes the
imported rows from the inbox in a second transaction. A tombstone is pruned
only after a later import pass has read the inbox and found its row gone, so
re-import after a crash, a failed delete (`diskFull`, `busy`) or a succeeded
and deleted intent can never create the work twice: idempotency no longer
depends on the intent row surviving. Producers post
`ProcessSignals.commandsSubmitted(account)` after their inbox commit; the
owner imports on that signal, at once for submits from its own process, on
ownership acquisition, and on its 5-minute safety-net pass (2.5). SQLite
commits across two databases are not atomic in WAL mode, so the design relies
on the tombstone and idempotent keys, not on `ATTACH`.

A command whose kind (or payload version) this build does not know is never
imported (attack R2-INTEGRITY-11): the importer leaves the row in the inbox
without a tombstone and without an intent, and stops importing that row's lane
at it, so later commands of the same lane keep their order behind it;
commands of other lanes and independent commands continue. The row is
imported, in order, by the first owner whose build knows the kind (the new
app, seconds later, after the registration reconciliation of PN 1.4). Its
echo stays visible from the inbox row as "waiting". Nothing is parked, so
nothing ever has to be unparked after an update. Intent rows are treated the
same way (attack R3-INTEGRITY-10): a row whose kind, step raw value or
`payload_version` this build does not know (created or advanced by a newer
build of the other role) is neither run nor written by this build, not even
its attempt count; a serial lane whose head is such a row waits in this build
only, an intent depending on one waits, and the first owner whose build knows
the version continues it. A build writes each command and each intent row at
the lowest version of its kind that expresses the payload
(`writtenPayloadVersion`; a payload that names none is written at the kind's
current version), on creation, on every step and on every rewrite, and keeps
the decoders of every version it can still meet, as for commands (fixtures of
every released kind and version decode in CI, DC 5.6). Changing what a kind's
payload or steps can express therefore always adds a `payload_version`, which
only the payloads that need it are written at: an old agent keeps importing and
running every command and intent it can read (a shared-document edit of a kind
version 1 knew stays at version 1 when a later version adds another kind of
edit), never transmits a send without a gate the new payload added, and never
fails an intent it merely cannot decode. A payload claimed at a version that
cannot express it is the one mistake this rule must never make; what follows
from one is pinned (`WrittenPayloadVersionTests`): the importer leaves such a
command in the inbox, holding its lane, and the engine reads such an intent row
as a corrupt row and fails it as a local fault, after which its lane goes on.

Echo: the submitting process renders the echo from the in-memory submission
in the same frame as the user's action, with the command's `TransactionId` as
identity, then from the inbox row after its commit and from the outgoing
projection after import, so nothing flickers and the echo never waits for a
power-safe flush (2.4). The composer is cleared at once and keeps the text in
memory until the inbox commit returns; a failed commit (`diskFull`) restores it
into the composer with the error (ES 1.8.6).

### 4.3 Swift contracts

```swift
/// Stable identifier of an intent kind; persisted.
package struct IntentKindID: Sendable, Hashable {
    /// Raw value, `<owner>.<name>`, e.g. `sync.sendRoomEvent`.
    package let rawValue: String
}

/// Identity of one intent; equal to the command ID for command-born intents.
package struct IntentID: Sendable, Hashable {
    /// Sixteen random bytes.
    package let bytes: [UInt8]
}

/// Persisted state carried between steps; encoded with FabricJSON and sealed.
package protocol IntentPayload: Sendable, Equatable, JSONCodable {}

/// One step of a kind; persisted by raw value.
package protocol IntentStep: Sendable, Hashable, RawRepresentable where RawValue == String {}

/// Where a step runs.
package enum StepPlacement: Sendable, Hashable {
    /// Inside a fenced write transaction.
    case local(LocalStepKind)
    /// One request outside any transaction, then a recording transaction.
    case remote(RequestIdempotency, Verification)
}

/// What a local step commits (4.4).
package enum LocalStepKind: Sendable, Hashable {
    /// Ordinary local work.
    case ordinary
    /// Commits the exact bytes (and transaction ID) of the next remote step, such as `encrypt` or `freeze`:
    /// the engine runs it only when that request can be issued at once, and from its commit on the bytes
    /// count as possibly delivered, whichever process issues them (attack R2-INTEGRITY-09).
    case freezesRequest
}

/// How completion of a remote step is confirmed.
package enum Verification: Sendable, Hashable {
    /// The response proves the effect (e.g. `/send` returns the event ID).
    case response
    /// A read-back must show the effect (trust uploads, shared documents).
    case readBack
    /// The effect must appear in the store through sync before the deadline,
    /// then falls back to read-back (joins, leaves, room creation, state changes, C50).
    case observation(deadline: Duration)
}

/// The result of a local step or of recording a remote response.
package enum StepResult<Step: IntentStep, Payload: IntentPayload>: Sendable {
    /// Continue; the new payload commits before the next step runs.
    case next(Step, Payload)
    /// Wait for observation in the store of the given condition.
    case awaitObservation(Step, Payload)
    /// Done.
    case succeeded
    /// Hold the lane until the user acts.
    case park(ParkReason)
    /// Terminal failure, surfaced to the user.
    case failed(TerminalReason)
}

/// Outcome of a read-back.
package enum VerificationOutcome<Response: Sendable>: Sendable {
    /// The effect is present.
    case present(Response)
    /// The effect is absent; the remote step may be retried.
    case absent
    /// The read-back itself failed; retried under the same policy.
    case indeterminate(FailureClass)
}

/// A kind of durable, resumable work. Implemented by the subsystem that owns the work.
package protocol IntentKind: Sendable {
    /// Persisted state.
    associatedtype Payload: IntentPayload
    /// Steps.
    associatedtype Step: IntentStep
    /// Responses of remote steps (an enum when steps call different endpoints).
    associatedtype Response: Sendable
    /// Stable identifier.
    static var id: IntentKindID { get }
    /// Retry profile for the central policy.
    static var profile: RetryProfile { get }
    /// The first step of a new intent.
    static var initialStep: Step { get }
    /// Placement of each step.
    func placement(of step: Step) -> StepPlacement
    /// Ordering scope.
    func lane(for payload: Payload) -> Lane
    /// Runs a local step inside the fenced transaction.
    func runLocal(_ step: Step, _ payload: Payload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<Step, Payload>
    /// Performs the one request of a remote step from committed payload only.
    func runRemote(_ step: Step, _ payload: Payload, trace: TraceID) async throws(RemoteFailure) -> Response
    /// Records a remote response inside a fenced transaction.
    func record(_ step: Step, _ response: Response, _ payload: Payload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<Step, Payload>
    /// Maps a definitive rejection to its meaning for this step (already done, or failure).
    func interpret(_ rejection: ErrorCode, at step: Step) -> RejectionMeaning
    /// Read-back for `.readBack` steps and for outcome-unknown non-idempotent steps.
    func verify(_ step: Step, _ payload: Payload, trace: TraceID) async -> VerificationOutcome<Response>
    /// Whether the store now shows the effect awaited by an `.observation` step.
    func isObserved(_ step: Step, _ payload: Payload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    /// Where a remote step resumes after a failed attempt, a restart or a handover (4.4).
    func resumption(of step: Step) -> Resumption<Step>
    /// Whether any step of this kind can park waiting for the user (lint L13).
    static var userParking: UserParking { get }
    /// Who answers a definitive failure, asked in the failing transaction (CR-W7-9; default `.awaitsUser`):
    /// `.awaitsUser` keeps the intent failed until retried or cancelled (C54); `.handledByOwner(discarding:)`
    /// means the kind told the work's owner in this transaction, so the engine removes the intent as a cancel
    /// does, together with the named intents that have no frozen bytes, and the lane moves on.
    func failing(_ payload: Payload, because reason: TerminalReason, in txn: inout WriteTransaction)
        throws(StoreFailure) -> FailureHandling
    /// Runs once the transaction in which `record` of `step` ended the intent (succeeded or failed) committed,
    /// never after one that rolled back (default: nothing). State the intent kept outside the store (the
    /// profile photo's staged picture) is released here, never inside `record`: a commit refused after a file
    /// was deleted would leave a live intent without its file (C-17).
    func recordedEnd(of step: Step, _ payload: Payload)
}

/// Where an interrupted remote step resumes.
package enum Resumption<Step: IntentStep>: Sendable, Hashable {
    /// Resend exactly the committed bytes (transaction-ID PUTs, membership POSTs, key uploads).
    case resendCommittedBytes
    /// Go back to an earlier step and rebuild the bytes from the latest server copy (shared-document
    /// PUTs, whose frozen bytes are valid only against the base they were merged with, attack R1-IC-07).
    /// The step may be an earlier check step when the kind's precondition lives there: EI 1.28 resumes
    /// its secret-storage writes from their check step, so a lost response is never resent without
    /// re-running the check (attack R2-INTEGRITY-10).
    case rebaseFrom(Step)
}

/// Whether a kind can wait for the user.
package enum UserParking: Sendable, Hashable {
    /// No step returns `.park(.interactiveAuthRequired)`, `.park(.blockedByPolicy)` or
    /// `.park(.documentNeedsAttention)`.
    case never
    /// Some step may.
    case mayPark
}

/// Ordering scope of an intent.
package enum Lane: Sendable, Hashable {
    /// No ordering constraint.
    case independent
    /// Strictly serial with others of the same key.
    case serial(LaneKey)
}

/// Keys of serial lanes. Each key has a `LaneClass`; a parked head blocks only its own lane, and
/// `automatic` lanes admit only kinds with `userParking == .never` (lint L13), so nothing that every
/// outbound operation waits for can sit behind a dismissed password prompt (attack R1-IC-02).
package enum LaneKey: Sendable, Hashable {
    /// Room events of one room, in send order (userInteractive: a policy-blocked send parks in order, C69).
    case room(RoomId)
    /// Call signalling of one call, ordered among itself and never behind a parked room message (ES 1.6.4).
    case call(RoomId, CallID)
    /// In-room verification events of one room, in send order and never behind a parked room message (EI 1.18,
    /// 1.24; userInteractive, as DC's room-event send kind runs on it; CR-W7-9).
    case verification(RoomId)
    /// Edits of one shared server document (m.direct, push rules, a state key) (userInteractive).
    case sharedDocument(SharedDocumentKey)
    /// User-driven account security operations: identity operations, device deletion, password change,
    /// deactivation (userInteractive).
    case accountSecurity
    /// The user's own profile: display name, picture, time zone and the other profile fields, in the order they were
    /// made (userInteractive). A lane of its own, so a profile edit never waits behind an identity operation, a password
    /// change or a device's removal: an identity upload that waits for the person (a sign-in by SSO whose upload asks
    /// for authentication) or that the server keeps refusing held every Settings edit with no word (K11, 2026-11-18).
    case profile
    /// Renames of this account's devices, in the order they were made (userInteractive). A lane of its own: a rename asks
    /// for no authentication and touches no identity, so it never waits behind an identity operation, a password change
    /// or a device's removal.
    case deviceRenames
    /// A server administrator's locks and suspensions of other users, in the order they were made (userInteractive). A
    /// lane of its own, for the same reason.
    case administration
    /// The identity gate: the rollback-marker confirmation only (automatic, EI 1.7).
    case identityGate
    /// Cross-signing signature uploads after verification (automatic, EI 1.24).
    case signatureUploads
}

/// Whether a lane may hold kinds that park on the user.
package enum LaneClass: Sendable, Hashable {
    /// Only `userParking == .never` kinds.
    case automatic
    /// Any kind; its parked head is visible as "needs your attention" with the lane's waiting count.
    case userInteractive
}

/// What a definitive rejection means for a step.
package enum RejectionMeaning: Sendable, Hashable {
    /// The effect already exists (e.g. already joined); record success.
    case alreadyDone
    /// A real failure, surfaced.
    case failure
}

/// Whether an awaited effect has appeared.
package enum ObservationState: Sendable, Hashable {
    /// Seen; the intent succeeds.
    case observed
    /// Not yet.
    case notYet
}

/// Why an intent waits for the user.
package enum ParkReason: Sendable, Hashable {
    /// User-interactive authentication.
    case interactiveAuthRequired
    /// The trust policy blocks it (C69).
    case blockedByPolicy
    /// The session ended; resumes after sign-in on the same device.
    case signedOut
    /// The account is locked or suspended; only the refused intent parks, and it resumes when the
    /// restriction lifts (5.1; CR-W0-17) or the user retries.
    case accountRestricted
    /// A dependency failed.
    case dependencyFailed(IntentID)
    /// The store cannot be written (corruption); resumes after repair.
    case storageUnavailable
    /// A shared-document edit must change an entry the server's current value does not let Fabric
    /// decode (C22 forbids writing then; DC 13.2).
    case documentNeedsAttention(SharedDocumentKey)
    /// A kind with a connectivity bound (`IntentKind.connectivityBound`: the room's sends and redactions, one hour)
    /// waited past it from the act, on the machine's continuous clock carried across restarts (`intent_bound`, DC 5.1;
    /// never the homeserver's clock or a wall clock that can be set), without going out: it is held until the
    /// user chooses Send Now (a reopen, which starts a new hour) or Delete (a cancel, under the transmission marker's
    /// rule). The engine gates every remote step of a bounded intent that comes out of a wait (its first look, the path
    /// returning, a retry's backoff ending), never a step that follows its own progress, and holds an intent that waits
    /// for the path with a timer when the rest of its bound has run. Kinds bounded so: room sends and redactions,
    /// membership, room creation, room state and picture, room administration, and edits of a room's state documents (by lane key,
    /// `IntentKind.connectivityBound(onKey:)`); not profile edits or the profile picture yet, whose lane
    /// (`accountSecurity`) a held head would block for every later security operation with no line to show it. An
    /// intent whose hour passed while the engine knew the connection to work (it waited behind a held one, a slow
    /// server) is not held. A typing notice has a `drop` bound instead (`ConnectivityBound.drop`, 5 s): dropped, never
    /// held, once its newest state is older or was made before the engine started, unless its kind keeps it
    /// (`IntentKind.staleDisposal`: a stop is kept).
    case noConnection
}

/// Why an intent failed for good. As built it also has `localFault`, `concurrentEditing` and
/// `preconditionFailed` (CR-W4-1), `notPermittedByServer` (CR-W5-12) and `notConfirmed`: the server accepted the
/// request but the read-back does not show its effect (a signed-out device the server still lists), so the request is
/// not sent again and the user is told.
package enum TerminalReason: Sendable, Hashable {
    /// The server rejected it with this code.
    case rejected(ErrorCode)
    /// A best-effort kind ran out of attempts.
    case gaveUp
    /// The user cancelled it.
    case cancelled
}

/// Where a command came from. Part of every command's envelope (a field of the sealed payload envelope of
/// 4.2), frozen with FabricWork in PLAN W0.4, so the agent role's `CommandSubmitter` carries it from wave 0;
/// the importer keeps it on the intent payload and DC and PN read it from the intent (a parked or failed
/// intent with `.notificationResponse` raises PN's `responseNotSent` alert, PN 1.7.3, 1.8.7).
package enum CommandOrigin: Sendable, Hashable, JSONCodable {
    /// A user action in the app's UI.
    case ui
    /// A notification action (reply, Mark as Read, invite answer, call decline), with the notification's
    /// identifier (a FabricCore value; PN 1.7.10 defines its encoding).
    case notificationResponse(NotificationIdentifier)
    /// Work the agent role submits on its own behalf.
    case agent
}

/// Records actions from any process into the inbox; returns after the inbox commit.
package protocol CommandSubmitter: Sendable {
    /// Durably records a command.
    func submit(_ command: Command) async throws(CommandSubmitFailure) -> CommandReceipt
}
```

### 4.4 Execution protocol

```
command submitted (any process, inbox commit, echo visible)
  → import (owner, fenced txn): intent row(s), local echo rows, dependencies
  → local step(s) (fenced txn): e.g. encrypt with ratchet advance, persist ciphertext and txnId
       (a freezing step runs only when its request can go out at once)
       [COMMIT, durable against power loss (2.4), before anything leaves the process]
  → remote step (no txn): one request with exactly the committed bytes
       success → record (fenced txn) → next / awaitObservation / succeeded
       failure → RetryPolicy.decide → retry per `resumption` (same bytes, or rebase from an earlier
                 step) | verify | wait | park | fail
       outcome unknown + requiresVerification → verify → present: record; absent: retry
  → awaitObservation: re-evaluated on ChangeFeed records touching the payload's scope;
       deadline (ContinuousClock, recomputed after restart) → readBack
  → terminal: state row updated in the recording transaction; handles resolve; UI renders
```

- Resume: when a process acquires ownership, its `IntentEngine` loads every
  non-terminal intent and schedules it. A remote step interrupted by a crash,
  handover or failed attempt resumes per its kind's `resumption`:
  `.resendCommittedBytes` runs it again with the same committed bytes, which the
  idempotency rules of 4.5 make safe; `.rebaseFrom(step)` returns to that step
  (for shared documents: `fetchLatest`; for a kind whose precondition lives in
  an earlier check step: that check step, EI 1.28), so bytes merged against an
  old base are never resent after time has passed. A shared-document patch
  whose precondition fails in `merge` ends the step with the typed outcome
  `preconditionFailed(latest)`, returned to the calling kind, never a park
  (DC 13.2, EI 1.28). Nothing is in memory only.
- The engine never holds a transaction across `await` of a request; a remote
  step's request is issued only after the transaction that prepared it has
  committed.
- Concurrency: at most one step per serial lane, at most 8 concurrent remote
  steps per account (raised per lane class by owners in their designs), and
  every request is also subject to the coordinator's rate classes.
- Handles: `IntentHandle.outcome() async -> IntentOutcome` resolves when the
  intent reaches a terminal state or parks; it is how "create the DM, then send"
  waits for the room to exist in the store (C35, C50). `IntentEngine.watch(_:)`
  registers such a wait on the engine before it returns (`IntentWatch`, with
  `outcome()` and the non-blocking `settled`), so a caller that acts afterwards
  never races it; a stopped engine hands out watches resolved `engineStopped`
  (CR-W13-38).
- Quiescence (3.7, CR-W13-38): the engine's loop, its plans, checks and timers
  are tracked tasks of its `TimeSource`'s activity and every wait among them is
  tracked. `runUntilQuiescent()` starts the loop as a tracked root unless it
  runs, and returns once the activity is quiescent (`EngineQuiescence`:
  `waiting`, or `stopped` with the reason); it refuses (`QuiescenceRefusal`) on
  untracked clocks, for a loop `run()` started on an untracked task, and for a
  tracked caller. `stop()` ends a loop it started. The engine, the job drain and
  the command importer take their `time:` without a default; the importer's
  page size (`ImportPageSize`, 256 in production) is injectable so paging is
  tested with a handful of rows.
- Freezing just in time: a `.local(.freezesRequest)` step runs only when the
  remote step it prepares can be issued at once (lane head, satisfied path, no
  retry delay pending, dependencies done, and every readiness condition the
  kind checks among its prerequisites, such as a writable custody mirror for an
  encrypted send, DC 12.4, EI 1.7), and the remote step follows it. So an item
  waiting offline, behind another item or on a locked keychain has no frozen
  bytes and stays fully editable, and once bytes are frozen they are treated
  as possibly delivered: whether an earlier attempt reached the server is never
  known after a crash, restart or handover (nothing records it in memory that
  survives), so no later change rewrites bytes bound to that transaction ID.
  The one exception is a cancel, which reads committed data, never memory:
  the transmission marker (`intent_transmission`, DC 5.1) is written `clear`
  by the freeze (or at creation, for an intent created at a frozen remote
  step whose creator asks for it, `CreationTransmission.trackedFromCreation`:
  so far only reports; any other intent created frozen has no marker and a
  cancel answers `bytesFrozen` from its creation), `armed` by the step's `RequestStartGate` right before
  FabricNet starts a request of the frozen bytes (after admission and the
  slot, EI 1.3.1), back to `clear` when that request ends with
  `RemoteFailure.notSent` (the transport's own metrics prove no byte was
  written: no path, DNS, a refused connection, TLS, a connect timeout), and
  deleted by any other end of a started request and by a gate that finds it
  still `armed` (a crash or handover mid-request). Edits never read it.
- Readiness waits are not parks (attack R3-INTEGRITY-11). A remote step may
  first await a condition that resolves without the user (a satisfied path,
  a credential generation change, `CustodyMirror.ensure(atLeast:)` for an
  outbound crypto output, EI 1.7). Such a wait writes nothing, holds no
  transaction, and is simply repeated by whichever owner resumes the step;
  `park` is reserved for the `ParkReason` cases of 4.3, which wait for the user
  or for repair.
- Cancellation and edits: a cancel or edit command applies in place only while
  the intent has no committed bytes of a remote step (nothing can have left
  the process, whichever process owned it before). Once bytes are frozen, the
  kind decides the compensating action after the step records (for a room
  message: an edit becomes an `m.replace`, a cancel becomes "send, then redact
  with the user's consent", DC 12.7). The in-memory knowledge "a request has
  not started" is never used, because it does not survive a handover. A
  cancel of a frozen intent removes it while its transmission marker is
  `clear` (nothing of it can have left this Mac), answers `attemptInFlight`
  while it is `armed` (a request is starting or on the wire; the caller may
  ask again once it ended) and `bytesFrozen` once the marker is gone.
  A cancel that removes an intent's row while a step of it runs stops that
  step: the engine's next reconcile finds the running intent's row gone and
  cancels the step's task, which closes a request it has on the wire (an
  attachment's upload stops within milliseconds instead of running to the
  server's answer). Whatever removed the row (a cancel, a dismissal, a
  withdrawal), the step's result could no longer be recorded; a step whose own
  commit removed its row keeps its completion (`StepRunner.perform(_:unless:in:)`).

### 4.5 Idempotency keys

| Effect | Key | Retry rule |
|--------|-----|-----------|
| `PUT` with `{txnId}` (send, send-to-device, redact, ...) | `TransactionId`, generated once when the command or intent is created, stored in the payload: `fab` + 22 URL-safe base64 characters of 16 random bytes. | Resend the same bytes with the same ID. The scope is the device and the endpoint (F18), shared by the app and the agent, so a resend by either process after handover is deduplicated by the server. |
| Value-idempotent `PUT` of a single value (receipts, read markers, typing, presence) | The target key (room, type, thread). | Resend the same bytes. |
| Whole-document `PUT` (account data, state documents, push rules, tags) | The target key (room, type, state key). | Never resent after a failure, restart or handover: `resumption` is `.rebaseFrom(.fetchLatest)`, or `.rebaseFrom(check step)` when the kind's precondition lives in an earlier step (EI 1.28); the edit reads the latest copy, re-merges the typed patch, PUTs and reads back (DC 13.2, Law 16). A patch already present in the latest copy succeeds without a PUT. |
| Effect-idempotent `POST` (join, leave, invite, kick, ban, knock) | The target (room, user, membership). | Retry; `interpret` maps "already in that membership" codes to `alreadyDone`; completion by observation. |
| `POST /createRoom` | Fabric puts `app.fabric.idempotency_key` (16 random bytes, base64) in `creation_content`. | After an unknown outcome, verify by finding a joined room whose `m.room.create` carries the key before retrying, so a dropped response never creates a second room. |
| `POST /keys/upload` | Key IDs of generated keys, persisted before upload (EI). | Resend the same keys; "already exists" with identical content is success (C36). |
| `POST /keys/claim` | None needed. | Retry allowed; results commit before use. |
| Media `POST /create` then `PUT /upload/{server}/{mediaId}` | The `mxc` returned by `create`, persisted with its `unused_expires_at`. | Resend the PUT to the same media ID; `M_CANNOT_OVERWRITE_MEDIA` on Fabric's own ID means already uploaded. An ID the server let expire (`unused_expires_at` passed on the homeserver's clock, or `404 M_NOT_FOUND` on the PUT) is not resent to: the part gets a new ID from `create` once (CR-W7-26). |
| Local deduplication | `intent.idempotency_key` (kind-scoped natural key, e.g. hash of kind, Megolm session, recipient device, index) and `command_id`. | `ON CONFLICT DO NOTHING` against `intent_live_key` (4.2): the same live work is never queued twice, and a failed or cancelled row never blocks a successor. |

### 4.6 The central retry policy

One function, `RetryPolicy.decide(_:profile:attempt:idempotency:jitter:)` in
FabricCore, is used by the intent engine, the sync engine, idempotent reads
in the coordinator, and the process runtime's reads of the registry and the
ownership coordinator's attempts after a transient store failure (`mustSucceed`;
CR-W9-17, CR-W13-163). No other code chooses a delay or decides to give up.

| `FailureClass` | Decision |
|----------------|----------|
| `connectivity` | `waitForConnectivity`: on an unsatisfied path, wait until `NWPathMonitor` reports a satisfied one, then retry at once; on a satisfied path (the server refuses or does not answer connections), retry after the backoff of the profile, growing with each such failure in a row (the coordinator's own attempt for its reads, the engine's in-memory local attempt for steps), so a server that refuses connections is never retried in a hot loop. Not counted toward give-up, so a message waiting for a reachable server never gives up. |
| `outcomeUnknown` | `idempotent`: retry with backoff. `requiresVerification`: `verifyThenRetry`. |
| `rateLimited(retryAfter)` | Retry after `Retry-After` (header), else `retry_after_ms`, else 5 s, capped at 1 h. The coordinator pauses the request's operation (keyed by `RequestScope` and `OperationID`, ES 1.3.5) for every caller for that time; other operations, including those of the same rate class, continue. Not counted toward give-up. |
| `serverTransient`, `protocolViolation` (on side-effecting steps treated as `outcomeUnknown`), `storageTransient`, `storageFull` | Retry with backoff. |
| `credentialsRejected` | `waitForCredentials`: resume when the credential generation changes (owner refreshes once, single flight). |
| `sessionEnded`, `needsUser` | `park` with the specific reason. |
| `permanent` | `interpret` → `alreadyDone` records success; otherwise `fail(.rejected(code))`. |
| `ownershipLost` | `abandonOwnership`: this process stops; the intent stays pending for the next owner. |
| `storageFatal` | `park(.storageUnavailable)`. |
| `localFault` | `fail`, logged at `fault`. |

Backoff: delay = jitter × min(cap, 1 s × 2^attempt), jitter uniform in
(0, 1]. Caps and give-up per profile:

| `RetryProfile` | Cap | Gives up | Surfaced |
|----------------|-----|----------|----------|
| `mustSucceed` (key shares, signature uploads, OTK uploads, receipts, server logout) | 300 s | never on transient classes | in health after 10 minutes of failures |
| `userVisible` (joins, uploads, settings) | 60 s | never on transient classes | in the operation's own pending state; no attempt count is shown |
| `roomSend` (room event sends and redactions on a room's lane: `sync.sendRoomEvent`, `sync.redact`; CR-W12-75) | 60 s | after 8 counted attempts: the worst-case backoff before the give-up is 2 + 4 + 8 + 16 + 32 + 60 + 60 = 182 s, so with request time the message is marked unsent within the spec's recommended 5 minutes (`instant_messaging.md` 143 to 147); connectivity waits and rate limits are not counted, so a message waiting offline never gives up | as "Not delivered" with Try Again (`failed(.noAnswer)`, DC 12.3); a redaction's give-up as its refusal (DC 12.7) |
| `bestEffort` (typing, prefetch) | 600 s | after 8 attempts | not surfaced |
| `maintenance` (back-fill, pruning, backup upload) | 3,600 s | never | in settings progress |

Attempts reset when the path becomes satisfied after being unsatisfied, when
a satisfied path's primary interface changes (a VPN connecting, Wi-Fi to
Ethernet: `WorkConditionEvent.networkChanged`), on wake, and on ownership
acquisition, at most once per 60 s per intent or loop (`RecoveryResets`; a
flapping path or VPN rekey must not hold backoff at its first step, attack
R1-P11). A reset ends the pause in progress, the pause after a connection
failure on a satisfied path included, so the work is tried once at once and
falls back to its growing pace if that fails; a recovery within the minute
changes nothing, so a burst of recoveries costs each intent or loop at most
one extra try a minute. The loops that pace themselves outside the intent
engine follow the same recoveries from the process's conditions: the sync
engine and the bootstrap job (`SyncStopSwitch.retrySoon()`, which the app's
activation also sends) and the deferred-job drain (`RecoveryRequests`). Per-remote-server circuit breakers and
negative caches live in the coordinator (ES): after 3 consecutive failures
for requests that depend on one remote server (key queries and claims for its
users, its media), only that server's requests wait (30 s doubling to 1 h);
failed idempotent lookups are negatively cached (1 min doubling to 6 h).

### 4.7 Which operations are intents

| Owner | Intent kinds (at least) |
|-------|------------------------|
| DC | room event send (text, media with upload steps, reactions, edits, redactions, replies, stickers, call signalling on the call lane, EI's in-room verification events on the verification lane), state changes (a room photo is its upload, which then queues the `m.room.avatar` write, CR-W7-27), shared-document edits (m.direct, push rules, ignored users, tags, power levels, space children, secret-storage documents for EI), receipts and read markers (coalesced per room and thread), membership changes, room creation and DM opening, per-room repair, state refresh, notification gap fill (`sync.notificationGapFill`, created by PN's ledger in the batch transaction), pagination back-fill jobs, search back-fill, migration jobs. |
| EI | OTK and fallback generate-and-upload, device-key upload, key-share fan-out per session and device, withheld notices, key requests and cancellations, `m.dummy` after a wedged session, cross-signing bootstrap and reset, signature uploads, verification transitions that send, secret requests and sends, backup create, upload, restore and reset, secret-storage key changes, rollback-marker confirmation (identity gate), bulk re-decryption jobs. The post-wipe server logout is not an intent: it runs from the registry journal (4.1). |
| PN | none of its own: presenting and withdrawing notifications is the owner's reconciler converging on presented rows, not an intent (3.6), and ledger deadlines and pruning are deferred jobs (`notify.deadlinesDue`, `notify.prune`); the ledger creates DC's `sync.notificationGapFill`, and notification actions become other owners' commands. |
| ES | profile edits, device management, 3PID management, reports, admin moderation (`edge.*` kinds, ES 6.2 F-6). Call signalling uses DC's send kind on `LaneKey.call`; TURN credentials are an idempotent read with an in-memory cache, not an intent. |

---

## 5. Typed failures and explicit uncertainty

### 5.1 Network boundary

`FabricNet` classifies every request failure exactly once into
`NetworkFailure`. Classification looks at the HTTP status before the body, so
an HTML 429 or 502 from a proxy classifies correctly; the errcode refines 4xx
only.

```swift
/// Every failure of a Client-Server request (FabricAPI).
package enum NetworkFailure: Error, Sendable, Equatable {
    /// No path, DNS failure, TLS failure, or connect failure before the request was sent.
    case connectivity(ConnectivityFailure)
    /// The request may have been processed (timeout or connection loss after sending).
    case outcomeUnknown(OutcomeUnknownCause)
    /// HTTP 429 or M_LIMIT_EXCEEDED.
    case rateLimited(retryAfter: Duration?)
    /// 5xx, 52x, or an unparseable error page with a 5xx status.
    case serverUnavailable(status: Int)
    /// The token was rejected or the session ended.
    case authentication(AuthenticationFailure)
    /// 401 with UIA flows.
    case interactiveAuthRequired(UIAChallenge)
    /// A definitive 4xx answer.
    case rejected(MatrixErrorKind, status: Int)
    /// A 2xx whose body does not decode.
    case protocolViolation(ResponseDecodingError)
    /// The calling task was cancelled.
    case cancelled
    /// A Fabric bug (unencodable request).
    case localFault(LocalFault)
    /// The policy key.
    package var failureClass: FailureClass { get }
}

/// Authentication outcomes as the transport sees them; the credential layer (EI) decides the rest.
package enum AuthenticationFailure: Sendable, Equatable {
    /// M_UNKNOWN_TOKEN (either soft_logout value) or a 401 without a Matrix body, for this token generation.
    case tokenRejected(generation: CredentialGeneration, softLogout: SoftLogout)
    /// The token endpoint answered invalid_grant for the refresh token.
    case refreshRejected
    /// M_USER_LOCKED or M_USER_SUSPENDED, with the error's `error` text as the server's reason (CR-W12-72).
    case accountRestricted(AccountRestriction, reason: ServerMessage?)
    /// No credentials can be attached: the account is soft logged out, retired or logging out (EI 1.10).
    case notSignedIn
}

/// What the credential layer concluded after a rejected token (FabricAPI, produced by EI).
package enum CredentialRecovery: Sendable, Equatable {
    /// A newer token exists (another refresh or a re-read); retry with it.
    case retry(with: CredentialGeneration)
    /// This process does not own the account; wait for the owner's refresh.
    case waitForOwner
    /// The owner's refresh failed transiently with this failure; the caller's policy retries later.
    case retryLater(NetworkFailure)
    /// `soft_logout: true` (or a softly expired refresh token): re-authenticate as the same user and
    /// device; store, keys and device ID are kept (EI 1.11).
    case softLoggedOut
    /// The server destroyed the device (`soft_logout` false confirmed by `whoami`, `invalid_grant`,
    /// refresh-token reuse revocation): the store is retired read-only and byte-identical; signing in
    /// again creates a new device that salvages the old inbound sessions (EI 1.11). Nothing is deleted.
    case deviceRevoked
}
```

`URLError` codes that cannot prove the server did not receive the request
(`timedOut`, `networkConnectionLost`) classify as `outcomeUnknown` for every
request with a body or a side effect, and as `connectivity` only for idempotent
reads.

| Observation | Case | Class | Fixed policy |
|-------------|------|-------|--------------|
| No route, offline, DNS, TLS handshake, refused, before the request left | `connectivity` | `connectivity` | Wait for a satisfied path; the connectivity indicator is driven only by this class and `NWPathMonitor`. Never touches the session. |
| Timeout or connection loss after the body was sent | `outcomeUnknown` | `outcomeUnknown` | Idempotent: retry. Otherwise verify first. |
| 429 (any body), M_LIMIT_EXCEEDED | `rateLimited` | `rateLimited` | Global class pause; retry same bytes. |
| 5xx, 52x | `serverUnavailable` | `serverTransient` | Backoff; side effects verified when needed. |
| M_UNKNOWN_TOKEN (soft or hard), 401 bare | `authentication(.tokenRejected)` | `credentialsRejected` | `CredentialSource.tokenRejected` returns a `CredentialRecovery`: owner re-reads, refreshes once (single flight) and retries; reader waits for the generation change. Never deletes data. |
| `CredentialRecovery.softLoggedOut` | the recovery result | `sessionEnded` | Registry `softLoggedOut`; store, keys and device ID kept; intents park `signedOut`; resume after re-authentication on the same device and EI's continuity check. |
| `CredentialRecovery.deviceRevoked`; invalid_grant confirmed | the recovery result, `authentication(.refreshRejected)` | `sessionEnded` | Registry `retired(.deviceRevoked)`; store kept read-only, byte-identical; intents of that store never run again; "Sign in again" creates a new device. |
| `CredentialRecovery.retryLater(f)` | `f` | `f`'s class | The caller's policy for `f`; never a session end (C58). |
| `authentication(.notSignedIn)` | `authentication(.notSignedIn)` | `sessionEnded` | Park `signedOut` without a request. |
| M_USER_LOCKED, M_USER_SUSPENDED | `authentication(.accountRestricted)` | `needsUser` | Park only the refused intent `accountRestricted` (each adapter maps it to `RemoteFailure.needsUser(.accountRestricted)`, and a bare `needsUser` class parks the same, since a challenge always arrives with its reason); other lanes keep running; sync keeps polling at the maintenance profile. Visible state: `AccountRestrictionWatch` publishes `restricted` (with the server's reason) and `lifted`, to its subscribers and to the process's `RestrictionReports`; the process stores each lock in the registry (`StoredLocks`) and the app's one `RestrictionBoard` follows them (CR-W12-72). Resumption (`RestrictedWorkRelease`, CR-W0-17): a lock lifts with the first authenticated request begun after it that is answered, which reopens every restricted park at once; a suspension leaves `/sync` answering, so it lifts only when a request of a kind it refused, begun after that refusal, is answered (CR-W0-18): the owner's probe, at its start and once per maintenance cap (3,600 s), reopening the oldest restricted park, the user's Try Again of a parked item, or the same action done again after the parked item was deleted or when nothing parked; then every other restricted park is reopened at once. |
| 401 with flows | `interactiveAuthRequired` | `needsUser` | Park with the challenge; resume with auth data. |
| Other 4xx with errcode | `rejected` | `permanent` | `interpret`; else terminal failure with the code. |
| 404/405 without a Matrix body on an endpoint | `rejected(.unrecognized)` | `permanent` | Mark the capability unsupported for this server; kinds use their fallback. |
| 2xx undecodable | `protocolViolation` | `protocolViolation` | Reads: retry, `fault` log after 5; side effects: as outcome unknown. |
| Task cancelled | `cancelled` | none | No retry; logged at `debug`. |

### 5.2 Storage boundary

```swift
/// Every storage failure, classified at the FabricSQLite boundary (FabricStore).
package enum StoreFailure: Error, Sendable, Equatable {
    /// The stored generation differs from this writer's.
    case fenced(expected: OwnershipGeneration, found: OwnershipGeneration)
    /// The stored sync position is not the one the batch was requested from.
    case positionMoved
    /// SQLITE_FULL or ENOSPC.
    case diskFull
    /// SQLITE_IOERR_* with the extended code.
    case io(code: Int32)
    /// SQLITE_BUSY or SQLITE_LOCKED after busy_timeout.
    case busy
    /// Database-level corruption (SQLITE_CORRUPT, SQLITE_NOTADB).
    case corrupt
    /// One row is unreadable: unknown enum code, failed sealed-blob authentication, undecodable JSON.
    case corruptRow(RowLocation)
    /// A derived table failed its integrity check.
    case corruptProjection(ProjectionName)
    /// A schema module is newer than this build.
    case schemaTooNew(SchemaVersion)
    /// The sealing key is not available now.
    case sealingKeyUnavailable(Unavailability)
    /// A constraint failed: a Fabric bug.
    case constraint(ConstraintName)
    /// A projection marked an input of an earlier stage: a Fabric bug.
    case projectionOrder(ProjectionName)
}
```

| Case | Class | Fixed policy |
|------|-------|--------------|
| `fenced` | `ownershipLost` | Writer revoked; owner components torn down; never retried by this process. |
| `positionMoved` | `localFault` | Drop the batch, `fault` log, re-request from the stored position. |
| `diskFull` | `storageFull` | Roll back; `StorageHealth.diskFull` visible; sync, imports and intents pause; resume when free space exceeds 200 MB (checked every 60 s and on user action). A command that cannot be written to the inbox returns `CommandSubmitFailure.diskFull` and the UI keeps the text in the composer. Nothing is deleted. |
| `io` | `storageTransient` | Roll back; retry 3 times with backoff; then `StorageHealth.ioFailure` and pause. Two kinds of read retry without pausing, on the `mustSucceed` backoff, since no owner exists yet to pause: the process's read of the registry's account set (CR-W9-17), and an ownership attempt's registry row, binding and lease reads and its owner's first store work (3.3, PN 1.3.2; CR-W13-163). The attempt's store failures show `storageUnavailable(.unavailable)` (a full disk `.full`); its registry row failures are logged only, like the account set's. |
| `busy` | `storageTransient` | Readers, inbox, registry (an ownership attempt's registry, binding and lease reads and its owner's first store work included, 3.3; CR-W13-163): retry after backoff. On a fenced writer's `BEGIN IMMEDIATE`: `fault` log (only another writer could cause it) and retry. WAL checkpoints never run on the writer connection and never inside a commit (`wal_autocheckpoint = 0`): the writer's background checkpointer runs `PASSIVE` passes on its own connection between transactions (DC 2.1, CR-W5-1), and `TRUNCATE` runs only from the compaction job on a separate connection with `busy_timeout = 0`, whose busy result is `JobOutcome.checkpointDeferred` (retried at the next compaction, never a fault): readers in other processes are invisible to the owner, so a checkpoint must never wait for them (attack R1-IC-13). |
| `corrupt` | `storageFatal` for a `salvageReadOnly` file; `storageTransient` for a `recreate` file (2.4) | `salvageReadOnly` (account store, inbox, registry): `StorageHealth.corrupt`: stop sync and encrypted sends; read-only salvage UI offering key export and sign-in as a new session. Never deleted automatically. `recreate` (`agent.sqlite`, `ui.sqlite`): the file's writer closes it, renames it aside (`<name>.corrupt-<n>`, kept), creates it empty, logs `fault`, and runs its owner's rebuild (PN 1.10.2 for agent status; ES 1.8.14 for UI state), so a torn bookkeeping file never stops notification delivery (attack R2-INTEGRITY-05). |
| `corruptRow` | `localFault` | Per-row isolation: the row renders as a placeholder or is skipped by its query, never read as absent; repair job if derivable. |
| `corruptProjection` | `storageTransient` | Drop and rebuild that projection in the background; its feature reports partial coverage meanwhile. Before an owner exists (an ownership attempt's binding read or its owner's first store work) nothing rebuilds it, so the attempt shows `storageUnavailable(.corrupt)` and waits for a change, never for a backoff (3.3; CR-W13-163). |
| `schemaTooNew` | `storageFatal` | Read-only for this build; never written or deleted. |
| `sealingKeyUnavailable` | `storageTransient` | Wait; retry on unlock, wake and user action; never writes placeholders or new keys. An ownership attempt waits for those signals too, never for a backoff (3.3; CR-W13-163). |
| `constraint`, `projectionOrder` | `localFault` | `fault` log; room savepoint rollback plus quarantine during sync; intent failure elsewhere. A batch never aborts over server data, because ingestion writes are upserts by natural identity. |

### 5.3 Secret store boundary (contract; EI implements)

```swift
/// A secret-store read never collapses "unavailable" into "absent" (C6, C29, C56, C99).
package enum SecretRead: Sendable {
    /// The item exists.
    case present(SecretBytes)
    /// The store answered that no item exists.
    case absent
    /// The store could not answer now.
    case unavailable(Unavailability)
}
```

Only `absent` for every session secret together with an absent store
directory means "no session". Every other combination is a defined recovery
state of EI's design; none deletes or overwrites data automatically.

### 5.4 No automatic destruction

Deleting a store, a key, a token, a backup or a whole cache requires a
`DestructiveConsent` value (declared in FabricCore; every destructive API in
FabricStore, FabricAccount, FabricE2EE and FabricMedia takes one), which only
the user's explicit confirmation flow in FabricPresentation constructs (lint
L5: its initialiser is called nowhere else). Dismissing a dialog never
constructs one. Logout is the one flow that deletes data, through EI's journal
(C30, C59, C66). These are not destruction and need no consent: eviction
of re-downloadable cache entries within their configured budgets (media,
evictable timeline pages that the server still holds, DC 16), deletion of
Fabric's own temporary files (staging, spilled response bodies, decrypted temp
files) after their owner finished or when a new owner empties
`staging/spill/` (2.1), the undo of an account creation interrupted before
its creation transaction committed (its `creating` registry row, its
sealing-key item and its store files, which then hold only the schema, the
metadata and at most the binding: nothing sealed, no token, no user data; EI
1.7, 1.9), and
the recreation of a corrupt file whose `CorruptionPolicy` is `recreate`
(2.4, 5.2), whose damaged copy is renamed aside and kept, so nothing is
destroyed.

### 5.5 Explicit uncertainty

Every boundary that reports a server-derived or externally sourced fact
returns an enum that keeps unknown, unavailable and absent apart. `Optional`
return types are not allowed on repository queries, credential and
secret-store reads, capability lookups, or crypto-state lookups (lint L3 scans
`Repositories/`, `Credentials/`, `Capabilities/` and `CryptoState/` folders for
`-> ...?`).

```swift
/// What a boundary knows about a fact (FabricCore). The cases are never collapsed.
package enum Knowledge<Value: Sendable>: Sendable {
    /// Observed from an authoritative source.
    case known(Value)
    /// An authoritative, complete source showed there is no value.
    case confirmedAbsent
    /// Not observed yet, or only from incomplete data.
    case unknown(UnknownReason)
    /// The source could not answer.
    case unavailable(Unavailability)
}

/// Why a fact is unknown.
package enum UnknownReason: Sendable, Hashable {
    /// Nothing loaded yet.
    case notYetLoaded
    /// Only a partial view exists (lazy-loaded, windowed).
    case partialData
    /// The server omitted an optional field.
    case notReportedByServer
    /// Continuity was lost after the last observation.
    case staleAfterContinuityLoss
}

/// Why a source could not answer.
package enum Unavailability: Sendable, Hashable {
    /// Locked.
    case locked
    /// Needs user interaction not allowed here.
    case interactionRequired
    /// Access denied.
    case denied
    /// Another transient status, with its OS code.
    case transient(code: Int32)
}

/// Whether a collection is complete.
package enum Completeness: Sendable, Equatable {
    /// Complete as of the commit that established it.
    case complete(asOf: CommitSeq)
    /// Partial.
    case partial(UnknownReason)
}
```

Mandatory specific enums (owner in parentheses); each replaces what would
otherwise be a `Bool` or an `Optional`:

| Fact | Cases | Owner |
|------|-------|-------|
| Room encryption | `unknown`, `unencrypted(confirmedBy: SnapshotRef)`, `encrypted(settings)`; once encrypted, never leaves that case (C62, C86) | DC |
| Member list | `Completeness`; partial after any gap or continuity loss (C17, C85) | DC |
| One-time key counts, fallback keys | `Knowledge<...>`; absent field is `.unknown(.notReportedByServer)`, never zero (C36) | EI |
| Own identity | `loading`, `noIdentity`, `thisDeviceUnverified`, `verified`, `identityChanged` | EI |
| Device list per user | `fresh(asOf: CommitSeq)`, `dirty`, `neverQueried`, `failing(consecutiveFailures:)` | EI |
| Undecryptable reason | closed enum with `unknown` last | EI |
| Unread count | `exact(n)`, `atLeast(n, UnreadUncertainty)` with causes `gap(GapID)`, `ownReceiptUnknown`, `undecryptable(count:)`, `rulesChanged` (DC 11.3) | DC |
| View freshness | `live`, `catchingUp`, `offline`, `neverLoaded` | DC |
| Search coverage | per room: indexed, waiting for keys, not fetched, failed | DC |
| Connectivity | `online`, `pathUnsatisfied`, `serverUnreachable`, `unknown` | ES |
| Delivery health | `healthy`, `degraded(DeliveryProblem)` | PN |
| Custody | `usable`, `waitingForKey`, `keyMissing`, `retired(reason)` | EI |
| Storage health | `healthy`, `diskFull`, `ioFailure`, `corrupt`, `readOnly(SchemaVersion)`, `waitingForKey`; a store compaction cannot bring under its budget (nothing more is evictable) is not a health state but the compaction record's `BudgetStanding.overBudget(reached:commit:)`, read through `StorageReport` and shown in settings with the per-class breakdown (DC 16, CR-W12-20) | DC |
| Event age at receipt | `Knowledge<EventAge>`, clamped as in 3.7 | DC |
| Capability support | `supported`, `unsupported`, `unknown` | ES |

Every degraded state is visible: the UI renders it, and while the app is
closed the agent posts a single health notice per account (PN). No
loop fails silently (Law 15).

---

## 6. Concurrency rules

### 6.1 Isolation map

| Component | Isolation | Executor |
|-----------|-----------|----------|
| `FencedWriter` (one per owned store per process) | actor | dedicated serial dispatch queue (island file, F13) |
| `StoreReader` pool (app 4, agent 1, host 2 connections) | actors | one dedicated serial queue each |
| `InboxWriter` | actor | dedicated serial queue |
| `SyncEngine`, `IntentEngine`, `CommandImporter`, `PresentationReconciler`, deferred drains | actors | default; lanes and steps are child tasks |
| `RequestCoordinator`, `CredentialStore`, `TokenRefresher` | actors | default |
| `OwnershipCoordinator` | actor | lock waits on a dedicated `Thread` |
| `KeyCustodian` (EI) | actor | blocking Keychain calls on a dedicated `Thread` with deadlines (EI K2) |
| `AccountRuntime` | actor, root of the account's task tree | default |
| Crypto (`FabricE2EE`) | no actor state that outlives a transaction; state-changing APIs take `inout WriteTransaction` and run synchronously on the writer's queue; bulk Megolm decryption fans out through `@concurrent` functions over immutable, version-stamped inputs outside transactions (the prepare stage, re-decryption job chunks) | writer queue; global concurrent for fan-out |
| JSON parse, normalisation, HTML parse, text layout, image decode, search tokenisation | `@concurrent` functions | global concurrent |
| View models, attention publishing | `@MainActor` (target default) | main |
| `WebRTCCallEngine` (ES, app only) | `@MainActor`: the single isolation domain that may own WebRTC objects and their `NSView` renderer (ES E2, E6); it issues only WebRTC API dispatches, capture, codecs and network run on WebRTC's own threads, and a main-thread interval it causes is a signpost and report figure (declared exception to 6.2; no stall detector exists, CR-W13-141) | main |

### 6.2 The main thread

- The main actor applies precomputed diffs, assigns prepared text and decoded
  images, handles input, runs SwiftUI forms. It never runs SQLite, JSON
  parsing, crypto, Keychain calls, file I/O, image decoding, off-screen layout,
  `flock` waits, or network waits.
- Enforced structurally: data-core, crypto, store and network APIs are
  actor-isolated or `@concurrent` and `async`, so a main-actor caller can only
  `await` them; UI targets cannot import SQLite3, CommonCrypto or Security (G5);
  every CPU-heavy free function is `@concurrent` (lint L7 for names containing
  `parse`, `decode`, `decrypt`, `layout`, `measure`, `index`).
- Launch does no blocking network I/O and no decryption before the first frame;
  the first frame comes from one indexed query of persisted summaries (C83).
  The sealing-key read runs off-main with a 50 ms budget, after which rows that
  need it render placeholders until it arrives.
- Tests count, never time, the main thread (docs/TESTING.md rule 4,
  CR-W13-99): a test fails when a store, crypto, network, decode or Keychain
  call runs on the main actor, and catch-up reaches the interface as at most
  one application per frame (per-frame counts of the hand-driven frame
  source). The probe is the counting reader in front of a model's snapshot
  reads, which counts a read started on the main thread, with the composer's
  typing counts and the timeline's `LayoutWorkMeter`; crypto, network and
  Keychain calls stay fenced structurally (G5) (CR-W13-141). A
  main-thread interval over 16 ms or 100 ms is recorded with a signpost (7.5)
  and in the release report (9.1); it fails no test.

### 6.3 Per-room serialization and stale work (Law 19)

- Every commit of any kind goes through the store's single writer, so commits
  to a room are serialized by construction.
- Asynchronous room work (pagination, repair, context fetch, member fetch)
  captures what it expects at start: the room's `room_epoch` (DC bumps it on
  every structural reset: repair, membership epoch change, continuity loss)
  and the specific target (the gap row it fills, the member-list version). Its
  commit body checks both inside the transaction and returns
  `JobOutcome.discardedStale` without writing if either changed. Cancellation
  by the owner (view closed, room switched) saves work; the commit check
  guarantees correctness even if cancellation arrives late.
- Room sends are serialized by the intent lane `.serial(.room(id))`.
- At most one pagination per room and direction is in flight (DC); layout
  callbacks never issue requests.

### 6.4 Structured concurrency and resource ownership (Law 20)

- Every task has one owner: children of `AccountRuntime`, of an engine, or of a
  view model. `Task {}` and `Task.detached` appear only in allowlisted root
  files (lint L8); everything else uses task groups, `async let` or child tasks
  of a stored root.
- Every subscription (`ChangeSubscription`, OS observers, notification
  observers) is owned by an object that cancels it in `deinit` (main-actor
  types use isolated deinit).
- Handles with release semantics are `~Copyable` (`OwnershipLease`, file locks)
  or owned by an actor that closes them in `deinit`.
- Logout and ownership loss cancel the affected task tree, close writers, then
  release locks.
- Resources are counted, not weighed (CR-W13-27). `ResourceCensus`
  (FabricCore) is one instance per composition, built by the composition root
  over its `TimeSource.activity` and carried as `RuntimeEnvironment.resources`;
  it is never a global, so parallel in-process tests count only their own
  objects. It holds named `LiveCounter`s (one relaxed atomic per open; a
  close is a sequentially consistent compare-exchange of the count followed
  by a sequentially consistent read of whether a wait is parked, and takes a
  lock only when one is (CR-W13-70); a close with nothing open is an
  imbalance, never a negative count; `LiveCounter.untilLive(atMost:)` is the
  event wait a test uses for objects that end after their owner went, ended
  by the close that makes the count), `LiveToken`s (counted from init to
  deinit, for sites with an owner object) and `HeldBytes` meters (`current`,
  `peak`, `resetPeak()`, at chunk granularity; faulty amounts are
  imbalances). Sites naming the same `CensusName` share one counter or
  meter. Beside them, `tally(_:)` gives named `RunTally`s (CR-W13-145): the
  runs and steps of each key of some kind of work, here every SQLite
  statement by its SQL text (`sqlite.runs`, reported by each statement's
  first step and the end of its run), recorded only between a test's
  `start()` and `stop()` and never part of a snapshot; outside a recording a
  report is one uncontended lock and builds no key, so it ships in release
  and a launch test asserts the exact statements a path runs. `snapshot()` reads the live tracked tasks of the activity
  (`uncounted` when untracked, as in production), every counter, every
  meter's bytes and imbalances, and the meters' peaks;
  `difference(from:)` lists every measure that moved, ignores peaks, and
  refuses a snapshot of another census. It ships in release, so leak and
  growth checks assert exact differences after N operations or N simulated
  hours through the production composition, never a footprint (owner
  decision 18). Its choke points (CR-W13-70) take the census as a parameter
  whose default, `ResourceCensus.standalone()`, is a census nobody reads,
  for objects built outside a composition. Every composition root
  (`AppProcess` over `AppSystem.census`, `AgentRuntimes` once per episode,
  `HostEnvironment`) builds one census and passes it to its coordinator and
  transport (which makes its collectors' `net.responseBody` and `files.open`
  there when it is built, so both show before the first request) and as
  `RuntimeEnvironment.resources`; the runtime passes that
  census to every account object it builds (feed, writer and checkpointer,
  readers, lease acquisitions, store creation, the salvage opening of a
  retired store, reconciler, ledger timer, the ledger's catch-up rankings
  through `LedgerConfiguration.census`, the sync engine's and the bootstrap's
  cursors (a bootstrap chunk discards its head, so its cursor's meter never
  holds a to-device event), the send context, the import job, compaction's checkpoints and
  media), the app's account surface builds its feed and its relay's watched
  feed over it, and `ChangeFeed.census` carries it to what is built over a
  feed: the `ModelTasks` of the live queries, the timeline, room list,
  member, thread, reader, typing and server-notice models, the account
  session, its settings, calls, verifications and migration progress.
  Left standalone on purpose, so a composition's counts do not include
  them: the `SharedDatabase` files (the registry, pending logouts, device
  preferences, agent status, UI state, drafts and the inbox), which every
  composition opens on a standalone census (the `census:` parameter of
  `SharedDatabase.open`, `AccountRegistry.open` and `PendingServerLogouts.open`
  serves a test that counts a simulated process's `registry.sqlite`
  connections, CR-W13-112); FabricAccount's one-shot reader pools (logout planning, guest
  reads, binding and creation recovery), opened and closed within one call
  by code that receives no environment; the agent's `StartupMachine` bounds
  (`tasks.abandoned`), which run before the first episode's census exists;
  `Migrator`, which no composition builds; and the `ModelTasks` of the
  window shell (built before the composition), the sign-in and form sheets
  and FabricUI's view controllers, which receive no feed. Live counters: `sqlite.connections` and `sqlite.statements`
  (FabricStore's `ConnectionOpener` hands `sqliteCounting(texts:)`, an
  internal function of `ResourceCensus` it calls once per opener, to
  `SQLiteConnection`, which counts itself and every statement from
  prepare to finalisation, and reports every statement run to the
  `sqlite.runs` tally, CR-W13-145), `sqlite.statements.cached` and
  `sqlite.statementTexts` (the statements the connections' caches hold, and
  the SQL texts the connections of one opener cache between them, so a
  pool's readers count a text once whichever of them first served it;
  CR-W13-133), `feed.subscribers` (`ChangeFeed`), `net.inFlight`,
  `net.singleFlight`, `net.negativeCache`, `net.admissionWaiters` and
  `net.deadlineWatches` (`RequestCoordinator`, from
  `CoordinatorConfiguration.census`), `timers.clockSleepers` and
  `timers.systemSleep` (an `OpenedClock` made with `counted(in:)`; the
  process-wide `SystemSleep.armedTimers` stays), `tasks.modelTasks`
  (`ModelTasks`, spawn to the operation's return, also after its model
  went), `tasks.abandoned` (`AbandonableWork` roots until their blocking
  call returns), `leases.tracked` (`LeaseCensus`), `deadlines.ledger`
  (`LedgerDeadlines`' schedule in `CountedEntries`),
  `cache.decodedImages.entries` and `cache.media.entries` (`DecodedImageCache`,
  `DiskMediaCache`), `work.engineSnapshots` (`IntentEngine`'s scheduling
  snapshots, from the read to the end of their reconcile), `files.open` (`ResponseCollector`'s spill and download
  files, `FileAttachmentSink`, decrypt-for-upload's `PlaintextFileSink`) and `host.controlLines` (FabricHost's
  `ControlLoop`). The app role adds `app.accountSurfaces` (an account surface from its open
  to its `close()`) and `app.accountHelpers` (an opened account's relay,
  call work and media, from their start until the account's session is
  dropped or the app quits). Held-amount meters: `crypto.attachmentChunks`
  (`AttachmentCipher` and FabricAPI's `StagingStream`, two chunks at most),
  `cache.decodedImages.bytes`, `net.responseBody` (the body held up to the
  delivery that passes the spill threshold), `e2ee.keyExportReader` and
  `e2ee.importSessions` (`ImportKeysJob`), `sync.toDevicePortions`
  (`SegmentCursor`, one portion), `notify.liveScanRows` (one page of the
  reconciler's scan), `notify.rankerViews` (`FinalSegmentRanker`) and
  `work.engineSnapshotRows` (the live rows of the intent engine's scheduling
  snapshots, counted per `LiveRowBuffer` storage so a copy-on-write copy of a
  snapshot's rows counts too, while a plain array built from the rows is not
  counted, and the waited-for headers a reconcile keeps beside its snapshot,
  CR-W13-90); the last five count items,
  not bytes. `HeldAmount` is the holding of a value
  owner (a cursor, a ranker) released when its last copy goes. Layout work
  is counted outside the census, on the `LayoutWorkMeter` the text engine's
  caller passes (FabricTextLayout: typesettings, formulas, fonts, and the
  timeline's rows measured and typeset; production's `UnmeteredLayout` counts
  nothing, CR-W13-141).
  `StoreRowCensus` reads the rows of every table of a store from
  `sqlite_schema` in one snapshot; `StoreRowDifference.excluding(_:)` takes
  out only the append-only tables a test allows with their exact delta.
- Every long-running loop (sync engine, intent engine, command importer,
  presentation reconciler, deferred drains, watchdog) is a `SupervisedLoop` child of
  `AccountRuntime`. A loop cannot end without a typed `LoopExit`; the
  supervisor (PN) restarts `.failed` exits with `RetryPolicy` backoff
  (`mustSucceed` profile), persists no failure state across loop restarts
  (the one persisted count is across process deaths: a process that dies on
  every attempt at the same response resets every in-memory supervisor, so PN
  counts consecutive agent process deaths while owning at one sync position
  without a committed final segment, in `agent.sqlite`, a count and never an
  instant; after three it raises the delivery problem `catchUpKeepsFailing`
  and stops acquiring that account until the position or the build changes,
  PN 1.10.2, attack R3-PERFORMANCE-08), and
  publishes liveness that the watchdog (PN) compares with each loop's
  expectation (C2, C16, C52). For sync, progress is the latest of: a committed
  segment, a completed request, or response bytes received (the coordinator
  reports bytes per request trace). The loop is restarted only when none of
  these happened for twice the request's current deadline of awake time on a
  satisfied path (first-byte deadline before the first byte, idle deadline
  after it, ES 1.2.1), so a response that is still arriving is never cut by
  Fabric (attack R1-P2).

```swift
/// A long-running loop owned and restarted by `AccountRuntime` (FabricRuntime, Law 15).
package protocol SupervisedLoop: Sendable {
    /// Stable name used in logs and health.
    static var name: LoopName { get }
    /// Runs until cancelled or a typed exit; reports liveness after each unit of progress.
    func run(liveness: LivenessReporter) async throws(LoopExit)
}

/// Why a supervised loop stopped.
package enum LoopExit: Error, Sendable, Equatable {
    /// This process lost ownership; the runtime moves the account to `observing`.
    case ownershipLost
    /// The session ended; work parks and the UI offers sign-in on the same device.
    case sessionEnded
    /// Storage cannot be written; health stays degraded until space is freed or repair runs.
    case storageUnavailable(StoreFailure)
    /// Any other failure: restarted with backoff, logged at `error`, never persisted.
    case failed(FailureClass)
}
```

In the headless role every run-loop callback runs inside an `autoreleasepool`,
because that run loop rarely turns and drains no pool of its own: timer
firings, signal handlers, distributed notifications, safety passes,
`notificationSettings()` and `deliveredNotifications()` calls, reconciler
passes and `LedgerDeadlines` firings (ring re-alert decisions included), not
only batches (PN 1.2.4, PN-B27; attack R2-PERFORMANCE-08).

### 6.5 Sendable boundaries

- Values crossing isolation are `Sendable` structs and enums. Repository
  results are immutable value pages; no reference to a mutable model crosses.
- Non-`Sendable` platform objects (`CTLine`, `NSAttributedString`, views) stay
  on the main actor; when produced off-main they are returned once with
  `sending` from a `@concurrent` function and cached only on the main actor.
- Task groups erase typed errors; fan-out code maps back with
  `rethrowTyped(as:)` (FabricCore) so signatures keep typed throws.

### 6.6 Backpressure and coalescing (Law 21)

| Point | Mechanism |
|-------|-----------|
| Sync | Pull-based: the next request is issued after the final segment committed. A slow disk slows syncing; the body is parsed as a stream and applied in bounded segments (2.2), so memory is bounded by one segment or one state part of an oversized room, not by the response or by the largest room (attacks R1-P3, R2-PERFORMANCE-01). |
| Store to UI | `ChangeSubscription` coalescing; one UI application per frame per view model. |
| Ephemeral data | Typing and presence are latest-value maps in memory (DC), published at most once per frame (presence once per second); never written per event. Receipts are coalesced per (user, type, thread) per batch. |
| Requests | Coordinator rate classes and per-class concurrency; single flight per key. |
| Bulk work | Deferred jobs in chunks under a 50 ms per-transaction budget, yielding to sync and sends. A sync segment transaction targets under 200 ms; a large catch-up is split into segments by `SegmentBudget` (2.1), not by any server limit (classic `/sync` has none for rooms or to-device). |

---

## 7. Observability

### 7.1 Loggers

One subsystem for every process: `BuildIdentity.bundleIdentifier` (default
`app.fabric.mac`), a generated constant, not `Bundle.main`, so the app, the
agent, the host and tests log under one predicate:
`log stream --predicate 'subsystem == "app.fabric.mac"'`.

```swift
/// Fixed log categories (FabricCore). One per area; owners use their own.
package enum LogCategory: String, Sendable, CaseIterable {
    /// Process start, first frame (ES, PN).
    case launch
    /// Locks, generations, handover (PN, DC).
    case ownership
    /// Store open, transactions, health (DC).
    case store
    /// Schema steps and data jobs (DC).
    case migration
    /// Sync requests, batches, positions, gaps (DC).
    case sync
    /// Timeline windows, pagination, repair (DC).
    case timeline
    /// Intents and commands (DC).
    case intents
    /// Olm, Megolm, keys, decryption outcomes (EI).
    case crypto
    /// Verification and cross-signing (EI).
    case verification
    /// Backup and secret storage (EI).
    case backup
    /// Credentials, login, logout, Keychain (EI).
    case identity
    /// Requests, coordinator, transfers (ES).
    case network
    /// Media fetch and decode (ES).
    case media
    /// Calls (ES).
    case voip
    /// Search index and queries (DC).
    case search
    /// Ledger, poster, health notices (PN).
    case notifications
    /// Push rule evaluation (PN).
    case push
    /// Agent registration, OS events, log export (PN).
    case platform
    /// Views and view models (ES).
    case ui
    /// Agent access: connections, calls, approvals (AA 13).
    case agentAccess
    /// Hover: each change of what the pointer hovers in a list, the transcript or a page of buttons, at info
    /// level, by kind and class name only, at most four lines a second (ES; `HoverTracker`).
    case hover
    /// Main-window moves, display transitions and frame requests, at notice level.
    case windowMove
}
```

`Log.<category>` exposes one `LogChannel` per case (CR-W13-134): `os.Logger`'s
five levels over Fabric's `LogMessage`, written with `os.Logger`'s
interpolation (`\(count, privacy: .public)`; `.auto` shows numbers and Booleans
and redacts the rest). Each emission is rendered once and written to the
unified log with each value under its own privacy, every text between hidden
values public; in debug builds every listening `LogTap` also gets it, with
every value in full (7.6). No `print`, `NSLog`, `os_log` C calls or file
loggers (lint L4).

| Level | Use |
|-------|-----|
| `debug` | Per-event and per-row detail; not persisted by default. |
| `info` | Request start and end (operation, status, duration), batch sizes, retry scheduling. |
| `notice` | State changes worth reading hours later: ownership acquired/released with generation and role, handover, sync mode, catch-up entered, health changes, migrations, login, logout, backup enabled. |
| `error` | Failures after classification, with the `FailureClass` and typed reason. |
| `fault` | Broken invariants: fenced writer, `positionMoved`, constraint and projection-order faults, impossible transitions. |

Retry loops log transitions, not attempts. Per-batch `info` volume is
bounded (counts, not lists). Nothing is logged per event above `debug`:
per-event outcomes (each decryption result, each UTD reason, each to-device
receipt) are `debug`; their per-batch counts per reason are `notice`, so a
5,000-event backlog writes a handful of persisted lines and never pushes the
lines around a real fault out of the unified log (attack R1-P17). A write of
events outside the stream (a `/messages` page, the notification gap fill's
included, a `/context` island, a fetch by ID, a `/relations` or thread page)
reports its decryption counts at `info`, never `notice`: a backlog behind a
`limited` `/sync` arrives as many such pages, and the batch that placed the
gap wrote its one `notice` already (CR-W13-137). A per-batch line is written
only when one of its counts is not zero: the to-device step runs on every sync
response, and an empty one writes nothing.

A value's shape reaches a line through `\(cases: value)` (`LogCases`): case
names, numbers and Booleans in clear, identifiers (`ByteIdentified`) and URLs
(host and path, never the query) hash-masked, text private, a collection as its
count, any other struct or class by its type name, and Foundation's errors by
domain and code, never their `userInfo`, which holds file paths. This is how an
error or an outcome is logged.

### 7.2 Privacy

| Value | Privacy |
|-------|---------|
| Fabric-generated random IDs (`TraceID`, `IntentID`, `CommandID`, `TransactionId`), generations, commit sequence numbers, counts, durations, enum cases, operation IDs, errcodes, `FailureClass` | `.public` |
| Matrix identifiers (user, room, event, device IDs), Megolm session IDs, server names, mxc URIs | `.private(mask: .hash)` (correlatable, not readable) |
| Other server-supplied strings that are not user-authored (error messages, homeserver URLs) | `.private` |
| Secrets and user-authored text | cannot be logged (7.3) |

The compiler enforces the `.public` row. A value is shown in clear only when it
is a `String` the call site takes from a named property (a raw value, a case
name), a `PublicLogValue`, or its shape through `\(cases:)`. A type conforms
to `PublicLogValue` only after review: its `description` holds case names,
counts, durations or Fabric's own random IDs, never an identifier, server text,
user content or bytes. `UInt8` and `Int8` do not conform, so a byte array (a
key, a key check, a store ID) never prints. Any other `CustomStringConvertible`
value takes `HiddenLogPrivacy`, which has no `.public`, so writing `.public`
for it does not compile. Lint L47 refuses a `.public` interpolation built by
printing a value: `String(describing:)`, `String(reflecting:)`, a
`description`, `debugDescription` or `localizedDescription`, a string literal
or `dump(` inside it.

### 7.3 Unloggable types

Secret-bearing and user-text values are wrapper types that do not conform to
`CustomStringConvertible`, `CustomDebugStringConvertible`,
`TextOutputStreamable` or `Encodable`, are not `NSObject` subclasses, and
implement `CustomReflectable` with no children. Passing one to a `Logger`, or
to `Log`'s `LogMessage`, which interpolates only `String`,
`CustomStringConvertible` and metatype values, is a compile error; any indirect path (`String(describing:)`, interpolation,
`dump`, an enum payload printed with an error) shows only the type name (F14).

| Wrapper | Holds | Defined in |
|---------|-------|-----------|
| `AccessToken`, `RefreshToken`, `OAuthClientSecret`, `IdentityAccessToken` | credentials (`IdentityAccessToken`: an identity server's token, CR-W2-15) | FabricCore |
| `SecretBytes` | any key material (store key, sealing keys, Olm and Megolm keys, cross-signing, backup, SSSS) | FabricCore |
| `Passphrase`, `RecoveryKeyText` | user secrets | FabricCore |
| `UserText` | every free-text field decoded from event content, profiles, topics, names; decrypted payload text | FabricCore |
| `SealedBlob`, `DecryptedPayload` | sealed and decrypted event bytes | FabricStore, FabricE2EE |

Each has one named accessor (`revealForAuthorizationHeader()`,
`revealForDisplay()`, `withSecretBytes(_:)`; user text is read by rendering, the rich-text pipeline and the L10n formatter), callable only from files listed
in `scripts/reveal-allowlist.txt` (lint L5). Secrets: the HTTP header builder,
the login and UIA body encoders, the Keychain calls, FabricCrypto, the sealing
codec. User text: FabricRichText, the outgoing content encoder (DC), the push
evaluator's `event_match` and keyword conditions (PN), room naming and
display-name disambiguation (DC), the notification body builder (PN), the
search tokenizer (DC), and FabricPresentation/FabricUI rendering. A secret
therefore cannot reach a logger without passing through a reviewed file, and
user text never reaches a logger at all; logs carry its event's hash-masked
identifier instead.

`scripts/check-unloggable.sh` type-checks every wrapper inside `os.Logger` and
`Log` and also proves that a `CustomStringConvertible` type not marked
`PublicLogValue` does not compile in a `.public` interpolation of `Log`. A
wrapper passed to `\(cases:)` compiles and shows only its type name. The list
of types it checks is taken from the code, not kept by hand: every type of a
shipped module with a stored member or enum case that names `SecretBytes`, a
FabricCore secret wrapper, a CryptoKit private or symmetric key, or another such
type, read from the debug build's symbol graphs (`scripts/lib/secret-holders.jq`),
so a new key type fails the check until it is unloggable. A type no snippet can
name (private, fileprivate, generic) is judged by its graphs' conformances
instead. Lint L49 runs it after the debug build, in `lint.sh` and in the second
lint half of `scripts/test.sh all`.

### 7.4 Correlation

| ID | Created at | Carried through |
|----|-----------|-----------------|
| `TraceID` of a sync request | sync engine, per request | parse, normalise, prepare, commit (`CommitOrigin.syncBatch`), every crypto and ledger log line of that batch |
| `RequestTrace` | coordinator, per HTTP request | transport, classification, retry decisions |
| `CommandID` | `CommandSubmitter` | inbox row, import, becomes the `IntentID` |
| `IntentID` | import or creation | every step, request traces of its remote steps, the `TransactionId` it uses |
| `CommitSeq` and `OwnershipGeneration` | writer | every commit log line; handover lines |
| `app.fabric.trace` and `org.matrix.msgid` (same value) | sender of a to-device message | fields inside the to-device content (inside the Olm plaintext when encrypted); the receiver logs them with the event type and outcome, so a key share can be traced across devices and across clients that log `org.matrix.msgid` (Law 23, EI R8) |
| Megolm session ID, event ID, txnId | protocol | logged hash-masked at every send, share, receive and undecryptable outcome |

### 7.5 Signposts

`Signposts.<area>` wraps one `OSSignposter` per category; user-visible
intervals also go to the points-of-interest category. Interval names are a
closed list (owners add through 10.5):

| Interval | Owner |
|----------|-------|
| `launch.firstFrame`, `ui.apply`, `timeline.window`, `timeline.layout`, `media.decode`, `search.query` | ES, DC |
| `sync.request`, `sync.parse`, `sync.normalize`, `sync.prepare`, `sync.commit`, `store.transaction`, `store.migrationStep`, `job.chunk`, `search.index` | DC |
| `crypto.toDevice`, `crypto.megolmBatch`, `crypto.olm`, `crypto.keyShare`, `backup.chunk`, `identity.keychain` | EI |
| `ownership.acquire`, `ownership.handover`, `ownership.yield`, `agent.launch`, `notify.plan`, `notify.post`, `notify.reconcile`, `notify.ring` | PN |
| `net.request`, `net.transfer`, `ui.roomSwitch`, `ui.keystroke`, `media.fetch`, `call.setup`, `richtext.parse` | ES |
| `sync.segment` | DC |

Events: `ownership.fenced`, `sync.gapRecorded`, `net.rateLimited`,
`net.breakerOpened`, `intent.parked`, `store.diskFull`, `notify.healthChanged`,
`ui.mainThreadStall`.

In debug builds a `SignpostTap` hears every interval `Signposts.begin` begins and
ends, whatever `FABRIC_SIGNPOSTS` lets reach the unified log, so a test checks
that the intervals the logging rules name (sync processing, store transactions,
decryption) are begun where their work runs and ended.

### 7.6 Export and tests (contract; PN implements export, ES the menu item)

- "Export Logs…" collects the subsystem's entries of the bundle's own processes
  from `OSLogStore.local()` (earlier and crashed instances included for admin
  users), falling back to
  the running app's and agent's per-process stores (PN 1.14), and scans the
  text for recovery-key-shaped and token-shaped strings and printed byte arrays
  (16 or more numbers separated by commas) before writing.
- Run-17 (CR-W13-120, CR-W13-134): the unified log is written by `logd` on its
  own schedule, so reading it back is no deterministic oracle (docs/TESTING.md
  rule 2). The gate is the compile-time wrapper check below and the in-process
  `LogTap` of debug builds, which hears every Fabric emission of the process
  with its level, its category, the crash world of the emitting task, every
  value in full, private ones included, and the text the unified log shows in
  clear (`publicText`, each hidden value as `<private>` or `<mask.hash>`): `SecretsAuditSystemTests` runs the
  audit on a `HostRig` against it, and `SecretsLogShowReportTests` reads `log
  show` over a `ProcessRig` run of both roles into the release report. The
  paragraph that follows is the audit as W13.1 built it. The tap's audit keeps
  its password sign-in with a refresh token, two refreshes, the verification
  request, the messages of both roles and the canaries, and writes every
  emission through the export's own format and scan, which must hold no
  secret, body, display name or room name; it sets up no recovery or backup
  (the rig's server serves neither), so the recovery key is checked by
  `RecoveryKeyLogCapabilityTests`, which makes one through the app as it ships
  against tuwunel and Synapse and finds it in no emission and no export; and it
  reads the backlog bound on backlogs of 100 and
  1,000 undecryptable events delivered as a real server delivers them, a
  `limited` `/sync` of the newest 20 and the notification gap fill's 100-event
  `/messages` pages for the rest (CR-W13-137), whose `notice`-or-above
  emissions are the same lines, at most 20.
- The secrets test runs both host roles from an audit bundle whose
  `OSLogPreferences` persist debug entries and private data, performs login,
  refresh, recovery setup, verification, backup and an encrypted send with
  known secrets and a marker body, then reads every entry of the run back from
  `OSLogStore` and asserts none of them appears; a control canary logged at
  `debug` with `.private` must appear, proving the check can fail. As built
  (W13.1, CR-W13-3) the host roles are `FabricHost` copied into
  `FabricAudit.app/Contents/MacOS` (the unified log applies a bundle's
  preferences to every executable of its `Contents/MacOS`), the bundle is the
  release channel's assembled ad hoc as a test bundle, so no signing identity,
  Keychain access or person is needed, and the canary comes from the hosts'
  `logCanary` control line (PN 4.3).
  `scripts/check-unloggable.sh` type-checks, in one compiler run that checks
  every file whatever errors an earlier one has, a snippet per wrapper type
  that logs it through `os.Logger` and through the `Log` facade's `LogMessage`,
  the path every Fabric call site takes, and passes only if both lines of
  every snippet fail with the missing `CustomStringConvertible` conformance;
  a wrapper that compiles in either fails the check (F14; CR-W13-83,
  CR-W13-134).

---

## 8. Parsing and identifiers

### 8.1 Documents

`JSONDocument.parse` fails only on broken grammar (bad token, truncation,
unbalanced brackets, control characters outside strings, `NaN`). Content
defects are per value: a lone-surrogate escape or invalid UTF-8 inside a
string marks it repaired (decodes to U+FFFD, `raw` keeps the bytes); a
duplicate key marks the object; nesting depth is limited only when
materialising (depth 128). One poisoned event therefore never makes a sync
response unparseable (C47, C97).

### 8.2 Items

```swift
/// The per-item decode result; collections decode element by element (FabricJSON).
package enum Decoded<Value: Sendable>: Sendable {
    /// Decoded into the typed view; raw bytes kept alongside.
    case valid(Value, RawJSON)
    /// A known envelope whose type or content Fabric does not model; kept verbatim.
    case unrecognized(RawJSON)
    /// Fails a constraint; kept verbatim with the reason and path.
    case malformed(RawJSON, JSONDecodingError)
}
```

- Every protocol enum with an open set has `case unknown(String)` (or a raw
  JSON payload) that persists and re-encodes verbatim: event types, msgtypes,
  membership, join rules, history visibility, algorithms, withheld codes,
  verification methods, push conditions, errcodes, capabilities.
- Response models follow the spec OpenAPI: non-required fields are optional,
  absent collections decode as empty only where the spec gives no other
  meaning, counters whose absence has meaning decode into `Knowledge`, `null`
  is accepted where the spec allows it. Fabric depends on no server-specific
  behaviour; every test whose Fabric path depends on server behaviour (the
  quirk list of ES 1.13.3) carries a `spec-minimum` case (strip optional
  fields, convert empty arrays to absent, omit `end`, omit key counts) among
  its `ServerFace` cases, tagged `.serverQuirks` (C46; docs/TESTING.md rule 7;
  ES 1.13.3). No suite runs whole under one profile
  (CR-W13-96).
- Invalid state content updates the state map as the spec's absent value for
  that key, so the map never diverges from the server's.

### 8.3 Lossless round trip

- Every received event and signed object is stored as its exact `RawJSON`
  bytes; typed views are derived, and a later build can re-decode stored rows.
- Known content types keep unmodelled keys in `extensions: JSONObject`, so
  editing, forwarding and re-sending never drop data.
- Fabric's own outgoing JSON is built from `JSONValue` and encoded compactly
  once; retries resend those bytes.

### 8.4 Signatures

Signature verification canonicalises the object materialised from the
original bytes minus `signatures` and `unsigned`, never a re-encoding of a
typed model, so fields Fabric does not understand stay covered. Objects with
duplicate keys or repaired strings fail verification with a typed error
(strict for security fields, lenient elsewhere). Canonical JSON follows the
appendix exactly (code-point key order, integer range ±(2^53 − 1)).

### 8.5 Identifiers

- Identifiers are `ByteIdentified` newtypes: equality and ordering by UTF-8
  bytes (Swift `String` equality merges canonically equivalent strings, which
  Matrix does not), hashing through the `String` hash, which is consistent with
  byte equality.
- Lenient constructors for received data (historical user IDs accepted,
  255-byte limits enforced for user, room and event IDs and aliases), strict
  constructors for identifiers Fabric creates. Construction failures are
  `IdentifierError`, and an item with an invalid identifier decodes as
  `malformed`, never failing its batch.
- In SQLite, identifiers are interned to integer IDs per store; the text is
  stored once.
- Wrapped meaningful strings: `EventType`, `StateKey` (inside unknown cases
  only), `SyncToken`, `PaginationToken`, `FilterID`, `TransactionId`,
  `MegolmSessionId`, `RoomVersionId`, `ErrorCode`, `MxcUri`.

### 8.6 Strings and locales (Law 24)

- Protocol strings use locale-independent operations: identifiers compare by
  bytes; case-insensitive matching uses explicit ASCII folding where the spec
  requires it (server ACLs, push glob case folding as the spec defines).
- `localizedLowercase`, `lowercased(with:)`, `uppercased(with:)`,
  `capitalized(with:)`, `NumberFormatter`, `DateFormatter` and
  `Locale.current` are forbidden outside FabricPresentation and FabricUI
  (lint L4). Numbers in URLs and JSON are formatted by FabricJSON and the
  endpoint builder, never by `String(format:)`.
- User-facing strings use `String(localized:)` with positional arguments;
  user content is only ever an argument, never a format (C98, C104). The
  interop suite runs under `tr_TR`, `ar_EG` and `fa_IR` and the fault proxy
  asserts byte-identical requests (C105).

---

## 9. Laws and critical failure modes the backbone closes

### 9.1 The 24 laws

"Backbone" states what this document makes true by construction; "Left to"
names what the subsystem must still design, without re-solving the backbone
part.

| Law | Backbone mechanism | Left to |
|-----|--------------------|---------|
| 1 Acknowledge only what is durably processed | One acknowledging stream (2.6); `since` read from the store per request; position changes only in the final segment after every idempotent earlier segment committed (2.2); power-safe commit before the next request (2.4). | DC: engine loop and filters within 2.6. |
| 2 One writer, fenced, no wall-clock leases | `flock` + generation checked in every transaction (3.2); capabilities as types (3.4); lease-scoped caches (3.5); no time in ownership (3.3). | PN: handover choreography inside 3.3. |
| 3 Durable, idempotent, resumable work | Command inbox, intents, commit-before-act, resume on acquisition, idempotency keys, verification, one retry policy (4). | Each owner: its intent kinds (4.7). |
| 4 Derived state is a projection | Commit pipeline runs registered projections on the dirty set before `COMMIT`; one change feed (2.3, 2.5); rebuild audit. | Owners: their projections' formulas. |
| 5 One persisted order with explicit gaps | `DirtySet` and change records carry timeline scopes; `Completeness` and `Knowledge` forbid inferring completeness (5.5); `room_epoch` stale-work rule (6.3). | DC: chunk and gap model. |
| 6 Replace state from snapshots; repair per room | Per-room savepoint, quarantine, repair intent (2.7); `rebuild` per projection. | DC: snapshot rules, repair procedure. |
| 7 Decide on whole batches | Everything of a room's delta that the ledger reads is in one segment and its projections run after its primary ingest; decisions that need the whole response are taken in the position-advancing transaction over durable pending rows, never in per-response state (2.2). | PN: ledger rules. |
| 8 Explicit uncertainty; never destructive | `Knowledge` and mandatory enums (5.5); one classification per boundary with fixed policies (5.1 to 5.3); `DestructiveConsent` (5.4). | All. |
| 9 Lenient, lossless, isolated parsing | 8.1 to 8.4; per-item `Decoded`, per-room savepoints. | DC, EI: content types. |
| 10 Identity, store, credentials together | Account directory per (user, device), excluded from backup; `store_meta.store_id`; secret-read semantics (3.1, 5.3). | EI: binding, rollback and copy detection. |
| 11 Cost scales with change and visibility | Projections O(dirty) or deferred; no persisted change log; readers return pages; chunked jobs (2.3, 6.6). | Owners: queries and indexes. |
| 12 The main thread only draws | 6.2. | ES. |
| 13 One request coordinator | Only FabricNet uses URLSession (G5); side effects only through intents; one retry policy (4.6). | ES: coordinator internals. |
| 14 Monotonic timers, server freshness | 3.7: clocks by purpose; no persisted local instants; event age only as clamped classification evidence; persisted deadlines on the homeserver's clock (`ServerInstant` from the `Date` header). | All. |
| 15 Supervise loops; surface failures | Every long-running loop is a supervised child of `AccountRuntime` that reports liveness; every intent ends in a typed terminal or parked state; health enums (5.5). | PN: supervisor and watchdog. |
| 16 Shared documents edited against the latest copy | Shared-document lane, `readBack` verification and `Resumption.rebaseFrom(.fetchLatest)` after any failure, restart or handover (4.3 to 4.5). | DC: merge rules. |
| 17 Do not trust server counts or push decisions | Counts and the ledger are local projections (2.3); server counts stored as hints only. | DC, PN. |
| 18 Platform; one code path per concern | One owner per concern (1.1): one HTTP client, one media URL builder, one renderer, one push evaluator, one encryption decision, one secret store, one log facade. | All. |
| 19 Serialize per room; cancel stale work | Single writer; `room_epoch` and target checks; room lanes (6.3). | DC. |
| 20 Every resource has an owner | 6.4; byte-capped caches (3.5); agent idle rule (9.1: only the long poll, the 5-minute safety pass and the access-token refresh schedule wake it). | PN: agent budgets. |
| 21 Coalesce ephemeral and bulk data | Change subscriptions; ephemeral latest-value maps; chunked jobs (6.6). | DC, ES. |
| 22 Budgets protected by counted tests | Cross-cutting budgets below, each protected by a deterministic work count in the normal suites (owner decision 18); `FabricBench` and the `*ReportTests` suites measure the times and footprints into a release report that never fails a run (`scripts/bench.sh --report`, CR-W13-26). | Owners: their counts. |
| 23 Observability without secrets | 7: categories, correlation, unloggable types, audit test. | All. |
| 24 Safe strings and locales | 8.6. | ES: localisation. |

Budgets: this table is the single source (attack R1-P18). Subsystem documents
repeat a budget only by reference or tighten it; a number that differs from
this table is a defect. Each row's value is a product target; a counted test
protects it in its normal suite and fails when the work behind it grows (Law 22,
owner decision 18). No figure fails a run: FabricBench and the `*ReportTests`
suites measure each row at release milestones (`scripts/bench.sh --report
--commit-milestone NAME`, saved locally as `.build/benchmarks/reports/<host>/NAME.json`), and a
figure over its target, or more than 10% worse than the previous milestone, opens
a work item whose fix adds the counted test that would have caught it (CR-W13-26).
The two rows marked *reported* (ES-B18, ES-B19) are the measurements the owner's
sliding-sync decision depends on; they never hold a work package's Done (PLAN
W13.1) and are never tuned away (attack R3-PERFORMANCE-05). "Protected by" names the gating count of
each row, which runs in the normal suites; "Reported by" names the release report's figure. A gating count that
another run-17 package still owes names that package until its test lands (CR-W13-99).

| Budget | Value | Protected by (gating count) | Reported by |
|--------|-------|-----------------------------|-------------|
| First frame, 2,000 cached rooms, network blocked | p50 250 ms, p95 350 ms; zero requests, zero decryptions before it | The first page is one indexed query whose steps are equal at 100, 1,000 and 10,000 rooms (`RoomListVolumeTests/firstPageStepsAreEqualAtOneHundredOneThousandAndTenThousandRooms`); a relaunch over decrypted events makes zero Megolm decryptions (`DecryptionCountTests`); a launch on just over two pages of rooms shows one page with zero requests and zero decryptions before its first frame, runs the account store's fixed list of statements before it (the room list's page and the spaces rail, and eight point reads per room on that page) as often as a launch on just over one page, and each statement but the spaces rail's top-level spaces read takes the same steps at both sizes; that read walks the room list in order until it has its page of spaces, so its steps grow with the rooms of an account with few spaces (`LaunchPathTests/firstFrameOnTwoPagesOfRoomsRunsTheStatementsOfOnePageAndNoRequest`, CR-W13-141, CR-W13-145) | ES-B1 `app.coldLaunch` |
| Submit to echo visible | p95 16 ms, independent of disk load (echo from the in-memory submission, 4.2) | The echo is published while the submission's commit is held, with zero syncs of the TestVFS ledger before it (BB-A23, `SendEchoMechanismTests/tenSendsShowTheirEchoesWhileTheirInboxCommitIsHeldAndNothingIsSyncedFirst`) | ES-B6 `app.sendEcho`, also under the X2 parallel-writer load |
| Fence check | under 5 µs | `FenceCheckWorkTests`: the check's statement work is constant per transaction (CR-W13-69) | FabricBench `store.fence` |
| Sync segment transaction, 50 rooms changed | p95 200 ms, p50 40 ms | Events per transaction at most `SegmentBudget`, state parts at most 500 state events (`ProductionBoundsTests/segmentBoundsAreBackboneTwoPointOnesValues`); bookkeeping visits and projection steps linear in the segment's rooms and parts (`SegmentBookkeepingWorkTests`, `SummarySegmentWorkTests`); each catch-up unit runs the same steps on stores of 5 and 50 rooms (`SyncEngineCatchUpWorkTests`; DC 17, CR-W13-69, CR-W13-75) | DC 17 `sync.commit` |
| Single new message, response bytes to change-feed publish | p95 15 ms | A new message's unread counts are a delta, the same steps at 110, 1,100 and 11,000 unread (`UnreadApplyWorkTests`), and its segment costs its own room's marks (`SummarySegmentWorkTests`) | DC 17 |
| Deferred job and audit-repair transactions | under 50 ms each | A job chunk handles at most its policy's rows (`CompactionChunkWorkTests`, `BackupVersionChangeWorkTests`); a repair chunk stops after 2,000 keys (DC 6.9, CR-W13-37) | `job.chunk` signpost |
| Main thread | no store, crypto, network, decode or Keychain call on the main actor; catch-up reaches the interface as at most one application per frame (6.2) | Zero snapshot reads started on the main thread and at most one application per frame, none between frames (`CatchUpRoomListTests/catchUpAppliesAtMostOnceToTheUIPerFrame`); timeline switches and scroll by their reads and layout work (`TimelineWorkTests`); one reaction and no draft-store call per keystroke (`ComposerVolumeTests/keystrokeMakesAtMostOneLayoutPassAndNoMainActorStoreRead`) (CR-W13-141) | run-loop intervals over 16 ms and 100 ms (signposts, 7.5) |
| Event at tuwunel to `presenter.add` (the owner posts, always one process) | p95 500 ms | No commit precedes an add: one pass makes its adds before its one record transaction (`ReconcilerWorkTests`); the add happens in the reconciler pass after the commit that placed the event, with no armed timer between them (`PresentationChainSystemTests`, HostRig) | PN 1.15 report |
| Receipt from another device to `presenter.remove` | p95 700 ms | The removal happens in the pass after the commit that applied the receipt, with no armed timer between them (`PresentationChainSystemTests`, HostRig) | PN 1.15 report |
| Call invite with key present to ring `add` | p95 1 s; key delayed by d: d + 1 s | The ring is added in the pass after its commit, ahead of the batch's earlier messages, and a key inside the grace rings at the exact instant on the manual clock (owed by run-17 S-CALLS) | PN 1.15 report |
| App launch to `owning`, agent responsive / app quit or crash to the agent's first committed segment | p95 300 ms when the agent has no response receiving bytes (a request without a byte is cancelled at the yield, 3.3); otherwise the completion of that response plus 300 ms / p95 1 s | The handover's event trace: a request without a byte is cancelled at the yield and the app owns with generation + 1 and no clock advance (`ByteLessYieldSystemTests/yieldCancelsARequestWithoutBytesAndTheAppOwnsWithNoClockAdvance`, BB-A33 (a)), a flowing response is delivered once and the app owns only after it (`TakeoverTraceSystemTests/flowingResponseIsFinishedByTheYieldingAgentAndDeliveredOnce`, BB-A33 (b)), a dead app is replaced by the standing agent with generation + 1 and no clock step (`TakeoverTraceSystemTests/deadAppIsReplacedByTheStandingAgentWithTheNextGenerationAndNoClockStep`, CR-W13-141), and every owner change, a quit and a halt among them, takes exactly the next generation (BB-A6) | `LargeCatchUpReportTests` (BB-A22) |
| Agent idle work | the wakeups of the idle-wakeup row below and nothing else; a `/sync` response that changes nothing costs work bounded by the owned accounts and the pending candidates, rings and alerts (PN 1.15) | Over simulated hours on the manual clock: exactly the row's long polls, safety passes and refreshes, zero other timer firings or requests (clock sleepers and the census's timers, `MemoryHomeserver`'s request log by member: `IdleResidueSystemTests/idleHoursLeaveNoResidue`, `IdleRequestsSystemTests/idleRequestsAreExactlyOneLongPollPerPeriod`, CR-W13-129) and no store row added; the no-change response's statement work at two volumes is not yet gated | CPU over 10 minutes against 0.1% (`AgentSoakReportTests`, `AgentSoakGuiReportTests`) |
| Agent memory | the census flat; every byte cap exact; zero lease survivors; footprint under 40 MB over 1,000 rooms, 1,000,000 processed events, 200 handovers and one 50 MB catch-up | The resource census (6.4) is equal after N and 2N simulated idle cycles and across handovers and events at two volumes, with zero lease survivors after each handover (`IdleResidueSystemTests/idleHoursLeaveNoResidue`, `HandoverResidueSystemTests/handoversLeaveNoResidue`; CR-W13-129); the composition counts its owner in the census and is back at its baseline after a quit (`CompositionCensusTests`); a host's answered control lines leave the census at its baseline (`ControlLoopCensusTests`); a thousand presenter callbacks leave no Objective-C object alive (`PresenterCallbackCensusTests`); the plist carries `MallocSpaceEfficient = 1` (PN 1.2.1) | `phys_footprint` against 40 MB and its growth (`AgentSoakReportTests`, `AgentSoakGuiReportTests`; PN-S28, PN-S28b) |
| Headless role of the bundled executable | dirty memory attributed to WebRTC and UI frameworks under 3 MB; idle footprint under 25 MB | No instance of a WebRTC, AVFoundation, AVKit, QuickLookUI, SwiftUI hosting or window class and no WebRTC, media or render thread (BB-A28) | PN-P7 |
| Agent idle wakeups | one long poll per owned account per poll period, one safety pass per 5 minutes, and per account the access-token refresh at EI 1.10's schedule (`refresh_due_at`, at most once per half token lifetime: a 5-minute OAuth token costs one refresh every 2.5 minutes, a non-expiring token none); no other timer (the projection audit and search verification are app-only; compaction and backup upload are triggered by commit counts and new sessions, never by time) | Exact counts on the manual clock: one safety pass per `ProcessRuntime.safetyInterval` (`AgentRuntimesTests.safetyPassOfAStartedEpisodeReachesTheLifecycleFeed`), the refresh decision and loop (`ProactiveRefreshDecisionTests`, `ProactiveRefreshLoopTests`), and exactly one long poll per period, the refreshes of a 5-minute token and nothing else, none from the standing-by process, with tuwunel's presence re-send as a second face (`IdleRequestsSystemTests/idleRequestsAreExactlyOneLongPollPerPeriod`, CR-W13-129) | `AgentSoakReportTests` (idle requests) |
| App physical footprint, 1,000 rooms, 100,000 cached events, one room open, idle | under 200 MB | The idle list holds its first page of 60 rooms, the timeline one page of 100 items, the models a fixed set of tasks and subscriptions, equally for accounts of 62 and 186 rooms (`TimelineIdleHoldingTests`, CR-W13-85) | ES-B13 `app.memory` |
| Timeline window | at most 400 materialised items, pages of 100, counted in drawn rows; at most 10,000 stored rows when stored rows draw nothing or fold into one line (DC 7.8 and ES 1.8.5 agree) | DC, ES tests (counts) | |
| Room switch warm / cold (100,000-event room) | p95 16 ms / p95 60 ms | Warm: the rows at the first refresh with every read held and no layout work; cold: two reads (the window of at most 100 rows and the room's capabilities) and the same layout work at 120 and 1,200 messages (`TimelineWorkTests`, `LayoutWorkMeter`, CR-W13-141) | ES-B2, ES-B3 |
| Message search first page, 1,000,000 indexed events, account-wide and scoped to one quiet room with a term common in the account | 100 ms each | Counted work at 10,000 and 100,000 documents (`firstPageStepsAreEqualAtTenAndHundredThousandDocuments`, CR-W13-51) | DC 17 (`SearchFirstPageReportTests`: `search.firstPage`, `search.roomScopedCommonTerm`) |
| Store size per event, search excluded / search index per event | at most 3× raw bytes / about 390 B (400 MB per million events, attack X3) | none: a storage figure, not work | DC storage report |
| Store budget | 4 GB default, encrypted and unencrypted history evictable alike; per-event residue of evicted events bounded (DC 16) | `storeGrowthPerDayIsZeroOnceEvictionSettles` (exact per-table row deltas of a settled day are zero but the day's inbound session; CR-W13-52) and the 4 GB trigger on a fake `StoreSpace` (`CompactionConstantsTests`) | DC storage report |
| Computed `/sync` (skeleton, `timeout=0`, bootstrap chunk) and history page (`/messages`) first-byte deadline | 120 s, doubling per consecutive first-byte timeout up to 15 minutes; idle 60 s once bytes flow. A long poll repeated after a first-byte timeout gets its server timeout + 120 s × 2^(attempt − 1), capped at 15 minutes (`TimeoutProfile.longPoll(serverTimeout:attempt:)`), but stays a long poll for epochs, yields and health (DC 6.3, ES 1.2.1) | A clock rule, exact on the manual clock: ES 1.2.1; DC `slowFirstByteSkeletonCompletes`, `blackHoledLongPollIsRepeatedFromItsPositionWithTheNextAttemptsDeadline` | |
| Answer size and total time (hostile-input audit A11) | Every request has a bound on the bytes its answer may hold and on its whole duration, in one table (`ResponseBounds`, FabricNet): `/sync` 256 MiB; a computed answer held in memory 256 MiB; any other answer 64 MiB; discovery and token answers 1 MiB; an upload's answer 1 MiB; a download the server's `m.upload.size` + 1 MiB (4 GiB when it advertises none). The total is the request's first-byte deadline plus the time its largest answer, and an upload's body, take at 20 KiB/s, so a body flowing at C82's 20 KB/s is never cut and a trickle ends (a standard read after 30 s + 55 min). Past the bytes the exchange is cancelled and fails as an unreadable answer (`ResponseDecodingError.tooLarge`; a write's outcome is unknown), its partial body and a download's partial file dropped; past the total it fails as a timeout. One room section of a `/sync` answer outside its partitioned state is at most 32 MiB, else quarantined unread (`SegmentBudget.sectionBytes`). The sync engine takes a too-large answer through its unreadable-response backoff | `ResponseBoundsTests`, `ResponseBoundsServerTests`, `TooLargeAnswerPolicyTests`, `roomSectionPastItsBoundIsQuarantinedUnread` | |
| *Reported:* first sign-in to a large account (seeded tuwunel: 3,000 rooms, 200 encrypted rooms of 300 members) | first 60 rooms rendered p95 < 10 s after the token; store initialized < 120 s; no main-thread interval > 50 ms. The first rooms render only after the server computed and Fabric downloaded and indexed the whole skeleton (the reader is two-pass, 2.1), so this row measures server compute plus transfer; rendering per committed segment shortens only the apply phase (DC 6.5). Scenario in ES 1.10 | The main-thread clause is the Main thread row's count; no other clause gates | ES-B18 `app.firstSyncLargeAccount` |
| *Reported:* wake to live after 48 h asleep on that account (20,000 events in 1,500 rooms) | a message sent 30 s after wake notified p95 within 30 s of sending; a call invite sent then rings with >= 20 s of its 60 s lifetime left (scenario in ES 1.10) | none (the owner's sliding-sync evidence, never gated) | ES-B19 `WakeToLiveReportTests/wakeToLiveLargeAccountReport` |

### 9.2 Critical failure modes closed by the backbone

| Mode | Mechanism (impossible by construction because ...) | Why Element's fix did not converge, and why this holds | Test |
|------|---------------------------------------------------|---------------------------------------------------------|------|
| C3, C8 Two processes mutate sync and crypto | Crypto APIs require `inout WriteTransaction`, which exists only inside a `FencedWriter`, which exists only from a consumed lease; each transaction re-checks the generation. | Element added per-store locks and cache clears per process type (NSE, share extension), and each new process type reintroduced the race. Here the capability is a type every process must obtain the same way, so a new process kind cannot bypass it. | BB-A1, BB-A2 |
| C10, C18, C25 Position and effects not atomic | Position changes only in the final segment of a response, inside the fenced transaction, after every idempotent earlier segment committed; every account-store commit is power-safe (2.2, 2.4). | Element ordered writes per store layout, and every new store or process split them again. Fabric has one database and one write path, and segmentation only ever leaves effects ahead of the position, never behind. | BB-A4, BB-A5, BB-A22 |
| C11, C100 Lease locks fail under suspension | Kernel lock, released only by release or death; no expiry; SIGSTOP keeps it (F1); fencing covers lock bypass (F2). | rust-sdk used lease rows renewed by timers, and a suspended holder resumed after expiry. Fabric has no expiry to outlive. | BB-A2, BB-A3 |
| C12, C19, C55 Two consumers of one device's stream | One acknowledging token, read from the store, written only under the generation; second app instances exit; stores newer than the build are not owned. | Element bolted single-tab locks on per platform, and probes and proxies still consumed streams. Here no code path can issue a `since` that is not the committed one. | BB-A6 |
| C14 Stale caches after another process writes | Caches are lease-scoped or version-keyed (3.5); mutable crypto is never cached. | Element cleared caches on specific events (foreground, regeneration), and missed events left caches stale. Here validity is checked by key, not by event delivery. | BB-A7 |
| C15, C26, C79 Store errors misclassified or silent | `StoreFailure` with one fixed policy per case; health visible; nothing deleted. | Element handled errors ad hoc per call site. Classification here happens once, at the SQLite boundary. | BB-A10 |
| C20, C76 Non-atomic or main-thread sync application | One background transaction per bounded segment with per-room atomicity; publish after commit; main thread cannot call the store; power-safe flushes only on databases that need them and never on the echo path, nor in the poster's record, which commits with a deferred flush (2.2, 2.4). | Element's accumulators ran on the UI thread and saved whole snapshots. | BB-A8, BB-A22, BB-A23 |
| C23 No self-healing | Per-room quarantine and repair; projection `rebuild`; audit equality. | Element added per-symptom repairs and kept no general recomputation. Here every derived value can be recomputed by construction. | BB-A9 |
| C27 Shared store across processes | Section 3 entirely. | Element spent three years iterating on dirty locks and reverts. Fabric combines a kernel lock, a fence and version-keyed caches. | BB-A1 to BB-A3, BB-A7 |
| C30, C59 Destructive recovery | `DestructiveConsent` constructible only by confirmation UI. | Element defaulted to wiping for lack of a per-component repair. Here wiping cannot be reached without the type. | BB-A10 |
| C32, C54 Outgoing actions not durable | Commands are durable in the power-safe inbox before the in-memory text is dropped, in a separate database so sync transactions never delay them; import is exactly once through the `imported_command` tombstone (4.2). | Element kept pending events in timeline memory and redesigned the queue a year after launch. | BB-A11, BB-A25 |
| C39, C41 Keys not distributed, Megolm index reuse | Commit-before-act: ratchet advance and ciphertext commit (power-safe) before release; dependencies order key shares before the event; `encrypt` takes the session reference `prepareShares` returned and fails `sessionReplaced` if the room's session changed, so an event can only use a session whose shares it depends on (EI 1.17); only the owner encrypts. | Element linked the requests with in-memory promises and let extensions encrypt. | BB-A12, EI `handoverDuringHeldClaimSendsDecryptableEvent` |
| C47, C88, C97 Poison items | Per-item `Decoded`; per-room savepoints; inert storage. | rust-sdk patched strict decoding per field for three years. Here decoding is total by type. | BB-A13, BB-A14 |
| C51, C75 Missing retries or storms | Side effects only through intents; one policy; coordinator single flight, negative cache, breakers. | Each Element feature chose its own retry behaviour. | BB-A15, BB-A16 |
| C63 Secrets in logs | Wrapper types are not loggable (compile error, F14); reveal allowlist; audit test. | Element redacted `Debug` output per type after leaks. Here a leak does not compile. | BB-A17 |
| C105 Locale-sensitive protocol strings | Byte identity; forbidden locale APIs outside UI; locale-run test. | Element fixed per bug. | BB-A18 |
| C46 Spec-optional fields | Spec-derived optionality; a `spec-minimum` case in every quirk-dependent test (8.2). | Element developed against Synapse only. | BB-A13 |
| C2, C16, C52 Sync stops or stalls silently | Loops end only with a typed `LoopExit`; the supervisor restarts failures and persists no failure state across loop restarts, while a crash loop across process deaths is counted by PN in `agent.sqlite` and surfaced (6.4); liveness (commits, completed requests, received bytes) is published and watched (6.4); first-byte deadlines include server compute time for computed requests (ES 1.2.1). | Element patched each incident; no client had a watchdog, and timeouts measured total duration. Here an unsupervised loop has no place to run, and the watchdog cannot cut a response that is still arriving. | BB-A21, BB-A24 |
| C33, C91 Media sends outside the queue | Upload stages are steps of the room-send intent in the room lane; staged files are committed before import; inactivity timeouts only (4.3, 4.7). | Element's uploads were owned by views and timed out by total duration. | BB-A11, BB-A15 |
| C34 Encrypted pending events coupled to crypto | Payload keeps plaintext; encryption is a local step at transmit time by the owner; ciphertext and txn ID commit before the remote step (4.4). | Element encrypted before durable send in several processes. | BB-A12 |
| C35, C50 Read-after-write | `observation` verification and `IntentHandle`: dependent work waits until the store shows the effect (4.3, 4.4). | Element assumed the server had echoed the effect. | BB-A19 |
| C40 To-device acknowledged before processing | To-device effects and the position commit together; processing never awaits the network (2.2, 2.6). | Element's token outran its queue in each new process. | BB-A4, BB-A5 |
| C57 Refresh-token races | Only `TokenRefresher.init(writer:)` can refresh, so only the owner does; readers wait for the generation change (3.4, 5.1). | Element added refresh locks per SDK; idle processes never learned of rotations. | BB-A2, BB-A6 |
| C7, C24, C84 Migrations brick or block | Module versions, owner-only migrations, read-only for newer schemas, 100 ms schema steps, data transforms as deferred jobs after first frame (3.8). | Element ran heuristic migrations at launch. | BB-A10 |
| C80 Agent leaks until killed | Task and handle ownership, an autorelease pool around every run-loop callback of the headless role, bounded caches, budgets in `FabricBench` (6.4, 9.1); the agent role cannot reach app-only code of the shared binary (G3, G8) and BB-A28 measures that it creates none of its state. | Element fixed NSE leaks per release. | budget test, BB-A28 |
| C83 Cold launch O(account) | First frame from one indexed query of persisted summaries; no network or decryption before it (6.2). | Element replayed whole-account state. | budget test |
| C6, C29, C56, C99 Secret store read as absent | `SecretRead` keeps `absent` and `unavailable` apart; no automatic overwrite or deletion (5.3, 5.4). Completed by EI. | Element read a locked keyring as missing and overwrote it. | BB-A10 |

---

## 10. Subsystem interfaces

### 10.1 Scope of each subsystem

| Subsystem | Owns | Designs (beyond this backbone) |
|-----------|------|-------------------------------|
| process-and-notifications (PN) | FabricPush, FabricNotify, FabricRuntime, FabricPlatform, FabricAgentRole (library), the `Fabric` executable (role dispatch of 1.4.1), FabricHost, FabricPlatformProbe, `scripts/bundle.sh`, `FabricTestHarness/Peers/PN/` | Process lifecycle and the two roles of the one executable, agent registration verified by liveness, handover choreography within 3.3, the notification ledger (horizon eligibility, arrival classification, catch-up policy, focus suppression, withdrawal, rings), the poster (the owner's presentation reconciler, dismissal tracking), delivery health and the watchdog, the receipt gate and `ReadEvidence`, startup state machine, sleep/wake/network handling, log export implementation, agent budgets. |
| data-core (DC) | FabricJSON, FabricSQLite, FabricCore, FabricProtocol (except `Crypto/`), FabricStore, FabricWork, FabricSync, FabricSearch, FabricTestHarness core, FabricBench, `scripts/lint.sh` | Store schema of sync data, sync engine (segmented application, observation windows), normalisation, timeline and gaps, room state and membership completeness, summaries, receipts and unread counts, relations, outgoing room events and media upload steps, notification gap fill, shared-document editor, per-room repair, search index and queries, migrations, eviction, test-harness core. |
| e2ee-and-identity (EI) | FabricCrypto, FabricE2EE, FabricAccount, FabricProtocol/`Crypto/`, `FabricTestHarness/Peers/EI/` | Crypto protocols and state, key distribution, decryption and undecryptable index, verification, cross-signing, SSSS, backup, trust policy, credentials and refresh, login and logout, Keychain custody of the sealing key and its availability to the agent role without any approval under the Apple Development signature both roles share (one executable, F23), store identity binding, rollback and copy detection (host UUID, custody watermark mirrored into the Keychain item, boot-session containment, server marker). |
| edge-and-surface (ES) | FabricAPI, FabricNet, FabricRichText, FabricStrings, FabricTextLayout, FabricMedia, FabricVoIP, FabricCallMedia, FabricPresentation, FabricUI, FabricAppRole, WebRTC, `scripts/fetch-webrtc.sh`, `scripts/bundle-app.sh`, `scripts/test.sh`, `scripts/profile.sh`, `scripts/gui-automation.sh`, `FabricTestHarness/{Calls,Auth,Media,Design}/` | Endpoints, transport and coordinator, media repository, calls (signalling and WebRTC media), rendering, composer and input methods, accessibility, all UI including search, settings, verification and health banners, attention publication, localisation, the test runner and the call, auth and media harness parts. |

### 10.2 Provided and consumed interfaces

| Interface | Declared in | Implemented by | Consumed by | Isolation |
|-----------|-------------|----------------|-------------|-----------|
| `FencedWriter`, `WriteTransaction`, `ReaderPool`, `ChangeFeed`, `Projection`, `ProjectionRegistry` | FabricStore (DC) | DC | all | writer actor, reader actors |
| `LeaseAcquirer`, `OwnershipLease` | FabricStore (DC) | DC | PN (`OwnershipCoordinator`) | dedicated thread |
| `IntentKind`, `IntentEngine`, `CommandSubmitter`, `CommandHandler`, `IntentHandle` | FabricWork (DC) | DC (engine); every owner (kinds, handlers) | all; ES and PN submit commands | actors |
| `RetryPolicy`, `FailureClass`, `Knowledge`, wrappers, `Log`, `Signposts`, `TimeSource` | FabricCore (DC) | DC | all | values |
| `RequestSender`, `TransferSender`, `NetworkFailure`, `Endpoint`s, media URL builder | FabricAPI (ES) | FabricNet (ES) | DC, EI, ES (PN's work reaches the network only through other owners' intents) | coordinator actor |
| `CredentialSource` | FabricAPI (ES) | FabricAccount (EI) | FabricNet | actor |
| `SealingKeyProvider` | FabricStore (DC) | FabricAccount (EI) | FabricStore | actor |
| `CryptoIngest` (to-device, key metadata, membership changes, room decryption inside the batch, continuity loss), `DecryptionService.eventRedacted`, `DecryptionService.decryptRoomEvents` (the encrypted events DC's writes outside the stream store) | FabricE2EE (EI) | EI | FabricSync (DC) | inside the writer transaction |
| `DecryptionService.preDecrypt` (snapshot, version-checked) | FabricE2EE (EI) | EI | FabricSync prepare stage | `@concurrent` |
| `EncryptionService` (`decide`, `prepareShares` returning the session reference and share dependencies, `encrypt(prepared:)` that never rotates) | FabricE2EE (EI) | EI | FabricSync send kinds, FabricVoIP via DC sends | inside transactions |
| `RoomFactsSource` (recipients with completeness, encryption state, history visibility, membership at an event, own membership and inviter) | FabricE2EE (EI) | FabricSync (DC) | EI recipient computation | inside transactions |
| `PushContextSource`, `PushEvaluationContext`, `PushEvaluator` | FabricPush (PN) | evaluator PN; context source DC | DC (unread counts), PN (ledger) | pure |
| Decrypted payload and trust readers | FabricE2EE (EI) | EI | FabricSearch, FabricNotify (bodies), FabricPresentation (shields) | readers |
| Room, timeline, summary, member, search repositories | FabricSync, FabricSearch (DC) | DC | FabricNotify, FabricPresentation | readers |
| `CallStateReader` | FabricVoIP (ES) | ES | FabricNotify (rings) | inside transactions |
| `NotificationPresenter` | FabricNotify (PN) | FabricPlatform (UN), FabricTestDoubles (recording) | poster | actor |
| `AttentionFacts` | FabricCore | FabricUI's `AttentionPublisher` publishes into a `Mutex` source; FabricRuntime carries into `CommitContext` and the `ReceiptGate` | ledger projection, receipt gate | value |
| `SyncBatchKind`, `ObservationWindow`, `PaginationPurpose` | FabricCore | FabricSync's engine and pagination controller | ledger classification | value |
| `LedgerReadModel` (placements after the horizon, read positions, labels, gaps) | FabricSync (DC) | DC | PN ledger | inside the writer transaction |
| `ReadPosition` (the one effective-read-position function) | FabricSync (DC) | DC | DC counts, PN ledger | pure over a transaction |
| `GapFillWorkSource` (the notification gap fill's current gap and priority, looked up by the intent's own ID) | FabricSync (DC) | PN over `notify_gap_work` | DC `sync.notificationGapFill` (DC 7.4) | over a reader snapshot or inside the writer transaction |
| `IdentityGate`, `StoreCustody` | FabricE2EE, FabricAccount (EI) | EI | PN ownership coordinator | writer, async |
| `WipeLeaseProvider`, `NotificationWiping` | FabricAccount (EI) | PN: `OwnershipCoordinator.acquireForWipe`; FabricRuntime's adapter over FabricNotify's `NotificationWipe.removeDelivered(account:)` | EI `RegistryJournalRunner` (`wipingLocal`) | async |
| `NotificationRelevance` | FabricNotify (PN) | PN | EI re-decryption priority | inside transactions |
| `OutgoingMediaReader` | FabricMedia (ES) | DC | ES media repository | readers |
| `OwnershipState`, `AccountHealth`, `DeliveryHealth`, `StorageHealth` | FabricRuntime, FabricNotify, FabricStore | PN, DC | FabricPresentation (banners), poster (notices) | published values |
| `SystemEvents` (sleep, wake, path, session lock), `AgentRegistration` | FabricRuntime (PN) | FabricPlatform (PN) | runtime | async streams |
| `ProcessSignals`, `ProcessSignal` | FabricStore (DC) | FabricPlatform (PN) | runtime, `CrossProcessCommitWatcher`, command submitter, ownership coordinator | async stream |
| `WebAuthenticator` | FabricAccount (EI) | FabricUI (ES) | EI login flows | main actor |
| `CallMediaEngine` | FabricVoIP (ES) | FabricCallMedia (ES) | FabricVoIP | actor |

### 10.3 Composition

`FabricRuntime.AccountRuntime` is the only place that wires the table above.
Per account and process role it registers, in order: schema modules (core,
work, sync, e2ee, account, voip, notify, search), projections (2.3 table),
intent kinds and command handlers (4.7), deferred drains with their
`DrainPolicy` (`anyOwner`, or `appOnly` for search back-fill and media
prefetch, bootstrap, the projection audit and search verification so the
agent stays light), and the protocol implementations. The app role
(`FabricAppRole`) adds FabricMedia, FabricCallMedia and the UI; the agent role
(`FabricAgentRole`) adds nothing, and cannot name any of them (G3).

What it registers also follows the account's access, read from the registry
row at each acquisition (EI 1.36, PN 1.3.7): a guest account's owner keeps
the same intent kinds and command handlers but composes none of the work
whose requests `guest_access.md` does not list (cross-signing, key backup,
account-data edits, published receipts, typing, presence, uploads, link
previews and the rest), and the request coordinator sends a guest token only with the
module's operations (ES 1.2.7, 1.3.7). An access change re-composes the
owner by teardown and re-acquisition, never in place.

### 10.4 Commands each subsystem defines

| Owner | Commands |
|-------|----------|
| DC | send, edit, react, redact, reply, retry and cancel send, mark read, set read marker, set receipt, join, leave, invite, kick, ban, knock, create room, open DM, set state, edit account data, set tags, ignore and unignore, repair room, remove a held room from the list (CR-W3-14) |
| EI | the commands of EI 1.34 (verification, recovery, identity and backup operations, key export and import, credential refresh, sign out, device and account management) |
| PN | mark read, reply, invite answers and call decline from a notification action (routed to DC's kinds), request notification authorisation |
| ES | answer, decline, hang up calls (routed to DC sends on `LaneKey.call`), upload staging for media sends (prepared files referenced by DC's send command), profile, 3PID, report and moderation edits |

### 10.5 Changing the backbone

A change to a backbone contract (an `InputKind`, a `LaneKey`, a signpost name,
a failure case, a new protocol in a frozen target) is made in this file
together with the code that needs it, with the reason and the failure modes
affected. No subsystem changes a frozen-API target's public shape without
changing this document.

### 10.6 Change records

Code comments and these documents cite change records by id (`CR-W<n>-<n>`).
The ledger that held them was a record of the way of working retired on
2026-11-12 and is no longer kept here; each change it recorded is already in
the sections above and in the code. The last version of the ledger is in git
history: `git show 840fb559f:docs/architecture/00-backbone.md`, section 10.6
and the table after the appendix.

---

## 11. Backbone acceptance tests

Each test names its counterparts; Fabric is never tested only against itself.
Owners implement them in the listed targets.

| # | Test | Target | Counterparts | Asserts |
|---|------|--------|--------------|---------|
| BB-A1 | `staleInProcessWriterIsFencedAfterGenerationBump` | FabricStoreTests | a second writer reaching the store through a replaced lock file (F2), in the test's process (CR-W13-51) | The stale writer's next transaction, and every one after it, rolls back with `fenced` naming both generations; no row from it exists. |
| BB-A2 | `OwnershipSystemTests/stoppedOwnerKeepsOwnershipAcrossTwoManualHours`; the kill clause `RealKillPerStoreSystemTests/accountStoreKilledBetweenSegmentsHandsOverWithTheNextGeneration` | FabricSystemTests (`ProcessRig`) | 2 × FabricHost (`--clock manual --signals relay`), tuwunel behind a proxy listener each | `SIGSTOP` the owner once the rig settled and only while it holds no lock of the root (`QuietStop`); the rig's clocks advance 2 minutes, then 2 h of awake time, then 2 h of machine sleep (the manual clocks move forward only; a wall-clock change moves no monotonic clock), and the timeline settles after each: no acquisition, and the store's commit counter and ownership row (the owner's generation and pid) unchanged. `SIGCONT`: the owner yields as asked and keeps running, the waiter owns with generation + 1 and the row names it. The `SIGKILL` clause is the account store's one real kill (lint L25 `store:accountStore`): six rooms of 48 KB messages make the owner's first response three segments; the owner ignores yields (`--ignore-yields`), its first `/sync` is held at its listener until the waiter waits, the waiter is stopped and the response let go, and the owner dies at `sync.afterSegment(1)`; the store it leaves (copied while no process of the root runs) is what the in-process halt at that boundary leaves (`CrashMatrix`): it passes `integrity_check`, holds no position (the position is committed only with the final segment) and, room by room, exactly the two committed segments' rows: the four most active rooms (DC 6.5's activity order), each with its current state of the skeleton's types as the server holds it event for event, its last timeline event (the message) and its two joined members, and no row of the two oldest rooms; the waiter, resumed, acquires on the lock's release with generation + 1 and no clock advance, and holds each of the six messages once (CR-W13-92, CR-W13-93, CR-W13-120). |
| BB-A3 | `OwnershipSystemTests/replacedLockFileFencesTheStaleOwnerOnManualTime` | FabricSystemTests (`ProcessRig`) | 2 × FabricHost (`--clock manual --signals relay`), tuwunel behind a proxy listener each | The owner ignores yields (`--ignore-yields`: it neither handles the waiter's signal nor yields at its own boundaries, so only the fence can end its lease); unlink and recreate `owner.lock` while it is held: the second process takes the new file's lock at once and its first commit bumps the generation; a message then answers the first's parked long poll, and its commit is fenced (its lease ends `fenced`); the second stores the message once and the ownership row names its generation and pid (CR-W13-120). |
| BB-A4 | `syncBatchMatrixHoldsAtEveryBoundaryAndDoubleKill` (`SyncBatchCrashMatrixTests`, CR-W13-76) | FabricIntegrationTests | an `InProcessPeer` (bob: claims a one-time key Fabric's own key upload published to a `ServerModel`, shares three Megolm sessions over Olm, encrypts each message), the `ServerModel` (checked against tuwunel by FakeServerModelInteropTests), the shared notification center double | In process (docs/TESTING.md rule 5): `CrashMatrix` over one owner (`PipelineOwner`: DC's projections, the notification ledger, the reconciler) applying one batch under a lowered `SegmentBudget` (two head portions; the encrypted room with a topic change and bob's three messages, each in a new session; a known room's new members in a state part and its final part; a newly joined room in two state parts and its final part) and running one reconciler pass, killed at every boundary it reaches (the ownership bump, `afterParse`, `afterToDevice(k)`, `beforeCommit`, `afterSegment(k)`, `afterStatePart(k)`, `afterCommitBeforePublish`, every account-store commit, the pass's `notify.*` and `center.afterAdd`, each occurrence), once and again in recovery, one test case per stretch between two commits. The dry runs list exactly the expected boundaries; every successor converges: stored token equals the batch's `next_batch`, and a kill before the final unit committed left the batch's `since`, a kill after it its `next_batch`; every message decrypts and is placed exactly once and is presented by one add, nothing added twice; the topic is the new one; the known room holds its new members with its member coverage restored after the parts (DC 6.7); the joined room holds its 20-event timeline (19 history events and the account's join) and every member, the account joined. The account store's one real kill is `RealKillPerStoreSystemTests/accountStoreKilledBetweenSegmentsHandsOverWithTheNextGeneration` (BB-A2, lint L25 `store:accountStore`, CR-W13-120; DC 20.3). |
| BB-A5 | `toDeviceAcknowledgedOnlyAfterPowerSafeCommit` | FabricIntegrationTests | tuwunel, fault proxy | The proxy observes that the request carrying the next `since` starts after the commit that wrote the to-device effects, and the store's write connection reports `fullfsync=1` (store probe: weaker oracle). |
| BB-A6 | `handoversKeepAtMostOneSyncInFlight` (`SyncExclusivitySystemTests`); every case of PN-S3's `handoverAtEveryPipelinePointLosesAndDuplicatesNothing` and `ownerDyingInItsLastPassLeavesOneNotificationPerMessage`, of C8's `handoverAtEverySendPointNeverReusesAnIndexOrChain` and of `SegmentedJoinHandoverSystemTests` asserts the same bound | FabricSystemTests (`HostRig`, `HostPair`) | `MemoryHomeserver` with its request log, `InProcessPeer` | An app launched (the agent yields), the app quitting, an app launched again, the app dying (`abandon()`), the agent restarted, twice over, with a batch of the peer's (a new room key over Olm, an encrypted and a plain message) through the rig's sync gate before each: the server never has two `/sync`s of the account's token in flight at once (with or without `since`), each owner change takes exactly the next generation, zero undecryptable, every message placed once, no `/keys/claim`. The handovers at every enumerated point of the sync-batch, ledger, reconciler, send and key-share paths are PN-S3's and C8's cases, and those after a state part of a join too large for one transaction (`sync.afterStatePart`) are `handoverAfterAStatePartOfAJoinLeavesTheSuccessorHoldingEveryMember` (yield, quit, fail and abandon: the successor holds every joined member from the batch alone, with no repair read of the room), each with the same bound (CR-W13-93, CR-W13-130). |
| BB-A7 | `newOwnerDecryptsARotatedRoomKeyWhereverItArrivesAroundAYield` (`RotatedKeyHandoverSystemTests`, 4 cases); the Olm steps of a batch are PN-S3's cases at `sync.afterParse` and `e2ee.afterToDevice` | FabricSystemTests (`HostRig`, `HostPair`) | `MemoryHomeserver`, `InProcessPeer` | The agent holds the inbound Olm session the peer's first room key opened; the peer's next room key, over that session, arrives before the yield, in the batch the agent is applying when the yield is asked for, behind a held request the yield cancels, and in the app's first batch (enumerated, not random): the app, at exactly the next generation (no restart), decrypts the message under it and a second one of the same session; the peer made one Olm session and claimed one one-time key, and the account claimed none. Unique Olm chain positions of the account's own messages are C8's oracle (CR-W13-93, CR-W13-130). |
| BB-A8 | `CatchUpRoomListTests/catchUpAppliesAtMostOnceToTheUIPerFrame` | FabricPresentationTests | the composed account store, scripted catch-up commits, the hand-driven frame source, a counting reader | 130 joined rooms; five catch-up commits in a scripted order (two before a frame, one while that frame's read is held, two together): every frame applies at most once and none between frames, three reads for the five commits, every record drained once, no read started on the main thread, and every room shows its missed message (6.2; CR-W13-141). |
| BB-A9 | `incrementalProjectionsEqualRebuild` | every integration scenario | tuwunel, nio | After each scenario, rebuilding every projection from primary data equals the stored rows. |
| BB-A10 | `StorageFailureTests/storageFailuresNeverDeleteData` and `ioErrorAtEveryCallIsTransientWithItsCodeAndDeletesNothing` (FabricStoreTests), `DiskFullRuntimeTests/storeFailuresBecomeHealthOnManualBackoffAndLoseNothing` (FabricRuntimeTests), `DiskFullEncryptionTests`, `DiskFullParityTests/realFullVolumeFailsAStoreWriteAsTheTestVFSFullFaultDoes` (FabricIntegrationTests), `StorageFailureSystemTests/failedStoreOrKeyLeavesStoreAndKeyUnchanged` | FabricStoreTests, FabricRuntimeTests, FabricSystemTests; one real volume in FabricIntegrationTests (CR-W13-74) | TestVFS faults; `MemoryHomeserver`; FabricHost and tuwunel for the failures met before ownership; a 16 MB APFS image for the parity check | The disk fills at each write of a transaction in turn (TestVFS `fullUntilReleased` by I/O ordinal): `diskFull`, committed rows, the database file and the log's committed frames unchanged, the same transaction commits once after release; an I/O error at each call is `io(code:)` with that call's extended code. Runtime variant (`storeFailuresBecomeHealthOnManualBackoffAndLoseNothing`, agent role): the running owner's commit fails, health shows `storageUnavailable(full)` with one alerting notice, sync refetches exactly at its `mustSucceed` backoffs on the manual clock, the store's files, every Keychain item (keys byte-identical), the events and the position unchanged while full; after release every message is stored once, each message sent while full is posted once, and the notice is withdrawn. Its room is unencrypted (no in-process peer device before F-PEER); a full disk under an encrypted room's sync is `DiskFullEncryptionTests`. `realFullVolumeFailsAStoreWriteAsTheTestVFSFullFaultDoes`: a real full APFS volume ends as the fault does. Inject `corrupt`, `schemaTooNew`, key unavailable (system): store files and key unchanged. |
| BB-A11 | `inboxRealKillMatchesTheInProcessHalt` | FabricIntegrationTests | a child process killed with `SIGKILL`, the in-process halt (CR-W13-46) | The app submits 4 sends and is killed with the 4th inbox commit in flight; the killed inbox's logical digest equals the crash world's halted at the same boundary, and it holds the first 3; the owner imports them: all 3 delivered once, in order, with their original transaction IDs. |
| BB-A12 | `ciphertextCommittedBeforeRelease` | FabricInteropTests | tuwunel, nio, vodozemac | Kill after the ratchet advance commits and before the PUT; restart: identical ciphertext and txn ID resent; nio decrypts; no duplicate (session, index). |
| BB-A13 | `poisonItemsDoNotBlockBatchOrRoom` | FabricIntegrationTests | tuwunel, fault proxy | Inject a 300-byte user ID, an event without `type`, a lone surrogate, power levels `users: "nope"`, an unknown join rule: all other events commit, the room renders, the position advances. The test itself carries a `spec-minimum` case among its `ServerFace` cases (8.2; run-17 I-QUIRKS, CR-W13-96). |
| BB-A14 | `failingRoomIsQuarantinedAndRepaired` | FabricIntegrationTests | tuwunel, nio | A test hook throws in one room's ingest of a batch carrying a nio mention after the user read up to the previous event on a second nio-driven device: other rooms commit; the room's live end is sealed behind a `quarantined` gap; the next non-limited batch is appended after that gap, never contiguously; the gap fill places the quarantined events before the newer ones in `/messages` order, the mention is notified once and the events read elsewhere are not; a variant whose gap fill runs before any later batch for the room places every event of the quarantined batch (limited and not limited), and a variant whose quarantined delta itself carries the second device's `m.read` notifies none of the events it covers (attacks R3-INTEGRITY-01, R3-INTEGRITY-03); with the hook left armed for every batch the room keeps exactly one `quarantine` row, and `quarantine_item` rows (one per key) exist only when the hook also throws while the residue is applied; after the hook is removed the repair intent restores the room's state to equal `/state` and deletes its quarantine rows, and the room's timeline equals `/messages` once its gaps are filled (repair never touches the timeline, DC 6.9). |
| BB-A15 | `sendResumesWithSameTransactionId` | FabricIntegrationTests | tuwunel, fault proxy | Proxy forwards the `/send` and drops the response; the retry after restart produces exactly one event: exactly two `PUT`s leave, both of the one transaction with the same bytes. The dropped `PUT` is awaited as it comes back to the recorder and the proxy finishes it, the resend the same way, on clocks the test never moves (CR-W13-154). |
| BB-A16 | `rateLimitPausesOperationAndHonoursRetryAfter` | FabricIntegrationTests | tuwunel (media limiter), fault proxy (HTML 429) | No request of the paused operation before `Retry-After`; other operations, including other operations of the same rate class, continue; idle 10 minutes shows only long polls. |
| BB-A17 | `scripts/check-unloggable.sh`; `SecretsAuditSystemTests/secretsAndUserTextNeverReachTheLogTap` and `SecretsAuditSystemTests/undecryptableBacklogPagedInByTheGapFillWritesTheSameNoticesForAThousandEventsAsForAHundred` (CR-W13-134, CR-W13-137); the report `SecretsLogShowReportTests/secretsAndUserTextInTheUnifiedLogReport` | FabricSystemTests | `MemoryHomeserver` and an `InProcessPeer` (`HostRig`) with a `LogTap`; tuwunel (`ProcessRig`) for the report | Every wrapper fails to compile in a logger, both `os.Logger` and the `Log` facade every call site uses (gating; `scripts/check-unloggable.sh` type-checks each wrapper through both). The tap's audit run (7.6) of both roles (a password sign-in with a refresh token, refreshed twice; a verification request; a message each way, and one more decrypted by the agent after the app quit) finds no password, access or refresh token or message body in any Fabric emission, private values included, and hears each role's control canary (`debug`, `.private`). A 5,000-event undecryptable backlog writes at most 20 `notice`-or-above lines (7.1, binding). The gate: backlogs of well-formed Megolm messages of 50 sessions nobody shares, 100 and 1,000 events, each delivered as a real server delivers it, a `limited` `/sync` of the newest 20 (what tuwunel returns for the app's filter) and the notification gap fill's 100-event `/messages` pages for the rest, every event placed and the fill settled inside the measured window, write the same `notice`-or-above emissions, at most 20: nothing is logged per event above `debug` or per page above `info`, so ten times the backlog and its pages add no line and a 5,000-event backlog writes no more. `log show` over a `ProcessRig` run of both roles (a password user's account, a message each way, each role's canary) is a report, never a gate: the entries read, the entries holding the password, the access token or a message body (target 0), the canaries found. |
| BB-A18 | `requestsAreLocaleIndependent` (the encoding part in FabricAPITests, W2.1; the gate `LocaleIndependenceSystemTests/requestsAreLocaleIndependent`, W13.2) | FabricSystemTests (`ProcessRig`) | tuwunel behind a fault-proxy listener per host that keeps every request's bytes (`captureWire`) | The same session (the sign-in sheet's discovery, a refused email sign-in with capital I's, the password sign-in, the first sync and key upload, a message with digits and Turkish letters, a profile, the room directory, a page of history, a long poll) runs in one app `FabricHost` per locale, each started in it (`--locale`: region and first language in the argument domain, as a Mac set to them; `LANG` and `LC_ALL` change nothing on macOS): `en_US_POSIX`, then `tr_TR`, `ar_EG`, `fa_IR`. After the values that differ between any two runs are named (user, room, device, tokens, port, transaction IDs, server positions, event IDs, key material, the reset probe's random password), every run sent exactly the baseline's pieces: per method and path, each query parameter, header line and body. Every request carries `Accept-Language: *` (URLSession otherwise sends the Mac's languages, ES 1.3.3). |
| BB-A19 | `lostRoomCreationIsFoundByItsKeyAndNeverPostedAgain` (`LostResponseVerificationTests`, CR-W13-113) | FabricSyncTests | `ScriptedSendServer` (the `createRoom` response scripted as lost), a manual clock; the server's keeping of the idempotency key in `m.room.create` checked once against tuwunel by `ServerFactsInteropTests` | The `createRoom` response is dropped; Fabric finds the room by its idempotency key and creates no second room. |
| BB-A20 | `manifestRejectsLayeringAndAgentClosureViolations` | `scripts/lint.sh` | SwiftPM | Scratch copies of the manifest with an upward edge, with FabricUI added to the `FabricAgentRole` library's dependencies, and with a third dependency on the `Fabric` executable each fail evaluation (F11); a `main.swift` that differs from the dispatch template of 1.4.1 by one statement fails L15. |
| BB-A21 | `swallowedLongPollIsRestartedAndTheLoopOutlastsAServerErrorAnHTML429AndMalformedJSON` (`SyncStallSystemTests`) | FabricSystemTests (`HostRig`) | `MemoryHomeserver`, `InProcessPeer` | The server holds the long poll for 10 minutes of stall time on the manual clock, then answers 500, HTML 429 and malformed JSON: the loop restarts after twice the deadline, health shows the stall, and the peer's next message arrives within two polls after the fault clears. A restarted loop's requests are `timeout = 0`, computed requests whose first-byte waiting PN 1.10.2 excludes for up to 30 minutes, so the test advances 41 minutes of awake time (CR-W11-11). |
| BB-A22 | `largeCatchUpAtThresholdsPlusOneResumesAfterAHalt`, `appAfterTheAgentBootstrapsTheSkeletonsRoomsWithOneRequest` | FabricSystemTests (`HostRig`) | `MemoryHomeserver`, `InProcessPeer`, crash-point `fail` and `observe` rules of each member's `CrashScope` | A catch-up one past each bound of `SegmentBudget.standard` in the agent role: 25 rooms of 10 events (more than two room segments of 100), a join of 501 other members (more than a state part's 500), an encrypted room whose new Megolm key comes in the same response, and a push-rule change muting one room, making exactly seven units (three room segments, three state parts, the final segment). A halt at `afterSegment(2)` and one at the last state part (the unit before the final one), each followed by abandoning the member, leave the stored position as it was before the catch-up; it advances only with the final unit. Every unit that reaches its point is exactly one store transaction; a room segment adds at most 100 timeline rows and a state part at most 500 member rows; no event is placed twice; the joined room holds its 503 members; the encrypted messages decrypt; the muted room's messages are never presented, and no message is presented twice. An app after the agent runs the skeleton's bootstrap plan of 26 rooms with exactly one `since`-less request whose filter names no room (one past the 25 a request names), every row `done` (DC 6.5 "One request, not pages"). The 4 MiB spill is `SyncEngineSpillFileTests`'; the app launch during the join is BB-A33's case; transaction times and the agent's footprint are `LargeCatchUpReportTests` (CR-W13-94, CR-W13-131). |
| BB-A23 | `SendEchoMechanismTests/tenSendsShowTheirEchoesWhileTheirInboxCommitIsHeldAndNothingIsSyncedFirst`; the poster's record `ReconcilerWorkTests/eachPassRecordsWithoutASyncWhileTheBatchThatDecidedItsAddsSyncsTheLog` (FabricIntegrationTests; its 20 adds per pass: `ReconcilerWorkTests/passesAfterTwentyNewMessagesEachAddThemAndRecordInOneTransaction`); the deferred flush itself: `TestVFSTests/deferredCommitOfThePowerSafeStoreSyncsNothingAndLeavesTheWriterPowerSafe` (FabricStoreTests); passes never overlap, so the next pass waits for a held record, which is why the record syncs nothing: `ReconcilerWorkTests/passStartedWhileARecordIsHeldWaitsForItSoANotificationDismissedMeanwhileIsNeverAddedAgain` (FabricIntegrationTests, PN 1.8.3) | FabricSyncTests, FabricIntegrationTests, FabricStoreTests | a barrier holding the submissions before their inbox commit (`ClockFreeLatch`), the TestVFS sync ledger of the poster's store | While the barrier holds the ten submissions' commits, their echoes are published with no sync in the ledger before them; released, the ten power-safe commits sync the log once each and the import shows each send once; only the record commit waits (CR-W13-141). In each of three rounds the sync's commit of twenty messages syncs the poster's store's log once in full and the reconciler pass that adds the twenty and records them syncs nothing: the record commits with a deferred flush (2.4), so it never holds the owner's writer, which the batches commit through, for a sync that the X2 load stretches (CR-W13-175). A deferred commit of the account store syncs nothing, its writer reads `synchronous=FULL` again once it returned, and the durable commit after it syncs the log once in full. Account-store, inbox and registry writer connections report `synchronous=FULL`, `fullfsync=1`, `checkpoint_fullfsync=1`; agent and UI connections `synchronous=NORMAL`, `fullfsync=0`, `checkpoint_fullfsync=1` (store probe: weaker oracle). Echo p95 under the X2 `dd` load is ES-B6's report (CR-W13-99); the poster's adds under the same load are `notify.posterAdds.diskLoad` (`PosterUnderDiskLoadReportTests`, an agent-role host, each round timed to its twentieth add, CR-W13-175). |
| BB-A24 | `flowingBodyOnTheServerClockIsNeverCut` | FabricSystemTests (`HostRig`) | `MemoryHomeserver`'s paced body on its server clock (`pace`, `pacedBodies`) | A new device signs in through the agent role to a room of about 1 MB of `m.space.child` state; the server gives the skeleton's head after 90 s and then its body at 4 KB per second of the server clock, and the rig advances past ten minutes: the skeleton is asked for once and its body completes whole, never cut; the store reaches `initialized`; health reports catching up and never `syncStalled` (CR-W13-92, CR-W13-131). |
| BB-A25 | `CommandImportTests/reimportAfterSucceededIntentCreatesNothing` | FabricWorkTests | fake server, manual clock (CR-W13-46) | Inbox delete fails after import; the send and a `createRoom` succeed and their intents are deleted once the engine is quiescent; the owner leaves; the next owner re-imports both rows: no second event, no second room, no intent left, and the next pass prunes the tombstones. |
| BB-A26 | `parkedAccountSecurityHeadNeverBlocksOutboundCrypto` | FabricSystemTests | tuwunel, nio | `account.deleteDevices` parked on UIA, quit, agent acquires after a reboot-simulated boot-session change: the identity gate confirms, an encrypted reply and an OTK upload complete; registration of a `.mayPark` kind on an automatic lane fails (L13). |
| BB-A27 | `documentRetryMergesTheForeignEditExactlyOnce` (`SharedDocumentRaceTests`, CR-W13-113) | FabricSyncTests | `MemoryDocumentServer`, a foreign edit made inside the request, a manual clock | Drop the `m.direct` PUT response, edit the document from another client, restore after a halt: both entries survive; same for power levels and server ACL. |
| BB-A28 | `agentRoleOfTheSharedBinaryCreatesNoAppOnlyState` | FabricSystemTests (bundle variant in `gui`) | tuwunel, nio | The built `Fabric` executable started with `--fabric-role=agent` (launched through launchd from the rendered plist in the bundle variant) owns an account while 60 of nio's messages arrive, each awaited in the agent's store (no fixed duration): `heap` reports no instance of a class from WebRTC (`RTC*`), AVFoundation, AVKit, QuickLookUI, SwiftUI hosting or `NSWindow`/`NSView`; no thread carries a WebRTC, media or Core Animation render name; started with `--role agent`, `--fabric-role agent` or `--fabric-role=Agent` it exits with `EX_USAGE`, logs one `fault` and starts no UI (1.4.1). The bundle variant's bundle is signed `--debuggable` (1.4, CR-W12-88), the hardened runtime plus `get-task-allow`, so `heap` and `sample` read the agent's writable memory; a reading counts only when the tool exited 0, printed no not-debuggable notice and read something (at least one classified object, at least one thread), otherwise the test fails (`AppOnlyStateTests`). The class and thread censuses gate; the agent's footprint under the same traffic against the 9.1 agent memory row is the report `AgentBundleGuiReportTests/agentFootprintUnderTrafficReport` (lint L20; CR-W13-94, CR-W13-134). |
| BB-A29 | `tornCrashSafeFilesAreRecreatedWithoutStoppingDelivery` | FabricSystemTests | tuwunel, nio, store damage | Byte flips in a closed `agent.sqlite` and `ui.sqlite` (their logs' headers flipped too, so no log frame stands in for a damaged page): each is renamed aside and recreated; notifications continue with no loss and no re-alert of already shown ones (PN 1.8.4); the account store is byte-identical. The torn-write half, a log restarted over pages no sync covered, is proven in process at every durable instant under every power-loss model by `everyPowerCutLeavesACrashSafeFileOpeningWithAPrefixOfItsCommits` and, for the power-safe files, `everyPowerCutKeepsEveryReturnedCommitOfAPowerSafeFile` (FabricStoreTests, CR-W13-44). |
| BB-A30 | `unknownCommandKindWaitsInInboxAndRunsAfterUpdate` | FabricSystemTests | tuwunel, nio | An older-build owner meets an inbox row of a kind it does not know in room R followed by a known send in R and a send in room S: the S send goes out, the R rows stay in the inbox in order with no tombstone; a newer-build owner imports and sends both R rows in order; an old-build agent's reply is accepted by the inbox and sent once by the new owner. Intent variant: a send intent whose `payload_version` the older build does not know is neither run nor written by it (its attempt count unchanged, its lane waiting) and is sent once by the newer owner (attack R3-INTEGRITY-10). |
| BB-A31 | `editAfterFrozenBytesBecomesReplacement` | FabricIntegrationTests | tuwunel, nio, fault proxy | The proxy forwards a send and drops the response; ownership moves; the user edits the item: the server holds the original once and an `m.replace` with the edit, nio shows the edited text; an item edited while waiting offline is sent once with the edited text and no `m.replace`. Every wait is an event (the recorder's `PUT` coming back, the proxy's finished log, a commit showing a terminal phase), never a time limit (CR-W13-154). |
| BB-A32 | `roleDispatchSelectsOnlyByTheCanonicalArgument` | FabricCoreTests (unit) and `scripts/lint.sh` | `Packaging/agent.plist.template` | `LaunchRole.parse` returns `.agent` for the `ProgramArguments` array read from the checked-in plist template; `.app` for `[path]` and for `[path, "-NSDocumentRevisionsDebugMode", "YES"]`; and throws for `--role agent`, `--fabric-role agent` (two elements), `--fabric-role=Agent`, `--fabric-role=app`, a bare `agent`, and a repeated `--fabric-role=agent` (1.4.1; attacks R3-INTEGRITY-05, R3-NOTIFICATIONS-02). |
| BB-A33 | (a) `yieldCancelsARequestWithoutBytesAndTheAppOwnsWithNoClockAdvance` (`ByteLessYieldSystemTests`, 2 cases); (b) `flowingResponseIsFinishedByTheYieldingAgentAndDeliveredOnce` (`TakeoverTraceSystemTests`, CR-W13-141) | FabricSystemTests (`HostRig`) | 2 members, `MemoryHomeserver` (for (b) its server-clock pacing, `MemoryHomeserver.pace`), `InProcessPeer` | Agent owns; (a) the server holds its long poll and, in a second case, keeps holding it while the agent's clock advances 90 s past the poll's timeout and first-byte deadline, so the request in flight is the agent's next one: an app launch makes the agent cancel the request at the yield (the server logs it withdrawn), and the app owns at exactly the next generation with no clock advance between the launch and `owning`, its first `/sync` from the position the agent committed, never two in flight; (b) the agent's `/sync` is answered with about 60 KB of room state whose body flows at 1 KB per second of the server clock, and an app is launched while it flows: the app does not own while the body flows; once the rig's clocks moved past its last byte, the app owns at exactly the next generation, the body was delivered whole and once, and the server is asked for that response's `since` once (3.3; attacks R3-PERFORMANCE-01, R3-PERFORMANCE-10). The 300 ms figures are reports (9.1, CR-W13-92). |

Weaker oracles: where no counterpart can observe a backbone property directly
(the `fullfsync` flag on a commit, the absence of store, crypto or network
calls on the main actor), the
test uses an in-process probe and labels the result as a weaker oracle in its
documentation comment.

---

## Appendix. Superseded facts

These rows described the earlier ad-hoc-signed probe bundle or the two-bundle
layout. They keep their numbers so references resolve; the last column names
what replaced each one.

| Id | What it recorded | Replaced by |
|----|------------------|-------------|
| F17 | `notificationSettings()` answers `.notDetermined` in a CLT-built bundle, `SMAppService.status` is `.notFound` before registration, and a re-sign made launchd refuse a registered agent; all observed on an ad-hoc-signed probe bundle (PN F-PN3). | F23 and F24 with the wave-0 checks W0-7 and W0-12 (PLAN W0.7); registration is verified by liveness, never by `status` (PN 1.2.3). |
| F19 | Behaviour of the two-bundle layout under one code-signing identifier (withdrawn). | F23 (one bundle, Apple Development signing); posting still requires `.authorized` or `.provisional` (PN 1.8.1). |
