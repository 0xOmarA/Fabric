# Failure modes: accessibility, internationalisation and text input

Scope: input methods (IME composition for CJK and Hangul, dead keys,
long-press accents, special characters), composer transformations that
interfere with typing, screen-reader access (VoiceOver), keyboard navigation,
visual accessibility (contrast, text size, motion), localisation (string
catalogues, placeholders, runtime loading, fallback), locale-aware dates and
times. Search tokenisation for non-Latin scripts is in search.md (SEARCH-03).

## Overview

The digest matched 2,194 complaint items.

| Repo | Items | Repo | Items |
|---|---|---|---|
| element-web | 596 | element-desktop | 60 |
| element-x-android | 494 | riot-android | 37 |
| element-android | 330 | element-call | 34 |
| element-x-ios | 220 | synapse | 30 |
| element-ios | 169 | MAS 23, rust-sdk 22 | |
| matrix-react-sdk | 137 | element-meta 14, js-sdk 14, ios-sdk 6, hydrogen 5 | |

By year: 2015=5, 2016=13, 2017=82, 2018=71, 2019=156, 2020=134, 2021=134,
2022=367, 2023=310, 2024=274, 2025=281, 2026=367.

(The `translation|locale` patterns match many translation-sync PRs and
feature requests; the analysis keeps defects.)

How it evolved:

- 2015-2018: keyboard tab order broken in the chat view (element-web#48);
  CJK final words not sent on Enter (#5495); the Slate composer (2018)
  broke "many input methods" at once: flashing characters, dead keys,
  superfluous spaces, accent pickers (#7665 umbrella, #7440, #7191, #7419);
  screen readers announced the time on every message (#5696).
- 2019-2022: each composer rewrite (CIDER 2019, the Rust WYSIWYG editor
  2022) re-broke IMEs (element-web#10646, #10913; element-ios#6983, #7042);
  translations fetched at runtime failed into "Missing translation"
  everywhere (#7847, #9422 with 121 comments, #12591 chronic); Element
  Android notifications stopped entirely for Hebrew users because of broken
  translated placeholders (element-android#4631).
- 2023-2026: Element X added native VoiceOver support and regressed it
  (VoiceOver users could not compose in 2023, could not read conversations
  in 2025: element-x-ios#1488, #4696); broken placeholders still crash
  (element-x-android#7596, 2026); raw i18n keys after an upgrade
  (element-web#32660); keyboard navigation trapped in the new room list
  (element-web#32732).

Two lessons dominate. First, any custom text-editing layer between the user
and the platform input system re-breaks IMEs each time it is rewritten.
Second, custom-drawn UI is invisible to assistive technology unless
accessibility is part of the component contract and tested.

---

## I18N-01. IME composition broken by composer logic (CJK, Hangul, pinyin, dead keys, accent picker)

- **Severity / frequency:** critical for affected users, chronic
  (2017-2025). **ARCHITECTURAL** (composer model; see DESKTOP-06).
- **Symptom:** the last CJK word is not sent when Enter commits the
  composition; Korean's last syllable dropped; Japanese candidate selection
  corrupts input; choosing Latin input in a Chinese IME on macOS removes
  previous compositions; the edit composer swallows pinyin; a newline is
  inserted during Japanese composition; the first pinyin letter is inserted
  as a literal; the IME flashes and is "very hard to input a character"; dead
  keys and quotes insert extra spaces or nothing; long-press accent picker
  inserts both the plain and accented character; iOS rich-text editor broke
  Japanese, Chinese and Korean entirely; iOS 17 froze with Dvorak.
- **Root causes:** the composer handled keydown/Enter itself and acted (send,
  autocomplete, re-render the document, apply Markdown) while text was still
  marked (uncommitted); composition events processed asynchronously so a new
  composition began before the previous commit finished
  (matrix-react-sdk#4339); the editor model re-rendered the DOM under the IME
  on each change (element-web#7535).
- **Affected:** Element Web/Desktop 2017-2025 (Slate, CIDER, RTE), Element
  iOS RTE 2022, Element Android 2022, Element iOS 2023.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/5495 (last CJK word not sent on Enter)
  - https://github.com/element-hq/element-web/issues/12181 (last Korean syllable not sent)
  - https://github.com/element-hq/element-web/issues/7665 (composer doesn't work with many input methods; umbrella)
  - https://github.com/element-hq/element-web/issues/10646 (new composer incompatible with Japanese IME)
  - https://github.com/element-hq/element-web/issues/10913 (choosing Latin in Chinese IME on macOS removes compositions)
  - https://github.com/element-hq/element-web/issues/9740 (edit composer swallows pinyin)
  - https://github.com/element-hq/element-web/issues/22526 (newline inserted during Japanese IME input)
  - https://github.com/element-hq/element-web/issues/32057 (first pinyin letter inserted literally)
  - https://github.com/element-hq/element-web/issues/7535 (IME flashes; composer refreshing under it)
  - https://github.com/element-hq/element-web/issues/7440 (dead key modifiers don't work)
  - https://github.com/element-hq/element-web/issues/7419 (macOS accent picker inserts unaccented char too)
  - https://github.com/matrix-org/matrix-react-sdk/pull/4339 (Hangul fix: async compositionend handling)
  - https://github.com/element-hq/element-ios/issues/6983 (iOS RTE: CJK input broken)
  - https://github.com/element-hq/element-ios/issues/7686 (iOS 17 freeze with Dvorak)
- **Fabric invariant:** while `hasMarkedText()` is true, Return inserts or
  commits per the input method (never sends), and no Fabric logic modifies
  the text storage (no autocomplete insertion, emoji replacement, Markdown
  shortcut, pill conversion, draft restore); all composer reactions run after
  `unmarkText`/`insertText` commit, synchronously with respect to input
  events; dead keys and the accent picker go through NSTextInputClient
  unmodified.
- **Regression test:** drive the composer as an `NSTextInputClient`:
  Japanese (`setMarkedText("にほんご")`, Return to commit, Return to send),
  Korean jamo sequences ending with Return, pinyin with candidate selection,
  dead-key `´` + `e`, accent picker replacement range; assert the sent body
  (nio receives) equals the committed text exactly and nothing was sent
  during composition.

## I18N-02. Custom-rendered timeline and controls invisible or noisy to screen readers

- **Severity / frequency:** critical for affected users, recurrent
  (2016-2025). **ARCHITECTURAL** when the UI is custom-drawn (as Fabric's
  performance design proposes for the timeline).
- **Symptom:** VoiceOver users could not read conversations at all in
  Element X iOS 2025 (only header and composer buttons reachable); could not
  compose a message (2023); read receipts read as "unlabeled image"; message
  context menus unreachable; message actions only exposed on mouse hover;
  the current time announced every time a message arrives; read-receipt
  avatars reading out Matrix IDs throughout the message flow; call buttons
  and voice message play buttons missing labels.
- **Root causes:** custom views without accessibility elements; actions
  revealed only by hover or long-press without accessibility actions;
  decorative or live elements not hidden from assistive technology;
  regressions from refactors with no accessibility tests.
- **Evidence:**
  - https://github.com/element-hq/element-x-ios/issues/4696 (2025: VoiceOver users can't read conversations)
  - https://github.com/element-hq/element-x-ios/issues/1488 (VoiceOver users cannot compose a message)
  - https://github.com/element-hq/element-x-ios/issues/1139 (read receipts not accessible with VoiceOver)
  - https://github.com/element-hq/element-ios/issues/6456 (message context menu inaccessible to VoiceOver)
  - https://github.com/element-hq/element-web/issues/11082 (message actions only exposed on hover)
  - https://github.com/element-hq/element-web/issues/5696 (time announced on every new message)
  - https://github.com/element-hq/element-web/issues/2716 (read receipts noisy for screen readers)
  - https://github.com/element-hq/element-web/issues/18358 (1:1 call buttons missing labels)
  - https://github.com/element-hq/element-android/issues/8633 (voice message play button unreachable)
  - https://github.com/element-hq/element-web/issues/24920 (button label not read by screen readers)
- **Fabric invariant:** every timeline row exposes an accessibility element
  (role, label combining sender display name, plain-text body projection from
  RENDER-06 and time, value for edits/state) with custom actions for reply,
  react, edit, thread, copy, view source; read receipts and decorative
  avatars are summarised into one label ("read by Alice and 2 others") or
  hidden; new messages in the focused room are announced at most once each
  and rate-limited; timestamps are not live regions; every control has a
  label (enforced by a test that walks the accessibility tree).
- **Regression test:** an in-process accessibility audit walks
  `NSAccessibility` children of the main window with a seeded room: every
  interactive element has a non-empty label and role; each message row has
  the expected label and at least the reply/react actions; performing the
  reply action opens the reply composer. Flood 100 messages: announcement
  count within the rate limit.

## I18N-03. Keyboard navigation traps and regressions

- **Severity / frequency:** major, chronic (2015-2026). Local per screen;
  architectural rule (use the platform key-view loop).
- **Symptom:** tab order broken in the chat view (2015); autocomplete traps
  Tab and needs two Down presses (chronic); the room list can't be focused
  by keyboard after a redesign; in 2026 Tab navigation is trapped in the new
  room list; server selection in the room directory not keyboard accessible;
  the room/space list can't be reached by shortcut.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/48 (2015: tab ordering broken around chat view)
  - https://github.com/element-hq/element-web/issues/11071 (autocomplete traps Tab; chronic)
  - https://github.com/element-hq/element-web/issues/10902 (timeline cannot be reached by keyboard users)
  - https://github.com/element-hq/element-web/issues/21436 (room list less keyboard-accessible after change)
  - https://github.com/element-hq/element-web/issues/32732 (2026: keyboard trapped in new room list)
  - https://github.com/element-hq/element-web/issues/22674 (room/space list not reachable via shortcut)
- **Fabric invariant:** every pane is reachable with Tab/Shift-Tab via the
  AppKit key-view loop and with documented menu shortcuts; lists support
  arrow navigation and type-select; autocomplete popups take arrows and
  Return/Tab without stealing focus permanently; Escape always returns focus
  to the previous owner (DESKTOP-05).
- **Regression test:** UI harness tabs through the main window from the
  composer and asserts the first-responder sequence visits room list, timeline,
  composer and side panel and returns to the start; autocomplete: type "@a",
  Down, Tab inserts the first candidate.

## I18N-04. Localised strings that crash or break features (including notifications)

- **Severity / frequency:** critical, recurrent (2017-2026). **ARCHITECTURAL**
  (build-time validation and runtime fallback).
- **Symptom:** with the app language set to Hebrew, Element Android posted
  no notifications at all: the translated summary string had extra and
  RTL-reversed placeholders, so creating the notification threw; Element X
  Android crashes on a poll in Simplified Chinese (UnknownFormatConversion);
  iOS showed the raw key `MSG_FROM_USER_IN_ROOM_TITLE` as the notification
  title in Japanese; Portuguese strings rendered raw placeholders; Esperanto
  showed `%(fullYear)s`; Catalan word order broke membership summaries; SAS
  emoji name updates broke.
- **Root causes:** translations accepted from the translation platform
  without validating placeholders against the source; RTL editing reversing
  placeholder tokens; runtime formatting that throws on mismatch; no fallback
  to the base language; notification construction depending on a
  successfully formatted localised string.
- **Evidence:**
  - https://github.com/element-hq/element-android/issues/4631 (no notifications in Hebrew: broken placeholders crash)
  - https://github.com/element-hq/element-x-android/issues/7596 (2026: crash on poll in Simplified Chinese)
  - https://github.com/element-hq/element-ios/issues/3908 (raw key as notification title in Japanese)
  - https://github.com/element-hq/element-web/issues/35061 (Portuguese: broken placeholders rendered raw)
  - https://github.com/element-hq/element-web/issues/5667 (Esperanto: unformatted %(fullYear)s)
  - https://github.com/element-hq/element-web/issues/17597 (Catalan translations wrongly ordered)
  - https://github.com/element-hq/element-android/issues/3882 (missing argument in a translated string)
  - https://github.com/element-hq/element-android/issues/8525 (SAS string update broken)
  - https://github.com/element-hq/element-web/issues/18314 (user text containing a placeholder loops the formatter)
- **Fabric invariant:** every localised format string is checked in a test
  against the base string for identical placeholder count, order-independent
  positional specifiers and types; formatting never throws (on mismatch it
  logs a fault and uses the base language string); notification title and
  body construction has a non-localised fallback so a localisation defect can
  never suppress a notification; user content is passed only as arguments,
  never as format.
- **Regression test:** iterate all shipped locales and all keys, format with
  typed sample arguments, assert no failure and no unreplaced placeholder;
  for each locale, build notifications for message, mention, invite, call
  and DM through the protocol test double and assert title/body non-empty.

## I18N-05. Translations loaded at runtime fail, showing raw keys or "Missing translation"

- **Severity / frequency:** major, chronic (2017-2026). **ARCHITECTURAL**
  (resource loading).
- **Symptom:** "Missing translation" for every string until reload,
  especially the first launch of the day; the language could not be set;
  raw i18n labels after upgrading; tray menu stays English because the
  translation JSON can't be found; the desktop app can't start because
  `en-us.json` is missing; macOS menu names untranslated; language resets
  to English after restart.
- **Root causes:** translation files fetched asynchronously at runtime
  (network, cache, service worker, packaging paths) with UI rendered before
  they load; missing fallback chain; locale codes mismatched (`en_EN`,
  `en-us`); language preference stored in a place not read at launch.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/9422 (missing translations; unable to set language; 121 comments)
  - https://github.com/element-hq/element-web/issues/7847 ("Missing translation" everywhere until reload)
  - https://github.com/element-hq/element-web/issues/12591 (i18n can still go wrong; chronic)
  - https://github.com/element-hq/element-web/issues/32660 (2026: raw i18n labels after upgrade)
  - https://github.com/element-hq/element-web/issues/32123 (could not fetch translation json for 'de')
  - https://github.com/element-hq/element-web/issues/19153 (missing en-us.json; app cannot start)
  - https://github.com/element-hq/element-desktop/issues/1526 (menu names missing translation on Mac)
  - https://github.com/element-hq/element-web/issues/22399 (language resets to English after restart)
  - https://github.com/element-hq/element-call/issues/677 (Intl.Locale constructor missing; crash)
- **Fabric invariant:** localised resources are compiled into the app and
  agent bundles and loaded synchronously by the system (`Bundle`
  localisation with a development region); the fallback chain is the user's
  preferred languages then the base language; an unknown locale can never
  prevent launch; the in-app language override (if offered) uses
  `AppleLanguages` for both processes.
- **Regression test:** launch the app and agent with `-AppleLanguages`
  set to each shipped language and to an unsupported `xx-YY`: no raw keys in
  a UI string snapshot of the main window and menus; the agent posts a
  localised test notification.

## I18N-06. Composer transformations corrupt what the user typed

- **Severity / frequency:** minor to major, recurrent (2017-2025). Local.
- **Symptom:** auto-replacing `:P` doesn't happen on Enter (sent as `:P`);
  "regexp is fair" becomes "rege😝air"; waiting 200 ms after ":D" changes the
  suggestion; Tab-completing a name inserts "false"; macOS text replacements
  fire mid-word.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/4872 (emoji auto-replace doesn't work with Enter)
  - https://github.com/element-hq/element-web/issues/19472 (auto-replace fires mid-word)
  - https://github.com/element-hq/element-web/issues/6232 (suggestions change with timing)
  - https://github.com/element-hq/element-web/issues/21307 (Tab completion inserts "false")
  - https://github.com/element-hq/element-web/issues/11575 (macOS text replacements mid-word)
- **Fabric invariant:** composer transformations are deterministic (no
  timing dependence), word-boundary anchored, visible before send, undoable
  with ⌘Z as a single step, and disabled during composition (I18N-01).
- **Regression test:** type each emoticon followed by space, Return and
  punctuation; type it inside words; assert final text and undo behaviour.

## I18N-07. Locale-unaware dates, times and time zones

- **Severity / frequency:** minor to major, recurrent (2015-2026). Local
  with a rule.
- **Symptom:** time zones don't update until the page is refreshed (2015);
  AM/PM shown despite a 24-hour locale; 12/24-hour detection wrong; "AM" shown
  in the afternoon; device list dates not localised; exports ignore 24-hour
  format; email notification times without time zone; logs in local time
  instead of UTC.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/44 (2015: time zones don't update in real time)
  - https://github.com/element-hq/element-android/issues/2300 (AM/PM shown despite 24-hour locale)
  - https://github.com/element-hq/element-android/issues/1998 (12-hour time not detected correctly)
  - https://github.com/element-hq/element-web/issues/4043 (12h time shows AM in the PM)
  - https://github.com/element-hq/element-web/issues/24529 (device list uses non-locale date formatting)
  - https://github.com/element-hq/element-web/issues/23838 (export ignores 24-hour format)
  - https://github.com/element-hq/element-web/issues/4540 (email notification time zones unclear)
  - https://github.com/element-hq/element-web/issues/11854 (logs should be in UTC)
- **Fabric invariant:** every displayed date and time uses `Date.FormatStyle`
  (or `DateFormatter` templates) with `Locale.autoupdatingCurrent`,
  `TimeZone.autoupdatingCurrent` and the user's calendar and hour-cycle
  preferences; views refresh on `NSSystemTimeZoneDidChange`,
  `NSCurrentLocaleDidChange` and day rollover; timestamps are stored as UTC
  milliseconds; logs rely on unified logging timestamps.
- **Regression test:** render day dividers and timestamps under locales
  en_US, en_GB, de_DE, ja_JP, ar_SA and hour-cycle overrides; change the
  time zone in-process and post the notification: displayed times update.

## I18N-08. Visual accessibility: contrast, colour-only cues, text size, motion

- **Severity / frequency:** major, recurrent (2020-2025). Local with rules.
- **Symptom:** links distinguished by colour only at 1.7:1 contrast;
  settings text contrast inaccessible; room list too low contrast in dark
  mode; system font scaling ignored; large font made first login impossible
  (buttons pushed off screen, no scroll); animations not reduced for users
  who opt out; nickname colours too bright in dark theme.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/24932 (links marked by colour only, 1.7:1)
  - https://github.com/element-hq/element-web/issues/25790 (settings text contrast not accessible)
  - https://github.com/element-hq/element-web/issues/14481 (room list too little contrast in dark mode)
  - https://github.com/element-hq/element-android/issues/5687 (system font scaling not respected)
  - https://github.com/element-hq/element-x-ios/issues/4116 (large font made first login impossible)
  - https://github.com/element-hq/element-web/issues/25475 (respect prefers-reduced-motion)
  - https://github.com/element-hq/element-meta/issues/2046 (name colours too bright in dark theme)
- **Fabric invariant:** text colours meet WCAG AA (4.5:1 normal text, 3:1
  large) in light, dark and Increase Contrast modes, checked by a test over
  the colour palette; links are underlined or otherwise marked without
  colour; Reduce Motion, Reduce Transparency and Increase Contrast are
  honoured; text size follows a user setting with layouts that scroll rather
  than clip.
- **Regression test:** a palette test computes contrast ratios for every
  foreground/background pair in each appearance; render login and main
  windows at the largest text size in a 1,024 x 640 window and assert all
  controls are reachable (scrollable) and none are clipped.

## I18N-09. Locale-sensitive string operations applied to protocol data (the Turkish I problem)

- **Severity / frequency:** critical for affected users, recurrent
  (2016-2019 evidence; the class is timeless). **ARCHITECTURAL** (string
  handling rule for identifiers).
- **Symptom:** with the device language set to Turkish, Riot Android could
  not log in ("invalid username/password", while web worked; switching the
  phone to English fixed it); in Turkish the app failed to send a photo; the
  desktop app's device name became "Riot Desktop on function toUpperCase()
  { [native code] }inux".
- **Root causes:** case conversion of identifiers (user ids, login types,
  MIME types, file extensions, HTTP header values) using the current locale,
  where Turkish maps `i` to `İ` and `I` to `ı`, so `"login".uppercased()` or
  `"IMAGE".lowercased()` produce different strings; careless string building
  in identifiers.
- **Evidence:**
  - https://github.com/element-hq/riot-android/issues/1148 (cannot log in with device language Turkish)
  - https://github.com/element-hq/riot-android/issues/3123 (cannot send photo with Turkish app language)
  - https://github.com/element-hq/element-web/issues/2701 (device name built from a function reference)
  - https://github.com/element-hq/riot-android/issues/1300 (crash opening rooms depending on app language)
- **Fabric invariant:** protocol identifiers and machine strings are typed
  values (`UserID`, `RoomID`, `EventType`, MIME type) compared byte-exactly;
  where case-insensitive matching is required (MIME types, header names,
  login type strings), an explicit ASCII-only fold is used (Swift's
  `lowercased()` is locale-independent but not ASCII-only, e.g. `İ` becomes
  `i̇`); `localizedLowercase`/`localizedUppercase`, `Locale.current`
  formatting and `NumberFormatter` never touch anything sent on the wire;
  numbers in URLs and JSON are formatted with the POSIX locale.
- **Regression test:** run the full interop suite (login, send image,
  upload, thumbnail request, verification) with the process locale set to
  `tr_TR`, `ar_EG` (Arabic-Indic digits) and `fa_IR`; the proxy asserts
  request paths, query parameters and JSON bodies are byte-identical to an
  `en_US_POSIX` run.

## I18N-10. Font coverage and text expansion break layouts and legibility

- **Severity / frequency:** minor to critical, recurrent (2017-2025). Local,
  with a rule (system fonts, flexible layout).
- **Symptom:** the redesign's custom font had Latin glyphs only, so Cyrillic
  fell back inconsistently; Japanese text fell back to an arbitrary
  installed font; numbers appeared as squares with a custom font
  configuration; on one Linux system no text was displayed at all because
  fonts failed to load; French and German strings overflow buttons and
  dialogs.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/7949 (custom font limited to Latin)
  - https://github.com/element-hq/element-web/issues/12914 (non-standard font chosen for Japanese)
  - https://github.com/element-hq/element-web/issues/16293 (numbers rendered as squares)
  - https://github.com/element-hq/element-web/issues/32013 (fonts fail to load: all text missing)
  - https://github.com/element-hq/element-web/issues/4804 (login button text overflows in some locales)
  - https://github.com/element-hq/element-web/issues/5767 (longer languages break the "Sign in with" box)
  - https://github.com/element-hq/element-web/issues/19511 (German "Copy" button overflows)
- **Fabric invariant:** Fabric uses system fonts (SF and system cascade
  lists) so every script gets the platform's fallback; no bundled
  display font is required to render text; layouts use Auto Layout or
  intrinsic sizing with wrapping, never fixed-width text containers;
  pseudo-localisation (+40% length) is part of UI tests.
- **Regression test:** run UI snapshot tests with a pseudo-localised
  string table (expanded and accented) and with German and Finnish: no
  truncated button titles (assert `intrinsicContentSize` fits), no clipped
  dialogs; render a corpus of Cyrillic, CJK, Arabic, Devanagari and Thai
  text and assert no `.notdef` glyphs (CTFont glyph lookup).

---

## Cross-references

- Custom editor models vs native text input: DESKTOP-06.
- Focus management: DESKTOP-05.
- Bidi display: RENDER-09.
- Search over CJK/Cyrillic/diacritics: SEARCH-03.
