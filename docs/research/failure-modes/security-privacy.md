# Failure modes: security and privacy

Scope: failures that leak content, metadata or credentials, let someone
impersonate someone else, or weaken the guarantees E2EE is meant to give,
across Element's clients, SDKs and servers. Pure crypto-protocol failures that
cause unreadable messages are in `e2ee-unable-to-decrypt.md`; trust and
verification in `e2ee-verification-cross-signing.md`; storage of secrets in
`e2ee-multi-process-and-store-integrity.md`.

## Overview

Digest match count: 2,753 items. The digest's patterns (`secur`, `privacy`,
`inject`, `spoof`, ...) are broad: "Security Key", "Security & Privacy
settings", dependency bumps tagged `[SECURITY]` and flaky tests account for
much of the volume, so the counts overstate real security defects. The
failure modes below were built from targeted searches instead.

| Repo | Items | Repo | Items |
|---|---|---|---|
| element-web | 1,714 | matrix-js-sdk | 36 |
| element-android | 229 | matrix-authentication-service | 32 |
| element-ios | 151 | element-desktop, hydrogen-web | 25 each |
| synapse | 107 | element-call | 15 |
| element-x-android | 80 | matrix-ios-sdk | 11 |
| element-meta | 78 | sliding-sync | 9 |
| matrix-rust-sdk | 63 | vodozemac | 8 |
| matrix-react-sdk | 54 | sydent, sygnal | 5 each |
| element-x-ios | 53 | riot-android | 53 |

By year: 2016=17, 2017=52, 2018=131, 2019=357, 2020=748, 2021=498, 2022=207,
2023=247, 2024=164, 2025=209, 2026=123.

