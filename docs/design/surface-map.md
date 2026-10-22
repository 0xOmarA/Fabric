# Fabric surface map

Status: design direction, research stage. Nothing here changes app code on
`develop`. This document lists every surface Fabric shows to a user, gives
each one its counterpart in Messages for macOS 27 (or in the Apple app that
covers that job), and sets out the Matrix tuning. The visual specification
(colours, metrics, materials) and the prototypes are separate documents. This
one fixes structure, placement, wording patterns and behaviour.

## 0. How to read this

Each surface section contains:

- **Fabric today**: what the code and the ES document (docs/architecture/
  40-edge-and-surface.md) define, with the owning files.
- **Apple counterpart**: the Messages surface, or the Apple app that covers the
  job when Messages has nothing comparable.
- **Design**: the layout, as an ASCII sketch, and the behaviour.
- **Matrix tuning**: what Matrix needs beyond Messages, and how it is fitted in
  without breaking the Messages model.
- **Changes to ES/code**: where the design departs from what ES or the code
  prescribes today. These are inputs for the implementation plan and do not
  change ES yet.

Every fact about Messages is tagged with its source:

- **(guide)**: Apple's *Messages User Guide for macOS 27*,
  support.apple.com/guide/messages (pages read on 2026-10-08: Welcome, What's
  new, Send messages, Keep track of messages, Screen and filter texts, Manage a
  group conversation, View all shared images and links, Search for a
  conversation, Mute and manage notifications, Keyboard shortcuts).
- **(bundle)**: public resources of /System/Applications/Messages.app: English
  (en_GB) strings of `MessagesAppKitBridge.bundle` and the asset names that
  `assetutil --info` lists. Nothing was extracted into the repository.
- **(HIG)**: Human Interface Guidelines pages for sidebars, toolbars, split
  views, sheets, alerts, materials, notifications, onboarding and settings
  (copies in the worktree's `.build/refs/hig`, which is not committed).
- **(recall)**: how Messages on macOS 15 and 26 looked, from memory. Treat it as
  a hypothesis. It must be checked against the owner's screenshots in
  `.build/design-refs/owner/`, which was empty when this was written and now
  holds 80 dark-mode captures of macOS 27.0.1 Messages. Where an owner
  screenshot disagrees, the screenshot wins; section 0.1 lists the
  corrections.

Every API named here was checked in the macOS 27 SDK (MacOSX27.0.sdk, Xcode
27): AppKit headers, the SwiftUI and SwiftUICore `.swiftinterface` files, and
the UserNotifications, Intents, QuickLookUI and ServiceManagement headers.
Every SF Symbol name was checked in CoreGlyphs' `name_availability.plist`.
Section 33 lists them all.

The screenshots of today's UI (`.build/screens/*.png`) show a plain two-column
window: an untitled sidebar of 52 pt rows with letter avatars and numeric
counts, a flat timeline with bold sender names and right-aligned times, a
borderless composer line, a System Settings-style sidebar Settings window and
a bare sign-in form. Every surface below starts from that state.

## 0.1 Corrections from the owner's screenshots

The owner's 80 dark-mode captures of Messages on macOS 27.0.1 arrived after
this map was written. `docs/design/DESIGN.md` revision 2 measures them (its
section 2.12) and applies the owner's rules: the captures set the look and
interaction, never the features; Fabric's features come only from the Matrix
specification and Fabric's documents; captures are cited by number and their
personal content is never described. Where a section below disagrees with this
table, this table and DESIGN.md win.

| Section | Was | Now |
|---------|-----|-----|
| 2 (decision 2), 5 | Filter menu with All, Unread, People, Unknown Senders, Low Priority and spaces; the button names the scope | Messages' shape (41a): scopes with icons (Messages, then spaces), a "Filter By" header with Unread and People, no key equivalents shown; the circle never names the scope (41b); a space scope shows a caption row at the top of the list |
| 2 (decision 6), 9 | Threads in a centred overlay column with a Done capsule; replies through a "Replying to" strip | Reply… and Reply in Thread… both open Messages' overlay over the dimmed, blurred transcript, at full transcript width with its own date lines, placeholder "Reply", no Done (16, 17); rich replies show Messages' connector, and the quoted bubble when the original is not just above |
| 2 (decision 9), 24 | System Settings grouped forms | Messages 27 keeps the classic form with right-aligned labels and a seven-step text size slider (45a); DESIGN.md D13 defaults to it, grouped forms are the checkpoint 1 alternative |
| 3 | Details toolbar button; title capsule | no Details button; the chip is a 40 pt avatar over a 29 pt capsule overhanging the 52 pt toolbar row (09); New Message puts a full-width "To:" capsule with a trailing `plus` in the toolbar row and hides Compose, chip and call (01 to 03) |
| 4 | Rows 52 pt (ES) or 78 pt; `bell.slash` after the name; unread mark centred in the gutter | 86 pt rows (08, 09), compact 52 pt kept from ES; `bell.slash` at the end of the first preview line under the time (09); a 10 pt dot centred 19 pt from the edge (08); pinned grid with centred partial rows, grey names and group composites (09, 42); the table needs per-kind heights from a cache |
| 6 | Filter tokens (People, Photos, Links, Files) under the field; text results | focused empty field shows suggestions (recent conversations, Photos) (38); message results are mini bubbles with conversation and time above and a chevron (39); no tokens or chips; no Links (Fabric has no link collection); no results uses the symbol empty state (40) |
| 7 | Room intro block at the top of every conversation | a compact two-line header (address, then lock and "Encrypted" or "Not Encrypted") above the first date line (09); the full intro only for empty rooms and previews |
| 8 | Separators with a bold day; stroked "Message deleted" bubbles | date lines entirely 10 pt semibold ("Fri, Aug 28 at 11:30 AM"), one above every system event (10a, 50a); removals are centred lines, "You unsent a message" (20) or "Alice unsent a message", "Bob removed a message" |
| 8.4 | One-row palette, grey glyphs | two palette rows (classics, recent emoji from `m.recent_emoji`), Tapback Details…, colourful Fabric-drawn glyphs, a picker that dims the window with an attribution panel (12, 13, 14, 50c) |
| 8.5 | Edit through the composer | edit in place in the transcript, history inline with "Hide Edits" (18, 19b) |
| 11 | Context strip for reply and edit; 56 pt attachment chips; record button | no strip; drafts show as 176 × 124 pt previews inside the grown field (25, 27a); no voice recording (Fabric has none); Add menu Photos…, Stickers (image packs), Files…, Location, Poll |
| 13 | Details overlays below 900 pt; tabs Photos, Links, Files; member grid after the boxes | a 300 pt column that narrows the transcript (33, 50b); text tabs Info, Photos, Documents; the member grid of 70 pt avatars comes before the switch boxes; 47 pt rows in boxes 16 pt apart (50b); Photos in three columns with a bottom bar (34a) |
| 15 | Unknown Senders list, media hidden, a new DC query | withdrawn: no Fabric document defines it; invites are list rows; DC 9.2 already hides invites that `m.invite_permission_config` blocks, and Settings gets "Allow invitations" |
| 19, 29 | File > New Window, Open in New Window | withdrawn: no source in Fabric's documents; one window shows one account at a time |
| 26 | A gallery window | the Details Photos and Documents tabs plus Quick Look; consecutive photos form stacks with an in-transcript grid (27b, 27e) |
| 31 | `ContentUnavailableView` everywhere | sidebar states use it (40); transcript-pane states are text only, a 26 pt bold secondary title with small buttons (44) |
| Throughout | Polls as a single bubble with bars; "Add Choice" | option capsules above the question whose widths show the vote share, Poll Details, an options editor in the composer, no Add Choice (Matrix polls cannot gain options) (24a, 49a to 49d) |
| Throughout | Messages features listed as possible tunings (Unknown Senders, voice messages, Show Times placement) | DESIGN.md section 1.4 excludes every Messages feature without a Fabric source; Show Times stays because ES 1.8.9 shows message times |

## 1. Inventory

| # | Surface | Kind | Fabric source today | Apple counterpart |
|---|---------|------|---------------------|-------------------|
| 3 | Main window shell, toolbar | window | `FabricAppRole/Window/MainWindowController.swift` | Messages main window |
| 4 | Conversation list | sidebar | `FabricUI/RoomList/RoomListViewController.swift`, `RoomListRowView.swift` | Messages sidebar |
| 5 | Spaces and list filters | sidebar control | `FabricUI/RoomList/SpacesRail*.swift`, `RoomListFilter` | Messages Filter button (guide) |
| 6 | Search, quick switcher, search results | sidebar field, panel, list | `FabricUI/Focus/QuickSwitcher.swift`, `RoomList/SearchResultsViewController.swift` | Messages sidebar search (guide), Spotlight |
| 7 | Conversation header, name, topic | toolbar | ES 1.8.2 toolbar row | Messages contact/group icon at the top (guide) |
| 8 | Transcript | content | `FabricUI/Timeline/*` | Messages transcript |
| 9 | Replies and threads | content, overlay | `ComposerMode.reply/.thread`, `ThreadListModel` | Messages inline replies (guide) |
| 10 | Read receipts and typing | content | ES 1.8.5 receipts, typing row | Messages Delivered/Read, typing bubble (recall) |
| 11 | Composer | content | `FabricUI/Composer/*` | Messages message field (guide) |
| 12 | Sending states, Not Delivered | content | `OutgoingEchoItem`, `OutgoingPhase`, `ComposerNotice` | Messages red exclamation, "Not Delivered" (recall) |
| 13 | Details panel (inspector) | inspector | ES 1.8.2 inspector, `MemberListViewController`, gallery | Messages details view (guide) |
| 14 | Encryption, verification, devices | inline, sheet | `Forms/Security/*`, `SecurityModel`, EI 1.23-1.24 | Contact Key Verification in Messages, Apple Account device approval |
| 15 | Invites, previews, unknown senders | list, content | `RoomPreviewModel`, invite category | Messages Unknown Senders, Mark as Known (guide) |
| 16 | Room directory, space browser, join | sheet, content | `Forms/Rooms/DirectoryView.swift`, `SpaceExplorerView.swift` | none in Messages; App Store search list, Podcasts browse |
| 17 | New message, create room, invite people | sheet | `CreateRoomView.swift`, `InviteView.swift` | Messages Compose and To field (guide), Add Member (guide) |
| 18 | Room settings | sheet | `RoomSettingsView.swift` | Messages "Change Group Name and Photo" (guide) |
| 19 | Multiple accounts | window, menu | `AppComposition` (one account per window) | Mail accounts |
| 20 | Health and status | banner, footer | `Forms/Banners/*`, `MigrationBannerView` | Mail account status, Photos library status |
| 21 | Federation and server errors | inline, alert | `RoomAdminFailure`, `ConnectionNotice` | none; Mail "server not responding" |
| 22 | Sign-in, registration, re-authentication | window, sheet | `FabricUI/Auth/*` | Apple Account sign-in in setup and System Settings |
| 23 | First-run setup | window | none yet (pieces in Auth, Security, Notifications) | Messages first launch, macOS Setup Assistant |
| 24 | Settings window | window | `Forms/Settings/SettingsRootView.swift` and panes | Messages Settings (toolbar panes), Mail Settings |
| 25 | Calls | window, panel | `FabricUI/Calls/*` | FaceTime |
| 26 | Media viewing, gallery | Quick Look, window | `FabricUI/Media/*` | Quick Look, Photos |
| 27 | System notifications | Notification Center | PN 1.7-1.9 presenter and categories | Messages notifications (communication style) |
| 28 | Dock tile, badge, Dock menu | Dock | ES 1.8.10, PN 1.11.2 | Messages Dock tile |
| 29 | Menus and keyboard | menu bar | `FabricUI/Menus/*` | Messages menus and shortcuts (guide) |
| 30 | Alerts, sheets, confirmations | sheet | `QuitSheetView`, `ComposerAlerts`, `ReportView`, `ExportLogsSheet`, consent dialogs | macOS alerts and sheets (HIG) |
| 31 | Empty, loading and error states | content | `AppCopy`, freshness lines | `ContentUnavailableView` pattern |
| 32 | Accessibility shape | all | `FabricUI/Accessibility/*` | Messages VoiceOver behaviour |

## 2. Decisions that shape several surfaces

Each decision is summarised here and argued in its own section.

1. **Two columns, like Messages.** The window is sidebar plus transcript.
   Details open as a trailing inspector on request. There is no permanent
   third column and no spaces rail (section 5).
2. **Spaces live in the sidebar's Filter menu.** The menu sits at the top of the
   sidebar, as in Messages macOS 27, which has "a Filter button at the top of
   the sidebar" (guide). It holds the fixed lists (All, Unread, People,
   Unknown Senders, Low Priority), then the account's spaces. The chosen scope
   names the list. Subspaces become sections inside the list (section 5).
   (Corrected in 0.1: Messages' menu is scopes plus a "Filter By" section;
   Fabric's is Messages and the spaces as scopes, Unread and People as
   filters; Unknown Senders is withdrawn; Low Priority is a list section; the
   button never names the scope.)
3. **Search lives in the sidebar.** "Click in the search field at the top of
   the sidebar" (guide). Its suggestions cover the quick switcher's job, and
   its results replace the conversation list instead of opening in the
   inspector (section 6).
4. **Encryption is normal and stays silent.** As in Messages, an encrypted
   conversation shows no lock. Only the exceptions show: an unencrypted
   conversation, a verified person (checkmark seal), and a broken or changed
   identity (an inline notice in the Contact Key Verification style)
   (section 14).
5. **Unread is a dot, not a number.** Messages marks unread conversations with
   "A dot in the conversation list" (guide). Fabric adds an "@" glyph for
   mentions. Numbers appear only on the Dock badge and in accessibility labels
   (section 4).
6. **Matrix threads open as Messages inline-reply overlays** over a blurred
   transcript, not in the inspector (section 9).
7. **Receipts sit only under your own messages**, as text in the Messages
   form: "Delivered", "Read 9:41 AM", and in groups "Read by Alice, Bob and
   12 others". Avatars appear only in the popover that lists everyone
   (section 10).
8. **Failures use Messages' "Not Delivered" pattern.** A red exclamation sits
   outside the bubble, a red caption sits under it, and the menu behind the
   icon holds the fixes. A queued message is never red. Red appears only on a
   definitive failure (section 12).
9. **Settings is a toolbar-pane window**, like the Settings of Messages and
   Mail, with System Settings-style grouped forms inside each pane. This
   departs from today's sidebar Settings window (section 24). (Corrected in
   0.1: Messages 27 uses the classic form; DESIGN.md D13 defaults to it and
   offers grouped forms at checkpoint 1.)
10. **The vocabulary is "conversation".** The visible word is "conversation",
    as in Messages, and the menu is named Conversation. "Room" is kept only
    where Matrix users need it to find something: Public Rooms, room address,
    Room Settings for admins. This is open question Q1.

## 3. Main window shell and toolbar

**Fabric today.** `NSWindow` with a title, 1,100 x 720, minimum 760 x 480, and
an `NSSplitViewController` of sidebar and content. There is no toolbar yet. ES
1.8.2 draws a toolbar holding avatar, name, topic, call, threads, search and
inspector buttons, and a third inspector column.

