# Failure modes: rendering and formatting (text, HTML, Markdown, emoji, mentions, bidi)

Scope: turning event content into displayed text and back (composer to
`body`/`formatted_body`), HTML sanitising, Markdown, reply fallbacks, pills
and mentions, emoji, code blocks, bidirectional text, and the separate
render paths for timeline, notifications, room-list previews, search and
export. Composer input mechanics (IME, autocorrect, focus) are in
accessibility-i18n-input.md and desktop-native-integration-ui-ux.md.

## Overview

The digest matched 4,687 complaint items.

| Repo | Items | Repo | Items |
|---|---|---|---|
| element-web | 1653 | element-ios | 183 |
| element-x-android | 645 | element-x-ios | 165 |
| element-android | 616 | riot-android | 110 |
| synapse | 571 | matrix-rust-sdk | 108 |
| matrix-react-sdk | 319 | MAS 60, js-sdk 55, element-call 52 | |
| | | hydrogen-web 41, element-meta 37, element-desktop 34 | |

By year: 2015=10, 2016=120, 2017=251, 2018=186, 2019=342, 2020=453,
2021=446, 2022=620, 2023=584, 2024=622, 2025=629, 2026=424.

(The digest's `html` and `font` patterns pull in many unrelated items, e.g.
Synapse HTML email templates and flaky test names; the analysis below uses
targeted searches.)

How it evolved:

