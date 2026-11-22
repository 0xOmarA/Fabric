# Fabric: requirements and constraints

Fabric is a native macOS Matrix client. This file records what the owner asked
for and the constraints of the build environment. Every design and
implementation decision must trace back to something here.

## Encrypted message delivery

- Show decrypted messages in conversations, threads, pins, search, room
  previews, and notifications regardless of device verification. Use the
  shield by the time to explain trust in the message row. Notification
  previews follow the notification privacy setting.
- Refuse messages whose claimed sender or sending device does not own the
  session. Hold a message from a previously verified identity that changed
  until the user resolves the change.
- By default share room keys with every eligible device of each member who
  can read the message under the room's rules, including this account's other
  devices. Privacy & Security and the conversation's key-sharing choice can
  explicitly opt into narrower sharing. A verified identity change pauses
  sending until resolved. Retry missing one-time keys and late device lists
  so eligible devices can receive the key later.

## Owner's requirements (verbatim intent)

1. Written in Swift.
2. A native app.
3. Uses native UI elements, not JS or HTML, so it looks and feels like a native
   macOS app.
4. Super performant. All existing Matrix clients are slow; Fabric must not be.
5. Unit tested very well. Tests spawn a Matrix component that we did not write
   (because testing two things we wrote against each other proves nothing),
   backed by a lightweight homeserver that is spawned per test or otherwise.
6. Supports all of the functionality in Matrix (spec v1.19, the latest
   release).
7. Type safety ingrained throughout.
8. Logging that lets us work out what caused an issue after the fact. It must
   keep the app performant and use Apple's native mechanism (see "Logging"
   below).
9. Notifications must arrive both while the app is open and while it is not
   running. This is a hard requirement: the owner misses messages with other
   clients and finds that unacceptable (see "Notifications" below).
10. An MCP server that is always running, so agents can use Fabric even when
    the Fabric app is closed. It is one of Fabric's core requirements. It is
    built to grow into a full replacement for the interface: every action a
    person can take in Fabric can later be offered to agents. It starts with
    only the simple operations of a chat app (reading messages, writing
    messages, messaging people the user never messaged before, discovering
    conversations, changing names), and every later operation must be trivial
    to implement, test and add. The server is a normal part of Fabric under
    every rule in this file: Swift, efficient, performant, Apple's native
    logging, the same tests (see "Agent access" below).
11. Definition of done: all of the above are met.

## Pictures in conversations

- Load and loop animated pictures inline in conversations and thread cards,
  including encrypted attachments. A still thumbnail can show while an
  original within the automatic download limit arrives. Fetching or
  advancing an animation sends no message or playback activity to the room.
- Stop advancing frames when the tile is out of view or its window is hidden,
  minimised or fully covered. Decode frames on demand at display size.
- Settings › Accessibility controls animated image autoplay and follows the
  Mac's Auto-play animated images setting by default. Both apply live.
  Reduce Motion controls interface transitions.
- With autoplay off, show the first frame and Play. Play starts inline
  playback and its Stop control ends it. Leaving view ends manual playback.
  Clicking the image outside the control opens the viewer in either mode.

## Notifications

Missing a message is a product failure, not a cosmetic bug.

- While Fabric is running, it posts native notifications (UserNotifications)
  for every event that the user's push rules say should notify, including in
  encrypted rooms (decrypt first, then evaluate rules), invites, mentions,
  keywords, DMs, threads, and incoming calls.
- While Fabric is not running, a background agent delivers the same
  notifications. It is Fabric's own executable running in a headless role
  (no windows, no Dock icon), registered to launch at login and kept alive by
  launchd (SMAppService), so it shares the app's bundle identifier and
  notification permission (a separate nested helper bundle can never get
  notification permission; see the probe facts below). It syncs with a minimal
  filter, processes to-device messages and room keys, decrypts, evaluates push
  rules locally and posts notifications. Clicking a notification opens Fabric
  on that room or event.
- Exactly one process owns sync and the crypto store at any moment. The app
  and the agent hand ownership over through a cross-process lock with leases,
  sharing one store and one sync position. Two processes mutating Olm/Megolm
  state at the same time corrupts sessions, and that must be impossible by
  construction.
