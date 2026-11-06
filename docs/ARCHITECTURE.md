# Fabric architecture

Fabric is a native macOS Matrix client (Matrix v1.19, end-to-end encryption
included) written in Swift 6.4 with SwiftPM (Xcode installed for signing and the
optional Instruments and UI-automation layer, ES 1.10.1).
This file is the entry point: the system on one page, the target graph, the
decisions that shape it, an index into the detailed documents, and a
traceability matrix from every law and every critical failure mode to the
mechanism that prevents it and the test that proves it. Everything here is
derived from `docs/REQUIREMENTS.md` and `docs/research/FAILURE-MODES.md`;
nothing is inherited from Element, matrix-rust-sdk or matrix-js-sdk.

| Document | Content |
|----------|---------|
| `architecture/00-backbone.md` (BB) | Binding cross-cutting contracts: target graph, data flow, fenced single writer, durable intents, typed failures, concurrency, observability, parsing, budgets, acceptance tests BB-A1 to BB-A33; role dispatch is specified only in BB 1.4.1. |
| `architecture/10-process-and-notifications.md` (PN) | The app and headless agent roles of one executable, registration, ownership choreography, push evaluation, the notification ledger and presentation reconciler, rings, delivery health, receipts. |
| `architecture/20-data-core.md` (DC) | Storage engine and schema, intent engine, sync engine, timeline and gaps, relations, rooms, room list, counts, send pipeline, shared documents, search, growth. |
| `architecture/30-e2ee-and-identity.md` (EI) | Olm, Megolm, keys, device lists, decryption, verification, cross-signing, secret storage, backup, Keychain custody, credentials, login, logout. |
| `architecture/40-edge-and-surface.md` (ES) | Endpoints, request coordinator, auth edge, media, calls and WebRTC, rich text, all UI, launch, budgets harness, bundle assembly, test infrastructure. |
| `architecture/50-agent-access.md` (AA) | Agent access: the always-on MCP server in the agent role, its `fabric-mcp` bridge and XPC transport, client approval and scopes, the tool framework and registry, every mechanism with its fixture tool, events, resources, errors, the activity log, budgets, the initial tools, the test kit and generic tests, adding a tool. |
| `architecture/attacks/*.md`, `RESOLUTION.md` | Adversarial reviews and the decision on each of their 48 breaks; round two in `attacks/round2/` and round three in `attacks/round3/`, each with `RESOLUTION-*.md`; the round-three integration pass in `attacks/round3/INTEGRATION.md`. |
| `PLAN.md` | Waves of work packages with tests, spec coverage and failure-mode ownership. |

## 1. The system on one page

```
                              Fabric.app: one bundle, one executable, one bundle identifier, one notification permission
                 UI role (started by the user; owns sync while running)      headless agent role (started by launchd, always running)
                 ┌──────────────────────────────────────┐            ┌──────────────────────────────────────┐
  user ─────────▶│ FabricUI ─▶ FabricPresentation        │            │ (no UI; activation policy .prohibited)│
  attention ────▶│ AttentionPublisher (raw facts)        │            │                                       │
                 │        │ CommandSubmitter              │            │  CommandSubmitter (notification       │
                 │        ▼                               │            │  replies, Mark as Read, Decline)      │
                 │  inbox.sqlite (power-safe) ◀───────────┼────────────┼──────────┘                            │
                 │        │ import (owner only)           │            │                                       │
                 │  FabricRuntime: one AccountRuntime per account, in whichever process holds owner.lock    │
                 │  ┌───────────────────────────────────────────────────────────────────────────────────┐   │
                 │  │ SyncEngine ─ /sync (classic, since from store) ─▶ stream parse ─▶ segments ─▶       │   │
                 │  │ FencedWriter.write: to-device+keys (EI) │ rooms: state, timeline+gaps, receipts,    │   │
                 │  │   redactions, decryption │ projections: relations, summary, counts, call state,     │   │
                 │  │   NotificationLedger (first placement after horizon; notify_presented rows),        │   │
                 │  │   list order, search                                                                │   │
                 │  │ IntentEngine: sends, key shares, receipts, gap fills, identity ops (commit, then act)│   │
                 │  └───────────────────────────────────────────────────────────────────────────────────┘   │
                 │  accounts/<key>/store.sqlite (fenced by generation; power-safe)                          │
                 │  ChangeFeed ─▶ view models (one diff per frame)  │  owner's PresentationReconciler        │
                 │                                                  │  converges the OS on notify_presented  │
                 │        ▼ UserNotifications (one delivered list, PN 1.8)                                 │
                 └──────────────────────────────────────┘            └──────────────────────────────────────┘
                     every request: FabricNet RequestCoordinator (deadlines, breakers, 429, single flight) ─▶ homeserver
```

The two processes run the same `Fabric` executable: the UI role by default, the
headless role when the launchd job started by `SMAppService` passes the agent
role argument (BB 1.4, 1.4.1). Role dispatch happens in `main.swift` before any
UI type is touched, through `LaunchRole.select` (FabricCore), which refuses any
malformed role argument instead of falling back to the UI role; WebRTC and every other UI-only component are constructed
only in the UI role.

- **One fenced writer.** Each account store has exactly one owner process,
  decided by a kernel `flock` and fenced by a generation checked inside every
  write transaction (BB 3). The app owns while it runs; the agent owns
  otherwise. Crypto APIs take `inout WriteTransaction`, which exists only in
  the owner, so two processes can never advance a ratchet.
- **The database is the model.** A sync response is applied in bounded,
  idempotent segments, each one transaction that also recomputes every derived
  value (projections); the acknowledging position moves only in the final
  segment (BB 2.2). Memory holds pages and byte-capped caches.
- **Notifications are a projection.** The ledger runs in the transaction that
  places events. An event can notify exactly once: at its first placement after
  its room's notification horizon, whichever writer places it. The decision
  commits as a `notify_presented` row, and the owning process's
  `PresentationReconciler` converges the operating system's one delivered list
  on those rows (PN 1.8). Gaps after the
  horizon are filled by a durable intent that the agent runs too. Live versus
  catch-up is measured, not remembered (PN 1.3.4, 1.7).
- **Every side effect is an intent.** Commands are durable in the inbox before
  the user's text leaves memory; intents commit exact request bytes before
  acting, resume after any crash or handover, and retry under one policy
  (BB 4).
- **The main thread only draws.** Store, crypto, network, parsing, layout and
  decoding are actor-isolated or `@concurrent` (BB 6).
- **Agents use Fabric through the agent.** An MCP server runs in the headless
  role whatever the app does: clients start the bundled `fabric-mcp` helper,
  which pumps lines to the agent over an XPC Mach service; reads come from
  the account store and writes are inbox commands like the interface's. Each
  client app is approved once in Fabric, and every action is in an activity
  log (AA).

## 2. Target graph

A target depends only on strictly lower levels; `Package.swift` refuses to
evaluate otherwise, and the agent role's library closure excludes all UI,
media, WebRTC and test code (BB 1.2 G3, G8; BB-A20, BB-A28). The agent is not a
separate executable: `FabricAgentRole` is a library, and the one `Fabric`
executable only dispatches to `FabricAppRole` or `FabricAgentRole` through
`LaunchRole` (FabricCore; G8, L15, BB 1.4.1). `FabricHost`, `FabricBench`,
`FabricPlatformProbe` and `FabricTestDriver` are test executables, never bundled
in production (G4). The bundle's one other executable is the `fabric-mcp`
helper (`FabricMCPBridge`, AA 3.2), which links no engine code and runs only
while an MCP client runs it.