What dominates: Element Web, because its settings pages are literally titled
"Security & Privacy" and because web delivery (CSP, third-party resources,
Electron) raised its own class of issues. The 2019-2021 bulge follows the
cross-signing and secure-backup rollout. Real vulnerabilities in Element's
crypto were mostly handled through private advisories (for example the 2022
academic analysis of matrix-js-sdk and other SDKs, and the 2026 vodozemac
report linked from [vodozemac#297](https://github.com/matrix-org/vodozemac/pull/297)), so they appear in this corpus mainly as
fixes and follow-ups rather than complaints. The complaints that do appear
cluster into a stable set of classes that every client generation repeated:
sending plaintext into encrypted rooms when encryption state is uncertain,
secrets in logs and URLs, secrets left behind, content copied to OS services,
URL previews, third-party connections, and spoofable rendering.

For Fabric the relevant surface differs from a web client (no XSS in a
WebView, no CSP), but every class below has a native analogue: HTML
`formatted_body` is rendered into native text, decrypted bodies are posted to
UserNotifications, the store key lives in the Keychain, and the app runs a
background agent.

Failure modes, ordered by severity times frequency:

1. Plaintext sent into encrypted rooms when encryption state is unknown or lost
2. Secrets leak into logs, error messages, URLs and debug output
3. Local secrets survive logout and uninstall; logout is non-atomic
4. Sensitive content is copied into OS-managed stores
5. Message authenticity: unauthenticated key sources and unknown senders
6. Impersonation and spoofing in rendering
7. Untrusted markup and file names are not handled safely
8. URL previews in encrypted rooms leak links to the homeserver
9. Unwanted third-party connections and telemetry leak IP and metadata
10. A malicious or faulty homeserver can weaken E2EE guarantees
11. Read receipts, typing and other activity signals leak
12. Hygiene of hand-written crypto code

---

## 1. Plaintext sent into encrypted rooms when encryption state is unknown or lost

Severity: critical (confidentiality breach). Frequency: occasional, recurring
2017-2025. ARCHITECTURAL (state modelling).

**Symptom.** Messages, often images, sent unencrypted into an encrypted DM or
room; a peer's messages "suddenly unencrypted" from one point on; Element
Android not recognising a room as encrypted because its `m.room.encryption`
state event was missing locally; encrypted rooms briefly shown as unencrypted.

**Root cause.** The client's "is this room encrypted?" answer was a boolean
derived from local state that could be missing, not yet loaded, or reset:

- Element iOS queried the room's algorithm from Realm before it had been
  stored when sending an image; text messages happened to store it earlier via
  the typing-notification path ([element-ios#5567](https://github.com/element-hq/element-ios/pull/5567), fixing [element-ios#5564](https://github.com/element-hq/element-ios/issues/5564):
  "Image sent to encrypted room was not encrypted"); missing room state made
  the app think the room was unencrypted ([element-ios#5184](https://github.com/element-hq/element-ios/issues/5184)).
- Element Android lost the `m.room.encryption` event and sent plaintext
  ([element-android#5068](https://github.com/element-hq/element-android/issues/5068)); a 2017 report of a user sending plaintext into an
  E2E room from Tor Browser ([element-web#3215](https://github.com/element-hq/element-web/issues/3215)); "suddenly unencrypted"
  messages in a DM ([element-web#19924](https://github.com/element-hq/element-web/issues/19924)).
- The Rust SDK's `is_encrypted` was buggy and racy, "crucial to avoid the
  sending of unencrypted events in encrypted rooms" ([matrix-rust-sdk#2405](https://github.com/matrix-org/matrix-rust-sdk/pull/2405));
  after enabling encryption the room could still consider itself unencrypted
  "with absolute certainty" because of a cache ([matrix-rust-sdk#3713](https://github.com/matrix-org/matrix-rust-sdk/pull/3713)).
- matrix-js-sdk had a protective rule ("Room was previously configured to use
  encryption, but is no longer. Perhaps the homeserver is hiding the
  configuration event"), but the error was swallowed in the UI
  ([element-web#18463](https://github.com/element-hq/element-web/issues/18463)).
- Display bugs (local echo decorated as unencrypted, [element-x-ios#4826](https://github.com/element-hq/element-x-ios/issues/4826);
  rooms flashing "not encrypted", [element-web#35123](https://github.com/element-hq/element-web/issues/35123), [element-web#4912](https://github.com/element-hq/element-web/issues/4912))
  erode trust in the indicator.

**Affected.** Riot/Element Web 2017-2026, Element iOS 2021-2022, Element
Android 2022, matrix-rust-sdk 2023-2024, Element X 2025.

**Evidence.** [element-ios#5564](https://github.com/element-hq/element-ios/issues/5564), [element-ios#5567](https://github.com/element-hq/element-ios/pull/5567), [element-ios#5184](https://github.com/element-hq/element-ios/issues/5184),
[element-android#5068](https://github.com/element-hq/element-android/issues/5068), [element-web#3215](https://github.com/element-hq/element-web/issues/3215), [element-web#19924](https://github.com/element-hq/element-web/issues/19924),
[matrix-rust-sdk#2405](https://github.com/matrix-org/matrix-rust-sdk/pull/2405), [matrix-rust-sdk#3713](https://github.com/matrix-org/matrix-rust-sdk/pull/3713), [element-web#18463](https://github.com/element-hq/element-web/issues/18463),
[element-x-ios#4826](https://github.com/element-hq/element-x-ios/issues/4826), [element-web#35123](https://github.com/element-hq/element-web/issues/35123), [element-web#4912](https://github.com/element-hq/element-web/issues/4912).

**Design invariant (Fabric).**
1. Room encryption state is an enum, `unknown`, `unencrypted`,
   `encrypted(EncryptionSettings)`, never a boolean.
2. Sending (messages, media, reactions, edits, redactions with content, state
   that should be encrypted) requires a known state; `unknown` triggers a
   fetch of the room's `m.room.encryption` state and the send waits.
3. Once a room has been seen as encrypted, that is sticky in the store: a later
   absence of the state event (state reset, server bug) never downgrades it;
   it produces a visible warning and blocks plaintext sends.
4. Media upload paths share the same encryption decision as text (one send
   pipeline).

**Regression test.** On tuwunel, create an encrypted room; delete Fabric's
locally stored `m.room.encryption` row via a test hook (or use a proxy that
strips it from the next sync and from `/state`); send text, an image and a
reaction; assert every outgoing room event is `m.room.encrypted` (proxy log)
and that Fabric shows a warning. Race variant: enable encryption and send
within 5 ms; assert the message is encrypted.

---

## 2. Secrets leak into logs, error messages, URLs and debug output

Severity: critical. Frequency: occasional, recurring 2017-2024. ARCHITECTURAL
(logging and type design).

**Symptom.** Error dialogs showing the access token; rageshakes containing
decrypted message bodies; tokens in `Debug` output; users pasting recovery keys
into bug reports; an E2EE call password put into the URL; TURN credentials and
user IDs sent in plaintext.

**Root cause.** The access token was sent as a URL query parameter, so any
error that printed the URL leaked it ([element-web#5139](https://github.com/element-hq/element-web/issues/5139),
[element-web#5374](https://github.com/element-hq/element-web/issues/5374); Element iOS asked to move it to a header,
[element-ios#2071](https://github.com/element-hq/element-ios/issues/2071)). Logging the whole event on a verification error put
decrypted content into rageshakes ([element-web#26376](https://github.com/element-hq/element-web/issues/26376)); SDK `Debug`
implementations included tokens and personal data ([matrix-rust-sdk#1137](https://github.com/matrix-org/matrix-rust-sdk/pull/1137),
[matrix-rust-sdk#1313](https://github.com/matrix-org/matrix-rust-sdk/pull/1313)); vodozemac removed `Debug` from structs holding private
keys ([vodozemac#184](https://github.com/matrix-org/vodozemac/pull/184)); users included recovery keys in rageshake notes
([element-meta#2655](https://github.com/element-hq/element-meta/issues/2655)); Element Call put the E2EE password in the URL
([element-call#1325](https://github.com/element-hq/element-call/pull/1325)); STUN/TURN authentication leaks the MXID
([element-meta#1485](https://github.com/element-hq/element-meta/issues/1485)).

**Evidence.** [element-web#5139](https://github.com/element-hq/element-web/issues/5139), [element-web#5374](https://github.com/element-hq/element-web/issues/5374), [element-ios#2071](https://github.com/element-hq/element-ios/issues/2071),
[element-web#26376](https://github.com/element-hq/element-web/issues/26376), [matrix-rust-sdk#1137](https://github.com/matrix-org/matrix-rust-sdk/pull/1137), [matrix-rust-sdk#1313](https://github.com/matrix-org/matrix-rust-sdk/pull/1313),
[vodozemac#184](https://github.com/matrix-org/vodozemac/pull/184), [element-meta#2655](https://github.com/element-hq/element-meta/issues/2655), [element-call#1325](https://github.com/element-hq/element-call/pull/1325),
[element-meta#1485](https://github.com/element-hq/element-meta/issues/1485).

**Design invariant (Fabric).**
1. Secret-bearing values (access and refresh tokens, keys, passphrases,
   recovery keys, decrypted bodies) are distinct wrapper types whose
   `description`, `debugDescription`, `CustomReflectable` mirror and `Encodable`
   for logging redact the value; they cannot be interpolated into `Logger`
   messages except as `.private` and never in public form.
2. Tokens travel only in the `Authorization` header; URLs never carry secrets.
3. User-visible errors are built from typed errors, never from request URLs or
   raw response bodies.
4. "Export Logs" scans its output for recovery-key-shaped strings and known
   secret patterns and refuses to include them.

**Regression test.** Run an end-to-end session (login, sync, send and receive
encrypted messages, verification, backup set-up, a forced HTTP error) with
known test secrets and plaintext; export logs via `OSLogStore` and grep for the
access token, the recovery key, raw key bytes in base64 and the plaintext;
assert zero matches. Unit test: `String(describing:)` and `dump()` of every
secret type contain no secret material.

---

## 3. Local secrets survive logout and uninstall; logout is non-atomic

Severity: critical (account takeover on shared machines). Frequency:
occasional. ARCHITECTURAL (session lifecycle).

**Symptom.** After uninstalling and reinstalling Element Desktop on Windows the
app opens already logged in, with full access to encrypted history; a logout
interrupted by a slow network leaves storage half-wiped; logging out of Element
X did not remove the device server-side, so others kept seeing it.

**Root cause.** Credentials and keys lived in the OS keychain (Windows
Credential Manager) and were not purged on uninstall ([element-web#32019](https://github.com/element-hq/element-web/issues/32019));
logout destroyed the pickle key, then waited for the server, then cleared
storage, with no feedback, so users quit halfway ([element-web#35064](https://github.com/element-hq/element-web/issues/35064)); device
deletion was not completed or propagated ([element-x-ios#2434](https://github.com/element-hq/element-x-ios/issues/2434)).

**Evidence.** [element-web#32019](https://github.com/element-hq/element-web/issues/32019), [element-web#35064](https://github.com/element-hq/element-web/issues/35064),
[element-x-ios#2434](https://github.com/element-hq/element-x-ios/issues/2434), [riot-android#949](https://github.com/element-hq/riot-android/issues/949).

**Design invariant (Fabric).**
1. Logout is a journaled local operation that completes without the network:
   mark "logging out", wipe the account store, Keychain item, media cache,
   search index and delivered notifications, then attempt the server logout
   and device deletion (retried from the journal if the network is down).
2. The settings offer "remove all local data for this account", and the
   Keychain items are documented and namespaced so a reinstall never silently
   resumes a session whose store was deleted (store and credentials are one
   unit, store-integrity file mode 5).

**Regression test.** Logout with the network blocked by the proxy: assert local
data and the Keychain item are gone immediately and the server logout happens
when the network returns. Delete the app's Application Support directory and
relaunch: assert no session is resumed from the Keychain alone.

---

## 4. Sensitive content is copied into OS-managed stores

Severity: major. Frequency: occasional. Partly ARCHITECTURAL (what is handed to
the OS).

**Symptom.** Element iOS backed up 58 MB of data, including keys and media, to
iCloud, which is not end-to-end encrypted; Element X Android allowed
device-to-device backup of its store; the caller's display name appears in the
iPhone's call history (and iCloud); spoiler text appears in plaintext in
notifications; message contents on the lock screen.

**Root cause.** Files not excluded from platform backups ([element-ios#5498](https://github.com/element-hq/element-ios/issues/5498),
fixed by [matrix-ios-sdk#1361](https://github.com/matrix-org/matrix-ios-sdk/pull/1361); [riot-android#949](https://github.com/element-hq/riot-android/issues/949); [element-x-android#3465](https://github.com/element-hq/element-x-android/issues/3465));
CallKit metadata populated with display names ([element-x-ios#5603](https://github.com/element-hq/element-x-ios/issues/5603));
notification bodies built without honouring content flags
([element-android#3477](https://github.com/element-hq/element-android/issues/3477)) or a privacy setting ([element-web#5019](https://github.com/element-hq/element-web/issues/5019),
[element-x-android#3231](https://github.com/element-hq/element-x-android/issues/3231)).

**Evidence.** [element-ios#5498](https://github.com/element-hq/element-ios/issues/5498), [matrix-ios-sdk#1361](https://github.com/matrix-org/matrix-ios-sdk/pull/1361),
[riot-android#949](https://github.com/element-hq/riot-android/issues/949), [element-x-android#3465](https://github.com/element-hq/element-x-android/issues/3465), [element-x-ios#5603](https://github.com/element-hq/element-x-ios/issues/5603),
[element-android#3477](https://github.com/element-hq/element-android/issues/3477), [element-web#5019](https://github.com/element-hq/element-web/issues/5019), [element-x-android#3231](https://github.com/element-hq/element-x-android/issues/3231).

**Design invariant (Fabric).**
1. Every hand-off of user content to an OS service (UserNotifications,
   Notification Center history, Spotlight or CoreSpotlight, `NSUserActivity`,
   pasteboard, share sheet, Recent Items, crash reports) goes through one
   policy layer with a per-account privacy setting (full content, sender only,
   generic), and spoiler, `m.notice`-hidden and hidden content is never shown
   in full.
2. Delivered notifications are removed when the event is read anywhere or the
   account logs out, so content does not linger in the notification database.
3. Store files are excluded from iCloud and are never placed in synced
   folders; the store is encrypted at rest with the Keychain key so a Time
   Machine copy is not readable without it.

**Regression test.** With the notification protocol mocked (the requirements'
"behind a protocol"), receive a spoiler message, a normal message with privacy
set to "sender only", and a message later read on another device; assert the
posted notification payloads contain no spoiler text, no body in "sender only"
mode, and that the read message's notification is removed. Check that the store
directory has the iCloud exclusion attribute set.

---

## 5. Message authenticity: unauthenticated key sources and unknown senders

Severity: critical (forgery risk) with a major usability cost. Frequency:
chronic. ARCHITECTURAL.

**Symptom.** History decrypted from key backup carries "the authenticity of
this message can't be guaranteed" forever; messages from deleted devices show
grey shields; in 2016 nothing bound a published identity key to the Olm sender;
an unknown key-share attack on Olm; room keys requested from other users even
though forwarded keys from them are rejected.

**Root cause.** Keys can reach a device by paths that do not prove who created
the Megolm session: server-side backup (anyone with the backup public key can
write to it, hence MSC4048), forwarding, import. Implementations either
over-trusted them or showed permanent warnings, and did not record the sender
device's keys, so messages from deleted devices became unattributable.

**Evidence.** [element-web#14323](https://github.com/element-hq/element-web/issues/14323), [element-meta#2528](https://github.com/element-hq/element-meta/issues/2528), [element-web#2215](https://github.com/element-hq/element-web/issues/2215),
[element-web#2483](https://github.com/element-hq/element-web/issues/2483), [matrix-js-sdk#2982](https://github.com/matrix-org/matrix-js-sdk/pull/2982), [element-x-ios#1842](https://github.com/element-hq/element-x-ios/issues/1842),
[matrix-rust-sdk#5768](https://github.com/matrix-org/matrix-rust-sdk/issues/5768), [element-web#20475](https://github.com/element-hq/element-web/issues/20475).

**Design invariant (Fabric).**
1. Every inbound Megolm session records its provenance enum
   (`direct(senderDevice)`, `forwardedFromOwnVerifiedDevice`, `backup`,
   `import`, `historyShare(inviter)`), and per-message authenticity is derived
   from it (verification file, mode 5).
2. Forwarded keys are accepted only from own verified devices in answer to
   Fabric's own outstanding requests; history-share keys only from the inviter
   under the protocol's rules; unsolicited keys are dropped.
3. Olm payloads are checked for the sender's and recipient's keys and user IDs
   as the spec requires; the sender's device keys carried in the payload
   (MSC4147) are stored so messages from later-deleted devices stay
   attributable.

**Regression test.** A Python driver (another user) sends an unsolicited
`m.forwarded_room_key` for a session in a shared room: Fabric ignores it and
the message stays UTD. A backup-sourced session is marked `backup` until a
direct `m.room_key` connects. A message from a nio device that is then deleted
still shows its sender device and keys.

---

## 6. Impersonation and spoofing in rendering

Severity: major. Frequency: chronic (2017-2025). ARCHITECTURAL for the
rendering pipeline (identity must be a separate visual channel).

**Symptom.** A user named "Mаrk" (Cyrillic a) indistinguishable from "Mark";
markdown links whose text shows one domain and whose target is another; a
custom event with a reply relation rendered under the previous sender's name;
redacting a user's first message removing their avatar so the next messages
look like they came from the previous speaker; a "System Alerts" invite that
looks like phishing; display-name disambiguation missing in Element X.

**Root cause.** Sender identity was conveyed through attacker-controlled
strings and layout heuristics: homoglyphs ([element-web#5826](https://github.com/element-hq/element-web/issues/5826), fixed by
homoglyph-aware disambiguation, [matrix-js-sdk#672](https://github.com/matrix-org/matrix-js-sdk/pull/672)); disambiguation absent
or broken in new clients ([element-x-ios#1845](https://github.com/element-hq/element-x-ios/issues/1845), [element-x-android#2221](https://github.com/element-hq/element-x-android/pull/2221),
[element-web#26292](https://github.com/element-hq/element-web/issues/26292)); custom link text ([element-web#6532](https://github.com/element-hq/element-web/issues/6532) 2018,
[element-web#22875](https://github.com/element-hq/element-web/issues/22875) 2022, [element-x-android#4290](https://github.com/element-hq/element-x-android/issues/4290) 2025, still open on web);
reply rendering on unknown event types ([element-web#15870](https://github.com/element-hq/element-web/issues/15870)); sender grouping
that ignored redactions ([element-android#3542](https://github.com/element-hq/element-android/issues/3542)); the Rust SDK added a
`DisplayName` type to defend against impersonation ([matrix-rust-sdk#4237](https://github.com/matrix-org/matrix-rust-sdk/pull/4237)).

**Evidence.** [element-web#5826](https://github.com/element-hq/element-web/issues/5826), [matrix-js-sdk#672](https://github.com/matrix-org/matrix-js-sdk/pull/672),
[element-x-ios#1845](https://github.com/element-hq/element-x-ios/issues/1845), [element-x-android#2221](https://github.com/element-hq/element-x-android/pull/2221), [element-web#26292](https://github.com/element-hq/element-web/issues/26292),
[element-web#6532](https://github.com/element-hq/element-web/issues/6532), [element-web#22875](https://github.com/element-hq/element-web/issues/22875), [element-x-android#4290](https://github.com/element-hq/element-x-android/issues/4290),
[element-web#15870](https://github.com/element-hq/element-web/issues/15870), [element-android#3542](https://github.com/element-hq/element-android/issues/3542), [element-meta#1759](https://github.com/element-hq/element-meta/issues/1759),
[matrix-rust-sdk#4237](https://github.com/matrix-org/matrix-rust-sdk/pull/4237), [element-meta#2437](https://github.com/element-hq/element-meta/issues/2437).

**Design invariant (Fabric).**
1. Display names are a type (`DisplayName`) that carries a disambiguation
   decision computed over the room's members with Unicode confusable
   skeletons (UTS #39); when ambiguous, the MXID is shown.
2. Sender grouping in the timeline is decided from sender IDs of visible items,
   including redacted and hidden ones, and never omits the sender header after
   a gap in visible items.
3. Links whose visible text looks like a URL or domain different from the
   target show the target on hover and confirm before opening.
4. Only known event types render with message chrome; unknown types render in
   a neutral "unsupported event" style, never as a reply under another
   sender's name.

**Regression test.** nio users set display names "Mark" and "Mаrk"; assert
Fabric shows MXIDs for both. A nio message `[example.com](https://evil.test)`
triggers the confirmation. Redact the first of two consecutive messages from
user B after a message from user A; assert B's header still shows. Send a
custom-type event with `m.relates_to` reply; assert neutral rendering.

---

## 7. Untrusted markup and file names are not handled safely

Severity: critical potential (code execution or file overwrite), observed as
moderate. Frequency: occasional. Local, but needs a single sanitiser and a
single file-naming path.

**Symptom.** Room topic sanitisation broken in the directory and in groups;
generated markup appearing as raw HTML text in messages (with fears of script
injection); regex-based stripping of reply fallbacks; image tags insufficiently
sanitised; a downloaded file name allowing path traversal on Android; HTML
injection in Sydent pages.

**Root cause.** Several ad-hoc escaping and sanitising paths instead of one
parser-based sanitiser ([element-web#3461](https://github.com/element-hq/element-web/issues/3461), [element-web#5568](https://github.com/element-hq/element-web/issues/5568),
[element-web#23159](https://github.com/element-hq/element-web/issues/23159), [matrix-react-sdk#5006](https://github.com/matrix-org/matrix-react-sdk/pull/5006): "use a proper HTML sanitizer to
strip <mx-reply>, rather than a regexp", [matrix-react-sdk#1244](https://github.com/matrix-org/matrix-react-sdk/pull/1244),
[matrix-rust-sdk#1847](https://github.com/matrix-org/matrix-rust-sdk/pull/1847)); file names from events used as paths
([riot-android#2019](https://github.com/element-hq/riot-android/pull/2019)); server-side templates ([sydent#152](https://github.com/element-hq/sydent/issues/152)); the web client
relied on CSP as a backstop ([element-web#3632](https://github.com/element-hq/element-web/issues/3632)).

**Evidence.** [element-web#3461](https://github.com/element-hq/element-web/issues/3461), [element-web#5568](https://github.com/element-hq/element-web/issues/5568), [element-web#23159](https://github.com/element-hq/element-web/issues/23159),
[matrix-react-sdk#5006](https://github.com/matrix-org/matrix-react-sdk/pull/5006), [matrix-react-sdk#1244](https://github.com/matrix-org/matrix-react-sdk/pull/1244), [matrix-rust-sdk#1847](https://github.com/matrix-org/matrix-rust-sdk/pull/1847),
[riot-android#2019](https://github.com/element-hq/riot-android/pull/2019), [sydent#152](https://github.com/element-hq/sydent/issues/152), [element-web#3632](https://github.com/element-hq/element-web/issues/3632).

**Design invariant (Fabric).**
1. `formatted_body` is parsed by one tolerant tokenizer into a typed rich-text
   tree whose node and attribute set is the spec's allow-list; anything else is
   dropped or rendered as text. There is no path that turns event HTML into
   WebKit HTML or an `NSAttributedString(html:)`.
2. `<img>` is allowed only with `mxc:` sources, fetched through authenticated
   media, never remote HTTP; link schemes are allow-listed.
3. Reply fallbacks are removed structurally (the `mx-reply` node), not by
   regular expressions.
4. File names from events are reduced to a safe leaf name (no path separators,
   no leading dots, no control or bidi-override characters, length bounded)
   before touching the file system, and saving goes through the system save
   panel.

**Regression test.** Fuzz the HTML tokenizer and sanitiser with a corpus of
XSS and mXSS payloads, nesting bombs and malformed markup; assert the output
tree uses only allow-listed nodes and never crashes or exceeds time budgets.
nio sends a file named `../../.ssh/authorized_keys` and one with a
right-to-left override; assert the suggested names are safe leaf names.

---

## 8. URL previews in encrypted rooms leak links to the homeserver

Severity: major. Frequency: recurring 2016-2022. Local, with a policy
invariant.

**Symptom.** URL previews shown in encrypted rooms, meaning the client asked the
homeserver to fetch the URL; previews enabled by accident when a room was just
created; previews visible for a moment before being hidden.

**Root cause.** The preview decision depended on encryption state that was not
yet known at render time, defaults that differed by platform, and a server-side
preview API that necessarily reveals the URL ([element-web#2084](https://github.com/element-hq/element-web/issues/2084),
[element-web#2609](https://github.com/element-hq/element-web/issues/2609), [element-web#10853](https://github.com/element-hq/element-web/issues/10853), [element-web#21659](https://github.com/element-hq/element-web/issues/21659),
[matrix-react-sdk#8227](https://github.com/matrix-org/matrix-react-sdk/pull/8227), [element-ios#6995](https://github.com/element-hq/element-ios/issues/6995), [riot-android#2514](https://github.com/element-hq/riot-android/pull/2514),
[element-meta#1138](https://github.com/element-hq/element-meta/issues/1138)).

**Evidence.** [element-web#2084](https://github.com/element-hq/element-web/issues/2084), [element-web#2609](https://github.com/element-hq/element-web/issues/2609), [element-web#10853](https://github.com/element-hq/element-web/issues/10853),
[element-web#21659](https://github.com/element-hq/element-web/issues/21659), [matrix-react-sdk#8227](https://github.com/matrix-org/matrix-react-sdk/pull/8227), [matrix-react-sdk#2001](https://github.com/matrix-org/matrix-react-sdk/pull/2001),
[element-ios#6995](https://github.com/element-hq/element-ios/issues/6995), [riot-android#2514](https://github.com/element-hq/riot-android/pull/2514), [element-meta#1138](https://github.com/element-hq/element-meta/issues/1138).

**Design invariant (Fabric).**
1. A preview request to the homeserver is made only when the room's encryption
   state is known to be `unencrypted` and the user enabled previews; for
   `unknown` or `encrypted` no request is made (previews in encrypted rooms
   come only from sender-supplied, encrypted preview data).
2. The decision is made in the media layer, not in the view, so no view can
   request a preview early.

**Regression test.** Proxy records `/preview_url` calls. In an encrypted room,
nio sends a link while Fabric's encryption state for the room is forced to
`unknown` at render time (test hook) and again once known: assert zero
preview calls. In an unencrypted room with previews on: exactly one call.

---

## 9. Unwanted third-party connections and telemetry leak IP and metadata

Severity: major for privacy-conscious users. Frequency: recurring 2017-2023.
Local, with a policy invariant.

**Symptom.** Element iOS contacting `clients3.google.com/generate_204` every
60 seconds; VoIP falling back to Google STUN; Google fonts, captcha and
`ajax.googleapis.com` loaded by the web client; notification e-mail templates
loading images from matrix.org; analytics libraries contacting their servers
after opt-out.

**Evidence.** [element-ios#3190](https://github.com/element-hq/element-ios/issues/3190), [element-ios#4107](https://github.com/element-hq/element-ios/pull/4107), [element-web#10173](https://github.com/element-hq/element-web/issues/10173),
[element-web#8817](https://github.com/element-hq/element-web/issues/8817), [synapse#2359](https://github.com/element-hq/synapse/issues/2359), [riot-android#2172](https://github.com/element-hq/riot-android/issues/2172),
[element-android#8031](https://github.com/element-hq/element-android/pull/8031), [element-web#15400](https://github.com/element-hq/element-web/issues/15400), [element-web#4044](https://github.com/element-hq/element-web/issues/4044).

**Root cause.** Convenience defaults (connectivity checks, fallback STUN, CDN
assets) and SDKs that phone home on initialisation regardless of consent.

**Design invariant (Fabric).** The app and agent contact only the account's
homeserver and identity endpoints the user configured, plus explicitly
configured TURN servers; there is no analytics SDK, no connectivity probe to a
third party and no remote asset. All network access goes through one
`HTTPClient` whose allow-list is derived from account configuration, and
reachability uses `NWPathMonitor` locally.

**Regression test.** Run the full integration suite with an egress recorder
(the proxy or a packet filter on loopback); assert every connection targets the
tuwunel host or configured endpoints.

---

## 10. A malicious or faulty homeserver can weaken E2EE guarantees

Severity: critical. Frequency: rare in reports, systemic in design.
ARCHITECTURAL (threat model).

**Symptom / risk.** The server controls membership and device lists, so it can
add devices or fake invites to obtain keys (noted when key sharing on invite
was discussed, [element-x-ios#1496](https://github.com/element-hq/element-x-ios/issues/1496)); it can hide the room's encryption state
([element-web#18463](https://github.com/element-hq/element-web/issues/18463)); a rolled-back server re-issues one-time keys
([element-meta#2155](https://github.com/element-hq/element-meta/issues/2155)); device lists drift from real membership
([element-meta#2411](https://github.com/element-hq/element-meta/issues/2411)); a server let kicked knockers read room history via
`/messages` ([synapse#13968](https://github.com/element-hq/synapse/issues/13968)); private read receipts leaked to application
services for four years ([synapse#20114](https://github.com/element-hq/synapse/pull/20114)); room names and topics are not
encrypted ([element-meta#1433](https://github.com/element-hq/element-meta/issues/1433)).

**Evidence.** [element-x-ios#1496](https://github.com/element-hq/element-x-ios/issues/1496), [element-web#18463](https://github.com/element-hq/element-web/issues/18463),
[element-meta#2155](https://github.com/element-hq/element-meta/issues/2155), [element-meta#2411](https://github.com/element-hq/element-meta/issues/2411), [synapse#13968](https://github.com/element-hq/synapse/issues/13968),
[synapse#20114](https://github.com/element-hq/synapse/pull/20114), [element-meta#1433](https://github.com/element-hq/element-meta/issues/1433).

**Design invariant (Fabric).**
1. Trust decisions rely on cryptographic identity (cross-signing, pinned
   master keys), never on server assertions alone: new devices of a verified
   user that are not cross-signed by that user are flagged and, per policy,
   excluded from key sharing.
2. Encryption is sticky (mode 1), so a server cannot downgrade a room.
3. Room keys are shared on invite only under the history-sharing rules and only
   with cross-signed devices of the invited user.
4. The UI states plainly which room metadata is not encrypted.

**Regression test.** A Python driver uploads a new device for the nio user that
is not signed by nio's self-signing key; Fabric (which has verified nio) must
flag it and, with the strict policy, withhold keys from it. A proxy strips
`m.room.encryption` from state responses: Fabric keeps encrypting (mode 1
test).

---

## 11. Read receipts, typing and other activity signals leak

Severity: minor to major. Frequency: occasional. Local.

**Symptom.** Read receipts sent immediately in an open room even when the user
is away; private read receipts leaked to bridges by the server; users stuck
with read receipts disabled after the server dropped support, or chats
repeatedly marked unread.

**Evidence.** [element-web#23784](https://github.com/element-hq/element-web/issues/23784), [synapse#20114](https://github.com/element-hq/synapse/pull/20114), [element-web#23433](https://github.com/element-hq/element-web/issues/23433),
[element-web#23424](https://github.com/element-hq/element-web/issues/23424), [riot-android#1151](https://github.com/element-hq/riot-android/issues/1151).

**Design invariant (Fabric).** Public read receipts and typing notifications
are sent only on evidence of user attention (window key and visible, recent
input); the "send read receipts" setting maps to `m.read.private`, and the
fallback when the server lacks support is to send nothing rather than public
receipts.

**Regression test.** Fabric's window is open on a room but the system reports
no user activity for 5 minutes; nio sends a message; assert no receipt is sent
(proxy log) until simulated activity. With receipts disabled, only
`m.read.private` is ever sent.

---

## 12. Hygiene of hand-written crypto code

Severity: critical potential. Frequency: rare, but Fabric implements Olm,
Megolm, SAS and backup crypto itself in Swift, so every lesson from vodozemac
and libolm applies directly. ARCHITECTURAL for the crypto module.

**Symptom / risk.** A side channel when decoding secret key material with a
non-constant-time Base64 decoder ([vodozemac#156](https://github.com/matrix-org/vodozemac/pull/156)); acceptance of an all-zero
public key ([vodozemac#297](https://github.com/matrix-org/vodozemac/pull/297)); private keys exposed through `Debug`
implementations ([vodozemac#184](https://github.com/matrix-org/vodozemac/pull/184)); bug-for-bug compatibility needed with
libolm's PkEncryption for backups ([vodozemac#171](https://github.com/matrix-org/vodozemac/pull/171)); an unmaintained C library
underneath ([matrix-rust-sdk#3938](https://github.com/matrix-org/matrix-rust-sdk/issues/3938)); libolm accepting malformed padding that
stricter implementations reject (backup file, [element-meta#2338](https://github.com/element-hq/element-meta/issues/2338)); libolm
pickle import mishandling key counters ([vodozemac#382](https://github.com/matrix-org/vodozemac/issues/382)).

**Evidence.** [vodozemac#156](https://github.com/matrix-org/vodozemac/pull/156), [vodozemac#297](https://github.com/matrix-org/vodozemac/pull/297), [vodozemac#184](https://github.com/matrix-org/vodozemac/pull/184),
[vodozemac#171](https://github.com/matrix-org/vodozemac/pull/171), [vodozemac#161](https://github.com/matrix-org/vodozemac/pull/161), [matrix-rust-sdk#3938](https://github.com/matrix-org/matrix-rust-sdk/issues/3938),
[element-meta#2338](https://github.com/element-hq/element-meta/issues/2338), [vodozemac#382](https://github.com/matrix-org/vodozemac/issues/382).

**Design invariant (Fabric).**
1. Secret material is decoded and compared in constant time (Base64 decoding of
   keys, MAC comparison); public keys are validated (reject all-zero and
   low-order Curve25519 points, wrong lengths).
2. Secret types are non-copyable or zeroised where Swift allows, never
   `CustomStringConvertible` with content, and never `Codable` into logs.
3. Every primitive and protocol step is checked against vodozemac vectors and
   live interop, including vodozemac's strictness decisions (padding, MAC
   truncation, skipped-key limits).

**Regression test.** Unit: all-zero and low-order public keys are rejected in
X25519 and Ed25519 paths; `String(describing:)` of every secret type is
redacted. Interop: Fabric and vodozemac exchange Olm, Megolm, SAS and backup
payloads in both directions, including malformed inputs, and agree on
acceptance or rejection for each case.
