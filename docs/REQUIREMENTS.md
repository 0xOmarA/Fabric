# Fabric: requirements and constraints

Fabric is a native macOS Matrix client. This file records what the owner asked
for and the constraints of the build environment. Every design and
implementation decision must trace back to something here.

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
9. Definition of done: all of the above are met.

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

## Build environment (verified)

- macOS 27.0 SDK, Apple Swift 6.4, arm64, 16 cores, 48 GB RAM.
- Only the Command Line Tools are installed. There is no Xcode, so there is no
  `xcodebuild`, no `.xcodeproj`, no asset catalogs compiled by Xcode, and no
  XCTest. Everything builds with SwiftPM (`swift build`, `swift test`).
- AppKit, SwiftUI, CryptoKit, CommonCrypto, SQLite3, Observation, Network and
  UserNotifications all import and link under the CLT SDK.
- Swift Testing (`import Testing`) works, but under the CLT the macro plugin
  must be passed explicitly:
  `swift test -Xswiftc -load-plugin-library -Xswiftc
  /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib`.
  The repo's test script wraps this.
- The `.app` bundle has to be assembled by a script from the SwiftPM
  executable (Info.plist, icon, ad-hoc codesign).

## Third-party test counterparts (not written by us)

- Homeserver: tuwunel v1.9.3 (the maintained Conduit-family "lite" server,
  RocksDB-backed, starts fast enough to spawn per test). Built from source into
  `.tools/bin/tuwunel` because upstream ships Linux binaries only.
- Peer client: matrix-nio 0.26 (Python) with E2EE via vodozemac, in
  `.tools/venv`. Used for interop scenarios (it sends, Fabric receives, and the
  reverse), including encrypted rooms and verification.
- Crypto reference: vodozemac 0.10 Python bindings (Account, Session,
  GroupSession, InboundGroupSession, Sas, PkEncryption, PkDecryption) in
  `.tools/venv`. Used to check Fabric's Olm, Megolm, SAS and backup crypto
  against an independent, audited implementation.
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
