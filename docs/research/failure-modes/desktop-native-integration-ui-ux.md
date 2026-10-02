# Failure modes: desktop and native integration, UI/UX mechanics

Scope: integration with the operating system and its conventions: secret
storage (keychain), single-instance and multi-process coordination, sleep
and wake, network changes, keyboard shortcuts and menus, focus management,
native text-system features (spell check, autocorrect, text replacement,
dictation), copy/paste and drag and drop, window and appearance state, tray,
dock and login items, external links. Most evidence comes from Element
Desktop (Electron), whose failures show exactly where a cross-platform
wrapper fought the OS; Element X iOS on macOS (iPad app) adds native
macOS-specific failures.

## Overview

The digest matched 5,931 complaint items.

| Repo | Items | Repo | Items |
|---|---|---|---|
| element-web | 2839 | element-call | 99 |
| element-x-android | 919 | riot-android | 95 |
| element-android | 708 | synapse | 74 |
| element-ios | 311 | element-meta | 59 |
| element-x-ios | 234 | matrix-rust-sdk | 57 |
| matrix-react-sdk | 225 | sydent 27, hydrogen-web 26, js-sdk 24 | |
| element-desktop | 177 | sygnal 16, ios-sdk 14, MAS 13, sliding-sync 11 | |

By year: 2015=13, 2016=93, 2017=496, 2018=275, 2019=623, 2020=821,
2021=684, 2022=713, 2023=531, 2024=585, 2025=622, 2026=475.

(The digest's patterns, e.g. `copy`, `theme`, `shortcut`, `electron`, are
broad: many matches are Electron packaging, Linux distribution issues or
feature requests. The analysis uses targeted searches and keeps only
failures that a native macOS client could reproduce.)

How it evolved:

- 2016-2019: the Electron app lacked spell check (element-web#2661), tray
  integration broke on many Linux desktops (#3133, #12518), the composer
  rewrite (Slate, then CIDER) broke dead keys, macOS character picker and
  text replacements (#7440, #7218, #11575), and the app took minutes to
  reconnect after sleep (#544 in 2015, #1288).
- 2020-2023: secret storage moved to the OS keyring (keytar). Failures of
  the keyring (locked, absent, changed backend) began destroying sessions
  ("Unable to restore session", lost pickle key; element-desktop#1816,
  #1077). Keyboard shortcuts collided with layouts and OS conventions
  (⌘A on AZERTY opening "Close Element", element-web#16938). Focus bugs
  became endemic (58 composer-focus issues over ten years).
- 2024-2026: SafeStorage migrations and backend changes locked people out
  (element-web#32416, element-desktop#2822). A cross-tab lock based on wall
  clock time hung startup after the clock was wound back (element-web#28168).
  An Electron private-API bug degraded macOS 26 over a day
  (element-desktop#2612). Element X on macOS hit native integration issues:
  autocorrect breaking input (element-x-ios#1786) and pill attachments
  crashing because AppKit serialises attributed strings across XPC
  (element-x-ios#2070).

Fabric avoids Electron, but every failure below has a native analogue: the
keychain can be locked or deny access (and ad-hoc signed builds change their
code identity on each rebuild, which affects keychain access control); the
app and agent are two processes sharing state; sleep and wake still break
connections; and a custom text-editing model in NSTextView would break the
same OS features that Slate broke in Chrome.

---

## DESKTOP-01. OS secret-store failures treated as "no secret", destroying or orphaning the session

- **Severity / frequency:** critical, chronic (2020-2026). **ARCHITECTURAL.**
- **Symptom:** "Unable to restore session" on launch; "Error decrypting
  secret access_token: bad MAC"; the app logs the user out after it once
  failed to reach the keyring; after waking, messages can't be decrypted until
  the app is restarted with the keyring unlocked; an OS update changes the
  keyring backend and the app refuses to start or migrates to plaintext;
  "your system has an unsupported keyring"; message search fails because its
  passphrase can't be read; uninstall/reinstall auto-logs into the old
  session because keychain items were never deleted; logout leaves items
  behind.
- **Root causes:** the pickle key (which encrypts the access token and the
  whole crypto store) lived in the OS keyring; when reading it failed for a
  transient reason (keyring locked at login, DBus unavailable, a password
  manager not yet unlocked), the app behaved as if no key existed, generated
  a new one or cleared data, making the existing store permanently
  undecryptable; errors were not distinguished (not found vs locked vs
  denied); a second secret (Seshat passphrase) followed the same path;
  cleanup on logout and uninstall incomplete.
- **Triggers:** autostart at login before the keyring unlocks; laptop
  wake with a locking password manager; sandboxed launches without DBus; OS
  or desktop-environment upgrades; reinstall.
- **Affected:** Element Desktop 2020-2026 on Linux, Windows and macOS.
- **Evidence:**
  - https://github.com/element-hq/element-desktop/issues/1816 ("Unable to restore session" due to lost pickle key)
  - https://github.com/element-hq/element-desktop/issues/1077 (bad MAC decrypting access token on load)
  - https://github.com/element-hq/element-web/issues/32121 (logged out after a previously failed libsecret access)
  - https://github.com/element-hq/element-web/issues/32279 (keys unusable after keyring unlocks; no retry)
  - https://github.com/element-hq/element-desktop/issues/2822 (backend changed from kwallet6 to plaintext overnight)
  - https://github.com/element-hq/element-desktop/issues/2420 ("unsupported keyring": app won't open)
  - https://github.com/element-hq/element-web/issues/32416 (SafeStorage not available: crash on start)
  - https://github.com/element-hq/element-web/issues/23859 (keytar failure breaks things mysteriously)
  - https://github.com/element-hq/element-web/issues/24300 (crash getting event index passphrase from secret store)
  - https://github.com/element-hq/element-web/issues/32019 (reinstall auto-logs in: credentials not purged)
  - https://github.com/element-hq/element-web/issues/32249 (logout leaves keychain entries behind)
- **Why architectural:** where the store key lives, how the app and agent
  share it, and the rule for what happens when it can't be read decide
  whether a transient OS hiccup is an inconvenience or permanent data loss.
- **Fabric invariant:** keychain results are typed (`found`, `notFound`,
  `locked`/`interactionNotAllowed`, `accessDenied`, `unavailable`); only
  `notFound` on a store that has never been initialised may create new
  secrets; any other failure leaves all local data untouched, shows a
  "waiting for keychain" state and retries on unlock/wake. App and agent use
  a shared keychain access group and the same code-signing identity (an
  ad-hoc signature changes the designated requirement on every build, so
  development builds need a stable signing identity or a documented
  fallback). Logout and "reset" delete every item Fabric created
  (enumerated by service prefix).
- **Regression test:** with a keychain test double: return
  `errSecInteractionNotAllowed` at launch, then succeed after 30 s: Fabric
  shows the waiting state, never writes or deletes store files, then opens
  the session. Return `errSecAuthFailed` for the agent: agent backs off
  without touching the store. After logout, `SecItemCopyMatching` for
  Fabric's service prefix returns nothing.

## DESKTOP-02. Single-instance and cross-process ownership locks that hang, race or corrupt

- **Severity / frequency:** critical, recurrent (2020-2025).
  **ARCHITECTURAL** (Fabric's app plus agent design depends on it).
- **Symptom:** "Element is open in another window" with an endless spinner
  after an unclean shutdown when the clock had been wound back; restarting
  during a startup spinner reports missing session data; iOS share extension
  and NSE sending with the same Megolm session produce duplicate message
  indexes and permanent UTDs; the extension is SIGKILLed for holding file
  locks; matrix-rust-sdk's lease lock stored in the same SQLite database as
  the event cache contends with its write lock and slows everything.
- **Root causes:** lock staleness measured with wall-clock timestamps
  (element-web#28168, fixed by treating future claims as now and shortening
  the stale timeout, #29558); locks implemented as database rows inside the
  hot database (matrix-rust-sdk#5554, on top of the time-lease locks from
  #2140); multiple processes allowed to perform crypto writes; locks held
  across process suspension (matrix-ios-sdk#1452).
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/28168 (open-in-another-window spinner after clock wound back)
  - https://github.com/element-hq/element-web/pull/29558 (fix: future claims treated as now; 15 s stale timeout)
  - https://github.com/element-hq/element-web/issues/18625 (restart during spinner, then session errors)
  - https://github.com/matrix-org/matrix-rust-sdk/pull/2140 (time-lease based locks for the crypto store)
  - https://github.com/matrix-org/matrix-rust-sdk/issues/5554 (cross-process lock and SQLite write lock interact, slowing SDK)
  - https://github.com/matrix-org/matrix-ios-sdk/issues/1452 (SIGKILL from file locks between app and NSE)
  - https://github.com/element-hq/element-ios/issues/7499 (share extension duplicate Megolm index)
  - https://github.com/element-hq/element-ios/issues/7751 (NSE encrypting events causes key reuse)
  - https://github.com/element-hq/hydrogen-web/pull/1041 (proposal: sync in a worker to share one session across tabs)
- **Fabric invariant:** ownership of sync and crypto is an OS advisory lock
  (`flock`/`fcntl`) on a dedicated lock file, plus a lease record carrying the
  owner's pid, boot session id and a monotonic deadline; staleness is decided
  by process liveness and monotonic time, never wall clock; a lease from the
  future is expired. The lock is taken per sync cycle (or held while owning),
  not per database operation, and lives outside the hot database. Only the
  owner performs Olm/Megolm writes; the non-owner enqueues sends for the
  owner.
- **Regression test:** (1) `kill -9` the owning process; start the other:
  ownership transfers within 1 s. (2) Inject a clock one hour ahead, take the
  lock, kill, restore the clock: the next process acquires immediately.
  (3) Run app and agent for 10 minutes while nio sends encrypted traffic and
  the test toggles ownership every few seconds: every Megolm index is used
  once, every to-device message processed once, no notification duplicated
  or missed.

## DESKTOP-03. Sleep, wake and network changes: slow recovery, stale connections, notification floods

- **Severity / frequency:** major, chronic (2015-2026). **ARCHITECTURAL**
  (connectivity state machine).
- **Symptom:** after waking, minutes pass before the client reconnects (a
  retry timer "tried to wait 16,000 ms but actually waited 76,877,501 ms");
  the app is white because it OOMed during the night; images that arrived
  while asleep never load; queued notification sounds play all at once at
  high volume after wake; the client is stuck after switching networks; a
  phone cannot detect connectivity loss behind a firewall and drains battery.
- **Root causes:** timers based on wall clock and not reset on wake; stale
  TCP connections reused until they time out; no wake/network-change hook to
  restart the long poll; per-message sounds without coalescing; memory
  growth during dark wake (MEM-07).
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/544 (2015: minutes to come back online after sleep)
  - https://github.com/element-hq/element-web/issues/1288 (2016: slow to recover from hibernation again)
  - https://github.com/element-hq/element-desktop/issues/680 (white screen after wake, OOM overnight)
  - https://github.com/element-hq/element-web/issues/18252 (images never load after waking)
  - https://github.com/element-hq/element-web/issues/31996 (notification sounds stack and play at once after wake, macOS)
  - https://github.com/element-hq/riot-android/issues/1172 (stuck after network switching)
  - https://github.com/element-hq/element-android/issues/8359 (can't detect connectivity loss, battery drain)
  - https://github.com/element-hq/element-web/issues/518 (2015: takes ages to recover from server outages)
- **Fabric invariant:** on `NSWorkspace.didWakeNotification` or an
  `NWPathMonitor` change, the in-flight long-poll is cancelled and restarted
  at once with a fresh connection, backoff resets, and media fetches re-arm;
  all retry timers use monotonic time; notifications for events that arrived
  during sleep are coalesced per room with at most one sound per catch-up.
- **Regression test:** with the proxy silently black-holing the existing
  connection (no RST), post a synthetic wake notification: a new /sync is
  issued within 2 s. Queue 50 messages in 10 rooms while the agent's network
  is down, restore: at most 10 notifications and one sound.

## DESKTOP-04. Keyboard shortcuts that depend on layout or override OS conventions

- **Severity / frequency:** major, recurrent (2017-2026). Local per
  shortcut; architectural rule.
- **Symptom:** ⌘A on AZERTY opened "Close Element" (matched the physical Q
  key); ⌘M toggled Markdown instead of minimising; ⌘` hijacked the macOS
  window-cycling shortcut; Go Home used Control instead of Command; ⌘, did
  not open settings; ⌘⌫ moved the caret instead of deleting; settings and
  Home shortcuts didn't work on Mac; Ctrl-F and mute hotkeys stopped working
  in releases; ⌘K quick search stopped working in Element X on macOS.
- **Root causes:** shortcuts implemented in keydown handlers on key codes,
  bypassing the menu system and the text system's standard key bindings;
  shortcuts chosen without the platform's reserved list; regressions with no
  shortcut tests.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/16938 (⌘A on AZERTY opens "Close Element")
  - https://github.com/element-hq/element-web/issues/5165 (⌘M toggles Markdown instead of minimising)
  - https://github.com/element-hq/element-web/issues/14381 (⌘` hijacks OS window switching)
  - https://github.com/element-hq/element-web/issues/19850 (Home shortcut uses Control on macOS)
  - https://github.com/element-hq/element-web/issues/12246 (⌘, should open settings)
  - https://github.com/element-hq/element-web/issues/8757 (⌘⌫ behaves as left arrow)
  - https://github.com/element-hq/element-web/issues/32081 (Ctrl-F stopped working)
  - https://github.com/element-hq/element-web/issues/32426 (mute hotkeys not working)
  - https://github.com/element-hq/element-x-ios/issues/5504 (⌘K global search stopped working on macOS)
- **Fabric invariant:** every app-level shortcut is an `NSMenuItem` key
  equivalent (character-based, so layouts work; discoverable; localised);
  no custom keyDown handler intercepts keys the text system or menus own;
  shortcuts never reuse macOS reserved combinations (⌘`, ⌘Tab, ⌘Space, ⌘Q,
  ⌘H, ⌘M, ⌘W semantics); text editing keys are handled by NSTextView's
  standard key bindings.
- **Regression test:** enumerate `NSApp.mainMenu` and assert unique key
  equivalents, none in the reserved list, each with a working action;
  simulate ⌘A, ⌘M, ⌘⌫ in the composer via `performKeyEquivalent`/`keyDown`
  under US and French layouts (`TISSelectInputSource` in the test host where
  available) and assert behaviour.

## DESKTOP-05. Focus management: composer loses focus, keystrokes land in the wrong field

- **Severity / frequency:** major, chronic (2016-2026; ~58 issues).
  **ARCHITECTURAL** (focus policy).
- **Symptom:** after picking an emoji, pasting an image, sending a
  reaction, uploading, closing a dialog or editing, the composer is no longer
  focused; pasting into a thread or edit field moves focus to the main
  composer, so Enter does nothing; Escape focuses the wrong composer; typing
  fast in the quick switcher closes it and sends the rest of the keystrokes
  as a message ("I have been sending a lot of one-letter messages today");
  typing without focus highlights random elements; Backspace without focus
  blanked the app.
- **Root causes:** focus moved imperatively from many call sites
  ("focus_composer" dispatches) with no owner; asynchronous rendering
  changes (React 18 concurrent root, element-web#28336) altering when focus
  and close happen relative to key events; no buffering of keystrokes during
  transitions.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/702 (2016: composer not reliably auto-focused)
  - https://github.com/element-hq/element-web/issues/7218 (macOS character picker makes composer lose focus)
  - https://github.com/element-hq/element-web/issues/16497 (paste into edit field moves focus to composer)
  - https://github.com/element-hq/element-web/issues/20491 (paste in thread composer moves focus to main)
  - https://github.com/element-hq/element-web/issues/23397 (Escape focuses the wrong composer)
  - https://github.com/element-hq/element-web/issues/28493 (typing two keys quickly closes spotlight)
  - https://github.com/element-hq/element-web/pull/28336 (cause: modal manager moved to React 18 createRoot)
  - https://github.com/element-hq/element-desktop/issues/2023 (typing quickly in contacts search closes it)
  - https://github.com/element-hq/element-web/issues/19479 (type-to-focus composer regressed)
  - https://github.com/element-hq/element-web/issues/11037 (Backspace with no focus blanks the app)
- **Fabric invariant:** each window has an explicit focus owner state
  (main composer, thread composer, edit composer, search field, quick
  switcher, dialog); transient UI records and restores the previous owner on
  dismissal; key events are never routed by timing (a panel that is opening
  receives all subsequent key events because it becomes first responder
  synchronously before returning from the shortcut handler); typing while
  the timeline has focus forwards the event to the active composer including
  the first character.
- **Regression test:** UI harness: press ⌘K then post 20 key events with no
  delay: the switcher contains all 20 characters and stays open; paste into
  the thread composer then press Return: the thread message is sent; pick an
  emoji from the picker: composer is first responder with caret after the
  emoji.

## DESKTOP-06. Custom editor models break native text input features (spell check, autocorrect, replacements, dictation)

- **Severity / frequency:** major, recurrent (2016-2025). **ARCHITECTURAL**
  (composer model).
- **Symptom:** no spell check in the desktop app; on macOS Element X,
  autocorrect deletes the beginning of words; applying a spell-check
  suggestion has no effect on the sent message; macOS text replacements are
  expanded mid-word; the character picker drops focus; the Touch Bar flashes
  on every key; the rich-text editor breaks macOS key bindings.
- **Root causes:** the composer keeps its own document model updated from
  key events (Slate, CIDER, the Rust WYSIWYG model) and treats the platform
  text view as a projection, so edits that the OS applies directly
  (replacement ranges from autocorrect, spell check, dictation, text
  replacement, Writing Tools) are lost or misapplied.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/2661 (no spell check in the desktop app)
  - https://github.com/element-hq/element-x-ios/issues/1786 (macOS autocorrect breaks input)
  - https://github.com/element-hq/element-x-android/issues/2140 (spell-check suggestion has no effect)
  - https://github.com/element-hq/element-web/issues/11575 (macOS text replacements expanded mid-word)
  - https://github.com/element-hq/element-web/issues/7441 (composer doesn't play nicely with OS input enhancements)
  - https://github.com/element-hq/element-web/issues/9299 (Touch Bar flashes on every key)
  - https://github.com/element-hq/element-web/issues/4860 (RTE breaks macOS keybindings)
- **Fabric invariant:** `NSTextView`'s `NSTextStorage` is the composer's
  single source of truth; Fabric observes changes (text storage delegate,
  `textDidChange`) and derives the outgoing content from it at send time;
  it never rewrites the storage in response to key events except through
  `shouldChangeText(in:replacementString:)`-aware edits that preserve
  selection and marked text; continuous spell checking, autocorrect, text
  replacement, smart quotes (configurable), dictation and Writing Tools are
  enabled and functional.
- **Regression test:** drive the text view with `insertText:replacementRange:`
  (as autocorrect does), `setMarkedText`/`unmarkText` (dictation and IME),
  and `checkTextInDocument:`; assert the sent `body` equals the visible text
  in every case.

## DESKTOP-07. Copy, paste and drag-and-drop correctness and limits

- **Severity / frequency:** major, recurrent (2016-2026). Local.
- **Symptom:** crashes when pasting specific text, XML, or a large
  Markdown block (Element X on macOS); pasted line breaks lost; pasting from
  Terminal adds linefeeds; a 1 MB paste freezes the app and persists as a
  draft; multiple-file drop broken; a pasted image queued twice; "Copy
  image" copies the thumbnail or doesn't work in other apps; copying a
  message copies Markdown/HTML source; "Save image as" fails; copied text
  includes invisible bidi characters.
- **Evidence:**
  - https://github.com/element-hq/element-x-ios/issues/2265 (crash pasting XML)
  - https://github.com/element-hq/element-x-ios/issues/5214 (macOS: crash on paste of large Markdown)
  - https://github.com/element-hq/element-x-android/issues/1523 (crash pasting specific text)
  - https://github.com/element-hq/element-x-ios/issues/1418 (pasted content loses line breaks)
  - https://github.com/element-hq/element-web/issues/7043 (pasting from macOS terminal adds linefeeds)
  - https://github.com/element-hq/element-web/issues/17496 (1 MB paste freezes, draft makes it a loop)
  - https://github.com/element-hq/element-web/issues/1953 (multiple file drag-and-drop broken)
  - https://github.com/element-hq/element-web/issues/9852 (pasted image can be queued twice)
  - https://github.com/element-hq/element-web/issues/26572 (copy image to clipboard broken)
  - https://github.com/element-hq/element-web/issues/32032 ("Copy image" copies the thumbnail)
  - https://github.com/element-hq/element-android/issues/4791 (copying a message copies Markdown/HTML)
  - https://github.com/element-hq/element-web/issues/32362 ("Save image as" fails)
- **Fabric invariant:** paste reads the richest supported pasteboard type
  (files, images, RTF/HTML converted through the RENDER-06 pipeline, plain
  text) with line breaks preserved; text over a size threshold is offered as
  a file attachment instead of being inserted; paste and drop actions are
  idempotent per pasteboard change count; copy writes plain text plus rich
  representations of the rendered content (full-resolution image file for
  images, via the media client); drag-out provides file promises.
- **Regression test:** pasteboard harness with 1 MB plain text, RTF, HTML
  with tables, an XML document, 10 file URLs, PNG data, and repeated paste of
  the same change count: no crash, expected composer content or attachments,
  no duplicates; copy a message and an image, read the pasteboard back.

## DESKTOP-08. Window, layout and appearance state not following the system

- **Severity / frequency:** minor to major, recurrent (2017-2026). Local
  with native frameworks, if the rules are followed.
- **Symptom:** the app starts on the wrong monitor and doesn't remember its
  position; "match system theme" doesn't update when the system appearance
  changes; switching appearance forgets custom fonts; white flash in dark
  mode at launch; tooltips and popovers cut off at screen edges; the room list
  can't be resized; the window can't be dragged.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/32314 (starts on the wrong monitor)
  - https://github.com/element-hq/element-web/issues/32391 (window can't be brought back after its monitor is disconnected)
  - https://github.com/element-hq/element-web/issues/32323 (match system theme not updating on macOS)
  - https://github.com/element-hq/element-desktop/issues/690 (match theme doesn't respect system theme)
  - https://github.com/element-hq/element-web/issues/26248 (appearance change forgets custom fonts)
  - https://github.com/element-hq/element-web/issues/28333 (white flash while loading in dark mode)
  - https://github.com/element-hq/element-web/issues/3429 (tooltips and popovers cut off)
  - https://github.com/element-hq/element-web/issues/30844 (can no longer shrink the room list)
  - https://github.com/element-hq/element-desktop/issues/2615 (cannot move or resize the window)
- **Fabric invariant:** windows and split views use frame autosave names;
  all colours are dynamic `NSColor`s resolved against the effective
  appearance (no colours captured at launch); the first window is created
  with the correct appearance and background before content appears;
  popovers and tooltips use AppKit positioning; user font and size
  preferences are stored independently of appearance.
- **Regression test:** toggle `NSApp.appearance` between aqua and darkAqua
  in a test host and snapshot key views' resolved colours; persist and
  restore a window frame on a secondary screen configuration (mocked screen
  list).

## DESKTOP-09. Background presence: tray, dock, login items and updater

- **Severity / frequency:** major, recurrent (2017-2026). Partly
  architectural (agent registration).
- **Symptom:** tray icon invisible or gone after an update; impossible to
  quit; minimise-to-tray on close ignored; "start at login" silently not
  working; autostart gets stuck on a spinner; the macOS app doesn't restart
  after updating; the updater (ShipIt) uses 99% CPU; dock badge can't tell
  mentions from unreads.
- **Fabric relevance:** Fabric's notification agent is registered with
  `SMAppService` and kept alive by launchd; registration can be disabled by
  the user in System Settings, require approval, or fail. Silent failure
  there is a missed-notifications failure.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/32303 (start at login not working)
  - https://github.com/element-hq/element-web/issues/16503 (autostart stuck on spinner)
  - https://github.com/element-hq/element-web/issues/32907 (system tray icon gone after update)
  - https://github.com/element-hq/element-web/issues/3133 (can't interact with tray icon, can't quit)
  - https://github.com/element-hq/element-web/issues/32504 (minimise to tray on close ignored)
  - https://github.com/element-hq/element-web/issues/12433 (macOS app doesn't restart after updating)
  - https://github.com/element-hq/element-web/issues/32213 (macOS updater ShipIt using 99% CPU)
  - https://github.com/element-hq/element-web/issues/32318 (dock marker doesn't distinguish mentions)
- **Fabric invariant:** the agent's `SMAppService` status is read at every
  app launch and on change; `.requiresApproval`, `.notRegistered` and
  `.notFound` are surfaced to the user with a one-click path to fix, and
  notifications are flagged as at risk while the agent is not running; the
  agent's launch path needs no UI, no keychain prompt and no network to
  start; the dock badge is computed from the same counts as notifications
  and distinguishes highlight from plain unread.
- **Regression test:** with an `SMAppService` facade test double returning
  each status, assert the app shows the right state and the notification
  health indicator; launch the agent binary directly with no window server
  session assumptions (headless test) and check it reaches "syncing".

## DESKTOP-10. External links, deep links and notification activation

- **Severity / frequency:** major, recurrent (2017-2025). Local.
- **Symptom:** clicking a permalink in the desktop app did nothing;
  matrix.to links blank out and reset the desktop app 40% of the time;
  `element://` deep links stopped working; clicking a desktop notification
  crashed the app; the login "Continue" button fails silently if no browser
  is installed.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/3643 (permalinks broken on desktop)
  - https://github.com/element-hq/element-web/issues/32298 (matrix.to links make desktop blank out and reset)
  - https://github.com/element-hq/element-web/issues/17446 (element:// deep linking stopped working on macOS)
  - https://github.com/element-hq/element-web/issues/21996 (crash when clicking a notification)
  - https://github.com/element-hq/element-web/issues/32020 (login Continue fails silently without a browser)
- **Fabric invariant:** `matrix:` URIs and matrix.to links are parsed into
  typed destinations and handled in-process (navigation, never reload);
  notification activation carries a typed destination (room, event, thread)
  and opens it whether the app was running or launched by the click; links
  Fabric cannot handle open via `NSWorkspace` with errors surfaced; OAuth uses
  `ASWebAuthenticationSession` with visible failure.
- **Regression test:** `open "matrix:r/room:localhost?action=join"` and a
  matrix.to permalink with the app running and not running: the right room
  and event are shown; a simulated notification response for an event in a
  thread opens the thread.

## DESKTOP-11. Runtime and platform dependency failures (private API, OS version support)

- **Severity / frequency:** major when it hits, recurrent. Local.
- **Symptom:** the app stops launching after an auto-update on older macOS
  versions; crashes on Apple silicon in a release; an Electron private-API
  override made macOS 26 progressively unresponsive (clicks hundreds of ms
  late after a day).
- **Evidence:**
  - https://github.com/element-hq/element-desktop/issues/2612 (Electron bug on macOS 26 degrades system over a day)
  - https://github.com/element-hq/element-desktop/issues/1505 (no longer runs on macOS 11 after update)
  - https://github.com/element-hq/element-desktop/issues/1315 (no longer runs on macOS 10.13 and 10.14)
  - https://github.com/element-hq/element-web/issues/18292 (crashes on Apple silicon)
- **Fabric invariant:** no private API, method swizzling or undocumented
  defaults; the minimum macOS version is declared in the bundle and
  `Package.swift`, and APIs newer than it are gated with availability
  checks verified by the compiler.
- **Regression test:** CI builds with `-Xswiftc -warnings-as-errors` for
  availability, and a script scans the binary's imported symbols against a
  denylist of private frameworks.

## DESKTOP-12. Credentials and crypto state split apart by updates, reinstalls, data clearing or device transfer

- **Severity / frequency:** critical, recurrent (2018-2025).
  **ARCHITECTURAL** (where identity lives and how it is bound to the store).
- **Symptom:** every desktop update changed the device's identity key while
  keeping the device id, so other devices refused it and everything became
  undecryptable; after an update the user was logged out and could not log
  back in; device keys changed when browser storage was cleared; after
  moving to a new iPhone the keychain (with the access token) came across but
  the crypto database did not, so verification silently failed; reinstalling
  Element on Windows logged straight back into the old session because the
  OS credential store kept it.
- **Root causes:** the access token and device id stored in one place (OS
  credential store, local storage) and the Olm account in another (IndexedDB,
  app group container); when only one side survived an update, migration,
  data clear or device transfer, the client reused the device id with a new or
  missing Olm account.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/6808 (every desktop update changes the device key)
  - https://github.com/element-hq/element-web/issues/6647 (unable to load session after update)
  - https://github.com/element-hq/element-web/issues/9107 (device keys change if IndexedDB data deleted)
  - https://github.com/element-hq/element-x-ios/issues/1947 (keychain transferred to new phone without crypto DB)
  - https://github.com/element-hq/element-web/issues/32019 (reinstall auto-logs into previous session)
  - https://github.com/element-hq/element-web/issues/6621 (restarting the browser loses local E2E keys)
- **Fabric invariant:** session credentials (access/refresh token, device
  id) and the Olm account are bound: the store records the device id and
  identity key it belongs to, and the keychain item records the store's
  identifier; on launch, if either side is missing or they don't match,
  Fabric never reuses the device id: it discards the orphaned half (logging
  the device out server-side when possible) and starts a fresh login.
  Keychain items are created non-synchronizable and device-only
  (`kSecAttrSynchronizable` false, `...ThisDeviceOnly` accessibility) so
  iCloud Keychain never moves credentials without the store.
- **Regression test:** (1) delete the store directory but keep keychain
  items: Fabric shows login, does not send any request with the old device
  id's token except logout. (2) Delete keychain items but keep the store:
  same. (3) Swap in a store from another account: detected mismatch, no reuse.
  (4) Query created keychain items: none synchronizable.

---

## Cross-references

- Keychain failures at startup: STARTUP-04.
- Agent memory budget: MEM-04.
- IME, dead keys and accessibility: I18N-01..03.
- Composer content model: RENDER-03.