- No missed notifications: every notify-worthy event that arrives while the
  machine is awake produces exactly one notification, whichever process owned
  sync at the time, including across app launch, quit, crash, sleep/wake and
  network loss. After sleep or downtime the owner catches up and notifies for
  what arrived in between, within sensible limits that avoid a flood.
- No duplicate notifications, and none for the room the user is currently
  looking at in the foreground app. Reading a message on another device
  clears the notification here.
- The agent must be light: small memory footprint, near-zero CPU while idle,
  long-polling rather than busy loops.
- Remote push through APNs is a possible later addition. It needs a paid Apple
  Developer membership, entitlements and a push gateway, so the background
  agent is the primary mechanism and must work without them.
- Tests: with tuwunel and a matrix-nio peer, verify notifications are produced
  (behind a protocol, so tests observe exactly what would be posted) when the
  app is running, when only the agent is running, and across handovers, with
  plain and encrypted messages, mentions, keywords and muted rooms, with
  neither gaps nor duplicates.

## Owner decisions

- Calls: one-to-one voice and video calls use Google's WebRTC framework.
  Call tests use aiortc (Python WebRTC) as the independent peer.
- Dependencies (owner, 2026-11-13): third-party packages are allowed under
  good, sane practice. A dependency must be a large, widely used project that
  can be trusted not to be malicious and not to be a supply-chain risk, the
  kind everyone installs without a second thought (numpy in Python, serde in
  Rust). Nothing obscure from an unknown author. Use a package where it makes
  sense and gives equal function and guarantees, instead of rebuilding it.
- No Element-made software in the client (owner, restated 2026-11-13): nothing
  made by Element touches Fabric's own code. Their clients and libraries are
  slow and clunky, and Fabric is a fresh implementation. That excludes
  matrix-rust-sdk, vodozemac and every other element-hq project as a
  dependency of the app.
- Tests may use Element servers. A homeserver made by Element, such as Synapse,
  is a valid counterpart for tests, beside tuwunel. The other counterparts in
  use are matrix-nio (peer client), vodozemac (crypto reference, in tests
  only), aiortc (calls) and the official MCP Python SDK. Where none of them can
  check a feature (nio lacks cross-signing, key backup, secret storage and
  request/ready verification), the check is built from vodozemac primitives
  plus spec test vectors and is labelled as a weaker oracle.

- The New line and the unread bar (owner report R10; the lead's decisions
  2026-11-17 and 2026-11-22): a conversation with unread messages opens at
  the first of them under the New line, with the bar saying how many are new
  and since when. While the person may be reading the window (it is key and
  visible, the session unlocked, no other tab over the transcript), the line
  and the bar stay where they were, whatever is read meanwhile, their own
  receipts included, and go together once nothing is counted unread or Mark
  as Read is pressed. While the window is away they follow what the person
  has read on any device, at every read of the window, so after reading
  elsewhere and new messages the line stands over the first of those new
  messages, never over one already read; the first read once the person is
  back gives the line they read from, which then stays.

- Signing and secrets: the owner installed Xcode so Fabric can be signed with
  a free Apple Development certificate (Personal Team, issued through Xcode's
  Accounts settings, stored in the login keychain). It is trusted by macOS, so
  notification permission is grantable, and its designated requirement (team
  ID plus code-signing identifier) is stable across rebuilds, so Keychain
  access survives rebuilds without prompts. The background agent runs the main
  app's own executable in a headless role (see the probe facts below), so app
  and agent share one bundle identifier, one signature and one notification
  permission. No self-signed certificate and no
  ad-hoc signing for real bundles (ad-hoc remains fine for unit-test bundles
  that use an ephemeral secret store). An earlier answer choosing ad-hoc
  signing was given by mistake and is withdrawn.

### Verified platform behaviour (notification and signing probe, 2026-10-03)

Set `FABRIC_SIGNING_IDENTITY` or save the selected certificate fingerprint in `~/.config/fabric/signing-identity`. The signing and notification requirements follow.

- Signing with a self-signed (untrusted) certificate breaks notifications
  (`requestAuthorization` fails instantly with `UNErrorDomain` code 1, no
  prompt) and Keychain writes (`SecItemAdd` fails with -60008).
