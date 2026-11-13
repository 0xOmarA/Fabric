# Acceptance

The definition of done: what the real bundled app must do, each checked automatically on the app built from the
folder that runs the check. A row is done when its check passes on `develop`. `scripts/acceptance.sh --only <id>` runs
one row; `docs/WORKING.md` "Adding a row" says how to automate one. `--record` saves the results locally.
Rows marked "needs an unlocked screen" are skipped while the Mac's screen is locked: pixels on a lit screen, something
macOS refuses while locked, or driving the window through Accessibility from outside, which a locked session refuses
for every window (measured 2026-11-13: the app's window list comes back empty). That is every row that drives the
window today. A row's window gets its frames from a timer of the suite bundle, so it updates hidden or covered by other
windows, unless its check says "display frames": those rows run on the window's real display link, and the runner
places and raises their window on the built-in display before each read. `--when-locked` waits for a locked screen and
runs the rows that are not marked as one batch; a row that launches the app while the screen is locked ends as skipped,
never as failed, whatever its marks say.

## A. Launch and accounts

| id | what the app must do | how it is checked |
|----|----------------------|-------------------|
| A1 | First launch shows sign-in; a later launch shows cached content before any network request. | `scripts/acceptance.sh --only A1`; needs an unlocked screen (the window is driven through Accessibility) |
| A2 | Sign in with a password by server address and by Matrix ID. | `scripts/acceptance.sh --only A2`; needs an unlocked screen (the window is driven through Accessibility); display frames |
| A3 | Sign in through the system browser (SSO, OAuth). | not automated yet; needs an unlocked screen (a system consent alert and a browser window) |
| A4 | Register an account (registration token, staged auth). | `scripts/acceptance.sh --only A4`; needs an unlocked screen (Accessibility withholds windows while the screen is locked); the server holds no account after a wrong token and signs the typed password in after the right one, listing the app's device; the store and its key are in the data root |
| A5 | Sign out; soft logout keeps data; deactivate. | `scripts/acceptance.sh --only A5`; needs an unlocked screen (Accessibility withholds windows while the screen is locked); sign out, sign out of all devices, a soft logout from an expired refresh token with Sign In Again, and deactivation, each checked on the server (devices, the runner's own token, last-seen time, `M_USER_DEACTIVATED`) and in the data root (store and keychain items) |
| A6 | Two accounts side by side and switching. | `scripts/acceptance.sh --only A6`; needs an unlocked screen (drives the window through Accessibility) |
| A7 | Guest account and its upgrade. | `scripts/acceptance.sh --only A7`; needs an unlocked screen. On tuwunel: guest sign-in (tuwunel answers a password sign-in for it M_USER_DEACTIVATED, its guest answer), joining by invitation a room whose guest access is can_join and a message each way, Account information offering only what a guest can use, and Create an Account up to tuwunel's token stage and refusal (its log is the oracle). An upgrade that succeeds needs a Synapse test server (not automated yet) |
| A8 | Quit from the menu ends the app and the background agent takes over. | `scripts/acceptance.sh --only A8`; needs an unlocked screen (the window is driven through Accessibility) |
| A9 | The engine starts although no display shows the window. | `scripts/acceptance.sh --only A9`; needs an unlocked screen (the window is driven through Accessibility); display frames |
| A10 | The session survives token refresh. | `scripts/acceptance.sh --only A10`; needs an unlocked screen (Accessibility). tuwunel issues 40 s access tokens; the app signs in through a recording proxy that sees each request's token: refreshes by the app and by the agent alone, sync and send on the new tokens, old tokens refused, none reused, refresh before expiry, no token, password or message text in the app's or agent's unified log |
| A11 | The window's frames come from its display link, and they arrive (the shipping app's path; every other row runs on a timer). | `scripts/acceptance.sh --only A11`; needs an unlocked screen (the window is driven through Accessibility); display frames |
| A12 | Signing in to an existing account changes nothing on it that the user did not ask for. | `scripts/acceptance.sh --only A12`; needs an unlocked screen (the window is driven through Accessibility). A rich account built outside the app (cross-signing, secret storage, a key backup with real sessions, two other signed nio devices, a dozen rooms with read state, tags, `m.direct`, a space, push rules, another device's pusher, an ignore list, profile, presence, unknown account data) is snapshotted from the server before and after each stage: sign-in and idle, the agent alone after Quit, relaunch, rooms opened and scrolled, every Settings pane, the verification and recovery sheets cancelled. The app runs through a recording proxy; every difference and every write must be on the row's allow-list (`ALLOWED` in rows_first_contact.py, a reason per entry); a recorder behind the account's identity server and integration manager and lsof on the app's processes catch third-party requests; fails on the app: a per-device `app.fabric.rollback_marker.<device>` account-data entry and a `POST /account/password` probe before sign-in (.build/acceptance-defects/first-contact.md) |

## B. Rooms and messages

| id | what the app must do | how it is checked |
|----|----------------------|-------------------|
| B1 | An invitation appears; accept; decline. | `scripts/acceptance.sh --only B1`; needs an unlocked screen (the window is driven through Accessibility); display frames |
| B2 | Others' messages appear live. | `scripts/acceptance.sh --only B2`; needs an unlocked screen (the window is driven through Accessibility) |
| B3 | Send text once; it reaches the server. | `scripts/acceptance.sh --only B3`; needs an unlocked screen (the window is driven through Accessibility) |
| B4 | Formatted text, emotes, notices, mentions of people and of the room. | `scripts/acceptance.sh --only B4`; needs an unlocked screen (the window is driven through Accessibility). Sent from the composer, read back as the other user from the server: bold, italic, inline code, bulleted and numbered list (`formatted_body`), a link through Add Link…, `/me` (`m.emote`), a mention of a person and of the room through the suggestion list (`m.mentions`). Sent by the other user over the API, read in the window: a notice, an emote, an HTML message with a list and a link (the link as an element), a mention in another room (its room list row counts it) |
| B5 | Edit, delete, reply, react and remove a reaction. | `scripts/acceptance.sh --only B5`; needs an unlocked screen (the window is driven through Accessibility). The row's actions as Accessibility offers them (Edit, Reply, React, Delete, falling back to Conversation › Edit Last Message), the emoji picker and the reaction pills; the other user reads from the server the `m.replace` edit, the reply's `m.in_reply_to`, the `m.annotation` and its redaction, and the message's redaction; the other user's edit reads "edited" in the window |
| B6 | Threads: reply in thread, thread list, thread unread. | `scripts/acceptance.sh --only B6`; needs an unlocked screen (the window is driven through Accessibility); the server's event relations, thread list and per-thread unread count, and the other user's view of the receipts; fails on the app: no way to open the thread list, no thread shown unread (.build/acceptance-defects/b6.md) |
| B7 | Scroll back to the beginning, jump to a date, open a permalink. | `scripts/acceptance.sh --only B7`; needs an unlocked screen (the window is driven through Accessibility). Scroll back: a 300-message room joined after it was filled is paged up through the scroll bar until the transcript shows the room's start, its creation and its first message, which the server's `/messages` confirms. Permalink: a link in a message to message 40 of another 300-message room is pressed and that message must show. Jump to a date: not automated yet (the app has no date picker or handler for Conversation › Jump to Date…); a permalink typed into Browse Public Rooms is not checked (File items stay disabled in a window launched in the background) |
| B8 | Read receipts, read marker, unread counts, mark unread. | `scripts/acceptance.sh --only B8`; needs an unlocked screen (the window is driven through Accessibility); the receipt on opening also needs a suite attention setting the app lacks (the app must be active with recent real input) |
| B9 | Typing notices both ways. | `scripts/acceptance.sh --only B9`; needs an unlocked screen (the window is driven through Accessibility); a second user types over the API and the window shows and clears it; text set in the composer reaches his /sync as typing, and the stops on clearing and after the 5 s pause arrive before tuwunel's own 30 s expiry |
| B10 | Create a room, a direct chat with a new person, a group chat. | `scripts/acceptance.sh --only B10`; needs an unlocked screen; creates each through File › New Group or Room… and New Message, reads the creation settings, invitations, `m.direct` and encryption on the server and against the composer, nio peers join and a message goes each way, and New Message to the same person again must create nothing |
| B11 | Room settings: name, topic, picture, join rule, history visibility, power levels, addresses, guest access. | `scripts/acceptance.sh --only B11`; needs an unlocked screen (the window is driven through Accessibility). Name, topic, join rule, history and guest access changed in Details > Settings are read back as state events on the server; the same five changed by another member over the API show in the tab; a picture another member sets is fetched into the media cache; at power 0 no Settings tab or control shows, and with power for one setting only that setting's control shows. Not checked: choosing a picture in the app (only the system open panel offers it), power levels and addresses (no control in the app yet) |
| B12 | Moderation: kick, ban, unban, knock and approve, report, ignore a user. | `scripts/acceptance.sh --only B12`; needs an unlocked screen (the window is driven through Accessibility). The app signs in through a recording proxy: Block Someone… and Unblock in Settings › Privacy & Security against the server's m.ignored_user_list, the blocked person's messages gone and back across a relaunch; /kick, /ban, /unban read back as the server's m.room.member (sender, reason); refused in a room without the power with nothing reaching the server; Report conversation… and a person's Report… received by the server with the reason; a knock shown in the window. Approving a knock has no control yet (left out, fails) |
| B13 | Leave and forget; follow a room upgrade. | `scripts/acceptance.sh --only B13`; needs an unlocked screen (the window is driven through Accessibility); leave and forget through the details, a removed room for forget (the app offers none after the user's own leave); upgrade over the API by another user, since the app offers none |
| B14 | Spaces: list, hierarchy, add and remove rooms, join through a space. | `scripts/acceptance.sh --only B14`; needs an unlocked screen (the window is driven through Accessibility); checks the rail and the scoped list, then stops: browse, join and add are only in the space's pop-up menu, whose items the driver cannot reach; removal is not on develop |
| B15 | Public room directory and a preview before joining. | `scripts/acceptance.sh --only B15`; needs an unlocked screen (the window is driven through Accessibility); stops at opening the directory: File › Browse Public Rooms… is disabled while the suite app is in the background and the rail's Create menu is a pop-up menu the driver cannot reach; the preview is not on develop |
| B16 | Favourites, low priority, server notices. | `scripts/acceptance.sh --only B16`; runs with the screen locked (timer frames); Move to Low Priority from the app is not driven (its menu items do not act in a test copy), only as set by another session |
| B17 | Stickers, image packs, recent emoji. | `scripts/acceptance.sh --only B17`; runs with the screen locked (timer frames); sending a sticker and image packs not automated yet (the app offers no control for them) |
| B18 | Location messages. | `scripts/acceptance.sh --only B18`; needs an unlocked screen: bob sends an `m.location` (body and `geo_uri`) over the API, the server's `/event` confirms it, and the timeline cell above a later marker must read as a location, carry the body in its label, and show the coordinates or offer an action that opens the place; the window must also hold a control that sends a location (none exists; a suite bundle would also need a fixed position instead of Core Location) |
| B19 | Presence shown, set, switched off. | `scripts/acceptance.sh --only B19`; needs an unlocked screen (the window is driven through Accessibility); a second user sets online with a status over the API and the members list must show both, then offline; the server must show the app's user online, then the status set in Settings, then offline once Show when I'm online is off, and a third user's /sync must see no presence but offline across more syncs and a relaunch; on a second server with presence disabled, Settings must not offer Show when I'm online |
| B20 | Profile: name, picture, time zone. | `scripts/acceptance.sh --only B20`; needs an unlocked screen (Accessibility). Name and time zone set in Settings and read on the server, and set by another session and read in Settings; a picture set by another session is checked by the app fetching it (recording proxy). Partly not automated: choosing or removing a picture in the app (open panel with no suite stand-in; the photo's actions are not exposed) |
| B21 | Third-party identifiers and invitations. | not automated yet |
| B22 | Maths in messages. | `scripts/acceptance.sh --only B22`; needs an unlocked screen: bob sends `data-mx-maths` block, inline and unsettable formulas over the API with plain-text controls; a formula's label reads its TeX either way, so each row's Accessibility height (`axdrive frames`) is compared with its control: the typeset block and inline matrix are more than half a line taller, the unsettable formula is as tall as its three-paragraph fallback, and that row's label must read the fallback it draws; height shows the layout, not the pixels |
| B23 | Only controls the server and room support are shown. | `scripts/acceptance.sh --only B23`; needs an unlocked screen (sign-in reads the window). 20 checks, each limit checked both ways: on tuwunel and behind a proxy that answers `/capabilities` and `/versions` as a stricter v1.15 server, Settings shows Change Password…, an editable name, Share my time zone and Add Email or Phone Number exactly as the capabilities allow; Who can join offers knocking from room version 7 and knock_restricted from 10 (versions from the create events); at power 0 and after another member raises the account to 50, the name's Edit, Add people, Pin to Conversation and Delete on another's message follow the server's power levels, and the server accepts the redaction the window should offer |

## C. Media

| id | what the app must do | how it is checked |
|----|----------------------|-------------------|
| C1 | Send image, file, video, audio with progress, cancel and retry. | not automated yet: the suite bundle has no way to choose a file without the real open panel; `scripts/acceptance.sh --only C1` (rows_c1.py) runs the parts that need no file (the Add menu; a send while the server is stopped) and runs the rest once the file-panel stand-in is in the app and its setting's name is filled in (`PANEL_SETTING`); needs an unlocked screen (a locked session gives an outside process no windows) |
| C2 | Inline images, thumbnails, Quick Look, download, authenticated media. | `scripts/acceptance.sh --only C2`; the app signs in through a counting proxy in front of tuwunel, bob sends an image, a file, a video and audio over the API; checks the rows, a thumbnail (not the original) fetched with alice's token, no request to /_matrix/media/, an Accessibility route to Quick Look and to Download with the original's bytes on disk |
| C3 | Encrypted attachments both ways. | `scripts/acceptance.sh --only C3`; needs an unlocked screen (the window is driven through Accessibility). A matrix-nio peer with a signed device sends an encrypted picture (encrypted thumbnail) and file: server holds m.room.encrypted, the app's cache holds only ciphertext, no plaintext under its data root, opening each must write the original bytes to the app's private folder. The Mac sends a short text and a text the server refuses as too large through Send as File: server holds only ciphertext, nio decrypts the event and the file to the original. Not yet: the Mac sending a chosen picture or file (needs a file-choice seam) |
| C4 | Link previews. | not automated yet: the app has no link previews (nothing in the window requests or draws one; the engine's fetch and policy are reached only by tests) |

## D. Encryption (peer: matrix-nio)

| id | what the app must do | how it is checked |
|----|----------------------|-------------------|
| D1 | Encrypted direct chat both ways. | `scripts/acceptance.sh --only D1`: a cross-signed matrix-nio peer (cross-signing published by the EI driver) invites the app to an encrypted direct chat; nio decrypts the app's message, the server holds it as `m.room.encrypted`, the window shows nio's reply, and the app's unified log holds no message text or password |
| D2 | A new device joins mid-conversation; an undecryptable message says so and recovers when its key arrives. | `scripts/acceptance.sh --only D2`: the app signs in as a new device of a user whose nio phone is talking with a nio peer; the earlier message reads “Unable to decrypt this message”, a new message whose key the peer keeps from the app reads the same and shows its text once the peer sends the key over Olm, and the app's unified log holds no message text or password |
| D3 | Verify a person by emoji and by QR. | `scripts/acceptance.sh --only D3`; needs an unlocked screen (the window is driven through Accessibility). Emoji: matrix-nio peers in the direct chat, SAS computed by vodozemac, the sheet's emoji against nio's table, the signatures on the server judged by vodozemac, a mismatch leaves none; the person's profile must say Verified. QR: only what Accessibility shows (the code's contents are not exposed; the suite bundle has no camera), not the scan itself |
| D4 | Cross-signing: set up, verify an own second device, reset. | `scripts/acceptance.sh --only D4`; needs an unlocked screen (the window is driven through Accessibility); the server's `/keys/query` judged with vodozemac (every signature checked), a matrix-nio second device speaking the spec's SAS over vodozemac, a second user's `/sync` and `/keys/query` after the reset |
| D5 | Secret storage and recovery key; key backup create and restore; export and import keys. | `scripts/acceptance.sh --only D5`; needs an unlocked screen (the window is driven through Accessibility). Secret storage judged by the spec-text checker (Tests/Peers/EI) with the recovery key the window shows; backup sessions decrypted by vodozemac with the backup key from secret storage and checked against a nio peer's events; restore on a fresh data folder; log scanned for every key. Export and import not automated: the suite app chooses files only through the system panels (needs a suite-only file choice) |
| D6 | Warnings for unverified devices and changed identities. | `scripts/acceptance.sh --only D6`; needs an unlocked screen (the window shows new messages only on display refreshes). Bob (matrix-nio with vodozemac, cross-signing from Tests/Peers/EI) has a signed and an unsigned device; the room list and message rows are read through Accessibility, the withheld key and the held send are checked on the server and at the peers |
| D7 | History restored from backup after sign-in on a new device. | `scripts/acceptance.sh --only D7`; needs an unlocked screen (the window is driven through Accessibility). The account is built outside the app (nio devices, the EI identity driver: cross-signing, secret storage, a backup of nio's real Megolm sessions); a vodozemac oracle opens the backups with the recovery key; the window's text before and after the key, and the server's keys, are the evidence; then Fabric's own backup, its data folder removed; the app's unified log is searched for every secret |
| D8 | Nothing is ever sent in clear to an encrypted room. | `scripts/acceptance.sh --only D8`; needs an unlocked screen (the window is driven through Accessibility); the app reaches tuwunel through the row's proxy, which holds /sync, cuts the server off, leaves the encryption state out of an invitation and refuses one device's keys; every event alice sent is read from the server and classified, and bob's matrix-nio devices decrypt each; edit, reaction, attachment and the agent path cannot run yet (.build/acceptance-defects/d8.md) |

## E. Notifications

| id | what the app must do | how it is checked |
|----|----------------------|-------------------|
| E1 | App open: a banner for another room, none for the room in view. | not automated yet |
| E2 | App closed: the agent posts within seconds. | `scripts/acceptance.sh --only E2`; needs an unlocked screen (the window is driven through Accessibility) |
| E3 | Encrypted rooms notify with decrypted text, app open and closed. | not automated yet |
| E4 | A click opens the room, also when only the agent runs. | not automated yet; needs an unlocked screen (a notification is clicked) |
| E5 | Reply from the notification. | not automated yet; needs an unlocked screen (a notification's reply field is used) |
| E6 | Mentions, keywords, direct chats, invitations, threads and calls follow the push rules; a muted room is silent; rule edits in Settings. | not automated yet |
| E7 | Read elsewhere clears it here. | not automated yet |
| E8 | No gap and no duplicate across launch, quit, kill -9, sleep and wake, network loss. | not automated yet |
| E9 | The agent idles at near-zero CPU with a small footprint. | not automated yet |
| E10 | The agent is running after login. | not automated yet |
| E11 | Dock badge. | not automated yet |

## F. Agent access (MCP; client: the official Python SDK)

| id | what the app must do | how it is checked |
|----|----------------------|-------------------|
| F1 | The server answers while the app is closed, in each protocol revision. | not automated yet |
| F2 | A client is approved once in Fabric with a scope; an unapproved client gets nothing. | not automated yet |
| F3 | The first tools work: accounts, conversations, read (decrypted), send, message a new person, search, join, rename, display name. | not automated yet |
| F4 | New messages, mentions and invitations reach a connected client; the long-poll tool. | not automated yet |
| F5 | Every action is in the activity log; no message text in logs. | not automated yet |
| F6 | It works whichever process owns the account. | not automated yet |
| F7 | Adding a tool is one definition and one test. | not automated yet |

## G. Calls (peer: aiortc)

| id | what the app must do | how it is checked |
|----|----------------------|-------------------|
| G1 | Voice call placed, received with ring and notification, answered, ended. | not automated yet |
| G2 | Video, camera and microphone permission, screen share. | not automated yet; needs an unlocked screen (camera and screen capture) |
| G3 | Answered elsewhere stops the ring; both sides calling at once. | not automated yet |
| G4 | TURN servers from the homeserver. | not automated yet |

## H. Search

| id | what the app must do | how it is checked |
|----|----------------------|-------------------|
| H1 | Messages in plain and encrypted rooms from the local index. | not automated yet |
| H2 | People and rooms. | not automated yet |
| H3 | Server-side search for history not on the device. | not automated yet |

## I. Performance (counts gate, figures are reported)

| id | what the app must do | how it is checked |
|----|----------------------|-------------------|
| I1 | Nothing is requested before the first frame; launch time on a large account. | `scripts/acceptance.sh --only I1`; needs an unlocked screen; display frames. The large account of `rows_i1_i3.py` (cached), signed in and synced behind a counting proxy, then launched five times: no connection and no request reaches the proxy before the app's first frame (gating; a request after it proves the proxy is on the path). Launch time, from the launcher's CLOCK_UPTIME_RAW to the first frame in the app's suite report, and the `launch.firstFrame` signpost are reported against ES-B1 (p50 250 ms, p95 350 ms), never gating |
| I2 | Smooth scroll through ten thousand messages. | `scripts/acceptance.sh --only I2`; needs an unlocked screen; display frames. In the large account's 10,000-message room, pages back 1,500 messages from the live end through the transcript's scroll bar (Accessibility); gating: the window shows a message 1,500 older, the transcript's table never holds more than 410 rows (AXRows; the window's 400 plus dividers) and the permalink to message 00001 shows it. Reported, never gating: the app's main-thread updates (`ui.apply`) against ES-B4 and ES-B16, its resident memory and the requests. Left out: paging all 10,000, and frame time, which a suite bundle does not report |
| I3 | First sync of a large account. | `scripts/acceptance.sh --only I3`; needs an unlocked screen (sign-in through the window). Signs in to the large account on an empty data root through a counting proxy and reads the store read-only: every joined room listed and the store initialized (gating). Time to 60 listed rooms, to the window listing rooms, to initialized, and the app's processor time (ps) are reported against ES-B18 (10 s, 120 s), never gating |
| I4 | Send echo. | `scripts/acceptance.sh --only I4`; needs an unlocked screen; a proxy holds the send (before the server, then only its answer while the sync delivers the event first): the echo must stand while held and stay one row through the answer; the press-to-echo time is an outside upper bound against 16 ms, not proof of it; quiet machine only |
| I5 | Idle wakeups of app and agent. | `scripts/acceptance.sh --only I5` (`FABRIC_I5_WINDOW=600` for the 10 minutes of the budget); needs an unlocked screen; kernel wakeups and CPU (`proc_pid_rusage`), `top -l`, `ps` and the proxy's request count, app open then agent alone, against backbone 9.1 and ES-B11/B12; quiet machine only |

## J. Logging

| id | what the app must do | how it is checked |
|----|----------------------|-------------------|
| J1 | Everything is in the unified log under the app's subsystem with categories. | `scripts/acceptance.sh --only J1`; needs an unlocked screen (the window is driven through Accessibility) |
| J2 | No secret or message text in an exported log. | `scripts/acceptance.sh --only J2`; needs an unlocked screen (the window is driven through Accessibility). The app and its agent talk through a recording proxy (the app's access and refresh tokens) to a matrix-nio peer in a plain and an encrypted room, both ways, with the app open and then the agent alone; the Export Logs file and the unified log, read with private values shown for the row's own bundle copy only, are scanned for the password, tokens, room keys, six message bodies, the display name, room names and a file name in every encoding |
| J3 | Export Logs writes a file. | `scripts/acceptance.sh --only J3`; needs an unlocked screen (the window is driven through Accessibility). The file's line count matches the sheet, every line has six fields, and it holds lines of the app's and of the agent's process ids |
| J4 | Signposts for the named intervals. | `scripts/acceptance.sh --only J4`; needs an unlocked screen (the window is driven through Accessibility). Launched with `FABRIC_SIGNPOSTS=on` in its own environment; `/usr/bin/log show --signpost` must hold closed intervals of launch.firstFrame, sync.request/parse/prepare/commit, store.transaction, crypto.megolmBatch, timeline.layout and media.decode |

## K. Native feel and tests

| id | what the app must do | how it is checked |
|----|----------------------|-------------------|
| K1 | No web view; nothing made by Element in the app; every third-party dependency is a large, trusted project. | `scripts/acceptance.sh --only K1`: every Mach-O file of the built bundle read with `otool -L` and `nm` (no WebKit, WebKitLegacy, JavaScriptCore or SafariServices, no web view symbol, only system libraries and the frameworks docs/DEPENDENCIES.md lists, Swift types only under Fabric's and Apple's modules, no Rust symbols, no vodozemac, matrix-rust-sdk, libolm or Element app names), and every dependency the table lists ships and is linked; Package.swift brings in only what that file lists; the same inspection must fail on planted copies (an extra framework, vodozemac's name in the helper, a table entry the bundle does not hold) |
| K2 | Unsafe code only in the approved files. | `scripts/acceptance.sh --only K2`: lint rule L2 over Sources and Tests finds nothing, every approved file exists, and on a copy of the tree with nine spellings of the keyword (expression, after return and try, `@unsafe`, `nonisolated(unsafe)`, `unowned(unsafe)`, an `@unsafe` conformance, `for unsafe`, in parentheses) each planted in its own file outside the approved list, it finds each at its line and nothing in a comment, a string or an approved file; spellings without the keyword are left to the compiler (strict memory safety, warnings are errors) |
| K3 | The full test run is green in under ten minutes and lint under thirty seconds. | not automated yet |
| K4 | Tests use only tuwunel, matrix-nio, vodozemac, aiortc and the MCP SDK. | not automated yet |
| K5 | No flaky test. | not automated yet |
| K6 | VoiceOver reaches and operates every screen. | `scripts/acceptance.sh --only K6`; needs an unlocked screen (macOS hides every app's windows from Accessibility while it is locked). Walks every surface's Accessibility tree from outside the app (role, name, action, reachable through AXChildren, AXParent, each message read with sender, text and time), then opens a room, sends, reacts and opens Settings through Accessibility only, checked on the server |
| K7 | Light, dark and right-to-left. | `scripts/acceptance.sh --only K7`; needs an unlocked screen (the window is driven through Accessibility and its picture is read): three launches on one sign-in, each mode given to that process alone as launch arguments (`-NSRequiresAquaSystemAppearance YES` for light, since `-AppleInterfaceStyle Light` still draws dark on a dark Mac; `-AppleInterfaceStyle Dark`; light plus `-AppleLanguages (ar) -AppleTextDirection YES -NSForceRightToLeftWritingDirection YES`), the Mac's own settings read before and after; from Accessibility frames: AppKit's window buttons at the right edge only right to left, the room list right of the timeline, the rail, room list, timeline, conversation header, composer and search field at the mirrored frames, no element outside its parent and no overlapping siblings; from the window's own picture (`screencapture -l`, only where capture is already allowed): the timeline light (luminance > 0.5) or dark (< 0.1) as asked, an Arabic message's text on the right and an English one's on the left in both layouts, the avatar on the leading side, every text 4.5:1 against its own background (80th percentile of its ink), the pictures kept in `.build/acceptance/k7/` for a person's eye |
| K8 | The assembled window matches Slack apart from Liquid Glass. | not automated yet; needs an unlocked screen (the assembled window is compared) |

## L. Robustness

| id | what the app must do | how it is checked |
|----|----------------------|-------------------|
| L1 | kill -9 during a send: the message is sent once after relaunch. | `scripts/acceptance.sh --only L1`; needs an unlocked screen (the window is driven through Accessibility) |
| L2 | Offline: sends queue and go out on reconnect. | `scripts/acceptance.sh --only L2`; needs an unlocked screen (the window is driven through Accessibility) |
| L3 | Exactly one process owns an account's store at any moment across handovers. | `scripts/acceptance.sh --only L3`; needs an unlocked screen (the window is driven through Accessibility) |
