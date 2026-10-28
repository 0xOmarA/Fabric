# Fabric architecture 00: the backbone

Status: binding. This file fixes the cross-cutting contracts that the four
subsystem designs (`10-process-and-notifications.md`, `20-data-core.md`,
`30-e2ee-and-identity.md`, `40-edge-and-surface.md`) build on. A subsystem
design may add detail inside these contracts; it may not contradict them.
Changing a contract follows section 10.5.

Integration revision (2026-10-03): every "Backbone issues" request of the four
subsystem documents and every break of `attacks/*.md` has been decided; the
accepted changes are applied in place below and the decisions are recorded in
`attacks/RESOLUTION.md`. The entry point to the whole design is
`docs/ARCHITECTURE.md`.

Round-two revision (2026-10-03): the breaks of `attacks/round2/` assigned to
the backbone and data-core, the owner's signing decision (one Apple Development
certificate) and the verified single-bundle agent model (the agent is the
headless role of the app's own executable) are applied in place; decisions are
recorded in `attacks/round2/RESOLUTION-data-core.md`, and the backbone changes
requested by `attacks/round2/RESOLUTION-notifications.md` and
`attacks/round2/RESOLUTION-e2ee-edge-plan.md` are applied in place as well.

Round-three revision (2026-10-03): the breaks of `attacks/round3/` whose
primary target is the backbone or data-core are fixed in place, with decisions
in `attacks/round3/RESOLUTION-data-core.md`. Mechanisms were removed or made
stricter rather than patched: role dispatch has one canonical specification
(1.4.1) that refuses rather than falls back; spill files are process scratch
that no committed row depends on (2.1); a yield waits only for a response that
is already receiving bytes (3.3); a quarantined delta's gap reaches the
response's end and its receipts are applied at once (2.7); failed intents
never block their successors (4.2).

Inputs: `docs/REQUIREMENTS.md`, `docs/research/FAILURE-MODES.md` (Laws 1 to 24, critical modes
C1 to C106), the domain reports under `docs/research/failure-modes/`, the
Matrix v1.19 spec in `.tools/matrix-spec`, and facts verified on this machine
(section 0.3). The v1 draft in `docs/archive/v1/` was mined for verified facts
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
| F11 | The target graph rules are checked by every build (1.3). |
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
fixed by this document and changes only through 10.5; the owner implements it.

| L | Target | Kind | Owner | Responsibility | Depends on | Frameworks allowed |
|---|--------|------|-------|----------------|-----------|--------------------|
| 0 | `FabricJSON` | library | DC, frozen API | Tape parser over `Data`, `JSONView`, `RawJSON`, `JSONValue` (byte-exact keys, lossless numbers), canonical JSON, `JSONDecodable`/`JSONEncodable` (and `JSONCodable`, both) with typed throws, `Decoded<T>` (8.2). | none | Foundation (`Data` only) |
| 0 | `FabricSQLite` | library, unsafe island | DC | The only code touching the SQLite C API: connections, statements, typed binding, transactions, serial executors, DQS off, result-code mapping. | none | SQLite3, Dispatch |
| 0 | `WebRTC` | binary target | ES | Google WebRTC M154 XCFramework, path `.tools/vendor/WebRTC.xcframework`. | none | n/a |
| 0 | `FabricTestScratch` | test support | DC | Scratch folders of tests inside the repository (CR-W0-11): one folder per test process under `<repository>/.build/test-scratch/` (or `FABRIC_TEST_SCRATCH_ROOT`, which `scripts/test.sh` sets to a folder of its run), guarded by a `flock` on a lock file opened close-on-exec (`O_CLOEXEC`, so no child ever inherits it) and held for the life of the process; the first use sweeps the folders of processes that are gone, touching only entries named `<pid>-<8 hex digits>` (with `.lock` or the staging `.<name>.lock-new`), so a root shared with other tools keeps everything else; `withScratchDirectory(named:)` scopes delete their folder when they return, throw or are cancelled, and `TestScratch.folder()`/`newFolder(named:)` hand out folders of the innermost scope. Linked by every test target, `FabricTestHarness`, `FabricTestDoubles` and `FabricBench`. | none | Foundation, os, Synchronization, System |
| 1 | `FabricTestScratchTesting` | test support, test targets only | DC | The `.scratchDirectory` Swift Testing trait: a `withScratchDirectory` scope around every test case it applies to (CR-W0-11). The only test-support target that imports `Testing`, which is why no executable links it. | FabricTestScratch | Foundation, Testing |
| 1 | `FabricCore` | library, frozen API | DC | Identifiers and byte identity (8.5), `Knowledge` and the uncertainty enums (5.5), `FailureClass` and `RetryPolicy` (5.1, 4.6), secret and user-text wrappers (7.3), time sources and `ServerInstant` (3.7), the time kernel (`Activity`, tracked groups and waits, `WakeSignal`, `SystemSleep`, `OpenedClock`, `Stopwatch`, `JitterSource`; 3.7, CR-W13-19), `TraceID`, `CommitSeq`, `OwnershipGeneration`, `AccountKey`, `AttentionFacts` and beside it the `InputIdleSource` protocol (system-wide input idle time, 2.3), `SyncBatchKind`, `ObservationWindow`, `DestructiveConsent`, `ReadEvidence`, `NotificationIdentifier` (the value carried by `CommandOrigin`, 4.3; PN defines its encoding), `LaunchRole` and `LaunchArgumentError` (the role dispatch of the bundled executable, 1.4.1), the `Log`/`Signposts` facade (7), `FabricPaths`, generated `BuildIdentity`, debug `CrashPoint`. | FabricJSON | Foundation, os, Synchronization |
| 2 | `FabricProtocol` | library | DC (folder `Crypto/` owned by EI) | Matrix data model: room versions and their rules, event envelopes per location, every content type with open enums, relations, redaction algorithms, power levels, push-rule data model, sync wire models, to-device and key wire models. | implicit only | Foundation |
| 2 | `FabricCrypto` | library | EI | Pure primitives and protocols: X25519/Ed25519/HKDF/HMAC/AES (CryptoKit + CommonCrypto), Olm, Megolm, SAS, SSSS, backup cipher, attachment cipher, QR codec. No I/O, no state. | implicit only | CryptoKit, CommonCrypto |
| 2 | `FabricStore` | library, frozen API | DC | Store engine: file layout, open and migrate (module schemas), role locks and `OwnershipLease`, `FencedWriter`, `ReaderPool`, `WriteTransaction` and the commit pipeline (2.3), projection registry, `ChangeFeed`, sealed-column codec over a `SealingKeyProvider`, command inbox database (4.2). Knows no Matrix semantics beyond identifiers. | FabricSQLite | Foundation, CryptoKit (sealing), os (logging), Synchronization (Mutex) |
| 2 | `FabricTestHarness` | test support | DC (core: tuwunel, nio, fault proxy, port reservation, `CrashPoint` driver); ES (folders `Calls/`, `Auth/`, `Media/`: aiortc peer, OAuth browser stand-in, ES faults; `Design/`: the design harness of DESIGN.md 5, CR-W14-14); EI (`Peers/EI/`); PN (`Peers/PN/`) | Spawns tuwunel (template clones, capped pools), matrix-nio, vodozemac and aiortc peers over JSON lines with stdin lifelines, the fault proxy (profiles `spec-minimum`, `lazy-everywhere`, `hostile`, `skewed-age`), port reservation. Imports no Fabric code above `FabricCore`. | FabricTestScratch | Foundation, Network |
| 3 | `FabricAPI` | library | ES | `Endpoint` protocol and all 166 operations, `MatrixErrorKind` (52 codes + `M_UNKNOWN_POS`), UIA types, `NetworkFailure` (5.1), the `RequestSender`, `TransferSender` and `CredentialSource` protocols, the only media URL builder. | FabricProtocol | Foundation |
| 3 | `FabricWork` | library, frozen API | DC | Durable intent engine: command import, intents, steps, lanes, dependencies, verification, resume, application of `RetryPolicy` (4). | FabricStore | Foundation, os (logging only) |
| 3 | `FabricPush` | library | PN | Pure push-rule evaluator, spec default rules (generated Swift), `PushEvaluationContext`, notify/highlight/sound decisions, `PushContextSource` protocol. | FabricProtocol | Foundation |
| 3 | `FabricRichText` | library | ES | One HTML tokenizer and sanitiser into a typed document tree; projections to attributed text, plain text (notifications, previews, search, accessibility), Markdown-to-HTML for the composer; reply-fallback stripping; mention and link detection. | FabricProtocol | Foundation |
| 3 | `FabricStrings` | library | ES | Generated typed `L10n` strings and the single-pass positional `L10nFormatter` with base-language fallback, used by the app and by the agent's notification texts (ES 1.8.13). | FabricCore implicit | Foundation, os |
| 4 | `FabricNet` | library | ES | URLSession transport and the single `RequestCoordinator` (single flight, negative cache, per-server breakers, per-operation 429 pause (keyed by `RequestScope` and `OperationID`; `RateClass` is only the concurrency pool, ES 1.3.5), connectivity gate, first-byte and idle deadlines, byte-progress reporting, resumable transfers); classification into `NetworkFailure`; implements `RequestSender`, `TransferSender`. | FabricAPI, FabricProtocol | Foundation, Network, CryptoKit (single-flight body digests) |
| 4 | `FabricE2EE` | library | EI | Crypto state machine over `WriteTransaction`: device tracking, OTK and fallback lifecycle, Olm and Megolm session management, key distribution and withheld, forwarding, decryption service and undecryptable index, cross-signing, verification, SSSS, backup, trust, history sharing; `CryptoIngest`, `EncryptionService`, `RoomFactsSource` (declared here, implemented by DC). | FabricCrypto, FabricProtocol, FabricStore, FabricWork, FabricAPI | Foundation |
| 4 | `FabricAccount` | library, unsafe island files | EI | Secret store (Keychain), credential storage and the owner-only token refresher, discovery, login (password, OAuth, SSO, UIA), account registry, store identity binding, rollback and copy detection (host UUID, boot session), logout journal; implements `CredentialSource` and `SealingKeyProvider`; declares `WebAuthenticator`. | FabricAPI, FabricStore, FabricWork, FabricCrypto, FabricProtocol | Foundation, Security |
| 4 | `FabricVoIP` | library | ES | Call signalling state machine (`m.call.*`), glare, call-state projection (ring facts, answered elsewhere), TURN credential cache, `CallMediaEngine` protocol. No WebRTC import. | FabricProtocol, FabricStore, FabricWork, FabricAPI | Foundation |
| 4 | `FabricMedia` | library | ES | Media repository for display: one fetch state machine per resource, thumbnail and download cache (app-only SQLite index), ImageIO decoding at display size, animated frames, attachment decryption on download; declares `OutgoingMediaReader` (implemented by DC). | FabricAPI, FabricCrypto, FabricProtocol, FabricSQLite | Foundation, ImageIO, AVFoundation, UniformTypeIdentifiers, CoreGraphics, CoreVideo, CryptoKit |
| 4 | `FabricTextLayout` | library, unsafe island file | ES | Core Text layout and measurement off the main thread. | FabricRichText, FabricProtocol | CoreText, CoreGraphics |
| 5 | `FabricSync` | library | DC | Sync engine (classic `/v3/sync`), normalisation, batch pipeline, room state, timeline with persisted gaps, pagination, membership completeness, summaries, receipts and unread projections, relations index, outgoing room events including media upload steps, per-room repair, shared-document (account data and state) editor; implements `RoomFactsSource`, `PushContextSource`. | FabricE2EE, FabricCrypto, FabricWork, FabricStore, FabricAPI, FabricProtocol, FabricPush, FabricRichText | Foundation |
| 5 | `FabricSearch` | library | DC | Search index projection in the account store (FTS5), coverage tracking, back-fill jobs, query engine. | FabricE2EE, FabricStore, FabricWork, FabricRichText, FabricProtocol | Foundation |
| 5 | `FabricCallMedia` | library | ES | `CallMediaEngine` over WebRTC. App only. | FabricVoIP, FabricProtocol, WebRTC | Foundation, AVFoundation, CoreMedia, CoreVideo, ScreenCaptureKit |
| 6 | `FabricNotify` | library | PN | Notification ledger projection (horizon eligibility, arrival classification, catch-up policy, focus suppression, withdrawal, presented rows), `PresentationReconciler` (the owner's poster, 3.6), `NotificationPresenter` protocol, delivery-health model. | FabricSync, FabricE2EE, FabricVoIP, FabricPush, FabricRichText, FabricStrings, FabricWork, FabricStore, FabricProtocol | Foundation |
| 7 | `FabricRuntime` | library | PN | Process roles (`ProcessRuntime(role:)`), `OwnershipCoordinator` (acquire, yield, handover policy), `AccountRuntime` composition (registers projections, intent kinds, command handlers; wires protocols to implementations), supervision, startup state machine, delivery watchdog, OS-event protocols. Shared by both roles and the test host. | FabricNotify, FabricSync, FabricSearch, FabricE2EE, FabricAccount, FabricNet, FabricVoIP, FabricWork, FabricStore, FabricAPI, FabricPush, FabricProtocol | Foundation |
| 8 | `FabricPlatform` | library | PN | macOS adapters: `UNUserNotificationCenter` presenter, `SMAppService` registration, `NSWorkspace` sleep/wake/session, `NWPathMonitor`, `DistributedNotificationCenter` process signals, holder verification with `NSRunningApplication`, system input idle (`SystemInputIdle` over `CGEventSource`, implements `InputIdleSource`), `OSLogStore` exporter. | FabricRuntime, FabricNotify, FabricStore | AppKit (NSWorkspace, NSApplication, NSRunningApplication only), CoreGraphics (`CGEventSource` input idle only), UserNotifications, ServiceManagement, OSLog, Network |
| 8 | `FabricPresentation` | library, MainActor default | ES | `@Observable` view models, item builders, formatters, search and settings models. No AppKit. (The attention publisher lives in FabricUI; the receipt gate is PN's, in FabricRuntime.) | FabricRuntime, FabricSync, FabricSearch, FabricE2EE, FabricAccount, FabricWork, FabricStore, FabricProtocol, FabricAPI, FabricVoIP, FabricMedia, FabricRichText, FabricTextLayout, FabricStrings | Foundation, Observation |
| 8 | `FabricTestDoubles` | test support | each owner, own folder | `FakeRequestSender`, `TestTimeSource`, `RecordingPresenter`, `EphemeralSecretStore`, synthetic sync bytes, crash-point driver. | FabricRuntime and every target whose protocol it fakes, FabricTestScratch | Foundation, Synchronization |
| 9 | `FabricUI` | library, MainActor default | ES | AppKit and SwiftUI views, Core Text drawing, accessibility, `ASWebAuthenticationSession` (`WebAuthenticator`), `AttentionPublisher` (publishes `AttentionFacts`). | FabricPresentation, FabricPlatform, FabricAccount, FabricRichText, FabricTextLayout, FabricMedia, FabricCallMedia, FabricVoIP, FabricProtocol, FabricStore, FabricWork, FabricSync, FabricStrings, FabricAPI | AppKit, SwiftUI, QuartzCore, AVKit, QuickLookUI, AuthenticationServices, CoreImage |
| 9 | `FabricAgentRole` | library | PN | The headless role of the one `Fabric` executable (`AgentRole.run()`, `AgentDelegate`): `AgentRole.run()` sets activation policy `.prohibited`, installs `AgentDelegate` and signal handling and runs `ProcessRuntime(role: .agent)`. Everything the agent process executes is reachable from here and nothing else (G3). | FabricPlatform, FabricRuntime | Foundation, AppKit (run loop and activation policy only) |
| 10 | `FabricAppRole` | library, MainActor default | ES | The app role: `AppRole.run()` and the app role's composition root (runtime in role `.app` plus UI), called by the role dispatch of `Fabric`. | FabricUI, FabricPresentation, FabricPlatform, FabricRuntime, FabricAccount, FabricAPI, FabricCallMedia, FabricE2EE, FabricNet, FabricNotify, FabricRichText, FabricStore, FabricStrings, FabricSync, FabricTextLayout, FabricVoIP, FabricWork, FabricSearch, FabricProtocol, FabricMedia | AppKit |
| 10 | `FabricHost` | executable, test only | PN | Headless runtime in role `.app` or `.agent` with JSON-lines control, used by system tests (1.5). Never bundled. Its `signIn` and session lines drive FabricUI's production sign-in model and sessions component (CR-W12-30), so it links FabricUI with the WebRTC run paths; its window lines (preview, directory, profile, message search) use the panes' components, so it links FabricSearch too. | FabricRuntime, FabricPlatform, FabricTestDoubles, FabricUI, FabricSearch | Foundation |
| 10 | `FabricBench` | executable, test only | DC (benchmarks per owner folder) | Release-mode budget benchmarks (9, Law 22). | FabricRuntime, FabricTestDoubles, FabricTextLayout, FabricMedia, FabricRichText, FabricNet, FabricAPI, FabricSync, FabricStore, FabricProtocol, FabricE2EE, FabricCrypto, FabricAccount, FabricWork, FabricTestScratch | Foundation |
| 10 | `FabricPlatformProbe` | executable, test only | PN | The wave-0 platform probes (PLAN W0.7) that need code of their own (post a probe notification, write the Keychain item); bundled only by the `platform` suite under PN's scratch identifier, with its own `main.swift` and its own `--platform-probe=<name>` argument. It is never part of the production bundle, and it adds no role to `Fabric`: probes about the two roles start the production `Fabric` executable (1.4.1). It reaches notifications and the Keychain only through FabricPlatform and FabricAccount, so G5 holds; it names the values of the FabricPlatform adapters it re-runs PN-P1 to PN-P6 through (registration status, presenter requests, process classification, activation launches, process signals) from FabricRuntime, FabricNotify and FabricStore. | FabricPlatform, FabricAccount, FabricRuntime, FabricNotify, FabricStore | Foundation, AppKit (run loop and activation policy only), os, UserNotifications, ServiceManagement, Security (wave-0 probes; W10.1 re-runs them through the production adapters) |
| 10 | `FabricTestDriver` | executable, test only | PN | The platform suite's Accessibility driver (PN 4.2, ES 1.13.7, PLAN W0.7): an `LSUIElement` application in its own bundle `build/Fabric Test Driver.app` (`app.fabric.mac.testdriver`, signed by `scripts/bundle.sh sign`), started through LaunchServices and reached over JSON-lines files; it clicks banners, answers the permission prompt, switches System Settings and Control Center items and reports Dock, menu-bar and switcher presence, so no platform check needs the owner beyond one Accessibility grant. Never part of the production bundle; no Fabric target depends on it. | implicit only | Foundation, os, AppKit (run loop, `NSWorkspace`, `NSRunningApplication`), ApplicationServices (Accessibility API; out-pointer calls in its island file, 1.6), CoreGraphics (window list, key events) |
| 11 | `Fabric` | executable | PN | The one bundled executable. `Sources/Fabric/main.swift` (created by PLAN W0.7) is the role dispatch of 1.4.1 (G8, lint L15): `LaunchRole.select(CommandLine.arguments)` (FabricCore) chooses `AppRole.run()` when no role argument is present, or `AgentRole.run()` for exactly `--fabric-role=agent`, which only the launchd plist passes (1.4); any other role-like argument is refused with a `fault` log and `EX_USAGE`, never read as the app role. Links WebRTC through FabricAppRole. | FabricAppRole, FabricAgentRole | none (references only `LaunchRole`, `AgentRole` and `AppRole`) |

### 1.2 Graph rules

| Rule | Statement | Enforced by |
|------|-----------|-------------|
| G1 | A target depends only on targets of strictly lower level and imports only its direct dependencies. `FabricCore` and `FabricJSON` are implicit direct dependencies of every target at level 2 or above ("implicit" in 1.1); the dependency column lists the others. | `precondition` in `Package.swift` (F11); lint L1 for imports. |
| G2 | A contract that a lower level consumes and a higher level implements is a protocol declared at the lowest consuming level (`RequestSender` in FabricAPI, `ProcessSignals` in FabricStore, `RoomFactsSource` in FabricE2EE, `PushContextSource` in FabricPush, `SealingKeyProvider` in FabricStore, `CredentialSource` in FabricAPI, `NotificationPresenter` in FabricNotify, `CallMediaEngine` in FabricVoIP, `WebAuthenticator` in FabricAccount). Concrete wiring happens only in composition roots: `FabricRuntime`, `FabricPlatform`, the executables. | Review; a cross-level `import` fails G1. |
| G3 | The transitive closure of the `FabricAgentRole` library excludes `FabricPresentation`, `FabricUI`, `FabricTextLayout`, `FabricMedia`, `FabricCallMedia`, `WebRTC`, `FabricAppRole`, `FabricTestHarness`, `FabricTestDoubles`, `FabricTestScratch`, `FabricTestScratchTesting`. Because the agent is a role of the one `Fabric` executable (1.4), the closure rule binds the code the agent role can call, not the binary: the binary links app-only code, which is inert in the agent role (F22) because nothing reachable from `AgentRole.run()` can name it. | `precondition` on the computed closure; BB-A28 measures the running role. |
| G4 | The closure of the bundled executable `Fabric` (and with it the closures of `FabricAppRole` and `FabricAgentRole`) excludes test-support targets. `FabricHost`, `FabricBench`, `FabricPlatformProbe` and `FabricTestDriver` are the only other executables; they are test executables and are never part of the production bundle (only the `platform` suite bundles `FabricPlatformProbe`, under PN's scratch identifier, and `FabricTestDriver`, in its own bundle). Test-support targets never import `Testing`, except `FabricTestScratchTesting`, which only test targets link (CR-W0-11). | `precondition`; lint L1. |
| G8 | Role dispatch happens before any other code: `Sources/Fabric/` holds only `main.swift`, which is the checked-in dispatch template of 1.4.1 (select the role with `LaunchRole.select`, call one `run()`); no global, no initialiser and no import other than the two role libraries exists in the executable target (`LaunchRole` comes from FabricCore, an implicit dependency, G1), so nothing app-only can run before or instead of the role choice. Swift globals are lazy, so app-only state is created only when `AppRole.run()` reaches it. | Lint L15 (byte comparison with the template); BB-A28, BB-A32. |
| G5 | Framework imports per target follow the last column of 1.1. In particular: SQLite3 only in FabricSQLite; CommonCrypto only in FabricCrypto; Security only in FabricAccount; `URLSession` only in FabricNet and FabricTestHarness; AppKit/SwiftUI only in FabricUI, FabricPlatform, FabricAppRole, FabricPlatformProbe, FabricTestDriver and FabricAgentRole (the agent role: run loop and activation policy only); ApplicationServices (the Accessibility API) only in FabricTestDriver; UserNotifications and ServiceManagement only in FabricPlatform; CoreText only in FabricTextLayout; WebRTC only in FabricCallMedia. | Lint L1 (`import` scan per target directory). |
| G6 | Each target has one owner. Another subsystem changes it only by requesting the change from its owner. Shared test targets are split into owner folders. | The Owner column of 1.1; review. |
| G7 | No SwiftPM resources anywhere. Tables (SAS emoji, HTML entities, push default rules, build identity) are generated Swift checked in with a stamp test. | Manifest has no `resources:`. |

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

for node in nodes {
    for dep in directDeps(node) {
        precondition(byName[dep] != nil, "unknown dependency \(node.name) -> \(dep)")
        precondition(byName[dep]!.level < node.level, "layering violation: \(node.name) -> \(dep)")   // G1
    }
}
let agentForbidden: Set<String> = ["FabricPresentation", "FabricUI", "FabricTextLayout", "FabricMedia",
                                   "FabricCallMedia", "WebRTC", "FabricAppRole",
                                   "FabricTestHarness", "FabricTestDoubles"]
precondition(closure(of: "FabricAgentRole").isDisjoint(with: agentForbidden),
             "agent role reaches app-only code")                                                   // G3
let testSupport: Set<String> = ["FabricTestHarness", "FabricTestDoubles"]
precondition(closure(of: "Fabric").isDisjoint(with: testSupport), "bundled executable links test support") // G4
precondition(byName["Fabric"]!.deps.sorted() == ["FabricAgentRole", "FabricAppRole"],
             "the executable only dispatches roles")                                               // G8

// Targets are generated from `nodes`; test targets are appended: one `<Library>Tests` per library,
// plus FabricIntegrationTests, FabricInteropTests, FabricSystemTests, FabricDesignTests (1.5).
```

`Package.swift` is the one file where `!` and `precondition` are allowed: a
manifest failure is a build failure, which is the point. The orchestrator owns
`Package.swift`; owners request rows.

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
what launchd starts from the plist. The agent role sets activation policy
`.prohibited` before its run loop starts, so it never shows a Dock icon, menu
bar or window (confirmed by the wave-0 check of F24). Resources (icon, ring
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
  `--timestamp`, no hardened runtime. After signing, `bundle.sh` reads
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
  authorisation and Keychain writes (F23, PN F-PN14). No hardened runtime (the build is not notarised; the probe of F23 ran without
  it), so library validation does not reject the re-signed WebRTC framework.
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
| Test-suite arguments | `--self-test <case>` (ES-S2 of ES 4.3, EI 4.2 keychain suite), `--perf-scenario` and `--perf-root` (ES 1.10) and the `FABRIC_TIMING` environment value (PN-S28b) are read by `AppRole.run()` or `AgentRole.run()` after dispatch, and only in bundles that `scripts/bundle.sh` assembles for a test suite (`gui`, `platform`, `keychain`, bench); a production bundle ignores them. None is role-like, so `LaunchRole.parse` ignores them and they can never select or refuse a role. |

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
| `<Library>Tests` (one per library) | Unit tests, no network, no processes. | none, or spec vectors |
| `FabricIntegrationTests` | One `FabricRuntime` against tuwunel; folders per owner. | tuwunel |
| `FabricInteropTests` | Fabric against matrix-nio, vodozemac primitives, aiortc. | nio, vodozemac, aiortc |
| `FabricDesignTests` | Wave 14's verification harness (DESIGN.md 5.2 to 5.6): `DesignScene`, the production app role composed in process over the real FabricNet transport to tuwunel behind the fault proxy, signed in through the sign-in form and synced from the design corpus that nio peers seed; offscreen renders with sidecars, the audits of DESIGN.md 5.5 and critic packets. Run by `scripts/test.sh design`, not part of `all` (CR-W14-14). | tuwunel, nio |
| `FabricSystemTests` | Two or three `FabricHost` processes on one root (roles `.app` and `.agent`) plus tuwunel and nio: ownership, handover, notifications, crash points, log export. BB-A28 additionally runs the built `Fabric` executable in its agent role. | tuwunel, nio |
| Optional Instruments and UI automation layer (F25) | `scripts/test.sh profile` (dispatching to `scripts/profile.sh`) records FabricBench scenarios and BB-A22/BB-A28 under `xctrace` (Time Profiler, Allocations, os_signpost) and checks the signpost intervals of 7.5 and the agent role's allocations against 9.1; `scripts/test.sh gui-automation` (dispatching to `scripts/gui-automation.sh`) drives the signed bundle with an XCUITest runner generated under `.tools/` and built with `xcodebuild`. Neither replaces a Swift Testing suite, and no budget depends on it: they add evidence where a budget or a GUI flow benefits from a trace. | tuwunel, nio |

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
killed, and a folder holding a mount point cannot be deleted; BB CR-W13-3). Tests take their folders from `FabricTestScratch` (lint L16); without
`FABRIC_RUN_DIR` the harness's run folder lies in the test process's scratch folder. No automated test registers an `SMAppService`
item or touches the login keychain except the opt-in `scripts/test.sh
keychain` suite, which deletes what it creates.

### 1.6 Unsafe islands

`unsafe` appears only in these files (lint L2 allowlist):

| File | Why no safe API exists |
|------|------------------------|
| `Sources/FabricSQLite/**` | SQLite's C API takes and returns raw pointers and opaque handles. |
| `Sources/FabricStore/Isolation/StoreExecutors.swift` | Custom serial executors for the writer and reader actors (`asUnownedSerialExecutor()`, F13), so blocking SQLite calls never occupy the cooperative pool. |
| `Sources/FabricCrypto/Primitives/CommonCryptoShim.swift` | AES-CBC, AES-CTR and PBKDF2 take raw pointers. |
| `Sources/FabricCrypto/Primitives/SharedSecretBytes.swift` | CryptoKit `SharedSecret` exposes bytes only through `withUnsafeBytes` (Olm's triple Diffie-Hellman). |
| `Sources/FabricAccount/Keychain/KeychainCalls.swift` | `SecItemCopyMatching`/`SecItemAdd` result out-pointers. |
| `Sources/FabricAccount/Platform/HostIdentity.swift` | `gethostuuid()` and `sysctlbyname("kern.bootsessionuuid")` take raw buffers (EI H1, F20). |
| `Sources/FabricTextLayout/CoreTextBridge.swift` | Core Text out-pointer and buffer APIs. |
| `Sources/FabricCallMedia/Capture/SyntheticFrameSource.swift` | `CVPixelBufferCreate` out-pointer and pixel writes for test frames (ES E4), and the unsafe read of `dataY` that reads the frame-counter picture back from received I420 frames (CR-W8-1). |
| `Sources/FabricTestDriver/Accessibility/AccessibilityCalls.swift` | `AXUIElementCopyAttributeValue`, `AXUIElementCopyActionNames`, `AXUIElementCopyAttributeNames` and `AXUIElementCopyElementAtPosition` out-pointers, and the narrowing of a `CFTypeRef` to `AXUIElement`, which a checked cast cannot express (test-only driver, ES 1.13.7; CR-W0-10). |
| `Sources/FabricUI/Accessibility/AccessibilityNotificationIsland.swift` | `NSAccessibility.post(element:notification:)` re-posts `focusedUIElementChanged` for a replaced row view (ES 1.8.5, R1-P16); the SDK marks the `NSAccessibility` namespace unsafe, its C functions are obsoleted in Swift, and the safe `AccessibilityNotification` has no focus-changed notification (CR-W11-8). |
| `Sources/FabricHost/Environment/OwnFootprintIsland.swift` | `proc_pid_rusage(getpid(), RUSAGE_INFO_V4)` fills a `rusage_info_v4` through a pointer rebound to `rusage_info_t`: the test host's own `phys_footprint`, answered on its `footprint` control line so PN-S28c never inspects another process (CR-W11-13); and `malloc_zone_statistics(nil, _:)` filling a `malloc_statistics_t` through a pointer: the host's live heap (`OwnHeap`), answered on the same line as `heapInUse` (CR-W13-14). |
| `Sources/FabricAppRole/Launch/OwnFootprintIsland.swift` | The same `proc_pid_rusage(getpid(), RUSAGE_INFO_V4)` call for the app: the bench bundle's own `phys_footprint` and lifetime maximum for `app.memory` and `app.mediaScroll` (ES 1.10), so no tool inspects the app from outside (CR-W12-10). |
| `Sources/FabricTestHarness/Process/OwnFootprintIsland.swift` | The same `proc_pid_rusage(getpid(), RUSAGE_INFO_V4)` call for a test process (`ProcessFootprint`): the footprint budgets of in-process workloads (an exit-test child of the integration suite) read their own `phys_footprint` and lifetime maximum instead of running `/usr/bin/footprint` against themselves (ES 1.13.1; CR-W0-15); and `mmap`/`munmap` of anonymous pages that a test writes and gives back (`TransientPages`), a peak the current footprint drops below, which memory from the Swift allocator cannot make because the system allocator keeps a freed large block (CR-W0-16). |
| `Tests/FabricDesignTests/Support/ViewTreeIsland.swift` | AppKit declares a view's `nextKeyView` and a text view's `textStorage` as `assign` properties, imported as `unowned(unsafe)`: the design harness records each view's next key view and a text view's runs in a render's sidecar (DESIGN.md 5.4 step 6), and a fixture builds a key-view loop (CR-W14-14). |

### 1.7 Lint rules

`scripts/lint.sh` (DC) runs in `scripts/test.sh` before the tests; any finding
fails the run. Allowlist files are owned by DC; owners request entries. Run on its own or by the runner, it keeps
its scratch files in a folder `.build/lint-tmp/run-XXXXXXXX/` of the repository it belongs to, points `TMPDIR` into
that folder for every tool it starts (so SwiftPM's `TemporaryDirectory.*` folders and lock files of its `swift package`
calls stay there), and deletes it at exit; it holds the folder's `run.lock` on descriptor 7, which its tools inherit,
and a later run deletes a folder whose lock is free, sweeping and creating under `.build/lint-tmp/.runs.lock`
(CR-W0-11).

| Rule | Checks |
|------|--------|
| L1 Imports | Every `import` in `Sources/<Target>/` is a direct dependency of that target (from `swift package dump-package`) or a framework allowed for it in 1.1; test-support targets do not import `Testing`. |
| L2 Unsafe | The `unsafe` keyword appears only in the island files of 1.6. |
| L3 Uncertainty | No `package func` under `Repositories/`, `Credentials/`, `Capabilities/` or `CryptoState/` folders returns an `Optional` (5.5). |
| L4 Forbidden APIs | `print`, `debugPrint`, `NSLog`, `os_log`; `Date()`/`Date.now` outside FabricPresentation, FabricUI and log export; `localizedLowercase`, `lowercased(with:)`, `uppercased(with:)`, `capitalized(with:)`, `NumberFormatter`, `DateFormatter`, `Locale.current` outside FabricPresentation and FabricUI; `String(format:)` outside them; `URLSession` outside FabricNet and FabricTestHarness. |
| L5 Allowlists | Calls of `reveal…` and `withSecretBytes` only in files listed in `scripts/reveal-allowlist.txt` (7.3); `DestructiveConsent(` only in `scripts/consent-allowlist.txt` (5.4). |
| L6 Doc comments | `swift package dump-symbol-graph --minimum-access-level private --skip-synthesized-members`: every symbol whose location is in the module's own sources has a doc comment (verified to work under the CLT; compiler-synthesised memberwise initialisers excluded). |
| L7 `@concurrent` | An `async` free or static function whose name contains `parse`, `decode`, `decrypt`, `layout`, `measure` or `index` is `@concurrent` or listed in `scripts/concurrent-allowlist.txt` with a reason. |
| L8 Task roots | `Task {` and `Task.detached` appear only in files listed in `scripts/task-roots.txt`. |
| L9 Tests | Each `@Test` body contains exactly the comments `// Arrange`, `// Act`, `// Assert` in that order and no other `//` comments; test names do not start with `test`. |
| L10 Crash and isolation escapes | `swift format lint --strict` with `NeverForceUnwrap`, `NeverUseForceTry`, `NeverUseImplicitlyUnwrappedOptionals`; no `@unchecked Sendable`, `nonisolated(unsafe)`, `DispatchQueue.main.sync`, `fatalError(` or `precondition(` in `Sources/`. |
| L11 Statement plans | Every `sql:` literal is prepared against a freshly migrated store; statements tagged `hot` must not `SCAN` a table of `scripts/large-tables.txt` (DC 2.2). |
| L12 Read evidence | `ReadEvidence(` initialisers only in files of `scripts/read-evidence-allowlist.txt` (PN 1.11.3). |
| L13 Lane parking | A registration-time check (run by `FabricRuntimeTests`) rejects any intent kind whose `userParking` is `.mayPark` in a lane whose `LaneClass` is `.automatic` (4.3). |
| L14 Edge strings | `_matrix/media` only in `MediaLocator.swift`; `access_token=` nowhere; no WebKit; SwiftUI controls labelled (ES 6.4 ES1 to ES4). |
| L16 Scratch folders | In `Tests/` and in the source targets `FabricTestScratch`, `FabricTestScratchTesting`, `FabricTestHarness`, `FabricTestDoubles`, `FabricBench`, `FabricHost`, `FabricTestDriver` and `FabricPlatformProbe`, no API of the system temporary folder in code (`temporaryDirectory` as in `FileManager.default.temporaryDirectory` or `URL.temporaryDirectory`, `NSTemporaryDirectory`, `itemReplacementDirectory`, `mkdtemp`, `mkstemp`, `mkostemp`, `tmpfile`, `tmpnam`, `tempnam`, `confstr`), no `DARWIN_USER_TEMP_DIR`, no read of `TMPDIR` (`getenv("TMPDIR")`, `environment["TMPDIR"]` other than an assignment, `environment["TMPDIR", default: ...]`, a key compared with `"TMPDIR"` by `==`, `!=`, `~=` or `case`; setting it for a child, `environment["TMPDIR"] = folder`, `"TMPDIR": folder` in a dictionary literal or `merging`, or `updateValue(folder, forKey: "TMPDIR")`, points the child into a scratch folder and stays allowed), no shell `mktemp` in a string literal without a template of its own (nothing but options up to the end of the string or the command) or with `-t`/`--tmpdir`, no shell expansion of `TMPDIR` (`$TMPDIR`, `${TMPDIR}`, `${TMPDIR:-...}`) in a string literal outside the files of `scripts/tmpdir-allowlist.txt` (tests of the `TMPDIR` a tool hands its children, whose stand-ins read it because that value is what they check), and no system temporary path (`/tmp`, `/var/tmp`, `/var/folders`, with or without `/private`) anywhere inside a string literal, multi-line, raw and interpolated ones included, so shell commands and scripts count (an interpolation counts as an unknown part of a path: `"\(scope.path)/tmp"`, a tmp folder inside a scratch scope, is no system path, `"/tmp\(name)"` is one); Python counterparts under `Tests/` may not name those paths outside comment lines (their `tempfile` follows the `TMPDIR` the harness sets to their run folder). Their folders come from `FabricTestScratch` (CR-W0-11). Production modules may use the temporary folder (FabricMedia's decrypted attachments, ES 1.5.6), but their tests inject a root inside the scratch facility. |
| L17 Design tokens | In `Sources/FabricUI/` and `Sources/FabricAppRole/`, outside `Sources/FabricUI/Design/`, no literal colour, font size or SF Symbol name for a role of DESIGN.md section 2: AppKit's named colours (`NSColor.systemRed`, a bare `.secondaryLabelColor`, `NSColor.white`), `NSColor` or `CGColor` built from number literals, SwiftUI's `Color.red`, `Color(red:)` and `.foregroundStyle(.red)` (the hierarchical `.secondary` styles stay allowed: they are the system's own); `ofSize:`, `pointSize:`, `.system(size:` and `withSize(` with a number literal; a string literal passed as `systemSymbolName:`, `systemImage:`, `systemName:` or `symbolName:`. Each goes through `FabricColor`, `FabricFont`, `FabricMetric` or `FabricSymbol`; surfaces wave 14 has not redesigned yet read `LegacyStyle` (DESIGN.md 2.1, 5.5; CR-W14-31). |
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

`SegmentBudget` (FabricSync, fixed values): a head segment holds at most 500
to-device events; a room segment holds at most 100 rooms, 2,000 events (timeline
and state together) or 2 MiB of event bytes, whichever comes first. A typical
incremental response is one head plus one room segment, and when both fit one
budget they are one transaction (the common case keeps "one transaction per
sync response").

Oversized rooms (attack R2-PERFORMANCE-01). One room's delta can exceed the
budget on its own: a join of a 40,000-member room delivers its complete state
(about 16 MB) because incremental requests do not lazy-load members (2.6), a
tuwunel skeleton or bootstrap chunk carries every member of an encrypted room,
and a long catch-up can carry thousands of other users' receipts. Such a room
is applied as state parts followed by one final part:

- A state part holds at most 2,000 state events of the room or 2 MiB of their
  event bytes, whichever comes first, and nothing else (no timeline event, no
  own membership event, no own receipt, no room account data), read from the
  room's indexed state array, and also other users' receipts of the room
  (presentation-only, 2.3 `othersReceipts`) in groups of at most 2,000. Each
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
2.2). Memory is bounded by one part: the reader materialises at most 2,000
state events or 2 MiB of them at a time from the spill file. Bootstrap chunks
and the `afterContinuityLoss` skeleton use the same applier, so every path that
can deliver a complete member list is bounded the same way.

Spill files are process scratch (attacks R2-INTEGRITY-15, R3-INTEGRITY-06,
R3-PERFORMANCE-03, R3-PERFORMANCE-07). A body larger than 4 MiB is written to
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
    /// Any thrown failure rolls the whole transaction back.
    package func write<Value: Sendable>(
        _ origin: CommitOrigin, context: CommitContext,
        _ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value
    ) throws(StoreFailure) -> Committed<Value>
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
opened from its kind and never changed (neither pragma can be raised for a
transaction already in progress, F4, so a per-transaction choice cannot work).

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
power-safe flush, and the reconciler records up to 64 adds in one power-safe
commit per pass, after the adds (PN 1.8.4). Every transaction that precedes an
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
  application per frame (Law 21).
- There is no persisted change log, and no consumer in the design keeps a
  cursor over another file: a consumer of derived rows (the owner's
  presentation reconciler) converges on rows in the same store, read in a
  snapshot (3.6).
- The owner posts `storeCommitted` at most once per 100 ms per account
  (trailing edge). A lost wakeup costs latency, never correctness.

```swift
/// Delivery of commit records to in-process subscribers, from the writer or the watcher.
package final class ChangeFeed: Sendable {
    /// Publishes one record to every subscriber.
    package func publish(_ record: CommitRecord)
    /// Registers a subscriber; it owns the returned subscription and cancels it in deinit.
    package func subscribe(_ interest: Set<InputKind>) -> ChangeSubscription
}

/// One subscriber's coalescing mailbox.
package final class ChangeSubscription: Sendable {
    /// At most one buffered wakeup.
    package let wakeups: AsyncStream<Void>
    /// Takes every pending record.
    package func drain() -> [CommitRecord]
}

/// Payload-free wakeups between Fabric processes (declared in FabricStore, implemented in
/// FabricPlatform over `DistributedNotificationCenter`, wired by FabricRuntime). Data never
/// travels in a signal; receivers read the stores.
package protocol ProcessSignals: Sendable {
    /// Posts a signal to every Fabric process of this user.
    func post(_ signal: ProcessSignal)
    /// Signals posted by other processes.
    func incoming() -> AsyncStream<ProcessSignal>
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
| `accounts/<AccountKey>/staging/` | write-once files | command producers (prepared media staged only as `AttachmentCipher` ciphertext under random names, ES 1.5.7: no plaintext of an outgoing file is ever written); owner (`staging/spill/`: large response bodies under one fixed name per concurrent reader, process scratch that no committed row depends on, 2.1) | owner | n/a | atomic rename; `staging/spill/` emptied by `LeaseAcquirer` at every acquisition (3.2 step 4), which is safe because every reader of a spill file refetches when it is missing (2.1) |
| `app.lock`, `agent.lock` | role locks | | | | `flock` |
| `agent.sqlite` | single-writer | the agent singleton (holder of `agent.lock`) | app | crashSafe | `agent.lock`; version rule of 3.8 |
| `registry.sqlite` | multi-writer, compare-and-set | app (login, preferences, logout start with a removed guest's `pending_guest_leave` rows, a guest's `access` change to `member` and the upgrade's other registry transitions, among them the one compare-and-set that makes a row that `replaces` a guest `active` and retires that guest when it is still an ownable guest, and `CreationRecovery`'s finish or undo of every row an earlier process left `creating`, at each app launch before any acquisition, and of a creation that failed in the same session (never one still running), read from the creation transaction's own row and never applied to a store that cannot be read, EI 1.8, 1.9, 1.36); agent (only the transitions of EI 1.8: logout journal steps after `stoppingOwners`, `active → softLoggedOut` and `active → retired(reason)` from its own custody or refresh verdicts, where a rejection during a guest's upgrade is `softLoggedOut(.upgradeInterrupted)`) | all | powerSafe | per-row transitions guarded by `WHERE stage_seq = expected`; version rule of 3.8 (a guest's logout steps are stored under their own stage codes, which older builds decode as unknown and never advance, EI 1.11); PN's `device_preference` table (background delivery, registration stamp) lives here |
| `ui.sqlite` | single-writer | the running app (holder of `app.lock`) | app | crashSafe | `app.lock`; a damaged file is renamed aside, never deleted (ES 1.8.14) |
| `~/Library/Caches/Fabric/<AccountKey>/media/` | content-addressed cache | the app's media repository | app | n/a | atomic rename; never needed for correctness |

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
    /// The store could not be opened.
    case store(StoreFailure)
}
```

Acquisition, in order (DC implements in FabricStore; PN decides when):

1. Open `owner.lock` with `FileHandle(forUpdatingAtPath:)` and `flock(fd,
   LOCK_EX)` (or `LOCK_EX | LOCK_NB`). `flock` takes integers only, so no
   `unsafe` is needed.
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
| App launches, agent owns | The app role of the same executable takes `app.lock` (`LOCK_EX`, retried for 500 ms because the agent probes it with `LOCK_SH`; still failing means a duplicate launch or an `ActivationRelay` activator (PN 1.8.7): it yields activation to the running UI and exits, forwarding no URL). App renders from readers immediately. Registration reconciliation runs before any acquisition (PN 1.2.3; it replaces an agent of another build first). Per account: `LOCK_NB` on `owner.lock` fails, so it posts `yieldRequested(account)` and waits on the lock in a dedicated thread. The yielding owner cancels at once every `/sync` request that has received no response byte, whatever its timeout profile (an idle long poll, or a computed request still waiting): nothing yet proves that the server is working or that the connection is alive, and a cancelled request acknowledges nothing; the app's own first request starts a fresh compute, which costs at most the compute time already spent, because the server drops an abandoned request's work with its connection (attacks R3-PERFORMANCE-01, R3-PERFORMANCE-10). A response that is receiving bytes it finishes (download, every segment, final position) and then releases, because its server compute is already paid (attack R2-PERFORMANCE-03); meanwhile the app works as a reader and its commands are imported by the finishing owner (ES 1.3.7). Either way it finishes the segment in flight and any in-flight token refresh (EI 1.10, at most 5 s), stops the reconciler's loop together with its background work (the intent engine, the deferred-job drain and the app's bootstrap finish the step or chunk in hand and start nothing, so a catch-up's backlog never shares the store with what follows and the next owner resumes it from the store, DC 5.5), runs one last reconciler pass (at most 1 s, 3.6), lets EI's lease-scoped `CustodyMirror` finish its in-flight Keychain watermark write (EI 1.7), tears down owner components, closes the writer (releasing the lock) and returns to `observing(.lowerPriority)`. The app acquires and syncs from the stored position. |
| Agent does not yield | Escalation counts awake time (`SuspendingClock`, so a sleep in between never triggers it) since the yielding owner's last liveness (a response byte or a commit, 6.4), not since the request; the threshold is twice the idle deadline (2 × 60 s, ES 1.2.1) while it finishes a response that is receiving bytes, and 10 s otherwise (a yielding owner keeps no request that has received no byte). Past it, the app reads the holder record (pid, role `agent`, build, instance id) and confirms with it and `NSRunningApplication` that the pid runs this bundle's executable with activation policy `.prohibited`, the headless role (PN 1.2.4, 1.3.3; F24 records the wave-0 check that `NSRunningApplication` resolves the headless role), and sends `SIGTERM`. The agent's signal source (dedicated queue) requests a stop and calls `_exit(0)` after 5 s regardless. The kernel releases the lock; launchd restarts the agent, which sees `app.lock` held and observes. A stopped (`SIGSTOP`) agent handles `SIGTERM` only when continued, so it keeps ownership while stopped: no timeout ever transfers ownership from a live holder (C11). |
| App quits | `applicationShouldTerminate`: the quit sheet when background delivery is unavailable (PN 1.10.4); yield every account (`terminating`): the yielding owner runs one last reconciler pass (at most 1 s) before closing the writer, and nothing about notifications is transferred (3.6, PN 1.8.5); then exit; the agent's blocked `flock(app.lock, LOCK_SH)` returns. |
| App crashes or is killed | The kernel releases `app.lock` and every `owner.lock`. Uncommitted work rolls back (B6). |
| Agent standby | A dedicated thread blocks in `flock(app.lock, LOCK_SH)` (zero CPU), releases it at once, takes each `owner.lock` (blocking), re-checks `flock(app.lock, LOCK_SH \| LOCK_NB)`; if an app started meanwhile, it releases and goes back to standby. While owning it repeats the non-blocking check before every request and at every segment boundary, and a positive check is handled exactly like `yieldRequested` (a request without a byte is cancelled, a response receiving bytes is finished), so a lost `yieldRequested` costs at most the request or response in flight (the escalation row bounds it), never a server compute the app then waits for twice. |
| Acquisition guard and logout wipe (any role) | After `owner.lock` is held and before the writer is constructed, the coordinator re-reads the account's registry stage and releases the lock unless the stage is `active` or `softLoggedOut`, so a thread that blocked before `stoppingOwners` never becomes owner of a logging-out account. At `stoppingOwners` every owner of the account yields with `YieldReason.loggingOut` on the `accountsChanged` that carries the stage: it cancels its `/sync` work at once, runs no reconciler last pass, lets `CustodyMirror` finish and releases the lock, which the re-check keeps from being taken again. The logout journal's wipe obtains its lease through the coordinator (`acquireForWipe`), which consumes the process's own lease when it still owns the account and otherwise asks the holder to yield (`loggingOut`); the wipe never opens `owner.lock` a second time in the same process (F1; EI 1.11, attack R2-INTEGRITY-13). Under that lease the journal removes the account's delivered notifications (PN `NotificationWipe.removeDelivered(account:)`, no store write) and only then deletes the directory, so no owner exists to present after the removal (EI 1.11, attack R3-NOTIFICATIONS-10). |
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
values (homeserver clock) and counts. Retry state persists attempt counts and
the last failure class; a restarted engine recomputes delays from its own
clock. All clocks are injected through `TimeSource` so tests use
`TestTimeSource`; homeserver time in tests comes from tuwunel's `Date` header,
which the fault proxy can shift.

The `ContinuousClock.Instant` values that cross components (`Received.receivedAt`,
`CommitContext.now`, attention facts, receipt-gate readings) are the process's
continuous clock read through `TimeSource.continuousNow`, never
`ContinuousClock.now`: an observation window is two receipts' difference and a
ring's time since receipt is a later transaction's `now` minus an earlier
receipt, so every one of them must move with the clock a test or a host drives
(CR-W6-4). A clock that states its readings (`ContinuousInstantClock`: the
system clock, `TestClock`, the host's and the accelerated agent's clocks) gives
every `TimeSource` over it the same instants; any other clock is anchored once
per `TimeSource` value (`ContinuousReading`). The coordinator stamps receipts on
`CoordinatorConfiguration.receipts`, the process's clocks, which a test host and
an accelerated agent run apart from the system clock their real requests'
deadlines need (`time`); in the app both are the system clocks. Durations that
measure real work (segment transaction times, repair chunk budgets) stay on the
system clock: they are diagnostics and work budgets, not decisions about time
that passed.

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
lists its source in the snapshot. The rule that keeps the count honest: the
parker registers its wait and then parks, inside the primitive's critical
section; the waker unparks the task inside the critical section that takes the
waiter, before resuming it; a group parent awaiting `next()` parks only when no
ended child is unconsumed, and the child whose end lets it go unparks it before
its own count ends. The count therefore never reads zero while a wake is in
flight. `ActivitySnapshot` (busy, live, quiescences, imbalances, running,
parked, external) is the hang report and the exact live-task count of leak
checks. Raw task groups, `async let`, raw continuations and unstructured tasks
inherit the task-local mark, so they are forbidden outside FabricCore/Time (lint
L23); work on a dedicated thread, an actor hop or a raw continuation stays busy.
`OpenedClock` (a clock of `TimeSource` opened once, readings as `ClockReading`
since its origin, `wait(until:or:since:)` returning `TimedWake`) replaces the
per-module opened clocks and the sleep-versus-signal task-group races; on the
system continuous clock it sleeps through `SystemSleep`. `Stopwatch` is the one
real-time reading for diagnostics: its `DiagnosticDuration` is reported, never
compared or asserted. `JitterSource` (moved from FabricWork) is the injectable
backoff jitter. FabricRuntime's `WakeSignal`, FabricNet's `SystemSleep` and
FabricWork's `JitterSource` are type aliases of the FabricCore types, and
`TimeSource.init(continuous:suspending:)` builds an untracked source, until the
clock packages finish migrating (C-DONE).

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
    package var snapshot: ActivitySnapshot? { get }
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
- A schema step must finish in under 100 ms on a 100,000-event store; larger
  data transforms are deferred jobs after the first frame (C24, C84).
- A module version unknown to the build, or `min_reader_build` above the
  build, makes the store read-only for that build: never written, never
  deleted.
- New stores are created as `store.sqlite.creating`, brought to the current
  versions, renamed into place with `lifecycle = awaitingFirstSync`, and become
  `initialized` in the skeleton's final segment (C7, DC 22, row 22.5).
- Multi-writer and cross-process databases that are not fenced (`inbox.sqlite`,
  `registry.sqlite`, `agent.sqlite`) carry the same `schema_module` table and obey
  extra rules, because an old agent process can outlive an update (PN 1.4,
  attack R1-IC-09):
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
  trace       BLOB    NOT NULL              -- TraceID
) STRICT;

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
the version continues it. A build writes the current version of a kind's
payload and keeps the decoders of every version it can still meet, as for
commands (fixtures of every released kind and version decode in CI, DC 5.6).
Changing a kind's payload or steps therefore always bumps its
`payload_version`, so an old agent never transmits a send without a gate the
new payload added and never fails an intent it merely cannot decode.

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
    /// The account is locked or suspended.
    case accountRestricted
    /// A dependency failed.
    case dependencyFailed(IntentID)
    /// The store cannot be written (corruption); resumes after repair.
    case storageUnavailable
    /// A shared-document edit must change an entry the server's current value does not let Fabric
    /// decode (C22 forbids writing then; DC 13.2).
    case documentNeedsAttention(SharedDocumentKey)
}

/// Why an intent failed for good.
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
  waits for the room to exist in the store (C35, C50).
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
  not started" is never used, because it does not survive a handover.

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
| Media `POST /create` then `PUT /upload/{server}/{mediaId}` | The `mxc` returned by `create`, persisted. | Resend the PUT to the same media ID; `M_CANNOT_OVERWRITE_MEDIA` on Fabric's own ID means already uploaded. |
| Local deduplication | `intent.idempotency_key` (kind-scoped natural key, e.g. hash of kind, Megolm session, recipient device, index) and `command_id`. | `ON CONFLICT DO NOTHING` against `intent_live_key` (4.2): the same live work is never queued twice, and a failed or cancelled row never blocks a successor. |

### 4.6 The central retry policy

One function, `RetryPolicy.decide(_:profile:attempt:idempotency:jitter:)` in
FabricCore, is used by the intent engine, the sync engine and idempotent reads
in the coordinator. No other code chooses a delay or decides to give up.

| `FailureClass` | Decision |
|----------------|----------|
| `connectivity` | `waitForConnectivity`: wait until `NWPathMonitor` reports a satisfied path, then retry at once. Attempts are not counted while the path is unsatisfied. |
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
| `userVisible` (room sends, joins, uploads, settings) | 60 s | never on transient classes | "retrying" after 3 attempts |
| `bestEffort` (typing, prefetch) | 600 s | after 8 attempts | not surfaced |
| `maintenance` (back-fill, pruning, backup upload) | 3,600 s | never | in settings progress |

Attempts reset when the path becomes satisfied after being unsatisfied, on
wake, and on ownership acquisition, at most once per 60 s per intent (a
flapping path or VPN rekey must not hold backoff at its first step, attack
R1-P11). Per-remote-server circuit breakers and
negative caches live in the coordinator (ES): after 3 consecutive failures
for requests that depend on one remote server (key queries and claims for its
users, its media), only that server's requests wait (30 s doubling to 1 h);
failed idempotent lookups are negatively cached (1 min doubling to 6 h).

### 4.7 Which operations are intents

| Owner | Intent kinds (at least) |
|-------|------------------------|
| DC | room event send (text, media with upload steps, reactions, edits, redactions, replies, stickers, call signalling on the call lane, EI's in-room verification events on the verification lane), state changes, shared-document edits (m.direct, push rules, ignored users, tags, power levels, space children, secret-storage documents for EI), receipts and read markers (coalesced per room and thread), membership changes, room creation and DM opening, per-room repair, state refresh, notification gap fill (`sync.notificationGapFill`, created by PN's ledger in the batch transaction), pagination back-fill jobs, search back-fill, migration jobs. |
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
    /// M_USER_LOCKED or M_USER_SUSPENDED.
    case accountRestricted(AccountRestriction)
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
| M_USER_LOCKED, M_USER_SUSPENDED | `authentication(.accountRestricted)` | `needsUser` | Park; visible state. |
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
| `io` | `storageTransient` | Roll back; retry 3 times with backoff; then `StorageHealth.ioFailure` and pause. |
| `busy` | `storageTransient` | Readers, inbox, registry: retry after backoff. On a fenced writer's `BEGIN IMMEDIATE`: `fault` log (only another writer could cause it) and retry. WAL checkpoints never run on the writer connection and never inside a commit (`wal_autocheckpoint = 0`): the writer's background checkpointer runs `PASSIVE` passes on its own connection between transactions (DC 2.1, CR-W5-1), and `TRUNCATE` runs only from the compaction job on a separate connection with `busy_timeout = 0`, whose busy result is `JobOutcome.checkpointDeferred` (retried at the next compaction, never a fault): readers in other processes are invisible to the owner, so a checkpoint must never wait for them (attack R1-IC-13). |
| `corrupt` | `storageFatal` for a `salvageReadOnly` file; `storageTransient` for a `recreate` file (2.4) | `salvageReadOnly` (account store, inbox, registry): `StorageHealth.corrupt`: stop sync and encrypted sends; read-only salvage UI offering key export and sign-in as a new session. Never deleted automatically. `recreate` (`agent.sqlite`, `ui.sqlite`): the file's writer closes it, renames it aside (`<name>.corrupt-<n>`, kept), creates it empty, logs `fault`, and runs its owner's rebuild (PN 1.10.2 for agent status; ES 1.8.14 for UI state), so a torn bookkeeping file never stops notification delivery (attack R2-INTEGRITY-05). |
| `corruptRow` | `localFault` | Per-row isolation: the row renders as a placeholder or is skipped by its query, never read as absent; repair job if derivable. |
| `corruptProjection` | `storageTransient` | Drop and rebuild that projection in the background; its feature reports partial coverage meanwhile. |
| `schemaTooNew` | `storageFatal` | Read-only for this build; never written or deleted. |
| `sealingKeyUnavailable` | `storageTransient` | Wait; retry on unlock, wake and user action; never writes placeholders or new keys. |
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
| `WebRTCCallEngine` (ES, app only) | `@MainActor`: the single isolation domain that may own WebRTC objects and their `NSView` renderer (ES E2, E6); it issues only WebRTC API dispatches, capture, codecs and network run on WebRTC's own threads, and the stall detector covers it (declared exception to 6.2) | main |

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
- Tests install a main run-loop observer: any main-thread interval over 100 ms
  in any scenario fails the test; over 16 ms is logged with a signpost.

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
}
```

`Log.<category>` exposes one `Logger` per case. No `print`, `NSLog`, `os_log`
C calls or file loggers (lint L4).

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
lines around a real fault out of the unified log (attack R1-P17).

### 7.2 Privacy

| Value | Privacy |
|-------|---------|
| Fabric-generated random IDs (`TraceID`, `IntentID`, `CommandID`, `TransactionId`), generations, commit sequence numbers, counts, durations, enum cases, operation IDs, errcodes, `FailureClass` | `.public` |
| Matrix identifiers (user, room, event, device IDs), Megolm session IDs, server names, mxc URIs | `.private(mask: .hash)` (correlatable, not readable) |
| Other server-supplied strings that are not user-authored (error messages, homeserver URLs) | `.private` |
| Secrets and user-authored text | cannot be logged (7.3) |

### 7.3 Unloggable types

Secret-bearing and user-text values are wrapper types that do not conform to
`CustomStringConvertible`, `CustomDebugStringConvertible`,
`TextOutputStreamable` or `Encodable`, are not `NSObject` subclasses, and
implement `CustomReflectable` with no children. Passing one to a `Logger` is a
compile error; any indirect path (`String(describing:)`, interpolation,
`dump`, an enum payload printed with an error) shows only the type name (F14).

| Wrapper | Holds | Defined in |
|---------|-------|-----------|
| `AccessToken`, `RefreshToken`, `OAuthClientSecret` | credentials | FabricCore |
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

### 7.6 Export and tests (contract; PN implements export, ES the menu item)

- "Export Logs…" collects the subsystem's entries from `OSLogStore.local()`
  (earlier and crashed instances included for admin users), falling back to
  the running app's and agent's per-process stores, and scans the text for
  recovery-key-shaped and token-shaped strings before writing.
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
  `scripts/check-unloggable.sh` compiles a snippet that logs each wrapper type
  and passes only if every compile fails (F14).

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
  behaviour; the "spec-minimum" fault-proxy profile (strip optional fields,
  convert empty arrays to absent, omit `end`, omit key counts) runs the
  integration suite (C46).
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
| 22 Budgets enforced by tests | Cross-cutting budgets below; `FabricBench` gate (10% regression fails). | Owners: their budgets. |
| 23 Observability without secrets | 7: categories, correlation, unloggable types, audit test. | All. |
| 24 Safe strings and locales | 8.6. | ES: localisation. |

Budgets: this table is the single source (attack R1-P18). Subsystem documents
repeat a budget only by reference or tighten it; a number that differs from
this table is a defect. Each row fails the build when missed or regressed by
more than 10% against the committed baseline (Law 22), except the two rows
marked *reported* (ES-B18, ES-B19): they are the measurements the owner's
sliding-sync decision depends on, so a miss is reported to the owner with the
measured value, never fails the build, never holds a work package's Done
(PLAN W13.1) and is never tuned away (attack R3-PERFORMANCE-05).

| Budget | Value | Measured by |
|--------|-------|-------------|
| First frame, 2,000 cached rooms, network blocked | p50 250 ms, p95 350 ms; zero requests, zero decryptions before it | ES-B1 `app.coldLaunch` |
| Submit to echo visible | p95 16 ms, independent of disk load (echo from the in-memory submission, 4.2) | ES-B6 `app.sendEcho`, also under the X2 parallel-writer load |
| Fence check | under 5 µs | FabricBench `store.fence` |
| Sync segment transaction, 50 rooms changed | p95 200 ms, p50 40 ms | DC 17 `sync.commit` |
| Single new message, response bytes to change-feed publish | p95 15 ms | DC 17 |
| Deferred job and audit-repair transactions | under 50 ms each | `job.chunk` signpost |
| Main thread | no interval over 100 ms in any test; over 16 ms logged | run-loop observer in every test (6.2) |
| Event at tuwunel to `presenter.add` (the owner posts, always one process) | p95 500 ms | PN system tests |
| Receipt from another device to `presenter.remove` | p95 700 ms | PN system tests |
| Call invite with key present to ring `add` | p95 1 s; key delayed by d: d + 1 s | PN system tests |
| App launch to `owning`, agent responsive / app quit or crash to the agent's first committed segment | p95 300 ms when the agent has no response receiving bytes (a request without a byte is cancelled at the yield, 3.3); otherwise the completion of that response plus 300 ms / p95 1 s | PN system tests, BB-A22 |
| Agent idle CPU | under 0.1% over 10 minutes | PN-S28 |
| Agent physical footprint | under 40 MB at every hourly sample of a soak with 1,000 rooms, 1,000,000 processed events, 200 handovers and one 50 MB catch-up response; least-squares slope over the second half under 1 MB per 100,000 events | PN-S28 (`footprint -j`) |
| Agent footprint over time without events | under 40 MB at every per-minute sample of the accelerated idle soak; growth under 1 MB per hour of the soak (well above the 16 KB page quantum and allocator noise, far below the leak class of about 120 MB per hour it exists to catch) | PN-S28b: the bundled `Fabric` executable in its agent role, started by launchd, with the real `UserNotificationPresenter` (attack R3-PERFORMANCE-02) |
| Headless role of the bundled executable | dirty memory attributed to WebRTC and UI frameworks under 3 MB; idle footprint under 25 MB | PN-P7 |
| Agent idle wakeups | one long poll per owned account per poll period, one safety pass per 5 minutes, and per account the access-token refresh at EI 1.10's schedule (`refresh_due_at`, at most once per half token lifetime: a 5-minute OAuth token costs one refresh every 2.5 minutes, a non-expiring token none); no other timer (the projection audit and search verification are app-only; compaction and backup upload are triggered by commit counts and new sessions, never by time) | PN-S28 with a counting proxy |
| App physical footprint, 1,000 rooms, 100,000 cached events, one room open, idle | under 200 MB | ES-B13 |
| Timeline window | at most 400 materialised items, pages of 100 (DC 7.8 and ES 1.8.5 agree) | DC, ES tests |
| Room switch warm / cold (100,000-event room) | p95 16 ms / p95 60 ms | ES-B2, ES-B3 |
| Message search first page, 1,000,000 indexed events, account-wide and scoped to one quiet room with a term common in the account | 100 ms each | DC 17 (`search.firstPage`, `search.roomScopedCommonTerm`) |
| Store size per event, search excluded / search index per event | at most 3× raw bytes / about 390 B (400 MB per million events, attack X3) | DC storage report |
| Store budget | 4 GB default, encrypted and unencrypted history evictable alike; per-event residue of evicted events bounded (DC 16) | DC `simulatedYearStaysUnderTheStoreLimit` at 50,000 encrypted events a day with eviction on |
| Computed `/sync` (skeleton, `timeout=0`, bootstrap chunk) first-byte deadline | 120 s, doubling per consecutive first-byte timeout up to 15 minutes; idle 60 s once bytes flow. A long poll repeated after a first-byte timeout gets its server timeout + 120 s × 2^(attempt − 1), capped at 15 minutes (`TimeoutProfile.longPoll(serverTimeout:attempt:)`), but stays a long poll for epochs, yields and health (DC 6.3, ES 1.2.1) | ES 1.2.1; DC `slowFirstByteSkeletonCompletes`, `longPollFirstByteTimeoutEscalatesDeadline` |
| *Reported:* first sign-in to a large account (seeded tuwunel: 3,000 rooms, 200 encrypted rooms of 300 members) | first 60 rooms rendered p95 < 10 s after the token; store initialized < 120 s; no main-thread interval > 50 ms (only this last clause fails the build). The first rooms render only after the server computed and Fabric downloaded and indexed the whole skeleton (the reader is two-pass, 2.1), so this row measures server compute plus transfer; rendering per committed segment shortens only the apply phase (DC 6.5). Scenario in ES 1.10 | ES-B18 `app.firstSyncLargeAccount` |
| *Reported:* wake to live after 48 h asleep on that account (20,000 events in 1,500 rooms) | a message sent 30 s after wake notified p95 within 30 s of sending; a call invite sent then rings with >= 20 s of its 60 s lifetime left (scenario in ES 1.10) | ES-B19 `system.wakeToLiveLargeAccount` |

### 9.2 Critical failure modes closed by the backbone

| Mode | Mechanism (impossible by construction because ...) | Why Element's fix did not converge, and why this holds | Test |
|------|---------------------------------------------------|---------------------------------------------------------|------|
| C3, C8 Two processes mutate sync and crypto | Crypto APIs require `inout WriteTransaction`, which exists only inside a `FencedWriter`, which exists only from a consumed lease; each transaction re-checks the generation. | Element added per-store locks and cache clears per process type (NSE, share extension), and each new process type reintroduced the race. Here the capability is a type every process must obtain the same way, so a new process kind cannot bypass it. | BB-A1, BB-A2 |
| C10, C18, C25 Position and effects not atomic | Position changes only in the final segment of a response, inside the fenced transaction, after every idempotent earlier segment committed; every account-store commit is power-safe (2.2, 2.4). | Element ordered writes per store layout, and every new store or process split them again. Fabric has one database and one write path, and segmentation only ever leaves effects ahead of the position, never behind. | BB-A4, BB-A5, BB-A22 |
| C11, C100 Lease locks fail under suspension | Kernel lock, released only by release or death; no expiry; SIGSTOP keeps it (F1); fencing covers lock bypass (F2). | rust-sdk used lease rows renewed by timers, and a suspended holder resumed after expiry. Fabric has no expiry to outlive. | BB-A2, BB-A3 |
| C12, C19, C55 Two consumers of one device's stream | One acknowledging token, read from the store, written only under the generation; second app instances exit; stores newer than the build are not owned. | Element bolted single-tab locks on per platform, and probes and proxies still consumed streams. Here no code path can issue a `since` that is not the committed one. | BB-A6 |
| C14 Stale caches after another process writes | Caches are lease-scoped or version-keyed (3.5); mutable crypto is never cached. | Element cleared caches on specific events (foreground, regeneration), and missed events left caches stale. Here validity is checked by key, not by event delivery. | BB-A7 |
| C15, C26, C79 Store errors misclassified or silent | `StoreFailure` with one fixed policy per case; health visible; nothing deleted. | Element handled errors ad hoc per call site. Classification here happens once, at the SQLite boundary. | BB-A10 |
| C20, C76 Non-atomic or main-thread sync application | One background transaction per bounded segment with per-room atomicity; publish after commit; main thread cannot call the store; power-safe flushes only on databases that need them and never on the echo path (2.2, 2.4). | Element's accumulators ran on the UI thread and saved whole snapshots. | BB-A8, BB-A22, BB-A23 |
| C23 No self-healing | Per-room quarantine and repair; projection `rebuild`; audit equality. | Element added per-symptom repairs and kept no general recomputation. Here every derived value can be recomputed by construction. | BB-A9 |
| C27 Shared store across processes | Section 3 entirely. | Element spent three years iterating on dirty locks and reverts. Fabric combines a kernel lock, a fence and version-keyed caches. | BB-A1 to BB-A3, BB-A7 |
| C30, C59 Destructive recovery | `DestructiveConsent` constructible only by confirmation UI. | Element defaulted to wiping for lack of a per-component repair. Here wiping cannot be reached without the type. | BB-A10 |
| C32, C54 Outgoing actions not durable | Commands are durable in the power-safe inbox before the in-memory text is dropped, in a separate database so sync transactions never delay them; import is exactly once through the `imported_command` tombstone (4.2). | Element kept pending events in timeline memory and redesigned the queue a year after launch. | BB-A11, BB-A25 |
| C39, C41 Keys not distributed, Megolm index reuse | Commit-before-act: ratchet advance and ciphertext commit (power-safe) before release; dependencies order key shares before the event; `encrypt` takes the session reference `prepareShares` returned and fails `sessionReplaced` if the room's session changed, so an event can only use a session whose shares it depends on (EI 1.17); only the owner encrypts. | Element linked the requests with in-memory promises and let extensions encrypt. | BB-A12, EI `handoverDuringHeldClaimSendsDecryptableEvent` |
| C47, C88, C97 Poison items | Per-item `Decoded`; per-room savepoints; inert storage. | rust-sdk patched strict decoding per field for three years. Here decoding is total by type. | BB-A13, BB-A14 |
| C51, C75 Missing retries or storms | Side effects only through intents; one policy; coordinator single flight, negative cache, breakers. | Each Element feature chose its own retry behaviour. | BB-A15, BB-A16 |
| C63 Secrets in logs | Wrapper types are not loggable (compile error, F14); reveal allowlist; audit test. | Element redacted `Debug` output per type after leaks. Here a leak does not compile. | BB-A17 |
| C105 Locale-sensitive protocol strings | Byte identity; forbidden locale APIs outside UI; locale-run test. | Element fixed per bug. | BB-A18 |
| C46 Spec-optional fields | Spec-derived optionality; spec-minimum proxy profile. | Element developed against Synapse only. | BB-A13 |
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
| DC | send, edit, react, redact, reply, retry and cancel send, mark read, set read marker, set receipt, join, leave, invite, kick, ban, knock, create room, open DM, set state, edit account data, set tags, ignore and unignore, repair room |
| EI | the commands of EI 1.34 (verification, recovery, identity and backup operations, key export and import, credential refresh, sign out, device and account management) |
| PN | mark read, reply, invite answers and call decline from a notification action (routed to DC's kinds), request notification authorisation |
| ES | answer, decline, hang up calls (routed to DC sends on `LaneKey.call`), upload staging for media sends (prepared files referenced by DC's send command), profile, 3PID, report and moderation edits |

### 10.5 Changing the backbone

A subsystem that needs a backbone change (an `InputKind`, a `LaneKey`, a
signpost name, a failure case, a new protocol in a frozen target) proposes it
in its design document under "Backbone changes requested", with the reason and
the failure modes affected. The orchestrator applies accepted changes to this
file before implementation. No subsystem edits a frozen-API target's public
shape on its own.

### 10.6 Change records

Accepted changes to frozen API shapes made during implementation, each
reflected in the code's doc comments.

| Id | Wave | Change | Reason |
|----|------|--------|--------|
| CR-W0-1 | W0.2 | `CounterError.notPositive(Int64)`; `BuildNumber.init(_:)` throws it for values <= 0. | A zero build number was reported as negative. |
| CR-W0-2 | W0.2 | `ReadEvidence` is a struct over `ReadEvidenceBasis` with `init(seen:)` and `init(userAction:)` (PN 1.11.3 updated). L5 and L12 also match `.init(` and inferred-type initialiser calls of `DestructiveConsent` and `ReadEvidence`. | Bare enum cases escape the L12 construction allowlist scan. |
| CR-W0-3 | W0.3 | `CommitOrigin.otherProcess` (2.3), the origin of the cross-process watcher's coarse record (2.5). `FencedWriter.write` refuses it with `StoreFailure.constraint(.storeInvariant)` before beginning a transaction. | 2.5's record needed an origin the design did not name; it is never a write origin. |
| CR-W0-4 | W0.3 | `SQLiteConnection.changes()` throws `SQLiteFailure` and `DatabaseTransaction.changes()` throws `StoreFailure` (were properties returning 0 when closed). | Removes a sentinel (0.2). |
| CR-W0-5 | W0.3 | `InboxWriter.entries(after: InboxSequence, limit: Int)` reads rows with `seq` greater than the cursor in order; `seq` is a reusable rowid, so a pager keeps its last row until the next read. | The importer pages past waiting rows (4.2) without re-reading from the oldest row. |
| CR-W0-6 | W0.3 | `SQLiteConnection.setLimit(_:to:)` and `limit(of:)` over `sqlite3_limit` with `SQLiteLimit.length`; text and blobs bind through the 64-bit calls so oversized values fail with `tooBig`. | Oversized values must fail typed, never trap. |
| CR-W0-7 | W0.3 | `SchemaVersion.next()` throws `SchemaVersionError.exhausted` at `Int64.max`; `SchemaCatalog` reports it as `StoreFailure.constraint(.storeInvariant)`. | No trapping arithmetic outside tests. |
| CR-W0-8 | W0.4 | `CommandInbox.entries(from: InboxPosition, limit:)` with `InboxPosition { case oldest; case after(InboxSequence) }`; `CommandImporter.importPending` pages the whole inbox in one call. | An unknown kind holds only its own lane (4.2, DC 5.6); 256 waiting rows no longer hide later lanes. |
| CR-W0-9 | W0.4 | A `.requiresVerification` remote step whose origin is `.possiblyAttempted` reads its effect back before sending (4.4 and 4.5 as written). | A crash or handover after a lost response must not repeat a non-idempotent request (a second room). The engine cannot tell a fresh intent from one in flight at a crash, so the first run in a process costs one read-back. |
| CR-W0-10 | W0.7 | The test-only executable `FabricTestDriver` joins 1.1 at level 10 (implicit dependencies only) with ApplicationServices, CoreGraphics and AppKit allowed; G4 and G5 name it; `Sources/FabricTestDriver/Accessibility/AccessibilityCalls.swift` becomes an island file of 1.6 (lint L2 allowlist), and lint L1 allows its frameworks. | The owner takes no part in step-by-step manual testing, so PN's manual platform checks PN-M1 to PN-M8 became automated tests that drive macOS's interface through the Accessibility API, whose attribute and action reads exist only as out-pointer C calls (PN 4.2, ES 1.13.7). |
| CR-W0-11 | W0.1 | The test scratch facility: the test-support target `FabricTestScratch` (level 0, no Fabric dependency; frameworks Foundation, os for its logger, Synchronization and System for the close-on-exec lock descriptor, as in 1.1 and lint L1) and the trait target `FabricTestScratchTesting` (level 1, imports `Testing`, linked by test targets only, G4) join 1.1; both are in G3's and G4's sets. Each test process claims `<repository>/.build/test-scratch/<pid>-<random>/` (the repository found from the facility's `#filePath`, overridable by `FABRIC_TEST_SCRATCH_ROOT`) behind `<pid>-<random>.lock`, created under a hidden staging name with `O_CLOEXEC` (no child inherits the lock, not even one spawned while the file is being opened), `flock`ed and renamed into place before the folder exists; its first use sweeps every facility-named entry (`<pid>-<8 hex digits>`, its `.lock` and staging lock) whose lock it can take (dead process folders and locks, staging locks, folders without a lock) and nothing else, so a root shared with other tools loses nothing of theirs, and a normal exit deletes its own folder. Tests take folders through `withScratchDirectory(named:)` (sync and async, deleted on return, throw and cancellation), the `.scratchDirectory` trait and `TestScratch.folder()`/`newFolder(named:)`; `CrashPointDriver` and `BenchWorkspace` (inside a scope `BenchRunner.measure` opens) use it. Without `FABRIC_RUN_DIR` the harness's run folder (servers, peers, templates) is `harness/` in the process's scratch folder, no longer `.tools/run/harness-*`, which nothing removed and which a worktree resolved to the main checkout. `scripts/test.sh` exports `TMPDIR` and `FABRIC_TEST_SCRATCH_ROOT` to `.build/test-tmp/run-XXXXXXXX/` for every tool it starts, holds that folder's `run.lock` on descriptor 9, which the tools inherit, deletes the folder at exit, and deletes another run's folder only when its `run.lock` and the process locks of its `test-scratch` folder are free (never by the runner's pid: a runner killed with `SIGKILL` leaves its tools running); lint L16 forbids the system temporary folder in test code, in every spelling: the APIs, `DARWIN_USER_TEMP_DIR`, reads of `TMPDIR` (subscripts, defaults, key comparisons; assignments that point a child into a scratch folder stay allowed), shell `mktemp` without a template of its own or with `-t`, shell `$TMPDIR` expansions in string literals outside `scripts/tmpdir-allowlist.txt` (tests of the `TMPDIR` a tool hands its children), and `/tmp`, `/var/tmp` and `/var/folders` paths anywhere in string literals (multi-line and raw ones, shell commands; an interpolation before `/tmp` makes it a folder of that value, not a system path) and in the Python counterparts. The children a test starts itself get a `TMPDIR` folder of its scratch scope (`Tooling.run`, Platform `Processes.run`, the keychain suite's `SignedBundle.launch`, whose probe suite `SignedBundleLaunchTests` has a file of its own so the unit suite's `--skip Keychain`, which Swift Testing matches against test IDs including the source file name, does not leave it to the opt-in run; the wrapper and lint tests), because a repository script (`bundle.sh`, `lint.sh`) or SwiftPM puts `mktemp` folders and `TemporaryDirectory.*` folders there. `scripts/lint.sh` likewise keeps its scratch files and its tools' `TMPDIR` in `.build/lint-tmp/run-XXXXXXXX/` (its `run.lock` on descriptor 7), deletes that folder at exit and sweeps folders whose lock is free, so a lint run outside the runner leaves nothing in the per-user temporary folder either; `scripts/bench.sh` (`--record`, the compare gate) does the same in `.build/bench-tmp/run-XXXXXXXX/` (its `run.lock` on descriptor 5, sweeping and creating under `.build/bench-tmp/.runs.lock` on descriptor 4), so its work folder and the `TemporaryDirectory.*` folders of its `swift build` stay in the repository and go with the run, or with the next run after a kill. | Tests had left about 55,000 folders (65.7 GiB) in the per-user temporary folder, which nothing empties, and every `swift test` adds SwiftPM's own `TemporaryDirectory.*` folders there; temporary files must stay in the repository and disappear even when a run is killed. |
| CR-W1-1 | W1.5 | DC 3.1's `room_ref`, `user_ref`, `event_ref`, `store_identity` and `migration_job` live in their own account-store module `datacore` (`SchemaModuleID.dataCore`), registered right after `core`; tables and columns exactly as DC 3.1. | `core` is FabricStore's engine module (3.2) and versions independently of DC's tables. |
| CR-W1-2 | W1.5 | DC 2.7 step 1 is `StoreOpening.openReaders(...) -> StoreOpenOutcome` with `.readable(ReadableStore)` (`readers`, `identity: StoreIdentityState` with a typed `notWritten` state, `schema: SchemaState { current, behind(pendingUnits:) }`), `.missing`, `.readOnly(ReaderPool, SchemaVersion)`, `.unreadable(SchemaVersion)`, `.corrupt` and `.sealingKeyUnavailable(Unavailability)`. | A store that exists before its first sync has no identity yet; that is a state, not an error. |
| CR-W1-3 | W1.5 | DC 15 `StoreIdentity { storeID, userId, deviceId, commitSeq }` is read without ownership (`store_meta` plus `store_identity` joined with `user_ref`). | Custody checks (EI 1.6) read it before acquiring ownership. |
| CR-W1-4 | W1.1, W1.2 | One `m.relates_to` decoder (`RelatesToContent`) and one `rel_type` enum (`RelationType`); `RelatesTo` wraps the content view; `ReceiptEntry.type` is `ReceiptType` (with `fullyRead`); `StateContentViolation` carries the content decoder's own error (`undecodable(JSONDecodingError)`). | Two packages had declared parallel enums; Law 18 (one code path per concern). |
| CR-W1-5 | W1.2 | `VerificationCancel.code` is a `VerificationCancelCodeField` (`present`, `absent`, `invalid(RawJSON)`) with `resolved` mapping absent or invalid to `m.unknown`. | Re-encoding keeps the code as received; the state machine reads `resolved`. |
| CR-W1-6 | W1.4 | `L10nPlaceholder.position` is a closed `L10nPosition` (1 to 99). | Index lookup cannot trap. |
| CR-W2-1 | W2.6, W1.5 | DC 3.2's `room_encryption` gains `rotation_period_ms` and `rotation_period_msgs` (present only when the room is encrypted and its first valid `m.room.encryption` stated them, pinned by a `CHECK`) in `sync` version 1, which is unreleased, so no version bump or step; every account-store fixture was regenerated. `FixtureMigrationTests.everyFixtureSchemaEqualsItsModulesDDL` compares each checked-in fixture's normalised `sqlite_schema` DDL with what its modules create at the versions its catalog records, and the `sync` fixture samples read `room_encryption` with both columns. | A redaction strips the settings event's content (DC 8.7), so limits read back from it fell to the spec defaults and anyone allowed to redact could weaken Megolm rotation (DC 9.4). The DDL changed without its fixture, leaving two shapes of `sync` version 1 that no test noticed. |
| CR-W2-2 | W2.1 | `Endpoint` requires `location: EndpointLocation` (`.path` or `.absolute`) so the OAuth endpoints with absolute URLs conform; spec operations conform to `SpecEndpoint` (`base`, `pathTemplate`, `path`). A JSON body is one stored `request` model (or `content` for free-form JSON); `timeout`/`timeout_ms` query parameters are `serverTimeout: Duration`; `/sync` and `getRoomState` store their `TimeoutProfile`. | Absolute OAuth URLs; required body members stay required initialiser arguments. |
| CR-W2-3 | W2.1 | `NetworkFailure.failureClass` returns `FailureClass?`, absent for `.cancelled` (5.1 assigns it no class). | Cancellation is neither retried nor classified. |
| CR-W2-4 | W2.1 | `CredentialRead.notSignedIn` carries `SignedOutReason` (creating, softLoggedOut, retired, loggingOut, unrecognizedStage); EI maps `AccountStage` onto it. `NegativeCacheKey.media` carries `MediaCacheKey` (mxc plus thumbnail bucket). | FabricAccount and FabricMedia sit above FabricAPI (layering). |
| CR-W2-5 | W2.1 | `IdentityServerChoice.declared` carries a validated `HomeserverURL`; `DiscoveryProblem` adds `signInMethodsUnreachable(NetworkFailure)` and `noSignInMethods`; `UIANextStep` adds `collectEmailAddress`; `UIAPlanner.next(for:supported:context:)` takes a `UIAContext`; `SupportedAuthStages.init(types:unknownStages:)` takes `UnknownStagePolicy`. | Fallback pages and email stages need context; no Bool flag. |
| CR-W2-6 | W2.1 | ES 3.1 classification: `postRoomKeysVersion` is `nonIdempotentWrite`; POST queries (`queryPublicRooms`, `searchUserDirectory`) are rate class `fetch`; `getVersions` is `authentication`. `TimeoutProfile.longPoll(serverTimeout:attempt:)` caps the first-byte deadline at 15 minutes for attempt > 0. `scripts/gen-endpoints.rb` stays authoritative for generated files (overrides in tables at its top). | Correct effect and rate classes; regeneration on spec updates. |
| CR-W2-7 | W2.5 | `TimelineMerge` is a namespace; `ServerOrderedBatch` carries `edges: BatchEdges` (`.sync`, `.page`, `.context`) validated up front. `OrderKey.between` throws `OrderKeyError` and takes `KeyPacking` (`.spread`, `.againstLower`, `.againstUpper`). `TimelineWindow` drops `freshness` (attached by W6.1's repository); `LiveEdgeState` adds `.sealed`. DC 7.3 refinements: a batch holding an event already in main but not main's newest counts as overlap and keeps the live end sealed; backward pages closing trailing gaps and folded or spliced islands that start with a boundary close or record gaps as documented on `TimelineMerge`. | Invalid site/edge combinations unrepresentable; short keys; no traps. |
| CR-W2-8 | W2.7 | `reaction_aggregate.first_order` is the smallest `event.first_commit` of the key's valid annotations (or the outgoing reaction's `created_commit` when it is the only contribution). Writers mark `outgoing` at `.event(room, target)`. `event_relation.validity_reason` codes 1 to 9 (`RelationInvalidReason`, including `targetIsRelation`). Aggregates belong to the target's home room for audit. `RedactionCascade.settle(stored:room:rules:in:)` replaces the arrival API, and redacting the current `m.room.encryption` feeds `RoomEncryptionStore` (DC 8.7 step 4). | No sentinel for outgoing-only keys; one settle path for every writer. |
| CR-W2-9 | W2.8 | `CustodyWatermark` lives in FabricCore (used by FabricE2EE, FabricAccount and FabricSync). `identity_binding.watermark_commit` records the commit that last advanced the watermark (CHECK pairs it with `watermark`). `inbound_megolm.session_nid` is `AUTOINCREMENT` and sealed ratchets bind `session_id` as associated data. | Advance once per transaction; never reuse a session nid. |
| CR-W2-10 | W2.3, W2.4 | `@concurrent` rich-text entry points (`RichContent.parseDocument(...)`, `PlainProjection.projectText(...)`) join the synchronous ones. `SasEmojiCode.init(bytes:)` and `SasDecimalCode.init(bytes:)` take `InlineArray<6, UInt8>` and `InlineArray<5, UInt8>`. | Off-main parsing per BB 6.1; wrong-length SAS bytes unrepresentable. |
| CR-W3-1 | W3.1 | `ConnectivityFailure.networkChanged` (class `connectivity`) for epoch-cancelled reads (ES 1.3.7). `TransportErrorCode.notURLLoading`. `RemoteServerOutcome` carries `pass: BreakerPass` (`regular`, `probe`) so only a probe's failure moves a breaker. FabricNet measures deadlines, pauses and breaker periods on `NetClock` over the injected continuous `TimeSource`. | Testable timing; a breaker level moves only on probe evidence. |
| CR-W3-2 | W3.1, W4.4 | Downloads resume (closed by W4.4): a 2xx body streams through a data task into `.<name>.download` beside the destination and is installed atomically. When an interrupted answer offered `Accept-Ranges: bytes` with a strong `ETag` or a `Last-Modified`, the bytes stay with a `.<name>.download-resume` record of the request and validator, and the next `download` into that destination sends `Range: bytes=<size>-` with `If-Range`; a 206 is appended only when its `Content-Range` starts at the partial file's end and runs to the end, a 200 rewrites from the first byte, a 416 or a non-continuing 206 restarts once without `Range`; bytes without a validator or of a refused request are deleted. Downloads send `Accept-Encoding: identity`. Not `URLSessionDownloadTask` resume data (ES 1.3.8): a data task gives the head before the body (first-byte deadline, epoch rule) and the record survives across calls and relaunches. The fault proxy gained `serve_ranges` and `drop_after_bytes` (ES 1.13.3) and logs `Range`/`If-Range`; `DownloadResumeIntegrationTests` covers resume at 60%, a changed validator, a misreported range and a server without ranges. `TransferSender`'s doc comment says so. | Law 13: large downloads restarted from zero. tuwunel serves no ranges (E11), so the proxy is the oracle (ES 4.2). |
| CR-W3-3 | W3.1, PN | `SystemEvent.path` carries the primary interface (`NWPath.availableInterfaces.first`), so `primaryInterfaceChanged` network epochs fire (PN 1.3.6). | Without it the coordinator never re-issues requests after an interface change. |
| CR-W3-4 | W3.1, W3.2 | `CredentialSource.generationChanges` yields only changes after subscription (never a replay), plus the current generation once more when unavailable credentials become readable at the same generation. `CredentialStore.follow(_:sealingKey:)` runs from attach to detach so an unlock wakes waiting requests. | A replay would spin the unavailable-token wait. |
| CR-W3-5 | W3.2 | `KeyCustodian.sealingKey(for:) -> AccountSealingKey` (one provider per account, with `availabilityChanges() -> AsyncStream<KeyAvailability>`). `readSealingItem(_:deadline:) -> SealingItemRead` (present, absent, malformed, unavailable, cancelled) plus `CustodyRead.compare(_:with:)`. `createSealingKey` returns `CreatedSealingKey` (key and key check). `recordWatermark(_:for:store: MirroredStore) async throws(MirrorWriteFailure) -> MirrorWrite` refuses an item holding another key (`itemMismatched(.keyCheckFailed)`). `CustodyFailure.cancelled`. | The comparison needs the store binding read after the Keychain (EI 1.7); C6. |
| CR-W3-6 | W3.2 | `CustodyVerdict.undecided(CustodyUndecided)` (binding missing or unreadable, host UUID unreadable, cancelled) writes and deletes nothing. `MirrorState.itemLost(KeyLoss)`. `AccountStage.unknown(UnrecognizedStage)`; new `SoftLogoutCause`, `RevocationEvidence` (CaseIterable), `RollbackEvidence`. `Unavailability.storeFailed(StoreUnavailability)` (transient, full, fatal, ownershipLost, localFault), persisted as `storeFailed:<class>`. | Unknown and unavailable stay distinct from absent (Law 8). |
| CR-W3-7 | W3.3 | `UnreadCounts` also takes `accountData` input (room-scope `m.marked_unread`). `room_unread.certainty` packs flag bits (gap, ownReceiptUnknown, undecryptable, rulesChanged, capped) and a saturating undecryptable count; gap IDs resolve at read time. Above 1,000 counted events a scope is `atLeast(1000, causes)` and the audit digest omits its lower-bound fields. | The flag is an input; counts stay bounded. |
| CR-W3-8 | W3.5 | `LayoutKey` (its fields are FabricSync types) lives with the `@MainActor` `PreparedTextCache` and `HeightCache` in FabricPresentation, not in FabricTextLayout. | Layering: FabricTextLayout is below FabricSync. |
| CR-W3-9 | W3.4, W6.1, W12.1 | No frozen API changed. DC 9.9 "Ignored users" as built: every timeline window statement (FabricSync `TimelineWindows`, FabricPresentation `TimelineStatements`, main and thread) leaves out events of senders in `ignored_user`, and the live edge is judged by the newest row a window may show; `RelationsRead.reactions` subtracts the distinct ignored senders among each group's counted annotations and drops a group left empty. `IgnoredUserList` (sync write of `m.ignored_user_list`) also marks `accountData` at the joined rooms a changed user is joined to and `membership` at the invites they sent, and for each removed user queues `sync.refreshRoomState` for exactly those joined rooms; `GlobalAccountData.write` takes the applier's `IntentCreator` and the response's trace. `TimelineDefinition` (ES) takes `accountData` marked at its own room. DC 4.2 and 9.9 updated. | The design's read-time hiding, invite hiding on a later ignore, and targeted refresh on unignore were missing: an ignored sender's stored messages and reactions stayed visible, an invite from a newly ignored inviter stayed in the list until another change touched its summary (RoomListOrder does not read `accountData`), and unignoring refreshed nothing. |
| CR-W3-10 | W3.4 | No frozen API changed. Amends CR-W3-9: `IgnoredUserList` no longer marks `membership` at the invites a changed user sent; the `accountData` mark at those rooms, which it already wrote, is the one that hides or shows the invite in the same commit, since `RoomListOrder` takes `accountData` (added with the invite permission, DC 9.2) and its entry rewrite marks `roomListOrder`, on which the live room list reads again. Tested through the production composition (`IgnoredUsersCompositionTests`: the window's room list drops an invite from an inviter who shares no room once sync ignores them and shows it again on unignore; it fails without the `accountData` mark at the invite). The ignored-sender filters of every window statement now each have a test with an ignored sender's stored event inside the requested range (FabricSync around and after windows; presentation focused, before, after and thread windows). DC 4.2 and 9.9 updated. | CR-W3-9's reason for the `membership` mark (RoomListOrder does not read `accountData`) stopped holding when RoomListOrder took `accountData`, so the mark was redundant and claimed a membership change that never happened, which could wake membership readers (member lists, call state, the search index, the people directory) for nothing; no test could fail without it. |
| CR-W3-11 | W3.3 | No frozen API changed. Module `sync` v1 (unreleased, fixtures updated) gains `marked_unread_clear (room_nid)`: DC 11.3's local clear of a set `m.marked_unread` flag by an own unthreaded receipt records its room, and `MarkedUnreadStanding` distrusts a local `false` only while the room is recorded (it no longer compares `account_data.updated_commit` with the own receipts'). The room is forgotten by every write that makes the local value the account's: the command's echo, the reset intent a clearing receipt command ensures, and sync storing the server's `m.marked_unread` document through the new `RoomAccountDataIngest` (FabricSync, package), which the room ingest and the quarantine residue share. DC 3.4, 11.3 and 11.5 updated. | The commit comparison distrusted a local `false` after any own unthreaded receipt written in the same or a later transaction, even one that cleared nothing (the server's `false` already held) or one a batch applied before its own `false` document, so the next opening of such a room sent a needless `PUT`; it also re-sent the reset when the room was opened after a mark-read whose reset was already published but not yet echoed. |
| CR-W4-1 | W4.2 | `TerminalReason` gains `concurrentEditing` (DC 13.2: five overwritten rounds) and `preconditionFailed` (a standalone edit whose precondition fails). Shared-document edits register twice, as `sync.sharedDocumentEdit` (userVisible) and `sync.identityDocumentEdit` (mustSucceed); the verify row is its own remote step (a GET read-back) and read-backs compare JSON by value. | Typed ends that are neither rejections nor give-ups; a kind's profile is static. |
| CR-W4-2 | W4.3 | `RequestScope.provisional(ProvisionalCredential)` for a token no credential generation holds yet (the whoami after an OAuth exchange). `TokenRefresher.start(...)` is an async throwing factory; `RefreshOutcome.retryLater` carries the `NetworkFailure`, and `ownershipLost` maps to waiting for an owner. The refresher remembers tuwunel's one-time `soft_logout: true` so later hard answers for a still-existing device are not taken as revocation. EI's login actor is `SignInFlows`; UIA runs on a pure `UIAExchange`; `ProactiveRefreshTimer` takes `RefreshMoment`s; `OAuthFailure.unbuildableDeviceId`. | Fits tuwunel's actual soft-logout behaviour; names avoid FabricAPI's `LoginFlows`. |
| CR-W4-3 | W4.4 | `MediaRetry.at` is a `MediaInstant` on the injected awake clock; the 5-per-hour budget and backoff are in awake time. `MediaFailure.awaitingUserAction` carries `DeclaredByteCount`; `AttachmentDecryptionFailure.cipher`. `MediaResourceKey.digest` hashes source kind, mxc URI and variant (not the ciphertext hash). `PreviewPolicy.decide` takes FabricMedia's own `PreviewRoomEncryption`. The encrypted download's SHA-256 is checked in 1 MiB chunks after the atomic install and before indexing, deleting the file before any plaintext exists on mismatch. `OutgoingMediaReader` is declared in FabricMedia and implemented by DC. Downloads resume with Range and If-Range (CR-W3-2 closed). tuwunel cannot serve media above 2 GiB on macOS, so ES-B15 downloads from a plain fixture server. | Layering; redaction eviction can compute every cache file; no plaintext from a bad download. |
| CR-W4-4 | W4.5 | `CallRecord` drops `arrival` (FabricSync type) and adds `invite`, `originTimestamp` and `protocolLevel`; module `voip` gains `call.level` and a `call_event` table. `CallStateProjection` takes a `CallPlaintextSource`. `CallMediaEngine` passes SDP and candidates as `SignallingPayload<...>` so `a=ice-pwd` stays unloggable. `CallSessionPhase` uses `CallInstant` on an injected `CallClock`. New protocols `CallSignalSender`, `CallSignalReporter` and `IceServerSource` sit at the lowest consuming level (G2). `CallSessionRegistry.run()` runs as an owned child task. | Layering, secrets in logs (Law 23), testable timing. |
| CR-W4-5 | W4.1 | EI 1.14 device-list tracking table: every batch's step 3 (`CryptoIngest.applyKeyMetadata`) tracks the own user if it is not yet tracked (`neverQueried`, with a query intent), and `device_lists.left` never untracks the own user. No API changed. EI 1.14 updated (commit 0910e86). | The own list was tracked only through an encrypted room, so an account sharing only plain rooms never learned of its other devices and ignored their verification, secret and key requests (PN-S49). |
| CR-W4-6 | W4.3 | No frozen API changed. FabricUI: `SignInBackend.registrationTokenIsValid(_:on:)`; `RegistrationModel` answers registration stages through a responder that checks each typed registration token with `GET .../validity` first and asks again with `previousAttempt = .rejected(.forbidden)` for one the server calls invalid (a failed check sends the token). FabricTestHarness: `ProxyFault.forward(to:)` (`forward` in `fault_proxy.py`); the fault proxy no longer follows upstream redirects; `sso: .upstream(issuer:)` registers the broker with the upstream, relays its callback through a fault proxy and configures `brand = "appleoidc"` (ES 1.13.1); `TuwunelConfiguration` takes `IdentityProviderSettings`. The integration suite's headless browser follows redirects itself with a host-and-path cookie jar. The "Sign in another device" sheet is recorded as not built (ES 4.1). | `generateLoginToken`, `registrationTokenIsValid` and legacy SSO had no test against tuwunel and the SSO variant could not complete a sign-in: tuwunel's callback path names a client ID that hashes the registered callback, its userinfo refuses native-account tokens, and the proxy followed the broker's redirect itself, dropping its cookie. |
| CR-W4-7 | W4.1 | EI 1.14 `.initial(previous: token)` row, as built (no frozen API shape changed): no DC path produces `SyncContinuity.initial(previous: .some)`. DC 6.8's continuity reset, the only way an existing store restarts its stream (a rejected position, a changed filter digest, a rolled-back store, a stream-resetting migration), sets `token = NULL` and marks every tracked list dirty in its own transaction, so the skeleton after it, the initial login and bootstrap chunks all carry `previous: nil`. The EI path (`DeviceTracker.changes(since:until:)`, `e2ee.queryKeys`' `fetchChanges` step) stays as the consumer contract and is unit-tested; its `left` list no longer untracks the own user, as `device_lists.left` never does. `DeviceTracker.changesKey(since:until:)` (package) names the intent's idempotency key. EI 1.14 and the `SyncContinuity` doc comment updated. | The row named a filter change as the producer, but DC 6.2 makes a filter change a continuity reset, so production never reached `GET /keys/changes` and nothing tested it; the untested path untracked the own user when the server listed it as left, losing the account's other devices (PN-S49). |
| CR-W4-8 | W4.1, W0.5 | Test and tooling only (no production behaviour, frozen API or BB shape changed). FabricTestHarness gains `withinDeadline(_ what:timeout:clock:_ body:) async throws(HarnessFailure) -> Value` (`Sources/FabricTestHarness/Support/WithinDeadline.swift`, its `clock:` defaulted to `ContinuousClock` as `eventually`'s, CR-W0-13): the bounded wait for something that is not a condition to poll (an intent engine's `outcome()`, a stream's first element). `body` runs in an unstructured task that the wait never awaits; the first of the body's value and the deadline settles the wait, which then cancels both and leaves the body to end on its own (its later value is dropped). The deadline fails it with `HarnessFailure.timedOut(what:)`, a cancelled waiting task at once with `what` marked "(cancelled)". The integration suite's `Deadline.await` (`E2EECore/Support/E2EEDevice.swift`) and the interop suite's `CoreDeadline.await` delegate to it and throw `HarnessFailure` instead of `DeadlineError.passed` / `CoreDeadlineError.passed` (`CoreDeadlineError` is gone; `DeadlineError` stays for the waits that throw it themselves). Lint L8 / BB 6.4: `scripts/task-roots.txt` gains the file, the harness's one task root. `HarnessSupportTests` checks the wait against a body that ignores cancellation (at the deadline on a stepped clock, and on cancellation of the waiting task, both while the body is still blocked) and the value of a body that ends. | Both helpers raced the body against the deadline in a task group, which awaits every child before it returns: an engine `outcome()` that does not end on cancellation held the wait past its deadline and hung a run instead of failing it. |
| CR-W5-1 | W0.3, W1.5, W2.7, W3.4, W5.2 | Law 11 for a room repair (R1-P6, DC 6.9, 17): (1) `sync` v1 (unreleased, the CR-W2-1 rule) gains `room_state_by_commit ON room_state (room_nid, written_commit, type)` and `room_member_by_name ON room_member (room_nid, display_name, membership)`; every account-store fixture is regenerated. (2) `MemberDisplay.update` is set-based: `ChangedMemberQuery` reads the commit's member keys through `room_state_by_commit` with each member's index row (absent once removed) and stored name, `MemberNameInputQuery.named` reads every member sharing an affected name through `room_member_by_name` from a JSON array bound as one parameter (`json_each`, `CROSS JOIN` so the names drive the loop); no whole-room recompute (the 32-name threshold is gone), no per-member point read, no orphan scan. Display names compare byte for byte (`ExactName`) in every path. `RoomNameFacts.members` is `NamingMembers.notConsulted` when a name, alias or invitation names the room, so a named room never counts its members (narrowed to name or alias by CR-W5-2). (3) `RoomSummary` and `RelationsIndex` conform to `ChunkedRoomRebuild` (cursors `SummaryRebuildCursor`, `RelationsRebuildCursor` with `RoomEventKey`; `RelationsRebuildRun`). (4) Writers open with `wal_autocheckpoint = 0`; `SQLiteConnection.observeWALCommits` (over `sqlite3_wal_hook`, `WALFrameCount`) reports each commit's log size to a `BackgroundCheckpointer`, a final class with its own serial dispatch queue, `Mutex`-guarded state and its own `.checkpoint` connection (not an actor: lint L8 admits no new task roots), that runs `PRAGMA wal_checkpoint(PASSIVE)` once the log holds `CheckpointThreshold.standard` (4,000 frames); `CheckpointPolicy` (`passive(after:)`, `manual`) is a `FencedWriter` init parameter (default `.standard`), `FencedWriter.checkpointer` and `settled()`/`CheckpointHistory` serve tests; `SharedDatabase` writers get one too. `DurabilityReport.autoCheckpoint` (`AutoCheckpoint`). BB 5.2's `busy` row is reworded. (5) `SQLiteStatement.takeVirtualMachineSteps()`, `SQLiteConnection.virtualMachineSteps`/`countSteps(of:)` and `WriteTransaction.projectionSteps` count the SQLite steps of the projection pass. | Each `applyState` chunk recomputed every member name of the room (a chunk names about 870 members, over the 32-name threshold) and scanned the room's member keys and stored names, and the summary counted every member, so chunks grew with the room; `RelationsIndex` and `RoomSummary` rebuilt the room in one transaction each; a commit crossing 4,000 frames checkpointed inline. Release `RepairBudgetTests` before: `applyState` 40 to 90 ms, `rebuild` 197 ms (`RelationsIndex`) and 48 ms (`RoomSummary`); after, on an idle machine: every transaction at most 34 ms (`applyState` median 31 ms, `rebuild` at most 29 ms). Projection steps of the same snapshot chunk: 70,232 (1,000 members) and 1,286,264 (20,000) before, 5,820 in both after. |
| CR-W5-2 | W0.1, W0.3, W1.5, W2.7, W3.4, W5.2 | Review round of CR-W5-1. (1) `sync` v1 (unreleased, the CR-W2-1 rule; every account-store fixture regenerated with both generators): `event.timeline_entry` (`TimelineEntry`: `stateOnly`, `entered`); `room_member.user_id`, with `room_member_by_membership` widened to `(room_nid, membership, user_id)`; table `room_member_count (room_nid, present)`; `event_relation_room ON event_relation (room_nid, rel_type, validity, target_nid)`; `reaction_aggregate.room_nid` (the target's home when written) with `reaction_aggregate_room ON reaction_aggregate (room_nid, target_nid)`. (2) Relations inputs (DC 8.1): the per-event rows exist exactly for events that entered the timeline; `StateEventInsert` writes `stateOnly`, `EventRowInsert` writes `entered` and upgrades a `stateOnly` row; `RelationEvent.asInput` is the one definition `apply`, `rebuild`, the chunked rebuild and the digest share. (3) `RelationsRebuildRun`: the first chunk deletes the room's stray relation rows before any phase reads one; phases 1 and 2 delete the rows of non-inputs; the tail reads the room's annotated targets, thread roots and aggregated targets through `event_relation_room` and `reaction_aggregate_room`; `RoomStoredAggregatesQuery` and `RoomClearWrite.aggregates` read and delete by `reaction_aggregate.room_nid`; `RelationsWrite.replaceAggregates` stores the current home and `aggregatesDiffer` also rewrites rows whose stored home is stale; the inputs of a target (`ReplacementInputQuery`, `AnnotationInputQuery`, `ThreadReplyInputQuery`, and `DisplayKeyQuery` for the shown key) are bound to the target's home from `EventHomeQuery` (now hot), which `apply` and the tail read once per target and pass to `aggregatesDiffer` and `replaceAggregates`. (4) Member consultation (DC 10.1, 10.2): `NamingMembers.notConsulted` only when a name or alias names the room, so an invitation reads members (an unnamed room's avatar is its only other member's); `PresentCountQuery` reads `room_member_count` less the user's own row, kept by `RoomStateWriter` (`MemberCountMove`) with each `room_member` write; `HeroQuery` reads each membership in user-ID order through `room_member_by_membership` with `LIMIT 5`. (5) `FencedWriter.release` stops the checkpointer before closing the connection. (6) `scripts/test.sh bench` runs the Budget suites from a release build with `-Xswiftc -enable-testing` in `<scratch>/budget-release` and skips the debug build; the arguments after `--` go to `bench.sh` only. | The chunked relations rebuild read stray replacement rows in phase 2 and deleted them only in its tail, so a repaired room could still differ from the whole-room rebuild, and `apply` and the tail read valid replacement, annotation and reply rows of every room, so a stale valid row of another room counted until that room was repaired, which the whole-room rebuild never does; its tail and the audit's aggregate read scanned every `reaction_aggregate` row and, without a room index, every `event_relation` row of the account. The whole-room rebuild wrote thread and effective rows for state-only events that `apply` never marks, so the audit flagged every room after a state snapshot. Skipping members for invites lost a re-invited former DM's avatar, and an unnamed room still counted and sorted all its members on every state change (`unnamedRoomMemberChangeProjectionWorkIsEqualInRoomsOfOneThousandAndTwentyThousandMembers`: equal projection steps for 1,000 and 20,000 members). A pass queued between the writer's close and the lock release could open its connection. The Budget suites hold release budgets but ran in a debug build. |
| CR-W5-3 | W4.1, W5.1 | Decryption wiring (EI 1.16, 1.20, 5.2 D13): `CryptoIngest.init(device:creator:sources:consumers:)` takes `DecryptionSources` (`EncryptedEventSource` and `EventMembershipSource` implemented by DC, `NotificationRelevance` by PN, `SessionBackupStatus` by the key backup, each read inside the writer transaction; `.detached` until the account runtime composes them) and holds `package let decryption: DecryptionService`, which DC calls directly in the prepare stage (`preDecrypt`), the redaction step (`eventRedacted`) and the eviction chunk (`eventsEvicted`); DC 6.3's `SyncEngine` takes the one `CryptoIngest`. `decryptRoomEvents` has EI 1.16's signature. `ToDeviceSummary` gains `forwardedKeys`, `withheldNotices` and `lateKeys` (`LateKeySummary`); `DeviceQuerySummary` gains `upgradedEvidence`, because `DeviceQueryApplication.apply` runs `PendingEvidence.listsArrived` for the users it answered in the recording transaction (EI 1.16 step 4). | Late keys and `e2ee.redecrypt` decrypt events stored by earlier transactions and classify them with DC's and PN's facts, which FabricE2EE cannot import (G2); one service value keeps the merge, the waiting lookup and the 200-event cap the same for every path. The per-batch log (EI 1.32) and tests count the new outcomes. |
| CR-W5-4 | W2.8, W4.1, W5.1 | Inbound sessions and pending evidence (EI 1.16, 1.21, 1.22, 1.23): (1) `RoomKeyImport.importDirect` goes through the decryption service's single merge upsert (EI 1.21) and notes its session for the transaction's waiting lookup (EI 1.20), replacing W4.1's insert-or-improve. (2) Provenance upgrades by the merge and by `PendingEvidence` go through `SessionAuthenticity.upgrade`, which marks `trust` at `.user(session owner)` (`.account` for an owner not interned); `InboundMegolmStore.upgradeProvenance`, which marks bookkeeping only, is unused. (3) `PendingEvidence` files each session's note under one `job_mark` job per owner, `e2ee.pendingEvidence.<user_nid>` (`note(_:owner:in:)`, read through `job_mark`'s `(job, priority, item)` index); `listsArrived(for:in:)` keeps its signature, reads at most 4,096 notes per listed user (`notesPerApplication`), moves a note its list does not resolve one priority step back and deletes one whose session is gone. (4) `WithheldNotices.apply(_:from:in:)` takes the to-device sender and re-classifies only that sender's waiting events (`UndecryptableStore.awaitingKey(for:sentBy:in:)` filters by `sender_nid`). (5) `KeyRequests.ensure` decides whether a session's request still stands (a sent one, or a pending one whose intent is pending, awaiting observation or parked); `KeyRequestStore.open` only replaces the row, and `StoredKeyRequest.intent` exposes its `e2ee.requestKey` intent. | Every path that delivers a copy must merge and find waiting events the same way (Law 18). Authenticity is computed at read time and readers re-query only on `trust` or `decryption`, so a bookkeeping write left a shield computed from the old provenance on screen. With one shared job, notes of users whose lists never arrive used up the 4,096 cap and delayed every other upgrade. Withheld notices usually arrive unencrypted, so anyone could relabel another user's waiting events. A pending request whose intent ended without sending blocked every later request for its session. |
| CR-W5-5 | W5.1 | FabricBench's dependencies gain FabricE2EE, FabricCrypto, FabricAccount and FabricWork, all at lower levels (`Package.swift`; 1.1's node row lists the full set), so the EI 4.5 scenarios in `Sources/FabricBench/E2EE/` build an account store with the `account` module and an `IntentCreator` (lint L1 requires a direct dependency for every import). `fourHundredForwardedKeysDecryptAtMostTwoHundredInline` is gated on its inline count (exactly 200 events decrypted, 200 sessions deferred) and the 10% baseline check, with no absolute time budget: EI 1.33's 20 ms row covers the inline re-decryption, which `redecrypt200OnLateKey` measures alone, and no 1.33 row covers merging 400 copies in one transaction (EI 1.33 and 4.5 updated; the scenario's doc comment). | The decryption budgets hold only in a release build, so they are measured by the release benchmarks, not a debug-build test suite. The 400-key transaction takes about 36 ms on the development Mac, about 19 ms of it merging the copies with nothing waiting, so a 20 ms limit would fail on work 1.33 does not budget while the count is what bounds it. |
| CR-W5-6 | W5.2 | (1) The FabricSync protocol `ChunkedRoomRebuild: Projection` (`Sources/FabricSync/Repair/ChunkedRoomRebuild.swift`): `associatedtype RebuildCursor: JSONCodable & Hashable` and `rebuildChunk(of:from:within:in:)` over `RoomRebuildPosition<Cursor>` (`start`, `resume`; persisted as `["start"]` and `["resume", cursor]`), `RoomRebuildChunk<Cursor>` (`more`, `finished`) and `RoomRebuildBudget` (25 ms of work per chunk, half the 50 ms bound). A repair's `rebuild` step runs a conforming projection one chunk per transaction, checking the epoch before each, and any other projection as one `rebuild(.room)` transaction. FabricStore's frozen `Projection` is unchanged; if projections outside FabricSync need chunking, the protocol moves into FabricStore through 10.5. (2) The `sync.repairRoom` payload (first version, unreleased) is `{intent, room, reason, pass, progress}`: `pass` is `first` or `again`; `RepairCapture` is `{snapshot, prior}`, `prior` (`UnsuccessfulRepairs`, `{anomaly, count}`) absent for a healthy room, replacing `priorRepairs`; `rebuilding` carries `RebuildProgress` `{projection, position}` instead of a bare projection index. (3) DC 6.9 `verify`: a repair counts as consecutive only when it ends with the room's recorded anomaly, and a changed anomaly restarts the count at 1; an intent runs at most two passes: a first pass that ends degraded while the count is below `RoomAnomalies.repairsBeforeStopping` (2) continues the same intent at `capture` with `pass: again`, and the second pass ends the intent whatever it finds, the room staying degraded until that anomaly is reported again (DC 6.9 updated). | `Projection` has only `rebuild(scope)`, and the whole-room rebuild of a 20,000-member room was one transaction over R1-P6's 50 ms. A quarantine reported while a repair runs queues nothing, because the running intent holds `repair:<room>`, so only a continuation of that intent replays its `quarantine_item` rows; passes that keep finding different anomalies must still end. |
| CR-W9-1 | W9.1 | `FencedWriter` (BB 3.2) gains `releaseRetainingLock() -> LockRetention`, `LockRetention` (`retained(RetainedOwnerLock)`, `alreadyReleased`) and `RetainedOwnerLock` (`store`, `generation`, `release()`); `OwnershipLease`'s internal `LockDescriptor.transferred() -> LockDescriptor?` moves the open descriptor without unlocking it. The runtime's teardown closes its writer and moves the held `owner.lock` to the logout wipe (`OwnershipCoordinator.acquireForWipe`, PN 1.3.2), so the wipe never opens `owner.lock` a second time in one process (F1). The writer is revoked like after `release()`: every later `write` throws `fenced`. | A second open of the lock file in the same process conflicts with the process's own descriptor (F1), and releasing before the wipe would let another process take the account in between. |
| CR-W9-2 | W9.1 | `NotificationResponse` (PN 1.8.7) gains `ignoreVerification(NotificationDestination)`, the dismiss action of a verification request notification; `NotificationResponseRouter` handles it without opening the verification. PN 1.8.7 lists it. | The verification notification (CR-W8-4) offers an "Ignore" action that the six listed cases could not carry. |
| CR-W9-3 | W9.1 | Lint L8 / BB 6.4: `scripts/task-roots.txt` (W0.1) gains `Sources/FabricRuntime/Supervision/AbandonableWork.swift`, FabricRuntime's one task root (committed on its own as the package request). `AppStartupSteps` and `AgentStartupSteps` (PN 1.13) now state the abandonment contract in their doc comments (protocol shapes unchanged): a bounded step whose bound passes is cancelled and abandoned, the machine reaches its milestone without waiting for it, and the step must release anything it obtains after cancellation. The same root serves a lock wait that ignores cancellation. | No structured construct can stop waiting for a child that ignores cancellation (a `flock` wait, a step that never checks for cancellation); a quit or a startup bound must return at once. An abandoned lock wait can still get the lock later: it writes the holder record, bumps the ownership generation, empties staging and spill, then releases through its disposal. That is harmless while the only quit is terminal and a later owner bumps the generation again (BB 3.2). |
| CR-W9-4 | W9.1 | `OwnershipCoordinator.acquireForWipe` (PN 1.3.2, EI 1.11): when its caller is cancelled while another holder keeps the lock, it returns `WipeLeaseFailure.cancelled` at once and releases a lease the abandoned wait gets later; it used to wait for the holder first. The signature is unchanged (the method lives in `OwnershipCoordinator+Lease.swift`). | A cancelled logout step must not stay blocked behind a holder that never yields. |
| CR-W9-5 | W9.1, W8.1 | PN 1.10.2, 1.10.3 health notices, as built (no frozen API changed): (1) `health_notice.shown` gains the value 3, `HealthNoticeState.setAside`: a pass that finds `app.lock` held removes every delivered `fab1.h.` notice and records it set aside with the problem its tag shows (`HealthNoticePlanner.setAside(delivered:records:)`, a second pure entry point beside `plan`); `plan` restores a set-aside notice whose problem is unchanged silently, alerts for a changed problem, and records a recovered scope withdrawn; a notice the user removed (record `shown`, not delivered) stays removed. An older build reads value 3 as a row of another build and leaves it out, so the delivered list decides. (2) FabricRuntime: `HealthNotices` (actor; one pass: delivered list, records, planner; removals always, the permission read `beforeAdds` only when the plan has adds, only changed rows written; `reconcile(wanted:)`, `setAside()`) and `HealthNoticer` (actor in the agent's `ProcessRuntime` only; passes on health, ownership, signal, system-event and safety-pass triggers, on the app quitting through a `flock(app.lock, LOCK_SH)` wait, and 60 s of awake time after an incomplete pass; passes never overlap); `HealthBoard.accountProblem(of:)` (the account's own most important problem, without the shared permission); `AgentStatusStore` reads and upserts `health_notice` (`Agent/HealthNoticeRecords.swift`). PN 1.10.3 describes the mechanics. | Withdrawing for the app as if the scope had recovered re-alerted the same problem at every app quit, and the first pass after a quit races the coordinator's own re-check of the problem (PN-S59 saw a second `catchUpKeepsFailing` alert). The design re-posts with an alert only for a different problem. |
| CR-W9-6 | W9.1 | Test scenario only (no production behaviour, frozen API or BB shape changed): PN-S14 (`stalledSyncRaisesOneHealthNoticeAndWithdrawsIt`) applies its faults one after another (500s, then resets, then every `/sync` swallowed), waiting for each in the proxy log, and advances 41 minutes of awake time. PN 1.10.3's S14 row updated. | The proxy applies every matching rule to a request at once, so rules added together never reset a connection; every request of the outage is `timeout=0`, a computed request, so `syncStalled` comes only after the 10-minute threshold plus the 30 minutes of computed first-byte waiting that PN 1.10.2 excludes. |
| CR-W7-12 | W7.2, W8.1 | PN 1.7.6 and 1.8.3, as fixed for PN-S9 (no frozen API changed). (1) Ledger: a grace expiry presents with the envelope's sound only when the owner remembers the candidate's arrival (`LedgerMemory`); a candidate inherited from a previous owner, whose grace the new owner's first `notify.deadlinesDue` treats as expired, is presented silently (placeholder, or provisional decision after the context grace), as a late key already was; rings keep their sound. (2) Reconciler record (step 6): an add whose row a newer decision changed while the add ran is recorded with `added_revision` = the revision added, the row staying `pending` (`PresentedAddedEarlier`), so the next pass adds the newer revision as an update in place; before, the row still read as a never-added first present, the next pass found its identifier listed and recorded the newer revision without adding it, and a placeholder's decrypted text (or an edit) never reached the OS. (3) Reconciler plan (step 5): a listed first present at a revision above 1 (an unrecorded add by a crashed or cut-off owner, updated afterwards) is added again `.passive` and silent instead of being recorded without an add. Test double: `RecordingPresenter.holdNextAdd()`. | PN-S9 failed intermittently: the app's inherited-grace placeholder was being added when the key's update committed, and the update was lost; when the key came later the placeholder sounded, against PN-S9's silent outcome. |
| CR-W8-1 | W8.4 | (1) BB 1.6 island table: `SyntheticFrameSource.swift` also reads the frame-counter picture back from the luma plane of received I420 frames (`unsafe` read of `dataY`); the cell layout stays outside the island in `FrameCounterCode.swift`. (2) The call-media tests run in-process in `FabricCallMediaTests` (`FabricInteropTests` has no FabricCallMedia dependency); suite names contain `Calls`, so `scripts/test.sh calls` runs them and `unit` skips them; ES-B17 is a Budget-suite test there, not a FabricBench scenario. (3) `call_peer.py` has `--transport pipe` (its `m.call` events leave as `signal` event lines, Fabric's arrive through `deliver`) besides nio signalling; `glare_invite` takes an explicit `call_id`. (4) ES 1.6.6 package surface (none frozen): `CallMediaConfiguration`, `CaptureAccessPolicy` (`.app`, `.automated`), `CaptureAccessProvider` with `SystemCaptureAccess`, and `WebRTCCallEngine.prewarm()`, `registerScreenContent(_:)`, `forgetScreenContent(_:)`, `remoteVideoView(for:)`, `detachRemoteVideo`, `localPreview(for:)`, `setStatisticsSampling(_:for:)`, `statistics(of:)`, `remoteVideoFrames(of:)`, `resources()`. `CallMediaEngine` and other FabricVoIP APIs unchanged. | Receiving half of the synthetic-video check needs no second island; tests run without a homeserver and control glare ordering. |
| CR-W8-2 | W8.1 | (1) `ActivationURL` lives in FabricNotify (`Presenter/ActivationURL.swift`), not FabricRuntime (PN 1.1 updated); W9.1's router and relay import it. Format as PN 1.8.7 (`v`, `k`, then the kind's parameters in fixed order) plus kind `health` (optional `a`) and `d=<alert digest>` for verification; decoding is strict (version, kind, exact parameter set and order, positive nids). (2) `NotificationPresenter` is an `Actor` protocol (not a frozen 1.1 shape): `authorization()`, `requestAuthorization()`, `delivered() throws(PresenterFailure) -> [DeliveredNotification]` (identifier plus `NotificationMarker`, `.plain` or `.healthNotice(HealthNoticeTag)` read from `userInfo`), `add(PresenterRequest) throws(PresenterFailure)`, `remove([NotificationIdentifier])`. The reconciler renders text first, so `PresenterRequest` carries title, subtitle and body, and the activation URL travels as `userInfo["x-fabric-open"]`. (3) `PresenterAuthorization` is a `PersistedCode` (`Int64` 1 to 4: authorized, alertsOff, denied, notDetermined), so `agent_status.authorization` decodes an unknown code as `corruptRow`. (4) FabricNotify defines `HealthScope`, `HealthProblemCode` (opaque string kept verbatim), `HealthNoticeTag` (`"<scope>|<problem>"`) and `HealthText`; `DeliveryHealth` and `DeliveryProblem` are not there yet (they need `RegistrationFailure` and `StoreIntegrityProblem`), so the poster reports through the sink protocols `AuthorizationSink` and `PosterHealthSink`, which W9.1's health model implements. | PN-T12 is W8.1's; the codec must exist below FabricRuntime for the presenter boundary; one codec for router, relay and presenter; the health model's inputs do not exist at W8.1. |
| CR-W8-3 | W8.2 | EI 1.28 identity reset, step 5 and compensation: steps 6 and 7 resume from step 5 (`.rebaseFrom(5)`), so a write of theirs whose response was lost may have landed. Step 5 therefore compensates like step 8 (and ends at once when nothing is planned), the compensation applies at steps 5, 8 and 10, and it undoes the inverses of every secret-storage patch it planned (completed or possibly sent), not only the completed ones. Internal to W8.2; no frozen API changed. |
| CR-W8-4 | W8.5 | PN 1.7.3 alert sources, as built: (1) the alert sources are a second crossRoom projection, `NotificationAlertSources` (`Sources/FabricNotify/Ledger/Alerts/`; inputs `trust` and `outgoing`, output `notificationLedger`), registered after `NotificationLedger` and listed in 2.3, not steps inside the ledger's own pass. They write the same `notify_alert` and `notify_presented` rows through `LedgerPass` under the job origin `notify.alerts`, so decision counter, identifiers, generations and prune rules are the ledger's. (2) A verification request's sound competes only with other alert presents of its transaction, plus the ledger's sounding live present carried across passes (`LedgerPass.flushDrafts` and `LedgerMemory`), so a to-device request landing in the same sync segment as a live message can still play two sounds. (3) A `responseNotSent` alert is withdrawn as soon as its intent is no longer parked or failed (succeeded, cancelled, or put back to pending by the user's retry); a new park or failure raises a new generation, and a dismissed alert stays dismissed while its reply waits (PN 1.7.3 updated). No frozen API changed. | EI's `verification_flow` and FabricWork's `intent` are lower layers that cannot call PN, and W8.5 owns only `Sources/FabricNotify/Ledger/Alerts/`. A retry that returns the intent to pending ends the situation the alert reports. |
| CR-W8-5 | W8.3 | EI 1.30 history share restore and key batches, as built (none a BB frozen API): (1) `ShareHistoryKind.init` takes `readers: ReaderPool`; the `restore` step reads the backup opening key on a reader snapshot (outside any transaction) so the fetch and decryption run off the writer, and W9.1's `FabricRuntime` passes the account's `ReaderPool` when it registers the kind. (2) The kind has a new local step `merge` (repeated, at most 250 merges per transaction, as the restore job's chunk) and `ShareHistoryPayload` a new stage `restoring` (JSON: `imported`, `rejected`, `position` fetching, or merging with `fetch` {`version`, `id`, `merged`}); decrypted sessions wait in memory in `ShareRestoreFetches` between the steps, and a merge step without them fetches again. The restore no longer calls `GET /room_keys/version`: it fetches the room for the stored known version and skips on any refusal other than `M_NOT_FOUND`; `ShareHistoryResponse.restored` carries `ShareRestoreFetch` (fetched cursor or skipped) and `RoomRestoreFetch` is removed. (3) The last merge also reclassifies the room's events still awaiting the backup (`BackupReclassification.backupSettled(room:)`), as the restore job does when it finishes a room. (4) `ImportKeysJob.Output` is `KeyImportChunk { batch, abandoned }` (was `KeyImportBatch`); `RestoreRoomBatch`, `HeldTake` and `ExportPage` carry `position: BatchPosition` (`more`, `last`) instead of Bool flags. | A share's restore must not hold the writer for a whole room (C72); the last batch and an abandoned import cannot be both by construction. |
| CR-W8-6 | W8.2, W8.3 | C73 `resetBackup` consent, as built (EI 1.5, 1.27, 1.28; no frozen API changed: `IdentityOperationEnd`, the `e2ee` schema module and `IntentKind.failing`, a defaulted requirement, belong to EI). (1) Schema: `identity_operation` gains `keys_at_risk INTEGER` with `CHECK ((step = 1013) = (keys_at_risk IS NOT NULL))`, the server's key count a `consentRequired` end names. (2) `IdentityOperationEnd.consentRequired = 13` and `IdentityOperations.consentRequest(of:in:) -> BackupConsentRequest` (`none`, `keysAtRisk(Int64)`). (3) `resetBackup` step 1 restores afresh for the reset (earlier `restore_progress` rows of V are replaced; `BackupVersionRecording.startRestore` means start afresh), then a check step counts the sessions known to be in V before reading V's count, ends `backupVersionChanged` if V is no longer current, and ends `consentRequired` with the server's count when it holds more (also for an `acceptedLoss` naming fewer). (4) An identity operation whose journal recorded its end is handed to its owner (`.handledByOwner`, CR-W7-9), so it does not block `.serial(.accountSecurity)` as a failed head; failures before the journal ends still await the user. (5) The host `identity` control line answers `serverOnlyKeys` after `consentRequired` (PN 3.x host table). | A reset could delete keys other devices uploaded after the earlier restore, or that the restore could not store; the consent must name the real count, and a finished-with-end operation must not block the retry that carries the consent. |
| CR-W6-2 | W6.1 | DC 3.2 gains the sync-module table `room_parts_coverage` (`room_nid` PRIMARY KEY, `member_coverage`, `member_coverage_commit`, `member_partial_reason`, CHECK partial iff reason), in sync schema v1, which is unreleased, so every account-store fixture was regenerated. It holds a room's member coverage from before the first state part of a stream delta (DC 6.4 step 5a, 6.7): the first part inserts it unless a row exists; the room's final part, or a whole-room application of the same room, deletes it and restores the coverage when the delta is delta-scoped and leaves the own membership unchanged; every `sync_position` write (advance and continuity-loss reset) empties it. It is durable pending state of the stored position, never of a response (2.2 rule 4), and replaces the in-memory `ResponseLedger.coverageBeforeParts`. DC 3.2 and DC 6.4 step 5a say so. | A response requested again after a kill between state parts would find `room_meta` already holding the first part's `partial` and restore that as the room's member coverage instead of the coverage from before the delta; a ledger lives only as long as one response and cannot carry it across the kill. |
| CR-W6-3 | W6.3 | DC 14.8 gains a directory rebuild beside the message-index rebuild. Damage in `room_directory_tri`/`_word` or `people_tri`/`_word` requests `SearchVerificationJob.requestRebuild(of: .directories)`; that rebuild runs FTS5 `'rebuild'` then `DELETE` on each table (`'delete-all'` is refused on these content tables, SQLite 3.50.4), and the `searchIndex` job recomputes the rows from room state in chunks. FabricSearch package API (not frozen): `requestRebuild(in:)` became `requestRebuild(of: SearchRebuildTarget, in:)` and `rebuildRequested(in:)` became `requestedRebuilds(in:) -> Set<SearchRebuildTarget>`; `SearchDamageSink.indexDamaged()` became `damaged(_ target: SearchRebuildTarget)` (`SearchSession` reports `.messageIndex`, `DirectorySearch` reports `.directories`); `DirectorySearch.init(readers:)` became `init(readers:damage:)` and still throws `StoreFailure.corruptProjection` after reporting. The `searchIndex` job yields (`prepareChunk` returns `.drained`) while a rebuild request waits. W9.1's runtime sink must write `requestRebuild(of: target)` for the target it is given and pass a sink to `DirectorySearch` and `PeopleSearch`. | One table family's damage must not rebuild the other, and directory leaf damage seen only by queries was never repaired. |
| CR-W7-1 | W7.3 | EI 1.24 verification names and shapes: (1) `VerificationOutcome` is `VerificationResult` in code (FabricWork's frozen `VerificationOutcome<Response>` is visible in FabricE2EE). (2) `VerificationFailure` gains `signingFailed`, `inRoomUnavailable`, `accountMissing`, `signatureRejected`, `signatureNotVisible`, `noVerifierAvailable`, `crossSigningKeyCollision`, `peerDeviceUnknown`, `homeserverTimeUnknown`. (3) New start target `VerificationTarget.legacyDevice(user, device)`, a request-less to-device start for peers without request/ready (nio, N1); an incoming request-less start becomes a requested flow the user accepts. (4) `SasSide.starter(commitment:)` carries the accepter's commitment and `SasAgreement` has no commitment field; `SelfSignature` gains `.confirmed`. (5) `VerificationFlowStore.nextDeadline(in:)` becomes `nextDeadline(after:in:)` (earliest open deadline strictly after an instant). | Code review of W7.3; the names collided or the shapes were incomplete. |
| CR-W7-2 | W7.3 | EI 1.24 commands and jobs: `e2ee.verification` is one command kind (start, or a flow action: accept, startSas, confirmSas, rejectSas, cancel, scanQR, confirmQRScanned, retrySecretTransfer); a refused start is recorded as a `done(.failed)` flow under the command's ID. `acknowledgeIdentityChange` and `withdrawVerification` are one kind, `e2ee.pin`, applied in the import transaction. New deferred job `e2ee.answerSecrets` (anyOwner, `Verification/Secrets/`) answers secret requests; EI 1.34 listed only `e2ee.answerRequests`. `e2ee.uploadSignatures` confirms by its own `confirm` read-back step (POST /keys/query) instead of the engine's `.readBack` verification, so a refusal reaches the flow in a recording transaction; after 3 read-backs that miss the signature the flow fails `signatureNotVisible`. | Code review of W7.3; matches `VerificationCommand`, `TrustCommands`, `AnswerSecretRequestsJob`, `UploadSignaturesKind`. |
| CR-W7-3 | W7.3 | `VerificationDeadlines(service:writer:readers:feed:continuous:)` with `run() async throws(StoreFailure)` is the lease-scoped deadline hook EI 1.24 requires for flow timeouts; commit origin `.job(JobName("e2ee.verificationDeadlines"))`. W9.1's `AccountRuntime` composition must build one per owned account (service, `FencedWriter`, `ReaderPool`, `ChangeFeed`, the continuous clock of its `ObservedHomeserverClock`), run it for the lease and cancel it when the lease ends; until then a flow with no further traffic times out only in tests. | EI 1.24 required the hook without naming a type; W9.1 request. |
| CR-W7-4 | W7.3 | Trust and flow semantics: pins are written in the `/keys/query` recording transaction (`DeviceQueryApplication` calls `IdentityPins.observe`), the only eager trust write; everything else is computed on read. An own device that is neither verified nor holding the self-signing key ignores own-device requests from non-verifiers and sends no cancel, so a fan-out is not aborted. Self-verification requests master, self-signing and user-signing keys (plus the backup key when a backup version is known); `done(.verified)` needs this device's self-signature read back; `verifiedWithoutSecrets(missing:)` lists every requested secret not received, and a cancel while waiting for secrets ends the flow that way. In-room events for an unknown flow ID create a hidden placeholder flow that buffers them; `recordInRoomRequest` adopts it and replays them. The duplicate digest covers sender, type and canonical content, and remembers ignored peer messages, never other senders'. | Code review of W7.3. |
| CR-W7-5 | W7.3 | N1 dialect correction (nio 0.26): nio sends its SAS commitment as lowercase hex and its MACs as standard unpadded Base64 under the legacy `hkdf-hmac-sha256` name; its emoji are also wrong. When the legacy MAC is agreed (only with peers that offer nothing else), Fabric sends the hex commitment and standard-Base64 MACs; on receipt it accepts the commitment in Base64 or hex and MACs in standard or libolm encoding. Same digest and tag, so security is unchanged. | Verified against nio and vodozemac. |
| CR-W7-6 | W7.2 | PN 1.7 notification ledger, as built: (1) `notify` schema v1 differs from PN 1.7.1: `notify_horizon.horizon_key` is compared inclusively (`order_key >= horizon_key`; "after X" is X plus one 0x00 byte, "just below E" is E's key, empty is the room start) and gains `membership_epoch` (the `room_meta.membership_epoch` when set, so a rejoin sets a fresh join horizon); `notify_candidate.stream_order` is a BLOB (DC's main-sequence item key); `notify_gap_work.gap_key` (BLOB) lets the surviving gap be found after coalescing (PN 1.7.7 rule 5); `notify_episode.episode_id` is `INTEGER PRIMARY KEY AUTOINCREMENT` so IDs are never reused (R3-NOTIFICATIONS-07); extra indexes `notify_candidate_terminal`, `notify_presented_terminal`, `notify_gap_work_episode`, `notify_ring_open`. (2) New codes `SuppressionReason.silentByRules = 11` (silent push decisions get a candidate row so PN 1.7.11's one-row audit is exact) and `NoRingReason.catchUpArrival` (a catch-up invite with known age shows "Call from" or a missed call, never rings). (3) `NotificationLedger.inputs` adds `accountData`, `roomState` and `health` to 2.3's list. (4) The ledger cannot create intents (an intent marks `outgoing`, an earlier-stage input; `StoreFailure.projectionOrder`): it writes the gap-work row and a `notify.work` job mark, and the new deferred job `NotifyWorkJob` (`notify.work`, anyOwner, high priority, 64 marks per chunk) creates `sync.notificationGapFill` (ID = the row's `intent_id`) or `sync.refreshRoomState` in its own transaction; a crash between leaves the mark, a deleted row creates nothing. (5) `NotificationIdentifier` (FabricCore) gains `ledger(account:storeTag:subject:)` and `.parts` (format `fab1.<acct>.<tag>.<e|i|c|k|s|v|r|q>.<a>.<b>.0`) instead of a new type; the alert-key digest uses FabricStore's `ProjectionDigester` (FabricNotify may not import FabricCrypto). (6) `TimelineReads` reads DC's timeline tables directly in the writer's transaction, standing in for DC 21.1's `LedgerReadModel` (and `PushContextSource`), which DC does not expose yet. (7) The presentation payload reveals `UserText` in one file-private accessor in `PresentationCoding.swift`, pending its allowlist entry. | Exact horizon rules in a dense order, durable gap work, Law 11 projection ordering, layering. |
| CR-W7-7 | W7.1 | DC 3.4, 9.4, 9.5, 12.1 as built (no frozen API shape changed): (1) `outgoing.failure` holds the phase detail as compact JSON for `waiting` (the prerequisite), `uploading` (the total) and `blocked`/`failed`, not only failures; `outgoing.progress` is written coarsely, at the start and end of each file, and live progress stays on the transfer board. (2) `sync.createRoom` and `sync.openDM` do not apply the own join locally: the `settle` step queues the `m.direct` edit (DMs), then waits as an observation until sync places the join, and the handle resolves only then (`RoomCreations.room(of:in:)` reads the room). This closes a C35 race: with a local join, a first DM message ran before the history visibility was known and was encrypted without the invitee. |
| CR-W7-8 | W7.3, W6.2 | EI 1.18 as built (no frozen API shape changed): new `BlockedSendRelease` (FabricE2EE, `Encryption/Policy/`), built from the `EncryptionContext` and the kind registry, reopens with `IntentControl.reopen` every intent parked `blockedByPolicy` on a room or call lane whose room's recipients no longer meet a pin block (`SharePrerequisites.pinBlock`, the rule `prepareShares` parks on). `PinCommandHandler.init(release:)` replaces `init()` and calls it after an acknowledgement is written; `VerificationService.init` gains `release:` and its `verifyPeerMaster` effect calls it after `IdentityPins.markVerified` writes; `CryptoServices` carries `release`, and `OwnerAssembly` builds EI's services from a kind registry instead of a creator. | An acknowledgement or a verification wrote only the pin, so a send parked by the change (a notification reply included, PN-S50) waited for a manual retry although EI 1.18 says acknowledging or verifying unparks it. |
| CR-W11-1 | W11.5 | BB 1.1 and the `Package.swift` node row for `FabricUI` (level 9): direct dependencies grow by `FabricVoIP`, `FabricProtocol`, `FabricStore`, `FabricSync`, `FabricStrings` and `FabricAPI`. All sit at lower levels, so G1 to G4 still hold. | The call surfaces use `CallSessionRegistry` and the gallery reads the store through `LiveQuery`. |
| CR-W11-2 | W11.5 | ES 1.8.1 and 1.5.4 image viewer: Quick Look is `QLPreviewView` inside a Fabric-owned window, not the shared `QLPreviewPanel`. It keeps the local-file-only and no-token properties. ES 1.8.1 updated. | The panel's `dataSource` and `delegate` are unowned-unsafe references that Swift only lets code write under `unsafe`, which lint L2 confines to the BB 1.6 island files; the view takes a strong item and renders the same content. |
| CR-W11-3 | W11.5 | The gallery model reports changes through a `GalleryModel.onUpdate` callback instead of Observation. | Lint L1's allowed-framework list for FabricUI (BB 1.1 last column) does not include Observation. |
| CR-W11-4 | W11.5 | ES 1.5.1 and 5.1 gallery: there is no "gallery query by msgtype" in DC. The gallery is a FabricUI `LiveQueryDefinition` that walks the main sequence in 400-row windows within one snapshot (25 windows to begin with, 25 more per request for older media) and classifies rows with the timeline's own builder. ES 5.1 updated. | DC has no msgtype-keyed repository, and reusing the timeline's classification keeps gallery and timeline in agreement. |
| CR-W11-5 | W11.5 | ES 1.6.7 call window: the screen share control exists, is labelled and is always disabled with `UnavailableReason.chosenBeforeTheCall`; the device menu lists cameras and pins `CameraChoice` for the next call. ES 1.6.7 updated. | ES 1.6.6 gives `CallUserAction` no screen-share action, and the engine fixes the camera when media is prepared and has no swap operation. |
| CR-W11-6 | W11.3 | BB 1.1 and the `Package.swift` node row for `FabricUI` (level 9): direct dependencies also gain `FabricWork` (CR-W11-1 added `FabricStore` and `FabricStrings`). Level 9 is above all three and G3 is unaffected. BB 1.1 updated. | `DraftStore` over `ui.sqlite`, the restore notice and the localised menus use the store, work and string tables. |
| CR-W11-7 | W11.3 | ES 1.8.7 `FocusOwner` gains `case roomList`, not a `.roomFilter` case reuse; it is not a composer, so typing in the timeline does not forward to it. ES 1.8.7 updated. | A room opened from the keyboard keeps focus in the list, which needs an owner distinct from `.roomFilter`. |
| CR-W11-8 | W11.2 | BB 1.6 gains the island row `Sources/FabricUI/Accessibility/AccessibilityNotificationIsland.swift` (one call, `NSAccessibility.post(element:notification:)`; lint L2 allowlist entry in `scripts/lint.sh`). Announcements use the safe `AccessibilityNotification.Announcement`. | Re-posting `focusedUIElementChanged` after a replaced row view (ES 1.8.5, R1-P16) has no safe API under strict memory safety. |
| CR-W11-9 | W11.2 | `TableUpdatePlan.init(from:to:diff:replacing:)` gains a defaulted `replacing: IndexSet`: kept rows at those new positions are removed and inserted again after the other operations and are left out of `updates`. The timeline passes the rows whose cell kind changed (a redacted message, an undecryptable message that decrypted) so they get a view of their new kind (ES 1.8.5, cells are reused by kind). Other callers (room list, member list, spaces rail) are unchanged. ES 1.8.5 updated. Not a frozen API (BB 10.5 does not apply). | A reused cell of the old kind cannot show the new kind. |
| CR-W11-10 | W11.4 | `RegistrationFormState` (FabricUI, package) gains `case creatingAccount`: the server issued a session and the account is being created, so nothing is left to cancel. `RegistrationModel` gains package `discardedResults` and `runningTasks` (as `SignInModel` has); `SignInModel.runningTasks` also counts account-creation tasks. `SignInModel.cancel()` and `RegistrationModel.cancel()` are ignored while the account is being created, and a session that arrives after the user cancelled is completed into an account (`.signedIn` or `.completed`) instead of being dropped. Not a frozen API (BB 10.5 does not apply). | `SignInBackend` has no logout and `FabricAccount`'s log-out is private, so completing the session is the only way inside W11.4 to avoid an orphan device on the server. |
| CR-W11-11 | W11.6 | Test scenario only (no production behaviour, frozen API or BB shape changed): BB-A21's system variant advances 41 minutes of awake time, as PN-S14 does (CR-W9-6). BB 11's BB-A21 row updated. | The request swallowed after the wake and every request of a restarted loop (a fresh engine asks the server not to wait) are computed requests, whose first-byte waiting PN 1.10.2 excludes from the stall time for up to 30 minutes; 700 s never reached `syncStalled`. |
| CR-W11-12 | W11.6 | Test names and scenarios only: PN-S6b is `manyBusyRoomsAndTheirGapFillsShareOneEpisodeCap` and PN-S55 `yieldInTheMiddleOfACatchUpDoesNotDoubleTheEpisodeCap` (PN 4 table and the PLAN W11.6 row updated); PN-S47 records its eviction step as a known issue and paginates back history the store never held below its horizon while another room's notification gap fill is held, which then notifies its mention once (PN 4 S47 row updated); the EI system tests run the `identity` line's `bootstrapCrossSigning` before `setupRecovery` and require each setup operation to end `succeeded`; the host's `identity` `status` line answers the resumed operation's challenges with `password` when one is given (PN 4.3 updated), and C73's version count probes every version number up to the current one. | "Budget" in a test name selects it for the release bench and out of `scripts/test.sh system`, but both tests bound a notification count, not wall-clock time (PLAN 0); DC 16's eviction is not implemented, so the host has no `evict` line (PN 4.3); on a fresh account `setupRecovery` ends `crossSigningKeysNotHeld` without the bootstrap (PN 4.3); a reset killed after step 1 resumes at its identity upload, whose challenge a `status` line without the password never answered; tuwunel numbers backup versions from a counter shared with its other records. |
| CR-W11-13 | W11.6, W10.3 | `FabricHost` gains the `footprint` control line (the host's own `phys_footprint` and lifetime maximum, PN 4.3 table updated), read in the new BB 1.6 island `Sources/FabricHost/Environment/OwnFootprintIsland.swift` (lint L2 allowlist entry in `scripts/lint.sh`). PN-S28c samples it instead of running `/usr/bin/footprint --pid` on the agent host, and its app host runs at production timing (PN 4 S28c row updated). Test host only; no production target changes. | The system suites may not run a tool that inspects another process; an in-process reading needs a raw pointer. An accelerated app host escalates its yield request after 10 ms of real time (10 s of its awake time), so the agent was terminated at a handover and the soak ended early. |
| CR-W11-14 | W11.6, W9.1, W12.1, W10.3 | `ProcessRuntime.activated()` (FabricRuntime, package, not a frozen API): the UI role's activation reads the permission (`AuthorizationTrigger.activation`, so the interface role asks for a `notDetermined` permission, PN 1.8.1) and wakes every owned reconciler (PN 1.8.3). The app role calls it at each `applicationDidBecomeActive`, and an app host once its runtime starts. `HealthBoard` publishes an account's health at its first report when it differs from `healthy`, so a permission read before the account was owned is published for it. The agent's watchdog reports a sync engine blocked by a full disk as `storageUnavailable(.full)` until a segment commits, the custody check reports a store whose binding cannot be read for storage reasons as `storageUnavailable`, the agent's health noticer leaves a notice of an account no source has reported on since the process started as it is, and `AgentStatusStore.appendActivation` writes the file identity when it is missing (PN-S13, PN-S42). | Nothing called `read(.activation)` or `AccountRuntime.activated()`, so no app ever asked for an undecided permission; an app that acquired while the permission was denied never published `notificationsNotAuthorized`; a full disk left the account healthy; a restarted agent (fresh board, recreated `agent.sqlite`) withdrew and re-added a notice still wanted; a request appended to a recreated file had no file identity a UI could name it by (PN 1.8.7, 1.10.2, 1.10.3; BB 5.2). |
| CR-W9-7 | W9.1, W11.6 | `ProcessAccounts` (FabricRuntime, package, not a frozen API) runs EI's custody check (`StoreCustody.check`, deadline `background` in the agent, `launch` in the app) before it hands out a non-owner's inbox submitter or reader pool whenever the account's sealing key is not available in the process; the check only reads and publishes the key on a match, and its verdict stays the ownership loop's to act on (PN 1.8.7 "Routing" updated). | The agent's ownership loop waits on `app.lock` before its custody check, so an agent that received a notification response while the app owned the account held no key: the command could not be sealed into the inbox, the router opened the UI instead, and the reply, receipt and call reject never reached the owner (PN-S57 `headlessWithUI`; EI 1.7: every process checks custody before it reads a store with its key). |
| CR-W9-8 | W9.1, W11.6 | `ProcessRuntime` shows every registry account in stage `retired(reason)` as `storeIntegrity(.retired(reason))` on its `HealthBoard` (source `custody`) each time it reads the account set, and clears that report when the account leaves `retired` (PN 4 C13 row updated). | Only the custody check that retires an account reported the problem, in the process that ran it; an app launched after the agent retired the account runs no ownership loop for it (the stage is not ownable) and never showed the problem, although C13 raises it in both processes (PN-S42 integrity variant). |
| CR-W9-9 | W9.1, W5.3, W8.2, W11.6 | EI 1.12's `crossSigningReady` item gets its driver: `CrossSigningDriver` (FabricRuntime, package) is met when this device is verified by the own identity, starts `bootstrapCrossSigning` through `IdentityOperations.start` when the own `/keys/query` found no master key, and answers `awaitingUser` otherwise (the keys are generated before the transaction, `BootstrapMaterial`). The acquisition's checklist evaluation registers it, and `CrossSigningReadinessLoop`, one of the owner's background work loops in both roles (stopped with them before the reconciler's last pass), reads the own cross-signing after each commit that changes `trust` or `accountData` and evaluates this item alone when that records something (no identity published: start or find the bootstrap; this device verified: done), ending when the item is done or an identity that has not verified this device waits for the user (EI 1.12 and PN 4.3 updated). `FabricHost`'s `probe` line gains `deviceBootstrap` (`{"items": [{"item", "state"}]}`, EI 1.12's checklist by case names). The EI system tests and the host's `identity` line test wait until tuwunel lists the identity and this device signed and the owner records the item done, instead of running a `bootstrapCrossSigning` line (supersedes that part of CR-W11-12); tests that need an owner with nothing left to commit (PN-S34 `ignoresYields`, BB-A3, the `--ignore-yields` line test) wait for the same before they act. | No runtime part drove the item, so a fresh account never got a cross-signing identity and `setupRecovery` ended `crossSigningKeysNotHeld`; at the first acquisition the own keys are not queried yet, so an evaluation only at acquisition could not decide either. |
| CR-W8-7 | W8.3 | No frozen API changed. (1) `ImportKeysJob` (FabricE2EE, package) merges at most `sessionsPerChunk` (500) sessions per transaction: the sessions of the last 256 KiB piece read beyond the 500 are carried to the next chunk (`ActiveImport.carried`, the pass `read` once the file's end and HMAC are checked) instead of being merged with them. (2) Test only: `scaledImportMergesEverySessionInTransactionsOfAtMost500` runs `e2ee.importKeys` on an 8 MB export in the default integration suite (exit-test child; counts, `imported(.keyExport)` provenance, sessions added per transaction, footprint high-water mark), sharing `ImportFixture` with the 300 MB `importOf300MBStaysUnderMemoryCeiling`, which stays in `long`; `keyBackupBehavesAgainstTuwunel` sends `PutRoomKeyBySessionId`, `PutRoomKeysByRoomId`, `GetRoomKeys`, `GetRoomKeysVersion`, `DeleteRoomKeyBySessionId`, `DeleteRoomKeysByRoomId` and `DeleteRoomKeys` through the coordinator on a version posted with `PostRoomKeysVersion`. EI 3.1's `key_backup.yaml` row no longer says the repair of `backupKeyMismatchesBackupVersion` uses the per-session and per-room variants (its repairs are adopting the key or `resetBackup`); PLAN's W8.3 row and EI's C72 row name both import tests. | A 256 KiB piece holds about 360 sessions, so a chunk merged about 720 in one transaction (717 to 718 measured on 8 MB), against the job's own bound; the job and merge ran only in `long`, and seven served `key_backup.yaml` operations were exercised by no test (ES 4.1). |
| CR-W8-9 | W8.3 | FabricWork (frozen): `DeferredJob` gains `func committed(_ output: Output)`, with a default that does nothing, and `JobBox.runChunk` calls it once `FencedWriter.write` returned, never after a rolled-back transaction (DC 5.5). `ImportKeysJob` keeps the counts of a batch's transaction with the pending batch in `commit` and, in `committed`, clears the batch, adds the counts to the totals and, after the last batch, closes the file and reports `imported` (EI 1.31). Test only: `MergeCountingImportJob` forwards `committed`, records a transaction's additions only once it committed, and can fail chosen transactions after the job's commit returned (`ImportInterference`); `KeyImportJobTests` covers the carried sessions of the piece holding the footer, a wrong passphrase, an altered file, a file changed between the passes and a failed transaction of an earlier and of the last batch. | `ImportKeysJob.commit` cleared the pending batch, added its counts and, on the last batch, closed the file and reported the import finished inside the transaction body: a commit that failed after the body (fence loss, a projection, I/O) lost the batch, and on the last batch told the user the import succeeded although nothing was stored. A job sees only its body, so learning that its transaction committed needed the drain to say so. |
| CR-W14-26 | W14.5 (design), with W14.3 (Jump to Date…'s row in its gated-items table, hidden by its Conversation menu's `menuNeedsUpdate(_:)`, ⇧⌘T in its menu test; [D26] with a live call Fabric did not ring for in `callItemsAreOfferedOnlyWhereACallCanBePlaced`), W14.6 (the unsent message's menu from W14.5's fix list; captioned images outside photo stacks in C25, `photoStackGroupingRule` and its Depends text), W14.7 ([C14]'s bar as the one place Go to New Room shows, with the guest gate the tombstone line had), W14.1 ([C20] no longer lists a room-upgraded card), W14.10 (the preview pane and its bar stay CR-W14-19's; 3.15's "Join to see messages" becomes [C23]'s line; the summary gate keeps `im.nheko.summary`, served by `GetRoomSummaryUnstable`, which DESIGN 4.4 adds to the A99 repair's W12.2 part), W14.11 (`guestHasNoJumpToDateItem` in its row), W14.13 (the suspended and locked states, CR-W14-25's clearing rule, the contact labels they share; the suspended wait's sentence is W14.5's) and W14.15 (`everyMenuItemIsReachableAndEnabled` reaches Jump to Date…) | No frozen API changed; design only (DESIGN.md 1.5, C6, C8, C11, C12, C23, 3.8.2, 3.8.3, 3.8.5, new 3.8.6, 3.10, 3.12, 3.14, 3.29, 4.3, 4.4 and 4.5; PLAN W14.5; MAP 8, 10, 11, 12, 14.1; ES 1.5.4). W14.5's transcript gains, each with the server or room fact that gates it and checks on both sides: Not Delivered rows for a send whose retries gave up (`failed(.noAnswer)`), `M_USER_LIMIT_EXCEEDED` (Learn More only for an `http(s)` `info_uri`, the `can_upgrade` line) and `M_RESOURCE_LIMIT_EXCEEDED` (Contact Administrator… only for a `mailto:` or `https:` `admin_contact`), and a never-red wait for a send refused with `M_USER_SUSPENDED`, resent by the W0.4 repair's retry of the parked intent and cleared by CR-W14-25's rule (no row for a locked account, whose transcript W14.13 hides); W14.13's contact labels; Try Again and Delete Message bound to `RoomActions.retryOutgoing` and `discardOutgoing`; an unsent message's menu keeps Copy Link, Forward… and Pin disabled only while the row will send by itself and drops them on `blocked` and `failed` rows; focus failures for 404, 403, transient and store failures shown as a window-modal alert over the rows that were showing, with Try Again where the failure is temporary, and permalinks to an edit resolved to the original; Conversation > Jump to Date… ⇧⌘T (a row of W14.3's gated items, W14.5's responder) with its date sheet over `TimelineModel.focus(at:direction:)` and the stable `timestamp_to_event`, shown only when the server advertises v1.6 and the account is not a guest (`org.matrix.msc3030` alone does not count, since Fabric has no unstable request); the room intro inside W14.10's preview pane, whose bar, join rules, version features and gates stay 3.15's (CR-W14-19), with one line under it that follows the bar ("Ask to join to see messages" only where the bar offers Ask to Join; 3.15's "Join to see messages" as its Join case); media captions (a captioned image stands outside photo stacks), custom emotes and inline `mxc` images, animated images and stickers under `AnimationPolicy` (frozen with no control while the window or app is inactive or the cell is hidden; a play circle, Return on the selected message and a "Play" VoiceOver action only when the system's Auto-play animated images setting is off or Reduce Motion is on; the `animated` thumbnail from v1.11, the original below it; ES 1.5.4's autoplay setting becomes that system setting), sticker bodies, the location card's coordinates and Open in Maps; mentions of you as an accent pill or an "@" mark (2026-10-22 decision q6; `m.mentions.room` counts only from a sender with the `notifications.room` power, never on own messages), the mark and the spoken "mentions you" only for messages the push rules highlighted, which are the Mentions list's highlight records (answer 17), and a pill of you that nothing highlighted keeping the accent pill alone; readers from other people's and threaded receipts; the typing bubble's `m.typing` source; one system line per cell of the `m.room.member` transition table (previous membership from `prev_content`, else `leave`; reasons, knock outcomes, no line for no change; removals, bans and lines with reasons never folded into runs), silenced calls and calls meant for someone else (`RingDecision`'s `publicRoom`, `silentByRules`, `notForMe`; lines with no action, [D26] keeping 3.29's rows, which W14.3's `callItemsAreOfferedOnlyWhereACallCanBePlaced` checks for these calls), server ACL changes, third-party invites, policy server removal, the tombstone as a line with no button (the [C14] bar alone carries Go to New Room) and the predecessor with Go to Earlier Room (its join failing inline, removed only by `403 M_FORBIDDEN` and kept with the suspension, user-limit and resource-limit wording; a guest gated by the old room's `m.room.guest_access` read from room state; its focus failing as [S8.6]'s alert), the bound third-party invite's own line in place of the leave → invite line, history shared on invite; authenticity popover sentences, the red bridge shield and collapsed messages from unverified devices with Show Message (q5); the verification request card's prompt deadline, its end when Alice cancels or the user's other device sends `ready` or a cancel (`end_to_end_encryption.md` 597 to 604), its past-tense outcome lines, and Ignore (`m.user`, then "You ignored Alice's request to verify") for a request with no supported method. W14.5 depends on the audit repairs DESIGN 4.4's W14.5 entry lists. | The spec audit of 2026-10-22 found these user-facing capabilities with no surface in the wave 14 design (findings mod-instant_messaging#0, #1, #5, #9, cs-account-capabilities#1, mod-event_context#0, mod-event_replacements#1, mod-voip_events#5, cs-rooms-userdata#5, #7, mod-image_packs#1, changelog-recent#11, #13, mod-room_upgrades#1, #2, #3, cs-filtering-events-sync#1, mod-server_acls#1, mod-third_party_invites#1, mod-policy_servers#1, mod-stickers#1, #2, e2ee-key-sharing#4, mod-receipts#4, mod-typing_notifications#0, cs-standards-discovery#5, #6, cs-events-send-redact-relate#2, e2ee-verification#3); owner decision 15 requires every added control to name its gating fact and be absent when unsupported. |
| CR-W14-27 | W14.9 | Design only; no frozen API, store schema or BB shape changed. DESIGN 3.24.1 to 3.24.8 (with rows in 1.3, 1.4, 1.5, 2.8, 3.14, 3.30, 4.3, 4.4 and 4.5), MAP §14.4 and §24, PLAN's W14.9 row (now opus), ES 1.4.7 and the ES 3.1 rows of `account_deactivation`, `administrative_contact`, `device_management`, `openid`, `password_management` and `pusher`: Settings > Accounts gets Mail's three tabs, the same for a guest with fewer rows. Account Information: the own profile name, photo (with a crop sheet and the `m.upload.size` limit) and `m.tz` (gated by `m.profile_fields`, or `m.set_displayname` and `m.set_avatar_url` below v1.16; removal from v1.16), the status message and the presence help text, email and phone with a code page whenever `requestToken` returns `submit_url` and a link page otherwise (`m.3pid_changes`), a find-me checkbox on each address row through the identity server's own validation session before `bind3PID` (drawn unless the identity server is None or `m.3pid_changes` is disabled, since bind and unbind are Admin Contact Information endpoints; opening the pane never registers or asks for terms, and an unknown state shows mixed), Change Password… with the current password first and the spec's SHOULD complexity line (`m.change_password`), on OAuth an Account row with Manage Account…, and W14.13's Sign Out of All Devices… and Deactivate Account… under Sign Out… as W14.13's 3.30 has them (native on legacy servers; on OAuth no Sign Out of All Devices…, and Deactivate Account… a link only when `org.matrix.account_deactivate` is listed, otherwise absent, with Manage Account…'s one help sentence naming deactivation). Devices: rename with the public-name advice, OAuth deep links by the first listed of `org.matrix.device_delete`, `device_view` and `devices_list` and never a deletion request, and slots for W14.11's Get Sign-In Code… (legacy servers with `m.get_login_token`) and old session data. Server Settings: the identity server row with its Other… sheet (OpenID registration), and the question, terms and unhashed-lookup sheets shared with W14.10 (`m.identity_server`, `m.accepted_terms`). Notifications: an Other apps row only when pushers exist, removal with `kind: null`; Privacy & Security: the Blocked People table, slots for W14.11's This Mac, Recovery, Key Backup and Message keys rows, and "Send message keys to:" (W14.8's names, default `crossSignedOnly` first); one guest rule in every pane: rows a guest cannot use are absent under one line per pane; the receipts box sends `m.read.private` from v1.4; a Settings operation refused by `M_USER_SUSPENDED` or `M_USER_LOCKED` ends in one alert that can open W14.13's support sheet. Every added row is drawn only where the server's facts and the account's access allow it and disabled only for a temporary state (owner decision 15); DESIGN 4.4 records the hand-offs to W14.8, W14.10, W14.11 and W14.13. W14.9's acceptance checks name each side, against tuwunel, the spec-minimum proxy profile and rewritten `/versions`, `/capabilities`, `/media/config` and `auth_metadata` answers. | The spec v1.19 audit of 2026-10-22 found these user-facing capabilities with no surface in the wave 14 design; the product decisions of 2026-10-22 settle the identity server, the time zone and the key sharing default. |
| CR-W14-16 | W14.14, W7.2 | No frozen API changed (design addition; FabricNotify, FabricPlatform and FabricAppRole are not frozen targets). DESIGN 3.27 gains the message content table, which changes only the body: a notification for a message EI marks `otherUsersDevice(owner)` keeps the claimed sender as title or subtitle and leads its body with the warning "Unconfirmed sender, via Telegram Bridge" (string key `notificationUnconfirmedSenderVia`), above the preview at privacy `full` and alone at `senderOnly`; the line holds at most 46 visible characters in the base language (grapheme clusters without the FSI and PDI marks), so the session owner's name in it is at most 22: DC's label when it is such a display name, not ambiguous in the room, holding no default-ignorable code point and neither equal to nor containing the claimed sender's display name once both are reduced to a comparison form (NFKC, transliterated to Latin, folded for case, diacritics and width, whitespace collapsed), otherwise the owner's user ID, cut only in its localpart and never in its server name. One marked `notCrossSigned` says "Alice sent a message from an unverified device" (`notificationFromUnverifiedDevice`) with no preview of any kind (text, emote, file name, poll question, media kind) in the body, the intent's `content` or the presented row; `hidden` keeps PN 1.7.10's row, and on the communication branch no intent is donated at `hidden` (at `senderOnly` the intent's `content` holds no preview), so the system never shows a sender name or avatar the privacy level hides; the seven other authenticity values keep PN 1.7.10's body, `identitylessDevice` by EI 1.23's split; on the communication branch the `INPerson` stays the claimed sender; a thread notification's Reply still answers in the thread (PN 1.8.7). A placeholder decrypted later takes its row in its silent update; a posted notification keeps its row when the authenticity changes later. Repairs of FabricNotify that W14.14 depends on, which must be scheduled rows before it (the finished W7.2 does not satisfy them): (1) audit item A54, extended with owner decision 16 answer 5: PN 1.7.10's `NotificationText.message` carries the authenticity exception and the session owner's `SenderLabel` and user ID from `NotificationContentBuilder`, and for `notCrossSigned` no preview, so nothing withheld is stored in the presented row; (2) a new audit item: a stored, bounded history of highlight and notify decisions for the Mentions list (owner decision 16, answer 17), kept apart from `notify_presented`, whose terminal rows `notify.prune` removes after 10,000 decisions (PN 1.7.1), so the list does not lose a mention when its notification is pruned. DESIGN 3.28: the Dock menu keeps its "Mentions" section header and ends the section, above the separator, with "Show All Mentions", which brings the main window forward and calls W14.4's Mentions route (the entry point that sets the scope to Messages and chooses Mentions with Unread, People and Tags off); with several accounts the conversation items carry their account as subtitle and "Show All Mentions" is a submenu of the accounts, each switching the window to its account first; the section and list read only highlight records (the owner's ruling of 2026-10-22 on answer 17); an account's entry is disabled while its store cannot be read, and the section is absent with no account signed in. W14.4 tests the route without the Dock; W14.14's `dockShowAllMentionsOpensTheMentionsList` exercises it through the Dock. DESIGN 1.5 gains two trace rows; surface-map 14.1, 27 and 28 follow; PLAN and DESIGN 4.3 row W14.14 gain W14.4 and these repairs as dependencies and seven acceptance checks. Neither addition is gated by a server or room fact (owner decision 15: received content and local records). | Spec `end_to_end_encryption.md` lines 81 to 91 make the warning a MUST for accepted bridged messages, and notifications posted them under the claimed sender with no warning; owner decision 16, answers 5 and 17, assigns the unverified-device notification text and the Dock route to the Mentions list. |
| CR-W2-11 | W2.1, W3.1 | No frozen API changed (FabricAPI and FabricNet are not frozen targets). (1) Every `POST` and `PUT` the spec gives no `requestBody` sends the empty JSON object `{}` with `Content-Type: application/json` (`forgetRoom`, `createContent`; client-server-api/_index.md:31-43); only `logout` and `logout_all` stay bodiless, and the uploads keep their file bodies. `scripts/gen-endpoints.rb` holds the exceptions per API in `BODYLESS_WRITES` (an `identity` row, `logout`, for identity-service-api.md:41-45) and the rule in `EmptyObjectBody.required?`. FabricAPI gains `RequestBodyKind` (`none`, `json`, `form`, `file`), `RequestBody.kind` and the generated `EndpointCatalog.bodyKind(of:)`, so a test checks the rule over every operation. (2) `getVersions` is `AuthRequirement.optionalToken`, as its `security` says (the `none` override is gone): an account-scoped `ServerFactsJob` refresh carries a member's bearer token (a guest's refresh sends none, since `getVersions` is not on `guest_access.md`'s list), a locked Keychain sends it without one at once, and discovery's anonymous scope sends none. ES 1.2.1 (`RequestBody`, `AuthRequirement`), 1.2.5 and 1.2.7 updated. | Both bodiless writes went out with no body, against the spec's rule; `/versions` was always anonymous, so a server that enables features for some users only (versions.yaml:37-40, changed in v1.10) answered the post-login refresh with the features of everyone. |

---

## 11. Backbone acceptance tests

Each test names its counterparts; Fabric is never tested only against itself.
Owners implement them in the listed targets.

| # | Test | Target | Counterparts | Asserts |
|---|------|--------|--------------|---------|
| BB-A1 | `staleWriterIsFencedAfterGenerationBump` | FabricStoreTests | two OS processes on one store | The stale process's transaction rolls back with `fenced`; no row from it exists. |
| BB-A2 | `stoppedOwnerKeepsOwnershipWhileOtherProcessWaits` | FabricSystemTests | 2 × FabricHost, tuwunel, nio | SIGSTOP the owner 2 min: no acquisition, no writes; SIGCONT: the owner commits normally. SIGKILL: the other acquires within 1 s with generation + 1. Clock jumps ± 2 h change nothing. |
| BB-A3 | `replacedLockFileStillFencesStaleOwner` | FabricSystemTests | 2 × FabricHost | Unlink and recreate `owner.lock` while held: the second process's first commit bumps the generation; the first's next commit is fenced. |
| BB-A4 | `syncBatchIsAtomicAtEveryCrashPoint` | FabricSystemTests | tuwunel, nio (Megolm sessions via vodozemac) | Kill at each crash point (`afterParse`, `afterToDevice(k)`, `afterSegment(k)`, `afterStatePart(k)`, `beforeCommit`, `afterCommitBeforePublish`), two iterations per point in the system suite (`CrashAtomicitySystemTests`) and 200 in the long suite's soak (`CrashAtomicityLongTests`, CR-W10-8): every point kills a host, every message decrypts exactly once and is presented once; every room a state-part round joined (one per round at `afterStatePart(k)`: 2 in the system suite, 200 in the soak) is read back and holds its join's 20-event timeline and every member of its state parts, the account joined (CR-W10-11); stored token equals the last committed `next_batch`: a host killed at a point reached before its batch's final unit (`afterParse`, `afterToDevice(k)`, `afterStatePart(k)`, `beforeCommit`) leaves the token its last `/sync` was requested from (CR-W10-11). |
| BB-A5 | `toDeviceAcknowledgedOnlyAfterPowerSafeCommit` | FabricIntegrationTests | tuwunel, fault proxy | The proxy observes that the request carrying the next `since` starts after the commit that wrote the to-device effects, and the store's write connection reports `fullfsync=1` (store probe: weaker oracle). |
| BB-A6 | `onlyOneSyncRequestInFlightAcrossHandovers` | FabricSystemTests | 2 × FabricHost, tuwunel, nio, fault proxy | 50 handovers (quit, launch, kill) while nio sends a key and a message every 500 ms: concurrent `/sync` requests carrying `since` per access token never exceed 1; zero undecryptable; every message delivered once. |
| BB-A7 | `newOwnerDecryptsWithoutRestartAfterHandover` | FabricSystemTests | 2 × FabricHost, tuwunel, nio | Agent receives a new Olm session; ownership moves to the app; nio sends the next Olm message; the app decrypts; 100 random handover timings. |
| BB-A8 | `catchUpProducesOneUIApplicationPerFrame` | FabricIntegrationTests | tuwunel, nio | 300 rooms updated offline; reconnect; one coalesced application per frame; no main-thread interval over 50 ms. |
| BB-A9 | `incrementalProjectionsEqualRebuild` | every integration scenario | tuwunel, nio | After each scenario, rebuilding every projection from primary data equals the stored rows. |
| BB-A10 | `storageFailuresNeverDeleteData` | FabricSystemTests | tuwunel, 64 MB disk image | Fill the disk during traffic: sync pauses, health shows `diskFull`, store and keys byte-identical, resume after freeing space without loss or duplicates. Inject `corrupt`, `schemaTooNew`, key unavailable: store files and key unchanged. |
| BB-A11 | `commandsSurviveKillBeforeImport` | FabricSystemTests | tuwunel, nio | Submit 3 sends while the agent owns; kill the app before import; launch: all 3 delivered once, in order, with their original transaction IDs. |
| BB-A12 | `ciphertextCommittedBeforeRelease` | FabricInteropTests | tuwunel, nio, vodozemac | Kill after the ratchet advance commits and before the PUT; restart: identical ciphertext and txn ID resent; nio decrypts; no duplicate (session, index). |
| BB-A13 | `poisonItemsDoNotBlockBatchOrRoom` | FabricIntegrationTests | tuwunel, fault proxy | Inject a 300-byte user ID, an event without `type`, a lone surrogate, power levels `users: "nope"`, an unknown join rule: all other events commit, the room renders, the position advances; the spec-minimum profile passes the suite. |
| BB-A14 | `failingRoomIsQuarantinedAndRepaired` | FabricIntegrationTests | tuwunel, nio | A test hook throws in one room's ingest of a batch carrying a nio mention after the user read up to the previous event on a second nio-driven device: other rooms commit; the room's live end is sealed behind a `quarantined` gap; the next non-limited batch is appended after that gap, never contiguously; the gap fill places the quarantined events before the newer ones in `/messages` order, the mention is notified once and the events read elsewhere are not; a variant whose gap fill runs before any later batch for the room places every event of the quarantined batch (limited and not limited), and a variant whose quarantined delta itself carries the second device's `m.read` notifies none of the events it covers (attacks R3-INTEGRITY-01, R3-INTEGRITY-03); with the hook left armed for every batch the room keeps exactly one `quarantine` row, and `quarantine_item` rows (one per key) exist only when the hook also throws while the residue is applied; after the hook is removed the repair intent restores the room's state to equal `/state` and deletes its quarantine rows, and the room's timeline equals `/messages` once its gaps are filled (repair never touches the timeline, DC 6.9). |
| BB-A15 | `sendResumesWithSameTransactionId` | FabricIntegrationTests | tuwunel, fault proxy | Proxy forwards the `/send` and drops the response; retry after restart produces exactly one event. |
| BB-A16 | `rateLimitPausesOperationAndHonoursRetryAfter` | FabricIntegrationTests | tuwunel (media limiter), fault proxy (HTML 429) | No request of the paused operation before `Retry-After`; other operations, including other operations of the same rate class, continue; idle 10 minutes shows only long polls. |
| BB-A17 | `secretsAndUserTextNeverReachLogs` | FabricSystemTests + `scripts/check-unloggable.sh` | tuwunel, nio | 7.6 audit run finds no secret or marker body; the control canary is found; every wrapper fails to compile in a logger; a 5,000-event undecryptable backlog writes at most 20 persisted (`notice` or above) lines (7.1). |
| BB-A18 | `requestsAreLocaleIndependent` | FabricInteropTests | tuwunel, nio, fault proxy | Under `tr_TR`, `ar_EG`, `fa_IR` every request is byte-identical to the `en_US_POSIX` run. |
| BB-A19 | `createRoomOutcomeUnknownIsVerifiedBeforeRetry` | FabricIntegrationTests | tuwunel, fault proxy | The `createRoom` response is dropped; Fabric finds the room by its idempotency key and creates no second room. |
| BB-A20 | `manifestRejectsLayeringAndAgentClosureViolations` | `scripts/lint.sh` | SwiftPM | Scratch copies of the manifest with an upward edge, with FabricUI added to the `FabricAgentRole` library's dependencies, and with a third dependency on the `Fabric` executable each fail evaluation (F11); a `main.swift` that differs from the dispatch template of 1.4.1 by one statement fails L15. |
| BB-A21 | `supervisorRestartsStalledSyncAndReportsIt` | FabricSystemTests | tuwunel, nio, fault proxy | The proxy black-holes the long poll for 10 minutes of stall time, then returns 500, HTML 429 and malformed JSON: the loop restarts after twice the deadline, health shows the stall, and nio's next message arrives within two polls after the fault clears. A restarted loop's requests are `timeout = 0`, computed requests whose first-byte waiting PN 1.10.2 excludes for up to 30 minutes, so the system variant advances 41 minutes of awake time (CR-W11-11). |
| BB-A22 | `largeCatchUpIsAppliedInBoundedSegmentsAndResumesAfterKill` | FabricSystemTests | tuwunel, nio, fault proxy | 1,500 rooms × 20 events and 3,000 to-device keys queued while the host is stopped, plus a join (by a nio-driven second device of the user) whose response the proxy inflates to 40,000 member events and a bootstrap chunk inflated to five 5,000-member encrypted rooms (synthetic members: a weaker oracle for server behaviour, exact for Fabric's bounds); the proxy reorders the body so `rooms` precedes `to_device` and `account_data`, and the batch carries a push-rule change that mutes one room. On resume in the agent role: every transaction is under 200 ms, the agent's footprint stays under 40 MB, the muted room's events are evaluated under the new rule and the keys of the same response decrypt before their rooms are applied, a kill after segment k of n and between two state parts re-applies without duplicate decryption, placement or presentation, the position advances only with the final segment, and an app launch during the 40,000-member join reaches `owning` within the conditional 9.1 budget: 300 ms when the join's response has received no byte yet (the agent cancels it at the yield and the app requests it itself), otherwise that response's completion plus 300 ms. |
| BB-A23 | `echoAndPosterStayFastUnderParallelDiskLoad` | FabricBench | three `dd` writers (X2 load) | Submit to echo p95 16 ms; no reconciler add waits for a commit, and a reconciler pass with 20 adds stays within its PN 1.15 budget (only its record commit may take the loaded power-safe cost); account-store, inbox and registry writer connections report `synchronous=FULL`, `fullfsync=1`, `checkpoint_fullfsync=1`; agent and UI connections `synchronous=NORMAL`, `fullfsync=0`, `checkpoint_fullfsync=1` (store probe: weaker oracle). |
| BB-A24 | `flowingResponseIsNeverCutByFabric` | FabricIntegrationTests | tuwunel, fault proxy | Skeleton delayed 90 s to first byte then 5 MB at 20 KB/s: no request cancelled or restarted by Fabric; the store reaches `initialized`; the watchdog reports progress, not a stall. |
| BB-A25 | `reimportAfterSucceededIntentCreatesNothing` | FabricSystemTests | tuwunel, fault proxy | Inbox delete fails after import; the send and a `createRoom` succeed and their intents are deleted; kill; relaunch: no second event, no second room, no stuck echo. |
| BB-A26 | `parkedAccountSecurityHeadNeverBlocksOutboundCrypto` | FabricSystemTests | tuwunel, nio | `account.deleteDevices` parked on UIA, quit, agent acquires after a reboot-simulated boot-session change: the identity gate confirms, an encrypted reply and an OTK upload complete; registration of a `.mayPark` kind on an automatic lane fails (L13). |
| BB-A27 | `sharedDocumentRetryNeverClobbersForeignEdit` | FabricIntegrationTests | tuwunel, nio, fault proxy | Drop the `m.direct` PUT response, edit the document from nio, restore after a kill: both entries survive; same for power levels and server ACL. |
| BB-A28 | `agentRoleOfTheSharedBinaryCreatesNoAppOnlyState` | FabricSystemTests (bundle variant in `gui`) | tuwunel, nio | The built `Fabric` executable started with `--fabric-role=agent` (launched through launchd from the rendered plist in the bundle variant) owns an account for 10 minutes of nio traffic: its physical footprint stays within the 9.1 agent budget; `heap` reports no instance of a class from WebRTC (`RTC*`), AVFoundation, AVKit, QuickLookUI, SwiftUI hosting or `NSWindow`/`NSView`; no thread carries a WebRTC, media or Core Animation render name; started with `--role agent`, `--fabric-role agent` or `--fabric-role=Agent` it exits with `EX_USAGE`, logs one `fault` and starts no UI (1.4.1). |
| BB-A29 | `tornCrashSafeFilesAreRecreatedWithoutStoppingDelivery` | FabricSystemTests | tuwunel, nio, store damage | Byte flips in a closed `agent.sqlite` and `ui.sqlite` (and a WAL restart forced over unflushed pages): each is renamed aside and recreated; notifications continue with no loss and no re-alert of already shown ones (PN 1.8.4); the account store is byte-identical. |
| BB-A30 | `unknownCommandKindWaitsInInboxAndRunsAfterUpdate` | FabricSystemTests | tuwunel, nio | An older-build owner meets an inbox row of a kind it does not know in room R followed by a known send in R and a send in room S: the S send goes out, the R rows stay in the inbox in order with no tombstone; a newer-build owner imports and sends both R rows in order; an old-build agent's reply is accepted by the inbox and sent once by the new owner. Intent variant: a send intent whose `payload_version` the older build does not know is neither run nor written by it (its attempt count unchanged, its lane waiting) and is sent once by the newer owner (attack R3-INTEGRITY-10). |
| BB-A31 | `editAfterFrozenBytesBecomesReplacement` | FabricIntegrationTests | tuwunel, nio, fault proxy | The proxy forwards a send and drops the response; ownership moves; the user edits the item: the server holds the original once and an `m.replace` with the edit, nio shows the edited text; an item edited while waiting offline is sent once with the edited text and no `m.replace`. |
| BB-A32 | `roleDispatchSelectsOnlyByTheCanonicalArgument` | FabricCoreTests (unit) and `scripts/lint.sh` | `Packaging/agent.plist.template` | `LaunchRole.parse` returns `.agent` for the `ProgramArguments` array read from the checked-in plist template; `.app` for `[path]` and for `[path, "-NSDocumentRevisionsDebugMode", "YES"]`; and throws for `--role agent`, `--fabric-role agent` (two elements), `--fabric-role=Agent`, `--fabric-role=app`, a bare `agent`, and a repeated `--fabric-role=agent` (1.4.1; attacks R3-INTEGRITY-05, R3-NOTIFICATIONS-02). |
| BB-A33 | `yieldCancelsRequestWithoutBytesAndFinishesFlowingResponse` | FabricSystemTests | 2 × FabricHost, tuwunel, fault proxy | Agent owns; (a) the proxy black-holes its long poll and, in a second run, delays a `timeout=0` response's first byte by 90 s: an app launch makes the agent cancel the request at once and the app owns within 300 ms; (b) the proxy throttles a flowing 5 MB response: the agent finishes it, the app owns within the response's completion plus 300 ms, and the server is asked for that `since` once (3.3; attacks R3-PERFORMANCE-01, R3-PERFORMANCE-10). |

Weaker oracles: where no counterpart can observe a backbone property directly
(the `fullfsync` flag on a commit, the absence of a main-thread stall), the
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
| CR-W6-1 | W6.2 | EI 1.19: `retiring` is no longer the only state `encrypt` checks. `encrypt` (`MegolmEncryptStep` through `PreparedSessionCheck`) also observes, in its own transaction, the triggers no other transaction marks: the period on the homeserver clock, the `shared_history` boundary, and a deleted or newly excluded device that may hold the key. When one holds it marks the row `retiring` there and throws `sessionReplaced`, so the retiring mark stays the single state that makes a session unusable. With the homeserver time unknown it throws `sessionReplaced` without marking. The doc comments of `EncryptionService.encrypt` and `EncryptFailure.sessionReplaced` say so; no API shape changed. | A send held between `prepareShares` and `encrypt` would otherwise encrypt with the old session after time passed, a `/keys/query` deleted or excluded a device, or DC changed the history visibility, handing the message to a deleted or excluded device or putting it in a `shared_history` session. |
| CR-W6-4 | W3.1, W6.1, W5.2 | `TimeSource.continuousNow` reads the injected continuous clock as a `ContinuousClock.Instant` (`ContinuousInstantClock` for clocks that state their readings, `ContinuousReading` anchoring any other clock once); `CoordinatorConfiguration.receipts` (the process's clocks; the existing initialiser uses `time`) stamps `Received.receivedAt`; `CommitContextSource` supplies only the attention facts at an instant the engine reads from `SyncEngineParts.time`; `PageExchange`, `ContextLoader`, `ThreadLoader`, `SpaceHierarchyCache` and `EventLoader` take `time: TimeSource` (`EventLoader`'s and `PaginationController`'s `now` closures are gone); `AttentionSource(idle:time:)`; `TimeSourceInstantClock` adapts a `TimeSource` to the receipt gate's `InstantClock`. The runtime's own job contexts (acquisition, ledger deadlines, reconciler, token refresher, verification deadlines) read the same clock. Commits that write only bookkeeping run no projection, so nothing can observe their `now` from a commit: `SpaceHierarchyCache.pageContext(receivedAt:)` and `trimContext()` and `TokenRefresher.commitContext(_:)` (package, not frozen) build those contexts and the tests check them directly; ledger deadline (fired and resumed rings), reconciler, continuity-loss, joined-room reconciliation and bootstrap commits change inputs and are checked through a projection that reads `txn.context.now` and `txn.origin`. Failed page requests, gap resets and thread gap fills are checked the same way; the work contexts (`AttentionSource.workContexts`, which stamp every intent, deferred-job and command-import transaction) and the owner's plain context (`OwnerParts.plainContext`, acquisition and migrations) are checked directly; the verification deadline timer's commit is checked through a projection over `trust`. `IdleAuditPacing(idle:time:)` (DC 4.1's hourly audit pacing, package, not frozen) takes the process's `TimeSource` instead of a defaulted `now` closure over `ContinuousClock.now`, and `OwnerAssembly` passes the lease's. | Arrival classification, the 120 s rules and ring timing read instants that came from `ContinuousClock.now`, so a host's or a test's clock could not drive them (W11.6 had to wait out real 130 s outages). |
| CR-W10-1 | W10.2 | `SessionPresentation` (ES 1.4.2's sketch, not a frozen BB API) gains `retired(RetirementReason)` (EI retired the store for a reason other than revocation; `retired(.deviceRevoked)` still renders `deviceRevoked`), `signingIn(CreationStep)` (login is still creating the store) and `unsupportedStage` (a newer build wrote the stage). ES 1.4.2 updated. | Every `AccountStage` needs a rendering; the sketch left three stages without one. |
| CR-W10-2 | W10.2 | `Destination.room` carries FabricAPI's `RoomOrAlias`; `Destination.event` keeps its `RoomId`. Link parsing returns `LinkResolution` (`destination`, `aliasedEvent(AccountKey, RoomAlias, EventId, via:)`, `external`, `unsupported`); a permalink to an event in a room named by alias is `aliasedEvent`. ES 1.8.2 updated. | An alias must be resolved by a server query before its event can open, and `Destination.event` cannot hold an alias. |
| CR-W10-3 | W10.3, W0.4, W9.1 | `FabricWork` (frozen W0.4) gains two package APIs that no production composition calls: `IntentKindRegistry.redeclaring(_:versions:) throws(RegistryVariantError)` (a copy in which one registered kind declares another payload-version range: rows are written at the new current version, every version is decoded with the kind's own decoder) and `CommandHandlerRegistry.aliasing(_:as:) throws(RegistryVariantError)` (an existing handler also registered under an extra command kind). New `RegistryVariantError`: `intentKindNotRegistered`, `invalidPayloadVersions`, `commandKindNotRegistered`, `commandKindTaken`. `FabricRuntime` gains `RegistrationRelease` (`current`, `next`); `RuntimeEnvironment` gains the defaulted init parameter `registrations: RegistrationRelease = .current`, `AccountContext` carries it, `OwnerAssembly` applies it to its kinds and handlers, and `CompositionFailure` gains `release(RegistryVariantError)`. `next` imports the command kind `fabric.next.sendRoomEvent` as `sync.sendRoomEvent` and writes `sync.sendRoomEvent` intents one payload version later. Only `FabricHost` selects it, with `--registrations current\|next`. Known limit (in the `RegistrationRelease` doc comment): `IntentRecords.payload(of:as:)` reads a kind's static declaration, so media sends of a `next` build are invisible to the staged-media sweep. | BB-A30 needs a newer and an older build on one root with one executable. |
| CR-W10-4 | W10.3, W0.5 | Test harness (not a product API): `Tests/Peers/proxy/fault_proxy.py` counts `bytes_out` as streamed body bytes are handed to the connection, so it is no longer the whole payload when the client hangs up; `jsonrewrite.py` and `JSONRewrite` (`ProxyRule`) gain the document-level operation `keys_first`, which moves the named top-level keys to the front of the document. | Findings on the W10.3 bench cases named the proxy: a hung-up stream must report what was sent, and a sync response with `rooms` first exposes a cursor that has to bound its working set. |
| CR-W10-5 | W10.3, W11.1, W12.1 | FabricRuntime (not a frozen target): `AccountRuntime.leaseScoped(_:build:) -> LeaseScoped<Value>` (`current(Value)`, `leaseEnded`) attaches one value per type to the lease, built at the lease's first call and dropped when `run()` begins the teardown (`LeaseAttachments`); later calls answer `leaseEnded`. `FabricHost`'s `paginate` line (`HostPagination`) and the app's `LeasePagination` keep the lease's `PaginationController` there instead of in an actor of their own; `HostPaginations` is gone and `HostController` has no `paginations` member. PN 1.3.5, PN 4.4's `paginate` row and DC 7.4 updated. | The host kept each account's controller, which holds the owner's writer, feed and custody, until a later `paginate` line saw a new lease, so after a handover the agent's census reported the ended lease's `writer`, `changeFeed`, `custodyMirror` and `gateCustody` alive (PN 1.15, MP14); the app's actor had the same shape. |
| CR-W12-1 | W12.2 | The `sync.roomAdmin` payload (`RoomAdminPayload`, package-internal JSON, not a frozen API shape) gains an optional `"upgrader": "other"` member for an upgrade whose replacement came from another user's tombstone; payloads without it decode as before, and `upgrader` with no replacement is refused. The upgrade read-back uses `GetRoomStateWithKey` with `format=event` so the tombstone's sender can be compared with the user. | An upgrade intent that finds a tombstone sent by someone else must end without waiting for a join of the replacement that never comes, so the stored payload has to remember whose tombstone it was. |
| CR-W12-2 | W12.1, W0.3 | `AccountStoreFile` (FabricStore, DC 2.6) gains `create(_:identity:modules:creator:build:) throws(StoreFailure)`, which creates the store with a store ID chosen by the caller; the existing `create(_:modules:creator:build:) -> StoreID` draws a random ID and calls it. The app role's `AppStoreCreation` (FabricAppRole) is the production `AccountStoreCreating`: it creates the store with the ID the sealing item already names, writes `identity_binding` in one fenced transaction, lets EI's custody check publish the key, then writes the Olm account with its first key upload queued, the sealed `credentials` and the bootstrap checklist in a second one. | Login creates the sealing item before the store exists (EI 1.9, C29: key before database) and the item embeds the store ID, so the store must carry that ID; there was no production store step at all, so the bundled app could not sign in. |
| CR-W13-2 | W13.2, W15.1 to W15.3, every package | PLAN gains wave 15, test strength (W15.1 trace table and in-house breakage runner, W15.2 capability tests through the production composition, W15.3 strengthening per package), after wave 14; W13.2 now depends on W15.3 and runs last. PLAN section 0's Tests rule adds capability tests through the production composition root, breakage proof for every test, and that line coverage is no measure of test strength. | The coverage audit of 2026-10-10 found 53 gaps no test had caught (features built but never wired, or never built); the owner requires that such gaps fail tests (owner decisions 11 and 12). |
| CR-W12-3 | W12.1, W0.1 | BB 1.1 and the `Package.swift` node row for `FabricAppRole` (level 10): direct dependencies grow by `FabricSearch` (level 5) and `FabricProtocol` (level 2). Both sit below level 10 and `FabricAppRole` is outside the agent closure, so G1 to G4 and G8 still hold. BB 1.1 updated. BB-A20's fixture in `ManifestTests` quotes the row and follows it. | The composition root builds the window's search (`SearchSession`, DC 14.5) and the quick switcher's room directory (`DirectorySearch`, DC 14.6), and reads room state values (history visibility, join rules, call signals) whose types are FabricProtocol's. |
| CR-W12-4 | W12.1, W0.1 | The app role composes every menu command of ES 1.8.8 (ES 1.8.8 "Composition of the commands" added). `scripts/read-evidence-allowlist.txt` gains `Sources/FabricAppRole/Window/RoomActions.swift`, whose Room › Mark as Read is an explicit UI command building `ReadEvidence(userAction: .markRoomRead)` (PN-D9). The text size of View › Bigger, Smaller and Actual Size is kept in the app's user defaults beside the window's autosaved frames, not in `ui.sqlite` (ES 1.8.14 keeps UI state of accounts only, and a damaged `ui.sqlite` must not reset a display setting). | The window features of W11.2 to W11.5 were built but never composed into the app; composing Mark as Read needs the allowlist entry PN 1.11.3 asks for. |
| CR-W12-5 | W12.1, W0.1 | The app role composes calls (ES 1.6.4 "App-role composition" added): `AccountCalls`, `RoomCallSignals` (the production `CallSignalSender`) and `CallIntake` in FabricAppRole, built on FabricVoIP's existing package API without changing it. `LaunchMilestone` (the suite report of backbone 1.4.1) gains `callPhase(room:phase:)`, and suite bundles honour `FABRIC_SUITE_CALL=<room ID>`, which places a voice call once the room is one to one (ES-S5). `scripts/reveal-allowlist.txt` gains `Sources/FabricAppRole/Calls/RoomCallSignals.swift`, the one file that reveals a call signal (`OutgoingCallSignal.revealForSending()`) into its send's content. | Calls were built (W4.5, W8.1, W11.5) but never composed into the app, so Start Voice Call, Start Video Call, Call Window and a notification's call actions did nothing. |
| CR-W12-6 | W12.1 | The bench bundle runs the `app.*` scenarios of ES-S4 (ES 1.10 "The bundle's app.* scenarios" added): `app.roomSwitchWarm`, `app.roomSwitchCold`, `app.scroll10k`, `app.typing`, `app.sendEcho`, `app.idleCPU` and `app.memory` beside `app.coldLaunch`, measured as described there (ES-B5's load is 50 sends a second in another room; ES-B11 has no receipt or typing stream; ES-B5's signpost clause and ES-B11's Core Animation clause stay in process). `app.mediaScroll` (ES-B14) is refused with its reason until the window composes a media repository. | ES-S4 needs every app row on the bundle; the bench root is offline, so sync-driven load cannot be produced there, and the window does not display media yet. |
| CR-W12-7 | W12.1, W0.1, W11.1, W11.3 | The app role composes media (ES 1.5 "App-role composition of media" added). BB 1.1 and the `FabricAppRole` node row gain the direct dependency `FabricMedia` (level 6, below 10, outside the agent closure, so G1 to G4 and G8 hold; BB-A20's fixture follows the row). FabricUI's `ComposerHost` gains `composer(_:sendAttachments:)` (the composer hands its chips to the host when Return sends) and `GalleryEntry.init(_:)` becomes `package` (a timeline row opens through the same entry as a gallery cell). FabricUI gains `AutomaticDownloadLimit`, taken by `RepositoryMediaInterest`, `GalleryViewController` and `GalleryMediaRequests.thumbnail(of:pixels:automaticLimit:)` with the 1 MiB default of ES 1.5.6. FabricUI gains `RoomAvatarImages` with its repository conformance `RepositoryRoomAvatars`; `RoomListEnvironment` gains `avatars` and `RoomListRowView.configure` takes them, so a room row shows its avatar image (ES 1.8.4). | Media was built (W5.x, W11.3) but never composed: no row or avatar downloaded, no file opened and no attachment could be sent, and ES 1.8.11's media pane needs the limit as a setting. |
| CR-W12-8 | W12.1, W10.1, W7.x, W11.4 | The app role composes Settings, the health banner, the authentication and re-authentication sheets and PN's quit sheet (ES 1.8.11 "Composition in the app role" added); their backends run in the account's owner. `AccountRuntime` (FabricRuntime) gains `exportKeys(_:)`, `importKeys(_:)`, `keyExports`, `keyImports` and `refresher` (`RefresherStanding` becomes `package`). FabricNotify gains `NotificationRulesReading` (the ledger's push-rule reading from a reader snapshot, with `NotificationRuleSummary`). FabricE2EE gains `OwnIdentityKeys` and `StoredOlmAccount.identityKeys`. FabricUI's `DraftStore` conforms to `DraftRestoring`. `InterfaceParts` gains `systemSettings` (`SystemSettingsOpening`), and `WindowPreferences` gains `quitSuppression` and `automaticDownloadLimit` (the app's user defaults). `scripts/consent-allowlist.txt` gains `Sources/FabricAppRole/Settings/LocalPanes.swift` (Clear Media Cache). | Every Settings pane but Advanced was a placeholder and none of FabricUI's settings, security, session, banner, sheet or quit models was built in the bundle; the key transfers and the refresher were reachable only inside the runtime, and the stored push rules only inside the ledger's transaction. |
| CR-W12-9 | W12.1, W10.1 | `AppComposition.activated()`: an activation heard while the composition is launching is kept and given to `ProcessRuntime.activated()` once the runtime started (ES 1.9 step 5). | AppKit activates the app before the process is opened, so the launch's first activation found no runtime and never asked for an undecided notification permission (PN-S13). |
| CR-W12-10 | W12.1, W0.1 | The bench bundle runs ES-B14 `app.mediaScroll` (ES 1.10 updated; `PerfScenarioName` gains `mediaScroll`; the refusal is gone): the media room is scrolled to its oldest row and back and the result carries the footprint before, its lifetime maximum and after, the most media interest held and the rows per screen. The app's footprint (`app.memory` too) is read in-process in the new BB 1.6 island `Sources/FabricAppRole/Launch/OwnFootprintIsland.swift` (lint L2 list in `scripts/lint.sh`), replacing `/usr/bin/footprint`. The `gui` suite's `SeedPlan` seeds the media room with its thumbnails in the account's media cache, for which the `FabricSystemTests` test target gains the dependency `FabricMedia`. | The window now composes media, so ES-S4's ES-B14 row can run; the offline bench root needs the thumbnails in the cache, and inspecting the app with a tool from outside may ask the owner for permission on a hardened bundle. |
| CR-W12-12 | W12.1, W0.1 | ES 1.8.6 rule 10 "how the room commands are carried out" added; no frozen API changed. `RoomSlashCommands` (FabricAppRole, package, with its `Moderation` and `RoomNickFailure` enums), `RoomPaneController.slashCommand` (the `ComposerHost.composer(_:perform:)` conformance), `MainWindowStatistics.slashCommands`, `MainWindowController.confirmLeave(_:of:)` and the `JoinTarget` enum (internal) and the `AppCopy` strings `joinTargetInvalid`, `alreadyInRoom`, `roomNickNotJoined` and `roomNickUnreadable`. `scripts/reveal-allowlist.txt` gains `Sources/FabricAppRole/Window/RoomSlashCommands.swift`, the one app-role file that takes typed text out of `UserText` (topic, room display name, ban or kick reason) to put it in a command (lint L5; precedent `MessagePasteboard.swift`). | The room slash commands were parsed but nothing carried them out; they run on the room's lane through the menus' and forms' backends, only `/leave` asks, failures are told in a sheet because the composer is already empty, and a carried-out command deletes the room's draft like a recorded send. |
| CR-W0-14 | W0.1, W8.4, W12.1 | Tooling only. `scripts/test.sh` selects the calls suites by `CALLS_SUITES='CallsTests(/|$)'`, anchored like CR-W0-13's long suites: `unit` and `interop` skip it and `calls` filters on it, so `calls` runs the suites whose type name ends in `CallsTests` (`AiortcMediaCallsTests` of FabricCallMediaTests; CR-W8-1's "suite names contain `Calls`" now reads "end in `CallsTests`"). | The bare `Calls` selector matched any test ID holding the word, so `unit` never ran W12.1's C74 and C83 test `firstFrameMakesZeroRequestsAndZeroDecryptCalls`, `twoLogCallsOfTheSameTextCountTwice` or `callsPanePinsTheNextCallsCamera...`, and `calls` ran them and PN's system test `endedOrExpiredCallsNeverRing` a second time. |
| CR-W12-13 | W12.1, W10.2 | ES 1.8.6 rule 10 is back to "a command with a missing or invalid argument stays in the composer with a notice" for `/join`: FabricPresentation's `SlashAction.join` carries the new `JoinTarget` (`alias(RoomAlias)`, `room(RoomId)`; package, not frozen) that `SlashCommandParser` reads, and a target that is neither is `SlashAction.invalidArgument("join")`. CR-W12-12's internal `JoinTarget` of FabricAppRole (with its `invalid` case) and `AppCopy.joinTargetInvalid` are gone. `RoomNickFailure` (FabricAppRole, package) gains `memberEventUnreadable` with `AppCopy.roomNickMemberEventUnreadable`: `/myroomnick` in a room the store shows joined (`RoomFacts.ownMembership`) whose own `m.room.member` event reads as absent (an invalid content, C47) or does not decode says so instead of `notJoined`. | `/join nowhere` emptied the composer, deleted the draft and said in a sheet what the composer could have said in place, against the rule; and a joined user whose stored member event was invalid was told they had not joined. |
| CR-W0-12 | W0.4, W5.2, W7.2 | `IntentKind` (frozen W0.4) gains the defaulted requirement `func startOrder(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> IntentStartOrder` (default `.creation`) and FabricWork gains `IntentStartOrder { case creation; case ranked([IntentID]) }`. The engine reads it in its scheduling snapshot for every registered kind with live intents and, for `.ranked`, puts the kind's live intents in that order within the places they hold in creation order (intents the list leaves out first, in creation order), so a kind never moves ahead of another; reconcile still starts due intents in list order until the slots are full (DC 5.2). DC's `GapFillWorkSource` (FabricSync, not frozen) gains `fillOrder(in:) -> [IntentID]`, implemented by FabricNotify over `notify_gap_work` ordered by `priority`, `origin_commit`, `intent_id`; `NotificationGapFillKind.startOrder(in:)` returns it (DC 7.4, PN 1.7.7). | Gap fills started in creation order: the engine's 4 independent slots went to the oldest fills, so `GapFillThrottle` ordered only the at most 4 it was handed and the two-member rooms of a large catch-up were filled late (PN-S48). |
| CR-W7-9 | W7.3, W7.1, W6.1, W9.1, W0.4 | In-room verification is wired end to end (EI 1.24, DC 6.4 step 5g, 9.5, 12.1). (1) `LaneKey` (frozen W0.4) gains `case verification(RoomId)` with `LaneKind.verification` (`userInteractive`, stored name `"verification"`); the engine counts it among the room lanes and marks its changes at the room, PN's alert demands and DC's `UnsentResponses` read its room. (2) `OutgoingKind` gains code 11 `verification` (no echo row, no preview). (3) `sync.sendRoomEvent` payload version 2: `SendLane.verification(VerificationSend)` (`request(to:)`, `flowEvent(peer:)`; JSON `{"verification": "request" \| "event", "peer": user}`), encrypted with `SendPurpose.verification(peer:)`; the request's recording calls `VerificationService.recordInRoomRequest`. `sync.openDM` payload version 2: `RoomCreationPurpose.verificationRequest(to:content:)` (JSON `{"direct": user, "verificationRequest": content}`), whose settle step queues the request; `CreateRoomKind` and `OpenDMKind` take the registry (`init(device:sender:kinds:)`). Version 1 payloads of both read unchanged. (4) EI's `VerificationRoomTransport.send` gains `to peer: UserId`; DC's `VerificationRoomSends` implements the protocol and the account runtime composes `VerificationService` with it (`UnavailableRoomTransport` stays for EI's own test compositions). (5) `SendContext` and `SyncEngineParts` gain `verification: VerificationService`; `BatchApplier.init` takes it; `DirectRooms.existing` reads a writer's transaction too. (6) CR-W7-8's `BlockedSendRelease` skips verification lanes: their sends share for `SendPurpose.verification`, which no pin blocks, so none of them parks `blockedByPolicy`. (7) `IntentKind` (frozen W0.4) gains the defaulted requirement `func failing(_ payload: Payload, because reason: TerminalReason, in txn: inout WriteTransaction) throws(StoreFailure) -> FailureHandling` (default `.awaitsUser`) and FabricWork gains `FailureHandling { case awaitsUser; case handledByOwner(discarding: [IntentID]) }`: the engine asks it in the transaction that would fail the intent; `.handledByOwner` removes the intent as a cancel does (its `mustSucceedFirst` dependents park) and cancels the named intents that have no frozen bytes, so a failure owned by someone other than the user never blocks its serial lane (C54 otherwise unchanged). `SendRoomEventKind.failing` keeps `.awaitsUser` for the room and call lanes and hands a verification-lane failure to DC's `VerificationLaneFailures`, which deletes the item's row and the rows of the flow's later queued events (discarding their intents) and tells EI. (8) EI: `VerificationInput.sendFailed(TerminalReason)` ends an open flow `done(.failed(.notSent(reason)))` with no effect, and is ignored once the keys are verified; `VerificationFailure.notSent(TerminalReason)` (JSON `{"failure": "notSent", "reason": ...}`); `VerificationService.recordUnsentInRoomRequest(to:room:reason:in:)` records a failed request as a flow already `done(.failed(.notSent))` under a fresh ID. (9) `DirectRooms.existing` takes `presence: DirectRoomPresence` (`.joinedOrInvited` for opening a chat, `.joined` for sending into one); `VerificationRoomSends` asks for `.joined`, so a DM the user is only invited to is never chosen for a request. (10) `SendQueueQuery` ignores outgoing rows of kind `verification`, so verification items never make a room's `send_queue` pending or failed. Known limit: an in-room verification event that decrypts only after its batch (a late key, `e2ee.redecrypt`, a key import) is not handed to EI. | Nothing handed in-room verification events from a batch to EI and the runtime composed `UnavailableRoomTransport`, so a verification with another user was refused and an in-room request never raised PN-S49's alert. A verification event queued behind a message parked on the sharing policy would never go out, though verifying the user is one way to release that message. A request picked a DM the user was only invited to and waited there for the own join forever, and a verification send that failed for good (the user left, the server refused it) stayed as a failed head nobody could see, retry or cancel, blocking every later verification in the room while its flow was never told. |
| CR-W6-5 | W6.1, W0.3, W9.1, W10.3 | `FencedWriter.init(store:lease:profile:registry:sealing:feed:checkpoints:)` opens the writer and its checkpoint connection with an explicit `ConnectionProfile`; the existing initializer keeps the sizes of the lease's role. `RuntimeRole` maps to connection sizes and reader counts by behaviour (`connectionProfile`, `readerCount`): the app, the agent, and `FabricHost` behaving as the agent with the agent's sizes (DC 2.1), the host behaving as the app with the host's. | A lease names the role `host` whichever role the test host behaves as, so the host in the agent role wrote through an 8 MB page cache and read through two 4 MB readers: BB-A22 measured the agent's 40 MB footprint budget on a process with the host's caches (about 10 MB more than the agent's at a large catch-up, BB 9.1). |
| CR-W11-20 | W11.1, W0.7, W10.3, W9.1 | No frozen API changed. The launch-agent plist template carries `EnvironmentVariables = { MallocSpaceEfficient = 1 }`, so the agent role runs in the system allocator's space-efficient mode (PN 1.2.1, 1.15; platform fact F-PN33); `scripts/bundle.sh` fails unless a rendered plist keeps the template's dictionary, as it does for `ProgramArguments` (1.4.1). Every host a system test starts in the agent role (`SystemHost`, BB-A22, PN-S28c) and the `gui` suite's launchd job of the bundled agent (PN-S28b) get the template's dictionary, read from the template itself (`AgentLaunchEnvironment`). | In its default mode, tuned for apps, the allocator keeps memory a process frees for later allocations of the same size, so BB-A22's agent peaked at 143.7 MB with 12 to 18 MB in use, and every structure a catch-up allocates and frees (Network.framework's receive buffers among them) stayed in the footprint at its largest. Apple's own launchd jobs run in the space-efficient mode by default through jetsam properties that apply only to Apple's jobs. |
| CR-W9-13 | W9.1, W0.4 | No frozen API changed. A yielding owner stops the intent engine, the deferred-job drain and the app's bootstrap loop together with the reconciler's loop, before the reconciler's last pass (`OwnerParts.workLoops`, `AccountRuntime.run`); command import and the ledger's and verification's deadline loops still stop after it (3.3; PN 1.3.2; DC 5.5). | They stopped only after the last pass, so a catch-up's backlog of job chunks and intent steps kept the agent's one reader and the writer busy during it: BB-A22's last pass waited about 100 ms for reads and took 224 to 479 ms against the 300 ms handover budget. |
| CR-W9-14 | W9.1, W10.3 | No frozen API changed (FabricRuntime and FabricHost are not frozen targets). (1) `ProcessRuntime` reads the account set as `AccountSetRead` (`read(rows)`, `unreadable(RegistryFailure)`, logged at `error`), and `RetirementDisplay` keeps the retirements it shows across reads: a successful read reports each `retired(reason)` and clears one it showed that is no longer retired, a failed read changes nothing, and no ownership starts from a failed read (PN 4 C13 row updated). (2) `AccountReports.open(coordinator:board:)` takes the ownership subscription and `HealthBoard.follow()` together, awaited before `runtime.run()` starts any account, and `run(into: some AccountReportSink)` hands the sink what the board showed at opening, then every change; the agent's `agent.sqlite` writer (`AgentAccountWriter`, from `ProcessRuntime`'s helpers before the first account starts) and the host's `HostReporter.open` (awaited before the host's task group starts the runtime) are its two sinks. `ActivationPermissionTests`' presenter waits and `YieldOrderTests`' gated migration (two chunks instead of 10,000) end with the test's time limit. | (1) `registryRows()` returned no rows on a failed read, so `showRetirements` cleared every `storeIntegrity(.retired)` it showed until an unrelated `accountsChanged` (C15: a transient error taken as a fact). (2) The writer and the reporter followed the board from inside their own tasks, which only the load-dependent PN-S42 system test checked; `AccountReportsTests` now checks deterministically that a problem shown before opening and changes between opening and running are delivered. A drain that is never stopped kept `YieldOrderTests` running for over 30 minutes; a presenter wait that ignored cancellation hung its test. |
| CR-W9-15 | W9.1, W8.2 | No frozen API changed (FabricRuntime and FabricE2EE are not frozen targets). EI 1.12, 1.28: `OwnCrossSigning` reads `noIdentity` only when the own query stored no master key at all; a stored master key that is invalid or does not parse reads `needsUser`, so neither `CrossSigningDriver` nor the loop bootstraps over a published identity. FabricE2EE: `IdentityOperations.succeededBootstrap(in:) -> BootstrapHistory` (`neverSucceeded`, `succeeded(IntentID)`) finds a `bootstrapCrossSigning` whose journal ended `succeeded`; `CrossSigningDriver.start` names it (`.intent`) instead of starting a second bootstrap while the own keys still read no master key. `CrossSigningReadinessLoop`'s table (`decision(item:standing:)`): `(bootstrapSucceeded, noIdentity)` watches without evaluating, and the new record `bootstrapEnded` (ended otherwise, or its journal row gone) ends the loop for this lease, so the next acquisition is the retry (EI 1.12 updated). | `TrustGraph.ownMaster` answers `noIdentity` for a stored master key that is invalid or does not parse, so the silent bootstrap could try to replace a published key; a stale own query after a successful bootstrap started a second one; a bootstrap that ended without publishing was restarted at every later trust commit. `CrossSigningReadinessTests` covers the table over a real store. |
| CR-W9-16 | W9.1, W6.1, W3.1 | No frozen API changed (FabricSync, FabricNet and FabricRuntime are not frozen targets). `ResponseByteSource` gains `hasResponseBytes(of: TraceID) async -> Bool`, answered by `RequestCoordinator.hasResponseBytes(trace:)` (an in-flight exchange of the trace whose head or body bytes arrived, the `firstByteAt` rule of `cancelRequestsWithoutResponseBytes`); the sync engine's issue step asks it when a `requested` stop arrives and its own published body count shows nothing yet, and cancels only a request that has received no byte (3.3, DC 6.3 step 5). The integration `RuntimeScenario` records the engines' sync traces (`TracedSyncBytes`), and BB-A33's integration variant yields only once the coordinator has the throttled response's head. | The engine decided from body counts published at most 10 times a second through a task of its own, while the coordinator counts the head as the first byte: a yield that arrived after the head but before the first published count cancelled a response whose compute was paid, and BB-A33's integration variant, which took the proxy's bytes handed to its connection as "flowing", lost the room at load 25 to 30. `SyncEngineYieldTests` checks the rule deterministically. |
| CR-W9-17 | W9.1, W10.3 | No frozen API changed (FabricRuntime is not a frozen target). (1) A failed read of the account set is read again after a backoff (5.2: a registry `busy` or `io` is `storageTransient`): `AccountSetRetry` asks `RetryPolicy.decide` (4.6, profile `mustSucceed`: 2 s, 4 s, 8 s up to 300 s with jitter, never giving up) with the store failure's class under the registry's `salvageReadOnly` policy and the number of reads failed in a row, reset by a read that succeeds; `ProcessRuntime.run()` then waits for `accountsChanged` or that delay on the continuous clock, whichever comes first. `corrupt`, `schemaTooNew` and local faults schedule no timed read (the next `accountsChanged` or safety pass reads again). This deliberately departs from 5.2's `io` rule (retry 3 times, then `StorageHealth.ioFailure` and pause): the registry belongs to the process, not to an account, so it has no per-account `StorageHealth`, and the read, which is cheap, is retried without giving up; a registry that stays unreadable is only logged at `error` (where the user is told is open). (2) `RuntimeEnvironment` gains `accountSet: AccountSetReading` (`fromRegistry`, the default and every composition root's value; `through(any AccountSetSource)`), and `ProcessRuntime` reads the account set through `accountSetSource`; `AccountRegistry` conforms to the new `AccountSetSource`. `RuntimeUnit` wires `AccountSetFaults` over its real registry, so `registryReadsFailingWhileTheProcessRunsKeepTheRetirementShown` and `registryReadFailingAtLaunchIsRetriedAfterTheBackoff` check CR-W9-14's rule and the retry through `ProcessRuntime` itself. | CR-W9-14's test drove `RetirementDisplay` with reads built by hand, so turning a failed read back into an empty registry in `ProcessRuntime` passed every test. A failed read waited only for `accountsChanged`, so a single `busy` or `io` at launch left the process owning no account and showing no retirement until an unrelated signal or the 5-minute safety pass (C15: a transient error treated as permanent). A WAL file another connection of the process holds open cannot be made `busy` for one reader, hence the source. |
| CR-W7-10 | W7.3, W7.1, W6.1 | A `sync.openDM` created for a verification request (purpose `verificationRequest`) that fails for good is handed to EI instead of waiting for the user (E7, amends CR-W7-9). (1) `OpenDMKind` implements `failing`: the purposes `room` and `direct` keep `.awaitsUser`; `verificationRequest(to:content:)` calls `VerificationService.recordUnsentInRoomRequest` and returns `.handledByOwner(discarding: [])`. `OpenDMKind.init` gains `verification: VerificationService` (`init(device:sender:kinds:verification:)`; `SendPipeline` passes `SendContext.verification`). (2) EI: `recordUnsentInRoomRequest(to:room:reason:in:)` becomes `recordUnsentInRoomRequest(to:chat:reason:in:)` with the new `UnsentRequestChat { case room(RoomId); case notCreated }`: `.room` records the flow as before (`.inRoom(room)`, `done(.failed(.notSent(reason)))`); `.notCreated` records it as a refused start is recorded (`.toDevice`, no room to name, nothing ever sent) with the new `VerificationFailure.chatNotCreated(TerminalReason)` (JSON `{"failure": "chatNotCreated", "reason": ...}`), which ES words as a chat that could not be started. A creation that failed after its room existed but before its settle step queued the request is named `.room(room)`. `VerificationLaneFailures` passes `.room(payload.room)`. | A verification request to a user with no joined direct chat whose creation failed for good (the server refused the invite, the user does not exist) stayed a failed internal intent with no echo or form, EI was never told, and the user who asked waited for a flow that never appeared. |
| CR-W7-11 | W7.1, W9.1 | A notification's quick reply writes its thread relation into the content (PN 1.8.7 response table updated). FabricRuntime (package, not a frozen API): `ReplyContent.text(_:)` becomes `ReplyContent.text(_:in:)` taking the new `ReplyThread { case main; case thread(root: EventId, notified: EventId) }`, which also gives the command's `SendThread`; a thread reply carries `m.relates_to` with `rel_type: m.thread` to the root, `is_falling_back: true` and `m.in_reply_to` the notified event (spec "Threading" fallback, as the composer's thread mode writes it). `ResolvedTimeline.threadRoot` becomes `thread: ReplyThread`, and a thread destination whose notified event cannot be resolved opens the destination instead of replying. DC's send (`SendThread`) is unchanged: it places the echo and sends the content as given. | The router set only `SendThread.thread(root:)`, so the reply reached the server without `m.relates_to`, landed in the main timeline, and never withdrew the thread notification (PN-S23). |
| CR-W7-13 | W7.1 | Three W7.1 behaviours the design required and the code lacked (no frozen API changed). (1) Media uploads (ES 1.3.8, DC 12.5): `createMedia` answered `M_UNRECOGNIZED` (or 404/405 without a Matrix body) returns the new `SendResponse.createUnrecognized`, whose recording switches every part still without a media ID to the new `UploadState.direct` (JSON `{"upload": "direct"}`); `uploadThumbnail`/`uploadFile` then send `UploadOperation.direct(UploadContent)` (`POST /_matrix/media/v3/upload`) and record the URI the server allocated, one per part. `sync.sendRoomEvent` payload version 3 (a version 2 build cannot decode `direct`; versions 1 and 2 read unchanged). (2) Accepted direct invites (DC 9.5): FabricSync's new `AcceptedDirectInvites` reads, before a transition into `joined` deletes the `room_invite` row, whether the user's invite carried `is_direct: true` from a known inviter with no `m.direct` entry naming the room, and after the transition queues `sharedDocumentEdit(m.direct, add(inviter, room))`. Both transitions call it: `MembershipKind.record` of a join (Fabric accepted) and `RoomIngest.apply` of a stream `join` section (the stream delivered the join first, or another client of the user accepted); whichever applies the transition queues the edit once. `MembershipKind.init(device:sender:)` becomes `init(device:sender:kinds:)` (the registry must hold the shared-document edit kinds) and `RoomIngest` gains `documents: SharedDocumentImport`, built by `BatchApplier` from its registry. (3) `MembershipKind.isObserved` reads the user's own membership from the room's row before it looks the target user up, so an own change in a room whose member events were never stored (a knock with no sync) is confirmed by the recorded membership instead of waiting for the 30 s observation deadline and its read-back. | ES 1.3.8 requires `POST /upload` for servers without `create`, but the step read `M_UNRECOGNIZED` as a failure, so every media send to such a server failed. A direct invite was direct only while its invite row existed: the join deleted it, nothing wrote the invitee's `m.direct`, so the chat turned into an ordinary room on accept and `openDM(inviter)` created a duplicate. The own-knock observation looked up the account's user, interned only by a stored member event, so a knock was never seen as applied. |
| CR-W13-1 | W13.1, W13.2, W14.0 to W14.15 | PLAN wave 13 is split. W13.1 keeps engine and agent hardening (secrets audit with the audit bundle, storage failure sweep, simulated year, compaction trigger, idle long polls, wake to live, agent idle soak, engine benches, fault-matrix sweep over `unit`, `integration`, `interop` and `system`). New W13.2 holds every gate that measures the app's interface: app benches and their baselines, BB-A23, ES-B18, the locale suite (BB-A18 plus design renders under `ar` and `de_DE`), the app idle soak, the gui suite ES-S1 to ES-S6 and the fault-matrix sweep over `ui` and `gui`. W13.2 depends on W13.1 and W14.15. New wave 14 (W14.0 to W14.15) redesigns the interface after Messages on macOS 27 per `docs/design/DESIGN.md`; PLAN's dependency rule gains one sentence for W13.2, and the section 3 owners of C76, C105, BB-A18, BB-A23, R1-P7, R2-PERFORMANCE-09 and R3-PERFORMANCE-05 move accordingly. | The owner required an interface with the look and feel of Apple's own apps (owner decisions of 2026-10-08 and 2026-10-09); gates that measure the interface must run on the redesigned app, while engine and agent hardening needs no interface and runs first. |
| CR-W12-22 | W12.3, W13.1 | PLAN gains W12.3, bounded growth and compaction (DC 16): the `compaction` job, page-boundary tracking, eviction, residue cleanup, pruning, vacuum and checkpoint chunks, `StorageHealth.overBudget(reached:)` and per-class storage use. W13.1 depends on it. | DC 16 was assigned to no package, so nothing evicted and `simulatedYearStaysUnderTheStoreLimit` and `overLimitCompactionDoesNotRetrigger` (W13.1) could not pass; PN-S47's eviction step is recorded as a known issue until W12.3 lands. |
| CR-W11-15 | W11.1, W11.6 | Test only (no production behaviour, frozen API or BB shape changed): PN-S28's 10,000-event `system` variant and its budget run read the agent host's footprint from the host's `footprint` line (`SystemHost.ownFootprint`, CR-W11-13) instead of running `/usr/bin/footprint --pid` against it, and the test-side `Footprint` helper that ran that tool is deleted; a failed reading now fails the run instead of standing in as `Int64.max`. The new system test `HostFootprintSystemTests` checks the line itself (PN 4 S28 row and 4.3 table updated). PN-S28's long run in the opt-in `gui` suite is unchanged: it measures the bundled `Fabric` executable, which has no control line, with `/usr/bin/footprint -j` (`AgentFootprint`), and the PN 4 S28 row says so. | The system suites may not run a tool that inspects another process; PN-S28c had already moved to the in-process reading. |
| CR-W11-16 | W11.6, W10.3 | Test only (no production behaviour, frozen API or BB shape changed). (1) `FabricHost`: the `attention` line answers `{"publication": n}`, the number of that publication of facts (`HostSurface`'s `GatePublications`), and the app host's gate sink (`HostReceipts`) ends every evaluation, empty ones included, with the event `gate` (`publication`, `receipts`, `readMarkers`); the sink reads the number at its entry, which the driver reaches on its main actor right after reading the facts with no suspension in between (nonisolated nonsending), so it names exactly the facts judged (PN 4.4). PN-S29 holds each quiet state until the gate judged it and asserts that decision; PN-S44b reads its receipts once the gate judged the last facts. (2) The PN suites' `Night` jumps the owner's host clock by 130 s (`advanceClock`, `asleep` for a sleeping machine) instead of waiting 130 s of real time, as CR-W6-4 made the receipts that bound an observation window follow that clock; PN-S17's expired invite now gets the night's skewed age, since its age no longer grows by real time. PN-S44 and PN-S44b reach five minutes of idle time by clock jumps. (3) `StoreRows` decodes `notify_presented.state`, `notify_alert.kind` and `notify_alert.state` with FabricNotify's `PresentedState`, `AlertKind` and `AlertState` (an unknown code fails the read), so the suites compare named codes. (4) Fixed waits before an absence check give way to sync points: PN-S38 waits for the agent's `observing` state blocked by custody, PN-S56 for the agent's `dormant` event, PN-S41's wipes for the registry to list the account no more; BB-A3 holds the agent's long poll behind a `SyncGate` until the app owns, then syncs on the agent's lease end; the `logout` line test waits for the registry listing as well as the directory. | `Night` waited 130 s of real time per test and its comment still said host clock jumps did not move the window; raw codes 5 and 1 hid what was compared; absence checks after a fixed sleep could pass with the behaviour wrong or fail under load (BB-A3 and the `logout` line test did, in full runs). |
| CR-W12-11 | W12.3 | DC 16 as built (DC 16 "How the job does it"). (1) FabricStore (frozen API, additions only): `WriteTransaction.releaseEventReference(_:)` in `Interning.swift`, the one deletion of `event_ref`, which keeps the row of the greatest integer; codes `CheckpointStanding` and `EncryptedHistoryRetention`; module `sync` v1 (unreleased, fixtures regenerated) gains `compaction_state`, `room_opened` and `event_fetch.recorded_commit`; `AccountStoreFile.create` and `SharedDatabase` run `VACUUM` after `PRAGMA auto_vacuum = INCREMENTAL`. (2) FabricSync: `Compaction/` (`CompactionJob`, `CompactionTrigger`, `CompactionPolicy`, `CompactionRecord` with `BudgetStanding.overBudget(reached:commit:)`, `EvictionParticipant`, `ForgottenRooms`, `StorageReport`, commands `sync.roomOpened` and `sync.setStorageSettings`); `TimelineMerge` records page boundaries for pages and spaced sync batches; `FetchedEventSettlement` decrypts fetched events through `FetchedEventPayloads` (CR-W6-6); the forget step of `sync.membership` schedules the room's local deletion. (3) FabricE2EE: `DecryptionService.decryptFetched(_:room:in:)` and `eventsForgotten(_:in:)`. (4) FabricNotify `LedgerEvictionParticipant`, FabricSearch `SearchEviction`, FabricRuntime `AccountCompaction` with the job and the storage handlers registered by the owner, the UI role's receipt sink submitting `RoomOpenedCommand`, FabricHost's `evict` line (PN 4.3). The notification horizon moves to the first kept item's key, not the newest evicted key. The over-budget state is `BudgetStanding.overBudget(reached:commit:)` in `CompactionRecord`, exposed through `StorageReport`; the `StorageHealth` enum (`full`, `unavailable`) gains no case, so CR-W12-22's `StorageHealth.overBudget(reached:)` is realised by that standing. | DC 16 named no structure for page boundaries of history that arrives by sync, the "not opened" fact, the budget setting, forgotten-room work or the eviction's effects on rows outside FabricSync; without boundaries on sync batches nothing a long-lived stream delivered could ever be evicted, a re-placed event could sort above the newest evicted key, the store's auto-vacuum was silently off so no vacuum chunk returned a page, and a page brought back encrypted events no path decrypted. |
| CR-W6-6 | W5.1, W5.2, W6.1 | No frozen API changed. Every write that stores encrypted events hands them to EI's decryption in its transaction (EI 1.20 "every path", DC 7.3 step 5, 8.8, 8.9). FabricE2EE: `DecryptionService.decryptRoomEvents(_:room:prepared:in:)` holds the per-event loop and log that `CryptoIngest.decryptRoomEvents` (EI 1.16 signature unchanged) now delegates to. FabricSync: the protocol `FetchedEventPayloads: RedactedPayloadEraser` (`decryptStored(_:room:in:)`); `FetchedEventSettlement.init(account:payloads:)` (was `eraser:`) decrypts, after settling redactions, every stored and unredacted `m.room.encrypted` event of the response and of the events bundled in it, so `/messages` pages (the notification gap fill and visible gaps), `/context` islands, fetches by ID and `/relations` or thread pages record a decrypted payload or an undecryptable row for each; `DecryptionPayloadEraser` is renamed `DecryptionPayloads` and implements both; `NoStoredPayloads` (stores without the `e2ee` module) decrypts nothing. The sync batch's step 5g reads its refs back from the stored rows of the timeline and of the bundled relating events (`EncryptedEventRefs.stored`), so bundled events decrypt with the timeline's and an event the batch redacted is never decrypted (C90). | The fetch paths stored encrypted events with neither row: late keys look waiting events up only through `undecryptable`, so every event a gap fill placed stayed a placeholder although its session was stored (PN-S33 decrypted 86 of 100, backup row 7 timed out the same way). Sync left bundled replies undecrypted and decrypted a target redacted in its own batch from the received envelope. |
| CR-W0-13 | W0.5, W0.1 | Test and tooling only (no production behaviour, frozen API or BB shape changed). (1) W0.5's PLAN-named `tuwunelStartsFromTemplateUnderOneSecond` moves from `TuwunelInstanceTests` to the Budget suite `TuwunelTemplateStartBudgetTests` (run by `bench`: release build, no parallel tests, every pool slot held); `TuwunelInstanceTests` keeps the functional `instanceClonedFromTheTemplateAnswersVersions`. (2) FabricTestHarness's `eventually` and `eventuallyFinds` take a defaulted `clock:` (any `Clock<Duration>`, `ContinuousClock` by default, so no caller changes) for their deadline and pauses; the harness's own tests poll on a `SteppedClock` that moves only when slept on, so they count polls instead of racing the machine's load. (3) `scripts/test.sh <suite> -- --filter PATTERN` narrows the suite: the runner takes the caller's `--filter` options out of the extra arguments and ANDs each with each of the suite's own patterns into one lookahead pattern `^(?=.*(?:SUITE))(?=.*(?:PATTERN))` (a suite selected by skips alone, `unit`, takes them as they are; `bench` narrows its Budget run and hands the rest to `bench.sh`), and the long suites' pattern becomes `LongTests(/|$)` so it also matches the IDs inside a long suite (same selection) and can be ANDed on one test ID (ES 1.13.6). | A wall-clock assertion in a suite without Budget in its name failed `integration` under load (1.385 s and 1.58 s against 1 s, PLAN section 0); `eventuallyFindsReturnsTheValueOnceItAppears`, a count test, timed out after 12.1 s in a loaded integration run; and `swift test` ORs its `--filter` options, so `-- --filter X` ran the whole suite (and `profile.sh`'s `gui -- --filter agentIdleSoakHasNoTimeDrivenGrowth` every gui test) plus whatever else X matched. |
| CR-W6-7 | W6.2, W10.3, W11.1 | No frozen API changed. FabricRuntime (not a frozen target): `AccountRuntime.paginationController(sender:time:) -> PaginationController` builds the lease's controller over its writer, readers and kinds, with `FetchedEventSettlement` decrypting through the lease's own `DecryptionService` (the one `OwnerAssembly` builds over `StoredEncryptedEvents`, `HistoryVisibilityMembership`, `LedgerRelevance` and `KeyBackupStatus`). FabricAppRole's `LeasePagination` and FabricHost's `paginate` line build their `leaseScoped` controller with it; FabricHost's `HostPagination` and `PaginationParts` are gone. EI 1.20 (every path decrypts over the owner's sources) and PN 1.3.5's lease-attachment row updated. | After CR-W6-6 the app's lease pagination decrypted every visible-gap page and `/context` island through a service over `DecryptionSources.detached`, so events it paged were `unknown` instead of `keyNotYetReceived`, `sentBeforeJoin` or `awaitingBackup`, got no key request and no `notifyCandidate` priority, and re-paging overwrote a reason sync or the gap fill had recorded (EI 1.20, 1.22). One builder keeps the app and host wirings from drifting. |
| CR-W6-8 | W6.1 | No frozen API changed. DC 6.4 'Item isolation': once the unit's transaction has committed, the engine (`SyncEngine+Response`) or the bootstrap job writes the one `error` line with counts, reason names and the request's `TraceID` (`MalformedTimelineItems.log(trace:)`, internal; `UnitOutcome` and `MalformedTimelineItems` are package, not frozen). It is never written inside the transaction body. `StreamResponse.trace` now holds the request's trace, as its doc comment and 7.4 already said. | A rolled-back attempt applied again logged twice and reported events that were never stored. |
| CR-W6-9 | W6.3, W9.1, W12.1 | No frozen API changed. DC 14.6's people search gets its production server side and its first surfaces. FabricRuntime: `ServerPeopleDirectory(account:user:sender:)` implements FabricSearch's `PeopleDirectorySource` over the coordinator: `POST /user_directory/search` and `GET /profile/{userId}` (negative cache key `.profile(user)`, `RemoteDependency.remoteServer` for another server's user), both `userInitiated` and `failImmediately`; only `M_NOT_FOUND` is `ProfileLookup.notFound`. FabricSearch package API (not frozen): `ProfileLookup.cancelled` and `PeopleDirectoryFailure.cancelled` (a `NetworkFailure.cancelled` has no failure class), and package initialisers of `PeopleSearchResult` and `PersonResult`. FabricUI: the `PeopleFinding` protocol (which `PeopleSearch` conforms to), `PeopleSuggestionsModel` (stale searches dropped, ES 1.8.11), `InviteModel.init(room:inviter:people:clock:)` with `suggestions`, `lastEntry(in:)` and `completing(_:with:)`; `RoomCopy.profileName(_:)`, `suggestion(_:)` and `peopleServerFailure(_:)`. FabricAppRole: `RoomAdminBackends.people` and `.profiles`; the invite form suggests people for the entry being typed, and `UserProfileController.show(_:)` names the user by the looked-up display name above the ID. `scripts/reveal-allowlist.txt` gains `ServerPeopleDirectory.swift` (the typed term goes into the request body). | `PeopleDirectorySource` had only a test fake and `PeopleSearch` was never constructed, so the lookup that makes a valid user ID always yield a result (SEARCH-06) and the profile views of `profile.yaml` never ran. |
| CR-W6-10 | W6.1, W12.1 | DC 12.1 `sync.typing` and `sync.presence` as built. (1) FabricStore (frozen API, additions only): codes `OwnTyping` (`typing` 1, `stopped` 2) and `OwnPresence` (`online` 1, `unavailable` 2, `offline` 3); module `sync` v1 (unreleased, fixtures regenerated) gains `typing_outbox` (one row per room) and `presence_outbox` (one row), each holding the desired value, a revision that grows with every command, and the acknowledged revision (DC 3.4). (2) FabricSync: commands `sync.setTyping` `{room, typing}` and `sync.setPresence` `{presence}` (`OwnEphemeralImport`), intent kinds `PublishTypingKind` and `PublishPresenceKind` (`prepare` freezes the newest value with its revision, `send` is the value-idempotent `PUT`, recording prepares again when a newer revision exists), both `.independent` and `bestEffort`, whose `failing` answers `.handledByOwner(discarding: [])`, so a definitive failure leaves no failed row; the app's `/sync` sends the chosen presence as `set_presence` (DC 6.3 step 2). (3) FabricRuntime's `OwnerAssembly` registers both kinds and handlers. (4) FabricAppRole: `ComposingCommands`, the `ComposingSignalSink` of every composer `AccountSession` builds, submits typing notifications in order; "started composing" has no receiver. | Nothing sent typing: no kind or command existed and no `ComposingSignalSink` had a conformer, so every typing signal of the composer was dropped, and `set_presence` was always `online` in the app. |
| CR-W6-11 | W6.3, W9.1, W12.1 | DC 14.9 server search, as built (no frozen API changed): the account runtime's `AccountServerSearch` (FabricRuntime, `AccountRuntime.serverSearch(sender:time:)`, kept per lease with `leaseScoped`) implements FabricSearch's `ServerSearchSource` over the generated `search` endpoint, and FabricSync's new `ServerSearchIslands` merges each page's results with their `event_context` as `MergeSite.island(focus:)` with `Arrival.serverSearch` in one `.pagination(trace, .focus)` commit, leaving out results of rooms the request did not name. The request's filter carries `limit` = `ServerSearchRequest.resultLimit` (64 / 7 = 9), so a page's results and their 3 + 3 context fit one transaction's inline index budget. FabricSearch package API: `ServerSearchStep.page` carries a `ServerSearchRemainder` (`morePages`, `lastPage`); new `ServerSearchSession` (eligible rooms plus pager) and `SearchMerge.labels(of:against:)`. FabricPresentation: `SearchModel.init(session:server:)` with `SearchServerSide`, `searchServer()`, and `SearchResults.server` / `sources`; after a stored page the local query runs again and lists the results with their text. The app's search pane passes `ServerSearchSession` (as the `ServerSearchStarting` protocol, FabricPresentation) over `LeaseServerSearch` (FabricAppRole, `AccountSurface.serverSearch`), which answers `ownershipLost` while another process owns; the results view shows a "Search Older Messages on the Server" button and labels server-only results (`SearchResultRow` gains `source` and a detail line; the results view controller gains `serverButton` and `serverOffer`). `scripts/reveal-allowlist.txt` gains `ServerSearchWire.swift`, the one file that puts the search term on the wire. DC 14.9 and ES 1.8.11 updated. | Nothing in production implemented `ServerSearchSource`, so the app never searched the server and DC 14.9's islands with inline indexing did not exist. |
| CR-W9-10 | W9.1 | No frozen API changed. FabricRuntime: `HealthBoard.follow() -> HealthFollowing` hands a follower, in one actor turn, the health of every account whose published health is not `healthy` (`current`) and every later change (`changes`), so nothing published between the two is lost or delivered twice. The host's event reporter (`HostReporter`) and the agent's `agent.sqlite` writer (`ProcessRuntime`) start from it instead of subscribing to `changes()` in a task of their own; the reporter's ownership subscription is taken when it is made, before the runtime starts, and the writer's in `ProcessRuntime.run()` before any account starts (PN 4.4 events). | A subscription receives only what is published after it, and the board publishes a change once: an app host whose runtime showed a retired account's `storeIntegrity` from the registry (CR-W9-8) before its reporter's task subscribed never reported it, and PN-S42's integrity variant timed out waiting for the app's `health` event on a loaded machine. |
| CR-W9-11 | W9.1 | No frozen API changed. FabricRuntime: `BoundaryYield` (`atBoundaries`, `never`) and `RuntimeEnvironment.boundaryYield` (default `atBoundaries`, the value of every composition root). The agent owner's `app.lock` check at every commit (`followCommits`) and before every sync request (the sync sender's standby check) runs only for `atBoundaries`. FabricHost's `--ignore-yields true` sets `never` beside dropping `yieldRequested` (PN 4.4 host options). The escalation check of the host line (`HostControlLineSystemTests.ignoredYieldRequestsEndOnlyAtTheEscalation`) makes the ignoring agent commit while the app waits for it. | The hook stood for an owner whose loop never handles a yield, but its owner still yielded at the first commit it made while the app held `app.lock` (the signal's stand-in), so the escalation test depended on the agent finishing its local work (the flush's notification, a key query it started) before the app launched; on a loaded machine it did not, the agent yielded with `requested` and was never ended by the escalation. |
| CR-W10-6 | W10.3 | Test only (no production behaviour, frozen API or BB shape changed). BB-A3 starts the app host with its runtime held and writes a send to the inbox through it while it holds `app.lock` and before its first transaction, so the agent has work in hand at the takeover, and freezes the agent with `SIGSTOP` after its `SyncGate` closed and before `owner.lock` is replaced, and lets it run again only once the app owns and nio has sent, so every commit or request the agent makes comes after the app's first transaction and its next write is fenced: the import of that command, the sync commit of the released response or a step of other work in hand. Without the freeze the agent imports the command in that window and yields as asked (two of three runs did). The stop is taken only at a moment the agent holds no write lock of `registry.sqlite`, `agent.sqlite` or the account's `store.sqlite` and `inbox.sqlite`, and no `flock` on `app.lock` (`QuietStop`, `SystemHost.stopHoldingNoLock`: a stop that finds one held resumes the agent and stops it again), since a frozen write transaction would make the app's first transaction end `busy` and a frozen `app.lock` probe would make the app exit as a duplicate launch. `DatabaseWriteLock.writeIsRefused` is shared with it. | The marker that closes the gate leaves the agent intent steps and a reconciler pass in hand for tens of milliseconds after it is placed; under load one of those commits could land after the app took `app.lock` and before its first transaction, so the agent yielded as asked (backbone 3.3) and was never fenced, and BB-A3 timed out waiting for the fenced write in full runs. |
| CR-W5-7 | W5.3, W12.1 | No frozen API changed (FabricAccount and FabricAppRole are not frozen targets). FabricAccount gains the account-management reads and token requests EI 3.1 assigns to `AccountManagement` and the departure hand-off (EI 1.34 "Account departure", "Reads and token requests"): `AccountReads` (`device(_:trace:)` over `GET /devices/{deviceId}`, `contacts(trace:)` over `GET /account/3pid` with `AccountContact`, `whois(_:trace:)` with `WhoIsReport`, `WhoIsDevice`, `WhoIsDeviceName { case device(DeviceId); case unattributed }` and `WhoIsConnection`, `lock(of:trace:)` and `suspension(of:trace:)` answering `ModerationSwitch`, which gains `init(applied:)`); `ValidationTokens` (`contactEmail`, `contactPhone` returning `ValidatedContact`, `passwordResetEmail`, `passwordResetPhone` returning `ThreePidValidation`, with `PhoneNumber`); `AdministrativeContactOperation` gains `bind(IdentityServerBinding)` and `unbind(medium:address:identityServer:)` with `IdentityServerChoice { case remembered; case named(String) }` (payload JSON gains the actions `bind` and `unbind`; existing payloads decode unchanged, `.firstOnly` kept); the intent kind `account.logoutAll` (`LogoutAllOperation`, `POST /logout/all`, access token only) is registered with its command handler; `SessionEndingOperation`, `AccountOperationRunner`, `LogoutJournalEntry` (which `RegistryJournalRunner` implements as `enterJournal(_:consent:)` over `beginLogout`), `AccountDeparture`, `DepartureOutcome` and `DepartureRefusal`. `OperationIntentEnd` and `OwnerOperationEnd` move unchanged from FabricAppRole to FabricAccount, and FabricAppRole's `OwnerOperations` conforms to `AccountOperationRunner`. Test only: `RegistryJournalTests/unavailableKeychainInWipeLeavesTheStepAndTheNextPassFinishes` is renamed `unavailableSecretStoreInWipeLeavesTheStepAndTheNextPassFinishes` (body unchanged) so `unit`'s `--skip Keychain` no longer drops it. | W5.3 built only two PUTs of `admin.yaml`, two of the eight `administrative_contact.yaml` operations and no token request, so the moderation sheet could not show the current state, nothing produced the `sid` and client secret a contact add needs, and "Forgot password" had no request; `getDevice` was never sent; deactivation's promised hand-off to the logout journal and EI 3.1's consented `logout_all` did not exist; and a pure unit test of the journal ran only in the opt-in keychain suite. |
| CR-W5-8 | W5.2, W10.2, W11.1 | No frozen API changed. FabricRuntime (not a frozen target): `AccountRuntime.threadLoader(sender:time:) -> ThreadLoader` builds the lease's thread loader over its writer and readers with `FetchedEventSettlement` decrypting through the lease's own `DecryptionService`, as `paginationController` does (CR-W6-7). FabricSync: `ThreadListPage.init(roots:next:)` (package). FabricPresentation: `ThreadHistoryRequesting` (`threadList(of:from:) async -> ThreadHistoryResult`: `stored(ThreadListPage)`, `notOwned`, `failed(ThreadFillFailure)`); `ThreadListModel.init` takes `history:` and on start fetches the server's thread list page after page until it fetched its 100 rows or the server has no further page, exposing how the fetch ended as `fetch: ThreadFetch` (`fetching`, `complete(pages:)`, `stopped(ThreadHistoryResult)`) and its tasks as `runningTasks`. FabricAppRole: `LeaseThreads` (keeps the loader with `leaseScoped`) and `AccountSurface.threads`; the threads panel passes it. FabricSync's `QuarantineWrite` records, for a room with no `room_meta` row, the own membership its `join` or `leave` section states through the own-membership machine (DC 6.9 "First membership"). FabricTestHarness: `ProxyLogEntry.query`. DC 6.9, DC 8.5 and PN 1.3.5's lease-attachment row updated. | Nothing in the app built a `ThreadLoader`, so the threads panel listed only threads whose replies sync or pagination had brought and `GET /threads` was never sent (DC 8.5 unreachable). A room first seen in a quarantined `join` delta got the unseen default `left`, so a send into it failed for good as `notJoined` and the room stayed `left` after its repair, whose snapshot never decides membership (C20). |
| CR-W10-7 | W5.2, W9.1, W10.2, W11.1 | No frozen API changed. DC 8.6 and 8.8 as built in the running client. FabricRuntime: `AccountRuntime.eventLoader(sender:time:) -> EventLoader` builds the lease's loader over its readers and writer with `FetchedEventSettlement` decrypting through the lease's own `DecryptionService`. FabricSync: `KnownFetch` and `RememberedFetch` are package, so views read a referenced event's store state in their own snapshot. FabricPresentation: `EventFetching` (`fetch(_:in:) -> EventLoad`, `EventLoader` conforms); `TimelineContext` gains `events`; `ReplyMark.to` carries a `ReplyQuote` (`event`, `target: ReferencedEvent` = `shown(TimelineItemContent)`, `notShown`, `missing(MissingEvent)` = `fetching`, `notFound`, `forbidden`, `unavailable`); `SourceEvent.reply: ReplySource` read in the row's snapshot (thread fallbacks with `is_falling_back` quote nothing); `ThreadListModel(..., history:, events:)` and `ThreadListItem.root: ReferencedEvent` replace `ThreadRootContent`, and a thread whose root is not stored is listed with a `missing` root instead of being skipped. `TimelineModel` and `ThreadListModel` ask the loader for each `fetching` or `unavailable` target after a frame is applied. FabricAppRole: `LeaseEventLoading` keeps the lease's loader with `leaseScoped` (`AccountSurface.events`); the thread list's placeholder copy (`AppCopy.threadRootLoading`, `threadRootNotFound`, `threadRootForbidden`, `threadRootUnavailable`). DC 8.5, 8.6, 8.8, EI 1.20 and PN 1.3.5's lease-attachment row updated. | `EventLoader` had no production caller: replies to events that were not stored and C89 placeholder roots never fetched by ID in the running client, and the thread list dropped threads whose root was not stored. The quote is not drawn in the timeline cell yet (left to the Messages-style redesign phase); the presentation model carries it and the fetches run. |
| CR-W9-12 | W9.1, W6.3 | No frozen API changed. CR-W6-3's runtime damage sink, as built. FabricRuntime: `AccountRuntime.requestSearchRebuild(of:)` writes `SearchVerificationJob.requestRebuild(of:)` in one job transaction of the lease's writer (origin `.job(searchVerification)`); `AccountSearchDamage(account:coordinator:)` is the production `SearchDamageSink`, which looks up the account's runtime without waiting (the query awaits its report) and answers `record(_:) -> SearchDamageRecording` (`requested`, `notOwnedHere`, `failed(StoreFailure)`), logging in `damaged(_:)`; `AccountSearches(account:user:readers:sender:damage:)` builds `directory`, `people` (`PeopleSearch` over `ServerPeopleDirectory`), `profiles` and `messageSession()` with that one sink. FabricAppRole: `AccountSurface.searches` and `.searchDamage`; `RoomAdminBackends.init` takes `searches:` and its `people`/`profiles` come from it; `QuickSwitchRooms.init(readers:directory:listed:locale:)`; the search pane's session is `searches.messageSession()`; `LoggedSearchDamage` is removed. | Every search the window built reported FTS5 damage to a sink that only logged it, so directory and message index damage that only queries see (a damaged leaf page no write reads) was never rebuilt (DC 14.8), and each surface composed its own search. |
| CR-W7-14 | W7.2, W3.3, W3.4, W10.2 | No frozen API changed. Server notices (spec `server_notices.md`: an `m.server_notice` msgtype outside the server-notices room must be ignored) get one DC predicate, `ServerNoticeRoom` (FabricSync, package: `tagged`, `untagged`, read from the room's stored `m.tag`; `ignores(type:content:)` and `ignores(_ kind:)`), used everywhere such a message is interpreted (DC 9.9, 11.2, 11.4; PN 1.6.3, 3). (1) PN's ledger records it `SuppressionReason.serverNoticeOutsideNoticeRoom = 12` (new persisted code, no schema change: `notify_candidate.reason` has no value `CHECK`) through a new `EventRole.ignoredServerNotice`, whether placed clear, decrypted after its grace began or decrypted before its catch-up ranking, and an edit into one never changes a shown notification. (2) DC's unread counts leave it uncounted, so counts and the ledger still agree (PN-T4) and a room whose only new event is such a notice never stays unread; a write of the room's `m.tag` in a transaction recounts the room (`RoomCountUpdate`), since the tag decides what counts. (3) The timeline and thread list read the predicate in the page's snapshot (`TimelinePage.serverNotices`, `ThreadListPage.serverNotices`): the server-notice style shows only in the tagged room, elsewhere the row is hidden and an edit into a notice is ignored. Not changed: the room-list preview (DC 10.3's latest-event pointer) and the search index still read such a message. | The spec's "must be ignored by clients": a notice any member of another room sends was notified, counted and styled as the homeserver's. |
| CR-W5-9 | W5.2, W9.1, W10.2, W11.2 | No frozen API changed (FabricSync, FabricRuntime, FabricPresentation and FabricUI are not frozen targets). `PaginationDemand` gains `threadGap(ThreadGapID, targetReplies:)` and `PaginationResult` gains `threadFailing(ThreadGapID, FailureClass)`; `PaginationController.init(exchange:readers:focus:threads:)` takes a `ThreadLoader`, which `AccountRuntime.paginationController(sender:time:)` builds over the lease's writer, readers and the page exchange's settlement, and `waitingThreadDemands(of:)` reports joiners. `ThreadFill.noProgress` (a page that places nothing and repeats the gap's newer side writes nothing); `RowCursor.threadGapID(_:)`. `TimelineItemID.threadGap(ThreadGapID)`; FabricPresentation's `HistoryGap` (`room(GapID)`, `thread(ThreadGapID)`) is the gap of `SourceContent.gap`, `GapItem.gap`, `OlderHistory.gap` and `PaginationActivity`, `HistoryGap.demand(target:)` picks `visibleGap` or `threadGap`, and `PaginationActivity.after(_:of:)` maps a result. DC 7.4 (demands, "Thread demands" row), DC 8.5 ("Filling") and ES 1.8.5 updated. | No thread gap was ever filled: nothing built a thread fill, so `/relations` was never sent; and a thread view's gap row carried its `thread_gap` rowid as a `GapID`, so scrolling up in a thread asked `/messages` to fill whichever room gap had that rowid, or none. |
| CR-W12-21 | W12.2, W0.5 | Test harness only (no production behaviour, frozen API or BB shape changed). `InstanceVariant` gains `appservice: AppserviceSupport` (`none`, `registered(AppserviceRegistration)`) and `guests: GuestAccounts` (`refused`, `allowed`); `TuwunelConfiguration` renders `appservice_dir` and the registration YAML (written by the launcher beside `tuwunel.toml`, empty namespaces) and `allow_guest_registration` (ES 1.13.1 variant table). `FixtureHTTP` reports every request it answers (path with query, `Authorization`) after its port line (ES 1.13.5). `thirdPartyLookupBehavesAgainstTuwunel` runs against a bridge FixtureHTTP plays and checks the protocol list, the single protocol, and the locations and users by protocol with their forwarded fields; tuwunel answers the reverse lookups by alias and user ID with empty lists by design, so their non-empty decoding is checked against the specification's examples (`thirdPartyReverseLookupsDecodeEveryListedEntry`, weaker oracle; ES 3.1 row updated). | ES 3.1 says `third_party_lookup.yaml` is tested with an appservice registration served by FixtureHTTP; with no bridge the test asserted only empty lists, so a reader that always returned none passed, and the lookups by protocol were never sent. |
| CR-W12-14 | W12.2, W14.7 | No frozen API changed. FabricRichText: `RichInline.inlineImage` replaces its `size` with `kind: InlineImageKind` (`picture(DeclaredSize)`, `customEmote(title:)`), so an emote carries no declared size, which could not survive its round trip through the HTML written with height 32 only (the C97 fuzz corpus checks the round trip); the sanitiser makes an `img` a custom emote exactly when `data-mx-emoticon` is present, whatever its value, keeping a non-empty `title` and dropping the declared size; `HTMLSerializer` writes an emote as `<img data-mx-emoticon src alt title height="32">` with no `width`; `RichInline.customEmote(_:)` builds one from an `ImagePackImage` (alt: body, else shortcode; title: shortcode); `EmojiClassifier.emoji(in:)`. FabricProtocol: `StickerContent(packImage:)` (body: image body, else shortcode; info: image info, else `{}`; url). ES 1.7.2, 1.7.3, 1.7.6 and the `image_packs.md` row updated; PLAN W14.7 wires the sticker picker and the emote autocomplete to these builders and to `ImagePacks`/`ImagePackSuggestions`. | `image_packs.md` requires treating an `img` as an emote if and only if `data-mx-emoticon` is present and sending emotes with `height`; the model dropped the attribute and the title, the serialiser could not write them, and nothing built a sticker from a pack image, while no wave-14 package owned the model change. |
| CR-W12-15 | W12.2, W14.5 | No frozen API changed. FabricPresentation: `StateChange` gains `policyRule(PolicyRuleTarget, ModerationPolicyOutcome)` and `policyServer(UserText?)`; `EventClassifier` shows `m.policy.rule.user`, `.room` and `.server` state events as `policyRule` tiles (`ModerationPolicyTile.of(_:content:)`, with `of(_:rule:)` added; a rule that names no entity, does not decode or was redacted is `.removed`) and `m.room.policy` as `policyServer` (absent when `via` is empty). FabricStrings gains the `statePolicy*` lines that `TimelineText` uses. ES 3.2 rows of `moderation_policies.md` and `policy_servers.md` updated; PLAN W14.5 draws them as system events. | The ES module table requires policy events as state tiles, but the classifier hid them and `ModerationPolicyTile` had no consumer. |
| CR-W12-16 | W12.2, W4.3, W11.4, W14.10, W14.11 | No frozen API changed. FabricAccount: `SignInFlows.signInAsGuest(on:deviceName:)` registers with `kind=guest` under the anonymous scope and returns `GuestSession` (homeserver, user, device, tokens); `M_GUEST_ACCESS_FORBIDDEN` and `M_FORBIDDEN` end as `SignInFailure.methodNotOffered`. FabricSync's `GuestRegistration` is removed (its file is now `PolicyServers.swift`). `GuestSession` is not a `SignedInSession`, so it cannot reach `AccountCreation`: storing a guest as an account needs a guest mode of the account runtime (the account's access recorded in the registry, and the bootstrap items, receipts, read markers, typing, presence and account-data edits a guest may not make kept out), which is left open for an EI design decision (settled by owner decision 13 and CR-W12-19: guests are stored accounts, EI 1.36). FabricUI: `RoomSettings.guests` (`RoomGuests`), `RoomSettingChange.guests` and the form's switch; FabricAppRole reads it with `RoomGuestAccess.read(of:in:)` and writes it with `RoomGuestAccess.command(in:)` (`RoomSettings.init` takes `guests` with no default, so no reader can leave it out; composition test `roomSettingsReadGuestAccessAndQueueItsChange` over the production window). ES 3.1 `registration.yaml` and 3.2 `guest_access.md` rows updated; PLAN W14.11 owns the guest sign-in UI and W14.10 the settings row. | Neither the guest sign-in nor the guest-access setting was reachable: `GuestRegistration` had no caller and `RoomGuestAccess` no consumer. |
| CR-W12-17 | W12.2, W5.4, W7.2 | No frozen API changed. FabricSync: `InviteVisibility.of(inviter:in:)` (`shown`, `hidden(.ignoredInviter \| .invitesBlocked)`) is DC 9.2's one invite predicate; `RoomListOrder` excludes a hidden invite (`ListExclusion.invitesBlocked` added) and takes `accountData` as an input (DC 4.2); `GlobalAccountData` (now package) marks `accountData` at every room with a stored invite when a synced `m.invite_permission_config` turns blocking on or off. FabricNotify: an invite candidate whose invite is hidden is `suppressed(.notApplicable)`, and an `accountData` change at the account withdraws an open invite candidate the predicate now hides with the new `WithdrawalReason.inviteHidden` (code 8). DC 9.2, 4.2 and PN 1.7.1, 1.7.3, 1.7.8 updated. | Blocked invites, and invites from users ignored after they arrived, kept showing in the list and notifying: the predicate covered only ignored inviters, the list never re-evaluated an invite whose summary did not change, and PN read no invite permission. |
| CR-W12-18 | W12.2, W7.1 | No frozen API changed. `sync.sendRoomEvent`'s command import (`SendRoomEventHandler`, now given a `SharedDocumentImport` by `SendPipeline`) queues one `m.recent_emoji` `used(emoji)` edit per emoji the send uses (`RecentEmojiUse`: a reaction's key when it is one emoji; each distinct emoji of a text, emote or notice body in order of first appearance, at most 10; none for an edit), as internal work in the same transaction; the capability test `reactionsAndMessagesSentThroughTheRuntimeUpdateRecentEmoji` submits a reaction and a message to the production `ProcessRuntime`'s inbox and reads the merged document back from tuwunel. `RecentEmojiPatch` drops every element that does not conform to the schema when it rewrites the array (an entry of the used emoji that does not conform starts again at 1) and keeps elements with an emoji Fabric does not recognise. DC 12.1 and 13.3 updated. | No production path recorded a use, so the recents stayed empty unless another client filled them, and the merge kept elements the specification says to remove. |
| CR-W12-23 | W12.2 | No frozen API changed. FabricSync: `RecentEmojiPatch` gains the internal helpers `conformingEntry(_:)` (an element as `recent_emoji.yaml` allows it, or `nil`) and `allows(total:)` (non-negative and below 2^53); the `m.recent_emoji` merge and `RecentEmojiOrder.read` both use them, so the picker's orders hide exactly the elements the merge drops, judged one element at a time, and an entry with a `total` of 0 (which the schema allows) is shown, last in the most-used order. DC 13.3 (`m.recent_emoji` merge row) updated. | The picker's orders and the merge each had their own idea of which elements fit the schema and could disagree about what is shown and what a rewrite keeps. |
| CR-W12-20 | W12.3 | (1) FabricStore (frozen API, addition only): `WriteTransaction.statementSteps`, the SQLite virtual-machine steps of every statement the transaction ran so far (body and projections), beside `projectionSteps`; it decides nothing and lets tests count a chunk's work. (2) FabricSync, DC 16 "Forgotten rooms" (Law 11, DC 17): a forgotten room's events go in bounded passes over `event_room_type` in (type, integer) order (`ForgottenEventsQuery.fromStart`, `ForgottenEventsAfterQuery.after`, `ForgottenScan` in the run's memory), at most 500 rows read per chunk, state rows included, with a confirming pass before the timeline goes; a deleted redaction's `event_ref` is kept by one seek of its own target instead of a read of every `redacted_by` of the room. (3) DC 16 `space_hierarchy_cache`: only pages of spaces the account left or was banned from are pruned (`SpacePagePrune`); pages of spaces never joined stay (DC 9.6). (4) The over-budget state stays `BudgetStanding.overBudget(reached:commit:)` in the compaction record, read through `StorageReport` for settings: BB's storage health row, PLAN's W12.3 row and DC 3's `compaction_state` comment no longer name a `StorageHealth.overBudget(reached:)` case (CR-W12-11 already recorded that no such case exists; over budget is not a degraded state to banner, DC 16 shows it in settings). (5) Tests: one per DC 16 rule that no test could fail before (undecryptable events held, "Keep all encrypted history", the read-position bound, the 30-day window, the pins' relation closure, the greatest `event_nid`, the sync boundary spacing, the hierarchy pruning); `evictedRangePaginatesAgainAndDecryptsLocally` builds the job through `AccountCompaction` over a store of every production module (`EngineFixture` schema `.production`) and checks evicted payloads are gone. | Each of those rules survived its mutation in every compaction suite; a forgotten room's chunk stepped over all of the room's kept state rows twice (the event read and the redaction read), 32 to 88 ms per chunk with 300,000 member rows against the 50 ms chunk budget; the pruning deleted the pages of unjoined intermediate spaces the cache exists for; the docs named a health case the design had already dropped. |
| CR-W11-17 | W11.3, W11.2 | No frozen API changed (FabricPresentation, FabricRichText, FabricUI and FabricAppRole are not frozen targets). ES 1.7.6 edit mentions, as the spec's "Edits of events with mentions" says: an edit's top-level `m.mentions` lists the users the new version mentions that the edited revision does not, in the new version's order, and `room: true` only when `@room` is newly added; `m.new_content` keeps the full set. `ComposerMode.edit` carries the edited revision's `DocumentMentions` (`edit(_:mentions:)`); `MessageItem.mentions` is the shown revision's `m.mentions` (users without duplicates, `room` only when `true`) or its document's pills when it carries none (DC 21.4); `EditableMessage` gains `mentions`, filled by the row's Edit action and by Up in an empty composer; `DocumentMentions` gains a package memberwise initialiser. ES 1.7.6 updated. | Every edit sent an empty top-level `m.mentions`, so a user an edit added was never notified, and the unit test pinned that. |
| CR-W11-18 | W11.6, W7.1, W10.3 | No frozen API changed (FabricNotify and FabricHost are not frozen targets). (1) PN 1.8.2 "update", 1.7.4 step 9, 1.7.8 and PN-T21: `PresentedDecisions.update` keeps the sound and interruption of the revision it replaces when the row is still `pending` with no add recorded (`added_revision` NULL), and stays silent and `.passive` otherwise. (2) PN 1.8.3 step 5: a pending later revision of a row whose earlier revision the OS lists (`added_revision` set) is added `.passive` and silent in the message lane whatever its payload says (`LiveScan.consumePending(_:lane:under:)`), and with the payload's sound in the ring lane (re-alerts). (3) Test only: `FabricHost` passes `HostActivity` as the runtime's `ActivityAssertions` and reports the begin and end of every reconciler pass and sync batch as the event `activity` (PN 4.4 "reconciler passes"). | (1) A sender name or an edit that committed before the reconciler's first add replaced the present with a silent update, so whether a mention or keyword sounded depended on the reconciler's timing (PN-S2's `highlightSounded` failed under load). (2) Without it the kept sound would play a second time when the update was decided between an add and its record (`firstPresentEditedWhileItsAddRunsIsUpdatedInPlaceByTheNextPass`). (3) PN-S4's last-pass point needs every regular pass over before the permission comes back; the host had no observable pass boundary, so the test could not wait for one. |
| CR-W11-19 | W11.6, W7.4 | Test scenario only (no production behaviour, frozen API or BB shape changed): EI `swappedAccountStoreRefused` (C101, ARCHITECTURE 4.2, EI 2.2) is built in `Tests/FabricSystemTests/EI/AccountStoreSwapSystemTests.swift` and listed in W11.6's PLAN row. FabricTestHarness (not a frozen target): `ProxyLogEntry.accessToken` (`String?`, the token the fault proxy already logged from the `Authorization` header or the `access_token` query parameter), so a system test can show that no request carried a given account's credentials. | ARCHITECTURE 4.2 and EI 2.2 name the test for C101 but no package row listed it and nothing exercised two accounts' stores exchanged; the proxy log dropped the token it recorded. |
| CR-W10-8 | W10.3 | Test only (no production behaviour, frozen API or BB shape changed). (1) BB-A4's system variant and EI's C10 `cryptoEffectsAndPositionAtomicAtEveryKillPoint` run in the system suite (`CrashAtomicitySystemTests`) with two rounds at every crash point, each point taken in turn and required to kill a host; the 200-per-point and 1,000-round soaks of the same rounds (`CrashFixture` in `Tests/FabricSystemTests/Backbone/Support/CrashRounds.swift`) stay in `CrashAtomicityLongTests`, which only `scripts/test.sh long` runs. The account writes C10's messages in a second room (in nio's room its own message would read nio's messages up to it and withdraw their notifications, before or after the add, PN 1.8.3), which states `rotation_period_msgs` 1, so every message of the account starts a Megolm session shared with nio over Olm and every round reaches the share and to-device points; a round at a key-upload point first has nio claim 26 of the account's one-time keys, so the next `/sync` starts an upload; a round at the to-device ingest point has nio send at least one message in a new session. C10's invariants gain "presented once" and "no orphan share", read through FabricHost's new `keyShares` probe (`{"states": [code]}`, every `key_share` row's `ShareState`; a row left `pending`, `encrypted` or `withheldRetrying` once no send intent is live is an orphan). BB 11's BB-A4 row and EI's C10 row updated. (2) C55 `nonOwnerProcessIssuesNoSyncRequests` (ES's C55 row, W10.3's PLAN row): the BB-A6 relay (`SyncRelay`) gains an attributing mode that records every `/sync` of a token, with or without `since`, with the pid holding the client end of its connection (`lsof`, which lists open files and never attaches to a process); "proxy counts per token" cannot tell two processes apart, since every host of a root sends the same homeserver URL and token. | Both crash tests existed only as Long soaks, so no default or system run killed a host at `sync.afterStatePart` or checked crypto effects across a kill; C10's rounds without rotation reached the share points only in the first round. C55's test was not written, and BB-A6 counts only overlapping `since`-carrying requests, so a non-owner's `/sync` without `since`, or one that does not overlap the owner's poll, went unseen. |
| CR-W10-9 | W10.3, W9.1, W11.6 | No frozen API changed (FabricRuntime and FabricHost are not frozen targets). (1) The account runtime publishes PN 1.3.2's `yielding(reason)`: `AccountRuntime.run(announcing:)` hands the state to `OwnershipCoordinator` as soon as the run sees the teardown request, and once more as `yielding(.fenced)` when the writer turns out fenced during the teardown, so the coordinator's `stateChanges()`, `agent.sqlite`'s `ownership` code 4 and the host's `ownership` events carry it between `owning` and the state after the release. (2) `FabricHost` writes each answer of its holder probe as the event `holderProbe` (PN 4.4); its reconciler passes are CR-W11-18's `activity` events. (3) `AccountRuntime.decryption` exposes the lease's one `DecryptionService`; the host's `evict` line hands it to the compaction job instead of building a second service. (4) Recorded here: `OwnershipCoordinator.terminate` leaves a holder recorded with role `host` to the holder probe, as it does an `agent` one (PN 4.4; only the test host records `host`, and only its probe can confirm one, so no production escalation changes). (5) Test only: BB-A22's footprint is the agent host's own lifetime maximum (`footprint` line, `proc_pid_rusage` on its own pid) instead of `/usr/bin/footprint` run against its pid, and its handover check is the p95 of 20 launch-to-`owning` samples (the first with the catch-up's backlog in hand, 19 more after the app quits and the agent owns again with a byte-less long poll), as BB 9.1 states the budget. PN-S34's `stopped` case and PN-S41's `softLoggedOut` case wait for a `holderProbe` answer after the clock jump, the agent's `yielding(requested)` then `observing`, and a reconciler pass of each owner run to its end (CR-W11-18's `activity` events), instead of fixed sleeps; BB-A2 and the host's `--ignore-yields` line test read the `yielding` events instead of the unified log, and BB-A3 also checks the agent's `yielding(fenced)`. | The runtime only logged its `yielding` state and the holder probe's answers were not observable, so PN-S34 and PN-S41 waited fixed times for an absence and three tests read the unified log; the evict line's second decryption service had its own ratchet cache and meter beside the lease's; the `host` escalation clause had no record; BB-A22 inspected the agent from outside with `footprint` and judged a p95 budget on one launch. |
| CR-W10-10 | W10.2, W5.2, W9.1 | No frozen API changed. DC 8.6 corrected to agree with EI S7 and the spec: a reply's target is read from the event's clear content only, never from the decrypted payload (whose `m.relates_to` EI removes when it stores the payload, so the "decrypted payload first" branch of `SourceEventReader.replyTarget` could never match and contradicted the spec's rule to ignore a payload copy even without a cleartext one); the branch is removed. Tests: `EncryptedReplyFetchCompositionTests` (FabricAppRoleTests) checks through the production window that a decrypted reply quotes and fetches by ID the target its cleartext relation names, that the cleartext copy wins over a payload copy, and that a payload-only relation quotes and fetches nothing; the lease's key-request tests (`LeaseThreadListDecryptionTests`, `LeaseEventLoaderTests`, `LeasePaginationDecryptionTests`) read the `key_request` ledger of the event's session instead of counting `intent` rows, which the live work runner deletes when it cancels a request with no other own device to ask. | Encrypted rooms are the usual case, yet no reply test used an encrypted event; the intent count raced the work runner (`keyRequests == 1` failed under load). |
| CR-W13-3 | W13.1, W0.5, W0.6, W5.x (EI 1.13), W6.x (DC 6.6, 6.10, 7.3, 9.5, 11.2), W10.3, W11.6, W12.3 | No frozen API changed. (1) Test harness (W0.5, not a product API): the fault-matrix sweep, `FABRIC_PROXY_PROFILE` (`spec-minimum`, `lazy-everywhere`, `hostile`, `skewed-age`): every `TuwunelInstance` runs a `FaultProxy` in front of its server whose profile applies only to requests with Fabric's `User-Agent` (`set_profiles` `user_agent_prefix`, `ProfileClients`), `baseURL` is the proxy and `serverURL` the server; a reserved-port variant (native OAuth) advertises the proxy's reserved port (`TuwunelConfiguration.advertised`, `AdvertisedAddress`, `FaultProxy.start(port:)`); `ProfileSweep.runs(_:)` lets a test whose oracle reads what a profile changes on purpose disable itself for that profile with the reason. The proxy gains the `record` fault (`recordedResponses()`); `HarnessHTTP` takes a `userAgent`. `spec-minimum` no longer removes map entries (`failures`, the users of `device_keys`) or a non-zero one-time-key count and keeps `device_unused_fallback_key_types`, which the spec requires (DC 6.10 updated). ES 1.13.3 updated. (2) `Sources/FabricTestHarness/Seeded/` and `Tests/Peers/seed/seed_large_account.py`: the large account of ES 1.13.1 with its manifest, cached per script hash; ES-B19's backlog is sent by the scenario (nio's encrypted share, the small rooms' members over the raw API); ES 1.13.1 updated. (3) `FabricHost` lines `storageSettings` and `logCanary` (PN 4.3 updated); `SystemScenario` takes a server variant and a host binary. (4) BB 7.6's audit runs `FabricHost` copied into the ad-hoc audit bundle of `bundle.sh --test-bundle --audit --channel release` (7.6 updated). (5) Test names: `overBudgetCompactionDoesNotRetrigger` is `overLimitCompactionDoesNotRetrigger` and `simulatedYearStaysUnderBudget` is `simulatedYearStaysUnderTheStoreLimit` (W12.3's unit test renamed too), because a name holding "Budget" selects the wall-clock suites, so the unit and system variants never ran outside `bench` (PLAN section 0); PLAN, 9.1, DC 16, ARCHITECTURE and DESIGN follow. The simulated year runs at the store level at one thousandth of R1-P13's volume in `unit`, one hundredth in `long` and the full volume on request (DC 16 updated). (6) Fixes the sweep found: EI 1.13, a key upload that carried no one-time keys and learns a count below 25 continues with a replenish (a confirmation asked for beside a live rotation was lost); DC 6.6 and D24, a legacy block whose replayed timeline carries `m.room.create` is complete; DC 6.10, a complete member list whose members fall short of the batch's `m.joined_member_count` or `m.invited_member_count` becomes partial, so an encrypted send fetches the members first (a new direct chat was encrypted without its invited member); DC 7.3 step 2, at the live end an event of `main` that a batch repeats right after unknown events, with an event or a boundary already before it, anchors nothing, so the batch's new events go to the live end (`hostile`: an encrypted room's new events were placed before an event the server repeated at the end of every batch, below the room's notification horizon, and never notified). ES 1.2.1, the coordinator's sleeps on the system clock are `SystemSleep` (FabricNet), a dispatch timer a cancellation releases at once, because `ContinuousClock.sleep` keeps a task and a timer until the original deadline after a cancellation and every exchange cancels its deadline watch when it completes (PN-S28c's accelerated agent, whose sync loop the accelerated watchdog restarts about ten times a second, held about 2,000 such leftovers, and its footprint stepped by 3 MB inside the slope's hour). `joinRateLimitDoesNotDelayMessageSends` reads the coordinator's test clock instead of a wall-clock second. (7) BB-A10's store-failure variants compare the account directory's data files: the ownership lock file records each acquisition attempt's generation (3.2). (8) FabricBench gains `store.fence` (9.1 "Fence check"), the fence check's statement 1,000 times per run on a reader of a real store (weaker oracle: the writer's own check is private to the frozen `FencedWriter`). (9) The integration `hostile` cell hung for days instead of failing: when its time limit cancelled `catchUpProducesOneUIApplicationPerFrame`, the test's frame driver (`PacedFrames.drive`, test support) swallowed the cancellation of its sleep and looped on the main actor for good, so every main-actor test of the process waited with the server slot it held and every test waiting for a slot waited with them, and no time limit could fire. The driver now ends at its deadline and at its first cancellation with `HarnessFailure.timedOut` (`PacedFramesTests`). Behind it: DC 7.3 step 2, a repeated event that directly follows the run's older known neighbour in main counts as standing before the run (a bootstrap chunk that repeated the room's latest stored events, carried the new message and repeated the inert event the server spliced into every batch placed the message below that event, so one of the 300 rooms kept its old preview); DC 11.2, a malformed event kept inert never counts (the spliced event whose content is no object counted as an unread notifying message, `roomsBeforeHeadBodyAppliesHeadFirst` counted two). (10) DC 9.5, `DirectRooms.existing` also finds a direct room whose member list is partial when the server's summary names the user as its one hero and counts two joined and invited members (the `lazy-everywhere` cell: a lazily loaded direct chat looked like no chat with its other member, so opening one would create a second room). (11) Test only: FabricHost's `room` probe gains `own` (the user's own membership code) and `serverJoined` (`m.joined_member_count`); the system tests' join waits read the own membership and the larger of the joined member rows and the server's count, since `lazy-everywhere` withholds the member events of members who sent nothing in the batch, the user's own included, while the response's section still says the user joined. (12) Test tooling: `scripts/test.sh` force-detaches the volumes mounted below a run folder before deleting it (1.5; `runnerDetachesAVolumeAKilledTestLeftMountedAndDeletesItsFolder`): a sweep cell cut off during BB-A10's disk-full test left its image attached, and every later run reported the folder it could not delete. PN-S21 leaves the setup room's own invite out of its counts: the agent may sync between `sharedRoom`'s invite and join, and that invite is rightly posted and withdrawn (it failed the `system` cell with no profile). (13) DC 9.1, `sync.verifyOwnMembership` (FabricSync `Rooms/State/VerifyOwnMembershipKind.swift`, registered by FabricRuntime's `OwnerAssembly`; DC 12.1 gains its row): the targeted read of the user's own member event that the own-membership machine's mismatch row names was never issued, so a room the user joined on another device, whose join reached Fabric in a limited batch without the user's member event (the `lazy-everywhere` `system` cell, PN-S6c), stayed an invite for good. A stream mismatch now queues the read; its membership is applied as definitive while the room still holds what the mismatch saw (`OwnMembershipVerificationTests`, `OwnMembershipRuntimeTests`). Left open for PN and DC: a join learned this way enters `joined` after its batch was placed, so PN's join horizon (1.7.3, "just below the room's live end at the transition") lies above that batch's gap and events; post-join events behind the gap are never candidates and no notification gap fill runs, which keeps PN-S6c failing under `lazy-everywhere` (PN-S6a fails the same way whenever the join reaches the agent only after the night; reported, not changed here). (14) Test oracles the sweep showed reading what a profile changes on purpose, each now reading the profile: `ProfileSweep.age` (harness) says whether a sweep leaves `unsigned.age` out (`spec-minimum`), shifts it (`skewed-age`) or keeps it; PN-S5 classifies its messages by the age Fabric reads (all catch-up without one, PN 1.3.4) and PN-S16's aged invite rings its whole lifetime without one (PN 1.9 "Unknown age"); PN-S54 sits out `spec-minimum`, whose invite after the night is catch-up for want of an age; BB-A4's crash rounds count a summarised candidate as the event's one presentation and, without `unsigned.prev_content` (the join cannot be classified, PN 1.7.3), take the state-part room's batch as its newest 20 items; PN-S48 checks that no muted room gets gap work, allowing the unmuted flush room; PN-S42 accepts a silent update of the earlier message (the sender's display name a lazy server sends later, PN 1.7.8) as no new post. (15) `.build/benchmarks/baselines/Omars-MacBook-Pro.json`: `framework.timelineSeeding` re-recorded (10.77 ms to 12.61 ms). Three runs measured it 15% to 18% above the recorded median while every other engine row was within 10% on a second run; with the five indexes CR-W12-24 added (`receipt_event`, `receipt_thread_root`, `receipt_outbox_event`, `receipt_outbox_thread_root`, `thread_summary_latest`) left out of the schema the same build measured 8% above it, so the rise is the index cost that change accepted, not a W13.1 regression. | W13.1's gates needed a sweep that changes only Fabric's view of the server, a seeded large account, a budget setting the owner's own trigger reads, a canary the audit can find and a fence-check scenario; the sweep's findings are fixed where Fabric was wrong and the profile where it broke the spec. |
| CR-W13-4 | W13.1 (fix round 1), W6.1, W6.3, W7.2, W10.3, W11.6 | Frozen API: `ObservationWindow` (FabricCore, 2.3) keeps its shape; its meaning widens: `continuous(span)` also when `since` came from a response whose machine receipt DC stored with `since` in this boot session (doc comments of 2.3 and the source updated). FabricStore: module `sync` v1 (unreleased, the CR-W2-1 rule; every account-store fixture regenerated, their samples read the receipt back) gives `sync_position` `received_boot` and `received_ns` with their CHECKs (DC 3.2). (1) FabricSync (package): `MachineReceipt`, `ReceiptStamp` and `MachineClock` (`.system(bootSession:)`, `.unavailable`); the final unit stores the response's machine receipt with `next_batch` (`StreamPositionStore.advance(_:to:filterDigest:receipt:in:)`), a continuity loss clears it; `StreamPositionRecord.receipt`, `StreamResponse.receipt`, `SyncEngineParts.machine` (default `.unavailable`); the engine's window from the stored receipt (DC 6.3 step 4); FabricRuntime's owner parts pass the machine's clock with the host's boot session. BB 3.3 and PN-D3, 1.3.4 updated: the receipt is a measurement on the machine's one continuous clock, not a record of how an owner left. (2) DC 9.1: the engine reads the own member state back before the unit's transaction for a stream delta whose section contradicts the stored own membership without an own member event (`RoomStateIngest.needsOwnMembershipRead`, `RoomStateIngest.apply(_:from:readBack:in:)`, `PreparedRooms.readBack(of:)`, `VerifyOwnMembershipKind.read`, `OwnMembershipReading.decided`), so the transition commits with the delta's timeline; a failed read leaves the mismatch to `sync.verifyOwnMembership` as before. (3) DC 9.1's own-join classification gains a third source, the nearest earlier own member event of the same sequence with no gap between (`AdjacentOwnMember.before`), used by PN's `OwnJoinClassifier` and DC's `JoinTerm`; PN 1.7.3: a transaction that places an own member event right before an own join an earlier one placed (`AdjacentOwnMember.after`) raises the horizon to that join once it classifies as the transition, and a gap-fill page doing so ends its gap work at the join (`LedgerPass.lateJoin`). (4) `FabricHost --machine-slept <milliseconds>` (PN 4.4). (5) Tests: the nights of PN-S43 and PN-S55 that span an owner change move the machine's clock (`OvernightRooms.night`, `passNight`, `morningArguments`); profile-aware oracles under `spec-minimum` with their reasons: PN-S14 and PN-S42 (`CenterRecords.waitForEachNotified`: catch-up of unknown age after a window over 120 s), PN-S17 and PN-S18 ring lengths (`CallSkew.agesSent`: a skew has no age to shift); PN-S17's ageless catch-up invite reaches an owner started after the machine slept three minutes; the large catch-up's bootstrap inflation creates the `state` section a server left out (the fault proxy's creating `append`, `JSONRewrite.appendCreating`); the spill test's 5 MB arrive as state changes of a room the user already joined, which every sync shape delivers; PN-S46's `quarantinedMention` stops its rewrite by draining the long poll the rule matched on arrival (`Quarantine.stop(flushing:)`), so the later message's delta is never rewritten and quarantined a second time after the repair verified. (6) PN-S28's 10,000-event variant starts its idle window once the agent posted the last batch's notifications: started at the batch's storage it held that presentation, and one build used 0.25 s to 0.64 s of the 0.6 s budget by where the window fell; an A/B against the W13.1 merge (three runs each, load 4 to 10) found no difference beyond that spread (0.25 to 0.49 s against 0.27 to 0.38 s from the end of the traffic). | W13.1's `spec-minimum` sweep: a server that leaves `unsigned.age` out made every owner change's first response `unobserved` with events of unknown age, so a handover or a crash put events seconds old under the catch-up limits (PN-S3's C3, PN-S4, PN-S43), and a join without `prev_content` or `replaces_state` was never classified, so PN-S52's pre-join history became candidates. The `lazy-everywhere` sweep: a join read back by the deferred intent after its batch was placed set the join horizon above the batch's gap, so PN-S6c's post-join events behind it were never filled or notified. |
| CR-W13-5 | W13.1 (fix round 3), W7.2 | No frozen API changed. (1) PN 1.7.6 and 1.9, W7.2's ledger: an owner kept a live candidate's arrival instant (`LedgerMemory`) only while the candidate waited, so the grace expiry that showed an encrypted invite's DM placeholder forgot it, and the key that later turned the placeholder into a ring counted the ring's remaining lifetime from the key's response (`memory.arrival ?? receivedAt`): so the ring lasted as much too long as the key was late (the `lazy-everywhere` `system` cell: 68.9 s against 59 to 65 s). A shown placeholder now keeps its arrival until it leaves `placeholderShown` or the lease ends (`LedgerPass.settle`, `draftPresent`), one instant per live placeholder shown in the lease; the sound rules, which read the arrival only for waiting candidates, are unchanged (`RingLedgerTests.lateKeyRingAfterItsPlaceholderEndsFromTheInvitesReceipt`, PN-T15). (2) Test harness: `AnswerGate` (`Tests/FabricSystemTests/PN/Support/SyncGate.swift`) holds the owner's next continuation like `SyncGate` and also each answer it lets through (the fault proxy's named `hold`), with faults meant for the held request alone added as it closes; PN-S16 sends the withheld room keys to the server while the batch's answer is held, so the next answer carries them at once and the test lets it through 2 s after the batch is placed, instead of holding 5 s and then waiting for a marker and for nio to send 51 to-device messages, which under load put the keys past the 8 s grace (the placeholders, rightly alerted first, broke the order oracle). PN-S16's malformed event now rides on the batch, as the scenario says (the rule was added after the held request had picked its faults, so it rode on a later response). A run whose keys cannot be shown decrypted within 8 s of the batch is cancelled (`Test.cancel`), not judged. (3) PN-S16a, `lateKeyRingReplacesTheInvitePlaceholderAndEndsFromReceipt`: the keys let through only once the grace's placeholder for the invite was added, so the after-grace order is the product's: placeholder first, withdrawn, the ring after it, ending at PN-S16's times. | PN-S16 failed in the `lazy-everywhere` `system` cell under load (keys after the grace), and no test covered an invite whose key comes after the grace, which hid the ring counted from the key. |
| CR-W10-11 | W10.3 | Test only (no production behaviour, frozen API or BB shape changed). BB-A4's system variant and C10 (`CrashFixture` in `Tests/FabricSystemTests/Backbone/Support/CrashRounds.swift`, run by `CrashAtomicitySystemTests` and `CrashAtomicityLongTests`) gain the oracles their rows name. (1) BB-A4 read only nio's room, so a position stored before a state part's remaining units went unseen: the rooms the state-part rounds join are now read through the reader's `room` and `timeline` probes after the rounds, and each must hold its join's limited timeline (the last 19 of nio's 25 messages and the account's join, the live filter's 20 events) and the 2,502 members of its state parts (2,500 synthetic, nio and the account), all joined; the proxy now adds the synthetic members to every `/sync` continuation that carries the join, not only the first, so the batch a host requests again after a death carries the same state as the one it died in (a replay without them left the room with the server's 2 members, and a settle host can quit before the room's units commit, so the replay may fall to a later round's host). A death at a point reached before the batch's final unit (`sync.afterParse`, `e2ee.afterToDevice(1)`, `sync.afterStatePart`, `sync.beforeCommit`) must leave the stored token at the `since` of the host's last `/sync` (read from the proxy log; the reader's runtime is held, so it sends none). (2) C10's only send oracle was nio's decrypted bodies, and a resend of the same frozen ciphertext under a new transaction ID reaches nio as a replay it reports undecryptable, so a duplicated room send passed; the server's events of the account in its room (`/messages` read as nio, `m.room.encrypted` from the account) must now number exactly the messages it wrote. Checked against both mutations: storing the position with every unit (and dropping `StreamPositionStore.check`) fails BB-A4 on the inflated rooms (0 timeline entries, 0 members) and on the positions at death (`afterStatePart` stored the batch's `next_batch`); a fresh transaction ID per PUT fails C10 with 18 events of the account at the server for 16 messages. Both suites expect `CrashFixture.inflatedRoomCount(perPoint:)` joined rooms, one per round at `sync.afterStatePart` for the round count they run (`syncBatchRoundsPerPoint`: 2 and 200), not a literal: the soak first copied the system suite's 2 and could never pass with its 200 rooms. | A position stored before a state part's remaining units (the room left invited with no timeline) and a send repeated under a fresh transaction ID each passed the crash suites. |
| CR-W10-12 | W10.3, W0.5 | Test and tooling only (no production behaviour or frozen API changed; FabricTestHarness is not a frozen target). The fault proxy's request log holds its last 20,000 requests while entry indices go on, and the system suites took a mark for later `log(since:)` reads from the number of entries `log()` returned: past 20,000 requests that count stays at 20,000, so the mark falls behind and selects earlier requests, and every round fetched and parsed the whole log as one line. BB-A4's 1,200-round soak (`CrashFixture.syncBatchRounds` reads the dying host's `since` from a mark each round) starts two hosts a round, each making several requests, so its log can pass the limit, and around round 600 its test process ran at a full core, where with the mark below it stays near idle and the rounds' time goes to the hosts. The proxy now answers `log_mark` with the index the next request gets (`FaultProxy.logMark()`) and takes `--log-limit` (`FaultProxy.start(upstream:clock:logLimit:)`, default `FaultProxy.defaultLogLimit`, 20,000); `SystemScenario.logMark()`, PN's token refresh test and the agent soak's idle measurement use it (ES 1.13.3). `markAfterTheLogDropsItsOldestEntriesSelectsOnlyLaterRequests` runs a proxy holding 2 entries. | A mark taken from the log's length selected earlier rounds' requests once a long run passed the log's limit, and each read of the whole log made every round slower than the one before. |
| CR-W6-12 | W6.1, W12.1 | No frozen API changed (FabricSync is not a frozen target). DC 6.5: a bootstrap chunk (`BootstrapSyncRequest`, now `init(rooms:presence:attempt:)`) sends the `set_presence` the stream's request of the role sends, read from `presence_outbox` in the chunk's own snapshot (DC 6.3 step 2: the app's choice, `online` until the user chooses), instead of a fixed `offline`. `PresenceRuntimeTests` now decides which `/sync` requests reach tuwunel after the choice: the proxy swallows continuations, and the capability test submits only once the skeleton and every chunk were answered. | tuwunel sets the requesting device's presence from every `/sync` (F-PN9), so each chunk turned a user who chose `online` or `unavailable` offline until the next poll; a chunk answered after the choice's `PUT` made `chosenPresenceSubmittedToTheRuntimeIsPutToTuwunel` read `offline` intermittently. |
| CR-W0-15 | W0.5, W0.1 | Test and tooling only (no production behaviour or frozen API changed). (1) `HarnessPool.withEverySlot(_:)` runs a body while the caller holds every slot, lends it one, and returns them all whether the body returns or throws; `TuwunelInstance.withInstance` takes a defaulted `using:` slot. `tuwunelStartsFromTemplateUnderOneSecond` measures through both, so a failed start or request no longer leaves every slot held and the instance running. (2) The integration suite's engine gate is taken by the trait `.engineGate(.shared or .exclusive)` in the test-function scope Swift Testing runs outside each case's time limit; `EngineFixture.with` and its ledger and media variants only check the task's held mode and fail at once with `EngineGateFailure` (`notHeld`, `heldTooWeakly`). `NetFixture.with` and `SystemScenario.with` refuse a timed test without `reservedServerSlots` with `ServerSlotFailure.unreservedTimedTest`; the suites that lacked the trait carry it (ES 1.13.1). (3) BB 1.6 gains the island `Sources/FabricTestHarness/Process/OwnFootprintIsland.swift` (`ProcessFootprint`, lint L2 list): `BacklogPeak` (BB-A22's backlog and the scaled key import) reads the process's own lifetime maximum of `phys_footprint` in-process, and the long transfer's sampler its current footprint, instead of running `/usr/bin/footprint` on their own pid. (4) `scripts/test.sh profile`, `gui-automation` and `gui-notify` refuse a `--filter` after `--` (ES 1.13.6). | The template-start Budget test returned the slots only on success, so a failure starved every later Budget test of a `--no-parallel` run. Sync-engine tests ran out their limits (251 s against 240 s; the server folder of the failed test was created only after the limit fired) waiting for the engine gate behind crash tests that held it exclusively, inside their limits, and a timed suite without the slot trait waited for slots inside its limit. The harness may not inspect a process with a tool from outside. The runner took `--filter` out of the extra arguments before dispatching, so a filtered `profile` run ran everything. |
| CR-W12-19 | W12.4, W12.5, W12.2, W12.1, W11.4, W9.1, W7.3, W5.3, W4.3, W2.8, W13.1, W14.4 to W14.13, W14.15 | No frozen API changed: FabricJSON, FabricCore, FabricStore and FabricWork keep their shapes, and a guest request outside the module ends with the existing `TerminalReason.rejected` of `M_GUEST_ACCESS_FORBIDDEN`, so no failure case, lane, input kind or signpost is added under 10.5. Owner decision 13 settles the guest mode CR-W12-16 left open: a guest is a stored account, offered only on servers that advertise v1.2 or later. FabricAPI (not frozen): `TokenAccess` (`member`, `guest`) beside `CredentialRead`, whose `token(_:_:_:)` carries it, so FabricAccount's `AccountAccess` maps onto it as stages map onto `SignedOutReason`; `GuestAdmission` (the module's 26 operations, `displayname` the only profile field, the peeking `/events` only; `GuestListedOperation.since` and `isListed(_:on:)` give each entry's version, so removing the display name needs v1.16 and the authenticated media reads v1.12, while the coordinator's backstop applies the v1.19 list) and `RegisterRequest.guestAccessToken`. FabricAccount: registry column `access` (`AccountAccess`: `member`, `guest`, `unknown`; default member; written at creation, changed only `guest → member` by the app through `AccountRegistry.transitionAccess`, which also ends `softLoggedOut(.upgradeInterrupted)`), registry column `replaces` (the guest an upgrade's new-device row replaces: that row becomes `active` only in the one compare-and-set that retires the guest, after its creation transaction committed, also when a crash leaves the creation to be finished; a creation that never committed is undone by `AccountCreation.undo` with `SealingKeyCreator.abandon(_:)`, which 5.4 now lists as no destruction; `CreationRecovery` applies both to every row an earlier process left `creating`, at each app launch before any acquisition, after a failed creation and in `GuestRemoval`, from the creation transaction's own `credentials` row, never touches a creation still running in this process, counts a store as absent only on `ENOENT`, and leaves a row whose store cannot be read for the next read; a guest that is no longer ownable, or no longer a guest because it became a member in place, is left as it is when its replacing row becomes `active`, since the compare-and-set requires the replaced row's access to be `guest`; a member sign-in of a stored ownable guest's user completes as `replacingGuest`, so it replaces the guest in the same compare-and-set; `AccountCreation`'s and `AccountStoreCreating`'s doc comments are corrected to production's order, EI 1.9), a guest's logout steps stored under their own one-byte stage codes 5 to 8 (`StoredStage`), which an older `RegistryJournalRunner` decodes as unknown and never advances, at every read (it would send a guest's `/logout` and drop its leaves); no `min_writer_build` is raised, registry table `pending_guest_leave`, `credentials.access` (an unknown code reads as guest), `AccountCreation.create(for: AccountGrant)` (`member(SignedInSession)`, `guest(GuestSession, GuestName)` whose typed name the app's store step queues as an `edge.profileEdit` intent in the creation transaction, registering `AccountOperationKind<ProfileEditOperation>` in its creation-time `IntentCreator`, `replacingGuest(SignedInSession, AccountKey)`), the `guest_upgrade` journal and `GuestUpgrade` with `GuestUpgradeOutcome` (`whoami` must answer `is_guest: true` before an attempt writes anything, otherwise `notOffered`; a `whoami` without `is_guest` after the answer is a full account, as `whoami.yaml` says; the continuity check before the member token is committed; `answeredOnAnotherDevice(DeviceId)` committed before the new device's account is created, so recovery reads whether the new device's creation transaction committed (its `credentials` row) and either finishes that creation with the guest's retirement or undoes it and continues on the guest's own device; `GuestRemoval`, which the Accounts pane's model calls before the logout journal, resolves that row first during an upgrade, and Remove is unavailable while an attempt or its recovery runs), `RetirementReason.replacedAtUpgrade` (a salvage source of `RetiredStores`; such a guest is the old session of the account that replaced it, removed without the interrupted-upgrade sentence or a resolution step), `RetiredSessionsDriver` composed in member owners with the answer of its offer through `edge.deviceManagement`'s new `answerOldSessions` action (`DeviceBootstrap.record`'s first production caller; `DeviceSessions` marks the old sessions), `SoftLogoutCause.upgradeInterrupted` (every definitive token rejection while a `guest_upgrade` row exists, in both roles), `identity_binding.gate_basis` (`serverMarker`, `localEvidence`), and a guest's logout journal without `/logout` whose only server step leaves the guest's rooms when the user keeps "Leave conversations" on, which is not offered while the store holds a `guest_upgrade` row (the token may already be the full account's). FabricE2EE: a guest's identity gate confirmed locally, an upgraded guest's gate made pending until `e2ee.confirmIdentity` confirms and sets `gate_basis` back to `serverMarker`; a guest sends and answers no key requests (key-request policy `none`); a guest verifies other people's devices by SAS (`m.sas.v1` only, no signature upload, `verified` pins that carry no signature of ours, as `UserIdentityState.verified` now defines), started in a joined direct chat or otherwise by to-device messages; the bootstrap item `heldVerificationsSigned`, in every store (production's evaluation seeds a missing item), signs every `verified` pin that lacks the current user-signing key's signature once `crossSigningReady` is done or declined and the device holds that key (a guest's pins after its upgrade, a member device's pins made before it held the key, salvaged pins, pins verified before an identity reset), and `CrossSigningReadinessLoop` re-checks it after every trust commit even when it is done; a pin whose signature the server refused is recorded in `held_signature_refusal` and not tried again until its master key or our user-signing key changes, and `UploadSignaturesKind` gains a held-pin payload (a pin instead of a flow); `e2ee.salvageRetired` (FabricE2EE `Salvage/`, new: W5.3's row named it, but production had only `RetiredStores` without a caller, no such job and no producer of `ImportSource.retiredStore`) runs in member owners in the app, once per retired store of the user through `retired_salvage` (a cursor per chunk and `done` in the last chunk's transaction, so a kill or a failed chunk repeats and a finished source never runs again), reads each source with that store's own key (the custody check's published key, `query_only` readers), merges its inbound sessions with provenance `imported(.retiredStore)`, copies its `verified` pins where the new store pins the same key or none, only from a store this Mac created (never one retired `copiedFromAnotherMac`; one retired `rolledBack` gives them), and records a source `done` only once its previous owner can no longer commit to it; `importBundle` downloads through the account's `MediaLocator`. FabricNet: a guest token goes only with listed operations, optional-token reads go without it, anything else fails before sending as `rejected(.guestAccessForbidden, status: 403)` with a `fault` log. FabricRuntime (not frozen): `AccessProfile` chosen from `AccountContext.access`; a guest owner keeps every kind and handler but composes no cross-signing driver or readiness loop, backup or secret jobs, identity-gate intent, `/joined_rooms` or `/keys/changes` request, capability or media-config fact, typing, presence or recent-emoji producer; member owners read the user's retired accounts before the first transaction for `RetiredSessionsDriver` and the salvage source, which FabricRuntime implements over `RetiredStores`, `StoreCustody` and `StoreOpening`; a guest owner composes `IdentityGateDriver` and `DeviceKeysDriver` only; the app runs `CreationRecovery` when its runtime starts; an access change re-composes the owner by teardown and re-acquisition under the new `YieldReason.accessChanged` (3.3: `/sync` stopped as for `requested`, the reconciler's last pass run, then `acquiring` again in the same process; weaker than `terminating`, `loggingOut` and `fenced`). FabricSync: held receipts, fully-read marker and marked-unread flag, `direct_held`, absent rooms settled from the own member state, joins by room ID with failures worded from the room's known guest access, invites, removals, bans and unbans through `PUT /rooms/{roomId}/state/m.room.member/{userId}` (`MembershipKind`'s guest variant), a tombstone's successor joined by room ID with the held direct flag copied and no shared-document edit (`MigrateRoomSettingsKind`'s guest variant), a leave the guest itself sent in a room that stopped allowing guests worded as such (a leave another user sent stays a removal), redaction through `PUT /send` on v1.18 servers, thread gaps closed from stored rows or filled through `/messages` within the 10-request budget, the publication of what was held after an upgrade, the `carryHeld` job with `carried_from` for an upgrade onto another device, reading every retired guest store of the user whatever its retirement reason and recording a store only once its previous owner can no longer commit to it; `DirectoryReader+Peeking`'s comment that tuwunel refuses a guest's `initialSync` is corrected (EI T6). FabricMedia: `PreviewPolicy.decide(room:setting:roomSetting:access:links:)` takes the token's access and answers `.skip(.guestAccount)` for a guest; the link cards of W14.5, its only production caller, test it with a guest account; a guest's `MediaLocator` uses the authenticated reads only from v1.12. FabricPresentation: `AccountCapabilities`, the removal consent of a guest whose upgrade is unresolved (the interrupted-upgrade sentence, no "Leave conversations") and that of an old guest session another account replaced, the invite sheet's hint for a guest inviting someone on another server and the confirmation before a guest turns guest access off (ES 1.4.7; drawn by W14.13, W14.10). FabricUI (not frozen): `SignInBackend.signInAsGuest(on:deviceName:)`, `AccountCompleting` over `AccountGrant`, `SignInOptions.guest` (legacy registration usable and v1.2 advertised), `SignInModel.continueAsGuest(name:)` with `SignInWork.guest`; FabricAppRole: `SignInSurface`'s completion and `AppStoreCreation` for the new grants. Tests: the fault proxy's `guest_strict` rule with the module's prose restrictions and `added-in` versions, `upgrade_emulation` with `old_token` (`kept`, `revokedAtAnswer`, `revokedBeforeAnswer`), `upgrade_answer` (`anotherDevice`, `anotherUser`, `stillGuest`, `refused(errcode)`), the `guests: .allowedWithOperator` variant (also used to write a compliant guest leave with tuwunel's `users force-leave-room`) and the `tokenlessReads` variants (`allow_public_room_directory_without_auth`, `require_auth_for_profile_requests`); crash points through account creation (`creation.afterRow`, `creation.afterKey`, `creation.afterStoreFile`, `creation.afterBinding`, `creation.afterCreationTransaction`), the upgrade (`guestUpgrade.beforeAnsweredCommit`, `guestUpgrade.afterAnsweredCommit`, `guestUpgrade.afterJointTransition`) and salvage (`salvage.beforeCommit`); FabricHost's `removeAccount` control line over `GuestRemoval` and its `signIn` control line over the production `SignInSurface.model`. EI T6, T8, T9, S12, 1.1, 1.5, 1.7 to 1.12, 1.14, 1.22 to 1.24, 1.34, 1.36 (new), 3.1, 3.2, 5; DC 5.5, 6.8, 8.5, 9.5, 9.10 (new), 11.5, 12.1, 13.1, 19.2, 21.4; PN 1.3.2, 1.3.3, 1.3.7 (new), 1.4, 1.8.7, 1.11.3, 1.12, 3.2; ES 1.2.5, 1.2.7 (new), 1.3.7, 1.4.2, 1.4.3, 1.4.7 (new), 1.5.8, 1.8.11 (`DeviceSessions`), 1.13.1, 1.13.3, 3.1, 3.2, 4.2, 5.2; backbone 3.1 (registry writers), 3.3 (`YieldReason.accessChanged`), 5.4 (the undo of an interrupted creation) and 10.3 (composition by access) updated. PLAN gains W12.5 (account creation recovery, retired-store salvage, the old-sessions offer and `heldVerificationsSigned` with its refusal record and held-pin payload, which serve every account) and W12.4, which depends on it; W14.4 to W14.13 depend on W12.4 (W14.11, which draws the old-sessions offer, on W12.5 too), W14.5 tests the guest's link cards, W14.11 tests the guest sign-in pages and the guest's first run over W12.4's sign-in model, and W14.15 checks every surface with a guest account selected; W13.1 depends on neither. | `GuestSession` could not become an account (CR-W12-16), so a guest's rooms were lost at quit, the agent could not notify for it, and requirement 6 (all of v1.19) was unmet for `guest_access.md`. tuwunel lets a guest call almost everything (EI T6), so only Fabric can keep a guest within the module; tuwunel cannot upgrade a guest (EI T7) and keeps old tokens (EI T8), so the upgrade must check what the server did and survive a rejected guest token in either role. A guest has one device and no self-signing key, so it has no one to ask for room keys; the module's list grew by version (v1.12, v1.16), so what a guest uses follows the server's version; `PreviewPolicy` has no production caller before W14.5's link cards, so its guest test lives there; and reusing `yielding(requested)` for an access change would have recorded another process's request that never happened. A kill between an upgrade's new-device account and the guest's retirement left two owners of one user, recovered as an in-place upgrade, without salvage; the module lists the state write for every event type, so membership changes of others and removing a room photo are allowed to guests; nothing in production reached a guest sign-in before this package; a server whose `whoami` leaves out `is_guest` would have made recovery read any interrupted attempt as an upgrade; and a guest's local verifications were `verified` pins that no user-signing key ever signed. Production renames a new store into place before it writes the binding and the credentials, so reading a new device's tokens from the store file's existence would have activated a device with none; a raised `min_writer_build` is checked only when a database opens, so it would not have stopped an old agent already running; removing a guest while its upgrade was unresolved could have made the full account leave every room; and a member device's verifications made before it held the user-signing key were never signed either. The salvage that every recovery relied on did not exist: no `e2ee.salvageRetired` job was registered, `RetiredStores` had no caller, `RetiredSessionsDriver` was never composed and `ImportSource.retiredStore` had no producer, so neither a guest's upgrade nor a member's "Sign in again" after a revoked device carried keys over. A guest that its custody check retired was never acquired again, so its new device's committed row, the only copy of that device's tokens, would have stayed `creating`; nothing in production finished or undid any `creating` row at all, although its comments promise the next launch does; a new device's store that could not be read had no rule, so it could have been undone with the tokens in it; a sign-in through Add Account as the guest's user made a second ownable row of that user; pins copied from a store that came from another Mac would have been taken as this Mac's own evidence; removing the guest store an upgrade replaced would have shown the interrupted-upgrade sentence; and a signature the server refused would have been uploaded again at every trust commit. |
| CR-W12-30 | W12.5, W12.4, W11.4, W10.3, W9.1, W7.3, W5.3, W4.3 | (1) FabricStore (frozen W0.3) gains `FilePresence` (`present`, `absent`, `unknown(StoreFailure)`: only `ENOENT` from looking for a path is absence; any other failure maps to `io(code: 3338)`, SQLite's access code, through the internal `FileOperation.lookUp`) and `SchemaVersion.second`; `StoreOpening.openReaders` answers `.missing` only for `ENOENT` and throws the lookup's failure otherwise. FabricAccount's `StoreBindingReader` and `StoreCustody.check` (a failed lookup is `undecided(.binding(.store(_)))`, never `retired(.storeMissing)`) and `RetiredStores` (`RetiredStorePresence.unknown`, still a salvage source) decide absence the same way. (2) Account creation recovery (EI 1.9): `CreationRecovery` (FabricAccount `Login/`) with `LiveCreations` (one set per `RuntimeEnvironment`, `creations`), `CreationResolution`, `CreationRecoveryOutcome`, `CreationLeftReason`, `CreationUndoFailure`; `AccountCreation(stores:recovery:)` registers each creation as live from before its row until `create` returns, resolves a failed creation's own row at once (a creation that failed after its creation transaction is finished and `create` returns the account), and reaches `creation.afterRow` and `creation.afterKey` (`AccountCreationFailure.injected`); `SealingKeyCreator.abandon(_:)`; `CredentialsRecord.exists(in:)`. A `creating(creatingKey)` row is read like any other (its store answers `ENOENT` in production, so it is undone as EI 1.9's table says, but a store that is there is never deleted unread). `ProcessRuntime.run()` in the app role runs `RuntimeEnvironment.creationRecovery` before the account loop and reports to `RuntimeEnvironment.creationRecoveries` (`CreationRecoveryObserver`, nobody in the roles; the test host's `creationRecovery` event). `AppStoreCreation` moves from FabricAppRole to FabricRuntime (`Account/Creation/`) and reaches `creation.afterStoreFile`, `creation.afterBinding` and `creation.afterCreationTransaction`; FabricUI's `SignInComposition` builds the sign-in model, its flows and its completion for `SignInSurface` and for FabricHost's `signIn` line; `StateModel.change(from:)` lets a viewless driver wait for a form's state. (3) PN 1.3.2: `YieldReason.retired` (its `syncStop` is `.requested`, its `finalPass` `.run`, byte-less `/sync` requests cancelled): a process that owns an account the registry retires (a revoked device, EI 1.11) yields it, so a new store's salvage sees no owner left and the retired store stops changing. (4) EI 1.5: module `e2ee` version 2 adds `held_signature_refusal` and `retired_salvage` (one schema-only step from version 1; fixture `e2ee-v2`), which FabricSync's `StorageReport` counts as `crypto` and `bookkeeping`; `BootstrapItem.heldVerificationsSigned` (code 8, seeded by every evaluation). (5) EI 1.12, 1.24: `HeldVerifications` (`standing(of:in:)`, `startSigning`, `recordRefusal`), `HeldVerificationsDriver` in member owners' first transaction with `RetiredSessionsDriver`, `CrossSigningReadinessLoop` watching for the whole lease and re-checking the held item after every trust commit once `crossSigningReady` is settled (a done item whose condition fails returns to `pending`); `UploadSignaturesPayload.subject` (`flow`, `heldPin(HeldPin)`; payload version 2), `UploadSignaturesKind(device:sender:flows:creator:)`: a refused or invisible signature is reported to its flow or recorded as the held pin's refusal and the intent ends succeeded either way (a failed head would hold `.serial(.signatureUploads)` and every later flow's and re-signing's upload behind it), a held pin whose signing became moot before its turn (`SignatureBuilder.buildHeld` fails `keyChanged` or `keyNotHeld`) ends succeeded without an upload, and one that cannot be signed (`unsignable`, a held key whose material makes no key included) records its refusal and ends succeeded, so neither holds the lane, and a confirmed held one is merged into the stored master key object (`CrossSigningKeys.adoptSigned`) before the user's keys are queried again, so it is never uploaded twice; `TrustSource.identifier(of:)`. `AnswerSecretRequestsJob` decides a secret request only once the own device list is fresh and no flow of this device with the requester is open, since a new device asks as soon as its MACs pass, before the verifying device's signature of it is read back. (6) EI 1.11: FabricE2EE `Salvage/` (`RetiredSalvageSources`, `SalvageSource`, `SalvagedPins`, `SalvageSourceOpening`, `RetiredSalvageRecords`, `SalvageState`, `SalvageProgress`, `SalvageRetiredJob` with `salvage.beforeCommit(k)`), `IdentityPins.adoptVerified`; FabricRuntime's `RuntimeSalvageSources` and `RoleLock.probeOwnerLock(of:)` (`OwnerLockProbe`), `LeaseParts.salvage`, `RetiredStores.init(accounts:)`. (7) EI 1.12, ES 1.8.11: `DeviceManagementCommand.answerOldSessions(OldSessionsAnswer)` (payload version 2), recorded by `DeviceManagementHandler` with `DeviceBootstrap.record`; `DeviceBootstrap.rows(in:)` for write transactions; FabricRuntime's `OldSessionsOffer`; `DeviceSessions` moves from FabricAppRole to FabricUI over any `AccountOperationRunner` and `CommandSubmitter`, marks `DeviceSession.origin` `.oldSessionOfThisMac(serverListsIt:)` (adding an old device the server no longer lists) and answers the offer (`DeviceManaging.answerOldSessions`), which `SessionsModel` calls with `removed` after a successful sign-out that included an offered old session and left none the server still lists (one it no longer lists counts as removed, EI 1.12 T9, so they may go one at a time) and with `declined` from `declineOldSessions` (`SessionsActivity.decliningOldSessions`, `SessionsNotice.oldSessionsKept`), its lists dropping the old-session marks once it answered; `OwnerOperations`, `OwnerAccess` and `CommitWait` move from FabricAppRole to FabricRuntime. (8) FabricHost: `signIn`, `sessions`, `signOutSessions`, `answerOldSessions` lines, `keychain` state `awaitingUser` (reads wait, a `keychain` event names the waiting item), the `creationRecovery` event, probes `retiredSalvage`, `pins`, `heldRefusals`, `verificationFlows`, `secretRequests`, `ownSecrets`, `devices`, and `megolmSessions` with each session's provenance and backup mark; `SystemScenario.anotherMac(named:)` gives the system tests further roots. | PLAN W12.5's build notes and acceptance tests: production decided absence with `FileManager.fileExists`, which is false for `EACCES`, so a store behind a folder without search permission read as missing (and would have been undone, or retired `storeMissing`); nothing finished or undid a `creating` row; the host had no way to sign in through production; an account retired while owned stayed owned until the process quit, so its salvage could never be recorded `done`; and the held signing, the salvage and the old-sessions answer did not exist. Building the tests found three defects in earlier packages, fixed here: a refused signature (a flow's, and so a held pin's) failed at the head of the signature lane and held every later upload (another flow's, an identity reset's re-signing), a confirmed held signature was uploaded again when a trust commit came before the user's keys were read back, and a new device's secret requests were refused when they reached the verifying device before its signature of the new device was read back. Review found that a held pin whose keys changed while it waited on the lane failed at its head the same way, and that the window's sessions model never answered the old-sessions offer (only the host line did), so a removed old device stayed listed. |
| CR-W10-13 | W10.2, W11.3 | No frozen API changed (FabricPresentation and FabricUI are not frozen targets). ES 1.8.6 rule 11 now agrees with DC 12.1 `sync.typing`: `TypingPolicy` refreshes a continuing typer on the first keystroke `refresh` (6 s) after the last start, derived from DC's 10 s server timeout (`PublishTypingKind.serverTimeoutMilliseconds`) less `refreshLead` (4 s), instead of every 20 s; and `ended(at:)` sends the stop whenever a start was sent, at once, instead of dropping it when the send or clear came within 4 s of the start. The 4 s spacing now holds only for starts (counted from the notification before). DC 12.1's typing row cites the rule. Tests: `TypingPolicyTests` (`continuousTypingIsRefreshedBeforeTheServerTimeoutRunsOut`, `sendOrClearRightAfterTheStartAlwaysSendsTheStop`, `sendRightAfterARefreshSendsTheStop`, `endingWithoutAnAnnouncedStartSendsNothing`, `startAfterAStopKeepsTheSpacing`), `ComposingSignalsTests` (`sendRightAfterTheFirstKeystrokeStopsTyping`, `clearRightAfterTheFirstKeystrokeStopsTyping`, `continuousTypingInTheComposerIsRefreshedBeforeTheServerTimeout`, on a test clock through `ComposerConfiguration.now`) and `ComposingCommandsTests.sendRightAfterTheFirstKeystrokeRecordsTheRoomsTypingStateAsStopped` (production composition). Test support: `TypingPolicy` gains `serverTimeout` and `refreshLead`; `ComposerControllerFixture` takes a `ComposerSignalClock`, `RecordingSignalSink` is added, and `AppScene.waitForTypingState` takes the expected state. | A stop dropped within 4 s of the start left other clients showing the user as typing until the server's timeout after the message arrived, and a 20 s refresh against a 10 s timeout made a user who keeps typing disappear for about 10 s between refreshes. |
| CR-W0-16 | W0.5 | Test only (no production behaviour or frozen API changed). BB 1.6's row for the island `Sources/FabricTestHarness/Process/OwnFootprintIsland.swift` also holds `TransientPages.touchAndRelease(bytes:)` (maps anonymous pages, writes every byte, unmaps them; typed `TransientPagesFailure`). `ProcessFootprintTests.lifetimeMaximumKeepsAPeakThatWasFreedAgain` reads the high-water mark through `BacklogPeak` around a 128 MiB transient mapping and asserts that the current footprint afterwards lies at least 64 MiB below it. | The test freed a Swift array, which the system allocator kept cached, so the current footprint stayed at the peak and a reading that returned the current footprint as the lifetime maximum still passed; nothing checked that `BacklogPeak` (BB-A22's backlog, the scaled key import) catches a short peak given back within a pass. |
| CR-W11-21 | W11.6, W10.3, W0.4 | Test only (no production behaviour, frozen API or BB shape changed). PN-S34's `stopped` case, BB-A2 and BB-A11's full variant freeze the owning agent through `QuietStop` (`SystemHost.stopHoldingNoLock`, as BB-A3 and C55 do) instead of a bare `SIGSTOP`, so the agent is frozen only at a moment it holds no write lock of `registry.sqlite`, `agent.sqlite` or the account's `store.sqlite` and `inbox.sqlite` and no `flock` on `app.lock`. The retry loop moves to `QuietStop.stop(_:holdingNone:timeout:)` over a `ProcessController`, and `QuietStopTests` checks it against the system's `sqlite3` holding `BEGIN IMMEDIATE`: a holder that keeps the lock is left running and the stop throws, a holder that releases it is frozen with every lock free, and a `flock` on the role lock by another open file description counts as held. The holder waits out the probes that watch it, which take the write lock for a moment themselves: a separate `sqlite3` run puts the database in WAL mode with its table first (switching the journal mode upgrades a read lock, which SQLite refuses at once, without its busy handler, while a probe writes), and the holder runs with `-bail` and `PRAGMA busy_timeout = 30000` before its `BEGIN IMMEDIATE`, so a holder that fails is seen gone at once; `holderTakesTheWriteLockOnceAnotherWriterLetsGo` checks that a holder asking while another writer holds the lock takes it once that writer lets go. | An agent frozen inside a write transaction of `agent.sqlite` made the app launched next fail startup with `agentStore(busy)` after 5 s (exit 70); PN-S34 failed this way once under load. |
| CR-W12-44 | W12.1 | No frozen API changed (FabricAppRole is not a frozen target). ES 1.10: `app.scroll10k`'s `ScrollRun` moves the clip view by the time between the refresh dates of the bench `FrameMeter` (`refreshDate`, set before each refresh's handler runs) and ends at the first refresh dated `pacing.run` after its first, instead of reading the uptime clock in its frame; `FrameMeter.init(base:pace:)` takes a `RefreshPace`: `.displayLink` (each refresh dated at its start, the bench bundle, same behaviour as before) or `.fixed(RefreshPeriod)` (each refresh dated one period after the previous, for hand-driven test frames; `RefreshPeriod(milliseconds:)` refuses zero with `RefreshPeriodError.zero`). Later passes of one refresh carry the same date, so they no longer move the clip view by the few microseconds between passes. | Under load a hand-driven 300 ms scroll got too few refreshes and `PerfScenarioTests.scrollReportsRefreshIntervalsAndWorkWhileScrolling` failed; dated refreshes make the test's run a fixed number of refreshes without weakening what it checks. |
| CR-W4-9 | W4.4, W12.1, W3.1 | (1) FabricStore (frozen API, addition only): `InputKind.serverFacts` (2.3), marked at account scope by the transaction that records a server facts refresh; no projection declares it. (2) ES 1.2.5 as built: the `edge` account-store module (FabricRuntime `EdgeModule`, v1, one-row table `server_facts` holding the `ServerFacts` JSON; registered after `notify`, created in existing stores by the catalog's create step) with `ServerFactsRecord` and `StoredServerFacts`; the refresh runs as the supervised owner loop `ServerFactsLoop` in either role (acquisition, wake after 1 hour of awake time, the app's 6-hour timer; transaction origin `edge.serverFacts`) instead of a deferred job; FabricSync's `StorageClass` counts `server_facts` as bookkeeping (DC 16's per-class report); FabricMedia `MediaRepository.useEndpointGeneration(_:)`; FabricAppRole `AccountMedia` takes the facts the surface read at open and runs `ServerFactsFollower`. | Nothing in production fetched, persisted or read the server facts, and `AccountMedia` always passed `generation: .unknown`: on a v1.11 server an `M_UNRECOGNIZED` from an authenticated download fell back to the legacy endpoint, and on a legacy-only server every process start wasted one request before the fallback learnt the legacy family. A deferred job would have held the one-chunk-at-a-time drain while its reads waited for a path. |
| CR-W12-24 | W12.3 | (1) FabricStore: module `sync` v1 (unreleased, the CR-W2-1 rule; every account-store fixture carries the new indexes) gains `receipt_event ON receipt (event_nid)`, `receipt_thread_root ON receipt (thread_root_nid) WHERE thread = 3`, `receipt_outbox_event ON receipt_outbox (event_nid)`, `receipt_outbox_thread_root ON receipt_outbox (thread_root_nid) WHERE thread = 3` and `thread_summary_latest ON thread_summary (latest_nid)` (DC 3.4). (2) FabricSync, DC 16 "Deleted rows" (Law 11, DC 17): `EventPurge` asks whether a kept receipt, threaded receipt, own marker, own thread marker, thread summary's latest reply or the fully-read marker names a deleted event by one seek of that event per table (`EventReferenceProbe`, `RoomEventReferenceProbe.fullyRead`, both hot), for eviction and forgotten rooms alike; `RoomEventReferenceQuery` keeps only the pins' room reads (`latestEvent`, `outgoing`). The seeks run after the purge statements, which delete a thread's summary and order with its root, so no probe asks for a thread rooted at the event (the former `threadRoot` and `threadSummaryRoot` could never hit). (3) Tests: `forgottenRoomChunkCostDoesNotGrowWithTheReceiptsOfItsMembers` and `evictionChunkCostDoesNotGrowWithTheReceiptsOfTheRoomsMembers` (6,000 extra receipts change no chunk's virtual-machine steps), `eventReferenceProbesSeekTheirIndexes`; `evictionKeepsTheEventReferenceThatOneKeptRowNames` and `forgottenRoomKeepsTheEventReferenceThatOneKeptRowNames` (one test case per naming column, each failing when that column's probe is removed) and `forgottenRoomReleasesAThreadWhoseOnlyNameIsItsOwnSummary`; `messagesOfAChunkWhoseCommitFailedAreDeletedBeforeTheTimeline` (a forgotten-room chunk whose commit fails after `ForgottenScan` moved on, the same job instance drained on, CR-W12-20's confirming pass) and `forgottenRoomKeepsTheEventReferenceOfARedactionItsKeptStateNames` (CR-W12-20's redaction seek), each failing under its rule's mutation. | Every chunk of a forgotten room or an eviction read every receipt, own marker and thread summary of the room (`RoomEventReferenceQuery.integerNames`) to learn which of at most a few hundred events they name, so a chunk's cost grew with the members holding a receipt; and CR-W12-20's confirming pass and redaction seek could each be removed without any test failing. |
| CR-W5-10 | W5.3, W12.1 | No frozen API changed (FabricAccount and FabricAppRole are not frozen targets). FabricAccount: `SessionWatch` (`session(of:) async -> DeviceSessionStanding`, `sessionEnd(of:) async -> DeviceSessionEnd?`) with `DeviceSessionStanding { case exists; case ended(DeviceSessionEnd) }` and `DeviceSessionEnd { case retired(RetirementReason); case loggingOut; case removed; case notSignedIn(AccountStage) }`, implemented by `RegistrySessionWatch(registry:signals:)` (the registry read now and at every `accountsChanged`; an unreadable registry ends no session); `AccountDeparture.init` takes `session: any SessionWatch`; `DepartureRefusal` gains `sessionAlreadyEnded(DeviceSessionEnd)`. `depart` refuses an account whose session already ended, races the runner against the watch, and enters the journal when the operation succeeded or when the registry shows `retired(.deviceRevoked)` or `loggingOut` while it ran or after it ended unrecorded; another end of the session while it runs is `stayed(.notOwned)` (EI 1.34 "Account departure"). FabricAppRole: `OwnerOperations.run` cancels (removes) an account operation's failed intent once it read the failure; `follow` (identity operations) is unchanged (EI 1.34 "Failed account operations", C54). | After `logout_all` or `deactivate` succeeded on the server the token is dead, so an owner that yielded or a store retired before the engine recorded the success left the intent pending (or parked `signedOut` on the resend), the runner waited forever or reported a failure, and the consented wipe never happened. A failed account operation stayed the failed head of `.serial(.accountSecurity)` with no Retry or Cancel anywhere, so every later account and identity operation waited behind it. |
| CR-W5-11 | W5.3, W0.4 | `FabricWork` (frozen W0.4) gains one package read: `IntentRecords.lanePlace(of: IntentHeader, in: borrowing ReadTransaction) throws(StoreFailure) -> LanePlace` with `LanePlace { case head; case queued }` (`queued` when a pending, awaiting, parked or failed row of the header's serial lane has a lower `lane_seq`, over the `intent_lane_order` index; an independent row is `head`); nothing in the engine changes. FabricAccount (not frozen): `OwnerOperationEnd` gains `interrupted(OperationDelivery)` with `OperationDelivery { case held(OperationHold); case mayHaveLeft }` and `OperationHold { case notWritten; case awaitingUser; case queued }`; `DepartureOutcome` gains `journalEnteredUnconfirmed(AccountStage)` and `sessionEndedElsewhere(DeviceSessionEnd)`, which replaces `stayed(.notOwned)` for a session that ended otherwise while the operation ran. `AccountDeparture.depart` cancels the runner when the watch sees the session end and awaits its answer (the registry is read again when the runner ends first), and counts `retired(.deviceRevoked)` or `loggingOut` as the departure only after a request that can take effect may have left (`journalEnteredUnconfirmed`); `journalEntered` means a recorded success. FabricAppRole: `OwnerOperations.run` and `follow` answer `interrupted` when their task is cancelled before the intent ended, read from the row after the cancellation, never apply a sheet answer given after it, and `run` writes no intent once cancelled; `DeviceSessions` and `SecurityGateway` show `interrupted` as the cancellation they showed before (EI 1.34 "Account departure"). | CR-W5-10 entered the journal whenever the registry showed the device destroyed while the operation ran, even while its intent was parked for the user's answer to a UIA challenge or queued behind another account operation, when nothing it sent could have taken effect: another device or an administrator removing this one wiped local data and reported a deactivation or "Sign out everywhere" that never happened, and `journalEntered` could not tell a recorded success from a device destroyed some other way. |
| CR-W7-15 | W7.2, W3.4, W6.3 | No frozen API changed. Amends CR-W7-14's "Not changed" (DC 9.9, 10.3, 10.4, 11.2, 14.2). (1) The room-list preview applies `ServerNoticeRoom`: an `m.server_notice` message in a room without the `m.server_notice` tag, clear or decrypted, is not a latest-event candidate (`LatestEvent`), and an edit into one is ignored, the candidate keeping its own content, as the timeline shows it; FabricSync (package, not frozen): `LatestEventInput` gains `serverNotices: ServerNoticeRoom` (its `init` takes it) and `LatestPreviewBasis.message` carries it; `LatestEventReading` reads it from the room's stored `m.tag`. Since DC 10.4's bump types are 10.3's candidates, such a notice no longer bumps the room's activity key. A transaction that writes the room's `m.tag` finds the pointer again by the bounded scan from the newest item (`RoomSummary`), so tagging the room shows its newest notice and untagging it returns to the message before, in the tag's own transaction. (2) The search index keeps indexing such a message (DC 14.2 states why: a hit shows plain text and its room, never the server-notice role; the index already holds messages the timelines hide at read time; server search returns the same events; an index depending on room account data would re-examine a room's history at every `m.tag` write). (3) DC 11.2 now states which surfaces apply its table and its server-notice row. | The preview showed a message the timeline hides (a room whose timeline and counts show nothing new previewed another member's "server notice"), and the docs said DC 11.2's server-notice row governed the room list while the code did not apply it there. |
| CR-W7-16 | W7.2 | No frozen API changed. PN 1.7.6 and 1.9 "Encrypted DM", as fixed for PN-S16: the owner's `LedgerMemory` keeps a live candidate's arrival instant while it waits behind its placeholder (`placeholderShown`), and forgets it only when the placeholder is replaced, updated or withdrawn (before, presenting the placeholder forgot it). A key that comes after the 8 s grace and reveals a call invite then rings for remaining = min(lifetime, 120 s) − min(clamped age, 10 s) − time since the invite's receipt, and `ends_at` is the homeserver's time at the key's transaction plus that remaining, which is the invite response's `Date` plus the Start row's remaining. Sounds are unchanged: a placeholder's later update is silent and never reads the arrival. Not changed: an invite inherited from a previous owner, or a catch-up invite, has no remembered arrival, so a key after its placement still counts from the key's transaction (no receipt instant is persisted). | With the arrival forgotten, `callInvite` fell back to the key response's receipt, so a late key rang the full remaining lifetime from the key's arrival: PN-S16 under load (keys after the grace) rang 68.9 s instead of 59 to 65 s. |
| CR-W8-8 | W8.2, W8.3, W9.1 | No frozen API changed (FabricE2EE and FabricRuntime are not frozen targets). EI 1.27 "Creating a version": `enableBackup`'s step 6 (`check(.winnerKey)`) no longer ends `backupKeyUnavailable` on the first read of `m.megolm_backup.v1` that finds no copy of a concurrent winner's key under the entered default key; it pauses (`drain`, whose readiness wait is `BackupProgressWaiting.awaitSyncedBackupKeyChange(within:)`: a commit that leaves another synced `m.megolm_backup.v1`, or the bound on the continuous clock) and reads again, `WinnerKeyWait.standard` = 2 s pauses and 15 reads, counted in the payload (`BackupFacts.winnerKeyLooks`, absent in older payloads and read as 0); only after the last read does it end `backupKeyUnavailable`. An `enableBackup` whose first read found a version (another device's create landed first) skips the read-back after a create (`check(.backupAfterCreate)`), which failed it `localFault` for want of a created version, and adopts that version through step 6. The program gains two checks for a version that loses late (a device that read no version before ours existed creates a later one): `check(.stillWinning)` (step 7, before `adoptBackup`) and `check(.backupKeyStored)` (step 9, after the key write; the preference becomes step 10 and the end step 11) read the current version again (and, at step 9, `m.megolm_backup.v1`); another version current sends the operation back to step 5 with it as the winner (`OperationFlow.yieldLate`), and a key overwritten under the default sends it back to step 8 (`overwriteRounds`, at most five, then `concurrentEditing`). `IdentityOperationContext` gains `winnerKeyWait` (default `.standard`) and `BackupRowWaiter` takes the lease's `TimeSource`. Tests: `enableBackupLosingToAWinnerThatStoresItsKeyLaterAdoptsTheWinner`, `enableBackupFindingAVersionJustCreatedElsewhereAdoptsItOnceItsKeyIsStored`, `enableBackupWhoseVersionIsSupersededBeforeAdoptionYieldsToTheLaterVersion`, `enableBackupWhoseVersionIsSupersededAfterItsKeyWriteYieldsToTheLaterVersion`, `enableBackupWhoseKeyIsOverwrittenAfterItsReadBackStoresItAgain`, `enableBackupLosingToAWinnerWhoseKeyNeverArrivesEndsAfterItsLastRead` (IT), `BackupRowWaiterTests`, `payloadWithoutWinnerKeyLooksDecodesAsNoReadYet`; `sessionsOfTheCurrentGenerationAreNotHeldInAnotherVersion` closes the held-count gap; the integration harness's `InterleavingSender` runs `after` hooks on a definitive rejection (a 404) too. | Two devices enabling the backup at once: the loser's step 6 ran before the winner's step 8 wrote its key, so the loser ended `backupKeyUnavailable` while the server held the winner's version, or, when the winner's create came before the other device's first read, `failed` (`localFault` at step 4); and when one device's create and read-back both fell between the other's first read and its create, both versions stayed and both devices succeeded on different ones; the two devices did not end on one version as C73 requires (`simultaneousBackupEnableYieldsOneVersion`). |
| CR-W8-10 | W8.2 | No frozen API changed (FabricE2EE is not a frozen target). EI 1.27 "Creating a version", `WinnerKeyWait`: a pause ends early only on a commit that leaves a synced `m.megolm_backup.v1` other than the copy held when it began; a commit that leaves the document as it was (another account-data type such as `m.direct`, room account data, the same content stored again) is weighed and the pause keeps going to its bound. `BackupRowWaiter.init(readers:feed:time:looks:)` gains `looks: @Sendable (SyncedBackupKeyLook) -> Void` (default: nothing; the production composition passes nothing), told the verdict of every re-read during a pause, `SyncedBackupKeyLook { case unchanged; case changed; case unreadable }`, so a test can learn that a commit was weighed and did not end the pause. Tests: `commitsToAnotherAccountDataTypeLeaveThePauseRunningToItsBound`, `storingTheSameBackupKeyAgainLeavesThePauseRunningToItsBound`, `changedBackupKeyAfterAnUnrelatedCommitEndsThePause` (`BackupRowWaiterTests`). | No test caught a pause that any account-data commit ended: with sync running, ordinary account-data traffic would end each 2 s pause at once and spend the 15 reads in a few seconds, so the loser of a concurrent `enableBackup` would end `backupKeyUnavailable` again (C73). |
| CR-W8-11 | W8.3, W9.1 | No frozen API changed (FabricE2EE and FabricRuntime are not frozen targets; FabricWork's `JobMarks` is used as it is). (1) EI 1.27 "at acquisition": the owner's first fenced transaction (`OwnerParts.firstTransaction`, after the identity gate and the bootstrap checklist) requests `e2ee.readBackupVersion` through `BackupVersionReads`, in both roles (one live read absorbs repeats). Before, only an `m.key_backup` change (`BackupPreferences`) and the backup jobs' `M_WRONG_ROOM_KEYS_VERSION` asked for it, so a lease kept whatever version an earlier lease had read. A guest owner creates no version read (EI 1.36): once W12.4's `AccessProfile` is on develop, the request belongs to `firstTransaction`'s member branch. (2) EI 1.30, a bundle that arrives after its join: `HistoryBundles.joined` records every reported join from an invite for 24 hours of the homeserver's clock (`BundleJoinWindows`: durable `job_mark` rows of `e2ee.importBundle` whose item is the room ID and the inviter's ID and whose priority is the join's time in milliseconds; a later join from the same inviter replaces the record), and `RoomKeyBundleConsumer` reads that record when a bundle arrives; `e2ee.importBundle` removes records older than 24 hours. DC forgets the inviter once the join deletes the `room_invite` row, so EI keeps the record itself and no schema changes. `OwnJoinSource`, `OwnJoin` and the composition's `UnrecordedJoins`, which answered every join unknown so that such a bundle never imported, are removed, and `RoomKeyBundleConsumer.init(clock:)` loses `joins:`. The production caller of `HistoryBundles.joined` is CR-W12-61's `InviteJoins`. (3) EI 1.30, 1.21, the import: `ImportBundleJob` no longer marks a bundle imported while sessions it cannot attribute could still get owners. The import waits while the room's state is not applied (`RoomFactsSource.encryption` unknown, so its members are not followed yet), while the inviter's device list is not followed (the job starts following it and requests the query) or not queried, and while any followed list waits for a query (`neverQueried`, `dirty`; `failing` counts as known, C31). Meanwhile it stores the sessions it can attribute, keeps the bundle `importing` with every decoded session held in memory (`BundleHeldCopies`; after a restart the next owner downloads the bundle again), and merges them all again, idempotently, once the drain finds the wait over. The wait ends at the latest 48 hours after the bundle arrived. Sessions still unattributed at that point belong to devices no followed user owns and no stored event names, and they are not stored (1.21). `ImportBundleJob.init` gains `facts:`, `creator:` and `clock:`; `PendingBundleStore.importing(in:)` replaces `nextImporting(in:)`. `ImportBundleJob.commit` changes `BundleHeldCopies` (keep, drop) inside the transaction body, not in `committed(_:)` as DeferredJob (CR-W8-9, DC 5.5) asks for state outside the store; a rollback loses nothing, because kept copies are merged again idempotently and a dropped bundle whose `imported` state rolled back is still importing and is downloaded again (a rolled-back keep only delays the attributable sessions until the wait ends). Tests: `BackupVersionAcquisitionTests` (FabricRuntimeTests, app and agent through `ProcessRuntime`), and `HistoryBundleReceiveIntegrationTests` (`bundleImportWaitsForTheInvitersDeviceList`, `bundleArrivingAfterItsJoinIsImportedWithinTheWindowOnly`, tuwunel and nio). EI 1.27 and 1.30 updated. | W12.4's verification found three gaps. No owner read the version at acquisition (CR-W12-62's note). The import dropped every session whose owner's devices had not been queried yet and still marked the bundle imported, so those sessions were lost for good; `guestListFollowsTheAdvertisedVersion` worked around this by sharing a room with the inviter first. A bundle that arrived after its join never imported, because the composition's join source answered unknown. |
| CR-W12-40 | W12.4 | FabricStore (frozen W0.3, additions only; the CR-W2-1 rule does not apply, since `sync` v1 and `account` v1 have shipped in fixtures other builds read): module `sync` moves to v2 (`SyncModule` step `.first → .second`, `SearchModule.syncVersion` follows), adding `direct_held (room_nid PRIMARY KEY, inviter_nid, held_commit)` and `carried_from (account_key PRIMARY KEY, carried_commit)`; FabricAccount's module `account` moves to v2 with `credentials.access INTEGER NOT NULL DEFAULT 1` (`TokenAccessCode`: 1 member, 2 guest, any other code read as guest), `identity_binding.gate_basis INTEGER NOT NULL DEFAULT 1` (`GateBasis`: 1 `serverMarker`, 2 `localEvidence`) and the one-row `guest_upgrade (id, step, device_id)` journal (`GuestUpgradeStepCode` 1 requested, 2 credentialsCommitted, 3 answeredOnAnotherDevice, whose `device_id` the CHECK requires); every step is `ALTER TABLE … ADD COLUMN … DEFAULT` or `CREATE TABLE`, so an existing store reads as a member's with basis `serverMarker`. The registry (`registry.sqlite`) evolves additively in the same way: `access` (default member), `replaces` and `pending_guest_leave`, with no `min_writer_build` raised. Fixtures: `e2ee-v2` regenerated, `account-v2` and `sync-v2` added; `StorageReport` counts `direct_held` and `carried_from` under rooms and `guest_upgrade` under bookkeeping. | The guest rows and their journals need persistent state (CR-W12-19); a store a build before these steps opens is refused with `schemaTooNew` rather than written as a member's. |
| CR-W12-41 | W12.4 | No frozen API changed. As built, CR-W12-19's guest rule sits in the coordinator's authorization step, after its admission gates (the attempt limits and lane checks) and before any exchange or token refresh, so a refused guest request reads no credentials twice and counts as no attempt; it ends `rejected(.guestAccessForbidden, status: 403)` with one `fault` record, as planned. The pending-logout item of a guest's journal does not record the access: `RegistryJournalRunner` reads it from the registry row whose step it advances, and an unknown access reads as guest there too. `GuestUpgradeOutcome` gains `continuityFailed` (ES 1.4.7's row "the continuity check failed": the account is a member whose new store must sign in again), which CR-W12-19 named as a sheet row but not as an outcome. | The table's own wording needs a typed outcome; reading the access from the row keeps one source of truth for it. |
| CR-W12-42 | W12.4 | No frozen API changed (FabricE2EE, FabricSync, FabricRuntime, FabricPresentation and FabricUI are not frozen targets). APIs as built: FabricE2EE `IdentityGate.onAcquire(bootSession:evidence:in:)` with `GateEvidence` (`serverMarker`, `localEvidence`) and `GateAcquisition.basisUpgraded`, `IdentityBindingStore.confirmGateLocally`/`makeGatePending`; `KeyRequestPolicy` (`ownDevices`, `none`) given to `DecryptionService`; `KeyChangeSource` for `QueryKeysKind` (`serverChanges`; a guest's `markEveryListDirty`, with no `/keys/changes`); `VerificationPolicy` (`member`, `guest`: `m.sas.v1` only, no signature upload, an in-room request only in a joined direct chat and otherwise a to-device request to the user, `RoomTransportOutcome.noDirectChat`); `BundleMedia` (`LocatorBundleMedia` over the account's `MediaLocator` generation) for `ImportBundleJob`. FabricSync `DataCoreProfile` (`member`, `guest`) with `MembershipRoute`, `RedactionRoute`, `DirectAcceptance`, `MarkerPublication`, `EphemeralPublication`, `RecentEmojiRecord`, `SettingsCarry`, `AbsentRoomReconciliation` and `ThreadRoute`; `HeldStatePublication` (the first member lease publishes held markers, flags and direct chats, then deletes the journal row); `CarryHeldJob` (`sync.carryHeld`, app only, priority elevated, `HeldValueSources` implemented by FabricRuntime's `RuntimeHeldSources` over `RetiredStores.heldValueSources`): it applies a source's values only to rooms the new store holds as joined, as `.carriedOver` marker imports and `m.direct` edits, and records a source that can never be read as carried with nothing. `ThreadLoader(…, route:)`: a guest's `roomMessages` route closes a gap from `main`'s stored rows (`ThreadFill.closedFromStoredRows`, counted as no request by the `PaginationController`) or fills it through `/messages` pages of 100 that keep only the root's `m.thread` replies, and its thread list sends nothing (DC 9.10). `RoomCreationSteps.verify` reads a guest's refused `/joined_rooms` as no room created, so a guest's `sync.createRoom` ends `rejected(M_GUEST_ACCESS_FORBIDDEN)` instead of `M_UNKNOWN`. FabricPresentation `GuestJoinFailure.classify`, `KnownGuestAccess`, `KnownJoinRule`, `MemberJoinRefusal`, `GuestTokenlessRefusal.refusesTokenlessRead`, `RoomDeparture.of`; FabricUI `GuestCopy` (ES 1.4.7's sentences). | The variants CR-W12-19 named needed concrete shapes; the stored-rows close must not spend the 10-request budget of a demand it answers without a request. |
| CR-W12-43 | W12.4 | PLAN W12.4's build notes as settled. (a) `GuestRemoval` does not join `GuestUpgradeQueue`: `confirmation(of:)` and `remove(_:consent:leaveConversations:)` answer `unavailable` while the guest's queue runs any work, which includes a `replacingGuest` completion that `GrantCompletion` runs there (`GuestRemovalDuringCompletionTests`). (c) The joint compare-and-set retires the replaced row only `WHERE access = 2 AND stage IN (active, softLoggedOut)`; a guest that became a member in place stays `active` and the replacing row becomes `active` alone (`replacementRetiresTheReplacedRowOnlyWhileItIsStillAGuest`). (d) `sync.carryHeld` fails its chunk as `storageTransient` while the source's `owner.lock` cannot be taken (`HeldValueSources.previousOwnerMayCommit`, the check W12.5's salvage uses) and reads and records the source only after (`carryingWaitsUntilTheGuestsOwnerCanNoLongerCommit`). | The notes asked each to be settled and tested. |
| CR-W12-45 | W12.4, W11.4, W14.11 | No frozen API changed (FabricUI is not a frozen target). ES 1.4.3, 1.4.5 and EI S14: Fabric is an OAuth 2.0 aware client (spec v1.18). `SignInOptions` offers only the OAuth path (Continue in Browser; Create Account through `prompt=create` when the metadata lists `create`; Sign in with another device when it has a `device_authorization_endpoint`) where `GET /login`'s `m.login.sso` sets `oauth_aware_preferred: true` and `/auth_metadata` answered, whatever `/versions` lists; only that `m.login.sso` flow where the flag is set and no metadata answered; the methods of both APIs where both answered without the flag; never the password method, `POST /register` or a guest where the flag is set. It gains `accountCreation: AccountCreationRoute?` (`oauth`, `legacyRegistration`): one way to create an account per server, the sign-up page when the metadata supports `prompt=create`, otherwise the legacy form beside the password method, so the sheet shows one Create Account. `SignInModel.signIn(user:password:)`, `signIn(singleSignOn:)`, `signInWithOAuth(.signUp)` and `requestRegistration()` and `ReauthenticationModel.reauthenticate(password:)` and `reauthenticate(singleSignOn:)` do nothing for a method the options do not offer; `SignInOptions.controls` lists the methods screen's controls in order as `SignInControl` cases (`passwordFields`, `legacyRegistration`, `singleSignOn`, `browser`, `oauthSignUp`, `anotherDevice`) and `SignInView` renders exactly that list, so what the sheet offers is checked without a window (the hosted SwiftUI form exposes no accessibility children off screen). The re-authentication sheet of a soft-logged-out account reads the same options. Tests: `SignInModelTests` (`matrixOrgAnswersOfferOnlyTheOAuthPath` over matrix.org's recorded answers, `legacyServerWhoseSingleSignOnPrefersOAuthOffersOnlyThatFlow`, `serverThatPrefersOAuthStartsNoLegacyMethod`, `onlyTheOfferedWayToCreateAnAccountStarts`, the updated `oauthWithLegacyFlowsOffersEveryMethodAndTheMetadataCapabilities`), `ReauthenticationModelTests.serverThatPrefersOAuthReauthenticatesOnlyThroughOAuth` and, through the production sign-in composition, `SignInCompositionTests.serverThatPrefersOAuthOffersOnlyTheOAuthPathAndNeverRegisters`. | On matrix.org (MAS in compatibility mode) the sheet offered every legacy method beside OAuth: password fields with a legacy Create Account that sent `POST /register`, Continue with Single Sign-On, Continue in Browser, a second Create Account and Sign in with another device. The spec says an OAuth 2.0 aware client offers only the `m.login.sso` flow there and never uses `POST /register`; Fabric's OAuth API is the full form of that path. |
| CR-W12-47 | W12.4, W12.1, W7.3, W8.5, W9.1 | No frozen API changed (FabricSync, FabricNotify, FabricRuntime, FabricPresentation, FabricUI and FabricAppRole are not frozen targets). The guest profile in the interface (ES 1.4.7, PN 1.3.7, DC 9.10). (1) FabricPresentation: `LiveCapabilities` (main actor, observable) holds one account's `AccountCapabilities`, built by `AccountSession` from the registry row's access and the stored server facts (`AccountSurface.serverFacts`), updated at every `serverFacts` mark and, through `AppComposition`, at every `accountsChanged` (`AccountSession.accountChanged`), so an upgraded guest's open window offers a member's actions; `AccountCapabilities` gains `member`, `tokenAccess` and a readable `versions`. `TimelineContext`, `ComposerModel`, `RoomSettingsModel`, `DirectoryModel`, `NotificationSettingsModel`, `SessionsModel` and `SecurityActionModel` take it (a member's by default); `TimelineRowContext` carries the value and `TimelineRowAction.available(for:capabilities:)` is the only row-action list (Delete is `.redact`). (2) The window: New Message, a profile's Send Message, New Room, Report and Explore Space explain an action a guest is not offered (`MainWindowController.offered(_:in:)`, the sentence of `GuestCopy.needsFullAccount` in the informational sheet until W14.11's explanation sheet), and a file pasted or dropped into a guest's composer becomes no chip (`ComposerHost.composer(_:needsFullAccountFor:)`); Room Info and a profile show only the offered buttons (`RoomInfoButton`, `UserProfileButton`); a guest's search pane is local only, its people search asks profiles but never `/user_directory/search` (`RoomAdminBackends.people(for:)`), its composer sends no typing, its invite form hints across servers (`InviteHints`), its directory refuses search terms (`DirectoryNotice.needsFullAccount`) and words a refused token-less list (`DirectoryAnswer.hiddenFromGuests`); its room settings ask "Stop Allowing Guests?" first (`RoomSettingsState.confirmingGuestsOff`); Settings rows that need a full account are disabled with the sentence as help text and their models end `needsFullAccount` without a request. (3) Joins: FabricSync `GuestJoinFailure`, `KnownGuestAccess`, `KnownJoinRule` and `MemberJoinRefusal` move from FabricPresentation (CR-W12-42) to FabricSync, `other(NetworkFailure)` becomes `notGuestSpecific`; `GuestJoinFailure.classify(stored:knowledge:server:)` words a join intent's stored end (`M_FORBIDDEN`, `M_GUEST_ACCESS_FORBIDDEN` as the 403 rows, `M_NOT_FOUND`, `M_UNKNOWN` as unreachable); `GuestJoinKnowledge.read` reads the guest access from the room's state or an invite's stripped state and the join rule's verdict; `FailedJoins.newest(in:in:)` finds the failed join in a room's lane. FabricPresentation `JoinRefusals`, `RoomStandingModel` (the bar that takes the composer's place: invite with Accept and Decline, a refused Accept with Decline only, a left room's line) and FabricAppRole `RoomStandingBar`, `RoomActions.accept`, `JoinWatch` (links, `/join` and the directory follow their join to joined or refused; the directory reports `queued` after 10 s, `JoinAnswer.refused`). (4) DC: `MembershipHandler` dismisses the room's failed `sync.membership` intents when it imports a change of the user's own membership (`MembershipAction.changesOwnMembership`), so Decline after a refused Accept is not held behind the failed head (C54) and withdraws its `responseNotSent` alert, and a later join is not queued behind it. (5) PN: `NotSentReason.guestsNotAllowed` (body "This room doesn't allow guests.", L10n `responseNotSentGuestsNotAllowed`), chosen by `AlertDemands` for a guest's failed `sync.membership` notification response in a room still invited to (a decline is never refused with `M_FORBIDDEN`) whose stored end DC classifies `roomDoesNotAllowGuests`; `LedgerConfiguration.profile` (`DataCoreProfile`, composed from `AccountContext.access`). (6) Departures: FabricPresentation `RoomDepartures.read` (own membership `left`, the own member event's sender and reason, the room's guest access, a leave of this device still waiting in the lane as "requested here") and `StoredMemberNames` (a guest's profile card falls back to the member events' name when the token-less profile read fails, `AccountSession.profileLookup`); FabricUI `GuestCopy.departureLine`. (7) DC 9.10's summary fallback: `DirectoryReader.previewSummary(of:via:)` builds `RoomPreviewSummary(room:state:)` from `GET /rooms/{roomId}/state` when the server refuses the summary without a token (`M_MISSING_TOKEN` or 401); `DirectoryReaderPreviews` uses it. Known limits: DC 10.5 still leaves left rooms out of the room list, so the departure line is shown where the room is shown (its timeline's bottom bar), not as a list row (DESIGN's "stays in the list as left" needs a DC 10.5 change, for W14.4); a guest's own finished leave in a room that already stopped allowing guests (only on a server that keeps the guest joined, tuwunel) reads as the room stopping guests, since the finished leave intent is removed; a 502 join answer is retried, not worded at once. | PLAN W12.4: no view model read `AccountCapabilities`, and the typed join, token-less and departure reasons of CR-W12-42 were shown nowhere; building the wiring found that a failed join holds its room's lane, so Decline after a refused Accept never ran, and that the token-less summary had no fallback. |
| CR-W12-61 | W12.4 | No frozen API changed (FabricSync and the test harness are not frozen targets). (1) An accepted invite's join is reported to EI's history bundles (EI 1.30): FabricSync's `InviteJoins` reads the pending invite's inviter before the transition into `joined` deletes the invite row and calls `HistoryBundles.joined(_:invitedBy:at:in:)` when the transition happened, from the join intent's recording (`MembershipAnswer` gains `answeredAt: Knowledge<ServerInstant>`, the server's `Date` of the answer or of the member event read back) and from the sync applier (`StreamResponse.serverTime`); a join with no server time, and one `sync.verifyOwnMembership` settles, report nothing. Before this no production path called `HistoryBundles.joined`, and the composition's `OwnJoinSource` (`UnrecordedJoins`) answers every join unknown, so a bundle never left `stored`; a bundle that arrives after its join still waits, as before. (2) `sync.membership` and `sync.roomAdmin` read nothing back after `rejected(M_GUEST_ACCESS_FORBIDDEN)` (the coordinator's guest rule or a server's), whose effect cannot hold: a guest's refused alias publication sent a token-less `GET /directory/room/{alias}` and ended `M_UNKNOWN`, and a refused knock read its member state; the room upgrade's read-back of the tombstone (the step the intent engine verifies before a first send it did not prepare in this run) reads a 403 as no tombstone, as it reads a 404, so the request goes out and its own answer decides (tuwunel answers a guest's read of the missing state 403, which failed the intent with no code). (3) Test harness: `MediaPolicy.legacyReadsAllowed` (`allow_legacy_media = true`, ES 1.13 variants table) and the EI bundle driver's `ext_ei_bundle_share` (a bundle for a recipient that is not cross-signed, EI 4.4's "bundle send and receive"). | PLAN W12.4's `guestListFollowsTheAdvertisedVersion` and `everyActionAGuestIsNotOfferedEndsTypedWithoutARequest`, written through the production composition, found (1) and (2); (3) lets a guest below v1.12 read the bundle through the legacy media read. |
| CR-W12-62 | W12.4 | No frozen API changed (FabricSync, FabricHost, FabricPresentation and the fault proxy are not frozen targets). From W12.4's system acceptance tests (`FabricSystemTests/Guests`). DC 9.10: a guest's `sync.setPresence` import now keeps the choice in `presence_outbox` without a `sync.presence` intent, so "Show when I'm online", which ES 1.4.7 offers a guest, reaches the server as `set_presence` on the app's `/sync`; the import used to drop the command, so the offered action did nothing (`everyActionAGuestIsOfferedWorksBehindGuestStrict`). `sync.carryHeld` gains the debug crash point `carryHeld.afterRead`, between a source's read and the transaction that applies it. The fault proxy's `guest_strict` oracle (`guest_rules.py`) matches a state write whose state key is empty, with or without the trailing slash (`room_state.yaml`), which it refused before, so room settings a guest may change read as refused. FabricHost (test host): the `compose` line (the production `ComposerModel` over a `SendSubmitter` on the account's inbox), `submit` forms `membership` (`sync.membership`, a join by room ID), `event` (`sync.sendRoomEvent` of a reaction, edit, sticker, poll or location) and `redact` (`sync.redact`), and the `guest` probe (the `guest_upgrade` step, `credentials.access`, `gate_basis`, `carried_from`, `direct_held` and unsent held markers); FabricHost and FabricSystemTests depend on FabricPresentation. Test harness (not frozen): `GuestScenario.with` gains a `host:` parameter (default `LogoutHost`) for boot-session tests. Not changed, recorded for its owner: no owner reads `GET /room_keys/version` at acquisition as EI 1.27 states (the version is read only by the backup jobs and preferences), so `upgradeKeepsTheUserIdDeviceRoomsAndHistory` does not count that read among the member-only requests. |
| CR-W12-63 | W12.4 | No frozen API changed (FabricSync is not a frozen target; `NetworkFailure`, `RemoteFailure` and `FailureClass` keep their shapes). DC 9.10, ES 1.4.7: `MembershipKind`'s guest route ends a join answered 502 at once with `RemoteFailure.classified(.permanent)`, which the engine records as `rejected(M_UNKNOWN)`, so `GuestJoinFailure.classify(stored:knowledge:server:)` words it "<server> can't reach this room from a guest account." (the table's row "a 502 or `M_UNKNOWN` answer whose server had no one to ask"); a member's 502, and every other route's, keeps its failure class and is retried. The 502 is read from its status alone: the classifier decides 5xx answers before the body (backbone 5.1), and a guest joins by room ID without `via` servers, so its server answering 502 to the join is its server saying it found no one to join through (tuwunel's "No server available to assist in joining."); a gateway's 502 on a guest's join is then worded the same way, and the user can join again. CR-W12-47's known limit "a 502 join answer is retried, not worded at once" no longer holds. `sync.carryHeld`'s wait for a retired guest store's previous owner is logged at `notice` (it was `info`, which the unified log does not keep), so the wait can be seen afterwards. | PLAN W12.4's `guestJoinFailuresAreWordedByCause` names the 502 case; the engine retried a guest's 502 join forever under the `userVisible` profile, so the sentence was never shown and the join held the room's lane. |
| CR-W12-64 | W12.4 | No frozen API changed (FabricHost and the system tests are not frozen targets; Package.swift adds FabricSearch to FabricHost's dependencies, whose 1.1 row says why). PLAN W12.4's `everyActionAGuestIsOfferedWorksBehindGuestStrict` as built. The production window lives in FabricAppRole, which neither the test host nor a test target that reaches tuwunel links, so the window's actions run through the components its panes use, each by a host window line (`HostController+Window`): `preview` (the summary and peek of `DirectoryReaderPreviews`, the pane model's source, in the model's order), `directory` (`DirectoryReader.publicRooms`, no terms), `resolveAlias` (a link's `GET /directory/room/{alias}`), `profile` (`ServerPeopleDirectory`), `searchMessages` (`AccountSearches`' message session), `jump` (the lease's `PaginationController` focus, DC 7.5), `joinSuccessor` (`SuccessorJoinCommands`' two commands), `exportKeys` and `importKeys` (the lease's key transfers, app only), and `renameSession` (`DeviceSessions.rename`); a `membership` join takes `via`; the `room` probe reports `markedUnread` and a `storage` probe reports the compaction record's storage settings; `AccountCalls` exposes its TURN policy as `package let turnRequests`, so the window test sees a guest's policy (the coordinator's guest refusal would otherwise keep the request off the wire even if the calls asked); `scripts/reveal-allowlist.txt` gains `HostController+Window.swift`, because the profile line answers a display name. Merge with develop: the member-only backup version read at acquisition (EI 1.27) is gated to member owners in `OwnerParts.firstTransaction` (EI 1.36: a guest's `e2ee.readBackupVersion` is registered, never created), and `ImportBundleJob` keeps `BundleMedia` and gains develop's facts, creator and clock parameters. Joins from a link, an alias, a preview and the directory list are each a `sync.membership` join by room ID through the servers the route names. The test performs every offered action in the app and then, with the agent owning, every one the owner carries out (`OfferedActionsRig.appOnly`: the window's reads, the local settings, the read position the window's attention gives, the `appOnly` key file jobs, verification and the call stay in the app); only placing a call has no host entry, since the host has no call media, and `GuestWindowCompositionTests.aCallPlacedFromTheWindowAsksForTURNOnlyForAMember` places it from the production window, where a guest's call asks no TURN credentials and a member's does. The window's wiring of each component stays checked by FabricAppRole's composition tests and, for a guest, by W14.15's reachability pass. | Round 1 left twelve offered actions (previews and peeking, the directory, profiles, renaming this Mac, key export and import, the call, jumps, local search, local settings and the successor join) unperformed as not reachable from the host, and ran the app role only, so a capability table offering an action whose request is not on `guest_access.md`'s list could stay green. |
| CR-W12-69 | W12.2, W7.1, W14.10 | No frozen API changed (FabricPresentation, FabricUI and FabricAppRole are not frozen targets). One join-rule rule for the directory and the preview, and previews that follow the room (audit A35, repairs R081 and R047). (1) FabricPresentation `DirectoryJoinAction` (`join`, `joinRestricted(allowedRooms:)`, `joinRestrictedOrKnock(allowedRooms:)`, `knock`, `needsInvitation`; `init(joinRule:allowedRooms:)`, an absent rule `public`) is the one rule-to-action decision; `RoomPreviewAction` takes it (`init(_ action:)`) for a user without a deciding membership and gains `joinRestrictedOrKnock(allowedRooms:)`, so a `knock_restricted` room keeps its restricted join and its allowed rooms beside the knock (`_index.md` "Join rules", rooms v10). (2) FabricUI: `PublicRoomSummary` gains `joinRule: JoinRule?` and `joinAction`; `RoomDirectorySearching.join(_:as:via:reason:) -> DirectoryJoinAnswer` (`joined`, `knocked`, `queued`, `failed`, `refused`, `knockOffered(JoinRefusal)`, `needsInvitation`) replaces `join(_:via:) -> JoinAnswer`, which the space explorer keeps; `DirectoryState.knocked`, `DirectoryNotice.knockOffered(RoomId)` and `.needsInvitation`, `DirectoryOffer` and `DirectoryModel.offer(for:)` (DESIGN 3.16's row outcome for what a chunk tells, Ask to Join for `knock_restricted` since a chunk states no allowed rooms), `DirectoryModel.knock(_:message:)` (the trimmed message as `StatedReason`, only where the rule lets anyone ask and for an account offered `AccountAction.knock`). (3) FabricAppRole: `DirectoryRooms` copies the chunk's `join_rule`, submits `.join(via:)` for the join rules, `.knock(via:)` with the reason for `knock`, nothing for `needsInvitation`, and answers a `knock_restricted` join refused with `M_FORBIDDEN` as `knockOffered` (the knock then imported dismisses the failed join, CR-W12-47 (4)); `JoinWatch.knockEnd(of:in:known:) -> KnockWatchEnd` follows a knock to the store's `knock` (or `join`). (4) `RoomPreviewing.peekNext(_:from:)` (`DirectoryReaderPreviews` over `DirectoryReader.peekNext` with a 30 s server wait): `RoomPreviewModel(source:clock:)` follows a shown peek through `GET /events` from each answer's `end`, appending events, polling an empty token-less answer again from the same token, ending at a token-less answer with events or at a refusal, retrying other failures after 2, 5, 15, 30 then 60 s with the shown events kept, and cancelling the poll on `close()` or a newer `open`; `runningTasks` counts the following. (5) `FabricIntegrationTests` depends on `FabricAppRole`, so a capability test reaches a window backend through the production `AppProcess` and `AccountSurface` over tuwunel (`AppSurfaceScenario`), which waits on signals only (the sign-in model's observed state, the coordinator's `stateChanges()`), never on a clock. (6) The directory join's bound is injected: `RoomFormBackends(user:commands:readers:feed:directory:outcomeClock:)` (`AccountSurface` passes the process's `time.continuous`) times `DirectoryRooms.outcomeWait` (10 s) on that clock, and `RoomFormBackends.timingJoins(on:)` gives the same backends over another clock, so a capability test either never moves it (each answer is the server's, reached through the feed's commits) or lets it step (a join the server never answers is `queued` after exactly 10 s of that clock); `RoomPreviewModel.runningTasks` tells observers when a following starts and returns, so a driver without a view waits for it on the model's own signal. DC 9.9 and DESIGN 3.16 updated. | The directory dropped the chunk's join rule and always sent `POST /join`, which a knock room refuses, so knocking had no path; `RoomPreviewModel` mapped `knock_restricted` to a knock alone, dropping its restricted join, and took one snapshot without ever following the room through `GET /events` (`room_previews.md`), so `DirectoryReader.peekNext` had no caller. |
| CR-W12-46 | W12.6, W3.5, W13.1, W15.1 | No frozen API changed (FabricTextLayout is not a frozen target). PLAN gains W12.6, the maths typesetter (owner decision 16, answer 9): a native typesetter for the basic LaTeX2e and TeX maths commands in `Sources/FabricTextLayout/Maths/` (new), fed by the builders' maths cases, with a formula it cannot typeset showing the sender's HTML version and every formula keeping its LaTeX source; it depends on W3.5 once the maths fallback repair has landed and runs beside wave 14. W13.1 does not depend on it (like W12.4 and W12.5); W15.1 does. PLAN 2.2's `instant_messaging.md` row adds W12.6. | `instant_messaging.md` (Mathematical messages) says clients SHOULD aim to support at least the basic LaTeX2e and TeX maths commands; no package typeset maths, and the owner's requirement is all of Matrix v1.19. |
| CR-W14-15 | W14.15, W0.5 | Test only (no production behaviour, frozen API or BB shape changed). PLAN W14.15 gains `everySurfaceOffersOnlyWhatTheServerAndRoomSupport` (owner decision 15, DESIGN 3.0): the reachability pass over every surface runs with the `spec-minimum` proxy profile, with an older advertised version (`GET /versions` answering v1.1 only, `GET /capabilities` without later entries) and with a full server, over a corpus with rooms of versions 1, 7, 8, 10 and 12 and a member without power; the first two show no action whose gating fact the server or room does not meet, the full server shows each, and a control disabled outside a temporary state fails. The older-version answers are a new fault-proxy rule in `fault_proxy.py` (W0.5; test harness, not a product API), added with the test. | Owner decision 15 makes the server's and the room's support the gate for every action; one sweep across all surfaces checks both sides, as the decision requires. |
| CR-W14-24 | W14.3 (consumed by W14.4, W14.9, W14.10, W14.11, W14.12) | No frozen API changed: FabricAppRole, FabricUI and FabricPresentation are not frozen targets, and no failure case, lane, input kind or signpost is added under 10.5. DESIGN 1.5 (three trace rows), 2's [D26] row, 3.3, 3.15, 3.29, 3.30, 4.3 and 5.8, `surface-map.md` 3, 15 and 29, and PLAN W14.3 gain the following. (1) The Conversation menu's items that depend on server, room or account facts are hidden where the fact fails and over a held conversation (CR-W14-18; the term of DESIGN [S4]: under owner decision 16, answer 18, a leave from this Mac once the server confirms it and a removal or ban are held, and a leave on another device leaves the list, after which the menu reads as with no conversation selected), and disabled only while no joined conversation is shown (none, a preview or an invite), offline or while work is pending (principle 15; DESIGN 3.29's table). The call items are the exception: their facts describe the joined room, so they and [D26] are hidden over a preview or an invite. Pin, Hide Alerts and the new Move to Low Priority (after Pin; Remove from Low Priority when the stored tags hold `m.lowpriority`) are hidden for a guest (`AccountCapabilities` `tagRoom` and `setRoomNotificationLevel`, ES 1.4.7); the tag items, CR-W14-18's Tags › included, follow one rule. For a guest with a joined conversation shown, ⌥⌘M shows ES 1.4.7's explanation sheet ("Guest accounts can't change alerts.", Create Account…, Not Now), handled in the main window's `performKeyEquivalent(with:)` because a hidden item takes no key; other keys of hidden or disabled items beep. Start Video Call, Start Voice Call and the new Share My Screen… (after Start Voice Call) are hidden unless the conversation has exactly two joined members, the room lets the user send `m.call.invite` as `RoomCapabilities.send(_:)` answers, the level read for the type on the wire (`m.room.encrypted` in an encrypted room, where call signalling is encrypted like any event) under the room version's power rules (`RoomPowerLevels.requiredLevel(toSend:as:)` and `effectivePower(of:creators:)`, so a room version 12 creator is offered them) and the account may place calls; they are also disabled while any call of the account rings, connects or is live (`CallSessionRegistry` places one call at a time). The toolbar Call menu [D26] gains Share My Screen… after a separator, under the same facts; this record adds it, and CR-W14-17 draws only the window it opens. [D26] reads Join, enabled, while the account's call in this conversation rings (Join answers it, and is disabled offline because an answer cannot be sent) or rings for the peer, connects or is live (Join brings the call window forward, also offline), and is disabled while a call elsewhere is under way; Join stays until its call ends even where a placing fact fails meanwhile (a third member joins, or the user's power falls below `m.call.invite`'s level), while the placing items hide; DESIGN 3.29 is the one statement of the placing fact and tabulates the states; for the Conversation menu and [D26] it decides over DESIGN 3.25's fact table. The new selectors are `FabricMenuActions.toggleLowPriority(_:)` and `shareMyScreen(_:)`. W14.3 implements the responders over `RoomActions.pin`, `unpin`, `moveToLowPriority` and `removeFromLowPriority`, which the A72 repair (R066) adds over the `.roomTags` edit (`TagPatch`), and over the A105 repair's (R064) `AccountCalls` screen-share entry point, which runs after the system `SCContentSharingPicker` and labels the invite's one video stream `m.screenshare` in `sdp_stream_metadata`. Pin removes `m.lowpriority` first and Move to Low Priority removes `m.favourite` first (DC 10.5). (2) `Destination.room` (FabricPresentation) gains a `RoomLinkIntent` (`.view`, `.join`) that `DestinationParser` sets from the A98 repair's `MatrixURIAction` (R111). `action=join` on an event or person link is ignored, as the spec says. W14.3 makes that change to `Destination.swift` before W14.9 takes the file, and updates ES 1.8.2's `Destination` listing when it is built. (3) A room link without `action` opens the joined conversation, the held invite or the room's preview with its bar, with no question, through the A99 repair's link path (R020). This replaces the join question that alias links ask today and that the A99 repair gives room-ID room links; event links keep that question. That repair's `roomIdLinkToUnjoinedRoomAsksThenJoinsThroughVia` is reworded to press the preview's Join, which still joins through `via`. A `matrix:` room link with `action=join` adds the sheet of the row of DESIGN 3.15's link table that the preview's `RoomPreviewAction` (the A35 repair's join-rule decision, which W14.10's bar follows) chooses: the own membership first (joined opens, invited asks over the invite, a pending or refused knock and a ban get no sheet), then a guest's access, then the join rule read with the room version under CR-W14-19's version-features rule (only versions v1.19 defines unlock knocking, restricted joins and `knock_restricted`; versions are opaque strings, never compared by digits, and an unrecognised one such as `org.example.foo` takes the invitation row), whether the account has joined a room of the `allow` list, and a rule whose version could not be read at all read as the rule. Each rule also needs the spec version that added it, advertised by the account's server, as [C14]'s join conditions read it (`knock` v1.1, where `POST /knock` was added, `knocking.yaml`; `restricted` v1.2; `knock_restricted` v1.3); without it the rule takes the invitation row, and `knock_restricted` with allowed rooms that are not known asks to join, as the bar does. A refused join or knock shows what [C14]'s bar shows for it. The sheet appears only while its room is still the shown destination when the preview first answers; on the Ask to join sheet the message field is the initial first responder; with more than one account signed in the sheet names the account ("You're joining as …", "You're asking as …"). It shows Join, or Ask to join with an optional message sent as the knock's `reason`, or nothing, and sends nothing until its default button is pressed. The room summary is `GET /_matrix/client/v1/room_summary/{roomIdOrAlias}` on servers that advertise v1.15 or later, or that list `im.nheko.summary` in `unstable_features` (that unstable path needs the FabricAPI repair CR-W14-26 names; DESIGN 3.15). Requested and not assigned here: FabricAPI's `JoinRoom` and its knock counterpart send the servers only as `via`; a server that advertises nothing from v1.12 needs `server_name` (`joining.yaml` and `knocking.yaml` add `via` in v1.12; the v1.12 changelog deprecates `server_name`, MSC4156, and the v1.14 changelog removes it, MSC4213), and the plan needs a package to choose the name from the advertised versions. W14.3 adds to `RoomPreviewAction` (`RoomPreviewModel.swift`) only the facts the table reads that the A35 repair has not, before W14.10 takes the file. W14.3 checks the routing, the sheet chosen and the requests; W14.10 and W14.11 check what the preview draws under a link. Tests: PLAN W14.3's `lowPriorityItemFollowsTheTagAndTheAccount`, `pinAndAlertItemsFollowTheAccount`, `conversationMenuFollowsHeldConversations`, `callItemsAreOfferedOnlyWhereACallCanBePlaced`, `shareMyScreenPlacesACallWhoseVideoIsTheChosenScreen`, `joinLinkToAnUnjoinedRoomAsksBeforeJoining`, `joinLinkToAJoinedRoomOpensIt`, `roomLinkWithoutActionShowsThePreviewWithoutAsking`, `joinLinkFollowsTheJoinRuleAndRoomVersion`, `joinLinkFollowsTheGuestAccess`, `joinActionIsIgnoredOnEventAndPersonLinks`; for W14.10, `joinLinkPreviewShowsTheBarItsSheetFollowed` (DESIGN 3.15). | The Matrix v1.19 audit (findings mod-tags#1, mod-voip_events#10 and appendices#4) found three gaps. `m.lowpriority` could be read but not set from the menu bar. Screen sharing (`m.screenshare` streams) existed in the media layer but no surface could start it. `action=join`, which asks the client to prompt before joining, reached no router. The product decisions of 2026-10-22 (principle 15: every control states the server, room or account fact that gates it, is absent when unsupported, and is disabled only for temporary states; answer 4: screen sharing is built, pre-call included) set how they appear, and the menu's neighbouring items (Pin, Hide Alerts, the call items) take the same facts so that a gated item never sits beside an ungated one that cannot work either. |
| CR-W14-18 | W14.4 (design), with W14.3, W14.7, W14.13 and the audit repairs in W3.4, W6.3, W7.2, W12.1 | No frozen API changed (FabricPresentation, FabricUI and FabricAppRole are not frozen targets). DESIGN.md C2, C4, 3.4, 3.5, 3.6, 3.29 and 4.3 W14.4, MAP §4 to §6 and PLAN W14.4 gain the sidebar's missing Matrix capabilities, each with the fact that offers it (the 2026-10-22 principle "Features follow what the server and room support"): (1) row actions: Mark as Unread writes `m.marked_unread` only and is offered on every server (plain room account data; `read_markers.md` places no requirement on servers), and the leading swipe flips to Mark as Read as the item does, its glyph with it (`message.fill`; Show Alerts' swipe uses `bell.fill`); Pin places the room after the last ordered pin with `PinOrder.appending`, renumbering with `PinOrder.spread` when no number fits above it, drops write `PinOrder.between` the nearest ordered neighbours, a drop among favourites without an `order` lands after the last ordered pin, and a gap with no number in it renumbers with W14.4's `PinOrder.spread`, writing only the rooms whose order changes; received orders outside [0, 1] are shown as they sort and never written; pinning removes `m.lowpriority`; Move to Low Priority and Remove from Low Priority (context menu, Conversation menu, drag onto or out of the group row), moving a pin removes `m.favourite`; Hide Alerts and Show Alerts read W7.2's per-room `RoomNotificationState` and write W14.8's edit, so a room without a rule can be muted; a Tags submenu and a New Tag sheet writing `u.<name>` within 255 bytes, the submenu also in the Conversation menu; Copy Link to Conversation through W12.1's permalink builder (alias, else room ID with up to three `via`), also in the Conversation menu; the row a leave from this Mac acted on (selected or not) is held once the server confirms the leave, until another conversation is selected ("Leaving…" while queued; a refused leave restores the joined row); a conversation the user was removed or banned from is held whichever conversation was open, through selection, scope and filter changes and relaunches, until forgotten (owner decision 16, answer 18; DC 10.5 keeps such rooms and a new store learns them through `include_leave`); a leave from another device drops the row even when open; a held row offers Forget Conversation… (alert in 3.30, `RoomActions.forget`), as does the Conversation menu over it in place of Leave Conversation…, hiding the joined-room items (selector `forgetConversation(_:)`, W14.4's responder); Forget follows the spec's default (the server does not forget) while `ServerFacts.capabilities` is not known, unless the server's `m.forget_forced_upon_leave` capability (v1.18) has `enabled` true, when the server has already forgotten the room: a row left from this Mac offers Copy Link to Conversation only, and a removed or banned row offers Remove from List… (alert in 3.30, `RoomActions.removeFromList`, no request), as it does for a guest; tag, push-rule and forget actions are absent for a guest (`AccountCapabilities.tagRoom`, `.setRoomNotificationLevel`, `.forget`, ES 1.4.7). Over a preview or an invite the Conversation menu shows the row items disabled; an invite row's own menu leaves them out. W14.7's [C14] gains a Removed row and Forget… on the Banned row (DESIGN 4.4). (2) Favourites past nine, Low Priority rows and the rows under a tag filter follow that tag's `order`, as W3.4's sort key and per-tag query give it. (3) Filter By gains Mentions (⌃⌘9; the highlight records of PN's notification history: mentions of the user, `@room`, keywords and highlight rules; notify-only records are left out, as owner decision 16, answer 17 says; W7.2 stores each record's kind) and Tags (`RoomListFilter.userTag`, present only when the account holds user tags). (4) Sidebar search gains the server search row (`.offered`, `.more`, `.searching`, `.failed`, `.finished`, and `.unsupported`, W14.4's addition to `ServerSearchProgress`, set from `ServerSearchFailure.unrecognized`, which the W6.3 repair adds (DESIGN 4.4), after `M_UNRECOGNIZED`, a bare 404 or 405, or a 501), offered only to full accounts for scopes with an unencrypted room whose coverage is `gapsRemain`; server-only hits say "On Server"; server hits bold the server's `highlights`; name and topic changes are listed as event lines. | A read-only audit against Matrix v1.19 found these capabilities headless or absent with no surface (cs-rooms-userdata#3, mod-read_markers#2, mod-tags#0 to #3, appendices#2, mod-push#3, mod-search#0 and #1), and the owner's 2026-10-22 answers placed the Mentions list in the Filter menu. |
| CR-W14-20 | W14.6 | No frozen API changed; design documents only (DESIGN C8, C9, C10, C25, 1.5, 2.4, 3.8.4, 3.8.5, 3.9, 3.12, 3.29, 3.30, 4.3, 4.4, 4.5; surface-map 8.4, 8.5, 9, 30; PLAN W14.6). ES 1.8.5 and 1.8.9 as drawn by W14.6: (1) every item of the message menu states the fact that gates it, reading DC 9.7's `RoomCapabilities` with the room version's power rules (allowed shows it, denied leaves it out), the room's encryption (`RoomFactsSource.encryption`, DC 9.4), the account's own membership (`RoomFacts.ownMembership`, since `RoomCapabilities` has no membership input) and ES 1.4.7's `AccountCapabilities`. Every item that sends (the palette, taking back a reaction, Reply…, Reply in Thread…, Edit, Undo Send… and the Delete key, Remove…, Pin or Unpin, End Poll…, Report…) is offered only while the account is joined; a held conversation (left on this Mac, removed, including a guest's removal, or banned, which the owner's 2026-10-22 decision keeps in the list) keeps only the items that send nothing. Each level is read for the type on the wire: in an encrypted room EI 1.17 encrypts messages, reactions, edits and poll events, so the palette, Reply…, Reply in Thread…, Edit, End Poll… and each Forward… destination follow `m.room.encrypted`, the rule [C14] applies to the composer (CR-W14-22); elsewhere Reply…, Reply in Thread… and Edit follow `m.room.message`, the palette `m.reaction` and End Poll… `m.poll.end` and the poll's creator; while the encryption is unknown an item whose two answers agree follows them and one whose answers differ is not yet known. Redactions are never encrypted: Undo Send… and the Delete key need the `m.room.redaction` event level (`redaction.yaml`), Remove… on other people's messages both that level and the `redact` level, and for a guest all redactions (a reaction's included) need a server that advertises v1.18 (EI S13), where they go through `PUT /rooms/{roomId}/send/m.room.redaction/{txnId}` with `redacts` and `reason` in the content; neither path passes the room-event encryption step, so a redaction is plaintext in an encrypted room. Reply in Thread… is absent on a message whose content carries `m.relates_to`, a rich reply included, because `threading.md` lets servers refuse such a root with HTTP 400 `M_UNKNOWN`, and inside a thread, where Reply… answers within it (`is_falling_back` false). No advertised version gates replies, threads, edits or reactions: they are ordinary events whose relation sits in their content, and DC builds threads, edits and reaction groups from the events it holds (DC 8.3 to 8.5, 8.9). Report… on other people's messages in joined rooms for full accounts, through `ReportTarget.event` and the production `ServerReporter`; Pin or Unpin the `m.room.pinned_events` state level through DC 13.2 and 13.3's pinned-events edit, guests included, a concurrent pin by another member kept; Copy Link comes from the shared permalink builder with up to three `via` servers by `appendices.md` "Routing"; Forward… lists only destinations where the account may send the type on the wire there and is absent when none qualifies; Copy, Share…, Tapback Details…, Poll Details and View Source send nothing and have no gate. While the power levels, or the encryption that decides an answer, are not yet known, the items that act at once are disabled (a temporary state, owner decision 15) and those that open the composer follow the composer, which DC 9.7 keeps live while sends can queue. Copy Link, Pin and the reply items are disabled while the event is on its way (`queued`, `sending`, `waiting`, `uploading`) and absent for a failed or blocked message, whose menu is the Not Delivered menu. (2) Remove… opens "Remove this message for everyone?" with an optional reason sent as the redaction's `reason`; an unsend or removal on its way is a row of DESIGN 3.12's table that W14.5 draws and W14.6 starts, both reading a per-item pending-redaction read that DESIGN 4.4 asks W10.2 to add (the state is no `OutgoingPhase`; W14.5's `pendingRedactionRendersItsRow` checks it): `bubblePending` after 2 s, "Unsending…" only in the newest own message's status line that [C8] reserves, no new line elsewhere, so no row changes height, and the state in the VoiceOver label; meanwhile that message's Undo Send… and Remove… are disabled and the Delete key does nothing (a pending operation); a refused redaction is cancelled as the refusal arrives, so the room's later sends proceed, and an alert ("This message couldn't be removed." or "This message couldn't be unsent.") gives the rejection's sentence. (3) Choosing a reaction the user already gave takes it back through W12.1's `RoomActions.toggleReaction` (redacted once confirmed, cancelled while sending), never sending a duplicate annotation; a refused removal brings the badge back with an alert; where adding is denied and taking back is allowed, the palette holds one row of the user's own reactions, so pointer and VoiceOver users can do the same; where taking back is denied, a confirmed reaction's key is left out of the palette and picker (its classic key and a Character Viewer choice send nothing and beep), a one-line section header above the palette rows, and the same line under the picker's capsule, say why, and the badge, Tapback Details… and the VoiceOver summary still show it; the Conversation menu's Reply…, Reply in Thread…, Tapback… and Edit Last Message follow DESIGN 3.29's rule for items gated by room facts: hidden where the shown conversation's facts deny them (membership, the level of the type on the wire), disabled only with no joined conversation shown, no message they apply to, a target without an event ID, or (Tapback…) facts not yet known; W14.6 answers `FabricMenuVisibility` and W14.3's `menuNeedsUpdate(_:)` hides them. "Tapback" names the controls that add and "reaction" one person's choice. VoiceOver names a reaction by its key (a classic's label, another emoji's Unicode short name, a pack image's `body`, a text key in quotes). (4) The recent row draws `m.recent_emoji` values that are one emoji listed in Unicode's `emoji-test.txt`, an unqualified or minimally-qualified one in its fully-qualified form, and skips the rest without using a slot; with none, row 2 holds Add Emoji… alone. (5) Replies of every content kind carry the connector and quote; a photo, video or sticker quote shows its cached thumbnail, never downloading; a reply never joins a photo stack, and a reply to a stacked photo starts its connector at the stack's tail; quotes show waiting, undecryptable, unverified-device (owner decision 16, answer 5, in the words of DESIGN 3.8.3's row from CR-W14-26), blocked-sender (DC 9.9; no text, name, connector or Show Original), removed and not-loaded originals; any other event is quoted by its [C11] line or as "Message", never blank; VoiceOver reads "replying to" in full clauses with the same state words and a Show Original action, and the message's custom actions include Tapback Details, End Poll and Poll Details under their items' gates; W14.5's top and leading slots exist on every row kind that can be a reply. The W14.6 rows of PLAN and DESIGN 4.3 gain the matching acceptance checks, both sides of each gate included (`spec-minimum`, an older advertised version, a left room, an encrypted room whose `m.room.encrypted` level differs from the plaintext type's), and name the audit repairs they draw on (W2.6, W4.2, W7.1, W10.2, W12.1) and the sibling records whose text they read (CR-W14-22, CR-W14-26), which DESIGN 4.4 asks to be on develop before W14.6 starts. On rights not yet known the audit's entries disagreed (cs-events-send-redact-relate#6 said "absent while unknown", room-versions#2 "offered"); this record supersedes both wordings with (1)'s rule. | The v1.19 surface audit (findings cs-events-send-redact-relate#6, room-versions#2, mod-event_annotations#0 and #1, mod-report_content#0, mod-recent_emoji#3, mod-rich_replies#0 and #2, appendices#2, mod-instant_messaging#7) found these capabilities without a surface or without a stated rule in the redesigned interface, and owner decision 15 (features follow what the server and room support) requires every action to state its gating fact, to be absent where it cannot work and to be disabled only for temporary states. The review of the first draft found a reply quote that showed and spoke the text of a message collapsed as from an unverified device, gates that no check could fail (Remove… at the redact level only, the guest version for reactions, Pin and the palette under `spec-minimum`), sending items offered in rooms the account had left and below the send level, and an unsend with no visible state while it waited. The second review found the send gates reading the plaintext type in encrypted rooms, where the server sees only `m.room.encrypted`; a permanently dimmed reaction item that decision 15 forbids, now left out; a pending-redaction status line that would have grown rows W14.5 owns; quote words that differed from W14.5's for the same state; and no rule for thread roots, quotes of blocked senders, versions of threads and reactions, or a Forward… with no destination. The third review found the menu bar's message items dimmed where 3.29 hides items gated by room facts, a pending-redaction row with no headless fact behind it, a thread offered from a rich reply that servers may refuse, no kick or ban case among the held conversations, no guest redaction path in encrypted rooms, and quotes that could come out blank. |
| CR-W14-22 | W14.7, W2.6, W4.2, W12.1, W12.2, W14.5 | No frozen API changed; documents only. DESIGN [C13], [C14], [S11], [S15], 1.5, 4.3, 4.5 and corpus rows 11 and 13, MAP §11 and §15, ES 1.8.6 rules 9 and 10, and PLAN's W14.7 row gain the composer's missing surfaces, each with the server or room fact that gates it: (1) media captions (`instant_messaging.md`, v1.10): with exactly one draft attachment the text is its caption (`filename`, `body`, `format`/`formatted_body`, `m.mentions`, the overlay's relation), with the placeholder "Add a Caption"; with several attachments, with a caption equal to the file's name (which the spec reads as the file name), or on a server advertising only versions before v1.10, the text is its own message (ES 1.8.6 rule 9); (2) stickers send only through `SendRoomEventCommand.sticker` (W14.7's headless sticker repair), and Recents lists only packs available in the conversation; (3) the picker shows the selected pack's header in place (the defining room and the images counted by usage; no second popover), and a pack tab's menu offers Use in All Conversations (`m.image_pack.rooms` through W12.2's `ImagePackPreferences`) and Manage Packs…, also alone in Recents' menu, which closes the picker and shows a "Sticker and Emoji Packs" sheet that removes any reference, unavailable ones included; full accounts only (guests cannot write account data, so their tabs have no menu); every pack is a room's `m.room.image_pack` state, since v1.19 defines no personal pack; corpus row 11 now references Design Review's "Team Stickers" pack; packs are room state and account data any server stores, so the v1.19 added-in tag of `image_packs.md` is not a gate; (4) in rooms with `m.room.encryption`, the sticker picker ends with a footer button, in its key-view loop, that discloses an explanation inside the same popover, and the `:` panel with a static line, saying pack images aren't encrypted (`image_packs.md` "Encrypted image packs"); (5) `:` emote results show image, shortcode and pack, list both packs on a shared shortcode in source order, list a shortcode that breaks the grammar in the normal text colour with no marker (Fabric has no pack editor), and never resolve a typed shortcode; (6) the composer and edit field hold a custom emote as an inline attachment that reads back as `RichInline.customEmote`, so edits keep `<img data-mx-emoticon>` (RENDER-04; `ComposerDocumentWriter` stops flattening emotes; the [C26] edit field is W14.7's field, stated in 1.5's trace row); (7) Add menu > Location sends one `m.location` fix from the injected `LocationSource` (W14.7's headless location repair) with permission, progress, denied and timeout states; (8) Add menu items, the read-only caption (naming a role only when everyone holding it can post: admins above 50 up to 100, admins and moderators at 50 or less but above `users_default`, otherwise a neutral sentence) and the `/invite`, `/kick`, `/ban` and `/topic` suggestions follow `RoomCapabilities` (W2.6's DC 9.7 repair; only `m.room.encrypted`'s level in encrypted rooms; unknown means offered); a guest's Photos… and Files… open the "Needs a full account" sheet; a refused `/invite`, `/kick`, `/ban` or `/topic` stays in the field with its own notice sentence and nothing is sent (W2.6's slash-command repair; ES 1.8.6 rule 10); (9) [C14]'s join conditions: the room's version must be among the server's `m.room_versions`, `knock` needs v1.1 and a room version the feature matrix lists for it ("7" to "12"), `restricted` v1.2 and "8" to "12", `knock_restricted` v1.3 and "10" to "12", a rule in a listed version without it giving the needs-an-invitation caption and a version outside the matrix being offered; a restricted room offers Join only to a member of an allowed room (otherwise a caption naming it), and an allow list known to be empty (a summary's or the room's state) gives the needs-an-invitation caption, while a directory entry's unknown list offers Join; a guest whose room's guest access is known and not `can_join` gets "This conversation doesn't allow guests" with Create Account… in place of Join; a `knock_restricted` room Join alone to such a member and Ask to Join alone to anyone else; Ask Again and Rejoin follow the same conditions; the rows (writing a request with Cancel and Send Request beside the field, Request sent with Cancel Request through `/leave`, not accepted, needs an invitation, restricted, room version, banned, a guest's caption, Joining… with its Cancel link), driven by `RoomPreviewModel` and the own membership, with captions that have no closing period; the invite bar's Join, Decline and Block (a destructive alert, one `m.ignored_user_list` write through W4.2's ignore repair, then the leave, which counts as done when the server already rejected the invite; full accounts only; left out when the inviter is unknown); (10) Go to New Room goes through `RoomUpgradeNavigation.goToSuccessor` (W14.7's headless upgrade repair), joining by room ID via the tombstone sender's server, from the bar only; on v1.15 servers the successor's summary is read first and a version the server doesn't offer replaces the button with a caption; 1.5 asks that the room-upgraded card W14.5 places ([C20]) carry no button while the bar shows it. PLAN's W14.7 row depends on W2.6, W4.2, W12.1 and W12.2 as well and names the tests for both sides of each gate. | The spec audit found these capabilities with no surface in the redesigned interface (findings mod-instant_messaging#3 and #10, cs-rooms-userdata#6, mod-image_packs#2, #6, #8 and #9, changelog-recent#12, mod-stickers#0, mod-room_upgrades#1, mod-ignore_users#0, room-versions#2), and the new rule that every action states the server or room fact that gates it, hidden when unsupported and disabled only for temporary states, applies to each of them. |
| CR-W14-21 | W14.8 | Design only; no frozen API changed (FabricUI and FabricPresentation are not frozen targets). DESIGN 3.13 (with 1.3, 1.5, C17, 3.14, 3.30, the 4.3 row and surface-map §13 and §21) gives the details panel the capabilities the v1.19 audit found without a surface, each naming the fact that gates it, absent when unsupported and disabled only while offline, loading or pending: the full member list's Invited group with pending `m.room.third_party_invite` invitations by `display_name` only; role text from `RoomCapabilities.role(of:)` (Creator for a room version 12 creator, the word [S18] uses) and, in the member menu, Remove From Conversation… or Cancel Invitation… and Ban… exactly when `kick(target)` and `ban(target)` hold, each asking with a reason, and a Role submenu where `powerLevelChange` allows, all left out until the power levels are known; banned people listed and lifted only in Room Settings' Banned People [S18] under `unban(target)`; Add and the space's Invite People… at the `invite` level, Room Settings… and Space Settings… only for someone whose power changes something there, Report Conversation… from v1.13 and Report… on a person from v1.14 (none for a guest); Block… and Unblock over `m.ignored_user_list`, absent for oneself and a guest; the Pinned Messages page listing displayable pins in list order (its Details row present without a count while pins resolve), leaving pinned `m.server_notice` messages out in the `m.server_notice`-tagged room; Shared Conversations over `MutualRoomsModel`, asking the server only when it advertises v1.19 and paging with `from`, its count the larger of the server's total `count` and the rows merged while pages remain and the list's rows once it is complete, rows already shown keeping their place, the store's list kept with a caption when the server cannot answer or a member list is partial; the presence rule (`currently_active` reads Online, `last_active_ago` from its arrival time, no line without presence), the status message, and one presence read when a person's Details opens; Local Time from the profile's `m.tz` on a server advertising v1.16 (decision 7 of 2026-10-22, the decided exception to showing received content whatever the server supports; `m.profile_fields` governs changing fields, not reading them); Hide Alerts and Notify for Every Message for any conversation (the room or override rule by the mention setting); the encryption pane, reached only in encrypted conversations (an unencrypted one shows a plain "Not Encrypted" row), with the shared-history line and the per-conversation "Send message keys to:" override through `setSharingPolicy(.room(id), _)` (decision 15), its items exactly [S24]'s labels for `crossSignedOnly`, `crossSignedOrIdentityless` and `verifiedUsersOnly`; and the Server Administration page (suspend and lock switches that ask first, whois sessions) shown only when the server advertises v1.18 or later, `m.account_moderation` allows lock or suspend and the person is on the account's own server. Conversation rows (the switches, Encryption, Pinned Messages, Leave) appear only in a one-to-one conversation's own Details; the person page pushed from a member list holds only the rows about the person. C17 gains the static value row and the subtitle row. PLAN W14.8 gains the scope, its dependence on the W2.6, W3.4, W4.2, W5.3, W6.1, W6.2, W7.2, W8.3, W9.1 and W12.2 repairs, and the checks, each gated item tested both where its fact holds and where it does not (an older advertised version or the `spec-minimum` proxy profile). | The spec audit found these user-facing capabilities (cs-account-capabilities#3, mod-admin#0 to #3, mod-ignore_users#0, mod-instant_messaging#7, mod-server_notices#0 and #1, mod-mutual_rooms#1 and #2, mod-presence#0, #2 to #6, mod-push#3, room-versions#2, mod-third_party_invites#1, e2ee-behaviour-keys#0, e2ee-key-sharing#9, mod-history_visibility#1) built headless or not at all with no surface to reach them, and principle 15 of 2026-10-22 requires every control to state its gating fact. |
| CR-W14-19 | W14.10 (W14.3, W14.7, W14.8 and W14.9 host the entries named) | No frozen API changed; design and plan only (FabricUI and FabricPresentation are not frozen targets). DESIGN 3.15 to 3.18, 3.21 and 3.30, MAP §15 to §18, §21 and §30, DESIGN 1.5, 4.3 and 4.5, the component and verification tables, and PLAN W14.10 add the surfaces the v1.19 audit found missing: the room preview pane over `RoomPreviewModel` (a `world_readable` peek that follows `GET /events` while open; its bar is [C14]'s rows and join conditions, its intro and summary request [C23]'s, a guest's summary read without its token as ES 1.3.7 sends optional-token reads, and only for a room `room_summary.yaml` lets a server answer that way, a refusal (`M_MISSING_TOKEN`, 401 or 403) falling back to `GET /rooms/{roomId}/state` as DC's guest table says; the line under an intro without a peek worded from the bar's outcome); directory and space browser rows that show [C14]'s outcome for the room in [C14]'s words (the room version from the summary or the hierarchy chunk, the room-version caption when `m.room_versions` lacks it, the button disabled while the summary is read, [C14]'s outcome for unknown facts before v1.15, a directory chunk's `guest_can_join` as a guest's known guest access, a guest's summary read only for `knock`, `knock_restricted` and world-readable `restricted` rows, a guest's list read without the token with no search field (search terms need a full account, ES 1.4.7) and ES 1.3.7's "example.org doesn't show its room directory to guests." with Create Account… when refused, guest captions on directory rows only since a guest cannot browse spaces, View beside every outcome of a world-readable room, and Join All joining only the rows whose outcome is Join), the Networks section and Find a Channel (`third_party_instance_id`, `location_fields`), Find on Another Network (`user_fields`), Add Conversations and Remove from Space (`m.space.child`, `m.space.parent`); the join rule pop-up limited to the room version (knock 7, restricted 8, knock_restricted 10) and to the advertised version that added each rule (v1.1, v1.2, v1.3), worded "People Who Ask to Join" with the footer that requests appear in the member list, never rewriting `restricted`, `knock_restricted` or the `allow` list; co-creators at creation and upgrade for version 12 (owner decision 16, answer 3; `additional_creators` from v1.16); email and phone tokens through the identity server stored in `m.identity_server` with its terms (owner decision 16, answer 8), inviting by email only, since `/store-invite` takes only `email`; `matrix:` `action=chat` links that reuse the direct conversation or create one only on send; addresses (one Address pop-up of `m.room.canonical_alias` `alias` and `alt_aliases` only, and an Edit Addresses sheet with the alternative addresses and the server's local aliases closed by default; taken is the 409 of `PUT /directory/room`, invalid its 400 `M_INVALID_PARAM`) and directory visibility; history footers for shared encrypted history; Permissions and Roles under rules 10.6 to 10.10 with version 12 creators fixed; Banned People with Unban where the user is at or above the ban and kick levels and above the banned person; editable server ACL whose first write is `allow ["*"]` with the blocked server in `deny`, an ACL without `allow` read as allowing no server, and the user's own server never shut out; the policy server (owner decision 16, answer 2: Set… and Remove from v1.18; Use Server only once a user of the typed server has joined the room, as `m.room.policy.yaml` requires of `via`, and otherwise "Someone from policy.example.org needs to join this conversation first." with nothing written; writing `via` and the well-known's whole `public_keys`; a received value always shown, as "Not in use" when no user of the `via` server has joined); room pack editing with the shortcode grammar shown as secondary help text (never red) and, in encrypted rooms, the warning that pack images aren't encrypted, using a pack everywhere staying in W14.7's sticker picker (CR-W14-22); the unstable room version advice and the Upgrade Room sheet listing every offered version but the room's own; setting and removing `m.room.avatar` (one Remove Photo item); the `M_USER_LIMIT_EXCEEDED` line with `info_uri`; the refused leave or decline alert for `M_CANNOT_LEAVE_SERVER_NOTICE_ROOM`. Each control states its gate (advertised version, `m.room_versions`, the room version, guest or member access, the user's power) and is absent where unsupported; for a guest, a fixed control explains with ES 1.4.7's sheet and a row or item that exists only for the action is left out (DESIGN 3.15); PLAN W14.10 gains offered and absent checks for each. Hosted by other packages (each adds the named check to its own work under this record): W14.3 keeps the shown conversation and the inspector while a leave is queued and clears them only once it is confirmed (`queuedLeaveKeepsTheSelectionUntilConfirmed`), routes W14.9's `chat` destination to the direct conversation or a filled-in New Message (`chatLinkRoutesToNewMessageOrTheDirectConversation`), and adds /unban beside /ban in `RoomSlashCommands` under the Unban gate (`unbanSlashCommandFollowsTheUnbanGate`); W14.7 lists /unban in the slash suggestions only where Unban is allowed (`slashSuggestionsListUnbanOnlyWhereUnbanIsAllowed`) and leaves Decline out of the invite bar when the invited room is known to carry `m.server_notice` (`serverNoticeInvitationWithKnownTagHasNoDecline`). W14.7 also amends [C14]'s Guests paragraph so the pane, the directory rows and the bar read one rule: a guest's guest access comes from these sources in this order, the first that answers deciding: the peeked `m.room.guest_access`, the summary's `guest_can_join`, the directory chunk's `guest_can_join`, then a left room's own state. The summary and the directory are read without the guest's token (ES 1.3.7 lists `getRoomSummary` and `getPublicRooms` as optional-token reads), so the paragraph's "A guest's token reaches neither `/summary` nor `/publicRooms`" (or "A guest never reads `/summary`") gives way to that list, and its `GET /summary` becomes `/room_summary`. W14.7's `guestJoinFollowsGuestAccess` asserts that a guest's `/room_summary` request carries no `Authorization` header and no `access_token`, where it asserted that none is sent, and that a `public` room whose summary says `guest_can_join` false shows the guest-access caption. W14.8 adds the upgrade badge on Room Settings… (`roomSettingsRowMarksRecommendedUpgrade`), Space Info's Add Conversations… (`spaceInfoOffersAddConversationsToAdmins`), an "Asked to Join" group at the top of the full member list of a room whose version has knocking, listing the members whose membership is `knock` (28 pt avatar, name, the request's reason in 11 pt secondary, the time in the system's style) with trailing Accept, an invite of that person, shown when the user's power reaches `invite`, and Decline, a `leave` the user sends for that person, shown when the user's power reaches `kick` and is above the person's (`rooms/fragments/v8-auth-rules.md` rules 4.4 and 4.5, through `RoomCapabilities`); the group shows to every member, since display never depends on the gates, its buttons only as gated; Decline asks nothing, because the person can ask again; the Show All row counts requests ("3 Asked to Join") so the grid leads to them; VoiceOver reads "Alice Chen asked to join, reason: …" with Accept and Decline actions (`askedToJoinGroupAcceptsAndDeclines`, production window over tuwunel: nio knocks, Accept sends the invite and Decline the leave, each read back by nio; `askedToJoinButtonsFollowInviteAndKickPower`: a member below `invite` sees no Accept, one below `kick` or at the person's level no Decline, and the group without buttons still lists the request), and words the Encryption row's history subtitle as the spec's promise, "Earlier messages may be shared with new members" (VoiceOver "Encrypted, earlier messages may be shared with new members"), matching [S18]'s History footer. W14.8's own checks already cover the Role submenu (`memberRoleSubmenuFollowsPowerLevelChange`), the Add tile (`addCellNeedsTheInviteLevel`) and the Change Name and Photo… row (`changeNameHiddenWhenNameStateDenied`), and W14.7's the use of a pack in all conversations (`useInAllConversationsWritesImagePackRooms`, CR-W14-22), so this record adds no second name for them. W14.9 adds the `Destination` case for a person link with `action=chat` (`destinationCarriesTheChatAction`). W14.10 depends on W14.5, W14.7 and W14.9. | The audit against Matrix v1.19 found these capabilities either built headless with no surface or missing, and owner decision 15 requires every control to follow what the server and room support, with tests on both sides. |
| CR-W14-23 | W14.11, W14.9, W14.14 | No frozen API changed (design documents only). DESIGN.md 1.5 (fourteen feature-trace rows), 3.14, 3.22, 3.24 (the rows W14.11 draws in W14.9's slots), 3.27, 4.1 (W14.11 starts after W14.9 and W14.13), 4.3 (the W14.9, W14.11 and W14.14 rows), 4.4 (the guest rule of Settings rows, for W14.9's design pass; the headless halves scheduled before W14.11: the registration and reset probes, each sent only after `GET /login` and `/auth_metadata` have answered and only when its link can apply, the no-method reader and alert content, the audit-repair batches it reads (A17, A45, A46, A47, A02, A03, A89, A04, A50, A23, A51, A05 and A20); the own-device request line's row for W14.13's MAP §20 table, which nothing waits on; the confirmation of these cross-package edits), 4.5, surface-map.md §14.1, §14.3, §14.4 and §22, PLAN W14.9, W14.11 and W14.14, PN 1.7.10 (the `verificationRequestUnsupported` category, Ignore only, and the alert content's `supportedMethod`, with a note on the `AlertContent` declaration that it changes with that repair), ES 1.4.7 (where the guest page is entered) and ES 4.1's `login_token.yaml` row add the surfaces of: the method page following `oauth_aware_preferred` (v1.18) with one rule for the password fields (`m.login.password` listed and no `oauth_aware_preferred` flow, whether or not `/auth_metadata` answers) and one order (the password fields, then an "or" divider and the browser buttons, OAuth's or SSO's, when the page has both; Forgot Password? under the password field; Create Account…; Use a Sign-In Code… and Continue as Guest… in the Other Sign-In Options pull-down when both apply, as one link when one does; Continue in the bottom bar only with the password method) and Create Account… routed by `SignInOptions` (`prompt=create`, SSO `action=register`, the legacy form only where EI S14 allows `/register` and the registration probe, `POST /register` with `{}`, is answered 401 with flows; otherwise absent, and disabled with a retry while the probe meets a temporary failure) and never on step 1; identity provider pictures from `icon` (the 2026-10-22 decision); the "Matrix ID, Email or Phone Number" field (`m.id.thirdparty`, `m.id.phone`); the Create Account page with the spec's password requirements and `M_WEAK_PASSWORD`; the `m.login.terms` page with one checkbox per policy and its invalid-parameters stop, any invalid translation included; the `m.login.msisdn` pages; the browser step for `m.oauth`, SSO and fallback stages; Forgot Password? over the signed-out password reset with `submit_url`, drawn only when the reset probe (`POST /account/password` with a random `new_password` placeholder, which the schema requires, and no `auth` or access token) answers 401 with an email or phone stage, its field following those media and the phone path offering the region pop-up; the `.wellKnownUnavailable`, identity-server and `M_USER_LIMIT_EXCEEDED` states; Use a Sign-In Code… (`get_login_token`) and the Sign-In Code sheet (`m.get_login_token`, for an account whose session came from the legacy API); the EI 1.26 key storage line with one repair per verdict; the Key Backup checkbox over `m.key_backup` with `disableBackup`; the SAS Emoji or Numbers choice; the request without a shared method (Ignore only; the wording and action in W14.11, the transcript card in W14.5, the notification category in W14.14); a request from another own device as a tier-2 footer line (drawn by W14.11 in W14.13's footer with its [C19] view, so W14.11 depends on W14.13); one sentence per verification end, in a person form and an own-device form; the no-method card's spec dismissal. Each names its gating fact and is absent, not disabled, where the server, the account's access or the agreed methods do not support it; PLAN W14.11 gains the matching checks, each gate tested on both sides (`spec-minimum` or an older advertised version). | The v1.19 audit found these capabilities with no surface in the wave 14 interface (cs-auth-uia#0, #2, #3, #4; cs-auth-legacy-login#0, #3, #4, #5, #7, #8, #9, #10; mod-sso_login#0, #2; changelog-recent#2, #10; cs-standards-discovery#2, #3, #5; e2ee-behaviour-keys#5; e2ee-verification#5, #6, #7; e2ee-key-sharing#5), and principle 15 requires every control to follow what the server supports. |
| CR-W14-17 | W14.12 (design), W4.5, W8.4, W12.1 | No frozen API changed (design only; FabricUI, FabricVoIP, FabricCallMedia and FabricAppRole are not frozen targets). DESIGN 3.25, 1.5, 4.3 and 4.5, PLAN row W14.12 and surface-map §25 gain the call window's additions; ES 1.6.6 and 1.6.7 carry notes pointing here. (0) Placing a call. Every way to place one (Start Video Call, Start Voice Call and Share My Screen… in the Conversation menu, the toolbar's Call menu [D26], which gains Share My Screen… after a separator, and Call Back in an ended call window) is drawn only when the conversation has exactly two joined members (Fabric's rule, ES 1.6.1, after `voip_events.md` "Security considerations"), the room lets the user send `m.call.invite` as `RoomCapabilities.send(_:)` answers (the type on the wire, `m.room.encrypted` in an encrypted room, by the room version's power rules, a version 12 creator included), and `AccountCapabilities` offers `placeCall`; [C11]'s Call Back follows the same fact (W14.5), and the `missedCall` notification's Call Back, activated while the fact is false, opens the conversation and places nothing (W14.14); every way to answer (the ring mirror's Accept, [D26]'s Join while the call rings for the user, and the `ring` and `callWaiting` notifications' Answer, which opens the conversation and sends nothing when activated while the fact is false) works only where the room lets the user send `m.call.answer`, read the same way, and without it [D26] is the disabled `video` item, or absent where placing is refused too (W14.12 checks all three, `ringMirrorAcceptFollowsThePowerToAnswer`); W14.3 draws and checks the menu items and [D26] (CR-W14-24, `callItemsAreOfferedOnlyWhereACallCanBePlaced`); W14.12 draws Call Back and checks it (`callBackFollowsThePowerToInvite`, beside `callsOnlyInTwoMemberConversations`). (1) Screen sharing. Placing a call by sharing is W14.3's item, which owns its responder. Such a call sends exactly one stream, purpose `m.screenshare`, holding the microphone's audio and the screen's video and no camera track, because a peer without `sdp_stream_metadata` uses only the first stream; its ID is the share's own, not `LocalMedia.streamID`. This is a recorded deviation: `sdp_stream_metadata.yaml` defines `m.usermedia` as "Stream that contains the webcam and/or microphone tracks" and `m.screenshare` as "Stream with the screen-sharing tracks", but two streams would break "Streams"' rule that a client facing a peer without metadata "shouldn't send more than one stream", which Fabric cannot rule out before the answer, and one `m.usermedia` stream would have the screen drawn as a camera. On receipt, the audio of every listed `m.usermedia` and `m.screenshare` stream is played, also after its `video_muted` turns true, and `audio_muted` silences nothing (A104 keeps this audio when it drops extra streams from drawing). Its share circle is enabled from the start, the outgoing window included; Stop Sharing and a restart from the picker change `video_muted` and the track's source, never the SDP, and the circle stays. Its camera circle adds an `m.usermedia` stream through `m.call.negotiate` when the call can renegotiate, the peer describes its streams and both sides may negotiate. In any other call the share circle adds a second, video-only `m.screenshare` stream through `m.call.negotiate`. Stop Sharing (the circle, the system's menu bar item or a closed shared window) stops the track and capture at once and sends `video_muted` true, and only then removes the stream through `m.call.negotiate`; a failed removal leaves the stream muted and shows nothing. A share in a voice call opens the video window, and a camera that is on keeps its own preview tile above the share preview. The sharing state shows a filled circle and a "Sharing Screen" capsule on the self view that stays when the controls hide. The Open System Settings alert appears only for ScreenCaptureKit's user-declined error, during a call and before a call placed by sharing; `CaptureAccessPolicy`'s screen path (A105) neither preflights nor requests screen-recording access (`CGPreflightScreenCaptureAccess`, `CGRequestScreenCaptureAccess`) before the picker or capture, and every other failure reads "Couldn't share your screen" (an alert before the call, a failure text during it). (2) Hold: Hold Call and Resume Call lead the more menu. The held states are "On hold" and "Alice put the call on hold", each stated once, over a still, blurred last frame, or below the avatar when the remote area shows the camera-off state; the peer's hold wins the label when both sides hold. A remote hold is the peer turning its already negotiated audio m-lines send only or inactive; a new send-only `m.screenshare` m-line is a share, not a hold. While this side holds, every sender's track is replaced by none from the moment Hold Call is chosen, so no microphone, camera or screen media is sent whatever direction the offer uses; Resume Call restores each track at its earlier mute state, and a failed hold restores them at once. (3) Upgrade: Turn On Camera in a voice call renegotiates to video and switches the window to the video layout, and a remote upgrade or downgrade switches it. The layout follows negotiated video in either direction, camera or screen. Camera off in a video call stays the instant `video_muted` mute, and Fabric never sends a downgrade. (4) Remote streams: unlisted, unknown-purpose and streamless media are not drawn; a peer without `sdp_stream_metadata` gives only its first stream; remote camera off shows the avatar alone in place of black video; a remote `m.screenshare` stream fills the window aspect fit with a camera tile, and ends on removal or `video_muted`; while it is drawn the camera-off state is neither drawn nor announced. (5) Receiving a call placed by sharing: an invite whose metadata lists an `m.screenshare` stream and no `m.usermedia` stream rings as "Screen Sharing" with a `phone.fill` Accept, is answered with one `m.usermedia` stream holding the microphone and no camera, opens in the remote share state, and is "Screen sharing · 12 min" in [C11] (W14.5 draws it). After an answer is selected, mute states changed while ringing are sent again in one `m.call.sdp_stream_metadata_changed`. Gating (owner decision 15): Hold, Turn On Camera and mid-call sharing need neither the invite nor the selected answer at `version` 0 (only the number 0 is version 0; any other value, the string `"0"` included, counts as `"1"`, `voip_events.md` lines 15-17) and that the room lets the user and the peer send `m.call.negotiate` (the type on the wire, by the room version's power rules); mid-call sharing, and a camera in a call placed by sharing, also need the peer's `sdp_stream_metadata`. While a fact is unknown (Fabric calling, before an answer is selected) or false, these controls are not drawn; they are disabled only while connecting, renegotiating or on hold. Mutes have no gate: a refused `m.call.sdp_stream_metadata_changed` leaves the mute in place. Failures ("Couldn't share your screen", "Couldn't put the call on hold", "Couldn't resume the call", "Couldn't turn on the camera") take the status line or the name capsule for 3 s, shown even while the controls are hidden, and are announced. Circles that come and go keep the row's order, End fixed at the bottom trailing corner, with `standard` motion. The server's advertised versions gate nothing. Depends on the audit repairs A100 (negotiate rules), A102 (hold, with the audio-only remote-hold rule and the senders' track replacement above), A103 (upgrade), A104 (incoming metadata, keeping the audio of listed `m.screenshare` streams), A105 (the W12.1 `AccountCalls` screen-share entry point and outgoing stream labels, with no screen-recording preflight or request) and A121 (sharing during a connected call, with the stop-first removal above); W14.12 starts only after they merge, and PLAN's Depends-on column for W14.12 names them. | The audit found mod-voip_events#3, #6 and #10: hold, upgrade and incoming stream handling had no surface, and screen sharing was unreachable. The 2026-10-22 decisions settled screen sharing (start and stop at any time once connected, and before the call) and principle 15. |
| CR-W14-25 | W14.13 (with W14.3's window state and Help menu visibility and W14.9's Accounts form of CR-W14-27; repairs W0.4, W3.4, W6.1, W11.4, W12.1) | No frozen API changed; design additions to DESIGN 1.5, 3.3, 3.20, 3.29, 3.30, 3.31, 4.3, 4.5 and MAP §20, §29, §30, §31, applied to ES 1.4.5, 1.8.2, 1.8.8 and 1.8.11 by W14.13. (1) Account departure: W14.9 draws and places Sign Out of All Devices… and Deactivate Account… (DESIGN 3.24.1 to 3.24.3, CR-W14-27) by the one rule DESIGN 3.30 states: native on a legacy server; on OAuth Sign Out of All Devices… is absent whatever the account page lists, `org.matrix.devices_list` included, since no account management action signs out every session, and Deactivate Account… is a link only when the page lists `org.matrix.account_deactivate`, Manage Account… otherwise carrying the one sentence "Change your password, email and phone, or deactivate your account, on example.org's website."; W14.13 builds their consents (`account.logoutAll` and `account.deactivate` through `AccountDeparture`, `erase` only when `/versions` advertises v1.10 or later), the progress state and a sentence for every `DepartureOutcome`, with OK and no Try Again (EI 1.34, C54). The consent presenter builds no native consent while the server answers `/auth_metadata`, whatever the credentials' `auth_api`. A user's Cancel (W11.4's repair): `AccountDeparture` publishes the run's progress from the intent's row (not written; parked `interactiveAuthRequired` with the server's challenge, waiting for the user; `.queued` by `IntentRecords.lanePlace`; or in flight, heading its lane with no challenge stored) and gains `cancel()`, which cancels the written intent in the owner (`IntentEngine.cancel`) before it cancels the run; a row that cancel removed reads as `.ended(.cancelled)`, never as a success, so a departure cancelled while queued behind another account operation never sends later. The sheet shows Cancel while the intent is unwritten or queued and, as the stage's own Cancel, while it waits for the user at an authentication stage, never while a request is in flight. A stage's Cancel is the run's `.cancel` reply, which `OwnerOperations` writes as IntentControl's cancel; `awaitAuthentication` is a local step editable in place, so the cancel removes the row and no `/account/deactivate` leaves afterwards. A run that ends while queued offers Cancel Request, which calls `cancel()`; one that ends at a stage has `AccountDeparture.cancel()` remove the parked intent, which would otherwise hold `.serial(.accountSecurity)` with no way to answer it. (2) Server notices: a pinned `m.server_notice` in the room tagged `m.server_notice` is a tier-3 card (`serverNotice(active)`), never drawn from any other room, left out of Details > Pinned Messages by W14.8 (CR-W14-21), cleared when unpinned, a tier-2 line under a higher-ranked card; a usage-limit notice is not dismissible, an announcement is. (3) `delivery(.resourceLimited(adminContact:, message:))` is a tier-3 card quoting the server's message, worded for no particular request kind; W6.1's repair clears it when a later state-changing request succeeds, and it is dismissible unless the sync engine's `maintenance` retry waits on the limit. A pinned `m.server_notice.usage_limit_reached` notice stands for an active resource limit in one card. The account's tier-3 facts rank: health cards, suspended, resource limit, notice; a lower one is a tier-2 line. (4) `session(.restricted(.locked))` switches the window to W14.13's locked sidebar and pane views (`LockedAccountSlots`, W14.3) with no Sign In Again, the Filter menu's scopes and filters and Edit > Find disabled, cleared when a rate-limited `/sync` succeeds; W12.1's repair stores each account's lock (the fact and the server's reason) and `RestrictionBoard` starts from the stored locks at launch, so the locked views show from the first frame; `.suspended` is a dismissible tier-3 card, no control is disabled for it, and `RestrictionBoard` clears it when a later request of a kind the server refused succeeds (a parked `accountRestricted` intent's retry or the user's own). The generic `session(.restricted)` row of MAP §20 is replaced by these two. (5) Help > Contact Server Support… and its sheet over `DirectoryReader.supportContacts`, hidden through `FabricMenuVisibility` (W14.3 declares it and the Help menu's `menuNeedsUpdate(_:)`) when the window's account's support document lists no contact or support page; the sheet takes its account from its opener (the main window's account, or the Settings account from DESIGN 3.24.8's alerts); ES 1.8.8's Help row gains it, matching ES 3.1's `support.yaml` row. Admin contacts open only `mailto:` and `https:` URIs. PLAN W14.13, W14.3 and W14.15 and DESIGN 4.3 gain the checks named there, each with an offered and an absent side. | An audit against spec v1.19 found these capabilities with no surface: `logout_all` and deactivation were built (EI 1.34) but unreachable, and on OAuth servers nothing referred the user to the account management URL as the spec requires; the restriction banner could never show and nothing hid the interface of a locked account; active server notices had no special interface; `admin_contact` was dropped; and `support.yaml` had a reader but no menu item. A departure interrupted by the user only cancelled the run, so an intent queued behind another account operation could still send `/account/deactivate` after the sheet said nothing was sent. Owner decision 15 requires every addition to name the server or room fact that gates it. |
| CR-W13-6 | W13.1 (fix round 3), W11.6, W12.1, W0.5 | No frozen API changed (FabricHost, FabricAppRole and FabricTestHarness are not frozen targets). Every in-process footprint reader folds the figures of `proc_pid_rusage(getpid(), RUSAGE_INFO_V4)` into a per-process high-water mark and answers `lifetimeMaximum` as the largest of `ri_lifetime_max_phys_footprint` and every `ri_phys_footprint` it has read: `FootprintHighWater` behind the host's `OwnFootprint` (its `footprint` line, PN 4.4), `AppFootprintHighWater` behind the app's `AppFootprint` (`app.memory`, `app.mediaScroll`, ES 1.10) and `ProcessFootprintHighWater` behind the harness's `ProcessFootprint`. A reading's initializer is file-private to its island, so no reading has a maximum below its current figure. `ProcessFootprintFailure.implausible` now means a zero footprint only; `FootprintPeak.of` (FabricSystemTests) keeps rejecting a host mark below its current figure, which only a host without the fold answers. The package gains the test target `FabricHostTests` (`@testable import FabricHost`, part of `unit`, as `FabricBenchTests` is for `FabricBench`) for the host's fold. PN 4.4's `footprint` row updated. | The kernel moves its lifetime maximum after the footprint it tracks: one reading answered the current footprint 16 KiB above the maximum (sweep job 1022-003137-e255, `HostFootprintSystemTests`), and a probe saw it up to 368 KiB above with eight threads mapping memory. Readers that passed both figures through failed that test, and `FootprintPeak.of` and `ProcessFootprint.read` threw `.implausible` at random, failing BB-A22, PN-S28 and in-process footprint budgets; the true high-water mark is at least every footprint seen. |
| CR-W13-7 | W13.1 (fix round 3), W0.5 | Test only (no production behaviour or frozen API changed). ES 1.13.1: `RuntimeScenario.with` (the integration suite's runtime fixture, which runs the production `ProcessRuntime` and so production sync engines) checks the engine gate like `EngineFixture.with`: the test must hold it shared, or the scenario fails at once with `EngineGateFailure.notHeld` before any server starts; every runtime suite's test (`PresenceRuntimeTests`, `MarkedUnreadRuntimeTests`, `RecentEmojiRuntimeTests`, `SupervisionIntegrationTests`, `YieldIntegrationTests`, `PeopleSearchIntegrationTests`, `CatchUpPresentationTests`, `CatchUpPresentationBudgetTests`) carries `.engineGate(.shared)`, as `OwnMembershipRuntimeTests` did. `TimeLimitScopeTests.runtimeScenarioWithoutTheGateIsRefusedAtOnce` checks the refusal. | Only `OwnMembershipRuntimeTests` held the gate, so the other runtime suites' engines ran while a crash test held it exclusively with `sync.afterParse` armed for the whole process: `PresenceRuntimeTests.bootstrapChunkAfterTheChoiceKeepsItAtTuwunel`'s first skeleton failed with an injected local fault, its retry reached the proxy after the test's only clock advance, and the test waited 60 s for a bootstrap chunk that was never planned. |
| CR-W14-14 | W14.2 | Test and tooling only (no production behaviour, frozen API or BB shape changed). (1) ES 1.13.6: `scripts/test.sh design` runs `FabricDesignTests` (new test target, 1.5: FabricAppRole, FabricUI, FabricPresentation, FabricRuntime, FabricAccount, FabricStore, FabricNet, FabricTestHarness and the scratch facility; its `Fixtures` folder excluded from sources) with tuwunel and the nio venv, offscreen, without a permission or a session beyond the one every AppKit test uses; its Budget suites go to `bench`, `unit` skips the target, and `all` leaves the suite out because its renders take minutes. (2) ES 4.3: ES-S7's `swiftUIFormsPassAccessibilityAudit` also audits the forms wave 14 redesigns, whose accessibility tree is empty in process (DESIGN.md 5.4). (3) FabricTestHarness gains `Design/` (DESIGN.md 5.2 to 5.6): the render sidecar model and its JSON, render keys and the sets of the render matrix, the audits of 5.5 that read sidecars (`GlassAudit`, `CustomViewAudit`, `FeatureAudit`, `ColourAudit`, `SymbolAudit`, `ContrastSampler` over sRGB pixels, `MotionAudit`), the critic packet builder with the reference mapping of 5.6 (captures referenced in place, never copied; a reference library inside the tracked tree is refused), and the design corpus of 5.2 (`DesignCorpus`, its rows, raw registration with the corpus's localparts, the link preview fixture server; `Tests/Peers/design/` adds the nio commands that generate and send media). The harness keeps to Foundation (1.1, lint L1), so everything that needs AppKit (the view snapshot, the renderer with the offscreen artefact corrections of 5.4, the motion recorder) and `DesignScene`, which composes FabricAppRole, lives in `FabricDesignTests/Support/`. (4) BB 1.6 and lint L2 list `Tests/FabricDesignTests/Support/ViewTreeIsland.swift`, the first island of a test target: AppKit's `assign` key-view and text-storage properties and `NSAttributedString`'s attribute-run enumeration. | DESIGN.md 4.4 and 4.5: the wave 14 packages render through one harness and suite. |
| CR-W13-8 | W13.1 (fix round 4), W7.2 | Test only (no production behaviour or frozen API changed). PN 4.x's PN-S4 row contradicted 1.8.3 step 5 (CR-W7-12): it called any repeat of a revision, loud or quiet, a second add, while step 5 adds a listed first present at a revision above 1 (an add a crash, a quit's cancel or the last pass's one-second bound left unrecorded, updated since) again `.passive` and silent, in place. The product keeps 1.8.3; the PN-S4 row now says so, and PN-S42's row judges repeats the same way. The oracle `presentOnceWithSilentUpdates(in:)` (`CenterRecords.swift`) reads each row's final `notify_presented.revision` from the store after the adds (`StoreRows.presentedRevisions()`, `PresentedRevisions`, `PresentedReach`): one identifier and no later alerting add as before, every later add with new text is an update, a run of identical text after the first run is a quiet re-add of a later revision, and the first run may repeat only when the row reached more revisions than the adds show texts (otherwise it is revision 1, which an owner finding it listed records without an add). PN-S42's integrity variant reads the revisions the last owner left, before the restore replaces the store. `PresentOnceOracleTests` gains the cut-pass re-add, repeated re-adds, the re-added update, revision 1 repeated before an update, a message without a row and the per-identifier lookup. | W13.1 round 4: under `lazy-everywhere`, PN-S4's `midLastPass` failed at random although the product did what 1.8.3 requires: the trigger app's regular pass added rows already at revision 2 (the sender's name resolved after the decision, 1.7.8) quietly, its quit cancelled the pass before the record, and the last pass re-added them quietly with the same text, which the oracle read as a second post. |
| CR-W13-9 | W13.1 (fix round 4), W7.1, W10.3, W11.6 | No frozen API changed (FabricNotify, FabricRuntime and FabricHost are not frozen targets). (1) PN 1.8.3, W7.1's reconciler: the loop's feed task hands a wakeup to `ReconcileSignal.absorb(_:)`, which takes the subscription's records and advances the generation in one step under the signal's lock, and only when it took any; a wakeup the feed buffered for records an earlier drain already took no longer costs a pass. `PresentationReconciler.settlement()` answers `ReconcilerSettlement`: `settled(timedPassIn:)` when the loop waits for a signal, no pass runs, no trigger advanced the signal since the pass before that wait read it and the feed holds no ledger record (one it holds is absorbed by the check, as the feed task would), with the awake time to the wait's timed pass (the safety pass or a waiting row's staleness); `working` otherwise (passing, coalescing, retrying, a remainder, a signal or record pending, the timed pass due, or no loop). `AccountRuntime.reconcilerSettlement()` forwards it. (2) Test only: `FabricHost`'s owner line `reconciler` (`account`) answers `{"state": "settled", "timedPassInMilliseconds": n}` or `{"state": "working"}` (PN 4.4). PN-S4's `midLastPass` trigger waits, once the agent's network is gone, for a settled reconciler whose timed pass lies beyond the permission-reading jump, instead of sending `wake` and waiting for the end of a reconciler pass begun after a mark; `HostActivity`'s comment no longer names PN-S4. | The end of a pass begun after the mark was no sync point: the flush's ledger commit could begin it while the wake's signal, delivered to the runtime asynchronously, landed during it and scheduled one more regular pass; that pass waited out its 50 ms coalescing on the host clock, the permission-reading jump ended it at once, and it added every row before the yield, so the last pass had nothing to add and never reached the point (sweep cell `system-lazy-everywhere`, 1 in about 16 runs). The host had no observable state that showed the reconciler with nothing left to do. |
| CR-W13-10 | W13.1 (fix round 5), W7.2 | Test only (no production behaviour or frozen API changed). PN-S4's and PN-S42's oracle `presentOnceWithSilentUpdates(reaching:)` (`CenterRecords.swift`, CR-W13-8) found runs of equal text by comparing each add only with the add before it, so an older revision added again after a newer one (revision 1's text, then revision 2's update, then revision 1's text again, quietly) counted as three ascending revisions and passed, though the PN-S4 row calls revision 1 added again, loudly or quietly, a second add. The oracle now also requires every run of equal text to carry text no earlier run had: 1.8.3 step 5's quiet re-add in place repeats only the latest revision's text, and a message's revisions in PN-S4 and PN-S42 (a sender's name, a decryption) never return to an earlier text, so a returning text is an older revision added again. `PresentOnceOracleTests` gains revision 1 added again after an update. | W13.1 round 5 row check: the round-3, round-4 and round-5 row checks found that the oracle accepted the adds '@bob' (alerting), 'bob' (quiet), '@bob' (quiet) with the row at revision 2 as one presentation, so PN-S4 and PN-S42 could not fail for a stale revision re-added in place. |
| CR-W13-11 | W13.1 (fix round 6), W4.4, W8.3 | Test only (no production behaviour or frozen API changed). ES-B15 `media.transfer4G` (`MediaTransferLongTests`) and EI 1.33's 300 MB import (`KeyImportFootprintLongTests`) read the whole test process's `phys_footprint` (`FootprintSampler`), and `scripts/test.sh long` runs both suites in one `swift test` process at the same time, so the import's setup landed in the transfer's window. Both workloads now run in an exit-test child (`FootprintChild`, `FootprintWorkload`) that runs nothing else, as the integration suite's footprint budgets already do (BB 1.6's `OwnFootprintIsland` row); the child reports its pid, baseline, peak and the workload's result, the parent asserts the budget with the growth in its message and that the pid is not its own, and `FootprintChildTests` (default integration suite) checks that pid on every run. The transfer's child starts its own tuwunel under the server name `transfer.test`, so its template stays apart from the parent's under the shared run folder. ES-B15's and EI 1.33's budgets are unchanged. | W13.1 round 6 long cell: the transfer grew by 67.06 MiB against the 64 MiB budget while the import's arrange phase ran beside it; alone it grows by 57 to 59 MiB. `.serialized` orders only one suite's tests, so it could not keep the two apart. |
| CR-W13-12 | W13.1 (fix round 7), W11.6 | Test only (no production behaviour or frozen API changed). PN-S28c's 10-minute variant (`HostSoakSystemTests`) read one footprint a minute and bounded the median of the last three settled readings over the median of the first three at 1 MB, a bound of its own although the PN 4 row said "the same bounds" as the long run. With three readings a window, a peak the allocator kept for two readings at the end failed it. The variant now reads the agent's footprint at every 10-second tick of the schedule (`HostSoakSampling.everyTick`; the long run keeps one a minute for its hourly slope) and bounds the floor growth (`HostSoakFloorGrowth`): the smallest reading of the last three minutes minus the smallest of the first three after a two-minute warm-up, at most 1 MB, every reading still under 40 MB, and every reading printed on failure. Time-driven growth raises the floor; a kept or released peak raises only the readings it covers. `HostSoakOracleTests` (system suite, no server) checks the round-7 readings, a released peak, steady growth under recurring peaks, a falling floor and too few readings; a mutation that keeps 2 KB on every accelerated safety pass fails the soak. The PN 4 S28c row states both variants' bounds. | W13.1 round 7 `system-hostile` cell (job 1024-033449-efdb): the footprint was flat at 9.9 to 10.2 MiB for eight minutes, rose by about 3.6 MiB in the ninth and was already falling in the tenth (13.6 then 12.6 MiB), and the median oracle read 2.42 MiB of growth; the floors of the same readings differ by 0.08 MiB, and the run did not reproduce alone. |
| CR-W13-13 | W13.1 (fix round 7), W4.4, W0.5 | Test only (no production behaviour or frozen API changed). ES-B15 `media.transfer4G` is read in a defined allocator mode: the system allocator's space-efficient mode (`MallocSpaceEfficient=1`, PN F-PN33). The allocator reads the variable when a process starts and an exit-test child inherits its parent's environment, so `scripts/test.sh long` runs `MediaTransferLongTests` in a `swift test` call of its own launched with the variable (`SPACE_EFFICIENT_LONG_SUITES`), and the other long suites in a call without it, so no host or tool they start (PN-S28c's app host) changes mode. `FootprintMeasurement` names the mode the measuring child was launched in (`AllocatorMode`; only the value `1` turns it on), and the transfer test fails unless it is `spaceEfficient`. The test's own buffers leave the window: the source is written with one reused 8 MB block before the baseline, and the decrypted file, opened inside the window, is hashed after the peak is taken. ES-B15's 64 MB budget is unchanged and is stated as a bound on what the transfer pipeline holds (MEM-05; ES 4 budget row and the `long` suite text updated); the app itself keeps the default mode (PN 1.15). `RunnerSuiteSelectionTests` checks the two calls and their modes; `FootprintChildTests` checks the reported mode and the variable's values. Measured: growth 0.94, 2.39 and 4.33 MiB over a baseline of about 11 MB. A mutation that keeps every decrypted chunk in `FileAttachmentSink` fails the test (growth 3,897,265,752 bytes); the same fixed test launched without the variable reads 47.7 MB of growth over a 29.4 MB baseline and fails on the mode. | W13.1 round 7 long cell: in the default mode the allocator kept 56 to 64 MB of freed regions (CFNetwork's upload buffers, Network.framework's 4 MiB receive deliveries) while at most 5.9 MiB was in use, so the same transfer grew by 15 to 70 MiB and failed at 68.4 and 70.3 MiB; the test's own 8 MB hash buffers and freed source blocks were inside the window and the baseline. `malloc_zone_pressure_relief` returns nothing on macOS 27 (measured: 0 bytes after freeing 64 MB of 8 MB blocks), so relieving the zones before each sample could not define the state. |
| CR-W13-14 | W13.1 (fix round 7), W10.3 | Test host only (no production behaviour or frozen API changed). `FabricHost`'s control loop (`HostProcess.readControl`) ran each line in a child of a plain task group and never awaited one, so every ended child stayed allocated for the host's life, about 2.9 KB of live heap a line; it now uses a discarding task group (PN 4.4). The `footprint` line also answers `heapInUse`, the bytes in use in every malloc zone, read in the host's island `OwnFootprintIsland.swift` (`OwnHeap`, `malloc_zone_statistics`; BB 1.6's row for the island names the call), and the system suites' `HostFootprintReading` carries it. `HostControlLoopSystemTests.answeredControlLinesLeaveNoHeapBehind` sends an agent host 4,000 `status` lines after 200 of warm-up and bounds the growth of `heapInUse` at 1 MiB; with the plain group it grew by 19.7 MB (about 4.9 KB a `status` line), with the discarding group it fell by 13 KB. Every system-suite host had the leak; only the two-hour soak ran long enough to see it. With the fix, PN-S28c's two-hour run (job 1027-162832-8504, load 12.83 to 8.99) passed with a last-hour footprint slope of 0.00 MiB/h and a live-heap slope of -0.10 MiB/h. | W13.1 round 7 long cell (job 1024-033449-ca2f): PN-S28c's last-hour footprint slope was 1.29 MiB/h against 1 MiB/h, with the readings rising steadily from 10.3 to 12.6 MiB. The host's live heap grew linearly by 1.53 to 1.60 MiB/h in every run at the soak's nine control lines a minute, whatever the runtime did (no handovers, no wake handling, SQLite caches at 64 KiB), and stayed flat (0.06 MiB/h) with the discarding group; quiet runs passed only because the footprint lagged the heap (0.39 to 0.64 MiB/h). |
| CR-W12-48 | W12.10, W12.7, W0.1, W0.7, W10.3 | Agent access targets and bundle (AA 2.2, 3.2, 3.4; owner decision 17). BB 1.1 gains `FabricMCP` (level 2, library, implicit dependencies only, frameworks Foundation and CryptoKit: the MCP protocol with no Fabric domain knowledge), `FabricMCPRelay` (level 2, library, implicit only, Foundation: the relay pump), `FabricMCPBridge` (level 3, executable `fabric-mcp`, depends on FabricMCPRelay, frameworks Foundation, XPC and Dispatch), `FabricAgentAccess` (level 8, library: FabricMCP and every library of the agent's G3 closure at level 7 or below, FabricRuntime, FabricNotify, FabricSync, FabricSearch, FabricE2EE, FabricAccount, FabricNet, FabricVoIP, FabricWork, FabricPush, FabricStore, FabricAPI, FabricProtocol, FabricRichText, FabricCrypto, FabricStrings, so a later tool needs no dependency edit; Foundation, os) and `FabricAgentAccessFixtures` (level 9, test support: FabricAgentAccess, FabricTestDoubles); owner AA. `FabricPlatform` gains the dependency FabricMCP and the frameworks XPC and LightweightCodeRequirements; `FabricAgentRole` gains FabricAgentAccess; `FabricHost` gains FabricAgentAccess, FabricAgentAccessFixtures, FabricMCPRelay and Network (its loopback listener and relay only), the options `--agent-access off|on|fixtures`, `--access-port`, `--mcp-relay --port --client-identity`, `--registrations fixtures` and `--rate-limits lifted` (the throughput bench only), W12.10's protocol-only host mode over a fake `MCPHandler`, the control lines `approveAgentClient`, `denyAgentClient`, `setAgentClientScope`, `setAgentGrantOptions`, `revokeAgentClient`, `reviewAgentClient`, `answerAgentStep`, `answerParkedIntent`, `answerUIA`, `answerNeedsUser`, `writeAccountData`, `setAccessDemand` (W12.11's, test only), `clearAgentActivity`, `setAgentAccess`, `tearAgentStore`, `deleteGrantAnchor` and `writeGrantAnchor` (through the test secret store), `editAgentRequest` and `swapStepBodies` (file-level edits of `agent.sqlite`) and the probes `agentActivity`, `agentRequests`, `agentOperations`, `accessDemand`, `servingPlan`, `arrivalJournal`, `parkedAgentWork`, `bridgeTransfers`; W12.10, W12.11 and W12.7 each edit a named part of FabricHost's launch, control and probe files and run strictly in that order (PLAN 0); the test relay's identity travels in a FabricHost-only preamble, never in `BridgeHello`. `FabricPlatformProbe` gains FabricMCP and the `--access-listener` mode, the probe listener W12.10's platform legs run against before the server is wired into the agent (AA 18). G3 is unchanged (both new libraries are inside the agent's closure and reach no excluded target); G4 names `FabricAgentAccessFixtures` as test support and `FabricMCPBridge` as the one other bundled executable; G5 allows XPC and LightweightCodeRequirements in FabricPlatform and the bridge; G8 is unchanged (the `Fabric` node still depends on exactly the two role libraries; the bridge is not a `LaunchRole`). BB 1.4: the bundle gains `Contents/Helpers/fabric-mcp`, signed by `bundle.sh` before the app with the same identity, identifier `<bundle id>.mcp`, `--options runtime` and no entitlements, its designated requirement checked like the app's; the hardened runtime for the `Fabric` executable is not part of this record (CR-W12-58); `Packaging/agent.plist.template` gains `MachServices = { "@AGENT_ACCESS_SERVICE@" = true; }`, rendered from `Identity.plist` and checked like `ProgramArguments`, and BB-A32 covers the rendered `MachServices` dictionary. ARCHITECTURE 2 lists the new targets. | The owner's requirement 10: an always-running MCP server in the agent that stdio clients reach through a helper over an XPC Mach service (AA 3.1). The helper keeps the hardened runtime because it costs nothing, but no claim rests on it or on the peer requirement: with Fabric's Personal Team key usable by any same-user process, code-signature checks between Fabric's parts authenticate nothing against same-user code, so the agent measures the client from the kernel (AA 0.5, 3.5). |
| CR-W12-49 | W12.10 | BB 1.6 and lint L2 gain the island `Sources/FabricAccount/CodeIdentity/ProcessCodeCalls.swift`: `SecCodeCopyGuestWithAttributes` with `kSecGuestAttributePid` and `kSecGuestAttributeAudit`, `SecCodeCheckValidity`, `SecCodeCopySigningInformation`, `proc_pidinfo(PROC_PIDTBSDINFO)` (`pbi_ppid` and the start time) and the audit token's pid and pidversion, which take out-pointers and buffers; it holds these calls and nothing else (AA 3.5). The agent reads the connecting process's parent from the kernel and never believes the process's own report. FabricAccount already imports Security (G5). | The approved principal is the measured client app, never its self-asserted `clientInfo` (MCP `basic/index.mdx` 404-410), and the measurement is only possible through out-pointer C calls. |
| CR-W12-50 | W12.11, W0.2, W0.4 | Frozen additions (AA 6.3, 6.6, 13). FabricWork: `ActionClass` and `PayloadActionClass` (`.is(ActionClass)`, `.bySender(of:own:others:)` or `.cancellation`, a value that only stops the client's own operation and is accepted only through the gateway's cancel route), which every `RegisteredCommandPayload` declares per payload value by an exhaustive switch, so the class that decides admission and the Fabric-side step is the command's own (a `MembershipCommand` kick is `moderation`), never only the tool's (AA 4.2); `CommandOrigin.agentAccess(AgentAccessOrigin(client:tool:arguments:))` (`{"type":"agentAccess","client":"<hex>","tool":"<wire name>","arguments":"<sha-256 hex>"}`), carried under a new inbox payload version so an older importer leaves such a command in the inbox (BB 4.2, BB-A30; probe AA-P8); the origin binds an operation to its client, names its tool and holds the argument digest a reused `client_request_id` is checked against, so none of these depends on `agent.sqlite`; `OperationStatusReader` with each kind's registered status (`KindStatus`; `RegisteredSuccess`, an opaque box over the `Success` type each kind registers, so a new kind's success shape edits no frozen enum; `KindFailure` with registered failure reasons beside the frozen `TerminalReason`), wait reasons, needs-user reasons with a `NeedsUserDestination` (`.parkedIntent`, `.record` with an open `RecordSheetName`) and a `NeedsUserAnswer`, `needsConsent` for kinds the app submits, so attention and destinations follow the status, not `ParkReason` (AA 4.7), `CancelRule` and `CommandPreview` (additive package API), carried by `RegisteredCommandPayload`, through which a tool builds a payload; a kind is registered by the package that adds the first tool using it, beside the kind, and W12.11 registers those the initial tools and fixtures use; `work.withdrawCommand(commandID)`, after which the importer drops the row with a `cancelled` tombstone. FabricCore: `LogCategory.agentAccess`; `ClientKey` (16 bytes); `UserReadAction.agentAccess(ClientKey)`. BB 7.5 gains the intervals `access.call`, `access.wait`, `access.measure` and the event `access.refused`; BB 2.5's `ProcessSignals` gains `agentAccessChanged` (append-only); PN's `AssertedWork` gains `agentAccessCall`. | Agent-origin commands must be attributable and followable by any process; the activity log, PN's failed-send alert and the interface's pending echo read the origin. |
| CR-W12-51 | W12.7, W12.11 | BB 3.1 and 3.8 (AA 4.3, 11): `registry.sqlite` gains the module `agent_access` (tables `access_client`, `access_grant`, `access_control`), written only by the app with compare-and-set like `device_preference`; each grant's body is sealed under its account's sealing key with its generation bound (associated data `agent_access|access_grant|body|<client_key><account_key><generation>`), and a body that does not authenticate is ignored and logged as a fault; the app anchors each account's set of current grants in the Keychain item `agent-access.grant-anchor` (`current` and `next`, written before and after the rows, each an HMAC-SHA256 under a key derived from that account's sealing key with info `fabric.agentAccess.grantAnchor.v1`), and a grant set matching neither, a missing anchor while grant rows exist, or an entry that does not authenticate refuses every grant until the user reviews them, so restoring an older valid row or replacing the anchor undoes no revocation (the Keychain item's access list authenticates nothing against same-user code where Fabric's signing key is usable, AA 0.5); `access_control`'s `clear_activity_before` and `forget_all` carry one HMAC per account they cover over their kind, id, time and module generation, as step answers do, and are applied only with valid MACs, at the module's current generation and once (the agent records applied ids in `access_control_applied`); `device_preference` gains `AgentAccessPreference` (default on, settled by the product owner, owner decision 17). `agent.sqlite` (agent only) gains `access_request` (at most 64 rows; each row MAC'd per account under a key derived from the account's sealing key, info `fabric.agentAccess.request.v1`, over the measured `ClientCode`, host kind, display name, team name, icon path, declared `clientInfo` name, request code and activation-token hash; when an account is added the agent MACs only rows it measured in this process and rows that already verify under an earlier account, and deletes every other row, those written while no account existed among them; and the app computes the client key, the signer line and the title from the verified `ClientCode` and refuses to approve a row that does not verify), `access_step` (the step and prepared command sealed together with associated data binding step id, client, account and step kind; the app renders the preview from that sealed command), `access_catalog` (the catalog summary the running agent publishes for the app: tool names, titles, classes, file intake), `access_operation` (an index; ownership comes from the command's origin), `access_quota`, `access_control_applied` and `access_activity` (account-less rows capped at 2,000; a `history_reset` row after a recreate), whose target details are sealed under the account's key. `AccessGrantWriter` (FabricRuntime) is constructed only from the app role's registry writer. The values both roles must agree on (`ScopeAdmission` with each class's clause, `FabricStep`, the catalog summary rows, `SheetText`) live in FabricRuntime's `AgentAccess/`, so the app never builds the agent's catalog. | Approvals are always a user action in Fabric's own interface and survive power loss; the agent writes only what it observes; metadata about whom the user talks to gets the account's sealed-column protection. |
| CR-W12-52 | W12.11, W12.7, W11.1, W14.14 | PN (AA 2.3, 2.4, 2.7, 3.1, 4.4, 4.7, 9): 1.2.4's standing gains the preference `AgentAccessPreference` and the case `serving(.noAccounts)` / `serving(.onDemand)`, with `AgentPhaseCode` gaining `servingNoAccounts = 7` and `servingOnDemand = 8`, `AgentRegistrar`'s verify step (1.2.3) accepting a serving agent, `RegistrationState` gaining `serving(AgentInstance, ServingReason)` (`.noAccounts`, `.deliveryOff`), whose availability is `notWanted`'s, so the notification pane, the quit sheet and `EffectiveNotificationState` read it as they read `notWanted`, and `StartupMachine` following, and PN-S56 asserting its current claims under agent access off and `serving(.onDemand)` with nothing owned or synced under agent access on; the agent unregisters only when both background delivery and agent access are off; with delivery off it runs an episode for an account only while agent access demands it, which owns the account when no app holds `app.lock` and otherwise only vends its request sender for directory reads (a call in the last 120 s, a pending wait, subscription or channel connection, an agent-origin operation whose registered status is queued, running or waiting for anything but the user, so a flow waiting for another device's answer over sync stays synced, and not one that is terminal or needs the user; an intent resumed after the user answers in the app is running again, so the narrowed quit handover gives it to the agent), and PN's quit handover with delivery off hands the agent only the demanded accounts, under `PostingProfile.silent`: sync, decryption, intents and token refresh run, the ledger records `suppressed(.deliveryOff)` with each horizon advanced, nothing is presented and no health notice is posted; the sentence "a dormant or stopped agent never syncs or posts against the user's choice" becomes "while background delivery is off the agent posts no message, call or health notification; agent access's own notices (`fab1.a.request`, `fab1.a.step`, `fab1.a.attention`, `fab1.a.sent`) follow the agent access preference, not background delivery or `DeviceDelivery`; and with delivery off it syncs an account only while agent access demands it" (R2-NOTIFICATIONS-11 unchanged in intent for messages and calls; the notice carve-out was settled by the product owner, owner decision 17). 1.2.1: the plist's `MachServices` key. 1.5: "No XPC service is used" gains one scoped exception, agent access's client transport, which carries no decision that is not already a store row. 1.7.10 and 1.8.7: categories `fab1.a.request`, `fab1.a.step`, `fab1.a.attention` and `fab1.a.sent`, none with actions (a click opens the approval sheet or the step sheet, each only with the activation token its notice carries, the sheet the operation's needs-user destination names (a parked intent's or a record's) or the conversation), routed by the shared `NotificationResponseRouter` in either role, added by W12.7 to the shared notification files before W14.14 (which depends on W12.7) takes them over; 1.8.7's park alert, which covers `.notificationResponse` origin, extends to `.agentAccess` origin as `fab1.a.attention`, and `ParkedAgentWork` lists such intents on the app's launch. 1.15: agent-access rows (AA 14) and an exception to "no media" for media reads an approved client asks for; the agent never prefetches. | "Always on" with background delivery off must not post against the user's choice, and writes must still be carried out while the app is closed. |
| CR-W12-53 | W12.11, W12.4, W12.1, W9.1, W7.x (PN 1.7.4), W6.x (DC 4, 9.7, 12.1), W5.x (ES 1.5) | No frozen API shape changes beyond CR-W12-50. (1) DC 4: account-store module `sync` gains `access_arrival` and `access_arrival_epoch`, written by a commit-pipeline projection after the ledger's stage for each event at its first placement after its room's notification horizon (PN 1.7), whichever writer places it (a history fill that closes a post-horizon gap included), and for own membership changes; never for placement before the horizon or repair; a `gap` row for every gap placed after the horizon, and, for a room whose notifiability is not `.possible` (PN 1.7.4 step 11 skips those), the journal's own gap-work row and job mark, from which the job path PN uses creates DC's `sync.notificationGapFill` intent; at most 20,000 rows or 14 days per account, pruned in the writing transaction; compaction (W12.3) deletes the rows of events it evicts; written only while agent access is on and the account has at least one grant row, a new epoch when its first appears (AA 8.2). (2) DC 12.1: `sync.fillHistory(room, before:, limit:)`, registered `.localOnly`, run by the owner's pagination controller. (3) DC 9.7: `RoomCapabilities` built where it is not yet. (4) FabricSync: `AttachmentReads`, authenticated download with `AttachmentCipher` decryption in memory, never plaintext on disk, at most 4 MiB (G3 holds: no FabricMedia). (5) The journal records every room event type (with `type_nid`, `state_key_nid`), `settle` rows for late decryption, a settled watermark for highlights the ledger has not decided (at most its 30 s grace), and a non-timeline source on the same sequence: EI appends `to_device` rows for every to-device type outside its key-material list, Olm-encrypted or plaintext (verification messages are plaintext), with an `encrypted` flag, and account-data writes append `account_data` rows (AA 8.2). (6) FabricStore: `AgentRoomReadable`, conformed by every room-scoped person-facing read repository of FabricSync (DC) and FabricE2EE (EI), ES's being outside the agent's closure, with an enumeration test in `FabricSyncTests` (repositories W12.8 moves below G3 conform with the move) (safe ahead of use: built only from a room the grant's resolver returned); `AgentReadable`, an explicit list of account-wide read models, each conformed (applying the grant's predicate) by the package that adds the first tool using it and checked by AA-G22 through a leak probe; W12.11 conforms those the initial tools and fixtures use (AA 6.0, 4.10). (7) FabricRuntime: `ParkedAgentWork`, the agent-origin operations whose status is `needsUser`, with `AgentAttribution` (which also refuses an answer for a client whose access changed) and the `RecordSheets` table mapping each `RecordSheetName` to the interface's sheet; `AgentReadablePreference` for `QueryContext.device` (background delivery and agent access only; notification settings are the account store's `notify_prefs`, read through `AgentReadable` models). A read model's registration is its `AgentReadable` conformance plus its leak probe, which the first tool's scenario file declares. (8) Moves to agent-reachable modules: `EpisodeAccounts` becomes `ProcessAccess` in FabricRuntime; `AccountFeedRelay` and `CommitWait` move from FabricAppRole to FabricRuntime; `AccountCapabilities` and `AccountAction` (ES 1.4.7) move from FabricPresentation to FabricAccount, with `package typealias`es left in FabricPresentation, so callers keep compiling through their existing imports, files of wave-14 packages running beside W12.11 included. (9) The compaction hook of (1) and the settle-row hook of (5) are W12.11's, each with its test. (10) `sync.membership` is registered for every `MembershipCommand` value, with status, success, failure reasons and preview: own values on `RoomFacts.ownMembership`, values that target another person when that person's membership reaches the requested state, with a success naming the person. | The tools need these engine paths in the agent, outside G3's exclusions, with one code path per operation (Law 18). |
| CR-W12-54 | W12.8, W14.3, W14.4, W14.5, W14.7, W14.10, W6.x (DC 9.2, 9.5) | No frozen API changed. The headless cores of AA 6.5 move below G3 and the interface calls the moved code: `ComposerContent` and the Markdown mention pass (`AgentMarkdown`) to `FabricSync/Send/Compose/`; the message assembly of `TimelineSource` and `EventClassifier` to `FabricSync/Timeline/Assembly/` (`MessageAssembly`); the room-list filters and preview line to `FabricSync/Repositories/RoomList/` (`ConversationListing`); the `RoomActions` core to `FabricSync/Rooms/Actions/`; `DirectChats.openOrReuse` with DC 9.5's reuse order (File > New Message reuses an existing direct chat too); `AliasJoinPlanner` and `PublicRoomMapping` to `FabricSync/Directory/`; `RoomSettingsStates` to `FabricSync/Rooms/Settings/`. DC 9.5: `OpenDMCommand` payload version 2 carries a first message sent as a dependent send (`mustSucceedFirst`). DC 9.2: `sync.dismissInvite`, the local dismissal after a 404 decline or a 403 accept. FabricAccount: `ProfileEditOperation`'s display name is `UserText`. `scripts/read-evidence-allowlist.txt` gains `Sources/FabricAgentAccess/Tools/ReadMessages.swift`, and CR-W12-4's entry for `RoomActions.swift` moves with the core. W12.8 starts after the wave-14 packages that own the moved files. | A tool calls the interface's own engine path (Law 18); the agent cannot reach FabricPresentation or FabricAppRole (G3). |
| CR-W12-55 | W12.7, W0.1 | BB 1.7 gains lint rules AA-L1 (every tool with a scenario file that calls it), AA-L2 (no reveal in `Sources/FabricAgentAccess/Tools/`; one agent-access file on the reveal allowlist), AA-L3 (tool titles and descriptions are `StaticString` literals of at most 1,200 characters), AA-L4 (the system tests use only descriptor types of FabricAgentAccess), AA-L5 (only `AgentAccess.compose` constructs the server), AA-L6 (no agent-process code names the grant writer or `StepConsentSubmitter`; the only agent-access file on `scripts/consent-allowlist.txt` is `Sources/FabricRuntime/AgentAccess/AppSide/StepConsentSubmitter.swift`, constructible only from the app's grant writer), AA-L7 (tool bodies and event kinds reach the engine only through the seam: no `DatabaseReader`, SQL string or store row type, no `VisibleRoom` constructed) and AA-L8 (the generated `ProductionCatalogIndex.swift` equals what `scripts/generate-catalog-index.sh` writes from the tool, event-kind and resource files, and the generated `ToolCaseIndex.swift` equals what `scripts/generate-tool-case-index.sh` writes from the scenario files' `ToolCase` and `LeakProbeProvider` declarations) (AA 20.1, 5.8, 17.5); `scripts/test.sh` runs both generators before building and `scripts/bundle.sh` runs the catalog generator. `scripts/reveal-allowlist.txt` gains `Sources/FabricAgentAccess/Wire/TextValues.swift`; `scripts/consent-allowlist.txt` gains `StepConsentSubmitter.swift` (BB 5.4); `scripts/check-unloggable.sh` gains rows for `JSONValue`, `JSONView`, `BridgeFrame` and `AgentFrame` in the agent-access targets (BB 7.3, 7.6). | A new tool must not be able to skip its test, leak text into logs or build a destructive consent, and adding one must need no hand-edited catalog line (owner decision 17 item 2). |
| CR-W12-56 | W12.10, W12.7, W0.1 | REQUIREMENTS gains owner requirement 10 (the always-running MCP server; "Definition of done" becomes 11) and the section "Agent access"; its test-peer decision and "Third-party test counterparts" add the official MCP Python SDK (`mcp` 2.3.0, `.tools/venv`) and the `schema.json` of the three MCP revisions Fabric serves (2026-07-28, 2025-11-25, 2025-06-18) pinned in `.tools/mcp-spec` (specification commit `80041ab`). PLAN 0's counterpart rule adds the SDK and its identifier scheme adds the AA ids. `scripts/test.sh`'s preflight checks the SDK version and fetches the schemas (ES 1.13.6). | Owner decision 17: tests drive the server with a third-party MCP client against tuwunel through the production composition. |
| CR-W12-57 | W12.10, W12.11, W12.7, W12.8, W14.5, W14.7, W14.9, W14.11, W14.14, W14.15, W15.1 | PLAN gains four agent-access packages, split along the design's seams so no unattended run carries all of it: W12.10 (transport: probes, `FabricMCP`, `FabricMCPRelay`, the bridge, the listener and client measurement), W12.11 (engine additions and standing), W12.7 (the framework, fixtures, test kit and generic tests; depends on W12.10 and W12.11) and W12.8 (initial tools; depends on W12.7); PLAN 0's dependency rule names their exceptions: all run after W13.1 and strictly in the order W12.10, W12.11, W12.7, W12.8 (W12.11 depends on W12.10), because they share named parts of FabricHost's launch, control and probe files, the generated production catalog and test-case indexes and `.build/benchmarks/baselines/`, which PLAN 0's ownership rule allows only for such a chain; W12.8 also depends on W14.3, W14.4, W14.5, W14.7 and W14.10 (it moves code out of their folders, editing only the named old files and keeping their entry points as forwarders, so no file of W14.6 or another package still running changes), W14.9 depends on W12.7 (the Agents pane, now tiered opus), W14.14 on W12.7 (the `fab1.a.` rows in its notification files), W14.5, W14.7 and W14.11 on W12.11 (`ParkedAgentWork` for their park sheets; W14.11, which draws the "Requested by" block on the password sheet and registers the verification `RecordSheets` entry, is tiered opus), W14.15 on W12.8 (its call-site switches in FabricAppRole and FabricPresentation) and W15.1 on W12.8 (the trace and the mutation sample cover agent access). BB 9.1 gains AA-B1 to AA-B13 (AA 14); beside AA-B1 it states AA-B13's measured figure as the cost of agent access being on by default for users with background delivery off (a resident `serving(.onDemand)` agent where there was none), bounded by W13.1's agent budgets, and AA-B10's figure as the per-sync cost of the arrival journal for accounts with a grant, which is paid also while no client is connected and is zero with no grant. PLAN gains W12.9 (the hardened main executable, CR-W12-58), which nothing in agent access depends on. | Owner decision 17. |
| CR-W12-58 | W12.9, W0.7 | BB 1.4: the `Fabric` executable is signed with the hardened runtime (with `disable-library-validation` only if probe AA-P5 shows the re-signed WebRTC framework needs it), replacing "no hardened runtime". Split out of CR-W12-48: agent access does not depend on it. | Hardening defends against `DYLD_INSERT_LIBRARIES`, which needs same-user code execution, outside agent access's threat model (AA 0.5); it changes the W13.1-validated bundle, so it is its own package, gated on AA-P5, and judged on its own. |
| CR-W12-59 | W12.11, W11.1, W0.5 (FabricHost) | One FabricRuntime component, `ServingStanding`, decides standing (AA 2.3), the accounts an episode serves (owning them only while no app holds `app.lock`, otherwise vending their request senders) and its posting profile, from the preferences, accounts, `app.lock` and `AccessDemand`; `AgentLifecycle` turns its plans into episode moves, and `FabricHost --host-role agent` runs it in place of `HostStanding` (whose table becomes AA 2.3's without the stamp column; a host with delivery off and agent access on serves on demand). `ProcessRuntime` gains `OwnershipScope` (`.everyOwnable`, `.only(Set<AccountKey>)`), applied before acquisition, so an on-demand episode acquires only the demanded accounts and releases one without restarting. | The on-demand side of "always on" must run the code that ships in the system suites (REQUIREMENTS 5); `ProcessRuntime` owned every ownable account and could not own a subset. |
| CR-W12-60 | W12.11, W4.4 (FabricMedia), W14.x (the interface's media sends) | DC 12.5, ES 1.5.7, G1, G3: FabricMedia (level 4) cannot call FabricSync (level 5) and the agent cannot reach FabricMedia, so ES 1.5.7's preparation is split. `AttachmentPreparer` (`Sources/FabricSync/Send/Media/Prepare/`; FabricSync gains ImageIO and CoreGraphics) takes the AVFoundation-free part: the ImageIO sniffing of still and animated images, the size and limit checks, the GPS-free lossless rewrite (`ImageRewriter.withoutLocation`), ES 1.5.7's thumbnail rule (800 × 600 JPEG at 0.8, left out only when not smaller), animated images byte for byte, and the message content (`AttachmentContent`, moved from `MediaSends`), with FabricSync-level results (`PreparedAttachment` over `MediaFiles` and `StagedUpload`); the shared values `AttachmentKind`, `AttachmentGeometry`, `AttachmentDuration` and `SafeFileName` move to FabricProtocol `Content/Media/`. It reads a plaintext file (the interface) or staged ciphertext through a decrypting `CGDataProvider` (the agent) and writes through an encrypting `CGDataConsumer`, so location metadata is removed from ciphertext to ciphertext with no plaintext on disk. `PreparationBudget.interface` keeps ES 1.5.7's behaviour exactly; `PreparationBudget.agent` decodes thumbnails with subsampling, skips a thumbnail for a non-subsampling format over 4 megapixels and refuses (`file_not_prepared`) a re-encode over 4 megapixels rather than send a location. `StagingWriter`, which FabricMedia's video branch also needs (the video file and its poster frame) and FabricMedia cannot reach in FabricSync, moves to `Sources/FabricAPI/Staging/` with `StagedCiphertext`, its file sink and its random leaf name; FabricAPI (level 3, the lowest target both depend on that may do I/O, since FabricCrypto has none) gains the direct dependency FabricCrypto, the writer throws its own `StagingFailure`, and `StagedUpload` is built from a `StagedCiphertext`, so both preparers stage through one writer. FabricMedia's `MediaPreparer` keeps video and audio; the interface's `MediaSends` (FabricAppRole) calls `AttachmentPreparer` first and `MediaPreparer` for video and audio, and builds every message through `AttachmentContent` (Law 18); an agent's non-image file goes as `m.file`. Agent access's `FileInput` stages through it (AA 7.7), after the framework's location check and the user's Allow; the bridge reads files with the client's rights, by `statFile` then `readFile` frames. | Files in must be a framework mechanism now, inside the agent's closure and footprint budget, so a later send-file tool is one definition (owner decision 17). |
| CR-W14-28 | W14.9, W12.7 | DESIGN.md 3.24 and ES 1.8.11 (AA 16): Settings gains the Agents pane after Privacy & Security (with "Needs you", "New abilities to review", "Approvals need review", and the "Ask before sending files from this Mac" option shown only while the catalog offers a tool that takes files), the approval sheet (Fabric's own title and the generic icon for unsigned clients; the per-kind warning and "I understand" for terminals, interpreters, extension hosts, command-line agents, remote sessions, other programs (Electron applications whose fuses let them run as Node among them) and unsigned code; the "runs as node" line; the application's secondary line; the scope sentence generated from the catalog's action classes; with Read and Send, the checkboxes "Ask before messaging someone new" and "Ask before joining conversations", both off), the generic step sheet that renders any `FabricStep` template with its labelled rows and the prepared command's preview, and the activity sheet; `SettingsPane.agents`; `Destination.settings(.agents(request:))` for `x-fabric-open:settings/agents?request=<code>`, `Destination.agentStep` for `x-fabric-open:agents/step/<id>?token=<t>` (the step sheet only with the step's activation token, otherwise the step selected under "Needs you") and `Destination.agentOperation` for `x-fabric-open:agents/operation/<handle>`, which opens the parked intent's existing sheet or the record's sheet through `RecordSheets`; the step sheet's Allow for a `needsConsent` kind goes through W12.7's `StepConsentSubmitter` (FabricRuntime, on the consent allowlist, constructible only from the app's grant writer), which rechecks the grant and submits the agent's sealed command itself; the pane reads FabricRuntime's agent-access readers and writes through the app-only grant writer; the app host's agent-access control lines call the same writers. | Owner decision 17: each client app is approved once by the user in Fabric, and the activity log is visible to the user. |
| CR-W14-29 | W14.14, W12.7 | PN 1.7.10 and 1.8.7: W12.7 adds to the shared notification category set (the agent-access rows of `NotificationCategoryTable.swift`, `ResponseMapping.swift`, `NotificationContentMapping.swift` and of `NotificationResponseRouter.swift`), before W14.14, which depends on W12.7, takes those files over unchanged: `fab1.a.request` (a click opens the approval sheet), `fab1.a.step` (a click opens the step sheet), `fab1.a.attention` (a click opens the sheet the operation's needs-user destination names: a parked intent's, or a record's through `RecordSheets`) and `fab1.a.sent` (a click opens the conversation), none with actions, defined by W12.7 in `Sources/FabricPlatform/AgentAccess/`; their texts follow the notification privacy level, and they are posted while agent access is on whatever background delivery and "Notifications on this Mac" say (AA 2.7, CR-W12-52). | Approval requests and Fabric-side steps reach the user while the app is closed, and send notices are optional post-hoc confirmations. |
| CR-W14-30 | W14.11, W14.5, W14.7, W12.11 | DESIGN.md 3.22 and 3.24 "Agent-started parks" (AA 4.7): for an agent-origin operation whose status is `needsUser`, the re-authentication (user-interactive auth) sheet, the identity-gate and unverified-devices sheets reached from the transcript's "Not Sent" states, and the verification sheets show "Requested by <client>" with the client's icon and the command's registered `CommandPreview`, read through `ParkedAgentWork`'s `AgentAttribution` (W12.11), above their own controls; for a client whose access has since changed the block says so and the sheet offers Cancel only; the same park started by the user shows nothing new; each package that owns one of these sheets draws the block, tests it with its own model test and render, and depends on W12.11 (W14.5 and W14.7 the identity-gate and unverified-devices sheets, W14.11 the re-authentication and verification sheets and the verification sheet's `RecordSheets` entry); W12.7's AA-S23 checks the attribution through the host's `parkedAgentWork` probe. | A user must know an app started an action before typing their password or sending to unverified devices for it; without the line the sheets showed an agent's command as the user's own. |
| CR-W14-9 | W14.1 | No frozen API changed (FabricMedia's buckets are unchanged; FabricUI is not frozen). ES 1.2.6 and 1.5: avatars of 48 pt and more ask for the `scale320x240` server thumbnail and centre-crop it to their circle, avatars up to 40 pt keep `crop32` (drawn pixels up to 32) or `crop96`; FabricUI's `AvatarImageRequest` builds the request (role `avatar`, the avatars pool, downloaded automatically). Check `largeAvatarsRequestTheScaledThumbnail`. |
| CR-W14-31 | W14.1, W0.1 | No frozen API changed (FabricUI and FabricPresentation are not frozen targets). (1) BB 1.7 gains L17 Design tokens (`scripts/lint.sh`, one `bad*` and one `good` fixture root per case in `Tests/FabricToolingTests/Fixtures/lint/L17/`, `LintFixture.rules` 1 to 17); the existing literal colours, font sizes and symbols of FabricUI and FabricAppRole move to roles of DESIGN.md section 2 where the role is the same colour, and otherwise to `LegacyStyle` in `Sources/FabricUI/Design/`, unchanged, each entry naming the wave-14 package whose redesign removes it. (2) DESIGN.md 2.6: the contrast rules list Messages' own colours below the ratio in standard contrast (D24 extended), gate Increase Contrast for every pair with a Fabric-defined colour, and give Fabric's own high-contrast values for `bubbleLinkReceived`, `replyQuoteTextOwn` (dark), `tapbackHeart` (light) and the new role `pollUnvotedText`. (3) No forced high-contrast `NSAppearance` exists offscreen (`NSAppearance(named:)` answers with the standard one), so `DesignAppearance` matches the high-contrast names first and `DisplayOptions.contrast` also selects Fabric's high-contrast values (DESIGN.md 2.1, 5.4). (4) DESIGN.md 2.12: M34 reads `headerLine` 10 medium, as 2.2 does; M46's tolerance is ΔE 4. (5) The design token and component tests are in FabricUITests (suite `ui`); the relative times in FabricPresentationTests (`unit`). (6) Offscreen renders (`GalleryRenderer.bitmap(of:)`, and W14.2's `DesignScene` likewise) take the private `NSTextFieldSimpleLabel` fast-path subview out of every `NSTextField` before `cacheDisplay(in:to:)` (`OffscreenLabels`), because under `cacheDisplay` it draws a label's text twice and a translucent colour role nearly opaque (DESIGN.md 5.4). (7) The vision critic's third round (DESIGN.md 2.2, 2.3, 2.5, 2.8, 2.12, C16, C18, C20, C21, 3.14, 5.4, D6): the text-only empty state's body starts `emptyTitleToBody` (23 pt, M72) below the title's baseline; the monogram is 47 percent of the diameter (M73); `titleChipComposite` is 40 with a 22 pt large member (M9), as 50a shows, not 22; the pinned avatar's shadow is the view's `NSShadow`, since AppKit resets shadow properties written to a layer-backed view's layer; a verification request's card shows `person.badge.shield.checkmark` and may have no body; a card's primary button takes no key equivalent (3.20); `FormSectionBreak` draws a columns form's section break across the pane; renders draw label roles on glass at full opacity (`OffscreenGlass`); `TextRole.colour` names each text role's colour role. |
| CR-W14-32 | W14.1, W0.7 | No frozen API changed; ES 1.12 steps 4 and 5, E15 and BB 1.4's bundle layout. `scripts/bundle-app.sh`'s `app_icon` compiles the Icon Composer document `Packaging/AppIcon.icon` (owner decision 14) with Xcode's `actool` for macOS at Package.swift's deployment target, `--app-icon AppIcon --standalone-icon-behavior all`, into `Contents/Resources/Assets.car` (the AppIcon stacks of the default, dark and tinted appearances) and a static `Contents/Resources/AppIcon.icns` with every size from 16 to 1024 pixels, and writes `CFBundleIconName` and `CFBundleIconFile` (both `AppIcon`) from actool's partial `Info.plist`; an actool error or warning fails the step. It replaces the `sips` and `iconutil` step, so the bundle needs Xcode (E15). Checks: `iconStepCompilesTheIconDocumentWithBothAppearances` (FabricToolingTests, `unit`, unattended), and the opt-in `productionBundleIconIsPresentAndRenders` and ES-S3 `bundleCarriesItsKeysIconAndSignatureAndNoNestedBundle` read the assembled bundle's catalog with `assetutil --info`. |
| CR-W11-24 | W11.1 (W13.1 fix round 3), W9.1, W7.2 | No frozen API changed. PN 1.15: a `/sync` response that changes nothing costs the agent work bounded by its owned accounts and its pending candidates, rings and alerts, never by the stored history or the notifications shown. (1) FabricRuntime: `HealthNoticer` remembers the wants (wanted notices and held scopes) of its last pass that settled them, and a later pass with equal wants while the app does not run returns `HealthNoticePass.untouched` without reading the delivered list or `health_notice` (PN 1.10.3; the triggers are unchanged). `HealthNoticePass` gains `withheld` (the scopes whose add the permission did not allow) and `settles` (complete and nothing withheld), so a pass that could not add for want of the permission is never taken as settled. (2) FabricNotify: `notify` v1 (unreleased, the CR-W2-1 rule; no account-store fixture holds `notify` tables) gains the partial index `notify_candidate_waiting` (`source WHERE state IN (1, 2)`), which `InspectWaitingQuery`, read by `LedgerDeadlines` after every commit, now seeks (PN 1.7.1). Tests: `HealthNoticeTests.settledNoticeIsNotListedAgainUntilItsProblemChanges` and `healthyAccountIsListedOnceAcrossRepeatedPasses` count the delivered-list reads; `StatementPlanTests.ledgerDeadlineReadsSeekTheirIndexes` checks the deadline reads' plans; PN-S28's budget variant (`AgentSoakBudgetTests`) is the production-composition check. | PN-S28's 10,000-event budget variant failed alone on a quiet machine (0.61 to 0.65 s of idle CPU over 600 s against 0.6 s). The agent's own `storeCommitted` signal after each committed response poked the noticer, whose every pass read and filtered the whole delivered list: about 10,000 notifications in the soak, an XPC round trip to the notification center in the bundled app. An in-process sampler of the agent host (debug build, 150 s windows, 5 held and 5 early polls each) put 102 of 170 samples in `HealthNotices.reconcile` with 10,000 events stored; after the change the 10,000-event account used 0.06 s, as much as an empty one (0.06 s; before: 0.22 s against 0.08 s). The waiting-candidate read scanned every candidate (0.43 ms per commit at 10,000), small here but linear in history at PN-S28's full scale. |
| CR-W2-12 | W2.1, W0.2, W12.2, W4.3 | (1) FabricCore (frozen W0.2) gains one package read, `ServerName.hostname: String`: the grammar's `hostname`, the server name without `:port`, a bracketed IPv6 literal kept whole (`[::1]:8448` gives `[::1]`). (2) FabricAPI (not frozen): `DiscoveryProblem` gains `wellKnownUnavailable(NetworkFailure)`; `DiscoveryMachine` asks `.wellKnown(https://<hostname>)` and keeps `https://<server name>`, port included, as the fallback after "no information"; only a 404 (any body) and a request with no HTTP answer (`connectivity`, `outcomeUnknown`) are "no information", every other failure but `cancelled` and `protocolViolation` ends `.prompt(.wellKnownUnavailable(failure))`, and a 200 with an empty body is `.prompt(.wellKnownInvalid)` (ES 1.4.3 step 2, the ES `DiscoveryProblem` listing and EI's discovery row updated). `AuthCopy` has the case's sentence. (3) FabricSync (not frozen): `DirectoryReader.supportContacts` reads `/.well-known/matrix/support` under `.anonymous(https://<hostname of the user's server name>)` instead of the account's scope, and `PolicyServerDiscovery.lookup` asks `https://<hostname>` of the named server; a 404 stays the thrown `.rejected(_, status: 404)` that means no document (ES and DC module rows updated). | Spec v1.19 "Server discovery" and `support.yaml`/`policy_server.yaml` reach these documents on the server name's hostname and make every non-200, non-404 `.well-known` answer `FAIL_PROMPT`; Fabric asked `host:port`, the client API base URL with the account's token, and fell back silently on 5xx, 403 and 429 (audit findings cs-standards-discovery#0, #3, #7). |
| CR-W7-17 | W7.1 (W13.1 fix round 7), W12.4 | No frozen API changed (FabricSync is not a frozen target). DC 12.1 `sync.membership`: the observation and the read-back count a membership that can only have followed the accepted change as the change holding (`MembershipExpectation.isHeld(by:after:)`): the change's own membership; one that satisfies it whatever came before (a removal or an own leave whose user is now banned); and, after the server accepted the change, any membership the change cannot start from (an invite read back as `join` or `ban`, an unban as `leave`, `invite`, `join` or `knock`, a knock as `invite`, `join` or `ban`, a join as `ban`). A membership the change can start from stays absent (an invite read back as `leave`, a kick as `join` or `invite`, an unban as `ban`, a ban as anything but `ban`), so the change is sent again as before. After a refusal (`afterRejection`, backbone 4.5) only the first two count, since a refusal says nothing about where the target was. Both routes (the member endpoints and a guest's member-event state write) share the rule. | W13.1's `lazy-everywhere` sweep (`GuestOfferedActionsSystemTests/everyActionAGuestIsOfferedWorksBehindGuestStrict`): with `state_after` the store never saw the invite (the server left the silent target's member event out, D6), the target joined before the 30 s deadline, the read-back found `join` where it accepted only `invite`, the invite went out again into tuwunel's 403, the read-back after the refusal found `join` again, and the failed invite held the room's lane (C54): every later kick, ban, unban, setting and message in the room stayed pending in both roles. |
| CR-W12-68 | W12.1 (audit A27: R024, R025), W14.3, W14.10 | No frozen API changed (FabricAppRole is not a frozen target; FabricUI's `RoomInviting`, `Reporting` and their outcomes are unchanged). The window's invite, leave, decline and report backends follow their intents to the server's answer through `IntentFollower` (FabricAppRole, moved to its own file, with `end(of:shownBy:)` beside `createdRoom(of:)`): a command ends `accepted` once the store shows its effect (`CommandEffect`: `OwnDeparture`, `MemberInvited`, or `IntentStateOnly` for a kind that keeps succeeded rows) or its intent is past its request (awaiting observation, or kept succeeded), `failed` with the terminal reason as `RoomAdminFailure`, `withdrawn` when the intent was cancelled or removed before either, and `stoppedWaiting` when the caller stops; nothing returns while the intent waits or retries. A refused invitation, leave or decline is then removed from the room's lane by `FailedIntentDismissal` (in the owner through `OwnerAccess`, as EI 1.34's account operations remove theirs): the window has said why and offers no Retry, and a failed `sync.membership` head would otherwise hold every later send of the room behind it with nothing in the timeline to retry or cancel (C54); while another process owns the account the removal is logged and the head waits for the next cancel. (1) Invite People and `/invite` (`CommandInviter`) answer `invited` only once the server took the invitation and its refusal otherwise (`M_INVITE_BLOCKED`: "That person does not accept invitations from you."); an invitation still waiting keeps the sheet waiting within `InviteModel.limit`. (2) `RoomActions.leave(_:)` and the new `decline(_:)` return `DepartureEnd` (`left`, `refused(DepartureRefusal)` with `serverNoticeRoom` for `M_CANNOT_LEAVE_SERVER_NOTICE_ROOM` or `other(RoomAdminFailure)`, `stoppedWaiting`), and `RoomActions.init` takes the account's feed and `OwnerAccess`. Room › Leave and `/leave` keep the room and its inspector shown until the server took the leave (CR-W14-19's rule for W14.3's window commands, built here), and a refused leave or standing-bar Decline is said through `WindowPrompting.inform` with `AppCopy.departureRefused(_:of:)` until W14.10's Can't Leave and Can't Decline alerts replace it; `SessionServices` gains `inform`. (3) Reports (`CommandReporter`, replacing `ServerReporter`'s direct request) are the `sync.roomAdmin` actions `reportEvent`, `reportRoom` and `reportUser`, the `userVisible` intents DC 12.1 names, so a lost answer is sent again, a report made offline is sent after a relaunch, and a guest's ends refused at its request (DC 9.10); an event's blank reason is left out of the body, a room's and a user's is sent as typed. `RoomAdminBackends.init` takes the feed. ES 1.8.6 rule 10, 1.8.8 and the coverage rows of `report_content.yaml`, `report_content.md` (no `edge.report` kind exists), `invite_permission.md` and `server_notices.md` updated, and DC 12.2's failed-head rule names the window's removal. Tests: `RoomFormsCompositionTests` (`inviteBlockedIsReportedNotInvited`, `reportEachTargetSendsItsBody`, `reportWithALostResponseIsSentAgainThroughTheApp`, `aReportMadeOfflineIsSentAfterRelaunch`), `WindowCommandsTests` (`refusedLeaveKeepsTheConversationAndExplains`, `refusedDeclineKeepsTheInviteAndExplains`), `SlashCommandsCompositionTests.inviteCommandSaysWhenThePersonBlocksInvitations`; against tuwunel, `SettingsIntegrationTests.invitePermissionBehavesAgainstTuwunel` (Fabric's own `sync.membership` invitation of a user who blocks invitations ends `rejected(M_INVITE_BLOCKED)`, and, removed from the lane and with the block lifted, invites) and `MembershipRetryTests.refusedOwnLeaveStaysJoined`. FabricIntegrationTests does not link FabricAppRole (`Package.swift`), so the app's inviter itself is driven by the composition tests over the failed intent the integration test shows tuwunel producing. | The inviter answered `invited` once the command was in the inbox, so a server's `M_INVITE_BLOCKED` read as success (`invite_permission.md`); a leave cleared the window when it was queued, and a refused one (the server notices room, `server_notices.md`) left the room listed with no explanation; reports bypassed the designed durable intents (no resend after a lost answer, no offline queue, no intent-level guest refusal) and no test checked their request bodies. The tuwunel test of the inviter found that a refused invitation, as the head of the room's lane, held the room's next invitation (and any send) forever. |
| CR-W14-34 | W14.4, W14.3 (audit A72: R066, R067) | No frozen API changed (FabricAppRole and FabricPresentation are not frozen targets; FabricIntegrationTests gains the dependency FabricAppRole, test only). ES 1.8.8: `RoomActions` gains `markUnread(_:)` (`sync.setMarkedUnread` with the flag set, on an independent lane as the reset on opening; no receipt, no `m.fully_read`, `read_markers.md` "Unread markers"), `pin(_:order:)`, `unpin(_:)`, `moveToLowPriority(_:)` and `removeFromLowPriority(_:)` (`sync.editSharedDocument` `roomTags` edits on the room's tag lane, `tags.md`). Pin always queues `remove(m.lowpriority)` before `add(m.favourite, order)` and Move to Low Priority `remove(m.favourite)` before `add(m.lowpriority)`, whether or not the store shows the tag: the store learns tags only from the sync echo, so a read of it can miss a tag an earlier action just wrote, and the edit's own read of the server's copy sends nothing for an absent tag (DC 13.2). The actions do not gate on the account: W14.3 and W14.4 leave the tag actions out for guests through `AccountCapabilities.tagRoom`, and Mark as Unread is offered on every server and account (DESIGN [S4] row actions). FabricPresentation gains `PinOrder` (`Sources/FabricPresentation/RoomList/PinOrder.swift`): `appending(after:)` (0.5 with no ordered pin, else midway between the highest order and 1) and `between(_:_:)` (a drop between two ordered tiles, none before meaning 0 and none after 1) take orders as received, which may lie outside [0, 1], and answer `PinPlacement.order(TagOrder)` strictly between the neighbours and inside [0, 1], or `PinPlacement.renumber` where no such number exists, which W14.4's `PinOrder.spread` handles (DESIGN [C2]). PLAN W14.4 and DESIGN 4.3's `rowLabelsCarryCountsAndState` cover a marked-unread row. |
| CR-W13-15 | W13.1, W12.9, W12.10, W12.11, W14.0, W14.2, every package (test overhaul, run 17) | Plan and test rules only; no frozen API or production behaviour changed. Owner decision 18 (2026-10-27) sets the test rules, held in full in the new `docs/TESTING.md`: no flaky test, no wait on real time, leaks and growth by exact counts, performance by deterministic work counts with wall-clock figures as non-gating reports, crash safety by in-process fault injection with at most one real kill per store kind, per-test and whole-run time targets judged only by the serial `cost` run, server quirks as `ServerFace` cases with no proxy sweeps and no `long` suite, and no rewrite that weakens what a test proves; REQUIREMENTS gains "Test rules". PLAN section 0: the Done row requires each touched BB 9.1 row's counted test and admission for every new or changed test, and no longer FabricBench within budgets; the Budget paragraph becomes "no test asserts a duration, CPU time or footprint (L20)"; the suites lose `long` and `bench`, with `report` and `cost` dispatch-only; new rows "Checks and merging" (tiers T0 to T3 and the overhaul's transition rule) and "Overhaul exit" (10 green `all` runs on one tree, 5 unloaded under 10 minutes, one `cost` run with no test over target). W13.1's gate is lifted, amending CR-W13-1's "runs first": its engine fixes are on develop, its soak, budget and sweep checks become deterministic tests owned by the overhaul's packages, and W12.9, W12.10, W12.11, W14.0 and W14.2 no longer depend on it (AA's chain statement and owner decision 7 note it). The machine queue was retuned to match (owner-decisions 18). The test rules' lint numbers L17 to L28 collide with W14.1's L17 Design tokens (CR-W14-31), which becomes L29 when the lint engine ports it; `docs/TESTING.md` section 3 records the move. | The suites took 50 (system), 21 (integration), 17 (unit) and 11 (interop) minutes, the long suite 3 hours and each W13.1 sweep round about 5 hours, and 19 tests both passed and failed on one commit; agents spent most of their time waiting. Real-time waits, soaks and footprint readings caused nearly all of it, so the owner forbade them and the plan's gates had to stop requiring them. |
| CR-W13-16 | W13.1 (test overhaul, run 17: P0-BUDGET-NAMES), W1.5, W0.5, W4.4, W6.1, W7.1 | Test only; no frozen API or production behaviour changed. `scripts/test.sh` leaves every test whose ID holds `Budget` to `bench`. These tests assert no time, so they are renamed out of that selection and now run in `unit`, with what each proves unchanged: `MediaCacheTests.poolOverItsCapEvictsLeastRecentlyUsedToEightyPercent`, `SegmentCursorTests.standardSegmentLimitsSplitLargeRoomIntoPartsOfAtMost500Events`, `LateCatchUpDecryptionTests.lateDecryptedMentionJoinsTheSummaryWhenTheRoomAllowanceIsSpent`, `StreamReaderTests.partsRespectTheByteLimitAndKeepOversizedElementsAlone`, six `BenchScriptTests` (`...OverItsLimit...`, `...ToTheLimit`, `...WithoutALimit`), `TimingSamplesTests.reportCarriesTheDeclaredGateClassAndLimit` and `gatingReportWithoutALimitOmitsItsKey`, `RunnerSuiteSelectionTests.targetSuiteLeavesItsWallClockSuitesToBench` and `designSuiteRunsTheDesignTargetAndLeavesItsWallClockSuitesToBench`, and `RunnerScratchPathTests.benchSuiteRunsTheWallClockSuitesFromATestableReleaseBuild`. `FixtureMigrationTests.everyFixtureMigratesUnderBudget` is split. Its correctness clauses (every fixture present, the recorded version, readable at the current versions, no audit mismatch, the samples and the inbox line read back) become `everyFixtureMigratesAndReadsBack`, at 10,000 grown events of 16-byte payloads that no clause reads, the fixtures migrating side by side in roots of their own, in `unit` (C7, C24; DC C24 names both tests). The Budget test keeps only the 100 ms step timing at 100,000 events, which P-STORE-COUNTS replaces by step counts. The new tracked `scripts/coverage-suspended.txt` lists, one line per suite, each Budget suite's functional and count clauses that stop gating once `bench` leaves `all`: the clauses, the source paths they guard and the replacement package. Under the lease rule (P0-PROCESS), a change to those paths waits for that package or brings its own deterministic tests. The replacement package removes its lines, and X-DEBTS requires the file to be empty. TESTING.md 6 names both coverage-gap files (`scripts/test-verdicts.txt` pending lines and this one). ARCHITECTURE C7 and PLAN W1.5 name the new test. | Matching on the word `Budget` took deterministic tests out of every gating suite. With `bench` leaving `all`, the functional clauses of the real Budget tests would also stop gating without a record, so the gap is listed where the lease rule and the health run can read it. |
| CR-W13-17 | run-17 P0-DEL-SYS (W13.1 superseded by owner decision 18) | Tests only (no production behaviour or frozen API changed). The system, integration and interop tests the run-17 plan found nondeterministic (its `deleteNow` list: real sleeps, polls to wall-clock deadlines, real production timers and long polls, `phys_footprint` and slope oracles, stopwatch budgets, kill loops timed by polling, races the scheduler decided) are deleted, with every variant of the same name, as are the long suites `SimulatedYearLongTests`, `HostSoakLongTests`, `CrashAtomicityLongTests`, `MediaTransferLongTests` and `KeyImportFootprintLongTests` and the support only they used (`HostSoak`, `HostSoakOracleTests`, `HandoverStorm`, `HostPair`, the crash-round, storm, posting-mix, overnight, relay and audit helpers, and `FootprintChild`'s 4 GB and 300 MB workloads). The tracked `scripts/test-verdicts.txt` lists each deleted test as `Module.Suite/name | reason class | first commit | pending <package>`; a line becomes `replaced-by <new ID>` only when a newly named replacement passed admission and its mutation proof, and a run that discovers a listed ID fails (TESTING.md rule 1; the runner check comes with the event-stream report). Where a row of this document, PN, DC, EI, ES or AA names a deleted test as its check, that check is pending: the verdict file names the package that owes its replacement, and that package updates the row. `scripts/test.sh long` now selects no suite. | Owner decision 18 (2026-10-27): no flaky test may exist, no test waits on real time, and growth and performance are checked by exact counts. `hostIdleSoakHasNoTimeDrivenGrowth` failed 13 of 58 runs, the 4 GB transfer 6 of 29, and the baseline system run on e15803ce failed the soak. |
| CR-W13-19 | W13.1 (test overhaul, run 17: F-TIME-CORE), W0.2, W3.x, W4.x, W9.1 | FabricCore (frozen) gains the time kernel in `Sources/FabricCore/Time` (3.7): `Activity` (`untracked`, `tracked(ActivityLedger)`, `quiescent()`, `snapshot: ActivitySnapshot?`, `currentLabel`, `root`/`throwingRoot` task roots, the one L8 entry `ActivityRoot.swift`), `ParkToken` (park after registering, unpark before resuming), `withTrackedTaskGroup`, `withTrackedThrowingTaskGroup` (typed body error), `withTrackedDiscardingTaskGroup`, `withTrackedThrowingDiscardingTaskGroup` with `addTask(_ label:)`, `TrackedStream` (`makeStream(of:bufferingPolicy:)` returning `TrackedStreamPair`, `TrackedStreamBuffering`, `TrackedStreamYield`, `TrackedStreamTermination`; a termination, by `finish()`, a consumer's cancellation or the release of the stream, ends every parked consumer), `TrackedContinuation.wait` and `ExternalWait.wait(on:)` with `TrackedResumer`, `OpenedClock` (`continuous(of:)`, `suspending(of:)`, `now`, `elapsed()`, `sleep`, `wait(until:or:since:)`/`wait(for:or:since:)`), `ClockReading`, `TimedWake`, `Stopwatch` and `DiagnosticDuration` (not `Comparable`), and `TimeSource.activity` with `init(continuous:suspending:activity:)`; `.system` is untracked and `init(continuous:suspending:)` builds an untracked source. Moved into FabricCore with forwarding type aliases: `WakeSignal` (FabricRuntime/Supervision; now a tracked wait, with `waiterCount`, and a cancellation that finds no parked waiter, because the generation had already moved or `notify()` took the waiter first, no longer leaves its ticket behind), `SystemSleep` (FabricNet/Clock; now an external wait named `SystemSleep`, `armedTimers` kept) and `JitterSource` (FabricWork/Engine; `next()` is package). Production behaviour is unchanged: every production source is untracked. The aliases and the untracked initializer go when the clock packages have migrated (C-DONE). ES 1.3 names SystemSleep's new home. Tests: `ActivityTests`, `OpenedClockTests` (counts only, no real-time wait). | The manual test clock (F-MANUAL-CLOCK) must know when everything a wake set in motion has reached its next wait, without yield loops or wall-clock polling (owner decision 18); that needs a busy count that no tracked wait can let fall to zero while a wake is in flight, tracked groups for the races and loops, and one opened clock instead of eight per-module copies. |
| CR-W13-23 | run-17 P0-RUNNER (ES 1.13.6) | Tooling only (no production behaviour or frozen API changed). `scripts/test.sh` loses the `long` suite (`LONG_SUITES`, `SPACE_EFFICIENT_LONG_SUITES` and its `MallocSpaceEfficient=1` launch; the LongTests suites were deleted by CR-W13-17) and asking for it is refused as an unknown suite; `all` no longer runs `bench`, which stays a dispatch the daily health run calls, so no wall-clock figure can fail `all`; the lint preflight runs only for `all` and the new `lint` run (`scripts/lint.sh` alone with the run's temporary and build folders, arguments after `--` passed on, a `--filter` refused), so a suite or one-test run never waits minutes for lint; `ui` runs FabricAppRoleTests beside FabricUITests and `unit` skips that target, so the app role's interface tests run once; a run whose environment sets `FABRIC_PROXY_PROFILE`, even to nothing, is refused before anything starts, since profiles are cases of the tests that need them. `--skip Budget` stays until E-RUNNER-FINAL. Tooling tests: RunnerPreflightTests (new), RunnerSuiteSelectionTests, RunnerScratchPathTests and RunnerTemporaryFolderTests updated; the three long-suite selection tests and the renamed long-related tests are listed in `scripts/test-verdicts.txt`. |