| L | Targets |
|---|---------|
| 0 | `FabricJSON`, `FabricSQLite` (unsafe island), `WebRTC` (binary), `FabricTestScratch` (test) |
| 1 | `FabricCore` (identifiers, `Knowledge`, failures, retry policy, wrappers, clocks, `AttentionFacts`, `SyncBatchKind`, `ReadEvidence`, `DestructiveConsent`, `LaunchRole`), `FabricTestScratchTesting` (test) |
| 2 | `FabricProtocol`, `FabricCrypto`, `FabricStore`, `FabricMCP` (the MCP protocol, AA), `FabricMCPRelay` (AA), `FabricTestHarness` (test), `FabricTestTime` (test) |
| 3 | `FabricAPI`, `FabricWork`, `FabricPush`, `FabricRichText`, `FabricStrings`, `FabricMCPBridge` (the bundled `fabric-mcp` helper, AA), `FabricTestStore` (test) |
| 4 | `FabricNet`, `FabricE2EE`, `FabricAccount`, `FabricVoIP`, `FabricMedia`, `FabricTextLayout`, `FabricTestServer` (test) |
| 5 | `FabricSync`, `FabricSearch`, `FabricCallMedia` |
| 6 | `FabricNotify` |
| 7 | `FabricRuntime` |
| 8 | `FabricPlatform`, `FabricPresentation`, `FabricAgentAccess` (AA), `FabricTestDoubles` (test) |
| 9 | `FabricUI`, `FabricAgentRole`, `FabricAgentAccessFixtures` (test) |
| 10 | `FabricAppRole`, `FabricHostKit` (test: the test host as a library, BB CR-W13-102), `FabricBench` (test), `FabricPlatformProbe` (test), `FabricTestDriver` (test) |
| 11 | `Fabric` (the one executable: role dispatch only; both roles), `FabricHost` (test: the test host's entry point) |

## 3. Key decisions

| Decision | Reason |
|----------|--------|
| The app (UI role) and an always-running headless agent role of the same executable (`SMAppService` agent) share one store and one sync position, ownership by `flock` plus a fencing generation; no wall-clock leases, no XPC between the roles (BB 3, PN 1.2, 1.5; agent access's client transport is the one scoped exception, AA 3.1) | Notifications must arrive while the app is closed; two writers corrupt Olm/Megolm (Laws 1, 2); a suspended process keeps a kernel lock, so no timeout can steal ownership (C11). |
| Classic `/v3/sync` only, acknowledged by the committed `since`; sliding sync never used (DC 6.1) | One acknowledging path (C19, C55); MSC4186 is not v1.19. |
| Sync responses streamed and applied in idempotent segments; position in the final segment (BB 2.2) | Bounded memory in the agent and bounded transactions for any catch-up size (C53, C76, C82, attack R1-P3). |
| Every derived value is a projection in the same transaction, `apply` incremental, `rebuild` for audit and repair (BB 2.3) | Law 4; no lost triggers (C87); self-healing without "clear cache" (C23); cost O(change) (Law 11). |
| Notification eligibility = first placement after a persisted per-room horizon; classification from measured observation windows and clamped ages (PN 1.3.4, 1.7.3); presentation by the owner's reconciler over rows committed with the decision (PN 1.8) | Exactly one notification per event regardless of which writer stores it or how ownership moved (C1, attacks R1-IC-01, R1-IC-03, R1-B1). |
| Durable intents with commit-before-act, idempotency keys, typed resumption (resend vs rebase), one retry policy (BB 4) | Law 3; no duplicate or lost sends, keys or shared-document edits (C22, C32, C39, attack R1-IC-07). |
| Per-file durability: power-safe for store, inbox, registry; crash-safe elsewhere; echo from memory (BB 2.4) | Power-loss safety where it matters without 100 ms echoes under disk load (attack R1-P7). |
| Typed uncertainty everywhere (`Knowledge`, sticky tri-state encryption, coverage enums) and `DestructiveConsent` (BB 5) | Law 8: unknown never becomes absent or plaintext; nothing destructive is automatic (C26, C30, C62). |
| Olm, Megolm, SAS, SSSS, backup implemented in Swift on CryptoKit/CommonCrypto, checked against vodozemac case by case (EI 1.3) | Requirement; no foreign pickle format to migrate (C7, C65). |
| Custody unit = store + sealing key + credentials + Olm identity, bound to the Mac, with a custody watermark mirrored into the Keychain before any outbound output leaves and a server marker checked once per boot session (EI 1.6, 1.7) | Law 10; any store-only restore detected without rotating on handovers (C9, C13, attacks R1-P9, R2-INTEGRITY-03). |
| One bundle, one executable, two roles, signed with the owner's Apple Development certificate (stable designated requirement) (EI K10-K12, BB 1.4, PN 1.2) | The agent shares the app's notification permission and reads its Keychain items silently across rebuilds; a nested helper can never get permission. |
| Encryption in two steps bound by a session reference (EI 1.17) | An event can only be encrypted with a session whose key shares it waited for (C39, C41, attack R1-IC-06). |
| Local push evaluation and counts over decrypted content; server counts as hints (PN 1.6, DC 11) | Law 17 (C4, C42). |
| Search as a blind-token FTS5 projection in the account store (DC 14) | One store, one key, same transactions; encrypted rooms searchable (C95, C96). |
| AppKit for custom and high-volume surfaces, SwiftUI only for standard-control forms; `NSTextView` composer (ES 1.8) | Law 18: native input methods and accessibility (C102, C103). |
| WebRTC M154 binary framework is the only third-party code, constructed only in the UI role (BB 1.4, ES 1.6) | Owner decision; the agent role stays small (C80). |
| An always-on MCP server in the agent role, with a stdio helper over an XPC Mach service, approval in Fabric's own sheet of the client app the agent measures from the kernel's parent record, typed tool definitions whose schemas come from Swift types, durable commands for every write, a long-poll event tool beside every push route, and an activity log (AA) | Requirement 10: agents use Fabric while the app is closed, later tools are trivial to add and test, and nothing reaches Fabric's data without the user's approval. |
| Tests only against tuwunel, matrix-nio, vodozemac and aiortc (and the official MCP Python SDK for agent access); weaker oracles labelled (BB 11, each document's section 4) | Requirement 5 and the owner's test-peer decision. |

## 4. Traceability matrix

Mechanisms name the document and section; tests are Swift Testing functions
or acceptance tests named in that document, written with the document's prefix (BB-A, PN-S, PN-T, PN-P, ES-B and so on; the scheme is stated once in PLAN section 0).

### 4.1 Laws

| Law | Mechanism | Regression tests |
|-----|-----------|------------------|
| 1 Acknowledge only what is durably processed | One acknowledging stream, `since` read from the store per request, position only in the final segment, power-safe account store (BB 2.2, 2.4, 2.6; DC 6.3) | BB-A4, BB-A5, BB-A22 |
| 2 One writer, fenced, no wall-clock leases | `flock` plus generation in every transaction; capabilities as types; lease-scoped caches; a yield that cancels byte-less requests and finishes flowing responses (BB 3; PN 1.3) | BB-A1, BB-A2, BB-A3, BB-A33, PN-S34 |
| 3 Durable, idempotent, resumable work | Inbox, intents, commit-before-act, typed resumption, import tombstone (BB 4) | BB-A11, BB-A12, BB-A15, BB-A19, BB-A25, BB-A27 |
| 4 Derived state is a projection | Projections in the commit pipeline, incremental `apply`, digest audit; ledger journal (BB 2.3; PN 1.7.11) | BB-A9, DC `incrementalProjectionEqualsRebuild` |
| 5 One persisted order with explicit gaps | Order keys, sequences, gap rows, one merge algorithm; notification horizon and gap fill (DC 7; PN 1.7.3, 1.7.7) | DC `mergeMatchesReferenceModel`, PN-T14, PN-S6a |
| 6 Replace state from snapshots; repair per room | Snapshot-only state replacement, coverage enums, quarantine, chunked repair (DC 6.6, 6.7, 6.9; BB 2.7) | BB-A14, DC `corruptedNameEncryptionCountRepairedWithinOneCycle` |
| 7 Decide on whole batches | A room's whole delta in one segment, reduction before decisions, batch limits across segments (BB 2.2; PN 1.7.4) | PN-S6, PN-S10, PN-T6, DC `readElsewhereDuringSleepNotNotified` |
| 8 Explicit uncertainty; never destructive | `Knowledge`, sticky encryption, coverage, custody verdicts, `DestructiveConsent` (BB 5) | BB-A10, EI `keychainUnavailableNeverWritesOrDeletes` |
| 9 Lenient, lossless, isolated parsing | Grammar-strict documents, `Decoded<T>` per item, raw bytes kept, signatures over original bytes (BB 8) | BB-A13, spec-minimum profile run |
| 10 Identity, store, credentials together | Account directory per (user, device), sealed credentials in the store, host UUID, a custody watermark mirrored into the Keychain before any outbound output leaves, a server marker checked once per boot session (BB 3.1; EI 1.6, 1.7) | EI `deletedStoreNeverReusesDeviceIdentity`, `copiedStoreIsRetiredBeforeAnyOlmUse`, `sameBootDirectoryRestoreIsRetiredBeforeAnyOutboundUse` |
| 11 Cost scales with change and visibility | Incremental projections, windows, page queries, segments, chunked jobs, byte-capped caches (BB 2.3, 3.5, 6.6) | DC bench (40 rooms × 1,000 unread), ES-B4, ES-B13 |
| 12 The main thread only draws | Actor and `@concurrent` APIs, framework fences per target (BB 6.2) | counts, never timing (BB 6.2): snapshot reads started on the main thread and per-frame applications counted, the timeline's and composer's work counted (`LayoutWorkMeter`); a main-thread interval is a signpost and report figure only |
| 13 One request coordinator | Only FabricNet uses URLSession; deadlines by profile; breakers, 429 pauses per operation, single flight (BB 1.2 G5; ES 1.3, 1.3.5) | BB-A16, ES `deadRemoteServerYieldsAtMostTwoKeyQueriesPerTenMinutes`, `joinRateLimitDoesNotDelayMessageSends` |
| 14 Monotonic timers, server freshness | Clocks by purpose; age as clamped evidence; persisted deadlines and the token schedule on the homeserver clock (BB 3.7; EI 1.2 E9, 1.10) | PN-T15, PN-S34, BB-A2 clock jumps, EI `clockJumpsChangeNoCryptoDecision`, `serverInstantNeverDerivesFromEventTimestamps`, DC `skewedClockAndYear2100TimestampDoNotReorder` |
| 15 Supervise loops; surface failures | `SupervisedLoop`, byte-aware watchdog, typed health, banners and agent notices (BB 6.4; PN 1.10) | BB-A21, BB-A24, PN-S14 |
| 16 Shared documents against the latest copy | Shared-document lane, typed patches that touch named entries, read-back, rebase on any retry, preconditions in the patch or in a check step every write resumes from (BB 4.3; DC 13; EI 1.25, 1.28) | BB-A27, DC `documentRetryMergesTheForeignEditExactlyOnce`, `directEditErasedByAStaleWholeValueWriteIsMergedBackAfterItsReadBack`, EI `concurrentResetDuringSecretWritesLeavesOtherDevicesSecretsIntact`, `lostDefaultKeyResponseThenOtherDeviceResetNeverSwitchesToStaleKey` |
| 17 No server counts or push decisions | Local evaluator and counts; hints only (PN 1.6, 1.11; DC 11.3) | PN-S25, PN-S31 |
| 18 Platform; one code path per concern | One evaluator, merge, display name, encryption decision, secret store, renderer (BB 9.1; DC 20.5) | DC `oneImplementationPerConcern`, EI `everyContentTypeUsesTheSameDecision` |
| 19 Serialize per room; cancel stale work | Single writer, room and call lanes, `room_epoch` checks (BB 6.3) | DC `heldPageIsDiscardedWhenItsGapClosedAndAppliedOtherwise` |
| 20 Every resource has an owner | Task tree under `AccountRuntime`, owned subscriptions, byte-capped caches, agent idle rule (BB 6.4, 3.5, 9.1) | PN-S28 |
| 21 Coalesce ephemeral and bulk data | Change subscriptions, per-frame application, latest-value maps (BB 6.6) | BB-A8 |
| 22 Budgets protected by counted tests | One budget table, each row protected by a deterministic work count; times and footprints measured into a non-gating release report at milestones, the large-account first-sync and wake-to-live rows among them as the owner's sliding-sync trigger (BB 9.1; ES 1.10; owner decision 18) | the counted tests of the ES-B and BB 9.1 rows, the release report `scripts/bench.sh --report`, PN-S28, PN-P7, BB-A23, DC `storeGrowthPerDayIsZeroOnceEvictionSettles` and `fourGigabyteLimitStartsARunPastItAndAgainOnlyFivePercentPastWhereARunStopped` |
| 23 Observability without secrets | `os.Logger` categories, correlation IDs including `org.matrix.msgid`, unloggable wrappers, per-batch counts (BB 7) | BB-A17 |
| 24 Safe strings and locales | Byte identity, forbidden locale APIs, typed positional strings (BB 8.6; ES 1.8.13) | BB-A18, ES `everyLocaleFormatsEveryKeyWithMatchingPlaceholders` |

### 4.2 Critical failure modes

| Mode | Mechanism | Regression tests |
|------|-----------|------------------|
| C1 Notifications from transient triggers | Ledger projection in the placing transaction; first placement after the horizon; notification gap fill as an intent; owner's reconciler converges on presented rows committed with the decisions (PN 1.7.3, 1.7.7, 1.8) | PN-S3, PN-S4, PN-S5, PN-S7, PN-S45, PN-S46, PN-S6a, PN-T14 |
| C2 Background sync stops with no signal | Supervised loops, byte-aware watchdog, `DeliveryHealth` banner, agent notice, quit sheet (BB 6.4; PN 1.10) | BB-A21, BB-A24, PN-S14 |
| C3 Two processes share sync and crypto | Owner components only from a consumed lease; fence; commands from non-owners (BB 3.4; PN 1.3) | BB-A1 to BB-A7, PN-S3, EI `concurrentHandoversEvery3sNoUtdNoDuplicatePost` |
| C4 Server push decisions in encrypted rooms | Local evaluator on decrypted events, three-valued context, provisional decision after grace (PN 1.6, 1.7.6) | PN-S25, PN-S26 |
| C5 Receipts without seeing | `ReadEvidence` allowlist; attention facts judged against the clock with dwell and idle timers (PN 1.11.3; ES 1.8.12) | PN-S29, PN-S44, PN-T7 |
| C6 Store key lost, locked, overwritten | `CustodyRead` cases, deadline thread, store-embedded key check, no overwrite, agent without creation capability (EI 1.6) | EI `keychainUnavailableNeverWritesOrDeletes`, `foreignOverwriteIsMismatchNotNewKey`, PN-S38 |
| C7 Migrations corrupt the store | Versioned module steps under a lease, read-only for newer schemas, additive multi-writer databases (BB 3.8; DC 2.6) | DC `everyFixtureMigratesAndReadsBack`, PN-S35, EI `e2eeModuleFixturesMigrateAndDecrypt` |
| C8 Several processes mutate crypto | `inout WriteTransaction` only in the owner (BB 3.4; EI 1.2 E1) | EI `twoProcessesSendingNeverReuseMegolmIndexOrOlmChain`, BB-A12 |
| C9 Credentials survive a lost store | Credentials sealed in the store; fresh device IDs; agent cannot create stores (EI 1.6, 1.9; PN 1.2.4) | EI `deletedStoreNeverReusesDeviceIdentity`, PN-S39 |
| C10 Ratchet and position not atomic | Successors with outputs, position in the final segment, power-safe store, journals (BB 2.2, 2.4; EI 1.2 E2) | BB-A4, EI `cryptoEffectsMatrixHoldsAtEveryEffectsAndDeliveryBoundary` (in process, CR-W13-80) |
| C11 Leases fail under suspension | Kernel lock, no expiry, escalation by `SIGTERM` only to a running holder (BB 3.2, 3.3) | BB-A2, BB-A3, PN-S34 |
| C12 Two consumers or instances | `app.lock`, `agent.lock`, one acknowledging token, channel roots (BB 2.6, 3.3) | BB-A6, PN-S33 |
| C13 Restored or copied store rolls back Olm | Host UUID; custody watermark advanced by every outbound-crypto transaction and mirrored into the Keychain before any output leaves (Keychain read first); server marker checked once per boot session by the identity gate on its own lane; a boot-session change retires every outbound session and jumps the key counter (EI 1.7, 1.13, 1.19) | EI `sameBootDirectoryRestoreIsRetiredBeforeAnyOutboundUse`, `restoredStoreAndKeychainDetectedByServerMarker`, `copiedStoreIsRetiredBeforeAnyOlmUse`, `bootChangeRetiresSessionOfSendPreparedBeforeSnapshot`, `concurrentWatermarkMirrorNeverRetiresHealthyStore` |
| C14 Stale caches across processes | Lease-scoped and version-keyed caches; no crypto cache (BB 3.5) | BB-A7, EI `agentReceivedOlmSessionUsedByAppAfterHandover` |
| C15 Broken store kept running | `StoreFailure` with fixed policies; shares block sends visibly (BB 5.2; EI 1.18) | BB-A10, EI `corruptStoreStopsEncryptedSends` |
| C16 Sync loop dies silently | Typed exits, no terminal state, non-advancing guard, byte liveness (DC 6.3; BB 6.4) | DC `loopOutlastsAWakeAnHtml500AndASilentServerAndPlacesEachNextMessage`, `fullDiskAtEveryOrdinalNeverShowsAnEncryptedRoomUnencrypted`, BB-A21 |
| C17 Lazy members stale after gaps | Non-lazy incremental deltas; coverage enum; encrypt waits for complete members (DC 6.2, 6.7, 9.3) | DC `carolJoinedDuringGapDecryptsFirstMessageAfterReconnect`, `memberWhoJoinedInAGapGetsTheKeyWhetherOrNotTheServerLazyLoadsMembers` |
| C18 Position persisted apart from data | Only the final segment writes the position (BB 2.2; DC 6.4) | BB-A4, BB-A22 |
| C19 Two consumers acknowledge one stream | Only `since` acknowledges; chunks carry none; no sliding sync (DC 6.1, 6.5) | BB-A6, DC `bootstrapChunksNeverConsumeToDevice` |
| C20 Non-atomic or main-thread application | Segment transactions with room savepoints off-main; publish after commit (BB 2.2, 2.7) | BB-A8, BB-A22, DC `faultInOneRoomQuarantinesItAndBlocksPlaintextUntilRepair` |
| C21 Gap detection trusts `limited` | `ContinuityEvidence`; own events never evidence (DC 7.3) | DC `limitedRewrittenFalseStillRecordsGapAndRecovers30`, `ownEventAfterGapDoesNotCloseGap` |
| C22 Account data clobbered | Shared-document editor with typed patches and rebase on every retry (DC 13; BB 4.3) | BB-A27, DC `documentRetryMergesTheForeignEditExactlyOnce`, `directEditErasedByAStaleWholeValueWriteIsMergedBackAfterItsReadBack` |
| C23 No self-healing | Anomaly detectors, chunked per-room repair, digest audit (DC 4.1, 6.9) | BB-A9, BB-A14 |
| C24 Migrations slow or half-applied | 100 ms steps, data jobs after the first frame, newer schema read-only (DC 2.6; BB 3.8) | DC `killMidMigrationResumes`, `newerSchemaOpensReadOnlyWithUnchangedHash` |
| C25 Token advances without data | Final-segment position, idempotent upserts (BB 2.2; DC 6.4) | BB-A4, BB-A22 |
| C26 Write failures silent | One classification at the SQLite boundary; absence only from rows (BB 5.2; DC 2.3) | BB-A10, DC `fullDiskAtEveryOrdinalNeverShowsAnEncryptedRoomUnencrypted` |
| C27 Processes share one store | Section BB 3 (lock, fence, version-keyed caches, checkpoint rule) | BB-A1, BB-A2, BB-A3, BB-A7, DC `truncateCheckpointDefersWhileASecondConnectionReads` |
| C28 Monolithic cache blobs | Normalised schema, delta writes, row cap (DC 3) | DC `twoThousandRoomsColdStartAndIncrementalWriteVolume` |
| C29 Store keys inaccessible | Key before store, key check, wait states, never wipe (EI 1.6, 1.7; DC 2.4) | EI `keychainUnavailable30sThenOpens`, DC `sealingKeyUnavailableRendersPlaceholdersAndWritesNothing` |
| C30 Recovery wipes data | `DestructiveConsent`; retirement keeps the store byte-identical (BB 5.4; EI 1.7) | BB-A10, EI `definitiveAuthAndStorageFaultsLeaveStoreAndKeyByteIdentical` |
| C31 Encryption prerequisites wedge sending | Stored bounded waits, per-device shares, gate once per boot on its own lane (EI 1.7, 1.17, 1.18) | EI `blackholedClaimLeavesOtherRecipientsAtTheTenSecondBound`, `relaunchDoesNotRotateOrGate` |
| C32 Outgoing messages not durable | Power-safe inbox, text retained until its commit, import tombstone (BB 4.2) | BB-A11, BB-A25 |
| C33 Media sends not queued | Upload steps inside the room-lane send intent, files staged as ciphertext (DC 12.5; ES 1.5.7) | DC `throttledUploadKilledHalfwayLandsOnceBeforeFollowingText` |
| C34 Pending encrypted events coupled to crypto | Plaintext payload, encryption at transmit by the owner, ciphertext committed first (DC 12.4; EI 1.17) | BB-A12, EI `offlineSendFirstAttempt503KillRestartIdenticalCiphertext` |
| C35 Sending into an unsynced room | Prerequisite steps read the store; dependent DM intents (DC 9.5, 12.4) | BB-A19, DC `firstMessageOfANewDirectChatDecryptsForTheInvitedInteropPeer` |
| C36 One-time keys desynchronise | Never-reused key IDs, exact bytes, authoritative counts, one confirmation (EI 1.13) | EI `otkUploadResumesWithSameKeyIdsAfterKill`, `omittedOtkCountTriggersOneConfirmationNotAStorm` |
| C37 Olm sessions wedge | Transactional ratchets, channel repair with re-share (EI 1.15) | EI `killAfterOlmAdvanceResendsIdenticalCiphertext`, `deletedOlmSessionTriggersDummyAndReshare` |
| C38 Stale recipient set | Complete members, generation-checked device lists, continuity marks, rotation on leave (EI 1.14, 1.17, 1.19) | EI `dmMessageSentImmediatelyAfterCreateIncludesInvitee`, `staleDeviceListRevalidatedBeforeShare` |
| C39 Event sent without its keys | Share outbox rows as dependencies; `encrypt(prepared:)` bound to the shared session (EI 1.17, 1.18) | EI `roomEventFollowsSuccessfulToDevicePut`, `handoverDuringHeldClaimSendsDecryptableEvent`, `callEventAndMessageInOneRoomBothDecrypt` |
| C40 To-device acknowledged early | To-device effects before the final-segment position; `olm_seen` idempotence (BB 2.2; EI 1.16) | EI `cryptoEffectsMatrixHoldsAtEveryEffectsAndDeliveryBoundary` (in process, CR-W13-80), BB-A4 |
| C41 Megolm index reuse | Only the owner encrypts; successor committed first; restores detected by the custody watermark and the marker; a boot-session change retires every outbound session, which `encrypt` refuses; replay guard (EI 1.7, 1.17, 1.19, 1.20) | EI `concurrentSendsDuringHandoversNeverReuseIndex`, `bootChangeRetiresSessionOfSendPreparedBeforeSnapshot`, BB-A12 |
| C42 Server counts trusted | Local counts with hints only (DC 11.3; PN 1.11) | PN-S31 |
| C43 No persisted order for receipts | Persisted order keys, resolved monotonic receipts, one read-position function (DC 7.1, 11.1, 11.3) | PN-S32, DC `countsAndLedgerShareReadPosition` |
| C44 Gaps not represented end to end | Gap rows in every window (DC 7.8) | DC `coldRestartShowsCachedRunsGapAndFillsExactly` |
| C45 Overlaps spliced wrongly | One slot per event, one merge algorithm (DC 7.3) | DC `overlappingPaginationProducesAtoF`, `mergeMatchesReferenceModel` |
| C46 Spec-optional fields required | OpenAPI optionality; `spec-minimum` profile (BB 8.2; DC 6.10) | BB-A13, spec-minimum suite run |
| C47 One malformed item poisons sync | `Decoded<T>`, room savepoints (BB 2.7, 8.2) | BB-A13, DC `poisonItemsKeepSyncAndPreserveMalformedDirectKey` |
| C48 Auth edge cases | Typed auth failures, `blocked(.credentials)`, parked intents (BB 5.1; DC 6.3) | DC `tokenExpiryDuringSyncResumesWithoutLossOrDuplicate` |
| C49 Server state resets | Monotonic encryption, deltas never delete, verified own membership (DC 6.6, 9.1, 9.4) | DC `olderStateAfterKeepsEncryptingWarnsAndLaterCorrects` |
| C50 Read-after-write | Observation verification, prerequisites, pending overlays (BB 4.3; DC 13.2) | BB-A19, DC `messagesSentWhileSyncIsHeldWaitForTheJoinAndDecryptForTheInteropPeer` |
| C51 Missing retries or loops | Side effects only through intents; read-only coordinator retries; breakers (BB 4.6; ES 1.3) | BB-A15, BB-A16, ES `deadRemoteServerYieldsAtMostTwoKeyQueriesPerTenMinutes` |
| C52 Sync silently stalls | Deadlines by profile; network epochs and yields cancel every request without a response byte, whatever its profile, and never one receiving bytes; a long poll that missed its first byte is repeated as a long poll with a longer deadline, never relabelled as server work; byte liveness (ES 1.2.1, 1.3.7; DC 6.3; BB 3.3, 6.4) | BB-A21, BB-A24, BB-A33, ES `wakeCancelsBlackHoledLongPollAndReissuesWithinOneSecond`, `interfaceChangeReissuesByteLessComputedRequestAtOnce`, DC `blackHoledLongPollThenInterfaceChangeReissuesWithinTwoSeconds` |
| C53 Catch-up loses or garbles history | Gap rows, segmented catch-up, measured classification, notification gap fill (DC 7.3; BB 2.2; PN 1.3.4, 1.7.7) | BB-A22, PN-S6, PN-S6a, ES `catchUpOf500MessagesShowsLatestWithGapThenFillsInOrder` |
| C54 Offline queue loses or reorders | Room lanes, parked heads visible, txn IDs, echo identity (DC 12.2; BB 4.2) | BB-A11, BB-A15, ES `composerKeepsTextWhenInboxReportsDiskFull` |
| C55 Probes consume the stream | Only the owner's engine sends `/sync` (BB 2.6; ES 2.1) | BB-A6, ES `nonOwnerProcessIssuesNoSyncRequests` |
| C56 Secure storage unreadable as logout | `CredentialRead.unavailable` waits; definitive states only from the server (EI 1.6, 1.10; ES 1.4.2) | EI `agentLaunchWithKeychainUnavailableWaitsWithoutNewDevice`, ES `unreadableSealingKeyOnManualCustodyShowsWaitingStateWithoutSignIn` |
| C57 Refresh-token races | Owner-only refresher, persisted in-flight refresh replayed first, stable-path hold, half-life proactive refresh from a persisted homeserver-clock schedule in any owner (EI 1.10; ES 1.4.4) | EI `concurrent401sProduceExactlyOneRefresh`, `yieldDuringRefreshReplaysWithinGrace`, `proactiveRefreshFiresInAgentAfterHandoverAtHalfLife` |
| C58 Transient failures end sessions | One classifier; only confirmed definitive answers end a session; persisted OAuth metadata (EI 1.10; ES 1.3.4) | EI `tokenEndpointTransientFailuresNeverEndSession`, ES `offlineLaunchPastTokenLifetimeKeepsSessionAndDevice` |
| C59 Destructive auto-recovery | `SessionPresentation` has no deleting state; consent type (BB 5.4; ES 1.4.2) | BB-A10, ES `dismissingTheRevokedDeviceSheetOnManualCustodyDeletesNothing` |
| C60 Unauthenticated key sources | Provenance on every session; forwards only on request from own cross-signed devices (EI 1.16, 1.21, 1.23) | EI `unsolicitedForwardedKeyIgnored`, `backupSessionUpgradesToAuthenticatedOnDirectKey` |
| C61 Untrusted markup and file names | One sanitiser; safe leaf names; attachments exposed only after hash match (ES 1.7.3, 1.5.9; EI 1.29) | EI `tamperedAttachmentNeverExposed`, ES HTML corpus tests |
| C62 Plaintext into encrypted rooms | One decision from the sticky tri-state; `unknown` waits (EI 1.17; DC 9.4) | EI `strippedEncryptionStateNeverSendsPlaintext` |
| C63 Secrets in logs | Unloggable wrappers, reveal allowlist, audit (BB 7.3) | BB-A17 |
| C64 Malicious homeserver | Trust from cross-signing; refused key changes; withheld to uncross-signed devices (EI 1.14, 1.18) | EI `uncrossSignedDeviceOfVerifiedUserWithheld`, `serverChangedDeviceKeysRefused` |
| C65 Crypto hygiene | Constant-time ops, key validation, vodozemac limits (EI 1.3) | EI `lowOrderAndZeroKeysRejectedLikeVodozemac`, `malformedInputsAcceptRejectAgreeWithVodozemac` |
| C66 Secrets survive logout | Logout journal completing locally first; owners stop at `stoppingOwners`; the wipe's lease from its own process's coordinator; notifications removed under that lease, after which no owner can present; no ownership of an account that is logging out; registry-journal server logout (EI 1.11; PN 1.3.2, 1.8.5; BB 4.1) | EI `killAtEachLogoutStepCompletesWipe`, `logoutWithoutNetworkWipesLocallyThenLogsOutServer`, `agentStandingByNeverOwnsTheAccountTheQuittingAppSignedOutAndTheWipeCompletes`, `anOwnerYieldsAsALogoutAtOnceWhenItsAccountEntersLoggingOut`, PN-S41 |
| C67 Cross-signing reset non-atomic | Journaled reset; secret storage written only with additive or compare-and-set patches whose inverses compensate a concurrent reset; check steps every write resumes from; new keys never under the old key; default switched seconds after the secrets; the backup carried forward, not replaced, so no step waits for a restore (EI 1.25, 1.28) | EI `resetIdentityEndsAsTheJournalSaysAfterAHaltAtEveryStepOnTheKeyServer` (in process against a key server double: a scoped `halt` at each step, the journal resumed by the next incarnation), `identityResetConvergesOnTuwunelAfterAHaltAtStepNineOrCompensationStepTwo` (the same on tuwunel with `checker.py`), `concurrentResetFromOtherDeviceAbortsBeforeDefaultKeyWrite`, `concurrentResetDuringSecretWritesLeavesOtherDevicesSecretsIntact`, `resetNeverEncryptsNewKeysUnderOldRecoveryKey`, `lostDefaultKeyResponseThenOtherDeviceResetNeverSwitchesToStaleKey` |
| C68 Verification success without effect | Verified only after read-back; secret requests in separate rows; signature uploads on an automatic lane (EI 1.24) | EI `selfVerificationWithoutSecretsEndsTypedOverTheRelay`, `lostSignatureUploadAnswerIsUploadedAgainAndVerifiedOnlyAfterTheReadBack` |
| C69 Policy drops sends | Policy outcome stored; blocked sends park in order; not-sent alert for notification replies (EI 1.18; PN 1.7.3) | EI `blockedSendsQueueInOrderAndDeliverAfterAcknowledge`, PN-S50 |
| C70 Verification security | Keys fixed at start, exact key-ID set, own-device rules (EI 1.24) | EI `macNamingAKeyOutsideTheStartCancelsWithKeyMismatchOverTheRelay`, `freshUnverifiedOwnDevicesCannotVerifyEachOtherOverTheRelay` |
| C71 Secret storage and backup drift | One configuration verdict and repair, copies under other keys a verdict of their own; short reset window; the key in `m.megolm_backup.v1` always opens a version holding every key (EI 1.26, 1.27, 1.28) | EI `eachInconsistentConfigurationReportsVerdictAndRepairs`, `resetIdentityCarriesBackupForwardWithoutRestore`, `resetBackupKeepsOldKeyInSecretStorageUntilNewVersionHoldsEveryKey` |
| C72 Backup freezes large accounts | O(1) version change, chunked upload and restore, streaming import (EI 1.27, 1.31) | EI `versionChangesWriteOneRowInStepsEqualAtOneThousandAndFortyThousandSessions`, `keyImportHoldsTheSamePeakBytesForAFileEightTimesLarger` |
| C73 Backups created or deleted unexpectedly | Versions only from user operations, yield to the winner, replace only after restore or consent, the old key kept in secret storage until the new version holds every key, an identity reset never replaces the backup (EI 1.27, 1.28) | EI `simultaneousBackupEnableYieldsOneVersion`, `wrongRoomKeysVersionNeverCreates`, `resetWithServerOnlyKeysRestoresFirstOrNamesCount` |
| C74 Decryption storms | Persisted payloads, prepare-stage fan-out, session-indexed re-decryption (EI 1.20) | EI `coldStartPerformsZeroDecryptions`, ES `firstFrameMakesZeroDecryptCalls` |
| C75 Request storms | Coordinator admission (gate, breakers, negative cache, single flight); bounded gap fill (ES 1.3.5; PN 1.7.7) | ES `idleRequestsAreExactlyOneLongPollPerPeriod`, PN-S48 |
| C76 Stop-the-world saves | Segment transactions, chunked jobs and repairs, per-file durability, no main-thread persistence (BB 2.2, 2.4; DC 4.1, 6.9) | BB-A8, BB-A22, BB-A23 |
| C77 Memory proportional to the account | Pages and byte-capped caches (BB 3.5; ES 1.8.3) | ES-B13, `closingTwelveTimelinesReleasesEveryModelAndKeepsEachCacheAtItsRoomBound` |
| C78 Work proportional to history | O(visible) rows, interest released off-screen, display-size decoding (ES 1.5, 1.8.5) | ES-B14 `app.mediaScroll` |
| C79 Disk full fatal or destructive | `diskFull` pauses and keeps data; text restored to the composer (BB 5.2; ES 1.8.6) | BB-A10, ES `mediaCacheOnFullDiskShowsPlaceholderAndLeavesStoreIntact` |
| C80 Agent leaks until killed | The agent role of the one executable: its entry point's closure excludes UI, media and WebRTC, `main.swift` only dispatches, nothing is constructed outside a composition root; byte caps; absolute footprint budget over a million events, and the bundled executable's class and thread censuses in the headless role as the gate, its footprint and dirty memory as report figures (BB 1.2 G3, 3.5, 9.1; PN 1.2.5; ES 1.1, 1.12; docs/TESTING.md rule 3; BB CR-W13-94, CR-W13-136) | PN-S28, PN-P7 `AgentBundleGuiTests/headlessRoleHoldsNoAppOnlyStateIdleAndAfterACatchUp` (class and thread censuses) with the report `AgentBundleGuiReportTests/headlessRoleFootprintReport`, BB-A20, BB-A28 |
| C81 Startup hangs | Typed startup phases, no network before the first frame, no memory fallback (PN 1.13; DC 2.7; ES 1.9) | DC `startupFaultMatrixReachesUiOrErrorWithin5s` |
| C82 Huge non-resumable initial sync | Skeleton plus chunks, computed-request deadlines, byte liveness, segments (DC 6.3, 6.5; ES 1.2.1) | BB-A24, DC `bootstrapKilledAt20PointsResumesAndEqualsReference`, ES `virtualThrottleInitialSyncCompletesWithNoAbortedRequest` |
| C83 Cold launch O(account) | First frame from one indexed query of summaries (BB 6.2; DC 2.7; ES 1.9) | ES-B1 `app.coldLaunch`, DC `firstFrameWith2000RoomsMakesNoRequestOrDecryption` |
| C84 Blocking migrations | Data transforms as jobs after the first frame (DC 2.6) | DC `dataMigrationHaltedInAndAfterEveryChunkEqualsUninterrupted`, ES `uiStaysInteractiveDuringDeferredMigrationJob` |
| C85 Room state diverges | Snapshot replacement, coverage, chunked per-room repair (DC 6.6, 6.7, 6.9) | DC `kickInviteAndRejoinKeepTheMemberListExactAndDecryptForTheInteropPeer` |
| C86 Missing state sends plaintext | Sticky `RoomEncryption`; `unknown` fetches first; DM created encrypted (DC 9.4, 9.5; EI 1.17) | DC `messagesSentWhileSyncIsHeldWaitForTheJoinAndDecryptForTheInteropPeer`, EI `strippedEncryptionStateNeverSendsPlaintext` |
| C87 List misses triggers | Summary and list order as projections with declared inputs (DC 4.2, 10) | DC `lateKeyReordersAndHighlightsWithoutAnotherMessage` |
| C88 One bad room empties the list | Room savepoints, degraded summary rows, total sort key (DC 10.1, 10.5; BB 2.7) | BB-A14, DC `customJoinRuleInvalidMxidMissingContentNoCreateKeepList` |
| C89 Thread messages dropped | Thread assignment projection, per-thread order with gaps (DC 8.5) | DC `lateJoinerSeesReplyUnderPlaceholderRoot`, `fortyInterleavedRepliesOnceInOrder` |
| C90 Redactions not propagated | One-transaction cascade; previews at render time (DC 8.7) | DC `redactedOriginalHidesEditEverywhereAndKeepsEncryption` |
| C91 Uploads outside the queue | Upload steps in the send intent, files staged as ciphertext, size preflight, idle-only deadlines (DC 12.5; ES 1.3.8, 1.5.7) | ES `killDuringEncryptedVideoUploadSendsExactlyOnce`, `fileAboveUploadLimitFailsBeforeAnyTransfer`, `stagedMediaIsNeverPlaintextOnDisk` |
| C92 Several media URL builders | `MediaLocator` only (lint L14) (ES 1.2.6) | ES `everyMediaSurfaceUsesAuthenticatedEndpoints` |
| C93 Untrusted media metadata | `Declared*` types, clamped reservations (ES 1.5.5) | ES `malformedMediaInfoCorpusRendersWithoutCrashAndKeepsAnchor` |
| C94 Media decides encryption separately | One decision for every content type (EI 1.17, 1.29) | ES `imageSentWhileEncryptionTurnsOnMidPreparationIsEncrypted` |
| C95 Fragile separate search index | FTS5 projection in the account store, sampled verification, local rebuild (DC 14) | DC `searchIndexingHaltedAtEveryChunkMatchesTheOracle`, `flippedStructureByteIsDetectedAndRebuiltToIdenticalResults` |
| C96 Incomplete search coverage | Index on plaintext availability, coverage per room, resumable back-fill (DC 14.4, 14.7) | DC `thousandMessagesWithMalformedAndUtdsCoverageThenKeys`, EI `lateKeyMakesEventsSearchable` |
| C97 Poison events crash rendering | Total rendering pipeline; unsupported rows (ES 1.7.9) | ES `everyEventOfATwoHundredEventPoisonCorpusBuildsTheOneRowItsFamilyCallsFor` (row builder), `everyEventOfAThreeHundredEventPoisonCorpusRendersAsOneLabelledRowOfItsKindScrollingToTheStart` (timeline view) |
| C98 User text re-scanned | Single-pass formatter; visible Markdown shortcuts (ES 1.7.7, 1.8.13) | ES `adversarialComposerCorpusSendsVisibleText` |
| C99 Secret-store failure as no secret | `CustodyRead.unavailable`; agent waits and notifies (EI 1.6; PN 2.1) | EI `agentLaunchWithKeychainUnavailableWaitsWithoutNewDevice`, PN-S38 |
| C100 Locks hang or race | `flock` on dedicated files; staleness is process death (BB 3.2; PN 1.3) | BB-A2, BB-A3, PN-S33, PN-S34 |
| C101 Credentials and crypto split | One custody unit; re-registration replaces only the process; host UUID detects transfers (EI 1.7; PN 1.4) | EI `copiedStoreIsRetiredBeforeAnyOlmUse`, `swappedAccountStoreRefused`, PN-S39 |
| C102 Screen readers cannot use the timeline | AppKit accessibility, reorders frozen under keyboard or accessibility focus (a click never focuses the list), focus re-posting, in-process audit, optional out-of-process audit of SwiftUI forms (ES 1.8.4, 1.8.5, 1.8.9, 1.10.1) | ES `accessibilityAuditFindsLabelsAndActionsOnEveryRow`, `focusedRowSurvivesReorderAndWindowShift`, `keyboardFocusedRoomRowHoldsItsPlaceUntilTheListIsUpdated`, `mouseSelectedRoomKeepsListUnfrozenAndReorders` |
| C103 IME composition broken | `NSTextStorage` as the document; no commands while marked (ES 1.8.6) | ES `imeCompositionIsNeverSentOrTransformed` |
| C104 Localised strings break features | Typed `L10n`, base fallback, `FabricStrings` in the agent (ES 1.8.13) | ES `everyLocaleFormatsEveryKeyWithMatchingPlaceholders`, PN-T9 |
| C105 Locale-sensitive protocol strings | Byte identity, forbidden locale APIs (BB 8.6) | BB-A18 |
| C106 Ring missed or late | Ring decision in the placing transaction after decryption, own posting lane, live invites ring for their lifetime less a bounded age, ring ends on the homeserver clock (PN 1.9; ES 1.6.3) | PN-S16 to PN-S20 (PN-S16 to PN-S18 under `skewed-age`), PN-T15 |

### 4.3 Round two

Round-two breaks and the owner decisions (Apple Development signing, the agent
as the headless role of one bundle) are resolved in
`architecture/attacks/round2/RESOLUTION-data-core.md` (backbone and data core),
`RESOLUTION-notifications.md` and `RESOLUTION-e2ee-edge-plan.md`. The rows below
name the mechanism and the acceptance tests that prove it; the full list of
breaks and their regression tests is in the resolution files.

| Change | Mechanism | Regression tests |
|--------|-----------|------------------|
| Process model: one bundle, one executable, two roles | `FabricAgentRole` (9), `FabricAppRole` (10), `Fabric` (11, role dispatch only through `LaunchRole` in FabricCore, BB 1.4.1); the test-only `FabricPlatformProbe` holds the wave-0 probes and the test-only `FabricTestDriver` drives macOS's interface for them through the Accessibility API, so they run unattended (PN 4.2, ES 1.13.7); closure rule G3 on the role library, dispatch template G8, lint L15; one bundle identifier, signature and notification permission (BB 1.1, 1.2, 1.4, 1.4.1; PN 1.2) | BB-A20, BB-A28, BB-A32, BB-A33 |
| Signing | Apple Development certificate with a designated requirement that has no per-build hash, checked by `bundle.sh` (BB 1.4; EI K10-K12) | BB-A28, bundle checks of W12.1 |
| Live end and quarantine (R2-INTEGRITY-01, -02) | The live end is always an anchor; a quarantined room delta is a batch whose timeline was not delivered (DC 7.3, 6.7; RESOLUTION-data-core.md 1) | DC merge and quarantine suites named there |
| Crash-safe files (R2-INTEGRITY-05) | `checkpoint_fullfsync=1` and a per-file corruption policy (BB 2.4; RESOLUTION-data-core.md 1) | BB-A29; `PowerLossMatrixTests` (power cut at every durable instant, CR-W13-44) |
| Old writers and unknown kinds (R2-INTEGRITY-08, -09, -11) | The inbox never refuses an old writer; unknown kinds wait in the inbox; the frozen-bytes dividing line is persisted (BB 4; RESOLUTION-data-core.md 1) | BB-A30, BB-A31 |
| Segments and sync body (R2-INTEGRITY-07, -15; R2-PERFORMANCE-01, -10, -11) | No per-response state, fixed spill names, state parts for oversized rooms, two-pass reader, per-transaction re-decryption cap (BB 2.1, 2.2, 2.3; DC 6) | BB-A22 and the tests named in RESOLUTION-data-core.md 1 |
| Search (R2-PERFORMANCE-04, -05) | Time-ordered document key, room tokens inside the MATCH (DC 14) | DC search suites named in RESOLUTION-data-core.md 1 |

### 4.4 Round three

Round-three breaks are resolved in `architecture/attacks/round3/RESOLUTION-*.md`
(one file per fixer). The rows below name the mechanisms that changed and the
tests that prove them.

| Change | Mechanism | Regression tests |
|--------|-----------|------------------|
| Role dispatch (R3-NOTIFICATIONS-02, R3-INTEGRITY-05) | One agent argument, one parser (`LaunchRole` in FabricCore), one template and one library name, defined only in BB 1.1 and 1.4.1; any malformed role argument exits with `EX_USAGE`; the plist's `ProgramArguments` is a literal in a checked-in template (BB 1.4.1; PN 1.2.1; ES 1.9, 1.12) | BB-A32, BB-A28, BB-A20 |
| Byte-less requests (R3-PERFORMANCE-01, -04, -10) | Every network epoch and every yield cancels a `/sync` request without a response byte, whatever its profile, and finishes a response receiving bytes; a long poll's first-byte timeout repeats it as a long poll with a longer deadline (BB 3.3; DC 6.3; ES 1.2.1, 1.3.7; PN 1.3.2, 1.10.2) | BB-A33, ES `interfaceChangeReissuesByteLessComputedRequestAtOnce`, DC `blackHoledLongPollThenInterfaceChangeReissuesWithinTwoSeconds`, `yieldBeforeFirstByteCancelsAtOnce` |
| Backup through identity reset (R3-NOTIFICATIONS-06) | `resetIdentity` carries the backup forward under the new key; `resetBackup` keeps the old key in secret storage until the new version holds every key (EI 1.27, 1.28) | EI `resetIdentityCarriesBackupForwardWithoutRestore`, `resetBackupKeepsOldKeyInSecretStorageUntilNewVersionHoldsEveryKey` |
| Logout order (R3-NOTIFICATIONS-10, R2-INTEGRITY-13) | Owners stop at `stoppingOwners`; notifications are removed and files deleted only under the wipe lease (EI 1.11; PN 1.3.2, 1.8.5) | EI `anOwnerYieldsAsALogoutAtOnceWhenItsAccountEntersLoggingOut`, PN-S41 |
| Custody readiness wait (R3-INTEGRITY-11) | No outbound output is frozen while the custody mirror is unavailable; the transmit gate is a readiness wait, never a park (BB 4.4; EI 1.7; DC 12.4) | DC `encryptedSendTypedWhileKeychainLockedStaysEditable`, EI `transmitWaitsForCustodyMirror` |
| Oversized rooms (R3-PERFORMANCE-06) | State parts bounded by 500 state events or 512 KiB, each tracking its own members, non-member state first (BB 2.1; DC 6.4; EI 1.14) | DC `encryptedJoinLargerThanAStatePartTracksMembersPartByPart` |
| Agent soak (R3-PERFORMANCE-02) | The leak-class soak runs on the bundled agent under launchd with the real presenter; the host variant states its weaker scope (PN 4.2) | PN-S28b, PN-S28c |
| Budgets (R3-PERFORMANCE-05) | ES-B18 and ES-B19 report to the owner and gate nothing; ES-B12 allows scheduled token refreshes (BB 9.1; ES 1.10) | ES-B18, ES-B19, `idleRequestsAreExactlyOneLongPollPerPeriod` |
| Agent registration (R3-NOTIFICATIONS-01, R3-INTEGRITY-09) | The stamp is written before `register()`; verification at every launch accepts only a `running` agent of this build with a fresh instance; dormancy compares the path only, and an agent that is not the registered copy idles and never unregisters (PN 1.2.3, 1.2.4) | PN-T22, PN-S56 |
| Recurring subjects, permission, rings (R3-NOTIFICATIONS-03, -04, -05, -08) | Retention on one `decision_seq` clock with never-pruned generation rows; `summary_rev` moves undelivered candidates to the next generation; one rejection rule for every state that does not allow posting and one stale-add rule; ring re-alerts are ledger decisions the reconciler adds, so it is the only adder (PN 1.7.1, 1.7.5, 1.8.1, 1.8.3, 1.9) | PN-T13, PN-T18, PN-T19, PN-S12a, PN-S13, PN-S18 |
| Episodes and gap work (R3-NOTIFICATIONS-07, R3-INTEGRITY-07, R3-INTEGRITY-04) | Episodes keyed by `SyncPositionDigest`, for a skeleton by the continuity epoch it starts; gap work found by its intent's own ID and ended by a closed or `unavailable` gap; a surviving gap never changes ID (BB 2.3; DC 7.3, 7.4; PN 1.7.5, 1.7.7) | PN-T6, PN-T23, PN-S46, DC `coalescingWhileGapFillQueuedOrInFlightKeepsOneFill` |
| Quarantine and repair (R3-INTEGRITY-01, -02, -03) | A quarantined delta's gap takes the response's `next_batch` as backward token and its own receipts are applied at once in a residue savepoint; receipts resolve when their event is placed; repair never touches the timeline (BB 2.7; DC 6.9, 7.3, 11.1) | BB-A14, DC `quarantineGapFillBeforeNextBatchPlacesEveryEvent`, `readElsewhereInsideQuarantinedDeltaNotNotified`, `repairNeverMergesTimelineAtLiveEnd`, `receiptForUnplacedEventResolvesAtPlacement` |
| Spill files and terminal intents (R3-INTEGRITY-06, -10, R3-PERFORMANCE-03, -07) | Spill files are scratch that readers refetch when missing, emptied at every acquisition; failed and cancelled intents never block a successor; intents carry a payload version (BB 2.1, 3.2, 4.2; DC 6.5, 6.9, 16) | DC `repairInterruptedAfterAnyStateChunkResumesFromAFreshSnapshot`, `bootstrapChunkInterruptedByAcquisitionReRunsFromPending`, `spilledCatchUpKeepsOneSpillFileAcrossCrashesUntilItsFinalUnitOrTheNextAcquisition`, `refusedSnapshotFailsTheRepairAndTheNextReportQueuesOneThatRestoresTheState`, `unknownIntentPayloadVersionIsNeitherRunNorWritten`, BB-A30 |
| Crash loop on one catch-up (R3-PERFORMANCE-08) | A persisted count of agent deaths at one position and build raises `catchUpKeepsFailing` and stops acquisition until either changes (BB 6.4; PN 1.10.2) | PN-S59 |
| Activation and prefix sweep (R3-NOTIFICATIONS-09, -11, R3-INTEGRITY-08) | Every UI-role process stays `.accessory` until it holds `app.lock`; activation rows live 30 s and are consumed by an in-memory position; the sweep covers only accounts that may not own (PN 1.8.5, 1.8.7, 1.13; ES 1.9) | PN-S41, PN-S57 |
| Plan order (R3-PERFORMANCE-09, R2-PERFORMANCE-15) | Wave 13 for checks that need the bundled app; tests needing two packages of one wave owned by the next package that has both (PLAN 1, 3) | PLAN section 3 |