**Apple counterpart.** The Messages window: a Liquid Glass sidebar floating
over the window background, the transcript filling the rest, a unified
toolbar whose leading part sits over the sidebar (Compose button, guide: "the
Compose button") and whose trailing part sits over the transcript (the
conversation's icon and name, then the call buttons) (recall for positions).

```
┌───────────────────────────────────────────────────────────────────────────────┐
│ ● ● ●   [≡ All ▾]            [✎]   │        (◉ Design Review ›)      [􀍉] [ⓘ] │  unified toolbar
├────────────────────────────────────┤                                          │
│╭──────────────────────────────────╮│                                          │
││ 🔍 Search                        ││          Today 9:41 AM                   │
││ ◉ ◉ ◉   pinned                   ││   ╭──────────────╮                       │
││ ◉ ◉ ◉                            ││   │ incoming     │                       │
││──────────────────────────────────││   ╰──────────────╯                       │
││● ◉ Weekend Climbing       9:12 AM││                     ╭────────────────╮   │
││    Sam: bring the extra rope…    ││                     │ outgoing       │   │
││  ◉ Family               Yesterday││                     ╰────────────────╯   │
││    I'll bring dessert            ││                                Delivered │
││  …                               ││                                          │
││──────────────────────────────────││ ╭──────────────────────────────────────╮ │
││ ⚠︎ Offline · reconnecting         ││ │(+) Message                      (☺) │ │  composer
│╰──────────────────────────────────╯│ ╰──────────────────────────────────────╯ │
└───────────────────────────────────────────────────────────────────────────────┘
   floating glass sidebar               transcript (content layer)
```

**Design.**

- `NSWindow` with `.fullSizeContentView` and a unified `NSToolbar`. The
  sidebar is an `NSSplitViewItem(sidebarWithViewController:)`, which on macOS
  27 takes the system's floating glass sidebar by itself. Fabric draws no glass
  for it.
- Toolbar items, leading over the sidebar: the Filter menu (section 5) and the
  Compose button (`square.and.pencil`). Over the transcript: the conversation
  title capsule (section 7), centred or leading per the visual specification,
  then the Call menu (`video`, DESIGN [D26]: Video Call, Voice Call, a
  separator and Share My Screen…, CR-W14-24; shown only in a joined
  conversation where section 29's call facts hold, and a green Join while
  the account's call in this conversation rings, connects or is live, until
  that call ends), then Details (`info.circle`).
  There is no Search button, because search is in the sidebar, and no Threads
  button, because threads are reached from bubbles and from Details.
- The transcript scrolls under the toolbar and under the composer. The
  composer floats in the glass layer (section 11). Per the HIG, glass is for
  controls only: "Don't use Liquid Glass in the content layer" (HIG,
  materials). Bubbles are content and never glass.
- `NSSplitViewItem.automaticallyAdjustsSafeAreaInsets` (macOS 26) keeps the
  transcript's safe area clear of the floating sidebar. Where the sidebar
  overlaps content (a conversation background), `NSBackgroundExtensionView`
  (macOS 26) mirrors it under the sidebar, as the HIG sidebar page suggests.
- The window title stays "Fabric" for the Window menu and accessibility. It is
  hidden visually (`titleVisibility = .hidden`) because the conversation
  capsule carries the name.

**Matrix tuning.** None for the shell. Its job is to look exactly like
Messages.

**Changes to ES/code.** ES 1.8.2's four-pane sketch becomes two panes plus an
on-demand inspector. The toolbar loses Threads and Search and gains Filter and
Compose.

## 4. Conversation list (sidebar)

**Fabric today.** View-based `NSTableView`, 52 pt comfortable or 32 pt
compact rows, a letter avatar, title, a two-line preview, a numeric count, a
repair marker for degraded rooms, sections from DC (favourites, low priority,
invites, server notices), filters `all/unread/people/section/space`, reorders
frozen under keyboard and VoiceOver focus, failed and pending sends visible in
every filter. Code: `RoomListViewController`, `RoomListRowView`,
`RoomListItem`.

**Apple counterpart.** The Messages sidebar: a search field at the top
(guide), pinned conversations "in a section at the top of the sidebar" (guide),
then every other conversation, newest first. A row has an avatar, name, a
two-line preview, the time at the trailing top, and a blue unread dot at the
leading edge (dot: guide; layout: recall). Context menu entries: Pin, Unpin,
Mark as Unread, Hide Alerts, Delete (guide). Two-finger swipes reveal Mark as
Unread and Hide Alerts buttons (guide).

```
╭────────────────────────────────────────╮
│ 🔍 Search                              │
│                                        │
│   (◉)      (◉)      (◉)                │  Pinned: large avatars, 3 per row,
│  Alice    Family   Design              │  unread dot on the avatar's ring,
│                                        │  typing bubble over the avatar
│────────────────────────────────────────│
│● (◉) Weekend Climbing        9:12 AM  › │  ● unread (blue)
│      Sam: bring the extra rope for the  │  2-line preview; group previews
│      second pitch                       │  start with the sender's first name
│@ (◉) Release Planning        8:40 AM    │  @ you were mentioned
│      Priya: @Omar can you sign off…     │
│  (◉) Book Club  🔕           Yesterday  │  🔕 Hide Alerts (bell.slash)
│      Next pick: The Left Hand of…       │
│  (◉) Bob Martinez            Tuesday    │
│      ⓘ Not Delivered                    │  red: your last message failed
│  (◉) #matrix-dev  ◌ ◌ ◌      8/14/26    │  typing in preview position
│────────────────────────────────────────│
│ Low Priority                         ⌄ │  collapsible, closed by default
╰────────────────────────────────────────╯
```

**Design.**

- Row: 52 pt comfortable at the default text size, as ES says. Avatar 40 pt
  round, name in body semibold, preview in secondary colour (two lines), time
  in the trailing top corner in secondary colour. Times follow Messages: the
  time today, "Yesterday", the weekday within a week, then a short date. This
  replaces today's always-on clock times.
- Unread is a blue dot in the leading gutter, outside the avatar, with no
  number (guide: "A dot in the conversation list"). A mention or keyword
  highlight replaces the dot with an "@" glyph (`at`) in the same gutter. In
  Hide Alerts conversations, unread shows as a hollow dot so the user can still
  see activity without being called to it.
- Hide Alerts conversations carry `bell.slash` under the time, at the end
  of the first preview line (DESIGN C4). Encrypted
  conversations carry no glyph. Unencrypted ones carry none in the list
  either: the list stays clean, and the signal lives in the transcript and the
  composer (section 14).
- Pinned: Matrix's `m.favourite` tag is Messages' Pin. Pinned conversations
  render as a grid of large avatars at the top (recall: three per row on Mac).
  Pin and Unpin are in the context menu, and dragging to the top pins, as in
  the guide. ⌘1 to ⌘9 open pinned conversations ("Go to a pinned
  conversation", guide).
- Low priority (`m.lowpriority`) goes into a collapsible "Low Priority" section
  at the end, closed by default. Messages has no such section. It is the
  smallest addition that keeps busy bridges and bot rooms out of the way.
- Server notices (`m.server_notice`) appear as an ordinary conversation named
  after the server, with a `checkmark.seal.fill` badge on the avatar as the
  system sender mark (this mirrors how Messages marks verified business
  senders, recall). They are pinned while they hold an unread notice.
- Typing replaces the preview with the typing bubble (three dots), as Messages
  does (recall).
- A failed last message turns the preview into red "Not Delivered" with an
  `exclamationmark.circle.fill` (section 12). A queued one shows "Sending…" in
  secondary colour.
- A degraded room keeps its last good summary. The repair marker becomes a
  small `exclamationmark.triangle.fill` after the time, with a tooltip and an
  accessibility label. The row never empties (C88).
- Context menu and swipe actions: as "Additions (CR-W14-18)" below and
  DESIGN 3.4 give them. Leave Conversation… is the Matrix form of Delete
  (section 30); there is no Open in New Window (DESIGN 3.29). Swipe actions
  match the guide: right swipe for Mark as Unread, left swipe for Hide
  Alerts and Leave.
- Freezing reorders under keyboard or VoiceOver focus stays as ES specifies.
  It is invisible to pointer users.

**Matrix tuning.**

- Large public rooms produce constant unread activity. Their default
  notification level is mentions-only (they arrive with Hide Alerts on when the
  room has more than a threshold of members; the threshold is the
  notification researcher's call). Their unread state is then the hollow dot.
- Rooms that belong to a space show their space's small avatar as a corner
  badge on the room avatar while the scope is All. This answers "which
  community is this?" without a rail.
- DMs and groups look identical, as in Messages. DM-ness only decides
  avatar fallback (the person's avatar) and the People filter.

**Changes to ES/code.** ES 1.8.4's numeric badges ("exact(n)" and "n+")
become dot, "@" or hollow dot. Counts move to the accessibility label ("3
unread, 1 mention") and the Dock badge. The comfortable row keeps 52 pt but
gains the time column and the leading unread gutter. Favourites render as the
pinned grid.

**Additions (CR-W14-18).** DESIGN.md 3.4 is binding for these; each action is
offered only where its fact holds and is otherwise left out.

- Context menu: Pin or Unpin, Mark as Unread or Mark as Read, Hide Alerts or
  Show Alerts; separator; Move to Low Priority (Remove from Low Priority in
  that group), Tags ›; separator; Copy Link to Conversation; separator; Leave
  Conversation…. Messages' items keep Messages' order and words; the Matrix
  items follow, as Mail puts Move To and Finder puts Tags after the common
  items.
- Mark as Unread writes `m.marked_unread` only, on every server: it is plain
  room account data and the module asks nothing of servers. The leading swipe
  flips between Mark as Unread and Mark as Read as the menu item does, its
  glyph with it, as the trailing swipe's bell does for Hide and Show Alerts.
  Pin writes `m.favourite` with an `order` inside [0, 1] (after the last
  ordered pin, or between the drop's ordered neighbours, renumbering only
  when no number fits) and takes the room out of Low Priority; orders other
  clients wrote are shown as they sort.
  Move to Low Priority and dragging onto the Low Priority group row set
  `m.lowpriority`, unpinning first. Favourites past nine and Low Priority rows
  follow the tags' `order`.
- Tags ›: the account's user tags (`u.*` shown without the prefix, names with
  no namespace, or a single dot, as they are; a bare tag and a `u.` tag of
  the same name are one item) with checkmarks, then New Tag…, a small sheet with
  one Name field (`u.<name>`, at most 255 bytes). The Conversation menu holds
  the same submenu and Copy Link to Conversation.
- Copy Link to Conversation: the alias link, or the room ID link with up to
  three `via` servers (appendices, Routing).
- Hide Alerts works for any room, including one with no push rule.
- Held rows (owner decision 16, answer 18). A row the account leaves from
  this Mac (its own menu, swipe or VoiceOver action, or the Conversation
  menu, whether or not it was selected) reads "Leaving…" while the leave is
  queued, returns to normal if the server refuses it, and once the leave is
  confirmed reads "You left this conversation" until another conversation
  is selected. A conversation the user was removed or banned from stays in
  the list, whichever conversation was open, through selection, scope and
  filter changes and relaunches, reading "You were removed from this
  conversation" or "You were banned from this conversation" (with the
  reason under it), until the user forgets it. A conversation the user left
  on another device leaves the list, even while open; its pane then shows
  No Conversation Selected. A held row's menu holds Copy Link to
  Conversation and Forget Conversation…, whose alert is in section 30; with
  it selected, the Conversation menu offers Forget Conversation… in place of
  Leave Conversation… and hides the joined-room items but Copy Link to
  Conversation. Where the server's
  `m.forget_forced_upon_leave` capability is enabled the server has already
  forgotten the room: a row left from this Mac holds Copy Link to
  Conversation only, and a removed or banned row offers Remove from List…
  (alert in section 30), which deletes its messages from this Mac and sends
  nothing, so the row does not stay for good. A guest's removed or banned
  row offers the same. Remove from List… is in the row's menu, the
  Conversation menu and the removed and banned held-conversation bars
  under the transcript (section 11), which offer Forget Conversation…
  where Forget applies and Remove from List… where it does not.
- Over a room preview or an invitation the Conversation menu shows Pin, Mark
  as Read or Unread, Hide Alerts, Move to Low Priority, Tags › and Copy Link
  to Conversation disabled, as the user may still join; an invite row's own
  context menu leaves them out, as Apple's context menus do.
- A guest is offered none of the tag, push-rule or forget items (ES 1.4.7);
  Mark as Read or Unread and Copy Link to Conversation stay.

## 5. Spaces and list filters (decision)

**Fabric today.** A spaces rail (`SpacesRailViewController`,
`SpacesRailDefinition`, top-level spaces, up to 200), `RoomListFilter.space`,
and ES's View and Go menus with "Spaces 1 to 9" on ⌘1 to ⌘9.

**Apple counterpart.** Messages macOS 27 has "a Filter button at the top of
the sidebar". Its lists switch with ⌃⌘1 to ⌃⌘5: all conversations, known
senders, unknown senders, unread, recently deleted (guide, Keyboard
shortcuts). Messages has no groups of conversations. Apple's apps with
containers (Mail mailboxes, Notes folders) use source-list sections or a
separate content list.

**Options considered.**

| Option | For | Against |
|--------|-----|---------|
| A. Spaces rail (vertical icon strip left of the sidebar) | one click per space; familiar from Element, Slack, Discord | no Apple app on macOS has an icon rail; it adds a fourth column beside the floating glass sidebar; it is permanent chrome for people with no spaces; it breaks the Messages silhouette, which is the owner's basis |
| B. Mail-style three columns (source list, then conversation list, then transcript) | Apple-native for deep hierarchies (HIG split views: when a hierarchy is deeper than two levels, use a content list) | costs about 220 pt of permanent width, makes Fabric look like Mail, and is heavy for the common case of a few spaces |
| C. Spaces as top-level sections of the one list | no extra control | a busy space's 300 rooms bury everything else; one room in several spaces would appear twice |
| **D. Spaces in the sidebar's Filter menu, subspaces as list sections** | exactly Messages' structure (Filter button, list switching on ⌃⌘number); no extra chrome; scales to many spaces through the menu and search | switching takes two clicks instead of one |

**Recommendation: D.** It is the only option that keeps the Messages window
unchanged for someone with no spaces. It uses a control that Messages macOS 27
already has in the same place, with the same keyboard model. The cost, two
clicks, is offset by ⌃⌘number for the first nine scopes, by search
suggestions that include spaces, and by the scope being sticky per window.
Option B stays as a fallback if testing with heavy space users (20 or more
spaces) shows D is too slow. It would be a View > Show Spaces command, not the
default.

```
toolbar over the sidebar
[ ≡ Matrix Dev ▾ ]   [✎]
   │
   ▼  Filter menu (NSMenu from an NSMenuToolbarItem)
┌─────────────────────────────────────┐
│ ✓ ◉ omar@example.org                │  accounts section, only when >1 (section 19)
│   ◉ omar@work.example               │
│─────────────────────────────────────│
│   All Conversations           ⌃⌘1   │
│   Unread                      ⌃⌘2   │
│   People                      ⌃⌘3   │
│   Unknown Senders  (2)        ⌃⌘4   │  invites from strangers (section 15)
│─────────────────────────────────────│
│   Spaces                            │  section header
│ ✓ ◉ Matrix Dev                ⌃⌘5   │
│   ◉ Climbing Club             ⌃⌘6   │
│   ◉ Family                    ⌃⌘7   │
│   More Spaces                    ›  │  submenu past 9
│─────────────────────────────────────│
│   Browse Public Rooms…              │  (section 16)
│   Manage Filtering…                 │  Settings › General (Messages wording)
└─────────────────────────────────────┘

sidebar while scoped to a space
╭──────────────────────────────────────╮
│ 🔍 Search Matrix Dev                 │
│ (◉) Matrix Dev                    ⓘ │  scope header: space avatar, name,
│──────────────────────────────────────│  Details button (space details)
│   #general            9:12 AM        │
│   #releases           8:40 AM        │
│ Design                             ⌄ │  subspace = collapsible section
│   #design-crit        Yesterday      │
│ 4 more conversations to join       › │  opens the space browser (section 16)
╰──────────────────────────────────────╯
```

**Design details.**

- The toolbar item shows the scope's name next to the filter glyph
  (`line.3.horizontal.decrease`). With scope All it shows the glyph alone, as
  in Messages.
- A scoped list keeps pinned conversations from that space only. Pinned items
  outside the scope disappear and come back with All.
- Subspaces are list sections with disclosure. Per the HIG sidebar page, there
  are never more than two levels: deeper subspaces flatten into their nearest
  shown ancestor's section.
- Unread inside other spaces: each space item in the menu carries the same dot
  or "@" mark as conversations. The toolbar item carries a dot when any
  conversation outside the current scope has a mention, so scoping never hides
  a mention silently.
- Space ordering follows Matrix's `m.space_order` / room-list order, as the
  rail does today (SpacesRailDefinition). Drag ordering is in the "More
  Spaces" window only, not in a menu.

**Changes to ES/code.** The spaces rail is replaced by the Filter menu (the
live query `SpacesRailDefinition` stays and feeds the menu). ⌘1 to ⌘9 move
from spaces to pinned conversations, and spaces take ⌃⌘number after the fixed
lists, matching Messages (guide).

**Additions (CR-W14-18).** Under Filter By, after Unread and People (DESIGN.md
3.5):

- Mentions (`at`, ⌃⌘9): the messages that mentioned you, from Fabric's own
  notification records, encrypted conversations included, newest first, as
  search's message results with no matched words. Only highlights are
  listed (pills and `m.mentions` naming you, `@room`, keywords, highlight
  rules), not messages that only notify, as owner decision 16, answer 17
  says (CR-W14-18).
  Every account has it, because nothing about it depends on the server. The
  Dock menu's Show All Mentions item opens it on the Messages scope, and Escape from a search started over
  it returns to it.
- Tags (`tag`) ›: one item per user tag; one tag at a time narrows the list,
  combined with the scope and with Unread or People, its rows in the tag's
  `order` (0 first, rooms without one after, then recent activity). Present
  only when the account holds a user tag. Empty: "No Conversations Tagged
  Work".

## 6. Search, quick switcher and search results

**Fabric today.** A filter field over the room list (local index, under one
frame for 5,000 rooms). A ⌘K quick switcher `NSPanel` (`QuickSwitcher`, up to
50 rooms, takes first responder inside the shortcut). Full-text search results
in the inspector (`SearchResultsViewController`), newest first, with coverage
labels for encrypted rooms (local only) and server results for unencrypted
history. Edit menu: Find in Room ⌘F, Search All Rooms ⇧⌘F.

**Apple counterpart.** The Messages search field at the top of the sidebar.
Smart Search suggestions such as a conversation, photo or location jump
straight there. Results are "sorted into conversations, collaborations,
links, photos, locations, and documents", filters appear below the field,
and opening a result shows the transcript at the match with matching terms in
bold (guide). ⌘F is "Search all conversations" (guide). Spotlight is the model
for a type-to-jump panel.

```
╭──────────────────────────────────────╮
│ 🔍 ali                          ⓧ    │
│ [People] [Photos] [Links] [Files]    │  filter tokens below the field (guide)
│──────────────────────────────────────│
│ Conversations                        │  = the quick switcher's job
│   (◉) Alice Chen                     │  ↩ opens; ↑↓ move
│   (◉) Climbing with Ali              │
│ Messages                             │
│   (◉) Design Review       Yesterday  │
│       …the final sign-off from Alice │  match in bold
│   (◉) #matrix-dev          8/14/26   │
│       …ali's patch landed…           │
│ ──────────────────────────────────── │
│ ⓘ Encrypted conversations are        │  coverage note, once per result list,
│   searched on this Mac only.         │  not per row
│   3 conversations still indexing…    │
╰──────────────────────────────────────╯
```

**Design.**

- One field, at the top of the sidebar (`NSSearchField` in the sidebar header,
  or SwiftUI `.searchable` placed in the sidebar). Results replace the
  conversation list in place. Escape or clearing the field restores it.
- First group, Conversations: name matches from the local room index (the
  current filter field's query). It updates per keystroke within one frame.
  This is the quick switcher, moved where Messages users look for it.
- Then Messages (full-text, newest first, as DC requires), then Photos, Links
  and Files once the gallery index supports them.
- Coverage is one footnote under the results ("Encrypted conversations are
  searched on this Mac only", plus "N conversations still indexing"), not a
  label per room. Server-side results for unencrypted rooms merge into the
  same groups with no badge. The footnote names that unencrypted history also
  comes from the server.
- Opening a result opens the transcript at the event, with the match in bold
  and the bubble briefly highlighted (system find indicator), as the guide
  describes.
- ⌘F focuses the field from anywhere, keeping the ES guarantee that the field
  becomes first responder inside the shortcut handler so no typed key is lost.
- Find in the open conversation: ⌘F scoped by a "This Conversation" token
  that appears first when a conversation is open. Messages has no separate
  find-in-conversation command.

**Matrix tuning.** Room addresses (`#room:server`) and user IDs typed into
the field offer "Open #room:server" or "Message @user:server" as the first
suggestion, even when not joined (they resolve through the preview, section
15). This is the Matrix replacement for typing a phone number into Messages'
To field.

**Changes to ES/code.** The ⌘K panel becomes the sidebar field's
Conversations group. ⌘K is freed for Format > Add Link, its meaning in Mail,
Notes and Pages (recall; open question Q3). Search results move from the
inspector to the sidebar. ⇧⌘F becomes redundant.

**Additions (CR-W14-18).** Server search, as DESIGN.md 3.6 states it:

- The Messages group ends with "Search Older Messages on the Server" (in the
  group's own Show More style), then "Searching the
  Server…", "Couldn't search the server." with Try Again, or nothing once
  done. It appears only for a full account and only when the searched
  conversations include an unencrypted one whose history on this Mac does not
  reach its start; a server that does not search hides it and the coverage
  note says so.
- A result only the server found says "On Server" in its meta line. Server
  results bold the words the server matched, and a name or topic change the
  server found is listed as an event line. This replaces "merge into the same
  groups with no badge" above.

## 7. Conversation header, name and topic

**Fabric today.** ES 1.8.2: a toolbar row with room avatar, name and topic.
There is none in code yet. Room names come from `RoomTitle`, topics from room
state.

**Apple counterpart.** The conversation's icon and name at the top of the
transcript. Clicking "the contact or group icon at the top" opens the details
view (guide). There is no subtitle line (recall).

```
            ╭────────────────────────────╮
            │ (◉)  Design Review   ›     │   glass capsule, toolbar item
            ╰────────────────────────────╯
              click / ⌥⌘I → Details (section 13)

top of history (boundary row), first screen of a conversation:
                       (◉◉)
                  Design Review
     Weekly crit for the design team. Bring WIP.      ← topic, 3 lines max
         #design-review:example.org · 24 people
            🔒 Messages are end-to-end encrypted.      ← once, here only
```

**Design.**

- The capsule holds the avatar (group monogram or photo) and the name, with a
  chevron that hints it opens Details. It is a toolbar item, so it takes the
  system's glass by itself.
- No topic in the header. Messages has no subtitle, and Matrix topics are
  often long, Markdown-formatted or stale. The topic shows in Details (section
  13) and in the conversation's opening row (the transcript's `boundary` item:
  avatar, name, topic, address, member count, and the encryption sentence).
- For DMs, the name is the person's display name. A verified person's name
  shows a `checkmark.seal.fill` after it (section 14).
- Disambiguated names (two "Alex" in a room) show the user ID's server part in
  secondary colour, never only a colour difference.

**Matrix tuning.** Room names in Matrix may be absent. The fallback is the
member-based name DC computes ("Alice, Bob and 3 others"), as Messages does for
unnamed groups (recall).

**Changes to ES/code.** The topic leaves the toolbar. The `boundary`
timeline item gains a "room intro" presentation.

## 8. Transcript

**Fabric today.** `TimelineViewController`, `TimelineRowView`,
`MessageTextView` (Core Text), item kinds from `TimelineItemContent`: message
(text, notice, emote, server notice), media, location, call, verification
request, poll, state change, collapsed run, redacted, awaiting decryption,
undecryptable, unsupported, gap, boundary, day separator, read marker,
outgoing echo. Today every row is full-width with the sender in bold and the
time on the right (screenshots). There is a hover bar with reply, react and
reply in thread, plus context-menu actions.

**Apple counterpart.** The Messages transcript (recall, to verify):

- incoming bubbles on the left in a neutral grey, outgoing on the right in
  blue;
- bubbles of one sender in a run stack with small gaps, and only the last
  bubble of a run has a tail;
- in groups, the sender's name sits in small grey text above the first bubble
  of a run, and their avatar sits beside the last bubble;
- centred timestamp headers ("Today 9:41 AM", with the day part emphasised)
  appear at the start of a day or after a long pause;
- tapbacks sit as small badges on the bubble's top corner;
- system events ("Alice named the conversation", "Bob left the conversation")
  are centred grey captions;
- "Delivered" or "Read 9:41 AM" sits under your last message.

The tapback glyph assets in the bundle (`heart_108`, `thumbsup_073`,
`haha-ENG_114` and others, bundle) show that tapbacks are custom artwork.
Fabric does not use them (section 8.4).

### 8.1 Layout

```
                        Today 9:41 AM                        ← centred header
 Priya                                                       ← sender name, run start
 ╭──────────────────────────────╮
 │ That one takes 4 seconds    │
 ╰──────────────────────────────╯
 ╭───────────────╮
 │ for me 😬      │╮                                         ← tail on last bubble only
 ╰───────────────╯
(◉)                                                          ← avatar beside the run's end
 Alice
 ╭──────────────────────────────────╮
 │ [ image, aspect-fit, max 320 pt ]│
 ╰──────────────────────────────────╯ ❤️ 1                    ← reaction badge
                                     ╭──────────────────────╮
                                     │ Love the new layout. │
                                     ╰──────────────────────╯
                                                    Delivered ← own last message only
              Alice changed the topic to "Ship Friday"        ← centred system caption
              3 people joined · 1 left  ›                     ← collapsed run, discloses
                        Yesterday 6:02 PM
```

- Runs: consecutive events from one sender within 5 minutes. A run breaks on
  a sender change, a timestamp header, a system caption, or an event that
  changes the layout (reply, thread root).
- Timestamp headers: at a day change and after a pause of 60 minutes or more
  (the threshold to tune against owner screenshots). The format is a
  relative day ("Today", "Yesterday", weekday within a week, then date) plus
  the time, from `Date.FormatStyle` (ES 1.8.13). These replace ES's
  `daySeparator` item. The exact time of each message is in a tooltip on hover
  and in its accessibility label, never as a column.
- Width: bubbles take at most about 70% of the transcript width (the visual
  specification fixes the metric). The transcript itself caps its line length
  on very wide windows, and extra width becomes margin.
- Own messages on the right in the accent bubble. Others on the left in the
  neutral bubble. Emoji-only messages of up to three emoji render large with
  no bubble (Messages does this, recall).
- Notices (`m.notice`, bots): neutral bubble at reduced emphasis (secondary
  text colour). Emotes (`m.emote`): italic "*Alice waves*" in the sender's
  bubble. Server notices: a centred card with the server's name.
- Media: images and video are bubbles of their own with the media clipped to
  the bubble shape and no text padding. Caption text, if any, is a separate
  bubble beneath. Files are a bubble holding a document icon, name and size.
  Audio is a bubble holding a waveform and play button. Location is a map
  snapshot bubble. A poll is a bubble with options and counts (Messages macOS
  27 has polls, guide: "Poll people in a conversation").
- Link previews (unencrypted rooms only, ES 1.5.8) are a card bubble under the
  message, as Messages draws rich links (recall).
- System captions (`stateChange`): centred, secondary, footnote size, at most
  two lines. `collapsedRun` becomes one caption ("3 people joined · 1 left")
  that discloses its members inline.
- Gap rows: a centred caption button, "Load Earlier Messages", with a small
  spinner while loading and "Offline" when gated, replacing "Load missing
  messages".
- Read marker: a thin centred "Unread" divider. Messages has none. Large Matrix
  rooms need one.
- "New messages" pill when not at the live edge: a small glass capsule above
  the composer, "↓ 12 New Messages", which jumps to the live edge (⌘↓).

### 8.2 Large group and public rooms

- The same bubbles at any size. Messages' group layout (name above the run,
  avatar beside the run's end) is what keeps a 5,000-member room readable,
  because names appear once per run.
- Joins, leaves, profile changes and avatar changes are hidden in rooms above
  a member threshold, or collapsed into one caption per run otherwise. There is
  a Details switch, "Show Joins and Leaves".
- Display names are never coloured per user. Messages does not do it, and
  colour cannot carry identity for colour-blind users. Disambiguation is the
  server part of the user ID in secondary text (section 7).
- Mentions of you (owner decision 16, answer 6): a pill that names you is
  bold in the accent colour on a received bubble; a message your push rules
  highlighted without such a pill (`m.mentions`, a keyword, or an `@room`
  from a sender with the room's `notifications.room` power) gets a small "@"
  mark outside the bubble on the side away from the sender. VoiceOver adds
  "mentions you" to a highlighted message, with or without a pill: those are
  the messages the Mentions list holds (answer 17). A pill of you that the
  push rules did not highlight (a bridged message whose `m.mentions` leaves
  you out; since v1.17 a pill alone highlights nothing) keeps the accent
  pill alone and is not in the list. The bubble's fill never changes, and
  your own messages never carry either (DESIGN C6).

### 8.3 Edits, redactions, decryption states

- Edited: a small "Edited" caption under the bubble, in secondary colour,
  clickable to show earlier versions in a popover. This is Messages' wording
  (recall: "Edited" under the bubble). `editNotDecrypted` shows the original
  with "Edited · Waiting for the edit" until it decrypts.
- Redacted: a bubble outline with italic "Message deleted" and no content. In
  Messages, "Unsend" leaves a centred caption ("You unsent a message"); for
  other people's deletions Fabric keeps the bubble's place in the run so
  replies to it still read.
- Awaiting decryption: a neutral bubble with a `lock.circle.dotted` glyph and
  italic "Waiting for this message…". The row height is reserved, so it does
  not jump when it decrypts.
- Undecryptable: the same bubble with `lock.slash` and a short reason from EI's
  `UndecryptableReason` ("Sent before you joined", "Sent before this Mac was
  set up", "The sender didn't share the key"). The bubble is clickable for a
  "Why?" popover with the full explanation and the one fix, if any: "Restore
  from Recovery Key…", "Verify This Mac…" (EI S4's UTD why panel).
- Unsupported: neutral bubble, "This message can't be shown in Fabric",
  with View Source in the context menu.

### 8.4 Reactions

- Matrix reactions are arbitrary emoji. Messages macOS 26 and 27 allows any
  emoji as a tapback (recall). Fabric draws each reaction as a 28 pt badge
  with a thought tail, its centre above the bubble's top edge and inside the
  corner away from the sender (top leading on own messages, top trailing on
  received ones); own reactions are filled with `tapbackOwn` (DESIGN C9,
  which is binding; this replaces the earlier capsules at the trailing
  corner).
- ⌘T opens the picker for the selected or last message, with the six
  classics on 1 to 6 and the recent emoji after them (guide: ⌘T, then 1 to
  6). The full emoji picker is the system Character Viewer (⌃⌘Space) or
  Fabric's `:` autocomplete. ⌘T is the Conversation menu's Tapback…, hidden
  in a conversation where the account may not react (DESIGN 3.29).
- At most three badges stack, the front one at the corner; when more people
  reacted than the badges show, a count capsule follows the stack (DESIGN
  C9; this replaces the earlier "first 4 plus +N" rule). Tapback Details…
  and a click on the cluster show who reacted with what.
- Fabric never uses Apple's tapback artwork. It draws the emoji from Apple
  Color Emoji through the text system.
- Taking a reaction back (CR-W14-20, DESIGN C9): as in Messages, choosing
  your current reaction again removes it: Fabric redacts a confirmed
  annotation and cancels one still sending, and never sends a key the user
  already gave (`event_annotations.md`); a refused removal brings the badge
  back with an alert. Offered to a joined account that may redact its own
  events (the `m.room.redaction` event level in every room, since redactions
  are never encrypted; a guest from v1.18). A reaction the user may not take
  back is left out of the palette and the picker, with a one-line section
  header above the palette rows and a caption under the picker's capsule
  saying so; its badge, Tapback Details… and the
  VoiceOver summary still show it. Adding appears only where a joined
  account may send the type on the wire: `m.reaction`, or `m.room.encrypted`
  in an encrypted room, where Fabric encrypts reactions; no advertised
  version gates it. Where adding is denied but taking back is allowed, the
  palette holds the user's own reactions alone. While the power levels, or
  the encryption that decides the answer, are unknown the palette is
  disabled. Recents skip `m.recent_emoji` values that are not one emoji
  Unicode's `emoji-test.txt` lists (`recent_emoji.md`) and show an
  unqualified one ("❤") in its fully-qualified form; with none, the second
  row holds Add Emoji… alone.

### 8.5 Actions on a message

- Context menu (Control-click), in Messages order (guide: Reply via
  Control-click). Superseded: DESIGN 3.8.5's list is binding, with the two
  palette rows [C9] first, then Tapback Details…, Reply…, Reply in Thread…,
  Edit, Copy, Copy Link, Forward…, Pin or Unpin, Share…, Undo Send…,
  Remove…, Report…, End Poll…, Poll Details and View Source in its groups.
- Two-finger swipe right on a bubble starts a reply (guide).
- Gating (CR-W14-20, DESIGN 3.8.5, owner decision 15): every item that
  sends is offered only while the account is joined, and each level is read
  for the type on the wire: in an encrypted room Fabric encrypts messages,
  reactions, edits and poll events, so the palette, Reply…, Reply in
  Thread…, Edit, voting in a poll, End Poll… and each Forward… destination
  follow `m.room.encrypted`, as the composer does; elsewhere Reply…, Reply
  in Thread… and Edit follow `m.room.message`, voting `m.poll.response`
  and End Poll… (the poll's creator) `m.poll.end`. In an upgraded room (an
  `m.room.tombstone` with a `replacement_room`), where the composer shows
  "This conversation continues in a new room" whatever the user's power,
  adding a reaction, Reply…, Reply in Thread…, Edit and voting are absent
  for everyone, admins included, while the redactions, Pin, Report… and
  End Poll… keep their own gates. Voting happens only on an open poll;
  where it is denied the option capsules stay as display, with no empty
  circle and no vote actions. Redactions are never encrypted: Undo Send… and the
  Delete key at the `m.room.redaction` event level; Remove… (moderators,
  other people's messages, an alert with an optional reason sent as
  `reason`) at both that level and the `redact` level. Pin or Unpin at the
  `m.room.pinned_events` state level, merging a concurrent pin. Reply in
  Thread… only on a message without `m.relates_to` (so never on a rich reply,
  which servers may refuse as a thread root) and never inside a thread,
  where Reply… answers within it; no advertised version gates replies,
  threads, edits or reactions. Report… in joined rooms, full accounts only,
  sent as `reportEvent`; Copy Link as a `matrix.to` permalink with up to
  three `via` servers chosen by the appendix's routing rule; Forward… by
  destination, absent when no conversation qualifies. Each is absent where
  the room's power levels, the membership or the account's access rule it
  out (or the room was upgraded), disabled only while the power levels or
  the room's encryption are unknown, while the message has no event ID yet, or while its own
  redaction is on its way, and VoiceOver's actions match the menu. A held
  conversation (left on this Mac, removed or banned) keeps only the items
  that send nothing. The Conversation menu's Reply…, Reply in Thread…,
  Tapback… and Edit Last Message are hidden where those facts deny them and
  disabled only with no joined conversation shown, no message they apply
  to, or facts not yet known (DESIGN 3.29). A guest's redaction goes
  through `PUT /send/m.room.redaction`, plaintext in encrypted rooms too.
  An unsend or removal on its way dims the bubble (`bubblePending`), with
  "Unsending…" only in the newest own message's status line. DESIGN
  3.8.5's names supersede this guide's: "Undo Send…" for own messages (not
  "Delete for Everyone…") and "Remove…" for other people's.
- No hover bar (DESIGN D20, which supersedes this guide's earlier small React
  and Reply capsule): reactions and replies come from Control-click, ⌘T, ⌘R,
  the two-finger swipe and VoiceOver actions, which meet ES C102.
- Keyboard: ⌘R reply to the last incoming or selected message, ⌘T react, ⌘E
  edit (guide). Up in an empty composer edits too (ES). Delete removes a
  selected own message after confirmation. Space opens a selected image in Quick
  Look (guide).

**Changes to ES/code.** The row model changes from full-width to bubbles with
runs. This is a new layout pass in `TimelineRowMetrics` and
`TimelineTextLayout`, still precomputed off-main. The hover bar shrinks.
`daySeparator` becomes timestamp headers that also fire on long pauses. A
"room intro" boundary is added.

**Additions from the spec audit (CR-W14-26).** DESIGN.md is binding for each;
received content always shows, and only actions name a gating fact (owner
decision 15):

- Captions are a text bubble under the media or file card, formatted when
  sent formatted; custom emotes and inline `mxc` images draw in the text at
  line height, with the shortcode or `alt` text as tooltip and fallback;
  animated images and stickers play under `AnimationPolicy`, pausing with no
  control when the window or app is inactive and showing a play circle only
  when Auto-play animated images is off or Reduce Motion is on; a captioned
  image stands outside photo stacks; a sticker's
  `body` is its tooltip and label; the location card shows coordinates and
  Open in Maps (DESIGN C6).
- Mentions of you: an accent pill or an "@" mark, as 8.2 states (DESIGN
  C6).
- System lines follow the `m.room.member` table, one line per cell (reasons,
  knock outcomes, no line for no change), and add silenced calls and calls
  meant for someone else (lines with no action; the toolbar's call item
  follows its own call states), server ACL changes, third-party invites (a bound invite
  reads "Bob's invitation to <display_name> went to Sam" instead of "Bob
  invited Sam"), policy server removal, the tombstone as a line with no
  button (Go to New Room is only on the composer bar, section 15), the
  predecessor with Go to Earlier Room (its join fails inline under the line:
  a refusal of the room ends the action, while a suspended or limited
  account keeps it with the restriction's own sentence; a guest is offered
  it unless the old room's state says guests are refused; its focus as
  below), and history shared on invite (DESIGN C11).
- Messages from devices their owner has not verified are collapsed with Show
  Message, and each authenticity case has its popover sentence (DESIGN
  3.8.3).
- A link, search result or date opens a focused window; when the event cannot
  be shown the rows stay and an alert says why (Message Not Found, Message
  Not Available, Couldn't Load Message, the last with Try Again), as Mail
  does for a message it cannot find. Conversation > Jump to Date… ⇧⌘T,
  Calendar's Go to Date key, opens a date sheet; it exists only on servers
  that advertise v1.6 and never for guests (DESIGN 3.8.6).

## 9. Replies and threads

**Fabric today.** `ComposerMode.reply(to:thread)` and `.thread(root:)`;
`ReplyMark` on messages; `ThreadMark.root(replies:participation:)`;
`ThreadListModel` in the inspector; ES 1.8.2 puts the thread timeline and its
composer in the inspector, with ⇧⌘T for Threads and ⇧⌘R for Reply in Thread.

**Apple counterpart.** Messages inline replies. Control-click a message and
choose Reply, or swipe right with two fingers. The reply view opens over the
conversation, and you return by "click[ing] the blurred background". Everyone
in a group sees inline replies (guide). In the main transcript, a reply shows
a reduced copy of the message it answers, with a connecting line, and a
"N Replies" link under the original (recall).

Matrix has two kinds of reply. A rich reply (`m.in_reply_to`) lives in the
main timeline and quotes its target. A thread (`m.thread`) lives in its own
timeline. Messages has one concept that looks like both: replies appear in the
main transcript, and opening one focuses the chain. Fabric maps them like this:

```
Main transcript                                   Thread overlay (⇧⌘R / click "4 Replies")
 Alice                                            ┌ blurred, dimmed transcript ──────────────┐
 ╭───────────────────────────╮                    │                                          │
 │ Should we ship Friday?    │                    │  Alice                                   │
 ╰───────────────────────────╯                    │  ╭───────────────────────────╮           │
  ╰ 4 Replies · Bob, Priya                        │  │ Should we ship Friday?    │  ← root   │
                                                  │  ╰───────────────────────────╯           │
     ┊ ╭ Should we ship Friday? ╮  (reduced)      │  │ Bob                                   │
     ╰─ ╭────────────────────╮                    │  │ ╭────────────────────╮                │
        │ Yes, after review   │ ← rich reply      │  │ │ Yes, after review  │                │
        ╰────────────────────╯                    │  │ ╰────────────────────╯                │
                                                  │  ╰ …                                     │
                                                  │ ╭──────────────────────────────────────╮ │
                                                  │ │(+) Reply                        (☺) │ │
                                                  │ ╰──────────────────────────────────────╯ │
                                                  └──────────────── click outside / Esc closes┘
```

- **Rich reply → Messages inline reply in the main transcript.** The answered
  message shows as a reduced, faded copy above the reply bubble, joined by a
  thin curved line, exactly where Messages draws it. Clicking the copy or the
  line opens the reply overlay on the original (DESIGN C10, C27 and 3.8.6,
  which supersede this guide's earlier "scrolls to the original and
  highlights it").
- **Replies of every kind** (CR-W14-20, DESIGN C10): since v1.3 any event can
  be a reply or be quoted, so photos, video, audio, files, stickers,
  locations and polls carry the connector and quote too, a photo, video or
  sticker quote with its cached thumbnail as the reduced copy; the quote
  follows the original's decryption, removal, unverified-device and
  blocked-sender states and never shows text the original's bubble hides;
  VoiceOver reads "replying to Alice" with the same state words and offers
  Show Original. A reply never
  joins a photo stack; a reply to a stacked photo starts at the stack's
  tail.
- **Thread → the Messages reply overlay.** A thread root carries "N Replies"
  under its bubble, with the first names of up to two participants and an
  unread dot when the thread has unread messages. Clicking it, or ⇧⌘R on the
  root, opens the overlay. The overlay sits inside the content pane over a
  blurred, dimmed transcript (a standard material blur, which is content
  layer, not glass), with its own composer (placeholder "Reply"). Esc or a
  click on the blurred background closes it (guide wording).
- **Which one Reply creates.** ⌘R and the context menu's Reply create a rich
  reply in the main timeline, as Messages users expect. Reply in Thread (⇧⌘R)
  starts or continues a thread. When the conversation already uses threads for
  that message (the root has replies), Reply in Thread on the root opens
  that thread. Reply on the root stays a rich reply in the main timeline
  (DESIGN 3.8.5, which supersedes this guide's earlier rule that Reply on a
  root with replies opens the thread). Reply in Thread is not offered on a
  message that carries `m.relates_to`, a rich reply included.
- **Quotes of any event.** A reply's quote never comes out blank: a call or
  state event is quoted by its system line, an unknown event type as
  "Message" (DESIGN C10).
- **All threads.** Details (section 13) has a "Threads" row that lists the
  room's threads, most recently active first (`ThreadListModel`), each opening
  the overlay. Unread threads are marked on the row and summed on the Details
  button's dot.

**Matrix tuning.** Thread notifications carry the thread in
`threadIdentifier` already (PN). A click opens the overlay on that thread. The
overlay is a `FocusOwner.threadComposer` like today, and its timeline is the
existing thread `TimelineModel`.

**Changes to ES/code.** The thread view moves from the inspector to a
content-pane overlay. ⇧⌘T Threads becomes Details > Threads (⌥⌘I, then the
row). The ES Reply in Thread command keeps ⇧⌘R.

## 10. Read receipts and typing

**Fabric today.** ES 1.8.5: receipt avatars in a fixed trailing area of rows,
summarised in the row's accessibility label ("read by Alice and 2 others").
Typing is a fixed-height row outside the table. PN's `ReceiptGate` decides
sending, and private receipts depend on the user's visibility setting.

**Apple counterpart.** Under your last message: "Delivered", or "Read" plus a
time in one-to-one conversations when the other person sends read receipts
(recall). Messages Settings has "Send read receipts", and the details view has
a per-conversation "Send Read Receipts" (bundle: "Send read receipts", "When
this is on, people are notified when you have read their messages"; guide:
"Turn read receipts on or off"). The typing indicator is a grey bubble with
three animated dots at the bottom of the transcript (recall).

```
                                         ╭──────────────────────╮
                                         │ Ship it after review │
                                         ╰──────────────────────╯
                                                  Read 9:41 AM     ← 1:1
                                     Read by Alice, Bob and 12 others ← group (click → popover)

 popover:
 ┌─────────────────────────────────┐
 │ Read by 14                      │
 │ (◉) Alice Chen        9:41 AM   │
 │ (◉) Bob Martinez      9:40 AM   │
 │ …                               │
 │ Delivered to the room, not yet  │
 │ read by 9 others                │
 └─────────────────────────────────┘

 (◉) ╭─────────╮
     │ ● ● ●   │   Alice is typing           ← typing bubble; group: avatars of up to 3
     ╰─────────╯
```

**Design.**

- Receipts show only under your own most recent message, as text: "Sending…",
  "Delivered" (the server accepted it), "Read 9:41 AM" (1:1), or "Read by
  Alice, Bob and N others" (groups). Messages shows no receipts in groups.
  Matrix users rely on them, so the group form is the Messages caption
  extended with names. Clicking it opens a popover listing readers with their
  avatars and times.
- Receipts on other people's messages are not drawn. They are in the
  accessibility label of the newest message ("read by 3 people") and in the
  popover from Details.
- This keeps PERF-15 (receipts never re-lay out message rows). The caption line
  is reserved on the newest own message whatever it says. Only its text changes.
- Typing: the typing bubble sits at the end of the transcript, in the fixed row
  ES already has. In groups the bubble carries up to three small avatars and
  the accessibility label names them.
- Sending receipts: Settings > General > "Send Read Receipts" (Messages
  wording) and a per-conversation override in Details, implemented with
  public versus private receipts (`m.read` versus `m.read.private`). Typing
  notifications follow the same switch, as Messages ties them together
  (recall; open question Q5).

**Changes to ES/code.** The trailing receipt-avatar area is removed. The
caption under the newest own message is added. The receipt-visibility setting
gets Messages' name and placement.

**Additions (CR-W14-26).** The caption's readers come from other people's
receipts; in the thread overlay, from receipts threaded for that thread or
unthreaded. The typing bubble is fed by the room's `m.typing` list and never
shows the user (DESIGN C8, C12).

## 11. Composer

**Fabric today.** `ComposerTextView` (TextKit 2, IME-safe, Markdown
shortcuts, pills, paste, drafts, slash commands, autocomplete popup for `@ # :
/`), `ComposerMode` (new, reply, edit, thread), a notice line for failed
submissions (`ComposerNotice`), and sheets for an unknown command, long paste
and link address (`ComposerAlerts`). Screenshot: a bare full-width text line
with no container.

**Apple counterpart.** The message field at the bottom of the window, with an
Add button (photos, videos, stickers, polls, location), an Emoji key and a
Record Audio button. Return sends; ⌥↩ or ⇧↩ inserts a line break (guide). The
placeholder names the service: "iMessage", or "Text Message" for SMS (bundle:
the string "Text Message"; recall: placeholder use).

```
replying:
 ╭──────────────────────────────────────────────────╮
 │ ↩ Replying to Alice                          ⓧ  │   context strip (reply / edit)
 │   "Should we ship Friday?"                       │
 │──────────────────────────────────────────────────│
 │ (+)  Message                       (☺)  (🎙)     │   capsule field, glass layer
 ╰──────────────────────────────────────────────────╯
 typing @al:
   ┌────────────────────────────┐
   │ (◉) Alice Chen  @alice:ex… │   autocomplete above the field (NSPanel,
   │ (◉) Alan Smith  @alan:ex…  │   never key, ES rule 4)
   └────────────────────────────┘
 unencrypted conversation:
 │ (+)  Unencrypted Message           (☺)  (🎙)     │   placeholder carries the state
 send failed before it left (disk full):
 │ ⚠︎ Couldn't save your message. Free some space…   │   notice line above the field
```

**Design.**

- A capsule field floating in the glass layer over the transcript's bottom
  edge (a SwiftUI `.glassEffect(.regular, in: .capsule)` around an AppKit
  host, or an `NSGlassEffectView` with `cornerRadius`, both in the SDK). The
  text view inside stays `ComposerTextView`. It grows to about 8 lines, then
  scrolls.
- Leading Add button (`plus`) with a menu: Photos…, File…, Location (when
  supported), Poll…. Trailing: Emoji (`face.smiling`, opens the system
  Character Viewer) and Record Audio (`mic`, when voice messages ship). Return
  sends, so there is no visible send button, as in Messages.
- Placeholder: "Message" in encrypted conversations, "Unencrypted Message" in
  unencrypted ones (the Messages "iMessage"/"Text Message" pattern, section
  14). In a thread overlay: "Reply". Read-only rooms (no permission to post):
  the field is replaced by a centred caption, "Only admins can send messages",
  as Messages does for group restrictions (recall).
- Reply and edit modes show a context strip above the text inside the capsule:
  "Replying to Alice" or "Editing", plus a close button. Esc cancels (ES rule
  2).
- Attachments pasted or dropped become chips above the text inside the capsule,
  with a thumbnail and remove button. "Send as file?" for long text stays a
  sheet (ES rule 7).
- The submission notice line (`ComposerNotice`) sits directly above the
  capsule in a small caption with `exclamationmark.triangle.fill`. It is not a
  window banner.
- Slash commands and the unknown-command sheet stay as ES specifies. The
  sheet's wording follows the HIG alert rules (section 30).

**Matrix tuning.** Pills for people and rooms render as rounded tokens in the
text, as Messages renders a mention in the field (recall); in the
transcript a pill naming you follows section 8.2. Formatting
(Format menu, ⌘B, ⌘I, ⌘U) stays, since Messages macOS 27 formats text too
(guide: "Select text in the field to format or animate it").

**Changes to ES/code.** The composer gets a container, a placeholder that
depends on encryption, an Add menu and a reply/edit strip.

**Additions (CR-W14-22; DESIGN.md [C13], [S11] are binding).** Each names the
fact that gates it, and the control is absent where the fact says no:

- Captions: one draft attachment plus text sends one media message with the
  text as its caption, on servers advertising v1.10 or later; otherwise, and
  with several attachments, the text follows as its own message. Placeholder
  "Add a Caption" while the text is empty. A caption that is exactly the
  file's name also follows as its own message, since the spec reads it as
  the file name.
- Stickers send as `m.sticker` through the sticker command. Above the grid,
  the selected pack's header names it and its room ("From Design Review · 8
  stickers"); every pack is a room's `m.room.image_pack` state. A pack tab's
  context menu has "Use in All Conversations" and, after a separator,
  "Manage Packs…" (Recents' menu has Manage Packs… alone; a guest's tabs
  have no menu). Manage Packs… closes the picker and opens "Stickers and
  Emoji", a sheet that removes any `m.image_pack.rooms` reference;
  Done returns to the field. In encrypted conversations the picker ends
  with "Stickers aren't encrypted, so your server can see them.", a footer
  button that shows a short explanation under it in the same popover
  (which grows to hold it), and
  the `:` panel with the static line "Custom emoji aren't encrypted, so
  your server can see them." Packs are room state and account data, so the
  v1.19 added-in tag of `image_packs.md` is not used as a gate.
- `:` results show pack images with shortcode and pack name, list both packs
  on a shared shortcode, list a shortcode that breaks the grammar like any
  other (text colour, no marker: the panel is for choosing, and Room
  Settings' pack editor flags the shortcode for those who can fix it), and
  never turn a typed `:shortcode:` into an emote. An emote in the field is an inline attachment that survives
  editing.
- Location sends one `m.location` fix, Messages' Send My Current Location,
  with the permission prompt, a progress indicator in the plus circle (which
  still opens the Add menu, with Location disabled, and reads "Add, Finding
  your location") and a notice line when it is not allowed or not found.
- Add menu items, the read-only caption and the moderation slash commands
  follow the room's power levels (`RoomCapabilities`); unknown power levels
  leave everything offered. In an encrypted room every Add menu item and the
  read-only caption follow the `m.room.encrypted` level, the type on the
  wire, and a level set only for `m.room.message` there changes nothing. The caption names a role only when everyone
  holding it can post: "Only admins…" for a required level above 50 up to
  100, "Only admins and moderators…" for 50 or less but above the room's
  `users_default`, and otherwise "You can't send messages in this
  conversation". A refused `/invite`, `/kick`, `/ban` or `/topic`
  stays in the field with its own notice sentence. A guest's Photos… and
  Files… open the "Needs a full account" sheet; on a server that
  advertises nothing from v1.2 a guest's menu has no Stickers or Poll
  (section 15).

## 12. Sending states and "Not Delivered"

**Fabric today.** `OutgoingEchoItem` with `OutgoingPhase`: `queued`,
`waiting(Prerequisite)`, `uploading(done,total)`, `sending`, `sent`,
`blocked(SendBlock: contentTooLarge, fileTooLarge, trustPolicy)`,
`failed(SendFailure: rejected(code), encryptionUnsupported, notJoined,
attachmentUnreadable, targetGone, localFault)`. Echoes render in the same
frame. The room list shows failed sends in every filter. A PN notification
category `responseNotSent` exists.

**Apple counterpart.** In Messages, an undelivered message shows a red
exclamation-mark circle beside the bubble and the red caption "Not Delivered"
under it. Clicking the icon offers Try Again (recall, corroborated by
third-party write-ups: slashgear.com, 9to5mac.com).

```
                              ╭──────────────────────╮
                              │ Ship it after review │  ⓘ   ← red exclamationmark.circle.fill,
                              ╰──────────────────────╯       outside the bubble
                                         Not Delivered      ← red caption
   click ⓘ ▸ ┌───────────────────────┐
             │ Try Again             │
             │ Delete Message        │
             │ Copy                  │
             └───────────────────────┘

 waiting (offline / keys / joining):            uploading:
   ╭──────────────╮                               ╭──────────────────╮
   │ On my way    │  (bubble at 60% opacity)      │ [ photo ]        │
   ╰──────────────╯                               │ ━━━━━━━━──  62%  │
      Waiting for network                         ╰──────────────────╯

 blocked by unverified devices:
   ╭───────────────╮
   │ Plans attached│  ⓘ
   ╰───────────────╯
     Not Sent · Alice has a new device    ← red caption names the reason
   ⓘ ▸ Review Devices… | Send Anyway | Delete Message
```

**Design rules.**

- Red is reserved for "will not go without you". `queued`, `sending` and
  `waiting(...)` never show red. They show the bubble at reduced opacity with a
  secondary caption: "Sending…", "Waiting for network", "Joining…", "Waiting
  for encryption keys", "Waiting for the keychain". The caption appears only
  after 2 s, so ordinary sends never flash it.
- `uploading` shows a thin determinate progress bar inside the media bubble.
- `blocked` and `failed` show the red exclamation and a red caption. The
  caption is "Not Delivered" by default, or a short reason where it helps:
  "Not Sent · Too Large", "Not Sent · Alice has a new device", "Not Sent · You
  left this conversation". The menu behind the icon offers only the fixes that
  apply: Try Again, Send as File (too large), Review Devices… and Send Anyway
  (trust policy, C69), Delete Message, Copy. The full reason is in the menu's
  disabled first line and in the accessibility label.
- `encryptionUnsupported`: "Not Sent · Encryption not supported", no retry.
- `rejected(code)` maps through the existing `RoomAdminCopy`-style tables to a
  sentence in the menu header. `M_LIMIT_EXCEEDED` is retried by the queue and
  never surfaces.
- A failure for a message the user is not looking at reaches them in three
  places: the conversation row ("Not Delivered" preview, section 4), the
  `responseNotSent` notification when Fabric is not frontmost (PN), and the
  Dock menu. No banner.

**Matrix tuning.** Federation failures do not produce "Not Delivered": the
homeserver accepted the event, and per-server delivery is not observable
(section 21). "Delivered" means "accepted by your server".

**Changes to ES/code.** None in the data. The echo row presentation is new.

**Additions (CR-W14-26).** Rows for a send whose retries gave up (Not
Delivered, Try Again), for `M_USER_LIMIT_EXCEEDED` ("Not Delivered · Limit
Reached", Learn More only with an `http(s)` `info_uri`), for
`M_RESOURCE_LIMIT_EXCEEDED` (Contact Administrator… only with a `mailto:` or
`https:` `admin_contact`, else Contact Server Support… when the support
document lists a contact, the labels of section 20's cards), and a
secondary, never-red "Waiting · Account Suspended" for a send refused with
`M_USER_SUSPENDED`, which sends by itself when the suspension lifts. A
locked account has no row: section 20's locked state hides the transcript.
An unsent message's context menu carries the same fixes and Delete Message
in place of Undo Send and keeps Copy and Share…. Copy Link, Forward… and Pin
are disabled while the message will still send by itself and absent once it
failed or was blocked (DESIGN 3.12, 3.8.5).

## 13. Details panel (inspector)

**Fabric today.** ES 1.8.2's inspector for thread, members, room info and
search results; `MemberListViewController` ("Loading all members" while
partial); the gallery window (`GalleryViewController`); the room settings,
invite and report sheets. ⌥⌘I is Room Info.

**Apple counterpart.** The Messages details view opens from the contact or
group icon at the top (guide). It holds: "Change Group Name and Photo", the
member list with "Add Member", "Remove From Conversation" in a member's
context menu, the "Hide Alerts" checkbox, "Leave this Conversation" below the
member list, categories such as Photos and Links, and "Share Focus Status" and
read-receipt switches for one-to-one conversations (guide; bundle). ⌥⌘I is
"Open the conversation Info view" (guide).

```
╭──────────────────────────────────────╮  trailing inspector
│                (◉◉)                  │  NSSplitViewItem(inspectorWithViewController:)
│            Design Review             │
│  Weekly crit for the design team…  ⌄ │  topic, expandable, links active
│  #design-review:example.org    ⧉     │  address, copy
│                                      │
│  [ 📞 Call ] [ 📹 Video ] [ ⧉ Link ] │  action buttons row
│──────────────────────────────────────│
│  Hide Alerts                    [ ]  │  Messages wording
│  Send Read Receipts             [✓]  │
│──────────────────────────────────────│
│  🔒 Encrypted                     ›  │  → encryption pane (section 14)
│  Threads                     3 ●  ›  │  → threads list (section 9)
│  Pinned Messages               2  ›  │
│──────────────────────────────────────│
│  24 People                           │
│  (◉) Alice Chen ✓        Admin       │  ✓ = verified (checkmark.seal.fill)
│  (◉) Bob Martinez                    │
│  (◉) bridge-bot          Bot         │
│  Show All 24                      ›  │
│  (+) Add Member…                     │
│──────────────────────────────────────│
│  Photos  Links  Files                │  segmented, grid below (section 26)
│  ▢ ▢ ▢ ▢                             │
│  ▢ ▢ ▢ ▢           See All        ›  │
│──────────────────────────────────────│
│  Room Settings…                      │  admins and moderators (section 18)
│  Report Conversation…                │
│  Leave this Conversation             │  red text, confirmation
╰──────────────────────────────────────╯
```

**Design.**

- An inspector split item, as ES says. It opens from the title capsule, the
  Details toolbar button or ⌥⌘I, and closes the same ways. Below about 900 pt
  of window width it overlays the transcript instead of resizing it, which is
  the split view's own inspector behaviour. (Corrected in 0.1: Messages'
  details is a 300 pt column that always narrows the transcript, and there is
  no Details toolbar button.) The panel is a SwiftUI form
  hosted in `NSHostingController` for the static parts and the existing
  AppKit member table for the list (members can number in thousands).
- For a DM, the panel is a person panel: large avatar, name with verification
  seal, user ID, the same action row, Hide Alerts, Send Read Receipts, "Shared
  Conversations" (Matrix mutual rooms, W12.2), Photos/Links/Files, Block…,
  Report….
- For a space (scope header's Details button, section 5): avatar, name, topic,
  address, member count, "Browse Conversations" (section 16; not for a
  guest), "Invite People…" (at the space's `invite` level), Space Settings…
  for admins and moderators, Leave Space….
- Member list: joined, then invited. Roles are shown as trailing text (Admin,
  Moderator, Bot), not colour. "Loading all members…" stays while the list is
  partial (STARTUP-09). A member's context menu holds Message, Verify…,
  Mention, Copy User ID, and for moderators Remove From Conversation… (guide
  wording) and Ban…. Clicking a member opens their person panel inside the
  inspector with a back button; it holds only the rows about the person
  (DESIGN 3.13's person page).
- Hide Alerts maps to Matrix push rules. Off means the account default. On
  means mentions and keywords only when the global setting "Notify me when my
  name is mentioned" is on (Messages' own setting, bundle), otherwise none.
  This keeps Messages' single checkbox instead of a three-level popup. An
  "All Messages" override for big rooms sits under Hide Alerts as "Notify for
  Every Message" and appears only in rooms whose default is mentions-only. A
  rule stays as written when that global setting changes later.
- Additions of CR-W14-21 (DESIGN 3.13 holds the full wording and states).
  Each names the fact that gates it; an unsupported item is absent, never
  disabled:
  - Member list groups: Asked to Join (CR-W14-19; in a room whose version
    has knocking: each request with its reason, Accept where the user may
    invite and Decline where the user may remove that person), Joined and
    Invited (invited members, then pending third-party invitations by their
    `display_name` only, "Invited by Alice", until any member event Fabric
    received names the token, the invite that a join or decline replaced,
    read from `unsigned.prev_content`, included). Banned people are listed and unbanned only in Room Settings'
    Banned People (section 18). Role text from the power levels, "Creator"
    for a room version 12 creator, as section 18 says. Remove From
    Conversation… (Cancel Invitation… on an invited member), Ban… and a Role
    submenu show exactly when the room's power rules let the user act on
    that member, and not before the power levels are known; Remove, Cancel
    Invitation and Ban ask with a Reason field.
  - Add and the space's Invite People… need the `invite` level. Room
    Settings… and Space Settings… show only to someone whose power changes
    something there. Report Conversation… needs v1.13 and a person's
    Report… v1.14 (also in the member menu, after Block); neither is offered
    to a guest. Their sheets, Report “Design Review” and Report Alice, take a
    free-text reason, Cancel and Report, and end with "Thanks. Your report
    was sent to example.org's administrators." A one-to-one conversation on
    a v1.13 server has no Details report by design (its messages stay
    reportable).
  - A guest's state writes (Remove, Cancel Invitation, Ban, Role, Accept,
    Decline, Change Name and Photo, Room Settings, Unpin) also need the
    server to advertise v1.2, when guests could first send state.
  - Block Alice… asks ("Block Alice?", "You won't see messages or invitations
    from Alice. Alice isn't told.", Cancel, Block); Unblock Alice applies at
    once. Absent for yourself and a guest. Also in the member menu.
  - Pinned Messages: a page of mini bubbles in the pinned list's order,
    displayable pins only; the Details row is there without a count while
    pins resolve and leaves only if none is displayable; in the server notices room, pinned server notices
    are left out (they get the server-notice card, section 20). Unpin needs
    the power to pin; Copy Link always.
  - Shared Conversations: the count (while server pages remain, the larger
    of the server's total `count` and the rows merged so far; once the list
    is complete, its rows), then a page of compact rows, the store's
    conversations at once and the server's pages merged in with Show More,
    rows already shown keeping their place. Asked of the server only when it
    advertises v1.19; otherwise the store's list, captioned only while a
    member list is partial; when the server fails, the store's list with
    section 21's caption. Absent for a guest.
  - Presence: "Online" (always, while `currently_active`), "Online, last
    active 12 minutes ago", "Away", "Last active 2 hours ago", "Offline"; no
    line without presence. The status message follows on its own line.
    Member rows use the short form ("Online", "Away", "Last active 2h
    ago", "Offline"). Opening a person asks once for their presence.
  - Local Time: a static value row in its own box under the header, from the
    profile's `m.tz` on servers advertising v1.16 (owner decision 16, answer 7, the decided
    exception to showing received content whatever the server supports).
  - Hide Alerts and Notify for Every Message work for a conversation with no
    rule yet; absent for a guest.
  - Encryption: the row's second line "Earlier messages may be shared with
    new members" where history is shared; in encrypted conversations the row
    opens the encryption pane, which repeats it and holds "Send message keys
    to:" with Use Default and the three Settings policies under the same
    labels. In an unencrypted conversation "Not Encrypted" is a static row
    with no disclosure.
  - Server Administration: when the account's server advertises v1.18 or
    later and its `m.account_moderation` allows lock or suspend, on a person
    of that server other than the user, a page with Suspend Account and Lock
    Account switches (asking "Suspend Bob's account?" or "Lock Bob's
    account?" before turning on) and the person's sessions and connections
    (whois). A refusal is told apart by reading the capabilities again: "You
    can't suspend or lock Bob's account. Administrators of example.org can't
    act on each other's accounts." or "You're no longer an administrator of
    example.org."; a deactivated account reads "Bob doesn't have an active
    account on example.org." with no Try Again. In the member menu it sits
    after Block and Report…, above the destructive group.
  - A conversation the user is no longer in, one of section 4's held rows
    (owner decision 16, answer 18: removed or banned, held until forgotten;
    left from this Mac, held until section 4 lets it go; left
    on another device, not held, so the inspector closes with the row):
    Details shows what was received
    (header, members without Add, Threads, Pinned Messages without Unpin,
    Encryption, the tabs, the person rows, Report Conversation…) and none of
    the switches or room-changing items; Leave this Conversation becomes
    Forget Conversation… or Remove from List…, whichever the held row's menu
    offers under section 4's facts.
  - Conversation rows and person rows: a person's switches, Encryption,
    Pinned Messages, Leave, the call and search circles and the tabs act on
    the one-to-one conversation, so they appear only in that conversation's
    own Details. The person panel a member click pushes holds the header with
    presence and status, Local Time, Verify, Shared Conversations, Block or
    Unblock, Report… and Server Administration, with a back button to what
    pushed it (the member list, or the Info tab when opened from the member
    grid), one Message circle that opens or starts the one-to-one
    conversation, and no other action circles and no tabs.

**Matrix tuning.** Topic, address, encryption, threads and pinned events are
Matrix rows added between Messages' own rows, in an order that keeps
Messages' order for the rows they share.

**Changes to ES/code.** Search results and the thread timeline leave the
inspector (sections 6 and 9). The gallery becomes a Details section with "See
All" opening the gallery window.

## 14. Encryption, verification and unverified devices

**Fabric today.** EI computes `OwnIdentityState`, `UserIdentityState` and
`MessageAuthenticity` at read time (EI 1.23). Verification flows map to
`VerificationStep` screens (`VerificationSheetView`: incoming request, waiting,
choose method, compare emoji or numbers, QR show and scan via
`CameraScanView`, finished). `SecuritySettingsView` and
`SecurityInputSheetView` handle recovery, backup and key import/export. The
identity-changed health banner sends the user to Security. The send block
`trustPolicy` exists. The timeline has no per-message authenticity marking
yet.

**Apple counterpart.** Messages is end-to-end encrypted with no lock icons.
The Apple feature that matches Matrix cross-signing is Contact Key
Verification in Messages: a verified contact shows a checkmark next to their
name, and when "an unrecognized device" appears on a verified contact's
account, an alert appears inside the conversation (bundle: "Contact Key
Verification" strings in `MessagesAppKitBridgeLocalizable`; recall for
placement). For approving a new device of your own, the counterpart is Apple
Account sign-in on a new Mac, which asks you to approve from another device or
enter a code (recall).

### 14.1 The rule: show only exceptions

| State | Where it shows | How |
|-------|----------------|-----|
| Encrypted room (normal) | room intro row only | "🔒 Messages are end-to-end encrypted." Nothing else, anywhere. |
| Unencrypted room | composer placeholder, room intro, Details | "Unencrypted Message" placeholder; intro "Messages in this conversation are not end-to-end encrypted."; Details row `lock.open` "Not Encrypted" |
| Verified person (`UserIdentityState.verified`) | after their name in header, Details and member list; never in bubbles | `checkmark.seal.fill` in the accent colour |
| Pinned or unverified person | nothing | Apple shows nothing for unverified contacts |
| Identity changed (`changedUnacknowledged`, `verifiedThenChanged`) | inline notice in the transcript at the point of change, and on the composer while it blocks sending | notice card (14.2) |
| Message authenticity warning (`unauthenticatedSource`, `otherUsersDevice`, `deletedDevice`, `senderIdentityChanged`, `identitylessDevice`) | a small glyph beside that bubble; the message shows normally | `exclamationmark.shield` in secondary colour (red only for `otherUsersDevice`), with a popover holding the case's one sentence from DESIGN 3.8.3's table; only `senderIdentityChanged` has a fix (Verify Alice…), the others have none |
| Message from a device its owner has not cross-signed (`notCrossSigned`, owner decision 16, answer 5) | the bubble, collapsed, with the shield beside it; the conversation row's preview; the notification | "Sent from a device Alice hasn't verified" and Show Message; the shield's popover has 3.8.3's sentence and no fix (DESIGN 3.8.3); the preview and the notification read "Alice sent a message from an unverified device" and never carry the text |
| `verified`, `crossSignedUnverifiedUser` | nothing | |
| History shared on invite (`sharedByInviter`, CR-W14-26) | a system line above the first such message, and each message's tooltip and label | "Alice shared earlier messages with you"; "Shared with you by Alice" (DESIGN C11) |
| This Mac unverified (`thisDeviceUnverified`) | first-run step, then Settings badge and one dismissible sidebar footer line | section 23 |
| An open verification request from another of the user's own devices | a tier-2 sidebar footer line of that account (section 20), drawn by W14.11, and the notification (section 27) | the device's glyph, "“Work iPhone” wants to verify." and Verify…, or the no-method line and Ignore; fades out when the request ends (14.3) |
| A notified bridged message (`otherUsersDevice`) | the system notification's body (section 27) | the warning "Unconfirmed sender, via Telegram Bridge" as its own line above the preview (alone at privacy `senderOnly`), with its own string key; the bot's name gives way to its user ID when it is long, ambiguous or copies the claimed sender's (DESIGN 3.27); the claimed sender stays the title or subtitle. The bubble glyph's popover keeps its own text (row above) |

### 14.2 Identity change notice (Contact Key Verification pattern)

```
 ┌───────────────────────────────────────────────────────────────┐
 │ ⚠︎  Alice's identity changed                                  │  centred card in the
 │    This can happen when Alice resets their account or        │  transcript (content layer),
 │    signs in on a new device. Verify Alice again to be sure.  │  not a banner
 │                         [ Verify Alice… ]  [ Not Now ]       │
 └───────────────────────────────────────────────────────────────┘
```

The card is at the transcript position where the change was seen, so later
messages read in context. When the room's trust policy blocks sending (C69),
the composer shows "Sending is paused until you verify Alice or choose Send
Anyway", and failed bubbles carry the "Not Sent · Alice has a new device"
caption of section 12.

### 14.3 Verification sheet

```
╭──────────────────────────────────────────────╮  window-modal sheet
│              (◉)  Verify Alice               │
│   Compare these emoji with the ones on        │
│   Alice's screen.                             │
│                                               │
│   🐶    🔑    🎸    🚀    🌵    🍕    ⚓️        │  7 emoji, 48 pt, names below
│   Dog   Key  Guitar Rocket Cactus Pizza Anchor │
│                                               │
│   [ They Don't Match ]          [ They Match ] │  prominent = They Match
╰──────────────────────────────────────────────╯
 other screens: "Waiting for Alice to accept…" (spinner, Cancel),
 "Choose how to verify" (Compare Emoji | Scan QR Code | Show QR Code),
 "Alice is verified" (✓ seal, Done), failure with the typed reason and Try Again.
```

When both emoji and numbers were agreed, an "Emoji | Numbers" segmented
control sits above the codes (emoji first); switching sends nothing. A failed
verification says why it ended: cancelled elsewhere, the user's own They
Don't Match, a code that isn't the person's, a possible interception
(warning triangle), security keys that didn't match, or several requests
from one device; the sheet's own Cancel simply closes it. A sentence that
says what not to trust names Alice's identity in a person's flow and the
other device ("Work iPhone") in an own-device flow. A request whose methods
Fabric does not support reads "Alice wants to verify, but their device
doesn't offer a method Fabric supports." with Ignore only, in the card
(W14.5 draws it with W14.11's wording and action) and in the notification
(W14.14, PN's `verificationRequestUnsupported` category). The card's button
goes, and the card becomes its past-tense line as every request card does,
while the notification is withdrawn, 2 minutes after the request arrives (sooner if it was sent nearly 10 minutes earlier), or at
once when it is cancelled or another of the user's devices accepts it.

The flow follows `VerificationStep` one screen per step, as today. The
visible changes: one centred column, the person's avatar at the top, Apple's
button order (cancelling action on the left, prominent default on the right,
HIG alerts), and SF Symbols instead of text-only states. The incoming request
arrives as a notification ("Alice wants to verify", category
`verificationRequest`), and inside the app as an inline card in the DM,
never as an unsolicited sheet. A request from another of the user's own
devices arrives as to-device messages with no conversation, so it shows as
a tier-2 sidebar footer line of that account (section 20): the device's
glyph, "“Work iPhone” wants to verify." and Verify…, or, when the device
offers no method Fabric supports, "“Work iPhone” wants to verify, but
Fabric doesn't support its methods." and Ignore. The line follows the same
deadlines and fades out when the request ends (DESIGN 3.14). W14.11 draws
it in the footer with W14.13's [C19] view, as it draws the lines of skipped
first-run steps, and its check fails if the request reaches the window only
as a notification.

### 14.4 Own devices and recovery

- "Verify This Mac" follows Apple's device approval: a sheet with two choices,
  "Use Another Device" (it requests verification from own devices and shows
  the emoji comparison) and "Use Recovery Key", plus a quiet "Reset
  Identity…" link that leads to the destructive-consent flow.
- Recovery setup uses Apple's recovery-key presentation (System Settings >
  Apple Account > Sign-In & Security > Recovery Key, recall): show the key in
  a monospaced grouped field with Copy and Save to File…, then ask the user to
  type part of it back. It runs as a sheet from Settings > Privacy &
  Security and from first run.
- The recovery row reads the EI 1.26 verdict: one line ("Recovery is set
  up.", "Your recovery key doesn't hold all your keys yet.", …) and at most
  one fix button per verdict, as System Settings shows an account problem.
  Reset Key Backup… appears only here, beside Enter Recovery Key… for an
  untrusted or mismatched backup, through the destructive consent.
- Key backup is a checkbox, "Back up message keys", under the recovery row,
  following `m.key_backup` (unset follows whether Fabric actually backs up);
  unchecking asks "Turn Off Key Backup?" first.
- Get Sign-In Code… (only for an account signed in through the legacy API,
  with `m.get_login_token` enabled, on the account's Devices tab; on a
  server with both APIs an account signed in through OAuth has none) follows Apple's
  Get Verification Code: after the UIA sheet, a sheet with the code, Copy, a
  countdown to the code's expiry, Done, and a "Try again in 30 seconds."
  countdown, from the server's `retry_after_ms`, when it rate-limits Get New
  Code.
- These rows sit in Settings panes W14.9 builds; W14.9 provides their slots
  (section 24).
- The sessions list (devices) uses System Settings' Apple Account device list:
  rows with device glyph (`laptopcomputer`, `desktopcomputer`, `iphone`),
  name, "This Mac", last seen, and a verified seal. Selecting a row shows
  details with Rename… and Sign Out… (UIA sheet if required). On a server
  that uses OAuth 2.0 the list and Rename… stay, and Sign Out… becomes a
  deep link into the server's account page, marked with
  `arrow.up.forward.app`, with the first action its metadata lists: "Sign
  Out…" (`org.matrix.device_delete` and the device ID), "Show Device…"
  (`org.matrix.device_view`) or "Show Devices…" (`org.matrix.devices_list`),
  otherwise a line; no deletion request is ever sent there (DESIGN 3.24.3).

**Changes to ES/code.** A per-message authenticity glyph is added to the
timeline item (`EventHeader` carries no authenticity today; it needs
`MessageAuthenticity` from `DecryptedPayloadReader`, as EI S4 lists). An
inline identity-change notice item is added. The identity banner leaves the
global banner area for the inline card (own identity changes stay in the
status area, section 20).

## 15. Invites, room previews and unknown senders

**Fabric today.** Invites are a DC list section with a PN `invite`
notification (Accept, Decline). `RoomPreviewModel` shows the summary and then
a peek of world-readable rooms, in memory only. There is no invite screen in
code.

**Apple counterpart.** macOS 27 Messages filters unknown senders out of the
main list into an "Unknown Senders" folder. "Links and images from unknown
senders stay hidden until you decide a sender is legitimate", and "Mark as
Known" is offered on the conversation (guide, What's new and Screen and
filter). Older Messages shows "Report Junk" under a message from an unknown
sender (recall).

```
 list row:
 ●  (◉) Climbing Club            9:12 AM
        Sam invited you

 transcript area for an invite:
                       (◉◉)
                   Climbing Club
          Weekend climbing in the Bay Area.
         #climbing:example.org · 212 people
               Sam Taylor invited you
                                                  ← world-readable: peeked messages,
   ╭────────────────────╮                            dimmed, read-only
   │ Saturday at 8?     │
   ╰────────────────────╯
 ╭──────────────────────────────────────────────────────────╮
 │   [ Decline ]   [ Block Sam… ]          [ Join ]          │  replaces the composer
 ╰──────────────────────────────────────────────────────────╯
```

**Design.**

- Invites from people you share a conversation with appear in All, at their
  time position, with a blue dot and the preview "Sam invited you".
- Invites from people you share no conversation with go to **Unknown
  Senders**, the Messages macOS 27 list, with a count in the Filter menu. In
  that list, avatars, room avatars and topics with links are hidden until the
  user joins or chooses "Show Details". This is the macOS 27 rule that links
  and images from unknown senders stay hidden, applied to Matrix invite spam.
- Selecting an invite shows the room intro (section 7) and, for a
  world-readable room, the peeked history dimmed and read-only. The composer
  is replaced by a glass action bar: Decline, Block [Person]… (ignores the
  user and declines), and the prominent Join.
- Room previews from links and directory results (`RoomPreviewModel`) use the
  same intro and peek, with [C14]'s bar for an unjoined room (no Decline or
  Block): Join, Ask to Join with an optional message, "Request sent", or a
  caption, as [C14]'s join conditions give it (DESIGN 3.15).
- Room links (wave 14 addition, CR-W14-24; DESIGN 3.15 is binding). A room
  link without `action` opens the joined conversation, the held invite or
  the preview with its bar, and asks nothing. A `matrix:` link with
  `action=join` (`appendices.md`: "The client should prompt for confirmation
  prior to joining the room, if the user isn't already part of the room")
  opens the same way and then shows a sheet over the preview that follows
  the bar's decision: 'Join "Climbing Club"?' (Cancel, Join), or 'Ask to
  join "Climbing Club"?' with an optional message where the bar would ask to
  join (`knock` in a room version with knocking, on a server that
  advertises v1.1 or later, where `POST /knock` begins; `knock_restricted`
  in one with it, on a server that advertises v1.3 or later, when the
  account is in none of the allowed rooms or they are not known), exactly
  where [C14]'s bar offers Ask to Join. Room versions are opaque strings: only the versions v1.19
  defines with a feature have it (DESIGN 3.15's version-features rule), and
  an unrecognised version such as `org.example.foo` needs an invitation. No
  sheet appears for a joined
  room (it opens), a pending request, a ban, a refused request, a
  `restricted` room whose allowed rooms the account is not in, or a room
  that needs an invitation; the bar's caption or state says why. A guest
  gets ES 1.4.7's lines and sheets. Nothing is sent until the sheet's
  default button is pressed, and a sheet appears only while its room is
  still the shown destination. On event and person links the action is
  ignored.
- Added by CR-W14-19 (DESIGN 3.15, W14.10): the preview is a content-pane
  presentation over `RoomPreviewModel`, opened from the directory's View,
  room and alias links and "Have an address?". A world-readable room's peek
  keeps following the room through `GET /events` while the preview is open,
  with no unread marks, and stops when it closes. The bar is [C14]'s, with
  its join conditions (W14.7): what it offers follows the join rule, the
  allowed rooms, the room's version against the server's `m.room_versions`,
  the spec version that added the rule (knock v1.1, restricted v1.2,
  knock_restricted v1.3) and the account's access; the intro is [C23]'s
  (W14.5), the summary gate (v1.15, or `im.nheko.summary`) is the preview
  pane's (DESIGN 3.15), and a guest reads the summary without its token (ES
  1.3.7), falling back to the room's state when the server refuses it.
- The intro's line (W14.5, DESIGN C23): when no peeked messages show under
  the intro, one line says what lets the user see them, following the bar:
  "Ask to join to see messages" only where the bar offers Ask to Join,
  "Join to see messages" only where it offers Join, and no line over a
  caption (a guest in a knock room, a room version or server without
  knocking). Never two lines.

**Changes to ES/code.** An invite/preview presentation of the content pane is
added. Unknown Senders is a new list derived from "shares a joined room with
the inviter" (DC query). (Withdrawn in 0.1: no Fabric document defines
Unknown Senders, so DESIGN.md revision 2 drops the list and its DC change.)

**Additions (CR-W14-22; DESIGN.md [C14] is binding).**

- Join and Ask to Join follow the room's join rule and version and the
  server's facts: the room's version must be in the server's
  `m.room_versions`, else "example.org can't join this conversation";
  `knock` needs v1.1, `restricted` v1.2 and `knock_restricted` v1.3, and
  each a room version the feature matrix lists for it ("7", "8" and "10"
  onwards, matched as strings; a version v1.19 does not define has none of
  them, DESIGN 3.15's version-features rule), else the needs-an-invitation
  caption. A `restricted` room shows Join only
  to a member of an allowed room or space and otherwise "Only members of
  Fabric Team can join this conversation"; an allow list known to be empty
  gives the needs-an-invitation caption, and a directory entry, which
  carries no allow list, offers Join until the summary says otherwise. A
  `knock_restricted` room shows Join alone to such a member and Ask to Join
  alone to anyone else, or when the allow list is not known, never both.
  The allow list is known only where a source states it: the summary's
  `allowed_room_ids` when present (an omitted field is unknown), a peeked
  or left room's `m.room.join_rules` `allow`. Where a row gives Join and
  the room's guest access is known and not `can_join` (from a peeked
  room's state, else the summary's or the directory chunk's
  `guest_can_join` read without the guest's token, else a left room's
  state, DESIGN 3.15), a guest gets Create
  Account… and the caption "This conversation doesn't allow guests" in
  place of Join. Ask Again and Rejoin follow the same conditions.
- The bar picks its row in one order: a step in progress, invite, request
  pending, ban, request not accepted, the held-conversation rows, a
  preview (the upgrade bar when the room's state names a successor,
  otherwise its join conditions), then for a joined room the upgrade bar
  ahead of the read-only caption (an upgrade raises the old room's posting
  level, so most members would otherwise read it as read-only), a guest's
  send row, the read-only caption, the trust-policy pause and the field.
  Before v1.2 a guest may send only `m.room.message`, so on a server that
  advertises nothing from v1.2 a guest in an encrypted conversation reads
  "Guest accounts can't send messages in this conversation" with Create
  Account…, and in an unencrypted one the Add menu has no Stickers or
  Poll.
- Held conversations (owner decision 16, answer 18): the bar reads "You
  left this conversation" after a leave from this Mac, "You were removed
  from this conversation" after a removal and "You were banned from this
  conversation" after a ban, each with the held row's list item from
  section 4: Forget Conversation… where the forget facts allow it, and
  otherwise (the server forgets on leave, or a guest) Remove from List… on
  the removed and banned bars, with the same alert, while the "You left"
  bar has no list button. Rejoin or Ask to Join shows only where the join
  conditions give one (never after a ban); in an upgraded room the You
  left and Removed bars offer Go to New Room in that place. The line and
  the list item stay whatever the conditions say. A room the user is
  banned from, seen only as a preview, reads "You're banned from this
  conversation".
- Ask to Join (a full account) turns the bar into Cancel, a field "Add a
  message (optional)" without the plus and emoji circles, and Send Request
  beside the field; the text is the knock's reason. Pending: "Request sent"
  with Cancel Request (a `/leave`). An invite that answers the knock becomes
  the invite bar; a refusal reads "Your request to join wasn't accepted"
  with Ask Again. Invite-only rooms read "You need an invitation to join
  this conversation". The bar's captions have no closing period. Asking
  is written on the bar because the bar is already on screen; a link with
  `action=join` asks in a sheet, since it can open before any bar shows.
- The invite bar's Block Sam… asks first ("Block Sam?", "You won't see
  messages or invitations from Sam, and this invitation will be declined.",
  Block destructive, Cancel the default), then adds Sam to
  `m.ignored_user_list` and declines; a decline that finds the invite
  already rejected by the server counts as done. Guests get Decline and Join
  only.
- Go to New Room, on the bar, joins the successor via the tombstone
  sender's server and selects it; "Joining…" keeps its Cancel link while
  the join queue retries. It has one gate, `offer(for:)`. On a v1.15
  server Fabric reads the successor's summary first and runs the join conditions on it: a version the user's server
  doesn't offer gives "This conversation continues in a new room
  example.org can't join", an invitation-only successor "This conversation
  continues in a new room you need an invitation to join", each with no
  button, and a knock successor opens its preview at Ask to Join. A guest
  whose successor refuses guests reads "The new room doesn't allow guests"
  with Create Account…. Unknown means offered. The bar is the one place
  Go to New Room shows: joined, held after a leave from this Mac or a
  removal (in the join slot), or in a preview whose state names the
  successor. The tombstone's line in the transcript (DESIGN C11) states
  the upgrade with no button (DESIGN 1.5, 4.4).

## 16. Room directory, space browser and joining

**Fabric today.** `DirectoryView` (search a server's public rooms, paging,
join), `SpaceExplorerView` (a space's children via `/hierarchy`, Join, Join
all with a report), ⌘J Join Room. W12.2 adds aliases, previews, room summary
and server ACL display.

**Apple counterpart.** Messages has nothing comparable. The closest Apple
patterns are search-and-list browsers: the App Store's search results list
(rows with icon, name, one-line description and an action button) and
Podcasts' search. Joining by address matches typing an address into Messages'
To field.

```
╭────────────────────────────────────────────────────────────╮  sheet, 560 x 600
│ Browse Public Rooms                                        │
│ 🔍 Search rooms                     on [ example.org ▾ ]   │  server popup: your server,
│────────────────────────────────────────────────────────────│  recent servers, Other…
│ (◉) Matrix HQ                                     [ Join ] │
│     The Matrix project's main room · 12,402 people         │
│ (◉) Climbing                             [ View ] [ Join ] │  View = preview first,
│     Weekend climbing in the Bay Area · 212 people          │  world-readable rooms only
│ …                                                          │
│                       Load More                            │
│────────────────────────────────────────────────────────────│
│ Have an address? #room:server              [ Open ]        │
│                                               [ Done ]     │
╰────────────────────────────────────────────────────────────╯
```

- A sheet from File > Browse Public Rooms… (⌘J kept as ES says), the Filter
  menu and the search field's "Open #room:server" suggestion.
- Rows show avatar, name, a one-line topic, and member count. The trailing
  control is what the preview's bar would offer (below). A world-readable
  room also shows View before it, whatever it is; View opens the preview
  (section 15) in the main window and closes the sheet.
- A failed directory query shows inline in the list area with a retry, using
  the federation wording of section 21 when the chosen server is remote.
- Space browser: the same list layout inside the space's Details ("Browse
  Conversations") or from the sidebar's "N more conversations to join" row.
  Rows are grouped by subspace, each with the bar's outcome, and "Join All"
  in the footer, which joins only the rows that offer Join (never a knock,
  absent when no row offers Join). The Join All report becomes per-row states: Joined ✓, Queued (clock
  glyph, "Will join shortly"), Failed (red with reason).
- Added by CR-W14-19 (DESIGN 3.16, W14.10): each row shows what the
  preview's [C14] bar would for the same room: Join, Ask to Join (a popover
  with an optional message, then "Request sent"), Ask Again, or [C14]'s
  caption in its words under the topic ("Your request to join wasn't
  accepted" with Ask Again, a guest's caption with Create Account…). The
  room version and allowed rooms come from the room summary for the few
  knock and restricted rows of the directory (the preview pane's summary
  gate; a guest's read goes without its token and only for `knock`,
  `knock_restricted` and world-readable `restricted` rows, which
  `room_summary.yaml` lets a server answer without one, and the chunk's
  `guest_can_join` gives a guest's guest access), with the button disabled while
  it is read, and from the hierarchy chunk in the space browser (v1.15); a
  version the server doesn't offer gives "example.org can't join this
  conversation"; unknown facts follow [C14]. When the account's server has bridges
  (`/thirdparty/protocols`), the server pop-up gains a Networks section
  (Matrix, each protocol instance, All Networks) that scopes the list
  (`third_party_instance_id`), and "Find a Channel…" searches a network's
  locations by its `location_fields`. The space browser gains "Add
  Conversations…" and a row menu item "Remove from Space" for people whose
  power allows `m.space.child`. Join All joins only the rows whose outcome
  is Join.
- A guest (ES 1.4.7, 1.3.7; DESIGN 3.16): the list is read without the
  guest's token, and the search field is absent, because search terms need
  a full account. When the server refuses that read, which a default
  tuwunel does, the list area reads "example.org doesn't show its room
  directory to guests." with Create Account…, and "Have an address?" still
  opens previews. A guest never reaches the space browser (space browsing
  needs a full account), so its guest captions appear on directory rows
  only.

## 17. New message, create room and invite people

**Fabric today.** `CreateRoomView` (name, topic, private/public, encryption,
address, invitees, space flag), `InviteView` (list of Matrix IDs, per-person
results), ⌘N New Message and ⇧⌘N New Room (ES).

**Apple counterpart.** The Compose button opens a new conversation with a
"To" field that takes names and addresses, plus an "Add" button. The
conversation starts when you send. Adding people to a group is "Add Member"
in details (guide).

```
New Message (⌘N): the transcript pane becomes
╭──────────────────────────────────────────────────────────╮
│ To: (Alice Chen ×) (bob@… ×) ali|                    (+) │  token field, people search
│     ┌──────────────────────────────────┐                 │  (user directory + known people)
│     │ (◉) Alice Chen   @alice:ex.org   │                 │
│     │ (◉) Ali Rahman   @ali:matrix.org │                 │
│     └──────────────────────────────────┘                 │
│                                                          │
│                      (empty transcript)                  │
│ ╭──────────────────────────────────────────────────────╮ │
│ │(+) Message                                       (☺) │ │
│ ╰──────────────────────────────────────────────────────╯ │
╰──────────────────────────────────────────────────────────╯
 one person  → DM (reuses an existing DM if there is one)
 several     → private encrypted group, named later from Details
```

- ⌘N follows Messages exactly. The transcript pane shows a To: token field
  (`NSTokenField`) with people suggestions. Sending the first message creates
  the room (a DM for one person, otherwise an encrypted private group). A
  "New Message" row appears at the top of the sidebar while composing, as in
  Messages (recall).
- ⇧⌘N "New Group or Room…" opens the full create sheet for named rooms, public
  rooms and spaces. It is grouped in a System Settings-style form: Name, Topic,
  then "Who can join": Only Invited People / People in [Space] / Anyone
  (needs an address; the full list by room version is CR-W14-19's below), then "End-to-end encryption" (on, locked after
  creation, with the explanation), then People. "Create Space…" is the same
  sheet in space mode, from the Compose button's menu.
- Invite: "Add Member…" in Details opens a sheet with the same token field and
  per-person result rows after sending (Invited ✓, Already a member, failed
  with reason).
- Added by CR-W14-19 (DESIGN 3.17, W14.10): "Who can join" is a pop-up of
  the five join rules as parallel noun phrases (Only Invited People, People
  in Design Team, People Who Ask to Join, People in Design Team or Who Ask
  to Join, Anyone), limited to those of the room version Fabric will create
  (`m.room_versions` default, by the spec's feature matrix; a custom version
  unlocks none) and to the spec versions that added them, with space tokens
  for the space-naming rules (only with a joined space) and, for the rules
  that ask, the footer "Requests to join appear in the member list. People
  who can invite choose who joins." (W14.8's Asked to Join group); a room
  created inside a space scope is added to it where the account may send
  `m.space.child`; co-creators (owner decision 16, answer 3) for version 12,
  as a checkable "Co-creator" item in each person token's menu; email and
  phone tokens through the identity server the account chose (owner
  decision 16, answer 8: Use, Choose Another…, Don't Use, then its terms
  with Agree), resolving to
  the bound person, or for an unbound email address an invitation by email
  (an unbound phone number reads "No one on Matrix uses this number.", since
  invitations go by email only); "Find on Another Network…" in the people picker; a
  `matrix:` person link with `action=chat` opens the existing direct
  conversation or a filled-in New Message that creates nothing until sent.

## 18. Room settings

**Fabric today.** `RoomSettingsView`: name, topic, join rule (invite, public,
knock), history visibility (invited, joined, shared, world-readable),
encryption (switch on only). W12.2 adds aliases, upgrades, server ACL display,
guest access and moderation policies.

**Apple counterpart.** In Messages, "Change Group Name and Photo" from details
opens a small sheet with name, monogram or photo, and Done (guide). Beyond
that, System Settings' grouped forms.

- "Change Name and Photo…" in Details, for anyone allowed, is the Messages
  sheet: large avatar with Edit, name field, Done. It covers the common case.
- "Room Settings…" (admins and moderators) opens a sheet with a grouped form in
  sections: General (name, topic, address and published addresses), Access
  (who can join, guest access, "Visible in the room directory"), History
  ("New members can read": Since They Were Invited / Since They Joined /
  Everything / Anyone, Even Without Joining), Encryption (status; enabling is
  a confirmation alert), Permissions (role popups per action), Moderation
  (banned people, blocked servers, the W12.2 server ACL display read-only for
  non-admins), Advanced (room version, Upgrade Room… with explanation,
  internal ID with copy).
- Sections longer than one screen use the form's own scrolling. No tabs inside
  the sheet.
- Added by CR-W14-19 (DESIGN 3.18, W14.10), each row offered only where the
  room and the user's power allow it (owner decision 15): General's "Address:"
  pop-up of the main and alternative addresses only, whose "Edit
  Addresses…" item opens a sheet with Alternative Addresses and, closed by
  default, All Addresses on example.org; Access's join rule pop-up by room
  version and advertised version, keeping `restricted`, `knock_restricted`
  and the `allow` list, with the upgrade footer only where Upgrade Room… is
  offered and would add the rules, and the directory switch; History's
  footer that says encrypted messages sent with a shared setting may be
  shared with people invited later; Permissions'
  per-action pop-ups and Roles list, capped at the user's own level, with
  version 12 creators fixed; Moderation's Banned People with Unban, Blocked
  Servers (editable for admins, with Allowed Servers and the IP switch; a
  first ACL allows `*`, and an ACL without `allow` reads as allowing no
  server) and Policy Server (owner decision 16, answer 2, settable from
  v1.18, always shown when set, "Not in use" when no user of its server has
  joined, and settable only once one has: before that the Set… sheet shows
  "Someone from policy.example.org needs to join this conversation first."
  in place of Use Server and writes nothing); a new Stickers and Emoji section between Moderation and Advanced
  with a pack editor whose shortcode problems are secondary help text, and,
  in encrypted rooms, the note that pack images aren't encrypted (using a
  pack everywhere is the sticker picker's pack tab menu, §11, W14.7);
  Advanced's version row with the unstable advice and an Upgrade Room…
  sheet listing every other offered version, with co-creators. Change Name
  and Photo sets `m.room.avatar` and removes it with Remove Photo.

## 19. Multiple accounts

**Fabric today.** Several accounts can exist. The window shows one account at
a time (`AppComposition` picks the selected account and swaps
`AccountSession`). Navigation to another account's destination opens that
account. Notifications are per account. The quit sheet names accounts by user
ID.

**Apple counterpart.** Messages has one account. Mail is the Apple app with
several accounts: accounts in Settings > Accounts (a list on the left with +
and −, details on the right), and mailboxes per account in the sidebar
(recall).

**Design.**

- One window shows one account, as the code does. The Filter menu's first
  section lists accounts (avatar, display name, user ID) when there is more
  than one, with a checkmark on the current one (section 5 sketch). Switching
  keeps each account's last scope and conversation.
- File > New Window opens a second window. A window's account is chosen in its
  own Filter menu, so two accounts can sit side by side. (Withdrawn in 0.1:
  multiple windows have no source in Fabric's documents.) When there are several
  accounts, the window title (Window menu, Mission Control) is the account's
  user ID.
- With more than one account, the sidebar search's placeholder names the
  account ("Search omar@work.example"), and the account avatar appears as a
  small badge on the Filter toolbar item, so the current account is always
  visible.
- Notifications carry the account in the subtitle only when there are several
  accounts. Clicking one switches the window to that account.
- Unread on other accounts: a dot on the Filter item and a dot on the account
  row in the menu. The Dock badge sums all accounts (PN `DockBadge`).
- Settings > Accounts is Mail's Accounts pane (section 24).

**Changes to ES/code.** An account section in the Filter menu, the
per-window account binding, and a title that carries the account.

## 20. Health and status

**Fabric today.** One banner area above the timeline, highest severity
first, one visible (`HealthBannerView`, `BannerContent`, `BannerCopy`):
storage (full, unavailable, read-only, corrupt), session (soft logout, device
revoked, retired, restricted), delivery (`DeliveryProblem`: Login Items
approval, agent not running, notification permission, sync stalled and
others), offline (after 3 s), ownership blocked, sealing key waiting, identity
changed. Catching up is progress, not a banner (`catchUpLine`). There is a
migration banner with a progress bar (`MigrationBannerView`) and the quit
sheet.

**Apple counterpart.** Apple apps avoid window banners for background state.
Mail shows a per-account status glyph in the sidebar with a popover that
explains it ("server not responding", recall). Photos and Music show library
sync progress in a footer at the bottom of the sidebar (recall). An alert is
used only when the user must act now (the HIG notifications page says to use an alert, not a
notification, to show an error message).

Three tiers:

```
Tier 1: sidebar footer (waiting states, nothing to do)
╭──────────────────────────────────────╮
│ …conversation list…                  │
│──────────────────────────────────────│
│ ◌  Offline · Fabric will reconnect   │   footer status line, secondary text,
│    Catching up on 3,204 messages…    │   optional determinate bar (migrations)
╰──────────────────────────────────────╯

Tier 2: sidebar footer with a button (the user should act, nothing is lost)
│ ⚠︎  Notifications are off for Fabric  │
│                        [ Turn On… ]  │

Tier 3: card at the top of the transcript (the account cannot work without you)
 ┌───────────────────────────────────────────────────────────────┐
 │ ⚠︎  Your session ended. Your messages and keys stay on this   │  content-layer card,
 │    Mac.                                   [ Sign In Again ]   │  not glass
 └───────────────────────────────────────────────────────────────┘
```

| Fact | Tier | Wording pattern (keeps BannerCopy's sentences, Apple tone) |
|------|------|------------------------------------------------------------|
| `offline` (after 3 s), `catchingUp(.slowLink/.serverPreparing)`, migration running, `ownershipBlocked`, `sealingKeyWaiting`, `agentOutdated` | 1 | "Offline · Fabric will reconnect", "Catching up…", "Updating your messages… 42%" |
| `delivery(.loginItemNeedsApproval / .agentNotRunning / .notificationsNotAuthorized)` | 2 | "Fabric can't notify you while it's closed" plus Open Login Items… or Turn On Notifications… |
| `syncStalled`, `catchUpKeepsFailing`, `serverResponsesUnreadable`, `posterStalled` | 2 | with Details… opening a popover of the full sentence |
| `storage(.full)` | 3 | "Your disk is full. New messages can't be saved." Show Storage… |
| `storage(.corrupt / .readOnly)`, `keyMissing`, `retired`, `deviceRevoked` | 3 | Review… opens the existing sheets |
| `session(.softLoggedOut)` | 3 | Sign In Again |
| own `identityChanged` | 3 | Open Security… |
| `serverNotice(active)` (a pinned `m.server_notice` in the room tagged `m.server_notice`; CR-W14-25) | 3, or a tier-2 line "Message from example.org" while a higher-ranked card is up (DESIGN 3.20's ranking: health cards, suspended, resource limit, notice) | "Message from example.org" and the notice, Contact Administrator… (only a `mailto:` or `https:` `admin_contact`), Show Notice (no key equivalent); `usage_limit_reached` with the triangle and not dismissible, any other type with `info.circle.fill` and dismissible until another notice; cleared when unpinned; never in Details > Pinned Messages (section 13, W14.8's CR-W14-21) |
| `delivery(.resourceLimited(adminContact:, message:))` (`M_RESOURCE_LIMIT_EXCEEDED`; CR-W14-25) | 3; dismissible unless the sync engine's retry waits on the limit; a pinned `usage_limit_reached` notice's card stands for both | "example.org has reached a usage limit", "example.org may refuse messages and other changes from @you:example.org until an administrator raises the limit.", the server's message, Contact Administrator… by the same rule; cleared when a later state-changing request succeeds |
| `session(.restricted(.locked))` (`401 M_USER_LOCKED`; CR-W14-25) | no card: the window's locked state (DESIGN 3.3), the sidebar and pane states of section 31 | "Your Account Is Locked"; Contact Server Support… only when the support document lists a contact or a support page (`offered`, not while the read is unfinished or failed); filters and Find disabled; shown from the first frame after a relaunch while the stored lock holds; cleared when a rate-limited `/sync` succeeds |
| `session(.restricted(.suspended))` (`403 M_USER_SUSPENDED`; CR-W14-25) | 3, dismissible; no control is disabled, each refusal shows where its action does (a send waits, section 12) | "Your account is suspended", Contact Server Support… by the same rule; a tier-2 line with that title and button while a health card is up; cleared when a later request of a refused kind succeeds |
| another person's identity change | inline card (section 14.2) | |

- At most one tier-3 card per account, as ES requires one banner. Tier 1 and 2
  lines stack in the footer, at most two lines, with the rest under "More…".
- Tier-3 cards are dismissible only when the condition allows reading
  (storage full: yes; soft logout: yes, the card comes back on next launch).
- The quit sheet stays a sheet (section 30).

**Changes to ES/code.** The single banner area becomes the three tiers.
`BannerContent.Severity` (`attention`, `waiting`) maps to tiers 1 and 2/3,
and storage and session facts become tier 3.

## 21. Federation and server errors

Matrix-specific. Messages has no federation, so the patterns come from Mail
(an account's server not responding) and Safari (a site that can't be
reached), written the way Apple's alerts are written (HIG alerts).

| Situation | Where | Design |
|-----------|-------|--------|
| Joining a room whose servers don't answer (`/join` 502/504, `M_UNKNOWN` from the remote join) | the Join button's row or preview | inline under the button: "Couldn't reach example.org, which hosts this room. Fabric will keep trying." Join becomes "Joining…" and the queue retries (DC queues joins); the user can Cancel |
| Join refused (`M_FORBIDDEN`, server ACL, banned) | same place | "You can't join this room. Its admins don't allow people from your server." (ACL) or the refusal sentence from `RoomAdminCopy` |
| Preview of a room on an unreachable server | preview pane | the room intro with what is known, and "Messages from this room aren't available right now" with Try Again |
| Directory of a remote server unreachable | directory list | inline empty state: "matrix.org isn't responding." with Try Again |
| A person's server unreachable (profile or keys query fails) | person panel, member row | secondary line "Their server isn't responding". Verification is disabled with the reason. No red |
| Your server doesn't answer `/mutual_rooms` or refuses its `from` | the person panel's Shared Conversations page | the conversations on this Mac stay listed, with the caption "Your server didn't list shared conversations; showing the ones on this Mac." and Try Again. No red |
| Your own homeserver unreachable | sidebar footer (tier 1) | "Can't reach example.org · Fabric will keep trying" (rather than a generic "Offline" when the network is up) |
| Your server rejects a send | message caption (section 12) | "Not Delivered", the reason in the menu |
| Events arriving late from slow servers | transcript | inserted in order with no marker. If an event lands above the read marker, the anchored update keeps the reading position (ES C93) |
| Room upgraded (tombstone) | transcript, composer | the tombstone line "Bob upgraded this conversation to a new room" (DESIGN C11), and the composer replaced by the bar "This conversation continues in a new room" with Go to New Room (DESIGN [C14]); the line carries no action, the bar being the one place Go to New Room shows (also on the held bars after a leave or removal, and in a preview whose state names the successor), and a successor the user's server can't join gives the bar's caption with no button |
| Server ACL in effect | Room Settings > Moderation | "Blocked Servers", editable for people whose power allows `m.room.server_acl` and read-only for others (W12.2, CR-W14-19) |
| Account limit reached (`M_USER_LIMIT_EXCEEDED`, CR-W14-19) | next to the create, join, invite or upload control that failed (the room photo, a pack's images and photo) | "You've reached a limit on example.org.", plus "This limit can be raised." when `can_upgrade`, and "Learn More" for an http(s) `info_uri`; no Try Again, no red |

No federation error ever uses red, except a send that definitively failed.
Federation trouble is weather, not the user's fault.

## 22. Sign-in, registration and re-authentication

**Fabric today.** A sign-in window (screenshots: "Sign in to Matrix" title,
a local-network warning, User name and Password fields, Sign In, Create
Account and Use a Different Server links). `SignInState`: asking server,
discovering, confirming server, choosing methods, working (password, SSO,
OAuth, device grant, creating account), device grant (code and QR), and
registration. `ReauthenticationView`, `UIAStageView`, the retired-session
sheet and `SystemWebAuthenticator` (ASWebAuthenticationSession).

**Apple counterpart.** Apple Account sign-in in Setup Assistant and in System
Settings: a centred column with the product icon, a large title, one short
sentence, one field at a time ("Email or Phone Number"), a prominent Continue
button, secondary links below ("Forgot password?", "Create Apple Account"),
and the next step sliding in with a Back button (recall). Device approval
mirrors "Sign in with your iPhone" on Apple TV, with a QR code and a code to
confirm.

```
╭──────────────────────────────────────────────────╮   window, 520 x 600, no toolbar,
│                                                  │   centred column 320 pt
│                   [ app icon ]                   │
│                                                  │
│               Sign in to Matrix                  │   large title
│     Use your Matrix ID, or the address of your    │
│     server.                                       │
│                                                  │
│      ╭──────────────────────────────────╮        │
│      │ @you:example.org                 │        │   one field
│      ╰──────────────────────────────────╯        │
│                                                  │
│──────────────────────────────────────────────────│
│  ‹ Back                          [ Continue ]    │   bottom bar, as Setup Assistant;
╰──────────────────────────────────────────────────╯   Continue prominent, Return

step 2 (server supports OAuth):          step 2 (password):
  (◉) example.org                         (◉) example.org
  [ Continue with example.org ] → browser  Matrix ID, Email or Phone Number
  Sign In with Another Device…            ╭──────────────────────────────╮
                                          ╰──────────────────────────────╯
        Create Account…                   Password
                                          ╭──────────────────────────────╮
                                          ╰──────────────────────────────╯
                                                         Forgot Password?
                                                Create Account…
                                            Other Sign-In Options ⌄
                                              Use a Sign-In Code…
                                              Continue as Guest…
  ───────────────────────────────         ───────────────────────────────
  ‹ Back                                  ‹ Back               [ Continue ]

step 2 (legacy server listing m.login.password and m.login.sso):
  (◉) example.org
  Password
  ╭──────────────────────────────╮
  ╰──────────────────────────────╯
                 Forgot Password?
  ──────────── or ────────────            divider: `separator` lines, "or"
  [ (◦) Google                   ]        provider buttons, icon when sent
  [     Example SSO              ]
           Create Account…
           Use a Sign-In Code…            one uncommon way in: a link, no menu
  ───────────────────────────────
  ‹ Back               [ Continue ]       Continue signs in with the password
```

Step 2 keeps one order (DESIGN.md 3.22, CR-W14-23): the methods (password
fields, then an "or" divider and the browser buttons, OAuth's "Continue
with example.org" or the SSO provider buttons, when the page has both, then
Sign In with Another Device…); Forgot Password? right-aligned
under the password field; Create Account… as a link; then the uncommon ways
in, Use a Sign-In Code… and Continue as Guest…, in an "Other Sign-In
Options" pull-down when both apply and as a single link when only one does.
The bottom bar has Continue only when the page shows the password method;
otherwise Back alone. Each item is drawn only when the server supports it.
Create Account… and Forgot Password? each wait on a probe (an
unauthenticated `POST /register` with `{}`, or `POST /account/password`
whose body carries the `new_password` its schema requires as a random
placeholder, answered 401 with flows). A probe is sent only after `GET
/login` and `GET /auth_metadata` have answered, and only when its link can
still be drawn, so an `oauth_aware_preferred` server, and one that does not
list `m.login.password`, never gets one; step 1's spinner waits for the
probes, so step 2 is drawn once. The password fields follow one rule:
`/login` lists `m.login.password` and no flow carries
`oauth_aware_preferred`. `/auth_metadata` neither adds nor removes them, so
a server that runs both APIs shows the password fields, Forgot Password?
by its probe, the "or" divider, then "Continue with example.org". While
a probe meets a temporary failure the link is shown disabled with
"Checking with example.org…" under it, one line when both links wait. Where
the probe found no reset, a refused password adds "To reset your password,
contact example.org's administrator." in Forgot Password?'s place. Step 1
has no account-creation link, because the server is not known until step
2.

- One question per step. Server discovery happens after Continue, with an
  inline spinner in the button ("Looking up example.org…"), not a separate
  screen. `confirmingServer` is an inline notice under the field with "Use
  Anyway" and "Change".
- The insecure-local-server warning is an inline caption with
  `exclamationmark.triangle.fill` under the server name on step 2.
- SSO and OAuth: one prominent button naming the server or identity provider,
  which opens the system browser sheet (`ASWebAuthenticationSession`). Several
  identity providers become a list of buttons with their names. Fabric never
  draws third-party logos it does not ship.
- Device grant: a step showing a QR code (CoreImage generator, as today) and
  the code in large monospaced digits, "Scan with a device where you're signed
  in", and "Waiting…" with a spinner. This is the Apple TV pattern.
- After "Setting up your account…" the window continues into first-run setup
  (section 23) instead of closing.
- Re-authentication (`softLoggedOut`) is a sheet on the main window: avatar,
  "Sign in again as @you:example.org", the same method choice, and the
  reassurance sentence AuthCopy already has.
- UIA prompts (deleting a device, changing the password) are sheets with one
  field and the HIG alert button order. `m.oauth` steps say "Continue in
  Browser".
- A server whose `m.login.sso` flow has `oauth_aware_preferred: true` gets
  one "Continue with example.org" (or "Continue" for the SSO redirect) and
  nothing else; Create Account… then opens the browser with `action=register`
  and never sends `POST /register`. Create Account… follows `SignInOptions`'
  route (OAuth `prompt=create`, SSO `action=register`, the legacy form) and is
  absent when none applies.
- Identity provider buttons show the server's `icon` small and leading, or
  the name alone; Fabric ships no brand artwork.
- Registration stages as pages in the same column: Terms and Conditions (one
  checkbox per policy, Continue waits for all, invalid terms stop
  registration), Add a Phone Number and Enter the Code (`m.login.msisdn`), and
  the browser step ("Continue in Browser", then "Finish in your browser, then
  click Done.", with Back in the bottom bar as on every page of the window;
  the UIA sheet form has Cancel instead). The Create Account page shows the
  password requirements under the field. Invalid terms, including one bad
  translation beside good ones, stop registration with one sentence.
- Forgot Password? appears only when the server's reset flows (read by the
  unauthenticated probe) include an email or phone stage, and continues in
  the window: Reset Your Password (an "Email Address", "Phone Number" with
  the region pop-up, or "Email or Phone Number" field, following those
  flows), Check Your Email (the address in full, and no promise that an
  account exists) or Enter the Code, Choose a New Password (with "Sign out of
  your other devices", on by default), then "Your password was changed."
  and Sign In, back to the password page for the same account.
- Use a Sign-In Code… (when the `m.login.token` flow has `get_login_token`),
  one of the uncommon ways in, takes a code made by Get Sign-In Code… on a
  signed-in device (section 14.4).
- Create Account…'s legacy form appears only when the server answers a first
  `POST /register` with the flows (registration open); a 403 means no link,
  and a 429, 5xx or timeout shows the link disabled while the probe retries.
- When step 1 gave a server address, the password page adds one field,
  "Matrix ID, Email or Phone Number", as Apple Account asks for "Email or
  Phone Number". While it holds a number, the region pop-up of the phone
  stage appears under it; a user name of digits only is entered as the full
  Matrix ID, which the refusal sentence says.
- Sign-in states add the unreadable `.well-known` notice (also for a
  `.well-known` without a homeserver or identity server `base_url`), the
  unusable identity server (Change only) and the user limit with Learn
  More.
- A retired or revoked device: a sheet explaining that old messages stay
  readable, with "Sign In Again" and "Remove from This Mac…" (destructive
  consent).

## 23. First-run setup

**Fabric today.** No sequence. Sign-in ends, and the main window shows
"Loading rooms…". Notification permission, the background item (Login
Items), own-device verification and recovery are each reached through banners
or Settings.

**Apple counterpart.** Messages' first launch asks for the Apple Account
(recall). The HIG onboarding page asks for "a brief, delightful" start,
permissions requested in context ("request permission only when your app
needs it"), and no long tutorials.

Sequence in the sign-in window, after the account exists:

```
1. Verify This Mac            (only if the account has an identity and other devices)
   ┌ Use Another Device ┐ ┌ Use Recovery Key ┐   Skip for Now
2. Keep Your Messages Safe    (only if no recovery is set up)
   shows the recovery key → Copy / Save… → Continue      Later
3. Get Notified               "Fabric can notify you about new messages, even when
                               it's closed."  [ Turn On Notifications ]   Not Now
   → system permission prompt (UNUserNotificationCenter), then the Login Items
     approval for the background item (SMAppService), each explained first
4. Done → main window opens; the list fills as the first sync commits
```

- Every step can be skipped. A skipped step becomes a tier-2 footer line
  (section 20) or a Settings badge, never a nag sheet.
- The main window's first state while the first sync runs is the normal
  window with skeleton rows ("Loading conversations…" in the footer), never a
  blocking progress screen (ES 1.4.3 segments).

## 24. Settings window

**Fabric today.** A System Settings-style window with a sidebar of panes:
Accounts, Notifications, Security, Appearance, Media, Calls, Storage, Advanced
(`SettingsPane`, `SettingsRootView`; screenshot shows the sidebar with blue
symbols and one card per pane).

**Apple counterpart.** Messages Settings is a toolbar-pane window. Its panes
include General, iMessage and Shared with You (bundle: `CKiMessagePreferences`
has "Settings", "Blocked", and the General pane has "Keep messages:", "Text
size:", "Message received sound:", "Notify me when my name is mentioned",
"Notify me about messages from unknown contacts", "Play sound effects",
"Filter spam"). Mail Settings has nine toolbar panes (recall). The HIG says a
Mac app's settings window "contains a toolbar that includes buttons for
switching between views", which it calls panes, uses a non-customisable toolbar,
updates the title to the pane, restores the last pane, and dims minimise and
zoom (HIG settings).

**Recommendation.** A toolbar-pane window like Messages and Mail, not
System Settings' sidebar. System Settings is the system's settings app. Apple
apps, Messages included, use toolbar panes for their own settings. "Follow
System Settings" is honoured inside each pane: grouped forms
(`Form { … }.formStyle(.grouped)`, SDK) with System Settings' row style.

```
╭──────────────────────────────────────────────────────────────────╮
│ ● ○ ○                    General                                 │  title = pane name
│  [⚙︎]    [@]      [🔔]        [🔒]       [▶︎]    [📞]   [💾]   [⋯]   │  toolbar panes
│ General Accounts Notifications Privacy  Media  Calls Storage Advanced│
│──────────────────────────────────────────────────────────────────│
│  ╭────────────────────────────────────────────────────────────╮  │
│  │ Text size                          ─────●──────  A  A      │  │  grouped form
│  │ Send Read Receipts                                   [✓]   │  │
│  │ Return key                       [ Sends Message ▾ ]       │  │
│  ╰────────────────────────────────────────────────────────────╯  │
│  ╭────────────────────────────────────────────────────────────╮  │
│  │ Show Joins and Leaves                                [✓]   │  │
│  ╰────────────────────────────────────────────────────────────╯  │
╰──────────────────────────────────────────────────────────────────╯
```

| Pane (symbol) | Contents | Apple model |
|---------------|----------|-------------|
| General (`gearshape`) | text size, appearance follows system, Return key behaviour, Send Read Receipts, Show Joins and Leaves default, link previews in unencrypted conversations | Messages General |
| Accounts (`at`) | Mail-style list of accounts with + and −; per account, in Mail's tabs (DESIGN 3.24.1 to 3.24.4): Account Information (photo and name, Matrix ID, Show when I'm online, status, Share my time zone, email and phone with a find-me checkbox on each address where `m.3pid_changes` allows changes, Change Password… or, on OAuth, the Account row with Manage Account…, then Sign Out…, Sign Out of All Devices… and Deactivate Account…), Devices (sessions list, section 14.4, Rename…, W14.11's Get Sign-In Code… and old session data), Server Settings (server, identity server); the same tabs for a guest with fewer rows; each row only where the server and the account's access allow it | Mail Accounts, Messages iMessage pane, System Settings Apple Account |
| Notifications (`bell.badge`) | app-wide first: "Receive messages while Fabric is closed" (background item and its status), sound, link to System Settings > Notifications > Fabric; then, under an Account: pop-up when several accounts are signed in (DESIGN 3.24), the account's rows: Notifications on this Mac, privacy of previews, Notify me when my name is mentioned, keywords and the other push-rule rows (PN 1.12; all absent for a guest, under one line), and an "Other apps:" row, drawn only when other apps get the account's notifications, whose Details… sheet lists them and removes one (DESIGN 3.24.5) | Messages General's notification rows |
| Privacy & Security (`lock.shield`) | Allow invitations (servers that advertise v1.18 or later, `invite_permission.md`), blocked people (Messages' "Blocked" list, bundle), then the encryption group (DESIGN 3.24.6): This Mac (this Mac's verification, with the cross-signing reset in Verify This Mac's sheet), Recovery (the recovery key), Key Backup, Message keys (export and import keys), the four W14.11 rows in W14.9's slots, and "Send message keys to:"; with several accounts an Account: pop-up above every row, since all of them belong to one account; a guest's rows (all but Message keys and Send message keys to:) are absent under one line (DESIGN 3.24) | Messages Blocked, System Settings Privacy & Security |
| Media (`photo.on.rectangle`) | auto-download limit, cache size and Clear Media Cache | Messages "Keep messages" row style |
| Calls (`video`) | camera, microphone, speaker; permission state with links to System Settings | FaceTime Settings |
| Storage (`internaldrive`) | space used per account, damaged data recovery | System Settings > General > Storage rows |
| Advanced (`ellipsis.circle`) | Export Logs…, developer: View Source | Mail Advanced-style |

**Changes to ES/code.** `SettingsRootView` changes from sidebar navigation to
toolbar panes: an `NSTabViewController` with `tabStyle = .toolbar` (SDK:
`NSTabViewControllerTabStyleToolbar`), one hosted SwiftUI form per tab, so no
SwiftUI scene is added (ES 1.9). The SwiftUI forms of each pane stay. Security is renamed Privacy & Security and
gains the blocked list. Sessions move under Accounts.

## 25. Calls

**Fabric today.** `CallWindowController` (floating panel), remote video in
`RTCMTLNSVideoView`, a local preview, labelled controls (mute, camera, screen
share disabled before the call, hang up, device menu), status lines
(preparing, calling, incoming, answering, connecting), a silent in-app ring
mirror panel (`RingMirrorPanel`) and call waiting inside the call window. The
system notification rings.

**Apple counterpart.** FaceTime: a window whose remote video fills it edge to
edge, a draggable self-view tile in a corner, and a floating control bar that
hides on inactivity, with microphone, camera, screen sharing and a red End
button (recall). An incoming call is a system notification with Decline and
Accept (recall). Audio calls show the caller's large avatar and name with the
duration.

```
video call window                                  audio call / connecting
╭──────────────────────────────────────────╮       ╭───────────────────────────╮
│ ● ● ●                                     │       │          (◉◉◉)            │
│                                ╭───────╮  │       │        Alice Chen         │
│        remote video            │ self  │  │       │        Calling…           │
│        (aspect fill)           ╰───────╯  │       │                           │
│                                           │       │  ( 🎙 ) ( 📹 ) ( ▢ ) ( ✕ ) │
│   ╭─────────────────────────────────╮     │       ╰───────────────────────────╯
│   │ (🎙) (📹) (▢ Share)   ( ✕ End ) │     │  ← glass control bar
│   ╰─────────────────────────────────╯     │     (NSGlassEffectView), auto-hides
╰──────────────────────────────────────────╯

in-app ring mirror (app frontmost only)
╭──────────────────────────────────────────────╮  small glass panel, top trailing
│ (◉) Alice Chen · Video Call   (✕ Decline) (📹 Accept) │
╰──────────────────────────────────────────────╯
```

- Controls are round glass buttons: `mic.fill`/`mic.slash.fill`,
  `video.fill`/`video.slash.fill`, screen share (`rectangle.on.rectangle`),
  and End (`phone.down.fill`) on a red tint. The device menu lives in the menu
  bar's Call menu (camera, microphone, speaker), as FaceTime puts device
  choice in its Video menu (recall), and in an ellipsis menu on the bar.
- The control bar is an `NSGlassEffectContainerView` grouping
  `NSGlassEffectView` buttons (`effectIsInteractive`, macOS 27) over the video.
  The video is content. Clear glass over video, with the HIG's dimming advice
  for bright content.
- Ended calls keep the window with the end reason and Call Back until closed,
  as today.
- Call events in the transcript are a centred system caption ("Video call ·
  12 min", "Missed call from Alice" with Call Back), as Messages shows
  FaceTime history (recall).

**Additions (CR-W14-17, DESIGN 3.25 is binding).** The source is the spec's
VoIP module, not the references: `voip_events.md` "Streams",
`m.call.negotiate.yaml` and `sdp_stream_metadata.yaml`. FaceTime is the model
for placement and wording; hold and the voice to video upgrade follow the
iPhone's Phone and FaceTime apps.

- Share My Screen… in the Conversation menu and in [D26] is W14.3's
  (CR-W14-24). This section draws the window that follows.
- Placing any call needs exactly two joined members (Fabric's rule, after
  the VoIP module's security considerations), the room's permission to send
  `m.call.invite` and `AccountCapabilities` `placeCall`. The permission is
  read for the type on the wire (`m.room.encrypted` in an encrypted room) by
  the room version's power rules, a version 12 creator included. Otherwise
  the item is not drawn: the menu items, [D26], Call Back in an ended window
  and Call Back on a missed call's transcript line. The missed-call
  notification's Call Back then opens the conversation and places nothing.
- Answering needs the room to let the user send `m.call.answer`, read the
  same way. Otherwise the ring mirror draws Decline alone, [D26] does not
  read Join (it stays the disabled `video` item, or is absent where placing
  is refused too), and the ring notification's Answer opens the
  conversation and sends nothing.
- Screen sharing:
  - A call placed by sharing sends one `m.screenshare` stream holding the
    microphone and the screen, with no camera. Its circle starts in the
    sharing state, already in the outgoing window; Stop Sharing and a new
    picker choice mute and restart the same track without renegotiating, and
    the circle stays. Its camera circle adds an `m.usermedia` stream when the
    peer can take one. A peer that reads no metadata sees a held or black
    frame after a stop; mute changes made while ringing are sent again once
    an answer is selected. With no camera, no self-view tile shows after a
    stop.
  - That puts the microphone in an `m.screenshare` stream, against the
    purpose definitions of `sdp_stream_metadata.yaml`. It is a recorded
    deviation (DESIGN 3.25): a peer without metadata uses only the first
    stream, so one stream must carry both.
  - In any other call, the circle adds a second `m.screenshare` stream
    through `m.call.negotiate`. Stop Sharing stops the track and capture at
    once and mutes the stream, then removes it through `m.call.negotiate`; a
    failed removal leaves it stopped, with no error. A share in a voice call
    opens the video window.
  - Sharing shows a filled circle in `systemPurple`, labelled "Stop
    Sharing", and a "Sharing Screen" capsule over the self-view preview that
    stays when the controls hide. A camera that is on keeps its own tile
    above the share preview. The system's recording indicator does the rest.
  - The Open System Settings alert appears only when ScreenCaptureKit
    reports that the user declined, during a call or before one; Fabric never
    asks for screen-recording access itself. Other failures read "Couldn't
    share your screen".
- Receiving a call placed by sharing (an invite listing an `m.screenshare`
  stream and no `m.usermedia` stream): the ring mirror reads "Screen
  Sharing" with a `phone.fill` Accept; the answer sends the microphone and
  no camera; the window opens on the shared screen; the transcript line
  reads "Screen sharing · 12 min".
- Hold: "Hold Call" and "Resume Call" lead the more menu.
  - While this side holds, nothing is sent: every track is taken off its
    sender, whatever the offer's direction, and Resume Call puts each back
    at its earlier mute state.
  - Held by this side: "On hold" in the status, or centred over a still,
    blurred last frame (below the avatar when the remote camera is off).
  - Held by the peer: "Alice put the call on hold" in the same places; the
    name capsule keeps the name. Held means the peer's existing audio turns
    send only or inactive; a new send-only screen-share m-line is a share,
    not a hold.
  - Both holding: the peer's label wins until the peer resumes. The menu
    item follows this side alone.
  - Microphone, camera and share are disabled with the reason "The call is on
    hold".
- Voice to video: in a voice call the camera circle reads "Turn On Camera"
  and upgrades the call. The window animates to the video layout. A remote
  upgrade or downgrade switches it too. Turning the camera off stays an
  instant mute.
- Failure texts ("Couldn't share your screen", "Couldn't put the call on
  hold", "Couldn't resume the call", "Couldn't turn on the camera") take the
  status line, or the name capsule for 3 s, shown even while the controls
  are hidden, and are announced.
- Circles that come and go keep the row's order; End stays at the bottom
  trailing corner of the video window, with `standard` motion.
- What the peer sends:
  - Unlisted, unknown-purpose and streamless media is never drawn; without
    `sdp_stream_metadata`, only the first stream is used.
  - The audio of every listed `m.usermedia` and `m.screenshare` stream is
    played, also after its `video_muted` turns true; `audio_muted` draws
    nothing.
  - Camera off (`video_muted`): the peer's 96 pt avatar alone on black,
    never a black or frozen frame.
  - Screen share (`m.screenshare`): the screen fills the window aspect fit,
    the camera moves to a tile at the top trailing corner, and the capsule
    reads "Alice is sharing their screen". While it shows, camera off is
    neither drawn nor announced.
- Gating (owner decision 15): the call's and the room's facts, not the
  server's.
  - Hold, Turn On Camera and mid-call sharing need neither the invite nor the
    selected answer at `version` 0 (the number; the string `"0"` counts as
    `"1"`), and both sides' permission to send `m.call.negotiate`, read for
    the type on the wire as for placing a call.
  - Mid-call sharing, and a camera in a call placed by sharing, also need
    the peer's `sdp_stream_metadata`.
  - While a fact is unknown (before an answer is selected) or false, the
    control is not drawn. It is disabled only while connecting,
    renegotiating or on hold.
  - Received media is always shown.

## 26. Media viewing and gallery

**Fabric today.** `QuickLookPresenter` (QLPreviewView in a Fabric window,
CR-W11-2), `AVMediaViewer`, `GalleryViewController` (filter bar, grid,
"search older messages" control), safe file names, save panel, drag-out with
file promises, Copy Image.

**Apple counterpart.** Quick Look: Space opens the selected image (guide:
Space shows the selected image in the Quick Look window), with system zoom,
share, markup and full screen. Photos' grid for collections. The details
view's Photos and Links categories (guide).

- Clicking an image or video bubble, or Space on a selected one, opens Quick
  Look with arrow keys moving through the conversation's media (ES's Fabric
  window keeps tokens in-process). The window should match Quick Look's look
  (title = file name, share button, full screen). The `QLPreviewView` gives the
  content. Fabric adds only the toolbar items Quick Look has.
- Gallery: Photos, Links and Files segments in Details (four-column square
  grid, newest first). "See All" opens a window with the same segments, a
  larger grid with day headers (Photos' Days style) and the "Search Older
  Messages" button at the end of the grid.
- Files open in their default app through the decrypted temporary copy (ES
  1.5.9), with "Save…" and drag-out.

## 27. System notifications

**Fabric today.** PN posts through UserNotifications from either role.
Categories: message (Reply, Mark as Read), placeholder, invite (Accept,
Decline), ring, callWaiting, missedCall (Call Back), summary,
verificationRequest (Verify, Ignore), responseNotSent, quarantinedActivity,
health, unsupportedCall. `threadIdentifier` per room or thread. Privacy
levels: full (title = room or sender, subtitle = sender in groups, body =
preview), senderOnly, hidden. No badge or attachments. `.timeSensitive` is
not used because it needs a provisioning profile.

**Apple counterpart.** Messages' notifications are communication
notifications: "featuring prominent contact images (or avatars) and group
names instead of the app icon", with the app icon as a small badge (HIG
notifications). A reply field appears inline. "Avoid providing an action that
merely opens your app" (HIG).

```
╭────────────────────────────────────────────╮
│ (◉)ᶠ  Design Review                    now │   avatar (person or group) with small
│       Alice Chen                           │   Fabric badge; title = conversation,
│       Can you give the final sign-off?     │   subtitle = sender in groups
╰────────────────────────────────────────────╯
  expanded: [ Reply… ] [ Mark as Read ]
```

- Recommended: communication notifications, which the SDK supports on macOS
  (`INSendMessageIntent` is available from macOS 12, and its
  `UNNotificationContentProviding` conformance from macOS 12;
  `UNNotificationContent.updating(from:)` is macOS 12). The intent supplies the
  sender `INPerson` with an avatar image, `speakableGroupName` for groups and a
  `conversationIdentifier` equal to the room. It needs the Communication
  Notifications capability. Whether that entitlement works without an
  embedded provisioning profile is unverified. PN already found that
  `.timeSensitive` does not (open question Q2). If it cannot be had, the
  current app-icon notifications stay, with the same text layout. The intent
  never shows what the privacy level hides: at senderOnly its content is
  "New message", and at hidden no intent is donated, so the notification is
  the plain app-icon one ("Fabric", "New activity") with no sender name,
  avatar or conversation name.
- Actions per category follow the HIG: drop `responseNotSent`'s, `health`'s
  and `quarantinedActivity`'s "Open" action (clicking the notification already
  opens). The others stay.
- Text: title is the conversation name (sender's name for DMs), subtitle is
  the sender in groups. This matches Messages and PN's table already. Hidden
  previews show the HIG-style generic bodies PN defines ("Message",
  "Invitation", "Call").
- While Fabric is frontmost with the conversation visible, nothing is posted
  (PN's focus predicate). This is the HIG's "subtly inserting new data" rule.
- Authenticity (section 14.1, spec `end_to_end_encryption.md` lines 68 to 71
  and 81 to 91): a message encrypted by another user's device (a bridge bot)
  keeps the claimed sender as title or subtitle and carries the warning
  "Unconfirmed sender, via Telegram Bridge" as a body line of its own: above
  the preview at privacy full, so it is read before the text, alone at
  senderOnly, nothing at hidden. The line fits one line, so the banner still
  shows the preview; why Fabric can't confirm the sender is the bubble
  popover's to say. A message from a device its owner has not cross-signed
  says "Alice sent a message from an unverified device" with no preview of
  any kind (owner decision 16, answer 5). On the
  communication branch the `INPerson` stays the claimed sender with their
  avatar. No server or room fact gates either line: they annotate received
  content. DESIGN 3.27 has the full table.

## 28. Dock tile, badge and Dock menu

**Fabric today.** Dock badge from PN's `DockBadge` (rooms with notifications
or highlights plus invites, "99+"), and a Dock menu of rooms with highlights.

**Apple counterpart.** Messages badges the Dock with the unread count and has
a Dock tile plug-in (bundle: `iChatDockTile.docktileplugin`).

- Badge unchanged, via `NSDockTile.badgeLabel`. Per the HIG, it is the
  notification count only.
- Dock menu: while a message is not delivered, a "Not Delivered" header, up
  to 5 conversations holding a blocked or failed message (section 12) and a
  separator; then a "Mentions" header, up to 5 conversations with
  highlights, "Show All Mentions", a separator, then "New Message". The
  Mentions section mirrors the sidebar's "@" items. A Not Delivered item
  opens its conversation at the oldest message still not delivered, whose
  red icon holds the reason and the fixes; the menu itself offers no Try
  Again.
- The "Mentions" header stays a section header, which a menu never lets the
  user choose; the section ends with "Show All Mentions", which brings the
  main window forward, sets its scope to Messages and chooses Filter By >
  Mentions (W14.4's Mentions route): the account's mentions in all its
  conversations, newest first, from the highlight records of the stored
  history W7.2 adds (owner decision 16, answer 17; records that only notify
  are not listed), the same list the sidebar's Filter menu reaches.
- With several accounts signed in, each conversation item has its account
  as a subtitle and "Show All Mentions" is a submenu of the accounts; each
  switches the window to that account first, since a window shows one
  account at a time. Choosing a conversation from another account switches
  the window too.
- It is never gated by a server fact; with no mentions it opens the list's
  empty state. An account's entry is disabled only while that account's
  store cannot be read or the account is locked (`M_USER_LOCKED`, v1.12),
  and then neither section names any of its conversations, since the locked
  window shows no name or preview of the account. New Message follows File >
  New Message, so it is disabled while the window's account is locked. With
  no account signed in the Mentions section is absent (DESIGN 3.28).

## 29. Menus and keyboard

**Fabric today.** ES 1.8.8: Fabric, File, Edit, Format, View, Go, Room,
Window, Help, with ⌘K Quick Switcher, ⌘1 to ⌘9 Spaces, ⇧⌘M Members, ⇧⌘T
Threads, ⌥⌘I Room Info, ⌘R Reply, ⇧⌘R Reply in Thread, ⌥⌘R React, ⇧⌘U Mark
as Read.

**Apple counterpart.** Messages' menus and shortcuts (guide, Keyboard
shortcuts; "Conversation" menu named in Keep track of messages).

Recommended menu bar, Messages order with Matrix additions:

| Menu | Items (key) |
|------|-------------|
| Fabric | About, Settings… (⌘,), Services, Hide (⌘H), Hide Others (⌥⌘H), Quit (⌘Q) |
| File | New Message (⌘N), New Group or Room… (⇧⌘N), Browse Public Rooms… (⌘J), New Window, Close Window (⌘W), Print… (⌘P) |
| Edit | standard text items, Find › Search (⌘F), Spelling and Grammar, Substitutions, Speech, Emoji & Symbols (⌃⌘Space); ⌘E is open question Q4 |
| Format | Bold (⌘B), Italic (⌘I), Underline (⌘U), Strikethrough (⇧⌘X), Add Link… (⌘K), Inline Code, Quote, lists, Code Block |
| View | Show Sidebar, Show Details (⌥⌘I), All Conversations (⌃⌘1), Unread (⌃⌘2), People (⌃⌘3), Unknown Senders (⌃⌘4), spaces (⌃⌘5…), Show Joins and Leaves, Bigger (⌘+), Smaller (⌘−), Actual Size, Enter Full Screen (⌃⌘F) |
| Conversation | Reply (⌘R), Reply in Thread (⇧⌘R), Add Reaction (⌘T), Edit Last Message (⌘E), Mark as Read/Unread (⇧⌘U), Hide Alerts (⌥⌘M), Pin, Move to Low Priority / Remove from Low Priority, Tags › (section 4), Copy Link to Conversation (section 4), Start Video Call, Start Voice Call, Share My Screen…, Previous/Next Conversation (⌃⇧Tab, ⌃Tab), Previous/Next Unread (⌥⇧↑, ⌥⇧↓), Jump to Latest (⌘↓), Jump to First Unread, Jump to Date… (⇧⌘T), Verify [Person]…, Leave Conversation… / Forget Conversation… / Remove from List… (DESIGN 3.29 has the order and keys) |
| Window | Minimize (⌘M), Zoom, Messages window equivalent "Fabric" (⌘0), Call Window, Bring All to Front |
| Help | Fabric Help, Export Logs…, Report a Problem…, Contact Server Support… (hidden when the window's account's support document lists no contact or support page; CR-W14-25) |

Conflicts with ES, for the implementation plan:

- ⌘1 to ⌘9: pinned conversations (Messages), not spaces. Spaces take
  ⌃⌘number after the fixed lists.
- ⌘K: Add Link (Mail, Notes, Pages), not Quick Switcher. The switcher becomes
  ⌘F's suggestions (section 6).
- ⌘T: Add Reaction (Messages: "Add a Tapback… ⌘T"). ⌥⌘R frees.
- ⌘E: Messages uses ⌘E for "Edit a sent message". ES binds ⌘E to Use
  Selection for Find, the text system's standard. Recommend Messages' meaning
  when focus is in a conversation, and the standard meaning in other text
  fields (open question Q4, because ES's menu test forbids rebinding ⌘E).
- ⌘0: Messages opens the main window with ⌘0. ES uses ⌘0 for Actual Size.
  Actual Size moves to no shortcut, as in Messages.
- ⇧⌘M goes away and ⇧⌘T moves to Jump to Date… (Members and Threads live
  in Details; CR-W14-26).
- Menu item images: on macOS 27 AppKit "will typically hide" menu item images
  (`NSMenuItem.preferredImageVisibility`, SDK). Fabric sets symbols on items
  and leaves visibility automatic.

Wave 14 additions (CR-W14-24; DESIGN 3.29 is binding). Every item is hidden
where its fact fails, and over a held conversation (section 4's term;
by owner decision 16, answer 18, a confirmed leave from this Mac and a
removal or ban are held, with Forget Conversation… in Leave's place, while a
leave on another device takes the conversation out of the list), and disabled only
with no joined conversation shown (none, a preview or an invite), offline or
pending work. The tag items (Pin, Move to Low Priority and section 4's
Tags ›) share that rule. The call items and [D26] are also hidden over a
preview or an invite, because their facts describe the joined room. For a guest, ⌥⌘M shows ES 1.4.7's sheet "Guest
accounts can't change alerts." instead of doing nothing:

| Menu | Item | Shown when | Disabled only while |
|------|------|------------|---------------------|
| Conversation | Pin / Unpin | the account may tag rooms (`AccountCapabilities` `tagRoom`; not a guest, ES 1.4.7) | no joined conversation is shown |
| Conversation | Hide Alerts / Show Alerts ⌥⌘M | the account may set per-room notification levels (`AccountCapabilities` `setRoomNotificationLevel`; not a guest) | no joined conversation is shown; the room's notification state is still loading |
| Conversation | Move to Low Priority / Remove from Low Priority, after Pin, no key | the account may tag rooms (`tagRoom`) | no joined conversation is shown |
| Conversation | Start Video Call, Start Voice Call | a joined conversation with exactly two joined members, power to send `m.call.invite` read for the type on the wire (`m.room.encrypted` in an encrypted room) under the room version's power rules (a version 12 creator outranks every level), the account may place calls (`placeCall`); DESIGN 3.29 states this placing fact once | no conversation is selected, offline, a call of the account ringing, connecting or live |
| Conversation | Share My Screen…, after Start Voice Call, no key: the system screen picker, then a call whose one stream (`m.screenshare`) carries the chosen screen and the microphone | exactly when Start Video Call is shown | as Start Video Call |
| Toolbar Call menu [D26] | Video Call, Voice Call, separator, Share My Screen… (CR-W14-24) | as the Conversation menu's call items | as the Conversation menu's call items. While the account's call in this conversation rings, connects or is live, [D26] is the green Join (answering a ring, disabled offline, and drawn only while the room lets the user send `m.call.answer`, DESIGN 3.25; or bringing the call window forward, enabled also offline), and it stays Join until that call ends even if a placing fact fails meanwhile; while a call elsewhere is under way, it is disabled |

## 30. Alerts, sheets and confirmations

**Fabric today.** Quit sheet (reasons, Fix, Quit Anyway, Don't ask again per
reason), composer prompts (unknown command, long paste, link address), report
(event, room, user with reason), Export Logs sheet, destructive consents (EI),
UIA sheets, Leave.

**Apple counterpart.** HIG alerts and sheets: a title that states the
situation, an informative sentence only when needed, the default button on the
trailing side, Cancel on the leading side of it, destructive actions named by
what they do, and "Don't ask again" as a suppression checkbox.

- Leave: "Leave "Climbing Club"?" / "You'll stop receiving its messages. You
  can rejoin if it's public or someone invites you." / Cancel, Leave (the
  destructive style). For the last admin: an extra sentence and "Leave
  Anyway".
- A refused leave or decline (CR-W14-19, DESIGN 3.30): Can't Leave "Server
  Notices" (or Can't Decline) / "Your server uses this conversation for
  notices about your account." for `M_CANNOT_LEAVE_SERVER_NOTICE_ROOM`,
  otherwise the `RoomAdminCopy` sentence / OK. The conversation stays listed
  and selected.
- Forget (CR-W14-18, DESIGN 3.30, built by W14.4): "Forget "Climbing
  Club"?" / "Its messages are removed from this Mac and from your account.
  You can't undo this." / Cancel, Forget (destructive). It opens from a held
  row's menu, the Conversation menu and the held-conversation bar's Forget
  Conversation… (section 11); only Forget constructs the destructive
  consent.
- Remove from List (CR-W14-18, DESIGN 3.30, built by W14.4): "Remove
  "Climbing Club" from the List?" / "Its messages are removed from this
  Mac. Your server has already forgotten this conversation." (a guest's
  reads only the first sentence) / Cancel, Remove (destructive). For a
  removed or banned conversation where Forget is not offered, from the
  row's menu, the Conversation menu and the removed and banned
  held-conversation bars (section 11). It sends nothing.
- Quit sheet: title "Fabric can't notify you while it's closed", one line per
  reason with its Fix button, a "Don't ask again" checkbox, and Cancel and
  "Quit Anyway" buttons (the HIG suppression checkbox replaces per-reason
  checkboxes where one reason applies).
- Report: a sheet with "Report Message", a reason popup and optional text,
  Cancel and Report. Then "Thanks. Your report was sent to example.org's
  administrators."
- Remove (CR-W14-20): "Remove this message for everyone?" / "Everyone in
  this conversation will see that you removed it." / a "Reason (Optional)"
  field / Cancel, Remove (destructive). A refused removal: "This message
  couldn't be removed."; a refused unsend: "This message couldn't be
  unsent."; a refused reaction removal: "This reaction couldn't be
  removed.", each with the reason and OK (DESIGN 3.8.5). The refused redaction is
  already cancelled when the alert shows, so OK only dismisses it.
- Export Logs: a save panel with an accessory sentence, not a separate sheet
  first.
- Destructive consents (reset identity, remove account data): an alert that
  names the consequence, with the button in destructive style and the
  confirmation constructed only by that button (ES DestructiveConsent).
- Sign Out of All Devices and Deactivate Account (CR-W14-25 with
  CR-W14-27): the buttons sit in section 24's Account Information (DESIGN
  3.24.2) and are drawn by one rule, DESIGN 3.30's: native push buttons on
  a legacy server; on OAuth, Sign Out of All Devices… is absent whatever
  the account page lists, and Deactivate Account… is a link to the account
  page only when it lists `org.matrix.account_deactivate`, Manage Account…
  otherwise saying "Change your password, email and phone, or deactivate
  your account, on example.org's website." Their consents are alerts with
  Cancel as the default button, "Sign Out of All Devices?" with the keys at
  risk and "Deactivate @you:example.org?" with "Also erase my messages" only
  on servers that advertise v1.10, never built while the server answers
  `/auth_metadata`. After the destructive button, Cancel is drawn while the
  request is not yet sent or queued and, as the prompt's own Cancel, at
  each authentication stage (section 22); it removes the request, so
  nothing is sent later. It is absent only while a request is in flight. A
  queued request left when the sheet stopped following it offers Cancel
  Request beside OK; one left at a stage is removed and the sheet says the
  account wasn't deactivated. Every outcome has its sentence and none
  offers Try Again (DESIGN 3.30).
- Contact Server Support (CR-W14-25): a grouped-form sheet, each contact laid
  out like a card in Contacts, for the account of whoever opens it (the main
  window's, or the Settings account from an Account Suspended or Account
  Locked alert), listing the support document's contacts by role and its
  support page, with Done (DESIGN 3.30).

## 31. Empty, loading and error states

| State | Where | Design |
|-------|-------|--------|
| No conversation selected | transcript | `ContentUnavailableView` (SwiftUI, SDK) with `bubble.left.and.bubble.right`, "No Conversation Selected" |
| No conversations at all (new account) | sidebar and transcript | sidebar: "No Conversations" with a "New Message" button; transcript: "Start a conversation, or browse public rooms." with two buttons |
| Empty filter (Unread, Unknown Senders, a space) | sidebar | "No Unread Conversations" etc., centred secondary text |
| Loading rooms (first sync) | sidebar | skeleton rows (grey avatar circle, two bars) for the first screen, plus the footer line; replaces "Loading rooms…" |
| Loading a cold room | transcript | nothing for the first 150 ms, then skeleton bubbles; never a spinner in the middle |
| Account locked (`401 M_USER_LOCKED`; CR-W14-25) | sidebar and transcript, switched by the window (DESIGN 3.3) | sidebar: `lock.fill`, "Account Locked", no rows; transcript: "Your Account Is Locked" with the sentence of DESIGN 3.20 and Contact Server Support… when the support document lists a contact or a support page; the normal interface returns when a rate-limited `/sync` succeeds |
| Store cannot be opened (C81) | whole window | `ContentUnavailableView` with `externaldrive.badge.exclamationmark`, the sentence from BannerCopy, and its action buttons; never an empty UI |
| No search results | sidebar | "No Results for "ali"" with "Encrypted conversations are searched on this Mac only" under it |
| Offline, cached content | everywhere | normal UI plus the footer line; gap rows say "Offline" |
| Members partial | Details | "Loading all members…" under the count |

## 32. Accessibility shape

The ES rules stand: one element per row, custom actions, rotors, no
hover-only action, frozen reorders under focus, announcements capped. The
bubble design adds:

- the bubble row's label starts with the sender for incoming and "You" for
  outgoing, then the text, the time, the edit and reactions, then the state
  ("Not Delivered", "Read by 3 people");
- the receipt caption, reaction capsules and "N Replies" are actions of the
  row, not separate stops;
- unread dot, "@", hollow dot and seals are in labels, never only visual;
- Reduce Transparency replaces glass with the system's opaque material (system
  controls do it by themselves; Fabric's custom glass uses
  `NSGlassEffectView`, which follows the setting);
- Increase Contrast adds bubble outlines.

## 33. Verified APIs and symbols

AppKit (MacOSX27.0.sdk headers):

- `NSGlassEffectView` (macOS 26): `contentView`, `cornerRadius`, `tintColor`,
  `style` (`.regular`, `.clear`), `effectIsInteractive` (macOS 27).
- `NSGlassEffectContainerView` (macOS 26): `contentView`, `spacing`.
- `NSBackgroundExtensionView` (macOS 26): `contentView`,
  `automaticallyPlacesContentView`.
- `NSSplitViewItem`: `sidebarWithViewController:`,
  `inspectorWithViewController:` (11.0), `automaticallyAdjustsSafeAreaInsets`
  and top or bottom aligned accessory view controllers (26).
- `NSToolbarItem`: `style` (`.plain`, `.prominent`, 26),
  `backgroundTintColor` (26), `badge` with `NSItemBadge` (count, text,
  indicator; 26). `NSMenuToolbarItem`, `NSSearchToolbarItem` (11).
- `NSButton.tintProminence`, `borderShape` (26).
- `NSMenuItem.preferredImageVisibility` (27). Images are typically hidden on
  27.
- `NSScrollView.refreshController` / `NSRefreshController` (27). Not used:
  pull-to-refresh has no place in a Matrix sync client.
- `NSDockTile.badgeLabel`.
- `NSTabViewController.tabStyle` with `NSTabViewControllerTabStyleToolbar`.

SwiftUI and SwiftUICore (arm64e-apple-macos.swiftinterface):
`glassEffect(_:in:)`, `Glass`, `GlassEffectContainer`, `glassEffectID`,
`glassEffectUnion`, `glassEffectTransition`, `backgroundExtensionEffect()`,
`inspector`, `searchable`, `searchToolbarBehavior`, `GroupedFormStyle`
(`.formStyle(.grouped)`), `ContentUnavailableView`, `badge`.

Other frameworks: `INSendMessageIntent` (macOS 12) and its
`UNNotificationContentProviding` conformance (macOS 12);
`UNNotificationContent.updating(from:)` (macOS 12); `QLPreviewPanel` and
`QLPreviewView` (QuickLookUI); `SMAppService` (macOS 13).

SF Symbols named here, all present in CoreGlyphs on this Mac:
`square.and.pencil`, `info.circle`, `video`, `video.fill`, `video.slash.fill`,
`phone.down.fill`, `mic`, `mic.fill`, `mic.slash.fill`,
`rectangle.on.rectangle`, `line.3.horizontal.decrease`,
`exclamationmark.circle.fill`, `exclamationmark.triangle.fill`,
`exclamationmark.shield`, `checkmark.seal.fill`, `bell.slash`, `bell.badge`,
`at`, `plus`, `face.smiling`, `lock.open`, `lock.slash`, `lock.circle.dotted`,
`lock.shield`, `gearshape`, `photo.on.rectangle`, `internaldrive`,
`ellipsis.circle`, `laptopcomputer`, `desktopcomputer`, `iphone`,
`bubble.left.and.bubble.right`, `externaldrive.badge.exclamationmark`.

## 34. Open questions for the owner

- **Q1 Vocabulary.** Should the UI say "conversation" (Messages) everywhere,
  keeping "room" only for Public Rooms, addresses and Room Settings? The
  recommendation is yes.
- **Q2 Communication notifications.** Avatars in notifications need the
  Communication Notifications capability. Does it work in Fabric's signed
  build without an embedded provisioning profile? This needs a one-time check
  in the bundle, like PN's wave-0 checks.
- **Q3 ⌘K.** Is moving the quick switcher into ⌘F's suggestions, and giving
  ⌘K to Add Link, acceptable?
- **Q4 ⌘E.** Messages uses ⌘E for Edit, and ES reserves it for Use Selection
  for Find. Which one wins in a conversation?
- **Q5 Typing notifications.** Should "Send Read Receipts" also control typing
  notifications, as one privacy switch?
- **Q6 Details as inspector or popover.** The guide does not say which the
  macOS 27 details view is. The inspector is recommended for long member
  lists. Owner screenshots will settle what Messages does. (Answered in 0.1:
  a 300 pt column that narrows the transcript.)
- **Q7 Timestamps.** Per-message time on hover only, or always visible for
  large rooms? The owner's screenshots of a busy Messages group will show
  Messages' own behaviour. (Still open: no capture shows Show Times; times sit
  in date lines and status lines only, 0.1.)