- 2015-2018: Riot introduced Markdown in the composer and immediately hit
  "Markdown kicks in when I didn't mean it" (element-meta#1189, opened 2015,
  still open), links with underscores turned into italics (element-web#4674),
  backslashes inserted on quote (#7324), and a dialect debate (CommonMark vs
  GFM, element-meta#330). Reply fallbacks (`<mx-reply>`) shipped and created
  a decade of nesting and leaking bugs.
- 2019-2022: new composers (CIDER, then the Rust WYSIWYG RTE) and new clients
  (RiotX/Element Android) each re-implemented Markdown and HTML conversion,
  producing divergent output (element-android#2088, #1506) and crashes on
  specific emoji with Android text APIs (element-android#4691 and a dozen
  follow-ups in December 2021).
- 2023-2026: Element X added more render paths (timeline, notifications,
  room-list previews, pills in the RTE) and the same classes returned: push
  notifications leaking Markdown and HTML (element-x-ios#1679), reply
  fallbacks shown in previews (element-x-android#6673), pills turning into
  file icons (element-x-ios#3369), RTL alignment breaking (element-x-ios#4788),
  and crashes on malformed or unusual content (element-x-android#6163,
  element-x-ios#6191).

Recurring themes: event content is trusted and rendering is not total
(poison events); user content is processed by template or regex engines that
re-scan it; multiple independent conversion pipelines; and the sender's
Markdown semantics are not the receiver's.

---

## RENDER-01. Poison events: one malformed or unusual event crashes the room or the whole app

- **Severity / frequency:** critical, recurrent (2016-2026). **ARCHITECTURAL**
  (total decoding and per-item fault isolation).
- **Symptom:** opening a room crashes the app every time ("crash loop"), or
  the app crashes on launch because the event is in a preloaded room; the
  user cannot even reach settings to report it. Triggers seen in the wild:
  an attachment `size` given as a string; an image width of 100,000; a missing
  image height; an empty status emoji; a message tile without `body`; custom
  emoji with empty alt text; a specific emoji (trans flag, face exhaling,
  face vomiting) on certain OS versions; an emoji inside a code block or in
  "view source"; an emoji in an `m.notice`; HTML that crashed the iOS
  formatter; a room directory entry that crashed Linkify.
- **Root causes:** decoders that assume field types and presence; renderers
  that call platform text APIs with invalid ranges or mutate models during
  binding (Epoxy `ImmutableModelException`, PrecomputedText span errors);
  a single render failure propagating to the whole list or process.
- **Affected:** Element Android 2021-2023, Element X Android 2023-2026,
  Element iOS 2018-2023, Element X iOS 2026, hydrogen 2021, Riot Web 2016.
- **Evidence:**
  - https://github.com/element-hq/element-ios/issues/7406 (crash loop: attachment size as string)
  - https://github.com/element-hq/element-x-android/issues/6163 (crash on malformed image, flagged as security)
  - https://github.com/element-hq/element-android/issues/8609 (crash: image without height)
  - https://github.com/element-hq/element-x-ios/issues/6191 (2026: crash when status emoji empty or multi-character)
  - https://github.com/element-hq/hydrogen-web/issues/352 (tile crashes on missing body)
  - https://github.com/element-hq/element-x-android/issues/955 (crash: alternateText can't be empty)
  - https://github.com/element-hq/element-android/issues/4691 (trans flag emoji crashes room)
  - https://github.com/element-hq/element-android/issues/4769 (emoji crashes below Android 9)
  - https://github.com/element-hq/element-android/issues/4743 (emoji in notices crash Android 12+)
  - https://github.com/element-hq/element-android/issues/4794 (emoji in code block crashes)
  - https://github.com/element-hq/element-android/issues/4796 (crash viewing source containing emoji)
  - https://github.com/element-hq/element-android/issues/4845 (one emoji crashes on Android 7.1.2)
  - https://github.com/element-hq/element-ios/issues/2080 (crash in renderHTMLString)
  - https://github.com/element-hq/element-web/issues/2357 (2016: room directory crashes in Linkify)
- **Fabric invariant:** decoding any event into the typed model is total:
  every field has a validated type or becomes "invalid/unknown", and the
  event is kept as raw JSON plus a typed view. Rendering is per-row and
  cannot take down other rows or the process: a row whose content fails
  validation renders an "unsupported or invalid event" tile with "view
  source". All text-layout calls use ranges derived from the same string
  instance, by grapheme clusters. Fuzzing is part of CI.
- **Regression test:** a fuzz corpus (10,000 events mutated from real
  shapes: wrong types, missing fields, huge numbers, empty strings, invalid
  UTF-16 surrogates, deep HTML nesting, 1 MB bodies, every emoji sequence in
  Unicode 16) is sent by nio into one room; Fabric opens it and scrolls end
  to end: no crash, every event renders a tile, frame budget held. A
  standalone fuzz target runs decode+layout on random inputs in CI.

## RENDER-02. User content fed into template, regex or Markdown engines that re-scan it (hangs, lost text)

- **Severity / frequency:** critical (DoS/data loss), recurrent (2018-2025).
  **ARCHITECTURAL** (string handling rules).
- **Symptom:** the client freezes and leaks memory on a message containing
  `%(message)s`; a message like `[Anything]:[Anything]` is sent with an empty
  body (the text silently vanishes, even in the encrypted payload); inline
  text like `<client>` replaced with `<!-- raw HTML omitted -->`; two
  permalinks in one message mangled because `$` started LaTeX; a specific
  `$$` sequence crashes Element Android; "regexp is fair" auto-replaced into
  "rege😝air".
- **Root causes:** the room preview's i18n substitution ran a replace loop
  over a string that already contained user text, so a placeholder in the
  message re-triggered substitution forever (element-web#18314); the Markdown
  engine treated the text as a link reference definition and produced no
  output, and the client sent the empty result (element-web#7013); cmark
  stripping unknown inline HTML (element-ios#4239); math delimiters
  interpreted greedily (element-web#15846, element-android#6640); emoji
  shortcode replacement not anchored at word boundaries (element-web#19472).
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/18314 (freeze and leak: preview template loops on %(message)s)
  - https://github.com/element-hq/element-web/issues/7013 ([a]:[b] produces an empty message body)
  - https://github.com/element-hq/element-ios/issues/4239 (cmark replaces inline tags with "raw HTML omitted")
  - https://github.com/element-hq/element-web/issues/15846 (LaTeX $ parsing mangles messages)
  - https://github.com/element-hq/element-android/issues/6640 (crash on double dollar with Markdown)
  - https://github.com/element-hq/element-web/issues/19472 ("regexp is fair" becomes "rege😝air")
- **Fabric invariant:** localisation formatting is single-pass and
  positional (substituted arguments are never re-scanned); no regex with
  backtracking runs on unbounded user text (use linear-time scanners or
  bounded input); the composer's Markdown conversion never produces an empty
  or shorter visible text than the input without the user seeing it in a
  preview, and falls back to sending the literal text; auto-replacements fire
  only at word boundaries and are undoable.
- **Regression test:** a corpus including `%(message)s`, `%@`, `{0}`,
  `[a]:[b]`, `<client>`, `$5 and $10`, `$$x$$`, 100 KB of `((((`, and
  shortcodes inside words: each sends a non-empty body equal to the visible
  composer text (verified by nio), renders within a time budget, and the room
  list preview shows it literally.

## RENDER-03. Markdown dialect and activation surprises; sender and receiver render differently

- **Severity / frequency:** major, chronic (2015-2025). **ARCHITECTURAL**
  (content contract between composer and renderer).
- **Symptom:** Markdown "kicks in" unexpectedly; URLs with underscores
  become italic; `-` or `+` alone becomes a list; ASCII art becomes a quote;
  pasting a link creates `[](url)`; quoting adds backslashes; disabling
  Markdown in Element Web sent `formatted_body` without HTML so mobile users
  still saw Markdown formatting; turning Markdown off broke pills; the same
  message looks different on each client; formatted HTML messages were
  re-interpreted as Markdown by Android.
- **Root causes:** each client chose its own Markdown engine and options;
  the receiving client sometimes re-parsed `body` as Markdown; the composer
  produced HTML/plain pairs inconsistently (e.g. HTML-escaped text in
  `formatted_body` without markup); URLs, mxids and code not protected from
  Markdown; paste handlers transforming content.
- **Evidence:**
  - https://github.com/element-hq/element-meta/issues/1189 (2015: warn when Markdown will kick in; still open)
  - https://github.com/element-hq/element-meta/issues/330 (GFM vs CommonMark: the general Markdown bug)
  - https://github.com/element-hq/element-web/issues/4674 (links with underscores interpreted as Markdown)
  - https://github.com/element-hq/element-web/issues/20724 (ASCII anger becomes a quote)
  - https://github.com/element-hq/element-web/issues/22198 (Markdown off sends formatted_body without HTML)
  - https://github.com/element-hq/element-web/issues/22422 (turning Markdown off breaks pills)
  - https://github.com/element-hq/element-web/issues/22117 (pasting a link creates blank Markdown link)
  - https://github.com/element-hq/element-web/issues/7324 (quoting a code block adds backslashes)
  - https://github.com/element-hq/element-web/issues/5149 (Markdown should be consistent on all clients)
  - https://github.com/element-hq/element-android/issues/2088 (different text depending on client)
  - https://github.com/element-hq/element-android/issues/350 (HTML messages rendered as Markdown)
  - https://github.com/element-hq/element-web/issues/28602 (`<br />` injected as readable text)
- **Fabric invariant:** the receiving side never interprets `body` as
  Markdown: it renders `formatted_body` (sanitised HTML) when present, else
  `body` as plain text with linkification only. The composer is a rich-text
  editor whose model is the attributed string; Markdown syntax is an input
  shortcut applied visibly while typing (so the user sees what will be sent),
  not a hidden conversion at send. URLs, mxids and code spans are opaque to
  formatting. The sent pair is generated from one model: plain projection for
  `body`, HTML subset for `formatted_body`, and plain messages carry no
  `formatted_body`.
- **Regression test:** golden corpus of composer inputs (typed text with
  underscores in URLs, lone `-`, `>` art, code, pasted links, mentions)
  compared against expected event content; a second corpus of
  `formatted_body` HTML sent by nio renders to expected attributed strings;
  a plain-text event with Markdown syntax renders literally.

## RENDER-04. Editing loses the original formatting; historical edits rendered incrementally

- **Severity / frequency:** major, chronic (2020-2025). **ARCHITECTURAL**
  (edit model and source preservation).
- **Symptom:** the edit composer doesn't show the original Markdown and
  mangles lists; formatting is lost after editing a Markdown message or a
  reply; line breaks forgotten; the user can't edit the Markdown source;
  Element X briefly shows the original text of edited messages and raw mxids
  before animating to the final form.
- **Root causes:** the edit composer reconstructed source from rendered HTML
  (lossy); original source not stored; edits applied after first render.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/13474 (edit composer loses original Markdown, mangles lists)
  - https://github.com/element-hq/element-android/issues/8602 (formatting lost after editing)
  - https://github.com/element-hq/element-android/issues/9017 (2025: Markdown formatting lost when editing)
  - https://github.com/element-hq/element-android/issues/1939 (editing forgets line breaks and Markdown)
  - https://github.com/element-hq/element-android/issues/8665 (can't edit Markdown source)
  - https://github.com/element-hq/element-x-ios/issues/1895 (bubbles render then animate into edited form)
- **Fabric invariant:** editing loads the message into the same rich-text
  model it was created from: for Fabric's own messages the composer model is
  stored locally with the event; for others, HTML is parsed into the
  attributed model losslessly for the supported subset. The timeline applies
  the latest edit before first display (edits are aggregated in the store),
  and live edits update in place.
- **Regression test:** send lists, code, quotes, links and mentions; edit
  each by changing one character: the resulting `m.new_content` differs from
  the original only in that character (structure preserved). Open a room
  where nio edited 100 messages earlier: first frame shows edited content.

## RENDER-05. Reply fallbacks leaking into timeline, notifications, previews and edits

- **Severity / frequency:** major, chronic (2018-2026). Local per surface,
  but needs one stripping rule. (Spec v1.13 removed reply fallbacks.)
- **Symptom:** nested `<mx-reply>` text shown as if the replier wrote it;
  notifications show the quoted fallback instead of the reply; edits include
  the fallback; room-list previews show "In reply to"; push notifications
  include fallbacks; replying to a reply nests quotes.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/14081 (nested mx-reply rendered as the sender's text)
  - https://github.com/element-hq/element-web/issues/17859 (notifications contain reply fallback)
  - https://github.com/element-hq/element-android/issues/971 (reply fallback included in edit m.new_content)
  - https://github.com/element-hq/element-web/issues/30300 (reply fallback not removed from edited message)
  - https://github.com/element-hq/element-x-android/issues/6673 (room list shows legacy "in reply to" text)
  - https://github.com/element-hq/element-x-ios/issues/1620 (push notifications shouldn't include fallbacks)
  - https://github.com/matrix-org/matrix-rust-sdk/issues/1580 (replying to a reply nests the original)
- **Fabric invariant:** Fabric never sends reply fallbacks. On receive, the
  content pipeline strips `<mx-reply>` from `formatted_body` and the leading
  `> ` fallback block from `body` (when `m.relates_to.m.in_reply_to` is
  present) once, before any surface (timeline, notification, preview,
  search index, export) sees the text.
- **Regression test:** nio sends legacy replies (with fallbacks, nested
  three deep), edits of replies with fallbacks in `m.new_content`; assert
  timeline text, posted notification body, room-list preview and search
  index entry contain only the reply text.

## RENDER-06. Divergent render paths for the same content (timeline vs notifications vs previews vs search vs export)

- **Severity / frequency:** major, recurrent (2017-2026). **ARCHITECTURAL**
  (one content pipeline).
- **Symptom:** HTML tags shown in links only on Desktop; push notifications
  leak Markdown and HTML; notifications show mxids instead of names; HTML
  exports missing CSS; search results lose pill highlighting; HTML
  double-unescaped (`&amp;amp;` shows as `&`).
- **Root causes:** each surface implemented its own HTML-to-text or
  HTML-to-view conversion, with different escaping, sanitising and mention
  handling.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/22953 (HTML tags displayed in links on Desktop only)
  - https://github.com/element-hq/element-x-ios/issues/1679 (push notifications leak HTML and Markdown)
  - https://github.com/element-hq/element-web/issues/31438 (message HTML double-unescaped)
  - https://github.com/element-hq/element-web/issues/26761 (HTML exports missing CSS)
  - https://github.com/element-hq/element-web/issues/5007 (pill highlights broken in search results)
  - https://github.com/element-hq/element-x-android/issues/2214 (HTML ended up in reply body)
- **Fabric invariant:** one parser turns `formatted_body` into a typed
  document tree (allowlisted elements per the spec's HTML subset, entities
  decoded once); every surface consumes projections of that tree: attributed
  string (timeline, composer), plain text with names resolved (notifications,
  room-list preview, accessibility label, search index), and a serialiser for
  export. No surface parses HTML itself.
- **Regression test:** for a corpus of events, assert the plain projection
  is identical across notification, preview, accessibility label and search
  index, contains no tags or entities, and resolves mentions to display
  names.

## RENDER-07. HTML subset handling: sanitising, escaping and unsupported elements

- **Severity / frequency:** major, recurrent (2017-2026). Local, with a
  security invariant.
- **Symptom:** characters rendered as HTML tags after a release; HTML
  appearing in plain `body`; headings wrapped in `<p>` given huge padding;
  multi-line code blocks turning the whole message monospace; URLs inside code
  blocks hyperlinked; tables, `<details>` and inline images not rendered
  (bridged custom emoji blank).
- **Evidence:**
  - https://github.com/element-hq/element-android/issues/6445 (characters rendered as HTML tags)
  - https://github.com/element-hq/element-x-ios/issues/2549 (paragraph-wrapped headings get large padding)
  - https://github.com/element-hq/element-android/issues/853 (multi-line code block makes whole message monospace)
  - https://github.com/element-hq/element-web/issues/6251 (URLs inside code blocks hyperlinked)
  - https://github.com/element-hq/element-android/issues/4529 (details/summary not supported)
  - https://github.com/element-hq/element-x-android/issues/1874 (inline image custom emoji rendered blank)
  - https://github.com/matrix-org/matrix-rust-sdk/issues/1430 (plain text reply formatted as HTML)
- **Fabric invariant:** sanitiser is an allowlist matching the spec
  (including `data-mx-*` attributes, `mx-reply` stripping, `img` with mxc
  only, tables, `details`/`summary`, `code`/`pre` with language); unknown
  elements degrade to their text content; block structure normalised (no
  nested paragraph spacing artefacts); linkification never applies inside
  `code`/`pre`; entity decoding happens exactly once; external images are
  never fetched.
- **Regression test:** HTML corpus (every allowed element, disallowed
  elements, nested blocks, `&amp;amp;`, `<script>`, `<img src=https://...>`,
  1,000-deep nesting) against expected document trees and rendered text; no
  network request for non-mxc images.

## RENDER-08. Emoji and grapheme handling: fonts, sizes, ZWJ sequences, truncation

- **Severity / frequency:** minor to major, recurrent (2019-2025). Local on
  macOS for fonts; **architectural** for grapheme-aware string handling.
- **Symptom:** solid squares instead of emoji on Mac Desktop; England,
  Scotland and Wales flags turned into black flags; rainbow, trans and pirate
  flags broken; family/skin-tone sequences not combined in reactions and the
  composer; "🥺 is missing an eye"; big-emoji sizing regressing; emoji cut off;
  iOS app locks up showing the emoji keyboard.
- **Root causes:** custom emoji fonts and emoji regexes that do not match
  current Unicode; splitting strings by code unit or code point (breaking tag
  sequences and ZWJ sequences); reaction keys normalised incorrectly.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/10296 (solid squares instead of emoji on Mac Desktop)
  - https://github.com/element-hq/element-web/issues/22196 (subdivision flags become black flags)
  - https://github.com/element-hq/element-web/issues/28500 (ZWJ flag emoji broken)
  - https://github.com/element-hq/element-web/issues/12336 (emoji not combined in reactions and composer)
  - https://github.com/element-hq/element-web/issues/29746 (emoji rendered missing an eye)
  - https://github.com/element-hq/element-web/issues/26643 (system font used for emoji after regression)
  - https://github.com/element-hq/element-web/issues/26401 (emoji are small again)
  - https://github.com/element-hq/element-ios/issues/6735 (app locks up showing the emoji keyboard)
- **Fabric invariant:** Fabric uses the system emoji font only; all
  user-visible string operations (truncation, previews, cursor movement,
  reaction keys, "emoji-only message" detection, autocomplete) work on
  `Character` (extended grapheme clusters) and Unicode emoji properties;
  reaction keys are compared exactly as sent (no normalisation that breaks
  sequences).
- **Regression test:** a Unicode corpus (all RGI emoji sequences from the
  current Unicode emoji test file, tag sequences, keycaps, skin tones, ZWJ
  families) through: render, truncate at every length, room-list preview,
  reaction send/receive with nio (keys round-trip byte-identical), emoji-only
  detection.

## RENDER-09. Bidirectional text: RTL marks leaking, mixed direction, layout collisions, invisible controls copied

- **Severity / frequency:** major, chronic (2016-2026). **ARCHITECTURAL**
  (string embedding rules in every UI template).
- **Symptom:** an RTL mark in a display name reverses the following text
  ("X joined the room" garbled); mixed RTL/LTR messages display out of order;
  membership summaries confused; read receipts and timestamps overlap RTL
  text; RTL alignment breaks with line breaks, numbers, punctuation or emoji;
  copying text on macOS picks up invisible bidi controls; (see I18N-04 for
  RTL-reversed translation placeholders that stopped all notifications).
- **Root causes:** user-controlled strings concatenated into UI templates
  without directional isolation; paragraph direction fixed to the UI locale
  instead of detected per paragraph; layout that places the timestamp at a
  fixed side.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/1712 (RTL marks in display names affect following text)
  - https://github.com/element-hq/element-web/issues/2922 (mixed RTL/LTR display order wrong)
  - https://github.com/element-hq/element-web/issues/4779 (RTL text confuses membership summaries)
  - https://github.com/element-hq/element-web/issues/28120 (seen indicators overlap RTL text)
  - https://github.com/element-hq/element-x-ios/issues/4788 (RTL alignment breaks with numbers and emoji)
  - https://github.com/element-hq/element-x-android/issues/6974 (RTL messages overlap the timestamp)
  - https://github.com/element-hq/element-x-android/pull/6994 (fix: detect RTL per event and adjust layout)
  - https://github.com/element-hq/element-x-ios/issues/4335 (copy picks up non-printing bidi characters)
- **Fabric invariant:** every user-controlled string inserted into a
  localised template (names, room names, topics, bodies in summaries) is
  wrapped in FSI…PDI isolates; message paragraphs use natural base direction
  detected per paragraph; timestamp/receipt placement mirrors with the
  paragraph's direction; copy returns exactly the source text (no added
  isolates or controls).
- **Regression test:** nio users with names containing RLO, RLM, Arabic
  and Hebrew mixed with digits, sending mixed-direction multi-line messages;
  snapshot tests of membership lines and message layout; copy-to-pasteboard
  equals the original body.

## RENDER-10. Mentions and pills: raw mxids, wrong wire format, broken attachments in the composer

- **Severity / frequency:** major, recurrent (2020-2024). **ARCHITECTURAL**
  for the composer attachment model on macOS.
- **Symptom:** pills show raw mxids and resolve seconds later (or never);
  Android sent mentions as `"Displayname" (https://matrix.to/#/@mxid)` in
  `body`, messy for bridges; iOS sent incorrect mention syntax; Element X
  iOS pills turned into file icons; selecting a mention on macOS crashed
  Element X with "This coder only encodes objects that adopt NSSecureCoding";
  autocomplete inserted the word "false" after pills.
- **Root causes:** profile resolution done per pill over the network instead
  of from the member store; custom attachment views not serialisable when
  AppKit moves attributed strings across XPC (text input services, autofill,
  services menu); body/HTML generation for mentions differing per client.
- **Evidence:**
  - https://github.com/element-hq/element-x-ios/issues/1896 (pills show raw mxids, resolve slowly)
  - https://github.com/element-hq/element-android/issues/1506 (badly formatted mentions in body)
  - https://github.com/element-hq/element-ios/issues/7629 (incorrect syntax for user mentions)
  - https://github.com/element-hq/element-x-ios/issues/3369 (pills in composer turn into file icons)
  - https://github.com/element-hq/element-x-ios/issues/2070 (macOS crash: pill attachment not NSSecureCoding)
  - https://github.com/element-hq/element-web/issues/21307 (Tab-completing a name inserts "false")
  - https://github.com/element-hq/element-web/issues/23733 (missing avatars in pills)
- **Fabric invariant:** composer pills are `NSTextAttachment` subclasses
  that conform to `NSSecureCoding`, carry the mxid/room id, and provide a
  plain-text fallback (display name) for copy and services; outgoing
  mentions populate `m.mentions` and use matrix.to links in HTML with the
  display name as text in `body`; incoming pills resolve names from the local
  member store synchronously when known and update in place without layout
  jumps otherwise.
- **Regression test:** insert pills, copy/paste them into the composer and
  into another app (via pasteboard), invoke the Services menu: no crash;
  sent event has correct `m.mentions` and body (nio verifies); a room with
  200 mentions of known members renders names on first frame.

## RENDER-11. Sender identity display: impersonation, disambiguation, historical vs current profiles

- **Severity / frequency:** major (security for impersonation), chronic
  (2015-2026). **ARCHITECTURAL** (identity rendering rules in the model).
- **Symptom:** a user named "Mаrk" (Cyrillic а) or "Mark" plus a zero-width
  space is shown exactly like the real Mark with no disambiguation; in
  Element X two "Alice"s are indistinguishable without opening the member
  list; disambiguation stops working in the member list after a regression; a
  user who changed name shows the new name and avatar on old messages, making
  conversations confusing; search results show user ids instead of names;
  self-joins rendered as raw mxids; events lose their sender profile after
  the other member leaves a DM; a display name changed to look like a pill
  confuses real pills; a display name containing dots is treated as a regex
  when detecting mentions, highlighting messages that never mentioned the
  user.
- **Root causes:** disambiguation comparing raw strings (not skeletons with
  confusables and invisible characters removed); profile lookup only from
  current member state (no historical profile from the event's own state
  context) or only from lazily loaded members; mention detection by building
  a regex from the display name without escaping.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/5826 (display names vulnerable to homoglyph attacks)
  - https://github.com/element-hq/element-web/issues/5827 (whitespace/zero-width tricks defeat disambiguation)
  - https://github.com/element-hq/element-x-ios/issues/1845 (two identical display names indistinguishable)
  - https://github.com/element-hq/element-web/issues/26292 (disambiguation in member list regressed)
  - https://github.com/element-hq/element-web/issues/4677 (old messages show current name and avatar)
  - https://github.com/element-hq/element-web/issues/560 (2015: search shows user ids, not historical names)
  - https://github.com/element-hq/element-web/issues/18321 (self-joins shown as raw mxid)
  - https://github.com/element-hq/element-x-ios/issues/2708 (senders missing profile information in timeline)
  - https://github.com/matrix-org/matrix-rust-sdk/issues/6026 (events lose sender profile after member leaves DM)
  - https://github.com/element-hq/element-web/issues/6179 (display name set to look like a pill confuses pills)
  - https://github.com/element-hq/element-ios/issues/2898 (display name treated as regex for mention detection)
- **Fabric invariant:** the display name shown for a sender is resolved
  from the room state at that event (falling back to current state, then the
  mxid) and is disambiguated against all room members using a confusable
  skeleton (Unicode TR39 style: NFKC, case fold, confusables mapping,
  invisible and bidi controls stripped); disambiguated names show the mxid;
  display names are always rendered as plain text (never parsed as markup or
  pills); mention detection uses intentional mentions (`m.mentions`) and, for
  legacy events, literal, escaped, word-boundary matching.
- **Regression test:** nio users "Mark", "Mаrk" (Cyrillic) and "Mark​"
  join a room: all three render with their mxids; a user renames after
  sending: old messages show the old name; a user named `and...` is not
  highlighted by messages containing "andrew"; a display name of
  `<a href="https://matrix.to/#/@x:localhost">x</a>` renders literally.

## RENDER-12. Line breaks and paragraphs lost or added between composer, wire and display

- **Severity / frequency:** minor to major, recurrent (2018-2026). Local,
  covered by the single-pipeline invariant (RENDER-03/06).
- **Symptom:** emoji rendering destroyed paragraphs (blank lines collapsed);
  two trailing spaces sent a raw `<br/>`; line breaks removed when a whole
  message is a quote; spurious linefeeds after style changes in Element X
  Android; pasted content loses line breaks; no newlines with Markdown
  enabled on Android.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/6523 (emoji rendering destroys paragraphs)
  - https://github.com/element-hq/element-web/issues/7416 (two trailing spaces send raw `<br/>`)
  - https://github.com/element-hq/element-web/issues/18299 (line breaks removed in whole-message quote)
  - https://github.com/element-hq/element-x-android/issues/1078 (spurious linefeeds in rich messages)
  - https://github.com/element-hq/element-x-ios/issues/1418 (pasted content loses line breaks)
  - https://github.com/element-hq/element-android/issues/2096 (no newlines with Markdown enabled)
- **Fabric invariant:** newline semantics are defined once: a newline in
  the composer is a hard line break in both `body` (`\n`) and
  `formatted_body` (`<br>`), a blank line separates paragraphs; the HTML
  renderer maps `<br>`, `<p>` and block elements to paragraph styles without
  adding or removing blank lines; plain `body` renders `\n` as line breaks.
- **Regression test:** golden tests for multi-line text, quotes, lists, code
  blocks, emoji between paragraphs and trailing spaces: event content and
  rendered line structure match expected; nio-sent HTML with `<p>`/`<br>`
  combinations renders the expected number of lines.

---

## Cross-references

- Composer input mechanics (IME, autocorrect, Enter during composition):
  I18N-01 and DESKTOP-06.
- Translation strings containing broken placeholders: I18N-04.
- Media in HTML (`<img>` with mxc) and inline media: MEDIA-07.