- With the Apple Development certificate (identity
  `Apple Development: Developer Name (EXAMPLETEAM)`, chain completed by
  installing Apple's WWDR G3 intermediate), the designated requirement is
  `identifier "app.fabric.mac.dev" and anchor apple generic and certificate
  leaf[subject.CN] = "<identity>" and certificate 1[field.1.2.840.113635.100.6.2.1]
  /* exists */`, which contains no per-build hash.
- A NESTED helper bundle (`Contents/Library/LoginItems/FabricAgent.app`, its
  own bundle identifier) can never obtain notification permission: its
  `requestAuthorization` fails instantly with code 1 and no prompt, whether
  spawned by launchd through `SMAppService.agent` or launched through
  LaunchServices, and it does not inherit the main app's permission.
- The MAIN app bundle (`app.fabric.mac.dev`, `LSUIElement`, launched through
  LaunchServices) gets the system prompt, and the owner allowed it at the
  time. That grant no longer holds: since 2026-11-13 macOS reports the
  permission of `app.fabric.mac.dev` as not determined.
- Since 2026-11-13 no test runs under either of the app's own identities
  (`app.fabric.mac`, `app.fabric.mac.dev`). Notification checks run under an
  identity of their own, `app.fabric.mac.notifytest` ("Fabric Notify Test"),
  at the fixed path `.tools/notify-identity/`. The owner authorises it once
  with `scripts/acceptance.sh --request-notification-permission`; nothing
  else may raise that prompt.
- WORKING DESIGN: the `SMAppService.agent` launchd plist points
  `BundleProgram` at the main app's own executable (`Contents/MacOS/...`)
  with an argument selecting the headless agent role. That launchd-spawned
  process (ppid 1) has the main bundle identifier, is already authorised,
  posts notifications, and reads the app-created login-keychain item silently
  (`SecItemCopyMatching` status 0, no prompt). All of this held after a
  rebuild and re-sign (build 1 to build 2).
- Which process receives a notification click, and what happens on a click
  when only the agent runs, was verified later by the platform suite (next
  section).
- Processes launched directly from the development shell can read the login
  keychain; writes from shell-launched binaries signed with the Apple
  Development certificate were verified later by the platform suite (next
  section).

### Verified platform behaviour (platform suite, 2026-10-04)

The opt-in platform suite (`scripts/test.sh platform --opt-in`), run unattended
through `FabricTestDriver` on macOS 27.0 with the scratch identifier
`app.fabric.mac.platformtest`, seven green runs; recorded as F-PN16
to F-PN32 in architecture 10, section 0.2, with the branch each answer makes
primary in 0.3:

- With both roles running, macOS hands a click, a Reply or an action to either
  process, and not the same one from run to run; with only the headless role
  running it hands them to the headless role, which launches the UI role.
  Replies arrive as text replies with their action identifier.
- macOS activates whichever process receives the response, also the headless
  role (policy `.prohibited`): it becomes frontmost and owns the menu bar until
  it hands activation to the UI role it launched (`yieldActivation(to:)`,
  `activate(from:)`), repeated whenever it becomes active in the next 5 s,
  because macOS can activate it after the launch; without that the UI role
  stays behind it.
- While it runs alone the headless role has no Dock tile, switcher entry,
  window or menu bar; opening `Fabric.app` from Finder or the Dock then reaches
  the headless role's reopen handler instead of starting the UI role.
- Login Items & Extensions lists the job by `CFBundleName`; switching it off
  reads `.requiresApproval` and stops the agent, on again `.enabled` and
  restarts it.
- The headless role's `requestAuthorization` while undecided shows the system
  prompt; answered, it completes and the UI role's request no longer prompts.
  System Settings offers no way to remove an application's Notifications entry.
- Not yet verified: what the headless role's request does when nobody answers
  its prompt. The one attempt left an incomplete record: the driver, still on
  its old selectors, saw no prompt, the agent was ended while the request was
  pending, and the next run found the permission denied, with both requests
  failing with code 1 and no prompt.
- Both roles list and remove each other's notifications, also across a rebuild
  and re-sign; with "Show in Notification Center" off a notification stays
  listed after its banner went away; with alert style None posts succeed
  quietly and stay listed.
- After an in-place rebuild, launchd's `KeepAlive` restart starts the new
  executable without re-registration; launchd restarts an agent about 10.2 s
  after either a `SIGKILL` or a clean exit that follows a recent launch
  (launchd's throttle).
- The headless role's own `unregister()` removes the job and ends the process
  before its completion handler runs.
- `NSRunningApplication(processIdentifier:)` resolves the headless role with
  its executable URL and policy `.prohibited`.
- Linking WebRTC and the UI frameworks costs the headless role 147,456 bytes
  of dirty memory in every run; its footprint stays within about ±0.35 MB of
  the baseline, which is run-to-run noise (skeleton executable).
- The headless role reads, updates and keeps reading the login-keychain item the
  UI role created, across a rebuild and re-sign, with no dialog; a
  shell-launched process reads and writes it with no dialog.
- With notifications switched off both roles read `denied` and
  `UNUserNotificationCenter.add` still completes without an error.
- Not yet verified: Do Not Disturb itself, because the owner's own Focus was
  active in every run and the driver never switches it.

## Agent access

Agents (AI apps such as Claude Code and Claude Desktop) use Fabric through an
MCP server. Missing it while the app is closed is as much a failure as a
missed notification.

- The server lives in the background agent, which launchd starts at login and
  keeps alive, so quitting the app never stops it. It works whichever process
  owns an account: reads come from the account store, writes go in as the
  durable commands the interface already uses, and the owner carries them out.
  Encrypted messages are read decrypted from the store and sent through the
  owner's encryption.
- Only the first, simple tools are built. Adding a later tool is one
  declarative definition (name, description, typed input and output whose JSON
  Schemas come from the Swift types, scope, annotations, the server or room
  fact that gates it, a body that calls an existing engine API) and one
  scenario test; the first tool over a new command kind or read model also
  adds that kind's or model's one registration, which is part of this
  contract, not framework work (owner decision 17 item 2). The tool catalog is
  generated from the definitions. Everything else belongs to the framework,
  and every mechanism later tools need (paging, durable commands with status,
  progress and cancellation, interactive steps, live updates, media, several
  accounts) is built and tested now.
- Events are part of the first version: new messages, mentions, invitations,
  direct messages from someone new, name changes and membership changes reach
  connected clients by every route the protocol offers, and a long-poll tool
  covers clients that pass none of them to the model.
- Safety: the transport is local only; each client app is approved once by the
  user, in Fabric, with a scope (read only, or read and send); every action an
  agent takes is recorded in an activity log the user can see; message text
  and secrets never reach logs; tools follow the server and room facts of
  owner decision 15.
- With no client connected the server costs no more than the measured
  figures owner decision 17 records: with no app approved, nothing; once an
  app is approved for an account, one journal row per new event of that
  account (at most 2% of a sync commit); and, with background delivery off, a
  resident agent process where there was none before (the same process before
  the first sign-in and after the last logout is recorded beside it). The
  agent's idle and footprint budgets hold in every case (verified by exact
  wakeup, work and resource counts, with the CPU and footprint figures as
  reports; see "Test rules" below).
- The MCP protocol (JSON-RPC 2.0) is implemented in Fabric. Tests drive the server with the official MCP Python
  SDK against tuwunel through the production composition.
- Design: `docs/architecture/50-agent-access.md`; owner decision 17.

## How research on other clients is used

The research into Element's issue and PR history (`docs/research/`) exists
so we know which failures happen and why. It is not a source of solutions.

- Everything in Fabric is designed from the ground up: sync, storage, the
  event and timeline model, encryption, notifications, the background agent,
  rendering, search, networking, every component. No component starts from
  how Element, matrix-rust-sdk, matrix-js-sdk or any other client does it.
- Element's fixes are evidence of what was tried, and often of what did not
  hold, never a template to copy.
- For each failure mode, the design must explain why Fabric's mechanism
  prevents it by construction. Where Element's fix failed or the problem kept
  coming back, the design must say why Fabric's approach will not share that
  fate.
- Search illustrates why: despite years of fixes it remains Element's least
  reliable feature (slow, laggy, missing results, unusable in encrypted
  rooms). Patching on top of a flawed foundation does not converge, and the
  same holds for every other component.

## Logging

Fabric is a fully native app, so it logs through Apple's unified logging
system and nothing else.

- Use `os.Logger` with one subsystem (the app's bundle identifier) and one
  category per area (for example network, sync, store, crypto, timeline,
  media, auth, ui). No `print`, no `NSLog`, no custom file loggers.
- Pick levels deliberately: `debug` for high-volume detail (not persisted by
  default), `info` for useful context, `notice` for significant state
  changes, `error` for failures, `fault` for bugs and broken invariants.
- Privacy: user content, user IDs, room names and similar data are
  interpolated with `privacy: .private` (or `.private(mask: .hash)` when
  correlating entries matters). Secrets (access and refresh tokens, keys,
  passphrases, recovery keys, decrypted message bodies) are never logged at
  any level.
- Performance: rely on `Logger`'s lazy interpolation so disabled levels cost
  almost nothing; never build strings for logging on hot paths.
- Instrumentation: mark performance-critical intervals (sync processing,
  database transactions, decryption, timeline layout, image decoding, app
  launch) with `OSSignposter` so they show up in Instruments and the Points of
  Interest track.
- Diagnostics: the app offers an "Export Logs…" action that uses `OSLogStore`
  to collect Fabric's recent entries into a file for bug reports.
- Developers read logs with Console.app or
  `log stream --predicate 'subsystem == "<bundle id>"'`.
- Tests check that error paths log, that export works, and that secrets never
  appear in exported logs.

## Hard rules

- Never use the owner's locally installed Element client, the homeserver it
  connects to, their account, or anything related to it, for any testing.
- All work stays inside `.`. Tool caches,
  downloads and builds go under `.tools/` (git-ignored).
- Commits to this local repo are allowed. Commit messages and authorship must
  not mention Claude, Codex, or AI.
- Performance and resources are verified by deterministic counts (work
  counts, exact resource counts). Wall-clock and footprint figures are
  non-gating reports; no test passes or fails on them.

## Test rules (owner, 2026-10-27)

Owner decision 18 (`docs/design/owner-decisions.md`). `scripts/lint.sh` holds
the lint rules that enforce them. A rule here is never relaxed to make a test
pass.

- No flaky test exists. A test that passed and failed on the same tree of
  develop is deleted the same day;
  where its behaviour matters, a deterministic replacement is written under a
  new name. No retries, reruns alone, longer timeouts or load exemptions.
- No test waits on real time. Timeouts, intervals, expiries, backoff,
  debounce and scheduling run on an injected clock that the test advances, in
  the Swift tests and in the Python peers and proxy alike.
- Leaks and growth are checked by exact counts after N operations or N
  simulated hours. Footprint, heap and slope readings never gate.
- Performance is checked by deterministic work counts (statement steps, rows
  read, requests, decryptions, layout passes, bytes held). Wall-clock figures
  go only into reports that never fail on a number.
- Crash safety is checked by in-process fault injection at every write point.
  Each store kind has at most one real-kill test.
- Each unit test runs well under 1 s and each integration, interop, system,
  ui or calls test under 10 s; the whole `all` run finishes under 10 minutes
  and lint under 30 s. Per-test times are judged only by the serial `cost`
  run; a slow test is a work item, never a flake.
- Server quirks are test cases: a test whose behaviour depends on the server
  is parameterised over the server faces (`asIs`, `specMinimum`,
  `lazyEverywhere`, `hostile`, `skewedAge`). There are no whole-suite proxy
  sweeps and no `long` suite.
- A rewrite never weakens what a test proves. A slow test may be deleted only
  after a mutation check shows a fast test catches the same defect.

## Build environment (verified)

- macOS 27.0 SDK, Apple Swift 6.4, arm64, 16 cores, 48 GB RAM.
- Xcode 27.0 (build 27A266a) is installed and selected
  (`xcode-select -p` is `/Applications/Xcode.app/Contents/Developer`), with
  the same Apple Swift 6.4 compiler. `xcodebuild`, XCTest and
  `xctrace`/Instruments are available. Fabric still builds with SwiftPM
  (`swift build`, `swift test`); Xcode-only tooling is an optional layer.
- Under Xcode's toolchain, `swift test` runs both Swift Testing and XCTest
  tests with no extra flags (verified). Under the Command Line Tools alone,
  Swift Testing needed the macro plugin passed explicitly
  (`-Xswiftc -load-plugin-library -Xswiftc .../plugins/testing/libTestingMacros.dylib`);
  the test script keeps that fallback.
- AppKit, SwiftUI, CryptoKit, CommonCrypto, SQLite3, Observation, Network and
  UserNotifications all import and link.
- The `.app` bundle is assembled by a script from the SwiftPM executable
  (Info.plist, icon, signing with the Apple Development identity).
- System SQLite is 3.54.0, threadsafe, WAL by default, with FTS5 (both the
  `unicode61` tokenizer with diacritic folding and the `trigram` tokenizer
  work), FTS3/4, RTREE and the session extension.
- ServiceManagement (SMAppService), UserNotifications, Security (Keychain),
  Network and XPC-capable frameworks are present in the SDK.

## Third-party test counterparts (not written by us)

- Homeserver: tuwunel v1.9.3 (the maintained Conduit-family "lite" server,
  RocksDB-backed, starts fast enough to spawn per test). Built from source into
  `.tools/bin/tuwunel` because upstream ships Linux binaries only.
- Peer client: matrix-nio 0.26 (Python) with E2EE via vodozemac, in
  `.tools/venv`. Used for interop scenarios (it sends, Fabric receives, and the
  reverse), including encrypted rooms and verification.
- Calls peer: aiortc 1.15 (Python WebRTC) in `.tools/venv`, the independent
  counterpart for 1:1 call tests.
- Crypto reference: vodozemac 0.10 Python bindings (Account, Session,
  GroupSession, InboundGroupSession, Sas, PkEncryption, PkDecryption) in
  `.tools/venv`. Used to check Fabric's Olm, Megolm, SAS and backup crypto
  against an independent, audited implementation.
- MCP client: the official MCP Python SDK (`mcp` 2.3.0) in `.tools/venv`, the
  third-party client that drives Fabric's MCP server in tests, in every
  protocol revision Fabric serves (2026-07-28, 2025-11-25 and 2025-06-18).
  Those three revisions' `schema.json` files are pinned in `.tools/mcp-spec`
  (specification commit `80041ab`) as the oracle every message is validated
  against, each session against its own revision.
- Spec reference: Matrix spec v1.19 source in `.tools/matrix-spec`
  (`data/api/**` holds OpenAPI definitions for every endpoint,
  `data/event-schemas/**` holds every event schema, `content/**` holds prose).

## Verified tuwunel behaviour (smoke test, 2026-10-02)

- `.tools/bin/tuwunel` (v1.9.3, built with gzip/zstd/brotli compression,
  media thumbnails and URL previews; no io_uring, systemd or jemalloc).
- Configured via `TUWUNEL_CONFIG=<file>`. A working minimal config:
  `[global]` with `server_name = "localhost"`, `database_path`,
  `address = ["127.0.0.1"]`, `port`, `allow_registration = true`,
  `registration_token = "..."`, `allow_federation = false`,
  `allow_encryption = true`, `log = "warn"`, `rocksdb_direct_io = false`,
  `trusted_servers = []`, `allow_guest_registration = true`.
- Fresh database to `/_matrix/client/versions` answering: about 0.8 s. A fresh
  data directory is about 850 KB, so one server per test is affordable.
- Advertises spec versions up to v1.19.
- Registration: first `POST /v3/register` returns 401 with flow
  `m.login.registration_token`; retrying with
  `auth: {type: "m.login.registration_token", token, session}` returns
  `access_token`, `user_id`, `device_id`. The first registered user becomes a
  server admin.
- `POST /_matrix/client/unstable/org.matrix.simplified_msc3575/sync` exists
  (GET answers 405), so simplified sliding sync (MSC4186) is available.
- Stops cleanly on SIGTERM.
