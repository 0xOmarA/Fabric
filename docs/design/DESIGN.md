# Fabric design spec

Status: binding for the implementation phase (wave 14, section 4). Nothing in
this document changes app code on `develop` by itself. The packages of section
4 implement it, and section 5 checks it.

Revision 2, 2026-10-08. Revision 1 was written before the owner's reference
screenshots existed. This revision measures every value it can from the 80
dark-mode captures of Messages on macOS 27.0.1 in
`.build/design-refs/owner/dark/` (main checkout, never committed), obeys
`.build/design-refs/owner/OWNER-RULES.md`, removes every feature that is not in
the Matrix specification or Fabric's design documents, and resolves the
review of revision 1. The structural changes are listed in section 1.6.

The spec turns two research notes into decisions:

- `docs/design/apple-design-language.md` (the language doc, cited as LANG §n)
  fixes what Messages on macOS 27 looks like and which API produces it.
- `docs/design/surface-map.md` (cited as MAP §n) lists every surface Fabric
  shows and how Matrix fits into the Messages model.

Both notes carry a "Corrections from the owner's screenshots" section. Where
this spec and a note disagree, this spec wins. Where a screenshot and this spec
disagree on look or placement, the screenshot wins and the spec is corrected
(W14.1 owns tokens, W14.15 later corrections).

### How the references are used

The owner's rules for the screenshots are binding here:

1. They define the look and feel: glass, layout, placement, type, spacing,
   icons, colours, where dates and times sit, menus, pickers and other
   interactions.
2. They do not define features. Fabric's features come only from the Matrix
   specification and Fabric's documents (`docs/REQUIREMENTS.md`, `docs/PLAN.md`
   section 2, `docs/architecture/*.md`). Section 1.4 lists what Messages shows
   and Fabric does not get. Section 1.5 traces every Fabric feature this spec
   draws to its source.
3. Some captures show personal conversations. This spec cites captures by file
   number only (for example "09" for `09-opened-conversation.png`) and never
   quotes or describes their content. The same rule binds every agent that
   applies the rubric of section 5.6.
4. All captures are dark mode and no light captures will come. Light values
   come only from system definitions: AppKit's semantic colours and
   materials, or a colour that a system framework defines for both appearances
   (ChatKit's balloon colours, read from its public asset catalogue). Where a
   dark capture shows a colour with no system source, section 2.6 says so and
   the owner decides at checkpoint 1 (Appendix B).

Measurements: captures are 2x. Window captures (2168 px tall) start at the
window's top edge. Screen captures (2234 px tall) include the 33 pt menu bar, so
there a window y in points is the capture y in pixels, halved, minus 33.
Colours were converted from the captures' "Display" ICC profile to sRGB before sampling (tools in the worktree's
`.build/design/m2/tools`, not committed). Text sizes were found by matching the
ink width of a measured string against `CTLineGetImageBounds` of the same
string in SF Pro on this Mac, which separates 12 from 13 pt reliably where cap
heights cannot. Section 2.12 lists every measurement with its file, pixel
coordinates and sRGB value.

### Tags

| Tag | Meaning |
|-----|---------|
| [M nn] | Measured from owner capture nn (section 2.12 holds the coordinates). Binding. Tests assert the token equals the measured value within the table's tolerance. |
| [Sys] | A system definition: an AppKit or SwiftUI semantic colour, material, control or style, or a ChatKit colour that the OS defines for both appearances. Used unchanged in light and dark. |
| [R] | Not visible in any owner capture: from Apple's guide art or recall (LANG). Settled by the prototype check or checkpoint named beside it, or by the captures requested in section 5.7. |
| [D n] | Decision n in section 1.7. |
| [C n] | Shared component n in section 2.11. |
| [S n] | Surface spec n in section 3. The numbers match MAP's section numbers. |
| [CP1], [CP2] | Confirmed or overturned at owner checkpoint 1 (direction, on prototypes) or 2 (final screenshots), section 5.7. |

Every AppKit and SwiftUI API named here exists in MacOSX27.0.sdk. Revision 1's
APIs were typechecked by the language doc's probes and by
`.build/design/probe/spec_check*.swift`; the APIs this revision adds are in
`.build/design/m2/probe/spec_check5.swift`. All compile with `xcrun swiftc
-typecheck -target arm64-apple-macos27.0` (exit status 0). Every SF Symbol named
was checked with `NSImage(systemSymbolName:accessibilityDescription:)` on this
Mac (macOS 27.0.1). Appendix A lists what the probes cover.

## 1. Principles

### 1.1 Fabric is Messages for Matrix

Fabric is the Messages app of macOS 27, built from public AppKit and SwiftUI
API, with Matrix in place of iMessage. Someone who uses Messages finds every
shared thing in the same place, with the same look, the same words and the
same keys. Fabric has exactly the features Matrix and its own documents
define. Where Fabric has a feature, it uses Messages' look and interaction for
it. Where Messages has no answer, Fabric uses Messages' visual language.

Each principle below can be decided by a test or by the critic rubric of
section 5.6.

1. **Same window.** With one account and no spaces, the main window holds what
   the Messages window holds, in the same places [M 09]: a 320 pt edge-to-edge
   sidebar with the Filter circle in the titlebar row, a search capsule, a grid
   of pinned avatars and 86 pt conversation rows; a transcript that runs under
   floating glass circles (Compose 8 pt inside its leading edge, Video Call
   8 pt inside its trailing edge) and the title chip centred over it; a glass
   composer 11 pt from the bottom. Checked by the toolbar and split-view
   assertions of [S3] and rubric item G1.
2. **Glass is for controls, never content.** Liquid Glass appears only on the
   controls of section 2.9. Bubbles, rows, cards, avatars and separators are
   never glass. Checked by `GlassAudit` (section 5.5).
3. **System components first.** Every control is a system control (toolbar
   items, split view items, `NSSearchField`, glass `NSButton`, `NSMenu`,
   `NSPopover`, `NSAlert`, SwiftUI `Form`). Fabric draws its own view only
   where section 2.11 names a component for it. Checked by `CustomViewAudit`.
4. **Silent when normal.** End-to-end encryption, sync, federation and
   delivery show nothing beyond Messages' own two-line conversation header
   (address, then lock and "Encrypted") [M 09]. Only exceptions are drawn: an
   unencrypted conversation, a verified person, a changed identity, a message
   that did not go, a server that does not answer. Checked by rubric item G6.
5. **Red is a promise.** Red (`systemRed`) means "this will not happen unless
   you act": a message that was not delivered, or a destructive button. It is
   never used for waiting, offline, federation trouble or warnings. Checked
   by `ColourAudit`.
6. **One mark per meaning.** Unread is a dot, a mention is "@", a muted
   conversation's unread is a hollow dot. The sidebar never shows a number.
   Unread counts appear only on the Dock badge and in accessibility labels.
7. **Messages' words.** Where Messages has a string for the same thing, Fabric
   uses it: Delivered, Read, Not Delivered, Edited, Hide Edits, Hide Alerts,
   Show Alerts, Mark as Unread, Pin, Reply…, Tapback Details…, Poll Details,
   No Votes, Show More, Filter By, New Message, "New Message to …", "You unsent
   a message", Leave this Conversation, Send Read Receipts. The visible noun is
   "conversation" [D14]. Checked by the string table test in W14.1.
8. **No hidden actions.** Every gesture, hover and click has a menu item, a
   key and a VoiceOver action (ES C102).
9. **Accessible by construction.** Under Increase Contrast every text and
   glyph pair meets WCAG AA; Reduce Transparency turns Fabric's own blurs and
   dims opaque; Reduce Motion turns movement into fades; the transcript scales
   to 200 percent; VoiceOver reads one element per message.
10. **No slower.** The design adds no main-thread work beyond the ES 1.10
    budgets. ES-B2 to ES-B6, ES-B8, ES-B11, ES-B13 and ES-B14 hold after
    every W14 package.
11. **Features come from Matrix and Fabric's documents, never from Messages.**
    Every action, menu item, list and setting this spec draws appears in the
    trace table of section 1.5; nothing in the exclusion list of section 1.4
    is drawn, stubbed or hinted at. Checked by the menu test (every item maps
    to a trace row) and rubric item G17.
12. **Light comes from the system.** Every colour role resolves to a system
    definition in light mode (section 2.6). No light value is invented.
    Checked by `ColourAudit` and the role table test.

### 1.2 What stays identical to Messages

Window structure and chrome; the edge-to-edge sidebar; the Filter circle and
search capsule at the top of the sidebar; the pinned grid of large avatars,
partial rows centred, group pins as member composites; the conversation row
(avatar, bold name, time, two-line preview, unread dot in the leading gutter,
`bell.slash` under the time); swipe actions; the Filter menu's shape (scopes
with icons, a "Filter By" section); the title chip (avatar over a glass
capsule) that opens Details; the Compose and Video Call circles; bubbles
(shape, curled tail, colours, sizes, maximum width); sender names above runs
and avatars beside their last bubble in groups; the compact conversation
header; date and time lines in 10 pt semibold; system events with their own
time line; the status line under the newest own message ("Delivered •
Edited"); tapback badges and the two-row tapback palette; the tapback picker
and its attribution popover; the reply overlay over a dimmed, blurred
transcript; edit in place and inline edit history; the centred unsend line;
neutral file and link cards; photo stacks and the in-transcript photo grid;
polls as option capsules with Poll Details; the composer (plus circle,
capsule field that grows into a rounded rectangle with large previews, emoji
circle, Return sends); the details column (close and Edit, avatar and name,
round action buttons, text tabs with a selected pill, a member grid with Add
before the switch boxes, grouped boxes); search suggestions and mini-bubble
results; the New Message "To:" capsule in the toolbar row; Messages' keyboard
shortcuts where Fabric has the action; context menus; Quick Look for media;
the system alert style; communication notifications.

### 1.3 What is tuned for Matrix, and why

Every row names the Fabric document that defines the feature. A visible
difference from Messages that is not in this table, and not forced by the
exclusions of section 1.4, is a defect for the rubric.

| Matrix need (source) | Tuning | Why it cannot be identical |
|----------------------|--------|----------------------------|
| Spaces (`spaces.md`, W3.4; ES 1.8.4 space filter) | Spaces are scopes in the Filter menu, with their avatars; subspaces become collapsible list sections; a scoped list starts with a centred scope caption [S5] | Messages has no groups of conversations. The Filter menu is Messages' own place for "which conversations am I looking at". |
| People and Unread filters (ES 1.8.4 indexed queries) | Under "Filter By", as Messages' Unread [S5] | Messages has Unread only; ES defines both. |
| Low priority (`tags.md`; ES 3.2 "Favourites and low-priority sections") | A collapsed "Low Priority" group row at the end of the list [S4] | Messages has no tags. |
| Favourites (`tags.md`) | The pinned grid; drag to pin writes `m.favourite` [C2] | Messages' pins are local; Matrix favourites are tags. |
| Compact rows (ES 1.8.4 density setting) | View > Use Compact Rows: 52 pt rows, 32 pt avatar, one preview line [C4] | ES keeps a density setting for accounts with hundreds of rooms. |
| Large and public rooms (DC 9.3, ES 1.8.5) | Sender names above every run; membership churn collapsed or hidden; mentions-only notifications by default; a read-marker caption and Go Up and "@" jump buttons [S8.2] | Messages groups are small. A 5,000-member room needs a way back to unread and to mentions. |
| Read marker (`read_markers.md`, ES 3.2 "Read-marker line") | A centred "Unread Messages" caption in the separator style [S8.1] | Messages has none. |
| Message times (ES 1.8.9 timestamps) | Hidden by default as in Messages; in tooltips and labels; View > Show Times reveals them [D19] | ES shows times; Messages hides them behind Show Times. |
| Threads (`threading.md`, W2.7) | `m.thread` opens Messages' reply overlay showing the thread; "N Replies" under the root [S9] | Matrix threads are separate timelines; Messages' expanded reply view is the closest look. |
| Rich replies (`rich_replies.md`) | Composed in the same overlay; shown in the transcript as Messages' connector, plus the quoted outline bubble when the original is not the item just above [C10] | Matrix replies point anywhere in history. |
| Read receipts in groups (`receipts.md`) | "Read by Alice, Bob and 12 others" under the newest own message, with a popover [S10] | Messages shows no receipts in groups; Matrix users rely on them. |
| Presence (`presence.md`, ES 3.2) | Only as secondary text in Details and member rows [S13] | Messages has no presence. |
| Encryption state (`end_to_end_encryption.md`) | The header's second line reads "Not Encrypted" with `lock.open`; green own bubbles [D3]; "Unencrypted Message" placeholder [D4] | Messages is always encrypted to other iMessage users. |
| Device verification (EI 1.23 to 1.24) | Sheets in the Apple account-approval style; a verified person's seal; identity-change cards [S14] | Matrix cross-signing needs flows the user meets directly. |
| Multiple accounts (`AccountKey` throughout; MAP §19) | An accounts section at the top of the Filter menu; the window shows one account at a time [S19] | Messages has one account. |
| Invites and knocks (DC 9.2, `knocking.yaml`, `room_previews.md`) | Invite rows in the list; the room intro and an invite bar replace the composer [S15] | Messages has no invitations. |
| Invitation blocking (`invite_permission.md`, DC 9.2) | Settings > Privacy & Security > "Allow invitations" [S24] | Messages has no invitations. |
| Federation and server errors (MAP §21, ES) | Inline, secondary text, never red unless a send failed [S21] | Messages has one service; Matrix has many servers. |
| Public room directory (`directory.yaml`, `list_public_rooms.yaml`, W12.2) | A search sheet in the App Store list style [S16] | Messages has none. |
| Stickers from image packs (`stickers.md` W7.1, `image_packs.md` W12.2) | Add menu > Stickers opens Messages' sticker picker look with one tab per pack [C13] | Apple's sticker packs are excluded; Matrix packs fill the same picker. |
| Recent emoji (`recent_emoji.md`, W12.2) | The second row of the tapback palette and the picker's recents [C9] | Messages takes recents from the system; Fabric from `m.recent_emoji`. |
| Polls (DC 8.10, DC 12.x send list) | Messages' poll look; undisclosed polls hide voters until ended; End Poll for the creator; no Add Choice [C24] | Matrix polls have fixed options and two disclosure kinds. |
| Notices from bots (`m.notice`, ES 1.8.5) | A received bubble with secondary text [C6] | Messages has no bots. |
| Redaction by someone else (`redaction.yaml`) | The centred event line "Alice unsent a message" or "Bob removed a message" [C11] | Moderators can remove other people's messages. |
| Edits without a time limit (`event_replacements.md`) | Messages' edit in place and history, for any own message [C26] | Messages limits edits to 15 minutes. |
| Pinned messages (ES 1.8.5 "pin" action, `m.room.pinned_events`) | Pin in the message menu; Details > Pinned Messages [S13] | Messages has none. |
| Location (DC 12.x send list, `m.location`) | Add menu > Location sends a one-off location; a location card [C6] | Messages shares live location through Find My, which is excluded. |
| Calls (`voip_events.md`, ES 1.6) | FaceTime's window and controls; a Video Call circle with a Voice Call menu [S25] | Messages hands calls to FaceTime. |
| Notification level per conversation (`push.md`, PN) | Hide Alerts maps to push rules; a "Notify for Every Message" switch in rooms whose default is mentions-only [S13] | Messages has Hide Alerts only. |

### 1.4 What Messages shows that Fabric does not have

Messages shows these in the owner's captures. None is in the Matrix
specification or Fabric's documents, so Fabric draws none of them, adds no
placeholder or disabled stand-in for them, and the critic fails any render that
shows one (rubric G17).

| Messages feature | Seen in |
|------------------|---------|
| Recording voice messages (microphone, waveform record button in the field, audio draft) | 09 (field glyph), 31, 32a, 32b |
| Message effects and Text Effects | 22, 24a |
| Conversation backgrounds and the Backgrounds tab | 33, 34a, 35a, 35b, 36a, 50b |
| Send Later | 22, 37a to 37c |
| Apple sticker packs, Attach Sticker (stickers placed on bubbles), Genmoji, Image Playground, the app drawer | 12, 21, 22, 23a to 23c |
| Ask Siri, Translate, Search With Google, Automatically Translate | 12, 24a, 33, 50b |
| Spam, Recently Deleted, Unknown Senders, Manage Filtering, Screen unknown senders | 41a, 44, 45a |
| Delete on this Mac only (Matrix has no local delete; Fabric's removal is Undo Send) | 12, 43 |
| Share My Location, Request Location, Find My | 33, 50b |
| Contact Key Verification (Fabric has Matrix verification instead) | 33, 50b |
| Create New Contact, Add to Existing Contact, Share Focus Status, Shared with You, Download Attachments in iCloud | 33, 45c, 50b |
| The Links tab and link suggestions in search (Fabric's gallery query covers media and files only, ES 5.1) | 38, 50b |
| Data detectors on times and dates in bubbles | 09 |
| Name and Photo Sharing, iMessage account settings | 45a, 45b |

### 1.5 Feature trace

Each Fabric feature this spec draws, with its source and where it appears. The
menu test of W14.3 and rubric item G17 use this table.

| Feature | Source | Drawn in |
|---------|--------|----------|
| Text, emote, notice messages; Markdown and HTML formatting; spoilers | `instant_messaging.md`, ES 1.8.5, 1.8.6 | [C6], [C13] |
| Images, video, audio (playback), files | `content_repo.md`, ES 1.5 | [C6], [C25], [S26] |
| Stickers (show, send from image packs) | `stickers.md`, `image_packs.md` | [C6], [C13] |
| Location (show, send one-off) | DC 12.x, `m.location` | [C6], [C13] |
| Polls (show, vote, create, end) | DC 8.10, DC 12.x | [C24] |
| Reactions | `event_annotations.md` | [C9] |
| Recent emoji | `recent_emoji.md` | [C9] |
| Rich replies | `rich_replies.md` | [C10], [C27] |
| Threads and the thread list | `threading.md`, `threads_list.yaml` | [C10], [C27], [S13] |
| Edits and edit history | `event_replacements.md` | [C26] |
| Redaction (own: Undo Send; others: Remove) | `redaction.yaml` | [C11], [S8.5] |
| Read receipts, typing | `receipts.md`, `typing_notifications.md` | [C8], [C12] |
| Read marker | `read_markers.md` | [S8.1] |
| Mentions and pills | `mentions.md` | [C6], [S11] |
| Search (local and server) | `search.md`, W6.3 | [S6] |
| Spaces | `spaces.md` | [S5], [S16] |
| Favourites and low priority | `tags.md` | [C2], [S4] |
| Pinned messages | ES 1.8.5 actions | [S8.5], [S13] |
| Copy Link, Forward, Report, View Source, Share | ES 1.8.5 actions, `report_content.md` | [S8.5] |
| Direct messages, New Message | `dm.md` | [S17] |
| Room creation, invites, knocks, previews, upgrades | `create_room.yaml`, `inviting.yaml`, `knocking.yaml`, `room_previews.md`, `room_upgrades.md` | [S15], [S17], [S18] |
| Invitation blocking | `invite_permission.md` | [S24] |
| Ignore users (Block) | `ignore_users.md` | [S13] |
| Directory and aliases | `directory.yaml`, `list_public_rooms.yaml` | [S16] |
| Mutual rooms (Shared Conversations) | `mutual_rooms.md` | [S13] |
| Presence | `presence.md` | [S13] |
| Server notices | `server_notices.md` | [S4] |
| Moderation (remove, ban, unban), room settings, ACL (edited by those with power, shown to others) | `banning.yaml`, `kicking.yaml`, `server_acls.md`, MAP §18 | [S13], [S18] |
| Encryption, verification, recovery, devices | EI, `device_management.md`, `secrets.md` | [S14] |
| Calls (voice, video, screen share control) | `voip_events.md`, ES 1.6.7, CR-W11-5 | [S25] |
| Notifications and push rules | `push.md`, PN | [S13], [S24], [S27] |
| Link previews in unencrypted rooms | ES 1.5.8 | [C6] |
| Gallery (photos and documents) | ES 5.1 gallery query, ES 1.8.1 | [S13], [S26] |
| Multiple accounts | `AccountKey`, MAP §19 | [S19] |
| Sign-in, registration, OAuth, SSO, device grant | `login.yaml`, `sso_login.md`, ES 1.4.3 | [S22] |
| Health tiers, quit sheet, export logs | ES 1.8.11, PN | [S20], [S30] |
| Display density | ES 1.8.4 | [C4] |
| Transcript text size | ES 1.8 (Bigger, Smaller, Actual Size) | [S24], [S29] |
| Message times | ES 1.8.9 | [D19] |
| Room previews and peeking (the preview pane and its live peek of world-readable rooms; the bar's join conditions are [C14]'s, the intro and summary [C23]'s) | `room_previews.md`, `room_summary.yaml`, `peeking_events.yaml`, `history_visibility.md`, `guest_access.md` | [S15], [S16] |
| Join rules incl. restricted and knock_restricted, by room version and advertised version, and accepting or declining requests to join | `_index.md` Restricted rooms and Knocking on rooms, `rooms/_index.md` feature matrix, `rooms/fragments/v8-auth-rules.md` | [S13], [S15], [S16], [S17], [S18] |
| Power levels and roles (incl. version 12 creators) | `_index.md` Permissions, `rooms/v12.md` | [S13], [S18] |
| Unban and the banned people list | `banning.yaml` unban | [S18] |
| Room name and photo | `m.room.name`, `m.room.avatar`, `content_repo.md` | [S13], [S18] |
| Room addresses and directory visibility | `m.room.canonical_alias`, `directory.yaml`, `list_public_rooms.yaml` | [S18] |
| Room versions, upgrade advice and upgrades with co-creators | `m.room_versions`, `room_upgrades.md`, `rooms/v12.md` | [S17], [S18] |
| Server ACL (edit for admins, display for others; a first ACL allows every other server) | `server_acls.md`, `m.room.server_acl` | [S18] |
| Policy server | `policy_servers.md`, `policy_server.yaml` | [S18] |
| Image packs: create and edit room packs (using one in all conversations is W14.7's sticker picker, [C13]) | `image_packs.md` | [S18] |
| Invite and find people by email or phone number | `third_party_invites.md`, identity-service-api.md | [S17] |
| Third-party networks (bridged rooms, channels, people) | `third_party_networks.md`, `third_party_lookup.yaml` | [S16], [S17] |
| Managing a space's conversations | `spaces.md` (`m.space.child`, `m.space.parent`) | [S13], [S16], [S17] |
| Shared history notice | `end_to_end_encryption.md` shared history, `history_visibility.md` | [S18] |
| Refused leave of the server notices room | `server_notices.md`, `leaving.yaml` | [S30] |
| Account limits | `M_USER_LIMIT_EXCEEDED` | [S21] |
| `matrix:` links with `action=chat` | `appendices.md` Matrix URI scheme | [S17] |

### 1.6 What revision 2 changed

Structural changes, beyond corrected tokens:

- The details panel is a 300 pt column that resizes the transcript, not an
  overlay [M 33, 34a, 50b] (D7, C17).
- The title chip is a 40 pt avatar above a 29 pt capsule and overhangs the
  52 pt toolbar row by about 21 pt [M 09]; P1 tests overhang, hit-testing and
  double glass, with a content-layer overlay as the realistic alternative (D6,
  C16).
- Replying opens Messages' overlay over the dimmed, blurred transcript with the
  placeholder "Reply"; there is no "Replying to" strip [M 16, 17] (C27).
- Editing happens in place in the transcript, and edit history expands inline
  [M 18, 19b] (C26). The composer has no edit mode.
- Unsend and removal are centred event lines [M 20] (C11).
- The thread view uses the full transcript width and has no Done capsule
  [M 17] (C27).
- Tapbacks: 28 pt badges with Fabric-drawn colourful glyphs, a two-row palette
  (classics, then recent emoji) at the top of the context menu, a picker that
  dims the window and shows an attribution popover [M 12, 13, 14, 50c] (C9).
- Bubble tails curl under the bubble inside its corner instead of standing
  beside it [M 09] (C5).
- Files and link previews are neutral cards even when sent [M 29b, 30b];
  consecutive photos form a stack with an in-transcript grid [M 27b, 27d, 27e]
  (C6, C25).
- Polls are option capsules with Poll Details and a poll editor in the
  composer [M 49a to 49d] (C24).
- Search has a suggestions state and mini-bubble results; the filter chips are
  gone [M 38, 39, 40] (S6).
- The Filter menu is Messages' shape and the toolbar circle never shows a scope
  name [M 41a, 41b] (S5).
- New Message puts a full-width "To:" capsule in the toolbar row [M 01 to 03]
  (S17).
- The conversation header is Messages' compact two-line header; the full room
  intro is only for empty rooms and previews [M 09] (C23).
- Settings panes use Messages' classic form by default, with System Settings
  grouped forms as the checkpoint 1 alternative [M 45a] (D13).
- Removed as untraced or Messages-only: voice message recording, Unknown
  Senders (and its data-side change record), search filter chips, File > New
  Window and Open in New Window, the Details Links tab, the Filter scope label.
- The sidebar table uses variable row heights from a cached lookup, because
  the pinned grid row and group rows differ from conversation rows (S4).
- The menu bar is defined in wave B with stub validation that each wave-C
  package fills in; reachability is asserted in W14.15 (section 4).
- The transcript package is split into W14.5 (core) and W14.6 (interactions);
  packages are renumbered (section 4.3).

Checkpoint 1 prototype critique (2026-10-08). The first prototype renders
were compared with the captures; where the spec itself was wrong it was
corrected in place: the search field's frame and its missing hairline (2.5,
2.9), composites with two circles and no disc outside the chip, details header
and selected pin, and no badge on a composite (C1, C2, C4, `compositeBacking`),
the selection's source (`systemBlue`, the selection material for the pinned
tile), the title chip's group composite (35 pt) and chevron placement (C16),
tapback placement, stacking and clearance (C9, `tapbackInset`,
`tapbackStep`, `tapbackClearance`), the reply connector's start and curve
(C10), the header weight (`headerLine` medium), card text sizes, the composer
placeholder and emoji glyph, the details tab row and hairline, Settings'
classic-form geometry and toolbar, the sign-in layout and app icon, monograms
and the light gradient after the owner's decisions (D35, 2.7), and the render
artefacts of 5.4.

### 1.7 Decisions

These settle the open questions of both research notes and the review of
revision 1. Items marked [CP1] are shown to the owner at checkpoint 1 with a
prototype of each option where one exists; the spec is implemented as written
unless the owner overturns them.

| # | Decision | Rationale | Confirm |
|---|----------|-----------|---------|
| D1 | The sidebar is the macOS 27 edge-to-edge sidebar. | [M 09]; `NSSplitViewItem(sidebarWithViewController:)` draws it. | |
| D2 | Sent bubbles take Messages' position gradient between ChatKit's two blue stops, with the visible transcript spanning t = 0 (top) to t = 0.6 (bottom) in dark [M 09, 10a] and t = 0 to 1 in light, so light reaches system blue at the composer (owner decision 5; section 2.7). Flat colour is the fallback only if P5 or ES-B4 fails. | The captures show a subtle shift, about #3E9AFF near the top to #1F95FF near the composer, which this model reproduces within ΔE 1.5. | |
| D3 | Own messages in a room without end-to-end encryption use ChatKit's green bubble pair. Other people's bubbles stay grey. | Green already means "not end-to-end encrypted" to every Messages user. | Approved by the owner, 2026-10-09 |
| D4 | Composer placeholder: "Message" in encrypted conversations, "Unencrypted Message" in others, "Reply" in the reply overlay [M 17]. | Messages names the channel ("iMessage" [M 09]); Fabric names the one fact that differs. | Stands: no change asked at checkpoint 1 (2026-10-09) |
| D5 | Conversation rows are 86 pt with a 40 pt avatar and a two-line preview [M 08, 09]. View > Use Compact Rows gives 52 pt rows (ES 1.8.4). | Measured pitch and selection height. | |
| D6 | The title chip is a 40 pt avatar above a 29 pt glass capsule with the name and a faint `chevron.right`, overlapping by about 3.5 pt, spanning 7.5 to 73 pt from the window top [M 09]. Groups show a 35 pt member composite on its faint disc, 9 to 44 pt, resting on the capsule's top edge, above "N People ›" [M 50a]. P1 tries a centred toolbar item view first, then a centred overlay in the content layer; the 28 pt single-row capsule is the last fallback. | Messages' chip clearly overhangs the toolbar row. | P1 |
| D7 | Details is a 300 pt trailing inspector column that resizes the transcript; the chip re-centres on the narrower transcript and Video Call moves to its trailing edge [M 33, 50b]. It opens from the chip, ⌥⌘I and View > Show Details. There is no Details toolbar button. | Measured; `automaticallyAdjustsSafeAreaInsets` stays false. | |
| D8 | Spaces are scopes in the Filter menu. No rail. | MAP §5; the Filter menu is Messages' list switcher [M 41a]. | Approved by the owner, 2026-10-09 |
| D9 | Unread is a 10 pt dot centred 19 pt from the sidebar edge; a mention is "@"; unread with Hide Alerts on is a hollow dot. | [M 08]; MAP §4. | |
| D10 | Reply… (⌘R) and Reply in Thread… (⇧⌘R) both open the reply overlay [C27]. Reply sends an `m.in_reply_to` rich reply and closes the overlay after sending; Reply in Thread sends `m.thread` and keeps the overlay open. A thread root shows "N Replies"; clicking it opens the thread. | [M 16, 17]; Matrix has two reply kinds, Messages one interaction. | |
| D11 | Receipts show only as the status line under the newest own message. | MAP §10; [R] for the Read wording (ChatKit's "Read %@"). | CP2 |
| D12 | Failed sends use Messages' Not Delivered pattern; red only for definitive failure. | MAP §12; [R], no capture. | CP2 |
| D13 | Settings is a toolbar-pane window [M 45a]. Panes use Messages' classic form: right-aligned labels ending in colons, checkboxes, pop-ups, a 7-step text size slider with small and large "A" [M 45a], built with SwiftUI `Form` and `.formStyle(.columns)`. | The screenshot is the ground truth for Messages. | Settled by owner decision 4 |
| D14 | The visible noun is "conversation". "Room" stays only in Public Rooms, room addresses and Room Settings. | Messages' vocabulary (MAP Q1). | Stands: no change asked at checkpoint 1 (2026-10-09) |
| D15 | Search lives in the sidebar field. The ⌘K quick switcher becomes the field's suggestions on ⌘F. ⌘K becomes Format > Add Link. | Messages' ⌘F; Mail, Notes and Pages use ⌘K for links (MAP Q3). | Stands: no change asked at checkpoint 1 (2026-10-09) |
| D16 | ⌘E is Conversation > Edit Last Message, which starts edit in place. Use Selection for Find keeps its menu item without a key. | Messages' meaning wins inside a messaging app (MAP Q4). | Stands: no change asked at checkpoint 1 (2026-10-09) |
| D17 | One checkbox, "Send read receipts", also controls typing notifications. Its help text says so. | One privacy control, Messages' wording (MAP Q5). | Stands: no change asked at checkpoint 1 (2026-10-09) |
| D18 | A date line appears at the first message of a day, before a message that follows a lull of 15 minutes or more, and above every system event [M 10a, 20]. Formats: "Today 8:42 AM", "Yesterday 9:41 AM", "Saturday 1:38 AM" within six days, "Fri, Aug 28 at 11:30 AM" within the year, "Aug 28, 2025 at 11:30 AM" before it [M 09, 50a]. The lull is `TranscriptRules.lullInterval`, injectable. | The formats are measured; the lull is not visible and stays tunable. | CP2 |
| D19 | A message's exact time is in its tooltip and accessibility label. View > Show Times puts every message's time beside its bubble, on the side away from the sender, in the 10 pt semibold time style. | ES 1.8.9 shows times; Messages has a Show Times item (ChatKit string); placement is [R]. | CP2 |
| D20 | No hover bar. Reactions and replies come from Control-click (whose menu leads with the tapback palette [M 12]), ⌘T, ⌘R, two-finger swipe and VoiceOver actions. | Messages has no hover actions; C102 is met by the other paths. | Stands: no change asked at checkpoint 1 (2026-10-09) |
| D21 | The six classic reactions (❤️ 👍 👎 😂 ‼️ ❓) render as Fabric-drawn colourful glyphs: SF Symbols with palette colours and gradient rendering, and "HA HA" as SF Pro Rounded heavy text [M 12, 13]. Other keys render as emoji or pack images. A cluster shows up to three badges plus a count when more people reacted [C9]. | Apple's tapback art cannot ship; system symbols with system colours give the same dimensional look. | CP2 |
| D22 | Display names are never coloured per person [M 50a]. Two people with the same name are told apart by the server part of the user ID in secondary text. | Colour cannot carry identity for colour-blind users. | |
| D23 | People without a photo get the violet-grey monogram gradient in dark [M 09, 50a] and the system grey monogram in light (owner decision 6). Groups use member composites [M 09, 50a, 50b]. Rooms without a photo and without members to compose (public rooms seen before joining, rooms over 50 members) get a monogram on one of eight system hues picked from the room ID. | Messages' look; a 5,000-member room has no meaningful composite. | Settled by owner decision 6 |
| D24 | In standard contrast, bubble and poll colours match Messages even where white text is below 4.5:1. Under Increase Contrast every pair meets 4.5:1 (section 2.6). | The basis is Messages; Increase Contrast is the system's answer for people who need more. | Stands: no change asked at checkpoint 1 (2026-10-09) |
| D25 | Compose sits 8 pt inside the transcript's leading edge [M 09]. | Measured. | |
| D26 | Call is a menu toolbar item with the `video` glyph [M 09]: Video Call and Voice Call. While a call is live it becomes a green prominent "Join" item. | FaceTime's own Join; one control. | |
| D27 | Health problems use three tiers: sidebar footer line, footer line with a button, card above the transcript (MAP §20). | Apple apps keep background state out of the content. | |
| D28 | Link previews are Fabric-drawn cards with Messages' anatomy [M 30b], not `LPLinkView`. | ES needs every row height measured off the main thread. | |
| D29 | The details panel is AppKit, not SwiftUI. | ES 1.8.1: surfaces audited in process are AppKit. | |
| D30 | Received avatars and sender names appear only in group conversations [M 09, 50a]. | Measured. | |
| D31 | Consecutive images from one sender, sent within 60 s of each other with nothing between them, form one photo stack [C25]: two to four as a fanned stack, five or more as a pile with an "N Photos" label. | Messages' look for a Fabric feature (images); Matrix sends one event per image, so Fabric groups by sender and time. The 60 s window is `TranscriptRules.photoStackWindow`. | CP2 |
| D32 | The conversation header is two centred 10 pt medium lines (lighter than the semibold date line) above the first date line: the room address or the person's user ID, then `lock.fill` "Encrypted" or `lock.open` "Not Encrypted" [M 09]. The full room intro [C23] appears only in an empty conversation and in previews. | Messages' compact header names the service; Fabric names the address. | |
| D33 | Empty states come in two kinds [M 40, 44]: inside the sidebar, `ContentUnavailableView` with a symbol (search no results); in the transcript pane, text only (a 26 pt bold title in secondary colour, body text, small buttons). | Both appear in the captures. | |
| D34 | Light mode uses only system definitions (OWNER-RULES 4). Light renders are judged on structure and on system colour use, not on matching a Messages light look (section 5.6). | No light captures will come. | |
| D35 | Monograms (owner decision 6): dark mode uses the measured violet-grey gradient #6B6779 to #433B60 [M 09, 50a]; light mode uses the system's standard grey monogram, a vertical gradient from `systemGray` blended 35 percent toward white to `systemGray` (#8E8E93 in light), with white initials. The dark gradient is never reused in light mode. | The owner's decision; the light treatment is built from a system colour, so no light value is invented. | Settled |
| D36 | Transcript text size has Messages' seven steps [M 45a], default the middle one: body 10, 11, 12, **13**, 16, 20 and 26 pt (scale 0.77 to 2.0). ⌘+ and ⌘− step it. | Messages' slider has seven ticks with the thumb in the middle; its sizes are not visible, so Fabric's steps reach 200 percent (WCAG 1.4.4). | CP2 |

## 2. Design system

### 2.1 Where the system lives

One folder, `Sources/FabricUI/Design/`, owned by W14.1, holds every token and
shared component. No other file in FabricUI may hard-code a colour, a font
size, a spacing or a symbol name for a role listed here; `ColourAudit` and a
lint rule (section 5.5) enforce it.

| Type | Holds |
|------|-------|
| `FabricFont` | Text roles of section 2.2 as `NSFont` factories taking a `TranscriptScale`. |
| `FabricMetric` | Spacing, sizes, radii and row heights of sections 2.3 to 2.5, as `CGFloat` constants or functions of `TranscriptScale` and container width. |
| `FabricColor` | Colour roles of section 2.6. Each is either a system colour alias or an `NSColor(name:dynamicProvider:)` that resolves with `appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])`. |
| `BubblePalette` | The sent-bubble gradient of section 2.7. |
| `FabricSymbol` | The symbol table of section 2.8: role to SF Symbol name, configuration and rendering mode, including the tapback glyph recipes. |
| `FabricMotion` | Durations and springs of section 2.10 and their Reduce Motion substitutes. |
| `DisplayOptions` | The four accessibility display flags. Production reads `NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency`, `...IncreaseContrast`, `...ReduceMotion` and `...DifferentiateWithoutColor` and observes `NSWorkspace.accessibilityDisplayOptionsDidChangeNotification`. Tests and the render harness inject values. Only Fabric's own drawing reads it; system controls follow the real setting. |
| `TranscriptScale` | The seven text-size steps of D36. Settings > General > Text size and ⌘+ / ⌘− set it. It scales the transcript, the composer and the reply overlay only; the sidebar, toolbar and panels keep their sizes. |
| `ReferenceMeasurements` | The table of section 2.12 as data, used by W14.1's measurement test. |
| Components | `AvatarView`, `MonogramRenderer`, `CompositeAvatarView`, `UnreadMarkView`, `BubbleShape`, `BubbleLayer`, `TapbackGlyphRenderer`, `TapbackClusterView`, `GlassCircleButton`, `GlassCapsuleField`, `GroupedBoxView`, `ContentCardView`, `StatusFooterView`, `SkeletonView`, `TextOnlyEmptyStateView`, and the SwiftUI `FabricUnavailableView` wrapper over `ContentUnavailableView`. |

SwiftUI forms use the system's own styles, so they need only the colour roles,
which SwiftUI reads through `Color(nsColor:)`.

### 2.2 Typography

SF Pro throughout. macOS has no Dynamic Type, so sizes are fixed except where
they multiply by `TranscriptScale` s (column "× s"). Measured sizes were found
by matching ink widths to CoreText widths (section 2.12); 12 and 13 pt differ by
14 pt over a 200 pt line, so the method separates them. The system text styles
on this Mac are Large Title 26, Title 1 22, Title 2 17, Title 3 15, Headline 13
bold, Body 13, Callout 12, Subheadline 11, Footnote 10, Caption 10
(`NSFont.preferredFont(forTextStyle:)`).

| Role | Size and weight | × s | Colour role | Source |
|------|-----------------|-----|-------------|--------|
| `bubbleBody` | 13 regular | yes | `bubbleTextSent` or `bubbleTextReceived` | [M 09] |
| `bubbleEmojiOnly` | 39 regular (three times body), one to three emoji, no bubble | yes | | [R] |
| `bubbleCode` | 12 regular monospaced | yes | bubble text | [R] |
| `quoteText` (quoted original of a reply) | 12 regular, two lines | yes | `replyQuoteTextOwn` or `replyQuoteTextOther` | [R] |
| `senderName` | 10 regular | yes | `secondaryLabelColor` | [M 50a] |
| `timeLine` (date lines, event times) | 10 semibold for the whole line, one line | yes | `secondaryLabelColor` | [M 09, 50a, 10a] |
| `headerLine` (conversation header) | 10 medium, two lines; baselines 40 and 27 pt above the first date line's | no | `secondaryLabelColor` | [M 09]: "Encrypted" is 96 px of ink at 2x, against 97 regular, 100 medium and 102 semibold; it reads visibly lighter than the date line |
| `statusLine` | 10 semibold | yes | `statusText`; "Edited", "Hide Edits", "Read by…" in `statusInteractive`; failures in `failure` | [M 09, 19a, 19b] |
| `systemEvent` | 10 regular, two lines at most | yes | `secondaryLabelColor` | [M 20, 10a] |
| `replyCount` ("5 Replies") | 10 semibold | yes | `statusInteractive` | [R] |
| `tapbackCount` | 10 semibold, monospaced digits | yes | `labelColor` | [R] |
| `photoCount` ("10 Photos" above a pile) | 10 semibold, with `square.grid.2x2.fill` | yes | `statusInteractive` | [M 10a, 27f] |
| `composerText` | 13 regular | yes | `labelColor`; placeholder `tertiaryLabelColor` | [M 09]: "iMessage" peaks at #828282 on the #3C3C3C field; `placeholderTextColor` (white 55% in dark) would give #A7A7A7, `tertiaryLabelColor` (white 25%) #6D6D6D before the glass's vibrancy |
| `rowName` | 13 bold, one line | no | `labelColor` | [M 09] |
| `rowPreview` | 12 regular, two lines (one in compact rows) | no | `secondaryLabelColor` | [M 09] |
| `rowTime` | 12 regular, time with U+202F before AM/PM as the system formats it | no | `secondaryLabelColor` | [M 09] |
| `pinnedName` | 11 regular, one line, centred, tail truncation | no | `secondaryLabelColor`; white when selected | [M 09, 42, 50b] |
| `scopeCaption` (centred caption at the top of a scoped list) | 11 regular, three lines at most | no | `secondaryLabelColor` | [M 44] |
| `titleChipName` | 13 bold, one line | no | `labelColor` | [M 09, 50a] |
| `detailsTitle` | 22 bold, two lines | no | `labelColor` | [M 33] |
| `detailsSubtitle` (address, presence) | 11 regular | no | `secondaryLabelColor` | [R] |
| `detailsTab` | 11 regular; the selected tab 11 semibold | no | `secondaryLabelColor`; selected `labelColor` | [M 33] |
| `boxRow` | 13 regular | no | `labelColor`; actions `controlAccentColor`; destructive `failure` | [M 50b] |
| `memberName` (member grid) | 10 regular (never medium or semibold) | no | `labelColor` | [M 50b] |
| `searchSection` ("Messages", "Conversations") | 13 semibold | no | `labelColor`; "Show More" in `controlAccentColor` | [M 38, 39] |
| `searchMeta` (conversation and time above a result) | 11 regular | no | `secondaryLabelColor` | [M 39] |
| `emptyTitle` (text-only empty state) | 26 bold | no | `secondaryLabelColor` | [M 44] |
| `emptyBody` | 13 regular | no | `secondaryLabelColor` | [M 44] |
| `cardTitle` / `cardSubtitle` (link and file cards) | 11 semibold / 10 regular | yes | card text roles | [M 29b, 30b]: the footer's title and domain are about 8 and 7 pt of cap height |
| `pollOption` | 13 semibold | yes | `pollTint` on unvoted, white on voted | [M 24a, 49c] |
| `introName` (room intro) | 17 semibold | no | `labelColor` | [R] |
| `introBody` | 12 regular, centred, three lines | no | `secondaryLabelColor` | [R] |
| `setupTitle` | 26 bold | no | `labelColor` | [R] |
| `setupBody` | 13 regular, centred | no | `secondaryLabelColor` | [R] |
| `monogram` | 40 percent of the avatar diameter, semibold | no | white | [M 09] |
| `sasEmojiName` | 11 regular | no | `secondaryLabelColor` | [R] |
| `recoveryKey` | 15 regular monospaced | no | `labelColor` | [R] |

Rules: Regular, Semibold, Bold and Heavy (the "HA HA" glyph only); no Light
or thinner. Bold marks names and titles; semibold marks the small secondary
lines (times, status, header). Never italic except for emotes and decryption
placeholders. Times use the system formatter, which puts U+202F before AM and
PM; measuring with a normal space overstates widths by about 1.5 pt.

### 2.3 Spacing

General spacing uses a 4 pt grid, with 2 and 6 for tight spots. Measured
transcript and sidebar values that fall off the grid are kept as measured.
Tokens marked × s scale with `TranscriptScale`.

| Token | Value | × s | Use | Source |
|-------|-------|-----|-----|--------|
| `space2` to `space32` | 2, 4, 6, 8, 12, 16, 20, 24, 32 | no | general | |
| `transcriptMargin` | 20 | no | transcript edge to the bubble body, each side | [M 09] |
| `bubbleInsetH` / `bubbleInsetV` | 12 / 8 | yes | text inside a bubble; a one-line bubble is 16 + 2 × 8 = 32 | [M 09, 13] |
| `tailDrop` | 5.5 | yes | how far the curled tail hangs below the body | [M 09] |
| `tailInset` | 7 | yes | tail tip inward from the body's sender-side edge | [M 09] |
| `avatarToBubble` | 7 | no | 28 pt transcript avatar to the bubble body | [M 50a] |
| `runInnerGap` | 3 | yes | between bubbles of one run (only the last has a tail) | [R] |
| `runGap` | 10 | yes | between runs, and between tailed messages of one sender | [M 10a, 24a] |
| `nameToBubble` | 4 | yes | sender name's descender line to the first bubble | [M 50a] |
| `nameInset` | 12 | yes | sender name leading edge from the bubble's leading edge | [M 50a] |
| `timeLineAbove` / `timeLineBelow` | 18 / 6 | yes | around a date line | [M 09] |
| `eventLinePitch` | 16 | yes | event time line baseline to the event line baseline | [M 10a] |
| `headerToTimeLine` | 18 | no | conversation header to the first date line | [M 09] |
| `statusAbove` | 2 | yes | bubble body bottom to the status line's top | [M 09] |
| `statusTrailingInset` | 16 | yes | status line trailing edge inside the bubble body's trailing edge | [M 09] |
| `tapbackRise` | 8 | yes | badge centre above the bubble's top edge | [M 14]: centre y 542, bubble top 558 at 2x |
| `tapbackInset` | 13 | yes | badge centre inside the bubble's corner away from the sender | [M 14]: centre x 2659.5, bubble edge 2634 at 2x |
| `tapbackStep` | 24 | yes | centre-to-centre pitch of a stacked badge, so each glyph behind stays clear of the badge in front | [R] |
| `tapbackClearance` | 26 | yes | minimum gap between a reacted bubble's top and the item above (rise 8 + radius 14 + 4); the reacted bubble moves down to make it | [M 14, 50a] |
| `composerMargin` | 11 | no | composer to the transcript's sides and bottom | [M 09] |
| `composerGap` | 10 | no | between plus, field and emoji; also the glass container's `spacing` | [M 09] |
| `sidebarInset` | 8 | no | search field to the sidebar edges | [M 09] |
| `pinnedTop` / `pinnedBottom` | 18.5 / 21 | no | search field bottom to pinned avatars; pinned names to the first row | [M 09] |
| `pinnedNameGap` | 9.5 | no | pinned avatar bottom to the name's cap top | [M 09] |
| `rowAvatarLeading` | 28 | no | sidebar edge to the row avatar | [M 08] |
| `rowTextLeading` | 74 | no | sidebar edge to the name and preview column | [M 09] |
| `rowTrailing` | 22 | no | time, `bell.slash` and separator end to the sidebar's trailing edge | [M 09] |
| `rowSelectionInset` | 10 | no | selection fill to the sidebar edges | [M 08] |
| `unreadCentreX` | 19 | no | sidebar edge to the unread mark's centre | [M 08] |
| `panelInset` | 18 | no | details content to the column edges | [M 50b] |
| `boxGap` | 16 | no | between grouped boxes | [M 50b] |
| `memberGap` | 25.5 | no | between member grid avatars; the grid is centred | [M 50b] |
| `actionGap` | 16 | no | between details action circles | [M 33] |
| `formWidth` | 600 | no | settings window content width | [M 45a] |

Bubble edges at s = 1:

- One-to-one received: body starts 20 pt from the transcript's leading edge.
- Group received: 20 margin + 28 avatar + 7 gap = 55 pt.
- Sent: body ends 20 pt before the trailing edge.
- The tail curls under the body and never widens it, so edges do not change
  with the run position.
- Maximum bubble width: `0.6 × transcriptWidth`. A 720 pt received bubble at a
  1,408 pt transcript did not wrap [M 10b], so there is no smaller absolute
  cap; extra width on wide windows becomes margin on the side opposite the
  sender.
- Media bubbles: width `min(maxBubbleWidth, 300 × s)` [M 26a], height from the
  media's reserved aspect (ES 1.5.5) clamped to 120 to 360 × s.

### 2.4 Corner radii

| Token | Value | Use | Source |
|-------|-------|-----|--------|
| `bubbleRadius` | `min(16 × s, height / 2)`, continuous corners | text and media bubbles; one-line bubbles are capsules | [M 09, 10a, 26a] |
| `glassFieldRadius` | 16 | the composer field and the edit field at every height | [M 09, 24c, 25] |
| `draftPreviewRadius` | 12 | image previews inside the composer | [M 25] |
| `cardRadius` | 16, continuous | file and link cards (they are bubbles) | [M 29b, 30b] |
| `boxRadius` | concentric with the details column, minimum 12, through the override pattern below | grouped boxes in the details panel | [Sys] |
| `pinTileRadius` | 10 | the selected pinned tile | [M 50b] |
| `pollCapsule` | height / 2 | poll option capsules | [M 24a] |
| `attributionRadius` | 24 | the tapback attribution panel | [M 13] |
| `selfViewRadius` | 12 | the call window's self view | [R] |
| `codeRadius` | 6 | code blocks and inline code backgrounds | [R] |
| Window, menus, popovers, sheets, alerts, the row selection, toolbar glass | system | never set by Fabric | [Sys] |

`NSView.cornerConfiguration` is read-only in MacOSX27.0.sdk (NSView.h:614).
A view takes a concentric radius by overriding the getter and applying the
result when it changes:

```swift
final class GroupedBoxView: NSView {
    override var cornerConfiguration: NSViewCornerConfiguration? {
        .uniformCorners(radius: .containerConcentric(12))
    }
    override func viewDidChangeEffectiveCornerRadii() {
        super.viewDidChangeEffectiveCornerRadii()
        layer?.cornerRadius = effectiveCornerRadii?.topLeft ?? 12
        layer?.cornerCurve = .continuous
    }
}
```

`invalidateCornerConfiguration()` recomputes it when the box's position in the
column changes. The probe `spec_check5.swift` typechecks exactly this code.

### 2.5 Sizes and row heights

| Token | Value | Notes | Source |
|-------|-------|-------|--------|
| `windowDefault` / `windowMinimum` | 1100 × 720 / 760 × 480 | frame autosaved (ES 1.8.10) | |
| `sidebarWidth` | 320 default, 220 to 420, 96 in the narrow layout | below 220 the sidebar snaps to 96 [S4] | [M 09]; narrow [R] |
| `contentMinimum` | 400 | the transcript's minimum width | |
| `inspectorWidth` | 300 default, 280 to 380 | a column that resizes the transcript | [M 33, 50b] |
| `toolbarRow` | 52 | circles of 36 centred 26 pt from the window top | [M 09] |
| `toolbarButton` | system (36) | Fabric sets only the image | [M 09] |
| `searchFieldFrame` | 8 to 312 pt across, 62 to 98 pt from the window top (36 pt tall) in a 320 pt sidebar | `NSSearchField` with `controlSize = .large` in the accessory; see 2.9 for the insets; P4 confirms the height | [M 09] |
| `composerCircle` | 30 | plus and emoji | [M 09] |
| `composerFieldHeight` | 32 for one line, growing by the line height, up to 8 lines, then scrolling; with draft previews up to 300 pt, then scrolling | | [M 09, 25, 27a] |
| `draftPreview` | 176 × 124, aspect-fit inside, stacked vertically with 8 pt gaps | images in the composer | [M 25, 27a] |
| `rowHeight` | 86 standard, 52 compact | per kind, read from a cache [S4] | [M 08, 09]; compact ES 1.8.4 |
| `rowAvatar` | 40 standard, 32 compact | | [M 08] |
| `narrowRowHeight` | 86 | 40 pt avatar over a one-line truncated name | [R] |
| `groupRowHeight` | 28 | Low Priority and subspace headers | [R] |
| `pinnedAvatar` | 72 | | [M 09, 42] |
| `pinnedPitch` | 104 | column centres; a partial row is centred in the sidebar | [M 09, 42] |
| `pinnedTile` | 93 × 113 | selection tile around avatar and name | [M 50b] |
| `pinnedMax` | 9 | Messages' limit; further favourites list as rows with `pin.fill` | [R] |
| `transcriptAvatar` | 28 | group conversations only [D30] | [M 50a] |
| `titleChipAvatar` / `titleChipCapsule` | 40 / 29; the capsule's top is 3.5 pt above the avatar's bottom | [D6] | [M 09] |
| `titleChipComposite` | 22 | group composite above the capsule | [M 50a] |
| `detailsAvatar` | 60 person; 50 group composite | | [M 33, 50b] |
| `detailsActionCircle` | 36 | | [M 33] |
| `detailsTabHeight` | 28 | selected pill | [M 33] |
| `memberGridAvatar` | 70, three across | | [M 50b] |
| `boxRowHeight` | 47 | | [M 50b] |
| `memberRow` | 44 | full member list | [R] |
| `introAvatar` | 64 | room intro [C23] | [R] |
| `tapbackBadge` | 28 circle with a two-circle thought tail | | [M 14] |
| `pickerCapsule` | 44 high; 36 pt circles at a 38 pt pitch | | [M 13] |
| `pickerEmojiCircle` | 32 | separate circle beside the bubble | [M 13] |
| `attributionPanel` | 128 × 128; a 50 pt glyph circle over 32 pt reactor avatars | | [M 13, 50c] |
| `unreadDot` | 10 | | [M 08] |
| `avatarBadge` | 40 percent of the avatar, minimum 12, 2 pt ring | | [R] |
| `floatingButton` | 32 | Go Up, "@" jump | [R] |
| `pollOptionHeight` / `pollOptionGap` | 32 / 14 | | [M 24a] |
| `linkCardWidth` | `min(maxBubbleWidth, 348)`; footer 41 | | [M 30b, 10a] |
| `fileCardHeight` | 89; 59 pt Quick Look thumbnail at a 12 pt inset | | [M 29b] |
| `toFieldHeight` | 36, full transcript width minus 8 on each side; trailing 22 pt `plus` circle | | [M 03] |
| `callControl` | 44 | | [R] |
| `callSelfView` | 200 × 125 | | [R] |

### 2.6 Colour roles

System colours are named by their AppKit names. Fabric's own colours carry
four values: light, dark, high-contrast light (HC light) and high-contrast dark
(HC dark). "Black 8%" means black at 8 percent alpha. The light column holds
only system definitions [Sys] (D34). "ChatKit" means the named colour in
ChatKit's public asset catalogue, which macOS defines for every appearance; its
values are copied as Fabric's own colours, never loaded from Apple's bundle.

| Role | Light | Dark | HC light | HC dark | Source and notes |
|------|-------|------|----------|---------|------------------|
| `transcriptBackground` | `textBackgroundColor` | same | same | same | #1E1E1E dark [M 09] |
| `bubbleSentTop` | #5AC8FA | #409CFF | #0071EB | #0069DB | ChatKit `CKBlueBalloonColor0` |
| `bubbleSentBottom` | #0088FF | #0091FF | #0040DD | #0040DD | ChatKit `CKBlueBalloonColor1` (equals `systemBlue` in light and dark) |
| `bubblePlainTop` | #53E678 | #30DB5B | #00882D | #007D29 | ChatKit `CKGreenBalloonColor0`, rooms without E2EE [D3] |
| `bubblePlainBottom` | #34C759 | #34C759 | #006923 | #006923 | ChatKit `CKGreenBalloonColor1` |
| `bubbleReceived` | #E5E5EA | #3A3A3C | #E5E5EA | #3A3A3C | light: ChatKit `CKGrayBalloonColorLightMode`; dark: [M 09, 29b] #3B3B3D, which is the UIKit `systemGray4` dark value |
| `bubbleReceivedEdge` | clear | clear | `separatorColor` | `separatorColor` | 1 pt stroke under Increase Contrast only |
| `bubbleTextSent` | white | white | white | white | [M 09] |
| `bubbleTextReceived` | `labelColor` | same | same | same | [M 09] |
| `bubbleLinkSent` | white, underlined | same | same | same | |
| `bubbleLinkReceived` | `linkColor`, underlined | same | same | same | |
| `bubbleSelected` | black 25% over the bubble's own fill | same | black 35% | black 35% | the selected or pressed bubble darkens [M 14]; a treatment of system-defined fills, the same in both appearances |
| `bubblePending` | the bubble at 60% opacity | same | 80% | 80% | only after 2 s of waiting [S12] |
| `codeBackgroundReceived` | `quaternarySystemFill` | same | `tertiarySystemFill` | same | |
| `codeBackgroundSent` | white 18% | white 18% | white 25% | white 25% | |
| `replyQuoteStrokeOwn` / `replyQuoteTextOwn` | ChatKit `CKReplyBlueBalloonColor` / `CKReplyBlueTextColor` | same names | same names | same names | |
| `replyQuoteStrokeOther` / `replyQuoteTextOther` | ChatKit `CKReplyGrayBalloonColor` / `CKReplyGrayTextColor` | same names | same names | same names | |
| `replyLine` | ChatKit `CKReplyLineColor` (black 8%) | white 16% | black 38% | white 46% | connector [M 19b] #434343 |
| `statusText` | `secondaryLabelColor` | same | same | same | #9A9A9A dark [M 09] |
| `statusInteractive` | `controlAccentColor` | same | same | same | "Edited", "Hide Edits", "N Replies", "Read by…", "10 Photos" [M 19a, 19b, 10a] |
| `failure` | `systemRed` | same | same | same | principle 5 |
| `unread` | `controlAccentColor` | same | same | same | white on a selected row [M 08] |
| `separator` | `separatorColor` | same | same | same | rendered #444446 in the vibrant sidebar [M 09] |
| `selection` | the source list's own selection | same | same | same | rendered #0091FF [M 08, 09, 50b], which is `systemBlue` in dark (plain `controlAccentColor` resolves to #007AFF and is wrong here). The pinned tile takes its fill from the same source as the rows: it hosts an `NSVisualEffectView` with `material = .selection`, `isEmphasized = true` and a `maskImage` of the tile's rounded rectangle, the material the source list's row view uses. A check compares the tile's rendered fill with the selected row's in one render (ΔE under 1) |
| `tapbackOwn` | `systemBlue` | same | `bubbleSentBottom` HC | same | [M 14] #098BF7; glyph white |
| `tapbackOther` | `bubbleReceived` | same | same | same | [M 50a]; glyph in its own colour |
| `tapbackHeart` | ChatKit `CKMessageAcknowledgmentRedColor` #FA5E96 | same | `systemPink` | `systemPink` | |
| `tapbackGlyphs` | `systemYellow` (thumbs up), `systemOrange` (thumbs down), `systemBlue` (HA HA), `systemRed` (‼), `systemPurple` (?) | same | same | same | rendered with gradient colour rendering [M 12, 13] |
| `overlayTint` | ChatKit `CKInlineReplyTranscriptBackgroundColor` (white 60%) | black 40% | same as light | same as dark | reply overlay and tapback picker dim [M 16] #111111, [M 13] #0F0F0F; ChatKit defines no high-contrast variant |
| `overlayOpaque` | `windowBackgroundColor` | same | same | same | the overlay under Reduce Transparency |
| `editDim` | other bubbles at 50% opacity | same | 70% | 70% | while editing in place [M 18] |
| `historyFaded` | earlier versions at 50% opacity | same | 70% | 70% | inline edit history [M 19b] |
| `monogramTop` / `monogramBottom` | `systemGray` blended 35% toward white / `systemGray` | #6B6779 / #433B60 | same as light | same as dark | dark [M 09, 50a]; light is the system's grey monogram (owner decision 6, D35); the dark gradient is never used in light |
| `compositeBacking` | none on unselected rows and pins; `quaternarySystemFill` behind the title chip's and the details header's composites; black 32% behind a selected pin's composite | same | same | same | [M 09, 50a] no disc on rows and unselected pins; [M 50a] #212123 behind the chip; [M 50b] #0766A9 over the #0091FF selection |
| `cardFooter` | image-derived: the mean colour of the preview image's bottom 4 px row times 0.92 | same | same plus a `separatorColor` edge | same | white image gives #EBEBEB [M 30b]; without an image, `bubbleReceived` |
| `cardText` | `labelColor` and `secondaryLabelColor` resolved in Aqua when the footer's luminance is 0.5 or more, else in Dark Aqua | same | same | same | dark text on the light footer [M 30b] |
| `fileCard` | `bubbleReceived` | same | same | same | sent files stay grey [M 29b] |
| `pollTint` | `systemOrange` | same | same | same | rendered #F8AF4A [M 24a, 49c] |
| `pollUnvotedFill` | `pollTint` at 30% | same | 45% | 45% | rendered #614522 [M 24a] |
| `pollVotedText` | white | white | black | black | |
| `boxFill` | `systemFill`, vibrant (the box view returns `allowsVibrancy = true` inside the inspector's material) | same | same | same | rendered #414247 [M 50b] |
| `panelBackground` | the inspector's system material | same | same | same | rendered #262528 [M 50b] |
| `searchFlash` | `findHighlightColor` at 60% | same at 45% | same | same | a message reached from search or a link, 1 s |
| `skeleton` | `quaternarySystemFill` | same | `tertiarySystemFill` | same | |
| `mediaDim` | black 35% | black 35% | black 50% | black 50% | under clear glass over bright video (HIG materials) |
| `callEnd` | `systemRed` | same | same | same | the End button |

Room monogram palette (rooms with no photo and no composite, D23):
`systemBlue`, `systemPurple`, `systemPink`, `systemOrange`, `systemGreen`,
`systemTeal`, `systemIndigo`, `systemBrown`, each as a flat fill.

Contrast rules, checked by W14.1's `textPairsMeetContrast` for every pair of a
text role and the background role it sits on, in all four appearances:

- Text under 18 pt regular or 14 pt bold needs 4.5:1; larger text, glyphs that
  carry meaning (unread dot, "@", status symbols, toolbar symbols) and focus
  rings need 3:1.
- In standard contrast these pairs are exempt [D24], and the test asserts the
  exemption list is exactly these: white on `bubbleSentTop` and
  `bubbleSentBottom` (light 1.9:1 to 2.7:1 across the visible span, dark
  2.8:1 to 3.1:1), white on `bubblePlainTop` and `bubblePlainBottom` (1.6:1
  to 2.1:1), white on `pollTint` (1.9:1 to 2.3:1).
- In HC light and HC dark there is no exemption: white on the HC blue stops is
  4.6:1 to 6.6:1, on the HC green stops 4.6:1 to 6.2:1, and voted poll text
  turns black.

### 2.7 The sent-bubble gradient

`BubblePalette.fill(at y: CGFloat, visibleHeight: CGFloat, kind: .sent | .plain,
appearance:)` returns the colour of a point y points below the top of the
transcript's visible rect:

```
t = gradientSpan × clamp(y / visibleHeight, 0, 1)      gradientSpan = 0.6 dark, 1.0 light
colour = top + (bottom − top) × t                       component-wise in sRGB
```

`gradientSpan` is measured [M 09, 10a]: with ChatKit's dark stops it predicts
#3A9BFF at window y 156, #329AFF at y 392 and #1C96FF at y 1007 of a 1,084 pt
window, against #3E9AFF, #359AFF and #1F95FF sampled (ΔE under 1.5 each). In
light mode a 0.6 span would run from #5AC8FA only to #24A2FD and never reach
system blue, which contradicts owner decision 5 ("light cyan near the top of the
transcript to system blue near the composer"). Light therefore uses the full
span: #5AC8FA at the top of the visible transcript to `systemBlue` (#0088FF)
at the composer. The cyan top bubbles carry white text at about 2:1; Appendix B
item 6 asks the owner whether that light look stands.

For each visible sent bubble with frame F in the document view:

```
top    = clipView.documentVisibleRect.minY            (flipped document coordinates)
height = clipView.documentVisibleRect.height
bubble.gradient.colors = [fill(F.minY - top), fill(F.maxY - top)]
```

So a tall photo or a long message shows the slight change across its own
height, and a one-line bubble is nearly flat.

- The fill layer is a `CAGradientLayer` masked by the bubble's `CAShapeLayer`.
  Its colours change inside `CATransaction.setDisableActions(true)`, so
  scrolling never animates them.
- The clip view posts `NSView.boundsDidChangeNotification`
  (`postsBoundsChangedNotifications = true`). The transcript marks the
  gradient dirty and asks ES's `FrameScheduler` for one frame; the recolour
  runs once per frame for the visible rows only, and never while nothing
  scrolls (ES-B11).
- Own tapback badges do not follow the gradient; they use `tapbackOwn` [M 14].
- Under Increase Contrast the HC stops apply. Reduce Transparency changes
  nothing here.
- The fallback of D2 replaces `fill` with the bottom stop.

### 2.8 Symbols

Every symbol is an SF Symbol from the system; Fabric ships no icon images
besides its app icon. Menu icons and tapback glyphs are drawn from SF Symbols
too.

| Job | Symbol | Where | Source |
|-----|--------|-------|--------|
| Compose | `square.and.pencil` | toolbar | [M 09] |
| Filter | `line.3.horizontal.decrease` | toolbar over the sidebar | [M 09] |
| Search | `magnifyingglass` | search field, empty search state | [M 09, 40] |
| Show sidebar | `sidebar.left` | toolbar while the sidebar is collapsed | [R] |
| Video Call, Voice Call | `video`, `phone` (`.fill` variants in details circles) | toolbar, details actions | [M 09, 33] |
| Details chevron | `chevron.right` 10 pt semibold, `tertiaryLabelColor` (#727272 over the capsule [M 09]), 5 pt after the name | title chip | [M 09] |
| Composer add, emoji | `plus` (14 pt medium); `face.smiling` at 18 pt with `paletteColors: [the circle's glass colour, labelColor]`, which on this SDK draws a solid face disc with the features cut in the glass colour and fills most of the 30 pt circle, as Messages' filled face does (`face.smiling.inverse` draws an outline circle here; checked by rendering both) | composer | [M 09, 50a] |
| Add menu items | in menu order: `photo.on.rectangle` (Photos…) on `systemBlue`, `seal` (Stickers) on `systemPurple`, `doc` (Files…) on `systemGray`, `location.fill` (Location) on `systemGreen`, `list.bullet` (Poll) on `systemOrange`; each glyph white in a 24 pt circle | Add menu | look [M 22] |
| Filter menu scopes | `bubble.left.and.bubble.right` (Messages), space avatars; under Filter By: `message.badge` (Unread), `person.2` (People) | Filter menu | [M 41a] |
| Go Up, jump to latest | `chevron.up`, `arrow.down` | floating buttons | [R] |
| Mention jump, mention mark | `at` | floating button, sidebar gutter | [R] |
| Mark as Unread, Hide Alerts | `message.badge.filled.fill`, `bell.slash.fill`; `bell.slash` in a muted row | swipe actions, rows | [M 09] |
| Pin | `pin`, `pin.slash`, `pin.fill` | menus, rows beyond nine pins | [R] |
| Context menu images (first group) | `magnifyingglass` (Tapback Details…), `arrowshape.turn.up.left` (Reply…), `bubble.left.and.text.bubble.right` (Reply in Thread…), `square.and.arrow.up` (Share…) | message menu | [M 12] |
| Copy, delete | `document.on.document`, `trash` | menus (images hidden by default) | |
| Close | `xmark` | details panel, edit cancel, sheets | [M 18, 33] |
| Confirm edit | `checkmark` on an accent glass circle | edit in place | [M 18] |
| Not delivered | `exclamationmark.circle.fill`, palette white on `systemRed` | transcript, rows | [R] |
| Warning, degraded | `exclamationmark.triangle.fill`, multicolour | footer, cards | |
| Verified | `checkmark.seal.fill` in `controlAccentColor` | names, member rows | |
| Encrypted, unencrypted | `lock.fill`, `lock.open` | conversation header, details | [M 09] |
| Waiting for keys, undecryptable | `lock.circle.dotted`, `lock.slash` | decryption bubbles | |
| Authenticity warning | `exclamationmark.shield` | beside a bubble | |
| Tapbacks | `heart.fill`, `hand.thumbsup.fill`, `hand.thumbsdown.fill`, `exclamationmark.2`, `questionmark`; "HA HA" is two lines of SF Pro Rounded heavy | badges, palette, picker | [M 12, 13] |
| Photo pile label | `square.grid.2x2.fill` | above a pile | [M 10a] |
| Photo grid | `chevron.left` (back), `arrowshape.turn.up.left` (Reply), `square.and.arrow.down` (Save) | in-transcript grid | [M 27e] |
| File card save | `square.and.arrow.down` in a 24 pt circle | audio and file cards | [M 50a] |
| Poll | `circle` (not voted) | option capsules | [M 24a] |
| Location | `location.fill` | location card | |
| Members Add | `plus` on a grey circle | details member grid | [M 50b] |
| Details Photos filter | `line.3.horizontal.decrease` in a glass circle | Photos and Documents tabs | [M 34a, 34b] |
| Empty search | `magnifyingglass` (from `ContentUnavailableView.search`) | sidebar | [M 40] |
| Store unavailable | `externaldrive.badge.exclamationmark` | empty state | |
| Offline | `wifi.slash` | footer | |
| Devices | `laptopcomputer`, `desktopcomputer`, `iphone` | device list | |
| Settings panes | `gearshape`, `at`, `bell.badge`, `lock.shield`, `photo.on.rectangle`, `video`, `internaldrive`, `ellipsis.circle` | settings toolbar | style [M 45a] |
| Call controls | `mic.fill`, `mic.slash.fill`, `video.fill`, `video.slash.fill`, `rectangle.on.rectangle`, `ellipsis`, `xmark`, `phone.down.fill` | call window | |
| QR | `qrcode`, `qrcode.viewfinder` | device grant, verification | |
| Recovery key | `key.fill` | security sheets | |
| Retry | `arrow.clockwise` | inline errors | |

Rendering rules (LANG §9): template monochrome on glass and in toolbars; no
borders on toolbar symbols (the system draws the circle); hierarchical in
lists; palette or multicolour for status; symbol size and weight match the
adjacent text with `SymbolConfiguration(pointSize:weight:scale:)`. Menus on
macOS 27 hide item images by default (`NSMenuItem.preferredImageVisibility`).
Fabric sets `.visible` for whole groups that show images in Messages: the
first group of the message menu (palette rows, Tapback Details…, Reply…, Reply
in Thread…) and Share… [M 12], the Filter menu's scope and filter items
[M 41a], the Add menu [M 22], and the accounts section [S19].

Tapback glyphs (`TapbackGlyphRenderer`): each classic glyph is
`NSImage(systemSymbolName:)` with `SymbolConfiguration(pointSize: 15, weight:
.bold)`, applying `SymbolConfiguration(paletteColors: [glyph colour])` and
`SymbolConfiguration(colorRenderingMode: .gradient)`, the macOS 26 gradient
rendering that gives the dimensional look of [M 12, 13]. "HA HA" is two lines
of 7 pt SF Pro Rounded heavy (`withDesign(.rounded)`) filled with the same
gradient. On an own badge every glyph is white. P7 renders the six at 1x and
2x for the checkpoint 1 board.

### 2.9 Glass and materials

Three layers, back to front (LANG §3.2): content (transcript, list contents),
structural material (the system sidebar and inspector), floating controls
(glass).

| Element | Glass | API | Source |
|---------|-------|-----|--------|
| Toolbar items: Filter, Compose, Video Call, Show Sidebar | system | plain `NSToolbarItem` with an SF Symbol `image`, `isBordered = true`; `NSMenuToolbarItem` for Filter and Call; Fabric draws no background | [M 09] |
| Join (live call) | system, tinted | `NSToolbarItem.style = .prominent`, `backgroundTintColor = .systemGreen` | [R] |
| Title chip capsule | glass | [C16]; exactly one glass layer (P1 checks for a doubled toolbar platter) | [M 09] |
| New Message "To:" capsule | glass | [S17] | [M 01 to 03] |
| Sidebar search field | system | `NSSearchField`, `borderShape = .capsule`, `controlSize = .large`, in a top-aligned split-item accessory with `automaticallyAppliesContentInsets = false` (otherwise the accessory insets its view 10 pt a side and the capsule lands at 18 to 302) and `preferredScrollEdgeEffectStyle = .soft` (the default hard edge draws a full-width hairline under the accessory, which Messages does not have [M 09, 41b, 50a]); the field's frame is `searchFieldFrame`, its cell centres the placeholder and the magnifier on the capsule's midline | [M 09] |
| Composer: plus, field, emoji | glass, one group | `NSGlassEffectContainerView` (`spacing = 10`) holding three `NSGlassEffectView`s with `effectIsInteractive = true` [C13] | [M 09] |
| Edit in place: field, cancel, confirm | glass, one group | the composer's recipe [C26] | [M 18] |
| Floating jump buttons | glass | `NSGlassEffectView` circle or capsule with a borderless `NSButton` [C15] | [R] |
| Tapback picker capsule, its emoji circle, the attribution panel | glass | `NSGlassEffectView`s in a borderless non-activating child `NSPanel` [C9] | [M 13] |
| Details close and Edit, tab pill, Photos bottom bar | glass | `NSButton` `.glass` with `.circle` and `.capsule`; the bottom bar is an `NSGlassEffectView` capsule | [M 33, 34a] |
| Photo grid back circle and Reply/Save capsule | glass | `NSButton` `.glass` | [M 27e] |
| Call controls, title capsule over video | clear glass | `NSGlassEffectView.style = .clear`, with `mediaDim` behind when the video is bright | [R] |
| Invite and preview action bar | glass | the composer's container, holding buttons instead of a field [C14]; the same bar under the intro of the preview pane [S15] (3.15, W14.10), its rows and join conditions [C14]'s | |
| Menus, popovers, sheets, alerts, the sidebar, the inspector, Quick Look | system | Fabric sets nothing | [M 12, 28, 43] |

Never glass: bubbles, cards, rows, the pinned grid, status lines, date lines,
avatars, the conversation header, the room intro, empty states, footer lines,
forms, grouped boxes.

Rules:

- Neighbouring glass that belongs together shares one
  `NSGlassEffectContainerView`. Only the `contentView` of an
  `NSGlassEffectView` holds subviews.
- No `NSVisualEffectView` behind or inside glass, no custom shadows on glass,
  no tint on glass except Join, the call End button and the edit confirm
  circle (`tintProminence = .primary`).
- Fabric's own blur and dims: the reply overlay's `NSVisualEffectView`
  (`blendingMode = .withinWindow`, `material = .contentBackground`, `state =
  .active`) under an `overlayTint` layer, and the `overlayTint` dim of the
  tapback picker and edit mode. Under Reduce Transparency the blur becomes
  `overlayOpaque` and dims become 70 percent opaque.
- Text and glyphs on glass are vibrant: the title chip's name in `labelColor`
  renders pure white in dark [M 09: #FFFFFF, where plain white 85% would give
  #E2E2E2]. Fabric sets the role; the glass does the rest.
- Vibrancy: rows, boxes and the pinned grid sit in the system sidebar and
  inspector materials; views that draw `systemFill`, `separatorColor` or
  secondary text there return `allowsVibrancy = true`, which produces the
  measured renders (#414247 boxes, #444446 separators, the dimmed previews).
- The 27 glass slider needs nothing from Fabric; W14.15 checks both ends at
  checkpoint 2 on the real screen.

### 2.10 Motion

| Token | Value | Use |
|-------|-------|-----|
| `quick` | 0.15 s ease in ease out | crossfades, status text changes |
| `standard` | 0.25 s ease in ease out | panels, overlays, row inserts (the `NSAnimationContext` default) |
| `bubbleSpring` | `CASpringAnimation` mass 1, stiffness 300, damping 25 | send (rise from the composer) and receive (scale from 0.9 and fade) |
| `tapbackSpring` | mass 1, stiffness 400, damping 18, from scale 0.6 | badge pop |
| `typingCycle` | 1.2 s; three dots at phase 0, 0.2, 0.4 s; opacity 0.35 to 1, scale 0.85 to 1 | typing bubble |
| `overlayRise` | 12 pt rise plus fade, `standard` | reply overlay content, edit field |
| `stackFan` | `standard`, spring | photo stack opening into the grid |
| `controlsHide` | 3 s pointer idle, then fade `standard` | call controls |

Reduce Motion (`DisplayOptions.reduceMotion`): every move, scale and spring
becomes an opacity fade of `quick`; the typing dots hold still at 60 percent
opacity; blur and dims appear without animation; send keeps the scroll to the
new bubble but without the rise. Fabric never animates a layer outside the
visible bounds (ES-B11). A test records `animationKeys()` of the affected
layers and asserts only `opacity` keys under Reduce Motion (section 5.5).

### 2.11 Shared components

Each component lists its anatomy, metrics, states, API and the checks that
prove it. "Owner" is the package that builds it (section 4.3); others reuse it
unchanged.

#### C1 Avatar, monogram and composite (owner W14.1)

- A circle at one of the sizes 16, 20, 22, 28, 32, 40, 50, 60, 64, 70 or 72.
  `AvatarView` is a layer-backed `NSView` with `cornerRadius = diameter / 2`,
  `masksToBounds = true` and an image layer.
- Images come from ES's `MediaRepository`: the 32 or 96 crop up to 40 pt; for
  48 pt and above the 320 × 240 scaled thumbnail, centre-cropped to a square
  (an ES 1.2.6 locator request, CR-W14-9). Offline, the cached image or the
  monogram; never an empty circle.
- Monogram: a vertical gradient from `monogramTop` to `monogramBottom`
  [M 09, 50a] in dark, the system grey monogram in light (D35), with white
  initials in `monogram` type. A person without a name
  or initials shows `person.fill` in white at 55 percent of the diameter,
  bottom-aligned as in Messages' generic contact [M 09]; a room without a name
  shows `person.2.fill`.
- Initials: `PersonNameComponentsFormatter` with `style = .abbreviated` on the
  display name; when it returns nothing (a bare user ID, a name that is not a
  person's name), the first letter of each of the first two words, skipping
  punctuation and "@", uppercased with the user's locale. A name that starts
  with an emoji shows that emoji alone.
- Composite (`CompositeAvatarView`, groups): a large member avatar at the top
  leading corner (55 percent of the diameter) and a smaller one overlapping at
  the bottom trailing corner (33 percent), each with a 1.5 pt ring of the
  background [M 09, 42, 50b]. Exactly two member circles, never a third and
  never a badge. The disc behind them follows `compositeBacking`: none in rows
  and unselected pins [M 09, 50a], faint behind the title chip and the details
  header [M 50a, 50b], darkened in a selected pin [M 50b]. Members are the two most recent speakers other than the user, then the
  first joined members. With one other member the composite is that member's
  avatar alone.
- Room monogram (rooms over 50 members or without loaded members, D23): a flat
  circle in one of the eight palette hues, index = FNV-1a 64 of the room ID's
  UTF-8 bytes modulo 8, with initials from the room name.
- Pinned avatars carry a soft shadow (`NSShadow`, black 30%, blur 8, y offset
  3) [M 09]; no other avatar has one.
- Badge: a smaller circle at the bottom trailing edge, 40 percent of the
  diameter (at least 12), on a 2 pt ring of the background it sits on. Used for
  a room's space, a server notice's `checkmark.seal.fill`, and account avatars
  in the Filter menu. Only single avatars take a badge: on a composite it
  covers the second member and reads as a third person.
- Accessibility: decorative (no element) unless it is a button.
- Checks: `monogramInitialsFollowTheRules` (a table of 30 names including
  emoji, RTL, CJK and user IDs); `monogramGradientMatchesReference` (top and
  bottom within ΔE 2 of section 2.12); `compositePicksRecentSpeakers`;
  `roomMonogramColourIsStableAcrossRuns`; `largeAvatarsRequestTheScaledThumbnail`;
  gallery render of every size and the composite in four appearances.

#### C2 Pinned grid (owner W14.4)

- The first row of the sidebar table: a full-width cell holding
  `PinnedGridView`, a plain `NSView` that frames up to nine tiles manually
  (ES cells are manually framed). Tiles sit on a 104 pt column pitch, three per
  line; a partial last line is centred in the sidebar [M 09, 42]. The cell is
  130 pt tall for one line of pins (18.5 above the avatars, 72 pt avatars,
  9.5 to the names, the name line, 21 below) [M 09] and 113 pt taller for each
  further line [R]; it is recomputed only when pins change (section 3.4's
  height cache).
- Tile: a 72 pt avatar [C1] (composite for groups) and the name 9.5 pt below
  in `pinnedName` type, tail-truncated at the tile width [M 42].
- Selection: a 93 × 113 pt tile with `pinTileRadius`, fill `selection` (the
  selection material, so it equals the selected row's fill; 2.6), name white;
  a group composite gains its darkened backing disc [M 50b]. Unselected group
  pins show the two member circles with no disc and no shadow [M 09, 50a].
- Activity [R, checkpoint 2 request]: an unread dot (or "@") at the avatar's
  top leading edge on a 2 pt ring; while someone types, a small typing bubble
  [C12] above the top trailing edge.
- Drag to the grid pins (adds `m.favourite` with the drop position as
  `order`), drag out unpins, drag inside reorders. ⌘1 to ⌘9 open pins in grid
  order.
- In a space scope the grid shows that space's favourites only. With the
  Unread or People filter on, the grid is hidden [M 41b].
- Checks: geometry at sidebar widths 220, 320 and 420, with 1, 2, 3, 5 and 9
  pins (partial lines centred); drag pin and unpin through
  `NSDraggingDestination` in process; the grid is one accessibility list whose
  items read "Pinned, Alice, unread".

#### C3 Unread marks (owner W14.1)

- Dot: a 10 pt filled circle in `unread`. Mention: the `at` symbol at 12 pt
  semibold in `unread`. Muted unread: a 10 pt circle stroked 1.5 pt in
  `unread`.
- In a row its centre is 19 pt from the sidebar's leading edge, between the
  selection's edge (10 pt) and the avatar (28 pt), and level with the row's
  vertical centre [M 08]. On a selected row it is white [M 08, 41b].
- Differentiate Without Color needs nothing more: the three marks differ in
  shape.
- Checks: rendering of the three marks in four appearances; centre at 19 pt
  within 0.5 pt; contrast 3:1 against the sidebar fallback colour and the
  selection colour.

#### C4 Conversation row (owner W14.4)

```
 ┌────────────────────────────────────────────────────────────────┐
 │ ●  (avatar 40)  Weekend Climbing                    9:12 AM     │  name 13 bold, time 12
 │                 Sam: bring the extra rope for the       🔕      │  preview 12, two lines;
 │                 second pitch                                    │  bell.slash under the time
 │                 ───────────────────────────────────────────     │  separator from 74 to 298
 └────────────────────────────────────────────────────────────────┘
  19 = dot centre   74 = text column                 22 to the edge
```

- 86 pt tall [D5]. Avatar 40 pt at 28 pt, vertically centred. Name baseline 28
  pt below the row top, preview baselines at 47 and 64 pt [M 09]; the time
  shares the name's baseline and ends 22 pt from the trailing edge. The
  preview wraps to two lines and truncates the second
  (`maximumNumberOfLines = 2`, `lineBreakMode = .byWordWrapping` with
  `truncatesLastVisibleLine`; a truncating line break mode forces one line).
- Hide Alerts: `bell.slash` at 11 pt in `tertiaryLabelColor` at the trailing
  end of the first preview line, its trailing edge under the time's [M 09];
  the preview wraps short of it.
- Time text: the time today; "Yesterday"; the weekday name within the last six
  days; then a short numeric date ("9/27/26") [M 09]. Formatted in
  FabricPresentation by `RelativeTimeStyle.listTime` (W14.1).
- Separator: a hairline in `separator` from 74 pt to 22 pt before the trailing
  edge [M 09], hidden on the selected row and the row above it.
- Selection: the source list's own rounded selection, inset 10 pt on each side,
  86 pt tall [M 08]; labels on `labelColor` and `secondaryLabelColor` turn
  white through `NSTableCellView.backgroundStyle`. In an inactive window it
  turns grey by itself [M 28].
- Variants of the preview line: typing (a small typing bubble [C12] in place
  of the text) [R], failed (`exclamationmark.circle.fill` and "Not Delivered"
  in `failure`) [R], queued after 2 s ("Sending…"), invite ("Sam invited
  you"), degraded (the last good preview, plus `exclamationmark.triangle.fill`
  after the time with a tooltip, ES C88). Group previews start with the
  sender's first name and a colon.
- Space badge: in the Messages scope, a room that belongs to exactly one
  top-level space shows that space's avatar as a [C1] badge, when the room's
  avatar is a single circle (a photo or a room monogram). A room shown as a
  member composite carries no badge (C1).
- Pinned beyond nine: `pin.fill` at 10 pt after the name.
- Compact variant [D5]: 52 pt, 32 pt avatar, one preview line, same columns.
- Narrow variant [R, checkpoint 2 request]: 96 pt sidebar, the avatar centred
  over a one-line name in 11 pt, the unread mark at the avatar's top leading
  edge.
- New Message row [M 01, 03]: the generic person avatar, "New Message" (then
  "New Message to Alice") in `rowName`, no preview, selected.
- Accessibility: one element per row, label "Weekend Climbing, unread, 1
  mention, Sam: bring the extra rope for the second pitch, 9:12 AM"; counts
  from DC appear here only ("3 unread, 1 mention").
- Checks: geometry of all variants against section 2.12; text truncation never
  clips the time or the bell; label format; render of every preview variant.

#### C5 Bubble (owner W14.1, used by W14.5 and W14.6)

```
            ╭────────────────────────────────────────╮
            │  See you at the crit.                  │   body: 12 pt insets, 32 pt tall,
            ╰───────────────────────────────────╮╭───╯   16 pt continuous corners
                                                 ╰╯      tail curls 5.5 pt below,
                                                         tip 7 pt in from the edge
```

- Shape: `BubbleShape.path(body:side:tail:scale:)` builds an `NSBezierPath`
  (then `cgPath`): a rounded rectangle with continuous corners of
  `bubbleRadius` and, when `tail == true`, a curled tail that leaves the bottom
  edge near the sender-side corner and hooks down and inward, its tip
  `tailInset` (7 pt) in from the body's side edge and `tailDrop` (5.5 pt)
  below its bottom edge [M 09]. The tail never extends past the body's side
  edge. Received bubbles curl at the bottom leading corner, sent at the bottom
  trailing corner, mirrored in right-to-left layouts. The control points are
  fitted in prototype check P9 to the reference silhouette and frozen in code.
- Run position: `single`, `first`, `middle`, `last`. Only `single` and `last`
  have a tail. Radius and insets do not change with position.
- Size: text measured off the main thread at `maxBubbleWidth − 2 ×
  bubbleInsetH` by ES's `TimelineTextLayout`; the bubble is the text size plus
  insets. A one-line bubble is 16 + 2 × 8 = 32 pt at s = 1 [M 09]. Minimum
  width is the height.
- Fill: sent gradient (section 2.7), plain gradient [D3], or `bubbleReceived`.
  Increase Contrast adds the `bubbleReceivedEdge` stroke to received bubbles
  and cards.
- Layers: `BubbleLayer` (a `CALayer` subclass) with a `CAGradientLayer` fill
  masked by a `CAShapeLayer`; the text view sits above. Path cached by (size,
  side, tail, scale).
- Selection: `bubbleSelected` darkening [M 14]; keyboard focus draws the system
  focus ring around the bubble path (`focusRingType`, `drawFocusRingMask()`).
- Variants: `stroked` (outline only, 1 pt, used for reply quotes), `media` (the
  image clipped to the shape, no insets, tail included) [M 26a], `card` (file
  and link cards, grey) [M 29b, 30b], `bare` (no bubble: emoji-only and
  stickers) [M 23c].
- Checks: `oneLineBubbleIsThirtyTwoPointsAtDefaultScale`,
  `onlyTheLastBubbleOfARunHasATail`, `tailStaysInsideTheBodyWidth`,
  `bubbleWidthNeverExceedsTheMaximum`, `rightToLeftMirrorsSides`,
  `tailPathMatchesFrozenPoints`, render gallery of every variant, side, scale
  1.0 and 2.0, four appearances.

#### C6 Content inside bubbles (owner W14.5)

- Text: ES's `MessageTextView` draws the prepared text. Mentions are bold in
  the bubble's text colour; a mention of you is bold too and adds nothing else
  (principle 4); `@room` the same. Bold, italic, underline and strikethrough
  render as sent [M 24d].
- Links: underlined, `bubbleLinkSent` or `bubbleLinkReceived`, pointing-hand
  cursor.
- Inline code: `bubbleCode` on a `codeRadius` background. Code blocks: the
  same, full bubble width, wrapping; blocks longer than 15 lines show the first
  15 and "Show More" in `statusInteractive`.
- Quotes: a 2 pt bar in the text colour at 40 percent, 8 pt indent.
- Lists: hanging indent of 16 pt; headings bold at 1.15 times body.
- Spoilers: a rounded fill in the text colour until clicked (ES).
- Emotes: italic "Alice waves" in the sender's bubble.
- Notices (`m.notice`): received bubble with the text in `secondaryLabelColor`.
- Emoji-only (one to three emoji, nothing else): `bare`, `bubbleEmojiOnly`.
- Images and video: `media` bubble, 300 pt wide at most [M 26a]; video adds a
  44 pt circle of black 40 percent with `play.fill` and a duration capsule at
  the bottom trailing corner. Upload progress: a 3 pt determinate bar inside
  the bottom of the media (`NSProgressIndicator` `.bar`). Consecutive images
  form a stack [C25].
- Stickers: `bare`, up to 160 pt, with the status line under it like any
  message [M 23c].
- Files: a grey `card` bubble with a tail on the sender's side, even when sent
  [M 29b]: a 59 pt Quick Look thumbnail (`QLThumbnailGenerator`, the file
  type's icon until it arrives) 12 pt from the leading edge, the name in
  13 semibold with middle truncation, "Kind · size" in 11 regular secondary
  ("Text Document · 143 bytes"), 89 pt tall.
- Audio (`m.audio`, received or sent from another client; Fabric does not
  record): the file card with a trailing `square.and.arrow.down` save circle
  (24 pt, `boxFill`) [M 50a]; when the event carries a waveform, the card's
  thumbnail becomes a 30 pt play button followed by the waveform in 2 pt bars
  with 2 pt gaps and the duration. Click plays inline.
- Location: a grey card with `location.fill`, the description, and "Open in
  Maps". No map snapshot, so no request leaves for a third party.
- Polls: [C24].
- Link previews (unencrypted rooms only, ES 1.5.8) [D28]: a `card` bubble of
  its own under the message's text bubble, `runInnerGap` apart, with its own
  tail; the text bubble loses its tail [M 10a, 30b]. The image fills the top
  (aspect 1.91:1, at most 180 pt high); the 41 pt footer below it holds the
  title in 13 semibold (two lines) and the site name in 11 regular, in
  `cardFooter` and `cardText`. Cards are never filled with the sent gradient.
- Checks: render of each kind in the corpus; `sentFileAndLinkCardsAreNeutral`;
  heights measured off the main thread (ES-B8 holds).

#### C7 Date lines (owner W14.1 formatting, W14.5 placement)

- Centred, one line, `timeLine` type: "Today 8:42 AM", "Yesterday 10:12 AM",
  "Saturday 1:38 AM", "Fri, Aug 28 at 11:30 AM", "Aug 14, 2025 at 9:41 AM"
  [M 09, 50a] (D18). The whole line is semibold; there is no bold day.
- Placed before the first message of each local calendar day, before any
  message after a lull of `TranscriptRules.lullInterval` (15 minutes), and
  above every system event line [C11] [M 10a]. A date line breaks a run.
- Formatting by `RelativeTimeStyle.timeLine` in FabricPresentation with
  `Date.FormatStyle` and the autoupdating locale (ES 1.8.13), refreshed on
  `NSCalendarDayChanged`. The " at " joiner and the weekday cut-off follow the
  locale's relative-date rules; en_US gives the strings above.
- Not an accessibility element of its own; the following message's label
  carries its time. A rotor "Days" steps through date lines.
- Checks: `timeLinesFollowTheRules` under en_US, de_DE, ja_JP and ar_EG with a
  fixed clock and time zone; `lullInsertsATimeLine`; `everyEventHasATimeLine`.

#### C8 Status line (owner W14.5)

- Under the newest own message only, `statusLine` type, its trailing edge
  `statusTrailingInset` (16 pt) inside the bubble body's trailing edge and its
  top `statusAbove` below the body [M 09]. The line is reserved on the newest
  own message whatever it says, so changes never re-lay out rows (ES PERF-15).
- Texts: "Sending…" (after 2 s), the waiting reasons of [S12], "Delivered"
  [M 09], "Read 9:41 AM" (one-to-one) [R], "Read by Alice, Bob and 12 others"
  (groups, `statusInteractive`, opens the readers popover [C22]), "Not
  Delivered" or "Not Sent · reason" in `failure` [R].
- Edited: "Delivered • Edited" with "Edited" in `statusInteractive` [M 19a];
  on an older own message that was edited, only "Edited" [M 20]. Clicking
  "Edited" expands the history inline and the word becomes "Hide Edits" [C26].
- Failure also places `exclamationmark.circle.fill` (palette white on red,
  17 pt) outside the bubble on its leading side, vertically centred; it is a
  button that opens the fix menu [R].
- Changes crossfade with `quick`.
- Checks: `receiptChangesDoNotRelayoutRows` (ES PERF-15 kept); render of each
  text; the failure button is reachable by keyboard and VoiceOver.

#### C9 Tapback cluster, palette, picker and attribution (owner W14.6)

```
   (👍)                                        badge 28 pt, centre 8 pt above the top,
     ° ╭────────────────────────────────────╮  13 pt inside the corner away from the sender
       │ See you at the crit.               │
       ╰────────────────────────────────────╯
```

- Badge: a 28 pt circle [M 14] with a thought-bubble tail of two small circles
  (5 pt and 2.5 pt) falling toward the bubble. Own reaction: fill `tapbackOwn`,
  glyph white. Others: fill `tapbackOther`, the classic glyph in its own
  colour (section 2.8) [M 50a]; any other key draws its emoji (Apple Color
  Emoji through the text system) or its image-pack image at 15 pt.
- Placement: the badge's centre sits `tapbackRise` (8 pt) above the bubble's
  top edge and `tapbackInset` (13 pt) inside the corner away from the sender's
  side (sent: top leading; received: top trailing) [M 14, 50a]. A bubble with
  reactions moves down until the gap to the item above is at least
  `tapbackClearance` (26 pt), so the badge clears that item by 4 pt [M 14].
  A sender name above a received bubble counts toward the gap: the name stays
  directly above its bubble and the extra space goes above the name.
- Stack: at most three distinct reactions. The front badge sits at the corner;
  each further one sits `tapbackStep` (24 pt) further out, behind the one before,
  so its glyph stays clear of the front badge's edge. Only the front badge has
  the thought tail [M 14, 50a]; the badges behind are plain circles with the
  background ring. Order: own reaction frontmost, then by count, then by most
  recent. When the
  number of people who reacted is larger than the badges shown, a count capsule
  (20 pt high, `tapbackCount` type, fill `tapbackOther`) follows the stack
  [R].
- Context menu palette [M 12]: the message menu starts with two palette rows
  (`NSMenu` with `presentationStyle = .palette`, one `NSMenuItem` per glyph,
  each with an accessibility label): the six classic reactions, then up to five
  recent emoji from `m.recent_emoji` (`recent_emoji.md`) followed by an
  "Add Emoji…" item with `face.smiling`. The user's current reactions show
  selected. Then "Tapback Details…" (when the message has reactions).
- Picker (⌘T or Add Emoji…) [M 13]: the window dims with `overlayTint`, the
  target bubble stays bright, and three glass pieces appear in a borderless
  non-activating child `NSPanel`:
  - a 44 pt capsule above the bubble's top edge, starting at its leading edge,
    holding 36 pt circles at a 38 pt pitch: the six classics, then the recent
    emoji, scrolling horizontally when it runs past the transcript; the
    user's current reaction sits on an accent circle with its glyph white;
  - a separate 32 pt emoji circle (`face.smiling`) beside the bubble on the
    side away from the sender (left of a sent bubble [M 13]) with a thought
    tail, which opens the system Character Viewer
    (`NSApp.orderFrontCharacterPalette(_:)`) [M 13, 21];
  - when the message already has reactions, the attribution panel: a 128 pt
    rounded square near the top centre of the transcript with each reaction in
    a 50 pt dark circle and its reactors' 32 pt avatars beneath, connected by a
    thought tail [M 13, 50c].
  Keys 1 to 6 choose a classic, ← → move along the capsule, Return chooses,
  Escape closes.
- Tapback Details… and a click on a cluster open the same attribution panel
  with the window dimmed [M 50c]; with more than four reactors it becomes the
  Tapback Details popover [C22] listing each reaction with its people.
- Motion: `tapbackSpring` pop; Reduce Motion fades.
- VoiceOver: part of the message's label ("Alice reacted with heart; 3 people
  reacted with thumbs up"); the cluster is an action of the message, not a
  separate stop.
- Checks: placement on both sides and in RTL against section 2.12; ordering;
  count capsule threshold; palette rows read from the `NSMenu` (P7);
  `recentRowFollowsRecentEmojiAccountData`; picker keys; dim and attribution
  render; Reduce Transparency makes the dim opaque.

#### C10 Reply connector, quote and reply count (owner W14.6)

- Connector [M 09, 14, 19b]: a 2 pt `replyLine` that starts at the
  original's tail tip (no gap), drops straight, and turns in one smooth J (a
  10 pt curve, never a sharp corner) toward the reply's side, ending 18 pt out,
  level with the middle of the reply's first bubble. When the reply is the item just after the original it
  is a short hook; when items lie between them, it runs down the original's
  sender side past them.
- Quote: when the original is not the item just above the reply, a `stroked`
  bubble without a tail sits above the reply bubble, on the original sender's
  side, with the original's first two lines in `quoteText` and colours
  `replyQuote*Own` or `replyQuote*Other` [R]. Clicking the quote or the
  connector opens the reply overlay on the original [C27].
- Thread root (`m.thread`): under the root's bubble, "5 Replies" in
  `replyCount` aligned to the bubble text, then " · Bob, Priya" in
  `statusText`, then a 6 pt unread dot when the thread has unread replies
  [R]. It is a button that opens the thread [C27]. Thread replies do not
  appear in the main transcript.
- An original that is not loaded shows "Original message not loaded" in the
  quote until it is fetched; a redacted one shows "Message removed".
- Checks: render of the hook, the long connector, own and other quotes, a reply
  to a removed message, a thread root with and without unread.

#### C11 System event line (owner W14.5)

- Centred, `systemEvent` type, at most two lines, with its own `timeLine`
  above it [M 10a, 20]: "Alice named the conversation "Climbing"", "Bob left
  the conversation".
- Removal [M 20]: "You unsent a message" when you redacted your own message;
  "Alice unsent a message" when Alice redacted hers; "Bob removed a message"
  when a moderator redacted someone else's (the redaction's sender differs
  from the event's). The removed message leaves no bubble.
- A collapsed run is one line, "3 people joined · 1 left", with
  `chevron.down` that discloses the members inline.
- Call events: "Video call · 12 min", "Missed call from Alice" with "Call Back"
  in `statusInteractive`; a MatrixRTC call that Fabric cannot join is the
  line "Call started in an unsupported app" (ES 1.6.1).
- Not glass, not a bubble. Breaks a run.

#### C12 Typing bubble (owner W14.5) [R, checkpoint 2 request]

- A received bubble 44 × 32 pt (times s) holding three 7 pt dots (times s)
  spaced 5 pt (times s) in `secondaryLabelColor`, with the two-circle thought
  tail at its tail corner, at the end of the transcript in ES's fixed typing
  row. In groups the first typer's 28 pt avatar sits beside it, with up to two
  more as 16 pt avatars overlapping it.
- Small variant for rows and pins: 30 × 18 pt.
- Motion: `typingCycle`; still under Reduce Motion.
- VoiceOver: "Alice is typing", "Alice and Bob are typing" (Messages'
  strings), announced only while the conversation has focus.

#### C13 Composer capsule (owner W14.7)

```
 (+)  ╭──────────────────────────────────────────────╮  (☺)    circles 30, field 32,
      │ Message                                      │         11 pt margins, 10 pt gaps
      ╰──────────────────────────────────────────────╯

 (+)  ╭──────────────────────────────────────────────╮  (☺)    with a draft image: the field
      │ ┌──────────────┐                             │         grows into a rounded rectangle,
      │ │   176 × 124  │                             │         previews stack above the text
      │ └──────────────┘                             │
      │ |                                            │
      ╰──────────────────────────────────────────────╯
```

- One `NSGlassEffectContainerView` (`spacing = composerGap`) in a
  bottom-aligned `NSSplitViewItemAccessoryViewController` of the content item,
  `preferredScrollEdgeEffectStyle = .soft`, `automaticallyAppliesContentInsets
  = true`, so the transcript scrolls beneath it. Margins `composerMargin`
  (11 pt) on the sides and bottom [M 09].
- Plus: a 30 pt `NSGlassEffectView` circle (`cornerRadius = 15`,
  `effectIsInteractive = true`) holding a borderless `NSButton` with `plus`
  [M 09]. It opens the Add menu [M 22 for the look]: Photos…, Stickers,
  Files…, Location, Poll. Each item shows its image (24 pt circle, section
  2.8) with `preferredImageVisibility = .visible`; Poll is hidden where the
  room's power levels forbid `m.poll.start`.
- Field: an `NSGlassEffectView` (`effectIsInteractive = true`,
  `cornerRadius = glassFieldRadius`) holding ES's `ComposerTextView` in a
  borderless `NSScrollView`; 32 pt for one line, growing by one line height per
  line up to `composerMaxLines` (8), then scrolling [M 09, 24c]. Text insets
  12 horizontal, 8 vertical. There is nothing inside the field's trailing end:
  Fabric has no voice recording (section 1.4).
- Draft attachments [M 25, 27a]: images and video show as 176 × 124 pt
  previews (`draftPreviewRadius`, aspect-fit) stacked above the text inside the
  field with 8 pt gaps, 12 pt from its leading edge [M 25]; files show as the
  89 pt file card [C6]; a link preview shows as its card [M 30a]. Each preview
  has a remove button (`xmark.circle.fill`, 18 pt) at its top trailing corner.
  The field grows with them up to 300 pt, then scrolls with a visible scroller
  [M 27a].
- Emoji: a 30 pt glass circle with the filled `face.smiling` of section 2.8 [M 09], opening the system
  Character Viewer at the insertion point (`NSApp.orderFrontCharacterPalette`)
  [M 21].
- The plus and emoji circles stay aligned to the field's bottom line as it
  grows [M 24c, 25].
- Placeholder [D4] in `tertiaryLabelColor` (2.2 `composerText`).
- Sticker picker (Add menu > Stickers) [M 23a for the look]: a glass popover
  rising from the plus circle, 190 pt wide and up to 280 pt tall, with a tab
  row of 28 pt circles at the top (`clock` for Recents, then one per image
  pack showing the pack's avatar, `image_packs.md`) and a four-column grid of
  44 pt stickers. Clicking a sticker sends it as `m.sticker` at once (Messages'
  sticker draft step is not copied: Matrix stickers have no caption). Recents
  are the last 16 stickers sent from this Mac.
- Poll editor: [C24].
- Notice line (ES `ComposerNotice`): 11 pt secondary text with a multicolour
  `exclamationmark.triangle.fill`, directly above the capsule, never a banner.
- Text context menu: the system menu of `NSTextView`, with a palette row of
  Bold, Italic, Underline, Strikethrough at the top [M 24a]; no Text Effects.
- No send button; Return sends [M 09].
- Checks: container structure; heights for 1, 4, 8 and 12 lines and with one,
  three and ten draft images; the IME rules of ES 1.8.6 unchanged (C103);
  renders of every mode.

#### C14 Composer replacement bar (owner W14.7)

When sending is not possible, the field is replaced, keeping the container:

| Situation | Bar |
|-----------|-----|
| No permission to post | centred caption "Only admins can send messages" in `scopeCaption` type |
| Invite | glass buttons Decline, Block Sam…, and Join as a prominent glass button (`NSButton.tintProminence = .primary`) |
| Preview of a room not joined | Join (or "Ask to Join" for knock rooms; then "Request sent") |
| Room upgraded | caption "This conversation continues in a new room" and Go to New Room |
| You left | caption "You left this conversation" and Rejoin when the join rule allows |
| Sending paused by trust policy (C69) | caption "Sending is paused until you verify Alice or choose Send Anyway" over the field, field kept |

#### C15 Glass control buttons (owner W14.1)

- `GlassCircleButton`: an `NSGlassEffectView` circle (`cornerRadius =
  size / 2`, interactive) holding a borderless `NSButton` with a template
  symbol in `labelColor`; sizes 18, 24, 30, 32. Used where a system `.glass`
  `NSButton` cannot take the size (composer, floating buttons, file save).
  Elsewhere use `NSButton` with `bezelStyle = .glass` (control sizes 24, 28,
  36).
- Floating buttons in the transcript [R]: Go Up (`chevron.up`) when unread
  messages are above the visible rect, and "@" (`at`) when an unseen mention of
  you is above, stacked at the top trailing corner 12 pt under the scroll edge;
  "12 New Messages" with `arrow.down`, a glass capsule centred 8 pt above the
  composer, when the view is not at the live edge (replaces ES's "new
  messages" pill; ChatKit's "%lu New Messages" string). ⌘↓ jumps to the latest.
- Checks: frames, labels, each is in the key-view loop.

#### C16 Title chip (owner W14.3)

```
                    (avatar 40)              7.5 to 47.5 pt from the window top
            ╭───────(         )────────╮     capsule 44 to 73 pt, glass,
            │  Design Review ›         │     name 13 bold, chevron 5 pt after it
            ╰──────────────────────────╯     centred on the transcript
```

- Anatomy [M 09]: a 40 pt avatar [C1] whose bottom overlaps the top of a
  29 pt glass capsule by 3.5 pt; the capsule holds the name in `titleChipName`
  (vibrant on the glass: pure white in dark [M 09]) and `chevron.right` at 10 pt
  semibold in `tertiaryLabelColor`, 5 pt after the name, with a 12 pt leading
  and 10 pt trailing inset, so the chevron stays close to the text. The
  chip spans 7.5 to 73 pt below the window top; the toolbar circles are
  centred at 26 pt in a 52 pt row, so the chip overhangs the row by about 21
  pt and floats over the transcript's top scroll edge. It is centred on the
  transcript (the content item), and re-centres when Details opens [M 33].
- Groups [M 50a]: a 35 pt member composite on its faint `compositeBacking`
  disc (main member about 20 pt) instead of the avatar, 9 to 44 pt, resting on
  the capsule's top edge, and "N People" (or the room name when it has one) in
  the capsule. A room shown by a room monogram uses a 35 pt monogram in the same
  place.
- Name: one line, tail-truncated at 260 pt. A verified person's name ends with
  `checkmark.seal.fill` at 11 pt in `controlAccentColor`. When threads in the
  conversation have unread replies, a 6 pt `unread` dot sits before the
  chevron.
- Implementation, decided by P1 in this order:
  1. A centred toolbar item (`centeredItemIdentifiers = [titleChip]`,
     `isBordered = false`) whose view is the whole chip. P1 checks that the 21
     pt below the toolbar row is neither clipped nor dead to clicks, and that
     the capsule shows exactly one glass layer (a `.glass` button inside a
     toolbar item can pick up the toolbar's own item platter).
  2. If either fails: the toolbar item keeps a transparent spacer of the
     chip's width, and the chip itself is a `TitleChipView` added to the
     content item's view, above the transcript scroll view, pinned to the
     transcript's top centre with its top 7.5 pt below the window's top edge.
     The view overrides `mouseDownCanMoveWindow` to `false` and `hitTest(_:)`
     to claim its own bounds; P1 checks that a synthetic click in the avatar
     (inside the titlebar band) reaches it rather than the titlebar.
  3. If neither works: a single 28 pt capsule in the toolbar row with a 20 pt
     avatar at its leading end. This fallback is shown to the owner at
     checkpoint 1 before it is accepted.
- Click or ⌥⌘I toggles Details. The item's label is the conversation name;
  the window's title is set to it too, for the Window menu and VoiceOver
  (`titleVisibility = .hidden`).
- Checks: `titleChipGeometryMatchesReference` (avatar 40, capsule 29, top 7.5,
  bottom 73, centred on the transcript within 1 pt, with and without Details);
  `titleChipTakesClicksInItsOverhang`; `titleChipHasOneGlassLayer`.

#### C17 Details panel shell (owner W14.8)

```
 ┌─────────────────────────────── 300 ──┐
 │ (×)                          ( Edit ) │  glass circle and capsule, toolbar row
 │              (avatar 60)              │
 │             Alice Chen  ✓             │  22 bold
 │          @alice:example.org           │  11 secondary
 │        (☎)   (▭)   (⌕)                │  36 pt circles, 16 apart
 │   (Info)  Photos  Documents           │  text tabs, selected pill 28
 │  ╭─────────────────────────────────╮  │
 │  │ Hide Alerts                 (○ )│  │  47 pt rows, 16 between boxes
 │  ├─────────────────────────────────┤  │
 │  │ Send Read Receipts          (● )│  │
 │  ╰─────────────────────────────────╯  │
 └───────────────────────────────────────┘
```

- Content of an `NSSplitViewItem(inspectorWithViewController:)` in AppKit
  [D29], 300 pt by default [M 33, 50b], full height
  (`allowsFullHeightLayout = true`). The content item keeps
  `automaticallyAdjustsSafeAreaInsets = false`, so the inspector is a column
  that resizes the transcript; the chip and Video Call move with it [M 33].
- A scroll view holding a vertical stack with `panelInset` (18 pt) margins.
- Top bar, in the toolbar row: `xmark` glass circle (leading) closes; "Edit"
  glass capsule (trailing) opens Change Name and Photo when the user may
  [M 33, 50b].
- Header: `detailsAvatar` (60 pt person; 60 pt group composite on its faint
  `compositeBacking` disc [M 50b]), the name in
  `detailsTitle` centred (two lines), the verification seal for a verified
  person, then the user ID or room address and the presence line in
  `detailsSubtitle` (presence from `presence.md` appears only here and in
  member rows, as secondary text: "Online", "Last active 2 hours ago").
- Action circles: 36 pt circles in `boxFill`, 16 pt apart, centred, with 15 pt
  symbols in `labelColor` (`tertiaryLabelColor` when unavailable) [M 33]; no
  visible labels; accessibility labels. Person: Voice Call (`phone.fill`),
  Video Call (`video.fill`), Search in Conversation (`magnifyingglass`). Rooms
  with more than two members show only Search in Conversation: Fabric's calls
  are one-to-one (`voip_events.md`), so there is no group call to offer.
- Tabs: text tabs, `detailsTab` type, with a 28 pt glass pill behind the
  selected one and no track [M 33, 34a]: Info, Photos, Documents. The row
  starts at the 16 pt leading inset (not centred), and a full-width
  `separatorColor` hairline sits 16 pt under it, at the top of the scrolling
  content [M 50b]. Built as an
  `NSSegmentedControl` with `segmentStyle = .automatic` and `borderShape =
  .capsule` if P10 shows it renders without a track; otherwise as three
  borderless buttons with a moving `NSGlassEffectView` pill.
- Grouped box (`GroupedBoxView`): `boxFill`, `boxRadius`, rows of 47 pt with
  16 pt insets and hairlines inset 16 pt at both ends, `boxGap` (16 pt)
  between boxes [M 50b];
  rows are switches (`NSSwitch`), disclosure rows (`chevron.right` trailing),
  value rows (a pop-up trailing) or action rows (accent text; destructive rows
  in `failure`).
- Member grid [M 50b]: three 70 pt avatars per line, `memberGap` apart and
  centred, up to eight members, the name under each in `memberName` (regular); the last cell is Add, a `plus`
  on a 70 pt `boxFill` circle. It comes before the switch boxes; in Messages
  only the location box, which Fabric does not have, sits above it [M 50b].
- Photos and Documents tabs: [S13].
- Checks: render per kind (group, person, space) and per tab against section
  2.12; `detailsPanelResizesTheTranscript`; key-view loop; labels.

#### C18 Forms (owner W14.1 for the wrappers, each forms package for content)

- Settings panes (D13 default): SwiftUI `Form` with `.formStyle(.columns)`:
  labels trailing-aligned in a column and ending in colons ("Keep messages:",
  "Text size:"), controls in the second column; checkboxes
  (`.toggleStyle(.checkbox)`) for on and off; pop-up `Picker`s
  (`.pickerStyle(.menu)`) for choices; push buttons for actions; section
  breaks as a full-width separator [M 45a]. Hosted in `NSHostingController`
  with `sizingOptions = [.preferredContentSize]` (ES 1.8.1).
- The D13 alternative and every sheet form (New Group, Room Settings,
  verification): `.formStyle(.grouped)` with `Section` headers and footers,
  `Toggle` `.toggleStyle(.switch)`, `LabeledContent` for read-only values.
- Explanations sit in footers (grouped) or as secondary text under the
  control (columns); no paragraphs between rows.
- Every control has a text label or `.accessibilityLabel` (lint ES4).

#### C19 Status footer line (owner W14.13)

- A bottom-aligned accessory of the sidebar split item
  (`addBottomAlignedAccessoryViewController`, `preferredScrollEdgeEffectStyle
  = .soft`) so the list scrolls under it.
- A line: a 13 pt glyph (small spinning `NSProgressIndicator` while waiting,
  `wifi.slash` offline, multicolour `exclamationmark.triangle.fill` for tier
  2), text in `scopeCaption` type, optionally a small push button
  (`controlSize = .small`) or a 4 pt determinate bar for migrations.
- At most two lines visible; more lines collapse into "More…" which opens a
  popover listing them all.
- Appears 3 s after a condition starts (offline) or at once (tier 2);
  disappears with a `quick` fade.

#### C20 Content card (owner W14.1)

- A content-layer card: `boxFill`-like `quaternarySystemFill`, 12 pt
  continuous corners, at most 520 pt wide, centred, 20 pt from the transcript
  sides, padding 12 vertical and 16 horizontal; a 17 pt symbol leading, a
  13 semibold title, 12 regular secondary body, then buttons trailing (regular
  push buttons; the primary one is the trailing one).
- Uses: tier-3 health card (in a top-aligned accessory of the content item,
  above the scrolling transcript), identity-change notice (in the transcript at
  the point of change), verification request, room upgraded, server notice.
- Increase Contrast adds a 1 pt `separatorColor` border.

#### C21 Empty states and skeletons (owner W14.1)

- Text-only empty state (`TextOnlyEmptyStateView`, AppKit) for the transcript
  pane [M 44]: centred, a title in `emptyTitle` (26 bold, secondary), one or
  two lines of `emptyBody`, then at most two small push buttons
  (`controlSize = .small`), a destructive one with red text. Used for No
  Conversation Selected and every other transcript-pane empty state.
- Symbol empty state for the sidebar [M 40]: `ContentUnavailableView.search
  (text:)` for search with no results ("No Results", "Check the spelling or
  try a new search."), and `ContentUnavailableView(_:systemImage:description:)`
  for an empty list or filter, hosted in AppKit.
- Skeletons: rows of a grey avatar circle and two bars (60 and 40 percent
  wide, 8 pt high, 4 pt radius) in `skeleton`; bubbles as grey capsules of
  three widths. They appear only if loading takes longer than 150 ms and never
  shimmer.

#### C22 Popover list (owner W14.6)

- `NSPopover`, `behavior = .transient`, 300 pt wide, up to 400 pt high, a
  title line in 13 semibold with a close `xmark` glass circle at its trailing
  end [M 49d], then grouped boxes [C17 style]: one box per group (a reaction,
  a poll option, "Read"), its header row holding the group's name in 13
  semibold and its count trailing, then rows of 36 pt: 28 pt avatar, name,
  trailing detail (time) in secondary. Used for readers, Tapback Details, Poll
  Details and the "Why can't I read this?" explanation.

#### C23 Conversation header and room intro (owner W14.5)

- Header [M 09] (D32): two centred lines in `headerLine` type above the first
  date line: the room's canonical address or the person's user ID (omitted when
  neither exists), then `lock.fill` "Encrypted" or `lock.open` "Not Encrypted"
  (9 pt symbol, 2 pt before the word). It sits at the top of history, 18 pt
  above the first date line, and scrolls with the transcript.
- Room intro, only when the conversation has no messages yet and in previews:

```
                       (avatar 64)
                     Design Review
       Weekly crit for the design team. Bring WIP.
          #design-review:example.org · 24 people
                  🔒 Encrypted
```

  avatar, name in `introName`, topic in `introBody` (three lines, links
  active), address and member count in 11 secondary, then the header's lock
  line. Invites add "Sam Taylor invited you" in 13 semibold; a knock adds
  "Ask to join to see messages".

#### C24 Poll (owner W14.6)

```
                              ( Tuesday             ○ )    option capsules, 32 pt,
                ( Wednesday                      (◉) )     14 apart, trailing-aligned
                              ( Thursday            ○ )    for own polls
             ╭─────────────────────────────────────╮
             │ Which day works for the crit?       │       the question as a bubble
             ╰─────────────────────────────────────╯
                                          Delivered
```

- Look [M 24a, 49b, 49c, 49d]: the options as separate capsules stacked above
  the question bubble, on the poll sender's side. Width shows the vote share:
  an option with no votes is as wide as its text plus 60 pt (174 pt for a short
  label [M 24a]), the leading option is 350 pt (times s, at most
  `maxBubbleWidth`) [M 24a, 49d], and the others fall between in proportion to
  their votes. Undisclosed polls keep every option at the no-vote width until
  they end. An option the user voted for
  is filled with `pollTint`, its text white, and shows up to three voters'
  20 pt avatars at its trailing end. Other options are filled with
  `pollUnvotedFill`, text in `pollTint`, with an empty `circle` at the trailing
  end, or voters' avatars when others chose it. The question is an ordinary
  bubble in the sender's colours, with the status line under it.
- Voting: click an option (`m.poll.response`); click it again to remove the
  vote; for `max_selections` above 1 options toggle independently.
- Undisclosed polls (an `m.poll.start` whose `kind` is undisclosed, under its
  stable or unstable name): no voters or counts until the poll ends; the
  user's own choice still shows filled.
- Ended polls: the winning option keeps the fill, the others show counts in
  place of the circle, and the question bubble's status reads "Poll Ended".
- Poll Details [M 49d]: from the context menu, or a click on voter avatars:
  the [C22] popover titled "Poll Details", one box per option in vote order
  with its count and voters, then "No Votes" listing members who have not
  voted (rooms of at most 50 members).
- Creator actions: End Poll… in the poll's context menu (a confirmation
  alert). There is no Add Choice: Matrix polls cannot gain options after they
  start.
- Poll editor [M 49a]: Add menu > Poll expands the composer into a rounded
  rectangle holding a centred options box (360 pt wide, 13 semibold rows of
  40 pt, an empty placeholder row "Choice 3" that becomes a new row when typed
  into, an `xmark` at the top trailing corner that cancels the poll); the
  question is typed in the composer's text line under it. A pop-up beside the
  `xmark` sets Disclosed or Undisclosed and "Allow multiple answers". Return
  sends `m.poll.start` once there is a question and two options.
- VoiceOver: one element for the poll ("Poll, Which day works for the crit?,
  3 options, you voted Wednesday") with an action per option.
- Checks: render of open, voted, ended and undisclosed polls in both sides;
  `pollHasNoAddChoice`; editor states; `pollDetailsListsVotersAndNoVotes`.

#### C25 Photo stack and photo grid (owner W14.6)

- Grouping (D31): consecutive `m.image` (and `m.video`) events from one sender
  within `photoStackWindow` (60 s) of each other, with nothing between them,
  form one stack item. A stack breaks a run like any message.
- Two to four items: a fanned stack [M 27b]: each item a `media` bubble 230 pt
  wide (times s), rotated by −3°, +2°, −1.5°, +3° in turn, offset by 24 pt
  vertically, the last on top and the only one with a tail.
- Five or more: a pile [M 27d, 10a]: the newest item as a 300 pt `media`
  bubble with the edges of three more peeking out behind it at small
  rotations, and "N Photos" with `square.grid.2x2.fill` in `photoCount` type
  above its top trailing corner.
- Click on the pile or "N Photos" opens the photo grid in the transcript pane
  [M 27e]: the transcript is replaced by a grid of the stack's items (square
  tiles with 16 pt corners, as many columns of at most 220 pt as fit, 8 pt
  gaps), a `chevron.left` glass circle at the top leading corner that returns,
  a glass capsule at the top trailing corner with Reply and Save, and "N
  Photos" centred at the bottom. Click on a tile opens Quick Look with the
  stack as its items [M 27f]. Escape returns.
- Checks: grouping rule with the injected window (an image after 61 s starts a
  new stack; a text between breaks it); render of 2, 3, 4, 5 and 10 items;
  grid open and back; Quick Look order.

#### C26 Edit in place and edit history (owner W14.6)

```
  (×)  ╭───────────────────────────────────────────╮  (✓)    the bubble becomes a glass
       │ Moving the crit to Thursday.|             │         field at its own position;
       ╰───────────────────────────────────────────╯         everything else dims
                                          Delivered
```

- Start: Edit in the message menu, ⌘E (the last own message, D16) or Up in an
  empty composer. The bubble is replaced, at its own position, by a glass
  field (the composer's recipe: `NSGlassEffectView`, `glassFieldRadius`,
  `ComposerTextView` with every ES 1.8.6 rule) at least half the transcript
  wide and growing toward the sender's opposite side [M 18]; a 30 pt `xmark`
  glass circle sits before it and a 30 pt accent glass circle with
  `checkmark` (`tintProminence = .primary`) after it, in the bubble's outer
  margin. Other bubbles fade to `editDim`; the composer stays but is disabled.
- Return or the checkmark saves (`m.replace`); Escape or the `xmark` cancels.
  An unchanged text saves nothing.
- After saving, the status reads "Delivered • Edited" on the newest own
  message, "Edited" on others [M 19a].
- History [M 19b]: clicking "Edited" expands earlier versions inline as
  `historyFaded` bubbles without tails stacked above the current bubble, oldest
  first, and the word becomes "Hide Edits". Any message edited by anyone can
  show its history; only the sender can edit.
- An edit that is not decrypted yet keeps the old text and shows "Edited ·
  Waiting for the edit" in secondary.
- Checks: `editFieldReplacesTheBubbleInPlace` (frame within 2 pt of the
  bubble's top and sender-side edge); keys; IME rules inside the edit field;
  history expand and collapse; dim render; Reduce Transparency.

#### C27 Reply overlay (owner W14.6)

- Used for Reply…, Reply in Thread… and for opening a thread or a reply chain
  [M 16, 17] (D10). Back to front inside `ContentPaneSlots.overlay`: the
  transcript; an `NSVisualEffectView` blur (`.withinWindow`,
  `.contentBackground`) under an `overlayTint` layer (`overlayOpaque` under
  Reduce Transparency); the overlay's own transcript view, at the full
  transcript width with the normal margins (received leading, sent trailing),
  with its own date lines; the composer switches to the overlay's
  `ComposerController` with the placeholder "Reply" and keeps its position.
  The sidebar and toolbar stay undimmed.
- Content: for Reply…, the original alone [M 16]; for a rich reply chain, the
  original and the replies to it that are loaded; for a thread, the root and
  every thread reply (ES's thread `TimelineModel`) [M 17]. When the content is
  shorter than the space between the toolbar's scroll edge and the composer,
  it is vertically centred in it; otherwise it scrolls and opens at the newest
  item.
- Closing: Escape, a click on the dimmed area outside every bubble, or sending
  a rich reply. No Done button [M 17].
- Opening also from: "N Replies", a thread notification, a row in Details >
  Threads, a click on a reply connector or quote.
- Keyboard: Escape closes; ⌘R inside replies within the overlay's context.
  VoiceOver: the overlay is a modal group ("Thread, 5 replies" or "Reply to
  Alice"); focus moves to the overlay composer; closing returns focus to the
  element that opened it.
- Motion: the blur and tint fade in (`standard`) and the content rises 12 pt
  (`overlayRise`); Reduce Motion fades only.
- Checks: open and close paths; full-width layout (sent bubbles end 20 pt from
  the trailing edge); vertical centring; focus return; Reduce Transparency
  render; `threadNotificationOpensTheOverlay`.

### 2.12 Reference measurements

Every [M] value above comes from this table. Pixel coordinates are in the
capture's own pixel grid (2x; screen captures include the 33 pt menu bar).
Colours are sRGB after conversion from the captures' "Display" profile. Text
sizes compare the measured ink width with `CTLineGetImageBounds` of the same
string at candidate sizes; the string itself is not reproduced when it is
personal content. Rendered colours that come from vibrancy or glass are marked
"rendered": Fabric meets them by using the named system role, and the test
compares roles, not pixels.

W14.1 commits this table as data (`Tests/FabricDesignTests/Fixtures/ReferenceMeasurements.json`,
numbers only, no images) and `tokensMatchReferenceMeasurements` asserts that
every token equals its measured value within the tolerance column. When the
owner's captures are present on the machine,
`referenceMeasurementsReproduceFromOwnerCaptures` (opt-in, skipped otherwise)
re-measures each row from the captures at the listed coordinates, so a wrong
row cannot hide.

| # | Token | Measured | File | Pixel coordinates | sRGB / evidence | Tolerance |
|---|-------|----------|------|-------------------|-----------------|-----------|
| M1 | `sidebarWidth` | 320 | 09 | sidebar meets transcript at x 640 on row y 51 | #262628 rendered / #1E1E1E | 1 |
| M2 | `sidebarInset`, `searchFieldFrame` | 8; 62 to 98 tall 35.5 to 36 | 09 | search capsule x 15 to 624, y 124 to 195; placeholder and magnifier centred on y 160; magnifier centre x 42 | fill #434247, placeholder #9A9A9A rendered | 1 |
| M3 | Filter circle | 36, trailing edge at 312 (= search trailing edge) | 09 | x 551 to 624, y 16 to 88 | #424146 rendered | 1 |
| M4 | Compose circle | 36, leading edge 8 inside the transcript | 09 | x 655 to 728, y 16 to 88 | | 1 |
| M5 | Video Call circle | 36, trailing edge 8 inside the window | 09 | x 3368 to 3440, y 16 to 88 | | 1 |
| M6 | `toolbarRow` | circles centred at 26 | 09 | circle y 16 to 88 | | 0.5 |
| M7 | `titleChipAvatar` | 40, from 7.5 to 47.5 | 09 | x 2010 to 2089, y 15 to 95 | monogram #686476 top | 1 |
| M8 | `titleChipCapsule` | 29, from 44 to 73; centre x = transcript centre | 09 | capsule y 88 to 146 at x 1900; chip centre x 2049 vs transcript centre 2048 | #3D3D3D to #444444 rendered | 1 |
| M9 | `titleChipComposite` | about 22, capsule 29 | 50a | composite y 91 to 134, capsule y 154 to 213 at x 2000 | | 2 |
| M10 | `rowHeight`, `rowSelectionInset` | 86; 10 | 08 | selection x 21 to 618, y 520 to 692 | #0091FF | 1 |
| M11 | `rowAvatarLeading`, `rowAvatar` | 28; 40 | 08 | avatar x 56 to 135 at y 606 | | 1 |
| M12 | `unreadDot`, `unreadCentreX` | 10 (9 to 10); 19 (18.75) | 08 | dot x 29 to 46, y 597 to 614 | #FFFFFF on the selected row | 0.5 |
| M13 | `rowTextLeading` | 74 | 09 | second row's name ink starts at x 149 | | 1 |
| M14 | `rowTrailing` | 22 | 09 | second row's time ink ends at x 594, y 666 to 683 | | 1 |
| M15 | Hide Alerts mark | `bell.slash` at the end of preview line 1, under the time | 09 | glyph centre (584, 712) | | 2 |
| M16 | Row separator | from 74 to 298 | 09 | x 148 to 595, y 796 to 797 | #444446 rendered | 1 |
| M17 | `rowName` | 13 bold | 09 | second row's name, ink width 28.0 | CTLine 13 bold 27.7, 14 bold 29.7 | size |
| M18 | `rowPreview` | 12 regular | 09 | second row, preview line 1, ink width 203.0 | CTLine 12 pt 203.1, 13 pt 217.3 | size |
| M19 | `rowTime` | 12 regular | 09 | second row's time, ink width 43.5 | CTLine 12 pt with U+202F 43.4 | size |
| M20 | `pinnedAvatar` | 72 (73 with antialiasing) | 09 | x 144 to 290, y 232 to 378 | monogram #6B6779 → #433B60 | 1 |
| M21 | `pinnedPitch` | 104; partial lines centred | 42, 09 | three pins centred at x 112, 318, 527 (42); two pins at x 216, 423 around the sidebar centre 320 (09) | | 1 |
| M22 | `pinnedName` | 11 regular, secondary | 09 | first pin's name, ink width 24.5 | CTLine 11 pt 24.1 | size |
| M23 | `pinnedTile` | 93 × 113 | 50b | x 331 to 516, y 280 to 506 | #0091FF | 1 |
| M24 | One-line bubble | 32 | 09 | received bubble y 434 to 497 at x 1000 | | 0.5 |
| M25 | `bubbleBody` | 13 regular | 09 | received bubble text ink x 706 to 1847, width 570.5 | CTLine 13 pt 570.5, 14 pt 607.9 | size |
| M26 | `bubbleInsetH` | 12 (ink 12.5 to 13) | 13 | sent body x 2656 to 3415, text x 2681 to 3389 | | 1 |
| M27 | `bubbleRadius` | 16, continuous | 10a | two-line bubble's top leading corner at (2659, 1515): corner profile fits r = 16 | | 1 |
| M28 | `transcriptMargin` | 20 | 09 | received body leading edge x 680; sent body trailing edge x 3415 | | 0.5 |
| M29 | `tailDrop`, `tailInset` | 5.5; 7 | 09 | sent tail tip near (3401, 588), body bottom y 577, body edge x 3415 | | 1 |
| M30 | `transcriptAvatar`, `avatarToBubble` | 28; 7 (bubble at 55) | 50a | avatar x 680 to 736; bubble leading edge x 750 | | 1 |
| M31 | `senderName` | 10 regular | 50a | name above a received card, ink x 775 to 920, width 73.0 | CTLine 10 pt 72.8 | size |
| M32 | `statusLine`, `statusTrailingInset` | 10 semibold; 16 | 09 | "Delivered" ink x 3292 to 3382, y 589 to 604 | width 45.5 vs CTLine 45.8; #9E9E9E | size, 1 |
| M33 | `timeLine` | 10 semibold | 09 | "Today 8:42 AM" ink x 1976 to 2117, y 274 to 293 | width 71.0 vs 72.6; #9A9A9A | size |
| M34 | `headerLine` | 10 semibold, two lines | 09 | ink x 1990 to 2105, y 193 to 238 | line 1 width 46.0 vs 46.2; #999999 | size |
| M35 | `systemEvent` | 10 regular | 20 | "You unsent a message" ink x 1940 to 2154, y 675 to 693 | width 107.5 vs CTLine 107.0 | size |
| M36 | `transcriptBackground` | #1E1E1E | 09 | (1400, 1200) | #1E1E1E | ΔE 1 |
| M37 | `bubbleReceived` dark | #3A3A3C | 09, 29b | (1200, 444); (3300, 2030) | #3B3B3D both | ΔE 1 |
| M38 | Sent gradient | span 0.6 of the visible height | 09, 10a | (2600, 312) window y 156; (3040, 850) window y 392; (3400, 2080) window y 1007 | #3E9AFF, #359AFF, #1F95FF; model #3A9BFF, #329AFF, #1C96FF | ΔE 1.5 |
| M39 | `selection` | the system row selection | 08 | (600, 640) | #0091FF rendered | role |
| M40 | `monogramTop` / `monogramBottom` | #6B6779 / #433B60 | 09 | (216, 236) and (216, 372) on the first pin; scan of x 216 from y 232 to 378 | #6A667B, #3F375B at the sample points | ΔE 2 |
| M41 | `overlayTint` dark | black 40% | 16 | (1400, 800) over #1E1E1E | #111111 | ΔE 1 |
| M42 | Picker dim | `overlayTint` | 13 | (1200, 1400) | #0F0F0F (model #121212) | ΔE 1.5 |
| M43 | `tapbackOwn` | `systemBlue` | 14 | (2638, 542) | #098BF7 (systemBlue dark #0091FF) | ΔE 3 |
| M44 | `replyLine` dark | white 16% | 19b | connector region x 680 to 720, y 600 to 660 | #434343 p99 (model #424242) | ΔE 1 |
| M45 | `cardFooter` | image edge × 0.92 | 30b | (3100, 2070), image edge #FFFFFF at (2840, 1740) | #EBEBEB | ΔE 1 |
| M46 | `pollTint`, `pollUnvotedFill` | `systemOrange`; 30% | 24a | voted (3150, 1522); unvoted (3300, 1430) | #F8AF4A rendered; #614522 | role; ΔE 3 |
| M47 | `boxFill` | `systemFill`, vibrant | 50b | (3400, 1100) | #414247 rendered | role |
| M48 | `panelBackground` | inspector material | 50b | (3400, 1800) | #262528 rendered | role |
| M49 | `tapbackBadge`, `tapbackRise`, `tapbackInset` | 28; 8; 13 | 14 | badge x 2631 to 2688, y 514 to 570; bubble top y 558, leading edge x 2634 | | 1 |
| M50 | `pickerCapsule`, circles | 44; 36 at a 38 pitch | 13 | capsule y 550 to 639; selected circle x 2648 to 2718, y 555 to 626 | accent #006EE2 rendered | 1 |
| M51 | `attributionPanel` | 128 × 130 | 13 | x 1922 to 2178, y 238 to 498 | | 2 |
| M52 | `composerCircle`, field, margins, gap | 30; 32; 11; 10 | 09 | plus x 662 to 722, y 2084 to 2143; field x 742 to 3353, y 2082 to 2146; emoji x 3374 to 3434 | field #3C3C3C rendered | 1 |
| M53 | `inspectorWidth` | 300, resizing | 50b, 33 | column x 2856 to 3456; chip and Video Call shifted left (33) | | 1 |
| M54 | `detailsAvatar`, `detailsTitle` | 60; 22 bold | 33 | avatar y 118 to 237 at x 3156; title ink height 21, width 235 | CTLine 22 bold for the same string | 1, size |
| M55 | `detailsActionCircle`, `actionGap` | 36; 16 | 33 | circles x 2964 to 3036, 3068 to 3140, 3172 to 3244, 3276 to 3348 at y 358 | | 1 |
| M56 | `detailsTabHeight`, `detailsTab` | 28; 11 regular | 33 | pill x 2892 to 2991, y 426 to 482; "Documents" ink width 58.0 | CTLine 11 pt 57.9 | 1, size |
| M57 | `boxRowHeight`, `boxGap` | 47; 16 | 50b | boxes at x 3400: y 869 to 1058 (two rows), 1093 to 1190, 1225 to 1318, 1353 to 1446, 1481 to 1574 | | 1 |
| M58 | `memberGridAvatar`, `memberGap`, `panelInset` | 70; 25.5; 18 to 19.5 | 50b | avatars x 2895 to 3034, 3086 to 3225, 3277 to 3416 at y 710; box x 2893 to 3418 | | 1 |
| M59 | `memberName`, `boxRow` | 10 regular; 13 regular | 50b | name under the first avatar, width 21.5; first switch row label, width 65.0 | CTLine 10 pt 22.1; 13 pt 65.3 | size |
| M60 | `toFieldHeight` | 36; `plus` circle 22 | 03 | capsule x 657 to 3442, y 16 to 87; plus x 3376 to 3420 | | 1 |
| M61 | `pollOptionHeight`, gap, widths | 32; 14; 174 no votes, 350 leader | 24a, 49d | options y 1400 to 1463, 1492 to 1555, 1585 to 1648 at x 3400 (24a); widths 174 and 350 (49d) | | 1 |
| M62 | `linkCardWidth`, footer | 348; 41 | 30b, 10a | card x 2716 to 3410 (30b); footer y 2002 to 2083 at x 3200 | | 2 |
| M63 | `fileCardHeight`, thumbnail | 89; 59 at a 12 inset | 29b | card y 1905 to 2083, x 2866 to 3415; thumbnail x 2891 to 3008 | #3B3B3D | 1 |
| M64 | Single photo | 300 × 210 | 26a | bubble x 2816 to 3416, y 1100 to 1520 | | 2 |
| M65 | `draftPreview` | 176 × 124, 12 from the field's leading edge | 25 | x 766 to 1117, y 1904 to 2150 | | 1 |
| M66 | Search section, empty title | 13 semibold; 17 bold | 39, 40 | "Messages" ink x 26 to 149, y 239 to 262 (39); "No Results" ink x 235 to 405, y 1292 to 1317 (40) | widths 61.5 and 85.0; CTLine 13 semibold 61.7, 17 bold 85.5 | size |
| M67 | `emptyTitle` | 26 bold, secondary | 44 | title ink x 1756 to 2337, y 1119 to 1158 | width 291.0 vs CTLine 26 bold 290.8; #9A9A9A | size |
| M68 | Settings window | 600 wide; 7-step text size slider, thumb on step 4 | 45a | window 1200 px wide; seven ticks from x 468 to 831 at y 1266; thumb centre x 650 | | 1 |
| M69 | Sent bubble edge vs status | status ink ends 16 inside the body edge | 09 | body edge x 3415, "Delivered" ink end x 3382 | | 1 |
| M70 | Date line spacing | 18 above, 6 below | 09 | header bottom y 238, date line y 274 to 293, first bubble top y 305 | | 1 |

Known differences between these measurements and Fabric's offscreen renders
are listed in section 5.4 (glass and materials draw as opaque fallbacks, no
vibrancy), so the render audits compare roles where the table says "rendered"
or "role".

## 3. Surfaces

Section numbers match MAP's: [S4] here is MAP §4. MAP gives the reasoning,
the Matrix mapping and the ES changes; this section gives what to build and
what to check. Each surface names its reference captures; section 5.6 maps
them for the critic.

### 3.0 Rules every surface follows

These hold everywhere and are not repeated below. A surface section lists
only what is specific to it.

| Aspect | Rule |
|--------|------|
| Light and dark | Colours come only from the roles of section 2.6, resolved at draw time; no colour is cached across an appearance change (`viewDidChangeEffectiveAppearance` re-resolves layer colours). The first window gets its appearance and background before content appears (ES 1.8.10). Dark matches the captures; light uses the system definitions of the same roles (D34). |
| Increase Contrast | Fabric's colours switch to their HC values by themselves; received bubbles, cards and grouped boxes gain their 1 pt edges; system controls and glass draw their own edges. |
| Reduce Transparency | System glass and materials turn opaque by themselves. Fabric's blur becomes `overlayOpaque`, its dims 70 percent opaque. |
| Reduce Motion | Section 2.10. |
| Differentiate Without Color | Every state has a shape or a word besides its colour: dots differ in shape, failures carry a glyph and text, verified carries a seal, green bubbles are matched by "Not Encrypted" in the header and the "Unencrypted Message" placeholder. |
| Inactive window | Selections turn grey by themselves [M 28]; glass dims by itself; nothing else changes. |
| Keyboard | Every control is in the key-view loop and works with Full Keyboard Access; arrows move in lists; Return opens; Space opens Quick Look on media; Escape closes the innermost transient surface (ES 1.8.7). No keyDown handler takes a key a menu owns (ES 1.8.8). |
| VoiceOver | One element per row or message; every control labelled; decorative avatars hidden; states in labels, never only visual; announcements capped (ES 1.8.9). |
| Text scale | Only the transcript, composer and reply overlay follow `TranscriptScale`. At 26 pt body the layout stacks rather than clips: status lines wrap, tapback clusters move above, media shrink to the width. |
| Right to left | Layouts use leading and trailing. Sent bubbles sit on the trailing side, which is the left in right-to-left languages, as in Messages. Tails, badges and connectors mirror. Symbols with direction use the system's mirrored variants. |
| Loading | Nothing for 150 ms, then skeletons [C21]; never a spinner in the middle of content; never a blocking progress screen (ES 1.4.3). |
| Offline | The normal UI with cached content plus the footer line [C19]; controls that need the network stay enabled and queue (ES), except where noted. |
| Errors | Inline, at the place of the failure, in Apple's alert wording (HIG alerts): what happened, then what the user can do. Never a toast. Red only per principle 5. |

States named in the brief and where they are specified:

| State | Specified in |
|-------|--------------|
| Loading | 3.0 and each surface |
| Empty | [S31] and each surface |
| Error | [S20], [S21], each surface |
| Offline | [S20], [S8], [S16] |
| Encrypted, unencrypted | [C23], [S14], [D3], [D4] |
| Unverified, verified, identity changed | [S14] |
| Not delivered | [S12], [C8] |

### 3.3 Main window and toolbar

References: 09, 10a, 08, 12, 33, 50a.

```
┌──────────────────────────────── 320 ┬───────────────────────────────────────────────────────┐
│ ● ● ●                          (≡)  │ (✎)                    (◉)                       (▭)  │  circles 36 at y 26
│ (🔍 Search                        ) │                ( Design Review › )                    │  chip 7.5 to 73
│                                     │ ┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄ soft scroll edge ┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄ │
│      (◉)        (◉)        (◉)      │                #design-review:example.org             │  header, 10 semibold
│     Alice     Family     Design     │                      🔒 Encrypted                     │
│                                     │                     Today 8:42 AM                     │
│ ▐● (◉) Weekend Climbing    9:12 AM ▌│                         ( Love the new layout. )      │
│ ▐      Sam: bring the extra rope   ▌│                                         Delivered     │
│        Book Club           Tuesday  │                                                       │
│        Sure, see you then       🔕  │ (+) ( Message                                  )  (☺) │  11 from the bottom
└─────────────────────────────────────┴───────────────────────────────────────────────────────┘
```

Components and API:

- `NSWindow` with `.fullSizeContentView`, `titleVisibility = .hidden`,
  `toolbarStyle = .unified`, `titlebarSeparatorStyle = .none`, title set to the
  conversation name (or "Fabric" with none selected; with several accounts the
  account's user ID is appended for the Window menu [S19]).
- `NSSplitViewController` subclass with three items:
  `NSSplitViewItem(sidebarWithViewController:)` (edge to edge [D1], 320 pt,
  `minimumThickness = 96`, `maximumThickness = 420`,
  `canCollapseFromWindowResize = true`), the content item
  (`automaticallyAdjustsSafeAreaInsets = false`, minimum 400 pt) and
  `NSSplitViewItem(inspectorWithViewController:)` (300 pt, collapsed by
  default, a column that resizes the content [D7]); every item
  `titlebarSeparatorStyle = .none`; divider `.thin`. The subclass overrides
  `splitView(_:constrainSplitPosition:ofSubviewAt:)` to snap the sidebar to
  96 pt when dragged below 220 pt [S4].
- Toolbar (`allowsUserCustomization = false`, `displayMode = .iconOnly`),
  items in order: Filter (`NSMenuToolbarItem`, `showsIndicator = false`),
  `sidebarTrackingSeparator`, Compose, flexible space, title chip [C16]
  (`centeredItemIdentifiers`), flexible space, Video Call [D26] (shown only in
  conversations with exactly two members), `inspectorTrackingSeparator`.
  `toggleSidebar` is inserted at index 0 only while the sidebar is collapsed.
  Compose and Video Call have `visibilityPriority = .high`. The circles are
  the system's 36 pt glass circles, centred 26 pt from the window top [M 09].
- The content pane exposes three slots that wave-C packages fill without
  editing the shell: `ContentPaneSlots.statusCard` (top-aligned accessory,
  [C20]), `.composer` (bottom-aligned accessory, [C13] or [C14]) and
  `.overlay` (a view above the transcript and below the toolbar, for the reply
  overlay [C27], the photo grid [C25], the edit dim [C26] and the New Message
  pane [S17]).

States:

| State | Window shows |
|-------|--------------|
| No account | the sign-in window instead [S22] |
| First sync | sidebar skeleton rows and "Loading conversations…" in the footer; transcript empty state "No Conversation Selected" |
| No conversation selected | the text-only empty state [C21] in the transcript; toolbar shows only Filter, Compose and, while collapsed, Show Sidebar; no chip, no Video Call |
| New Message | the "To:" capsule replaces Compose, chip and Video Call [S17] [M 01] |
| Store cannot open | [S31] full-window empty state; toolbar hidden (`window.toolbar?.isVisible = false`) |
| Offline | normal window plus the footer line |
| Details open | the transcript narrows by 300 pt; the chip re-centres on it and Video Call moves to its trailing edge [M 33] |
| Narrow window (760 × 480) | opening Details collapses the sidebar (Show Sidebar appears) so the transcript keeps 400 pt |
| Wide window (1680 × 1050) | bubbles stop at their maximum width; extra width is margin |

Keyboard: ⌃⌘S toggles the sidebar (View > Show Sidebar), ⌥⌘I Details, ⌘0
brings the main window forward. VoiceOver: toolbar items labelled "Filter",
"New Message", the conversation name with "Show details" as hint, "Video
Call". Motion: the inspector opens with the system's own animation; the
sidebar snap uses `standard`.

Checks: `mainWindowChromeMatchesMessages` (style mask, title visibility,
toolbar style, separator, item identifiers in order, centred item);
`toolbarGeometryMatchesReference` (M1 to M8); `splitItemsAreSidebarContentInspector`;
`detailsPanelResizesTheTranscript`; `sidebarSnapsToNarrowBelow220`; renders at
the three window sizes in light and dark.

### 3.4 Conversation list

References: 08, 09, 41b, 42, 44, 50b.

Layout: the search field accessory [S6], then the table: the pinned grid row
[C2], conversation rows [C4], then the Low Priority group row (collapsed by
default, state kept in `ui.sqlite`, `tags.md`), then the footer accessory
[C19].

- View-based `NSTableView`, `style = .sourceList`, `rowSizeStyle = .custom`,
  `usesAutomaticRowHeights = false`, `selectionHighlightStyle = .regular`,
  background clear. Row heights vary by kind (pinned grid 130 pt plus 113 pt
  per further line, conversation rows 86 or 52 pt, group rows 28 pt), so
  `tableView(_:heightOfRow:)` returns a value from a height cache keyed by row
  kind and pin count. The cache changes only when pins change, the density
  setting changes or a group row is toggled, and each change is applied with
  `noteHeightOfRows(withIndexesChanged:)` for those rows only. `heightOfRow`
  stays a constant-time lookup (ES 1.8.4, CR-W14-2).
- ES's frozen reorders under keyboard and VoiceOver focus stay exactly as
  specified (ES 1.8.4, R1-P16, R2-PERFORMANCE-14).
- Context menu, Messages order then Matrix: Pin or Unpin, Mark as Unread or
  Mark as Read, Hide Alerts or Show Alerts; separator; Copy Link to
  Conversation; separator; Leave Conversation….
- Swipe actions (`tableView(_:rowActionsForRow:edge:)`): leading edge Mark as
  Unread (`message.badge.filled.fill`, `systemBlue`); trailing edge Hide
  Alerts (`bell.slash.fill`, `systemIndigo`) and Leave (destructive style).
- Server notices are ordinary rows named after the server, with a
  `checkmark.seal.fill` badge on the avatar, pinned while unread.
- Large public rooms arrive with Hide Alerts on when they have more than
  `RoomListRules.quietMemberThreshold` members (500, tunable), so their
  unread state is the hollow dot.
- A scoped list (a space, Unread, People) hides the pinned grid [M 41b]; a
  space scope starts with a centred `scopeCaption` row naming the space and
  the first line of its topic [M 44 for the look].

States:

| State | Shows |
|-------|-------|
| Loading (first sync) | eight skeleton rows; rows fill in as each segment commits (ES R2-PERFORMANCE-09) |
| Empty account | [C21] symbol empty state "No Conversations" with New Message and Browse Public Rooms buttons, in the list area |
| Empty filter | "No Unread Conversations", "No Conversations in Climbing Club", as a [C21] symbol empty state |
| Offline | rows unchanged; footer line |
| Degraded room | last good summary plus the triangle (ES C88) |
| Not delivered | the failed preview variant [C4], in every scope |
| Unencrypted, unverified | nothing in the list (principle 4) |

Keyboard: ↑ ↓ move, Return opens and keeps focus in the list (ES 1.8.7),
type-select by name, ⌘1 to ⌘9 pins, ⌥⌘1 first unpinned, ⌃Tab and ⌃⇧Tab next
and previous conversation, ⇧⌘U Mark as Read or Unread, ⌥⌘M Hide Alerts.
VoiceOver: [C4] labels; the pinned grid is a list named "Pinned"; swipe
actions are custom actions. Motion: inserts and moves animate with `standard`
(fade under Reduce Motion), and never while frozen.

Checks: `conversationRowGeometryMatchesReference` (M10 to M19, all variants);
`heightOfRowIsACacheLookup` (a counting delegate shows no layout work in
`heightOfRow`); label format; menu and swipe equivalence; reorder freeze tests
of ES pass unchanged; skeleton render; empty-filter render.

### 3.5 Filter menu and spaces

References: 41a, 41b.

```
 (≡)  ← the toolbar circle never changes with the scope [M 41b]

 ┌─────────────────────────────────────────┐
 │ (◉) Omar Abdulla                     ✓  │  accounts, only with two or more
 │     @omar:example.org                   │  (NSMenuItem.subtitle)
 │ (◉) Omar (Work)                         │
 │─────────────────────────────────────────│
 │ ✓ 💬 Messages                           │  bubble.left.and.bubble.right
 │   (◉) Fabric Team                       │  spaces, with their avatars
 │   (◉) Climbing Club •                   │  unread dot composited on the avatar
 │   More Spaces                        ›  │  past nine
 │─────────────────────────────────────────│
 │ Filter By                               │  NSMenuItem.sectionHeader(title:)
 │   ◌ Unread                              │  message.badge
 │   ◌ People                              │  person.2
 └─────────────────────────────────────────┘
```

- Shape [M 41a]: a checkmark column, scope items with images, a separator,
  the "Filter By" section header with its filters, no key equivalents shown in
  the menu. Images visible for the whole menu (`preferredImageVisibility =
  .visible`).
- Scopes (one at a time): Messages (every conversation of the account), then
  the account's top-level spaces in the user's order (`spaces.md`). Filters
  (independent, combinable with a scope): Unread and People (direct
  conversations), the two indexed queries of ES 1.8.4 that Messages' shape
  holds.
- Keys, in the View menu [S29]: Messages ⌃⌘1, the first five spaces ⌃⌘2 to
  ⌃⌘6, Unread ⌃⌘7, People ⌃⌘8.
- The toolbar circle shows no scope name and no change of shape [M 41b]; the
  list shows the scope instead: the pinned grid hides and a space scope starts
  with its caption row [S4].
- Subspaces are group rows with disclosure; deeper levels flatten into the
  nearest shown ancestor (HIG sidebars: two levels). A section ends with "4
  more conversations to join" in `scopeCaption` type with
  `statusInteractive` colour, opening the space browser [S16].
- The Filter item gets `badge = .indicator` when a mention of you waits in a
  conversation outside the current scope or account.

States: loading (the spaces part shows "Loading Spaces…" disabled until the
hierarchy query returns); no spaces (no space items at all); 200 spaces (nine
in the menu, the rest in More Spaces, which opens a sheet with a searchable
list). Keyboard: the shortcuts above from anywhere; the menu opens with Space
on the focused toolbar item. VoiceOver: "Filter, menu button"; space items
read "Climbing Club, unread"; the current scope is announced when it changes.

Checks: `filterMenuFollowsMessagesShape` (scopes with images, a "Filter By"
section header, no key equivalents displayed); shortcuts unique;
`twoHundredSpacesKeepTheMenuShort`; `filterButtonNeverShowsTheScope`; the
mention indicator appears for an out-of-scope mention.

### 3.6 Search

References: 38, 39, 40.

- `NSSearchField` (`borderShape = .capsule`, `controlSize = .large`) in a
  top-aligned `NSSplitViewItemAccessoryViewController` of the sidebar,
  `preferredScrollEdgeEffectStyle = .automatic`, inset 8 pt [M 09].
  Placeholder "Search", or "Search omar@work.example" with several accounts.
- ⌘F focuses it from anywhere; the field becomes first responder inside the
  shortcut handler (ES guarantee, DESKTOP-05). Edit > Find > Find in
  Conversation (⌥⌘F) focuses it with the open conversation as the scope: the
  placeholder reads "Search in Design Review" and results stay in that
  conversation (ES 1.8.8 "Find in Room").
- Focused and empty: suggestions replace the list [M 38]: a row of up to four
  recent conversations as 52 pt avatars with their names under them in
  `pinnedName` type, then a "Photos" section of recent shared images as square
  thumbnails (two columns, 16 pt corners) with the sender's 28 pt avatar at the
  top trailing corner, its header in `searchSection` type with "Show More"
  trailing. Fabric has no link collection, so there is no Links section
  (section 1.4).
- With text: results replace the list, grouped under `searchSection` headers
  with "Show More" where a group is cut:
  - Conversations: name matches from DC's local index, per keystroke within
    one frame (this replaces the quick switcher), as 52 pt rows with the
    avatar and the name.
  - Messages [M 39]: each result is the conversation's name in `searchMeta`
    type with its time trailing, then the message as a mini bubble in its
    normal colours (sent trailing, received leading with the sender's 28 pt
    avatar in groups), at most four lines, 13 pt text with the matched words in
    semibold and the rest at 80 percent opacity, and a `chevron.right` in
    `tertiaryLabelColor` at the row's trailing edge. Newest first.
  - Photos and Documents from the gallery query (ES 5.1), as in suggestions.
- A query that parses as `#room:server` or `@user:server` offers "Open
  #room:server" or "Message @user:server" as the first row.
- One coverage note at the end of the results, `scopeCaption` type:
  "Encrypted conversations are searched on this Mac only." and "3
  conversations still indexing…".
- Opening a message result opens the transcript at the event and flashes the
  bubble with `searchFlash` for 1 s.

States: no results (`ContentUnavailableView.search(text:)`: "No Results",
"Check the spelling or try a new search." [M 40], then the coverage note);
offline (local results only, the note adds "Server results appear when you're
back online."); indexing (the note's second line); error (a row "Search isn't
available right now." with Try Again). VoiceOver: results are a list with
group headings; the result count is announced after typing stops for 1 s.
Escape clears the field and restores the list.

Checks: `twentyFastKeysAfterCommandFAllReachSidebarSearch` (replaces ES's
quick-switcher test); filter under one frame for 5,000 rooms (SEARCH-06/07);
`searchHasNoFilterChips`; render of suggestions, results, no results and
scoped search.

### 3.7 Title chip and conversation header

References: 09, 18, 33, 50a.

The chip is [C16]; the header and intro are [C23]. Person conversations show
the person's display name, a verified person's seal, no topic. Rooms without
a name use DC's member-based name ("Alice, Bob and 3 others"). Two members with
the same display name show the server part of the user ID in secondary text in
the member list and in sender names [D22].

States: no avatar (monogram); name changes crossfade; while a conversation is
being joined the composer bar reads "Joining…" [C14]; an unencrypted room's
header reads "Not Encrypted". Checks: chip geometry per P1's outcome; render
with long names (the chip's name is one line, truncated at the tail at 260 pt);
header render encrypted and not.

### 3.8 Transcript

References: 09, 10a, 10b, 14, 19a, 20, 23c, 24d, 26a, 27b, 29b, 30b, 50a.

#### 3.8.1 Layout and runs

- Content layer on `transcriptBackground`, under the toolbar's soft edge and
  above the composer accessory. ES's `NSTableView` stays, with one row per
  item; bubble rows become [C5] layouts measured off the main thread.
- At the top of history: the conversation header [C23], then the first date
  line.
- Runs: consecutive messages from one sender within 60 s of each other. A run
  breaks on a sender change, a date line, a system event, a rich reply with a
  quote, a thread root, a photo stack, or a pause of 60 s or more (then each
  message keeps its own tail and runs sit `runGap` apart [M 24a]). In groups
  the sender name sits above the first bubble of a run and the avatar beside
  the last [D30].
- Read marker (`read_markers.md`): when the conversation opens with unread
  messages above the live edge, a centred "Unread Messages" line in
  `timeLine` type and `unread` colour sits before the first unread message,
  once.
- Gap rows: a centred "Load Earlier Messages" in `statusInteractive` with a
  small spinner while loading, "Offline" in secondary while gated.
- "N New Messages" capsule and Go Up and "@" buttons [C15].

#### 3.8.2 Large group and public rooms

- Same bubbles at every size. Names appear once per run, never coloured.
- Joins, leaves, name and avatar changes are hidden in rooms above
  `TranscriptRules.churnMemberThreshold` (50) and collapsed into one [C11]
  line per run below it. Details > Show Joins and Leaves overrides.
- Mentions of you are bold [C6]; the "@" floating button finds them.

#### 3.8.3 Edits, removals and decryption states

| Item | Look |
|------|------|
| Edited | [C26]: "Edited" in the status (newest own) or under the bubble (other messages, any sender) in `statusLine` type; click expands the history |
| Edit not decrypted | "Edited · Waiting for the edit" in secondary until it decrypts |
| Removed | [C11] event line "You unsent a message", "Alice unsent a message" or "Bob removed a message"; no bubble [M 20] |
| Awaiting decryption | received bubble, `lock.circle.dotted` at 12 pt and "Waiting for this message…" in italic secondary; height reserved so nothing jumps when it decrypts |
| Undecryptable | the same bubble with `lock.slash` and the short reason from EI's `UndecryptableReason`; click opens the "Why?" popover [C22] with the full sentence and the one fix (Restore from Recovery Key…, Verify This Mac…) |
| Unsupported | received bubble, "This message can't be shown in Fabric." in secondary; View Source in the context menu (developer setting) |
| Authenticity warning | `exclamationmark.shield` at 12 pt in secondary (red only for `otherUsersDevice`) outside the bubble on the side away from the sender; click opens a popover with one sentence and the fix [S14] |

#### 3.8.4 Reactions

[C9]. ⌘T and the context-menu palette add; Tapback Details… and a click on a
cluster show who reacted.

#### 3.8.5 Actions on a message

- Context menu in Messages' order and grouping [M 12], with Fabric's actions
  (ES 1.8.5) and no Messages-only items:
  1. the two palette rows [C9]; Tapback Details… (when there are reactions);
     Reply…; Reply in Thread…;
  2. separator; Edit (own messages);
  3. separator; Copy; Copy Link; Forward…; Pin or Unpin;
  4. separator; Share…;
  5. separator; Undo Send… (own messages: the redaction, after the alert
     "Unsend this message for everyone?"); Remove… (moderators, on other
     people's messages); Report… (other people's messages); End Poll… (the
     poll's creator); Poll Details (polls).
  6. View Source (developer setting), last.
  The first group and Share… show their images [M 12]. Matrix has no
  delete-on-this-Mac-only, so there is no Delete item. Labels in title case.
- Two-finger swipe right on a bubble starts Reply….
- Selection: click selects a message (`bubbleSelected`); Space opens selected
  media in Quick Look; Delete on a selected own message is Undo Send….
- Keyboard: ⌘R Reply…, ⇧⌘R Reply in Thread…, ⌘T Tapback, ⌘E Edit Last Message
  [D16], Up in an empty composer edits too (ES), ⌘↓ latest, ⇧PageUp first
  unread.

States of the whole transcript:

| State | Shows |
|-------|-------|
| Loading a cold room | nothing for 150 ms, then skeleton bubbles; never a spinner |
| Empty conversation | the room intro [C23] alone, and the composer |
| Offline | cached history; gap rows say "Offline"; sends queue [S12] |
| Encrypted | the header's "Encrypted" line only |
| Unencrypted | the header's "Not Encrypted" line, green own bubbles [D3], placeholder [D4] |
| Unverified sender | nothing (Apple shows nothing for unverified contacts) |
| Identity changed | the [C20] card at the point of change [S14] |
| Not delivered | [S12] |
| Editing | [C26] |
| Increase Contrast | HC bubble stops and edges, HC reply lines |
| Text at 20 and 26 pt | everything in section 2.3 marked × s scales; the maximum width rule holds; avatars stay 28 |

VoiceOver: one element per message, role group, label in ES order: sender
("You" for own), time, body, "edited", reactions summary, thread summary,
state ("Not Delivered", "Read by 3 people"); links are child elements; custom
actions Reply, Tapback, Reply in Thread, Edit and Undo Send (own), Remove
(moderators), Copy, Copy Link, Forward, Pin, Share, View Source; rotors
Messages, Unread Messages, Mentions, Links, Days. New incoming messages
announced per ES 1.8.9 (at most once per 5 s).

Motion: send (`bubbleSpring` rise from the composer while the field clears),
receive (`bubbleSpring` scale from 0.9 and fade), status crossfade (`quick`),
reaction pop (`tapbackSpring`), and nothing at all for history loading
(anchored updates, ES C93).

Checks: bubble geometry in the corpus renders against section 2.12 (M24 to
M35); `sentBubbleFillFollowsScrollPosition`; `messageMenuFollowsMessagesOrder`
(groups and order of the list above, no Messages-only items); ES-B2, ES-B3,
ES-B4, ES-B6, ES-B8, ES-B11, ES-B13, ES-B14 within budget; anchored updates
(C93) and focus survival (R1-P16) tests unchanged; accessibility audit with
the new labels; Reduce Motion animation-key test.

### 3.9 Replies and threads

References: 09, 16, 17, 19b.

- Composing: [C27] (D10). Reply… shows the original alone over the dimmed,
  blurred transcript with the composer reading "Reply" [M 16]; sending makes
  an `m.in_reply_to` rich reply, closes the overlay and scrolls to the new
  reply. Reply in Thread… shows the thread [M 17]; sending makes an `m.thread`
  reply and the overlay stays open.
- In the transcript: rich replies show the connector and, when the original is
  not just above, the quote [C10]. Thread roots show "N Replies"; thread
  replies stay out of the main transcript.
- Details > Threads lists the room's threads, most recently active first,
  each row: the root sender's 28 pt avatar, the first line of the root, "5
  replies · 2 hours ago", and an unread dot (`threads_list.yaml`).

States: loading (skeleton bubbles in the overlay); empty thread (root only);
offline (cached replies, the composer queues); root removed (the [C11] line
as the root). Keyboard, VoiceOver and motion: [C27].

Checks: open and close paths for each entry point; rich reply closes and
thread reply keeps the overlay; full-width layout; focus return; Reduce
Transparency render; `threadNotificationOpensTheOverlay`.

### 3.10 Receipts and typing

References: 06, 09 (Delivered). Read and typing are not captured [R].

Receipts: [C8] status line under the newest own message only [D11]; the
readers popover [C22] lists each reader with avatar and time, then "Delivered
to the conversation, not yet read by 9 others". Other people's receipts are not
drawn; the newest message's accessibility label carries "read by 3 people".
Typing: [C12]. Sending receipts and typing follow Settings > General > "Send
read receipts" and the per-conversation switch in Details [D17].

Checks: `receiptChangesDoNotRelayoutRows`; popover content; typing announce
limit.

### 3.11 Composer

References: 04, 09, 16, 17, 21, 22, 23a, 24a, 24c, 25, 27a, 29a, 30a, 49a.

[C13] and [C14]. Autocomplete for `@`, `#`, `:` and `/` keeps ES's popup
rules (never key, at most 50 results) and takes the look of the New Message
suggestions [M 02]: a menu-style panel (`NSVisualEffectView`, `material =
.menu`, system corner radius) with rows of 28 pt: a 20 pt avatar, the name and
the ID in secondary, the selected row on a rounded `controlAccentColor` fill
with white text. Image-pack emoji show their images in `:` results.

States:

| State | Shows |
|-------|-------|
| Normal, encrypted | placeholder "Message" |
| Unencrypted | placeholder "Unencrypted Message" |
| Reply overlay | placeholder "Reply" [M 17] |
| Editing a message | the composer stays visible and disabled; the edit field is in the transcript [C26] |
| Draft attachments | previews inside the grown field [M 25, 27a] |
| Draft link preview | the card with a remove button inside the field [M 30a] |
| Poll editor | [C24] |
| Submission failed before leaving (disk full) | notice line above the capsule, text restored (ES rule 9) |
| No permission, invite, preview, upgraded, left, paused by trust policy | [C14] |
| Offline | normal; messages queue |

Keyboard: Return sends, ⌥Return and ⇧Return insert a line break, Escape
cancels the reply overlay, Up in an empty field edits the last own message in
place, ⌘B ⌘I ⌘U ⇧⌘X format, ⌘K Add Link [D15], ⌃⌘Space emoji. VoiceOver:
the field is labelled with the placeholder text ("Message, text field"); plus
is "Add", emoji is "Emoji". Motion: growth animates height with `quick`.

Checks: ES 1.8.6 rule tests unchanged; ES-B5, ES-B6; heights per line count
and per draft count; `addMenuHasExactlyFabricItems` (Photos…, Stickers,
Files…, Location, Poll; nothing else); render of every state.

### 3.12 Sending states and Not Delivered

References: 06 (Delivered). The failure states are not captured [R]; the
owner is asked for them (section 5.7).

| `OutgoingPhase` | Bubble | Status line | Other |
|-----------------|--------|-------------|-------|
| `queued`, `sending` | normal for 2 s, then `bubblePending` | after 2 s "Sending…" | |
| `waiting(Prerequisite)` | `bubblePending` after 2 s | "Waiting for network", "Joining…", "Waiting for encryption keys", "Waiting for the keychain" | never red |
| `uploading(done, total)` | normal | "Sending…" | 3 pt progress bar inside the media |
| `sent` | normal | "Delivered" (accepted by your server) [M 06, 09] | |
| `blocked(.contentTooLarge / .fileTooLarge)` | normal | "Not Sent · Too Large" in `failure` | red icon; menu: Send as File (text), Delete Message, Copy |
| `blocked(.trustPolicy)` | normal | "Not Sent · Alice has a new device" | red icon; menu: Review Devices…, Send Anyway, Delete Message; composer bar [C14] |
| `failed(.rejected(code))` | normal | "Not Delivered" | red icon; menu header is the sentence from the RoomAdminCopy-style table; Try Again, Delete Message, Copy |
| `failed(.encryptionUnsupported)` | normal | "Not Sent · Encryption not supported" | no Try Again |
| `failed(.notJoined / .targetGone)` | normal | "Not Sent · You left this conversation" | |
| `failed(.attachmentUnreadable / .localFault)` | normal | "Not Delivered" | Try Again, Delete Message |

"Delete Message" here removes a message that never left (the local echo), so
it is not a local delete of a sent message. The menu behind the red icon is an
`NSMenu` whose first item is the full reason, disabled. A failure the user is
not looking at shows in the row preview [C4], in the `responseNotSent`
notification (PN) and in the Dock menu. Federation failures never produce Not
Delivered (MAP §12).

Checks: render of every row of this table from the corpus (fault proxy for
rejections, trust policy for blocked, a too-large file); red appears only on
blocked and failed (`ColourAudit`).

### 3.13 Details panel

References: 33, 34a, 34b, 50b.

[C17]. Info tab per kind, top to bottom:

| Kind | Info tab |
|------|----------|
| Group | member grid (up to eight members, recent speakers and admins first, then Add; a 12-member room shows eight and Show All) [M 50b]; box: Show All 24 People (disclosure, only past eight members); box: Hide Alerts (switch), Notify for Every Message (switch, only where the room's default is mentions-only, `push.md`), Send Read Receipts (switch, the per-room override); box: Encryption (`lock.fill` "Encrypted" or `lock.open` "Not Encrypted", disclosure to the encryption pane), Threads (count, unread dot, disclosure), Pinned Messages (count, disclosure); box: Show Joins and Leaves (switch); box: Change Name and Photo… (if allowed), Room Settings… (admins and moderators); box: Report Conversation…; box: Leave this Conversation (red) |
| Person | header with the user ID, presence and seal; box: Hide Alerts, Send Read Receipts; box: Verify Alice… (or "Verified" with the seal), Shared Conversations (`mutual_rooms.md`, disclosure); box: Block Alice… (`ignore_users.md`), Report…; box: Leave this Conversation (red) |
| Space | header with address and member count; box: Browse Conversations (disclosure to [S16]), Invite People…; box: Space Settings… (admins); box: Leave Space… (red) |

- Show All opens the full member list inside the panel with a back button:
  joined then invited, rows of `memberRow` (28 pt avatar, name, verification
  seal, presence in secondary, role as trailing text: Admin, Moderator, Bot),
  ES's AppKit member table for thousands of rows, "Loading all members…" under
  the count while partial (STARTUP-09). Member context menu: Message, Verify…,
  Mention, Copy User ID, and for moderators Remove From Conversation… and
  Ban….
- Photos tab [M 34a]: a three-column grid of square thumbnails with 2 pt gaps,
  edge to edge inside the column, from the gallery query (ES 5.1); a bottom
  glass bar holds a `line.3.horizontal.decrease` glass circle at its leading
  end (Photos, Videos, All) and "16 Photos" centred in `searchMeta` type.
  Double-click opens Quick Look over the gallery's items.
- Documents tab [M 34b]: a three-column grid of 50 pt document thumbnails
  (`QLThumbnailGenerator`) with the name (two lines) and date in 11 pt under
  each, and the same bottom bar.
- Hide Alerts maps to push rules as MAP §13 says.

States: loading (header from the summary at once, boxes skeleton); partial
members; offline (actions that need the server show disabled with the footer
line explaining); error (a box row "Couldn't load members." with Try Again);
a person whose server does not answer (a secondary line "Their server isn't
responding" under the user ID; Verify disabled with the reason). Keyboard: Tab
through the panel; Escape closes it; ⌥⌘I toggles. VoiceOver: the panel is a
group named "Details"; the grid is a list. Motion: the system inspector
animation; tab switch crossfades.

Checks: renders per kind and tab against M53 to M59; `memberGridComesBeforeTheSwitches`;
5,000-member list scroll within ES-B4's frame budget; partial label test;
accessibility audit.

### 3.14 Encryption, verification and devices

References: 09 (the header's lock line). Verification is not in any capture;
its look follows Apple's account-approval sheets (LANG §12.5) [R].

The rule table of MAP §14.1 is binding. Visuals:

- Encrypted conversations show only the header line "Encrypted" [C23]; rooms
  without end-to-end encryption show "Not Encrypted" there, green own
  bubbles [D3] and the placeholder of [D4].
- Verified person: `checkmark.seal.fill` in `controlAccentColor` after the
  name in the chip, Details and member list; never in bubbles.
- Identity change: a [C20] card in the transcript at the point of change,
  `exclamationmark.triangle.fill` multicolour, title "Alice's identity
  changed", body "This can happen if she reset her account or signed in on a
  new device. Verify her again to be sure.", buttons Not Now and Verify
  Alice…. Own identity changes are a tier-3 card [S20].
- Verification sheet (window-modal, 480 pt wide, SwiftUI grouped form): avatar
  64, title "Verify Alice" in 17 semibold, one sentence in body secondary, then
  the step's content; buttons at the bottom, the cancelling action leading and
  the default trailing (`.keyboardShortcut(.defaultAction)`, prominent glass).
  Steps: waiting ("Waiting for Alice to accept…" and a small spinner, Cancel);
  choose ("Compare Emoji", "Scan QR Code", "Show QR Code" as large rows); emoji
  (seven emoji at 40 pt in one row with their names under in `sasEmojiName`,
  They Don't Match and They Match); QR (a 200 pt code from
  `CIFilter.qrCodeGenerator()`, or the camera view); done
  (`checkmark.seal.fill` at 48 pt, "Alice is verified", Done); failed (the
  typed reason, Try Again).
- An incoming request appears as a [C20] card in the conversation ("Alice
  wants to verify. Verify…") and as a notification; never as an unsolicited
  sheet.
- Verify This Mac: a sheet with two large choice rows, "Use Another Device"
  and "Use Recovery Key", and a quiet "Reset Identity…" link leading to the
  destructive consent [S30].
- Recovery key: a grouped box holding the key in `recoveryKey` type in groups
  of four, Copy and Save to File… buttons, then a confirmation field asking
  for the last group.
- Devices (Settings > Accounts > account > Devices): rows of 44 pt with the
  device glyph (`laptopcomputer`, `desktopcomputer`, `iphone`) hierarchical,
  name, "This Mac" or "Last seen 2 days ago" in secondary, the seal trailing;
  selecting shows Rename… and Sign Out….

States: unverified (nothing shown anywhere for others); this Mac unverified
(first-run step, a Settings badge on Privacy & Security, one dismissible
footer line [C19]); verification failed or cancelled by the other side (the
failed step); the other person's server unreachable (Verify disabled with
the sentence). VoiceOver: the emoji step reads "Dog, Key, Guitar, Rocket,
Cactus, Pizza, Anchor"; focus starts on They Match. Motion: steps crossfade.

Checks: render of every `VerificationStep`;
`everySecurityActionReachesTypedTerminalUnderInjectedFailures` (UI part)
unchanged; card render; header line render.

### 3.15 Invites, previews and knocks

No capture (Messages has no invitations) [R].

- Invites are rows in the list with the unread dot and the preview "Sam
  invited you" (DC 9.2). Invites from ignored users or blocked by
  `m.invite_permission_config` never appear (DC hides them).
- Selecting an invite: the room intro [C23] with "Sam Taylor invited you";
  for a world-readable room, the peeked history dimmed to 60 percent and
  read-only (`room_previews.md`); the composer replaced by the invite bar
  [C14]. Avatars and topics show as the server sends them; Fabric adds no
  screening that its documents do not define.
- Previews from links or the directory: the same with Join only. Knock rooms:
  "Ask to Join" with an optional message field; pending "Request sent".

States: loading preview (intro skeleton); preview failed (the [S21] wording
with Try Again); invite withdrawn ("This invitation was withdrawn." caption,
Remove). Checks: renders of an invite, a world-readable preview, a knock.

Room preview pane (W14.10 builds it over `RoomPreviewModel` in W14.3's
content-pane slot, from W14.5's room intro and preview rule [C23], its
transcript rows, and W14.7's bar [C14]; CR-W14-19). The pane owns how it
opens and closes, the peek, and its keyboard and VoiceOver. What the bar
offers is [C14]'s join conditions and rows alone: Join, Ask to Join and the
request field, Request sent with Cancel Request, Ask Again after a refused
request, and each caption, decided by the join rule, the allowed rooms, the
room's version against the server's `m.room_versions`, the spec version the
server advertises for that rule, and the account's access. The intro, the
summary request and its fallbacks are [C23]'s. This section repeats
neither, so the pane, the directory rows and the space browser rows [S16]
cannot drift from them.

- It opens from Browse Public Rooms' View [S16], from a matrix.to or
  `matrix:` room link and an alias link (`RoomLinks`), and from the
  directory's "Have an address?" field. A room the account has joined opens as
  the conversation instead. While the preview shows, no sidebar row is
  selected and the title chip names the room; Escape, Back or choosing a
  conversation closes it.
- The intro is [C23]'s preview: the summary when [C23]'s gate allows it (the
  server advertises v1.15 or lists `im.nheko.summary`), otherwise the
  directory row that opened the pane or the peek's `initialSync` state. The
  summary is read only for a full account: `getRoomSummary` is not on
  `guest_access.md`'s list of endpoints a guest may call, so a guest's pane
  always takes [C23]'s fallback, and its bar reads the facts the fallback
  gives (guest access from the directory chunk's `guest_can_join` or the
  peeked `m.room.guest_access`).
- Peek (`room_previews.md`): in a room whose history visibility is
  `world_readable`, the transcript under the intro shows the recent messages
  of `initialSync`, dimmed to 60 percent and read-only (no message menu, no
  tapbacks, no hover). While the preview is open it keeps following the room
  through `GET /events` with the previous response's `end`: new messages
  appear at the bottom with no unread marks, no receipts and no
  notifications. Closing the preview stops following; no peek request leaves
  after the close. A room that is not world-readable, or a server that answers
  `initialSync` with `M_UNRECOGNIZED`, 404, 405 or `M_FORBIDDEN`, shows the
  intro alone with "Join to see messages." in 11 pt secondary under it. MAP
  §21's "Messages from this room aren't available right now" with Try Again
  stays for a server that does not answer.
- The facts the pane hands [C14]: the room version from the summary's
  `room_version`, or else from the `m.room.create` event of the peek's
  state; the allowed rooms from the summary's `allowed_room_ids`, or else
  from the peeked `m.room.join_rules` `allow` list. When neither source gives
  one (a server before v1.15, a guest, a room that is not world-readable),
  the fact is unknown and [C14] treats it as its join conditions say.

Version features (this rule serves 3.15 to 3.18 wherever a room version
unlocks something): a room version offers knocking, restricted joins,
`knock_restricted` or additional creators only when it is a version that
v1.19 defines and the feature matrix of `rooms/_index.md` marks it with that
feature (knocking 7 to 12, restricted 8 to 12, `knock_restricted` 10 to 12,
additional creators 12). Room versions are opaque strings: a version the
spec does not define, such as `org.example.foo` listed by `m.room_versions`,
unlocks none of them whatever its name, and no version is compared to
another by its digits. "Version 12 or later" and "version 7 or later" in
these sections mean exactly this. A join rule also needs the spec version
that added it to be advertised by the account's server (`knock` v1.1,
`restricted` v1.2, `knock_restricted` v1.3, the added-in tags of the
client-server `_index.md`), the same versions [C14] reads before offering to
join by it, so Fabric never creates or sets a rule its own server's users
could not join by.

Guest accounts (ES 1.4.7; this rule serves 3.15 to 3.18, and W14.15's sweep
applies it). An action a guest cannot take is handled by where it sits. A
control that every account sees as part of a fixed layout (a button in a
sheet, such as Choose Photo… in the photo sheet, or the + under a pack's
image table) stays, and for a guest opens ES 1.4.7's explanation sheet with
that action's sentence, Create Account… and Not Now; in the bar, [C14]'s
guest row takes its place. A row, section, menu item or pop-up item that
exists only to offer the action (Upgrade Room…, Edit Addresses…, the
directory switch, the Networks section, Find on Another Network…) is left
out, as ES 1.4.7 leaves out context-menu items. Each gate below says which
of the two it is.

Gates (owner decision 15): the peek appears only for `world_readable`
history on a server that answers `initialSync`; the summary is read as
[C23] gates it, and only for a full account. Everything on the bar follows
[C14].

Keyboard: the bar's keys are [C14]'s; Escape closes the preview when the bar
has no request field open. VoiceOver: the dimmed transcript is a group named
"Preview of Climbing Club"; its messages read as usual and offer no actions.

Checks (W14.10): `viewWorldReadableRoomPeeksWithoutJoining` (production
composition: View builds `RoomPreviewModel` from `DirectoryReaderPreviews`,
the recent events show and the account's membership stays absent);
`worldReadablePreviewShowsDimmedLivePeek` (nio posts while the preview is
open and the message appears with no unread mark); `closingPreviewStopsFollowing`;
`previewOfARoomThatIsNotWorldReadableShowsNoPeek`;
`previewFromLinkOffersJoinOnly` (a public room whose history is not
world-readable, opened from a matrix.to link: Join alone, no peek);
`previewPaneShowsTheC14BarForItsFacts` (production window over tuwunel,
through the pane rather than a selected room: a version 7 `knock` room
offers Ask to Join and the request sends `POST /knock`; a version 10
`knock_restricted` room offers Join alone to a member of its allowed space;
a fault proxy whose `/capabilities` lists `m.room_versions` without 10 gives
[C14]'s room-version caption and no button; the pane's bar equals the bar
[C14]'s `replacementBarPerSituation` expects for the same facts; W14.7's
`askToJoinOfferedOnlyWhereKnockingWorks`, `refusedKnockShowsNotAcceptedAndAskAgain`
and `joinOfferedOnlyWhereRestrictedJoinWorks` check the rows themselves);
`previewPaneHandsC14ThePeekedVersion` (the proxy advertises v1.14 and the
room is world-readable: the version comes from the peeked `m.room.create`);
`guestPreviewRequestsNoRoomSummary` (a guest account on a server that
advertises v1.15: the pane opens from a link, no `/room_summary` request
leaves, and the bar shows [C14]'s row for the fallback's facts); renders of
a preview, a peek and a guest's preview (the bar's rows are W14.7's
renders).

### 3.16 Public rooms and space browser

No Messages counterpart; App Store's search list (MAP §16) [R].

- Sheet 560 × 600 (SwiftUI): title "Browse Public Rooms"; a search field and
  a server pop-up ("on example.org", recent servers, Other…); a list of rows:
  40 pt avatar, name in 13 semibold, topic in one line of 12 secondary, member
  count in 11 secondary, trailing Join or View button (View for
  world-readable rooms, opening the preview and closing the sheet); "Load More"
  at the end; an address field "Have an address?" with Open at the bottom;
  Done as the default button.
- Space browser: the same list grouped by subspace with a Join per row and
  Join All in the footer; per-row states Joined (`checkmark`), Queued ("Will
  join shortly"), Failed (reason in `failure` only when the join was refused,
  otherwise secondary).

States: loading (skeleton rows); empty ("No Public Rooms on example.org");
remote server unreachable ("matrix.org isn't responding." with Try Again);
offline ("Browsing public rooms needs a connection." with the list disabled).
Checks: renders; federation wording.

Additions (W14.10, CR-W14-19):

- Join rule per row (the headless `DirectoryJoinAction`): a row offers what
  [C14]'s join conditions give the preview bar for the same room, account
  and server, in [C14]'s words, so a room never offers one thing in its row
  and another in its preview. The row shows one of: Join (View beside it
  for world-readable rooms, as before); Ask to Join, which opens a popover
  anchored to the button holding [C14]'s request field ("Add a message
  (optional)") and Send Request; Ask Again after a refused request; or
  [C14]'s caption for the room ("You need an invitation to join this
  conversation", "Join Fabric Team to join this conversation", "example.org
  can't join this conversation", "You're banned from this conversation",
  "Your request to join wasn't accepted", "Guest accounts can't ask to join"
  with Create Account…) as a third line in 11 pt secondary under the topic,
  in place of the button. A pending request reads "Request sent" there, with
  Cancel Request as a small push button. A refused request shows [C14]'s
  outcome, the [S21] wording under the row with Try Again. The account's own
  membership (a pending knock, a ban, a refused knock) comes from Fabric's
  store, as for the bar.
- The facts for a directory row: the chunk's `join_rule`; a chunk without
  one (a server before v1.1, where the field begins, or the field omitted)
  is `public`, because `public_rooms_chunk.yaml` says such a room "is
  assumed to be `public`". The chunk carries no room version and no allowed
  rooms, so for `knock`, `restricted` and `knock_restricted` rows only
  (they are few) Fabric reads the room summary as each row comes into view,
  under [C23]'s gate (the server advertises v1.15 or lists
  `im.nheko.summary`) and only for a full account (3.15). While that read
  is out, the row shows the button the rule gives with unknown facts (Ask to
  Join for `knock` and `knock_restricted`, Join for `restricted`) disabled,
  a temporary state; when it answers, the row shows [C14]'s outcome for the
  summary's `room_version` and `allowed_room_ids`; when it fails, or when no
  summary is read, the facts stay unknown and the row shows [C14]'s outcome
  for unknown facts, enabled. A `public` row reads no summary, so its version
  is unknown and [C14] skips the room-version row for it.
- Space browser rows read the hierarchy chunk, which carries `join_rule`,
  and from v1.15 also `room_version` and `allowed_room_ids`
  (`space_hierarchy.yaml`), so no summary is read and every row, `public`
  ones included, gets [C14]'s room-version caption when its version is not
  among `m.room_versions`. The usual allowed room is the space being
  browsed, so a `restricted` or `knock_restricted` child offers its members
  Join. On a server before v1.15, whose chunk lacks those fields, the facts
  are unknown and the rows follow [C14] for unknown facts, as directory rows
  do. The per-row states gain "Request sent".
- Networks (`third_party_networks.md`): when browsing the account's own
  server, the server pop-up gains a second section, Networks: "Matrix" (the
  default), each protocol instance by its `desc` with its icon (for example
  "IRC – Libera.Chat"), and "All Networks" (`include_all_networks`). Choosing
  an instance lists that network's rooms (`third_party_instance_id`), and the
  pop-up reads "on example.org · IRC – Libera.Chat". With a network chosen, a
  "Find a Channel…" push button under the search field opens a small sheet
  with the protocol's `location_fields` as labelled text fields (labels and
  placeholders from `field_types`), Cancel and Find. Each field is checked
  against its `regexp`; a value that fails keeps the field's normal border
  and shows the help text "Doesn't match the network's format." under it in
  11 pt secondary with a leading `exclamationmark.triangle` in secondary,
  and Find stays disabled while any value fails (principle 5: red is not a
  validation colour). Results are rows of the bridged location (its alias,
  the protocol's icon, the field values in secondary) with Join, which joins
  the portal alias. No match reads "No channels found on IRC."; a bridge that
  does not answer reads "IRC isn't responding." with Try Again ([S21]
  wording).
- Space management (`spaces.md`, `m.space.child`): the space browser's footer
  gains "Add Conversations…" beside Join All, and each row's context menu
  gains "Remove from Space", for people whose power allows `m.space.child` in
  the space. Add Conversations… opens the sheet of [S17]'s Add with the token
  field filtered to the account's joined rooms and spaces, and per-row results
  after Add (Added `checkmark`, failed with the reason); each added room gets
  `m.space.child` with `via` set to the account's server, and `m.space.parent`
  too where the account may send it there. Remove from Space clears the
  child's content at once, with no confirmation, because it can be added back.
  W14.8's Space Info box with Browse Conversations and Invite People… gains
  "Add Conversations…" under the same gate, opening the same sheet.

Gates (owner decision 15): each row's button or caption is [C14]'s, which
reads the join rule, the advertised version that added it, the room version
against `m.room_versions`, the allowed rooms and the account's access. The
row's summary read happens only under [C23]'s gate and for a full account.
The Networks section appears only when `GET /thirdparty/protocols` lists at
least one protocol, only for the account's own server, and never for a guest
(`AccountAction.thirdPartyLookup`; a section that exists only for this, so
it is left out, 3.15). Find a Channel… appears only with a network chosen.
Add Conversations… and Remove from Space appear only where
`RoomCapabilities` allows `m.space.child` in the space.

Keyboard: the network items are in the pop-up's keyboard menu; Find a
Channel…'s fields are in the loop and Return finds. VoiceOver: a row's label
ends with its caption ("You need an invitation to join this conversation")
or "Request sent"; a disabled button waiting for the summary reads "Ask to
Join, dimmed".

Checks (W14.10): `directoryKnockRoomAsksToJoin` (production sheet over tuwunel
with fixture 14, Knock Club: the button reads Ask to Join and sending produces
`POST /knock`, never `/join`); `inviteOnlyDirectoryRowShowsNoJoin` ([C14]'s
needs-an-invitation caption, no button);
`directoryRowWithoutJoinRuleOffersJoin` (spec-minimum proxy profile);
`directoryRowMatchesItsPreviewBar` (for each [C14] row that a directory row
and a space browser row can reach, the row's button or caption has the same
title or text as the bar of the same room's preview for the same account
and server); `directoryKnockRowFollowsTheSummaryVersion` (v1.15 proxy: a
`knock` row whose summary gives version 6 shows the needs-an-invitation
caption, one whose summary gives version 7 offers Ask to Join, and no
summary is read for `public` rows); `directoryRowWaitsDisabledForItsSummary`
(the proxy holds the summary: the `knock` row's Ask to Join is drawn
disabled, then enabled once the summary answers; with the summary failing,
it becomes enabled on the fallback; renders of the waiting row);
`directoryKnockRowWithUnknownVersionFallsBack` (the proxy advertises v1.14
and no `im.nheko.summary`: no summary is read, the row shows [C14]'s outcome
for an unknown version, and a scripted 403 on `/knock` shows the [S21]
wording under the row); `directoryAndSpaceBrowserRowsShowTheRoomVersionCaption`
(a fault proxy whose `/capabilities` lists `m.room_versions` without 10: a
version 10 `knock_restricted` room's directory row, from its summary, and
its space browser row show "example.org can't join this conversation" with
no button, and neither `/join` nor `/knock` leaves);
`guestDirectoryRowsReadNoRoomSummary` (a guest account on a v1.15 server:
knock and restricted rows read no `/room_summary` and show [C14]'s rows for
unknown facts, the knock row [C14]'s guest caption);
`restrictedSpaceBrowserRowJoinsOnlyFromAnAllowedRoom` (a child restricted
to the browsed space offers Join; one restricted to a space the account is
not in shows "Join Fabric Team to join this conversation" and sends no
`/join`); `knockRestrictedSpaceBrowserRowOffersJoinToMembers` (Join alone,
no Ask to Join, for a member of the browsed space);
`spaceBrowserRowsWithoutVersionFallBackBeforeV1_15` (the proxy advertises
v1.14 and strips `room_version` and `allowed_room_ids` from the hierarchy
chunk: the rows show [C14]'s outcomes for unknown facts, no room-version
caption, and no `/room_summary` request leaves);
`networkPopUpScopesTheDirectory` (FixtureHTTP appservice: choosing the
instance sends `third_party_instance_id`); `networksSectionAbsentWithoutBridges`
(an instance with no appservice: no Networks section, no third-party request
beyond the protocols read); `networksAndFindOnAnotherNetworkAbsentForAGuest`
(a guest on the FixtureHTTP appservice instance: no Networks section, no Find
on Another Network…, no `/thirdparty` request); `findAChannelUsesProtocolFields`
(a value failing its `regexp` shows the help text with no red, `ColourAudit`
finds none, and Find stays disabled);
`addConversationsToSpaceAppearsInTheBrowser` and `removeFromSpaceDropsTheRow`
(production window over tuwunel); `spaceManagementAbsentWithoutPower`;
renders of a knock row, a waiting row, a needs-an-invitation row, a
restricted row with its caption, a room-version row, the network pop-up,
Find a Channel with a failing field and Add Conversations.

### 3.17 New message, new group or room, invite people

References: 01, 02, 03.

- ⌘N or Compose [M 01 to 03]: the toolbar row's Compose, chip and Video Call
  disappear and a glass "To:" capsule fills the transcript's toolbar section,
  8 pt from each side, 36 pt tall, with "To:" in `secondaryLabelColor`, the
  recipients as an `NSTokenField` (`tokenStyle = .rounded`, tokens in
  `controlAccentColor` text with a `chevron.down` that opens Remove and Copy
  User ID), and a 22 pt `plus` glass circle at its trailing end that opens a
  people picker (known people, then the user directory, `users.yaml`). A "New
  Message" row sits selected at the top of the conversation list, renamed "New
  Message to Alice" once a recipient is chosen [M 01, 03].
- Typing in "To:" shows suggestions in a menu-style panel under the capsule
  [M 02]: rows of 28 pt with a 20 pt avatar and the name (the user ID in
  secondary when names collide), the selected row on a rounded accent fill.
- The transcript below is empty, or the existing conversation's history when
  the recipients match one; the composer is normal with no placeholder until a
  recipient exists [M 01]. Sending creates the conversation (or reuses the
  existing DM, `dm.md`) and the window returns to the normal toolbar.
- ⇧⌘N "New Group or Room…": a sheet with a grouped form: Name, Topic; "Who
  can join" (Only Invited People, People in [Space], Anyone; the full list
  by room version is in the additions below); "End-to-end
  encryption" switch with the footer "Can't be turned off later."; People
  (token field). "Create Space…" in the File menu uses the same sheet in space
  mode.
- Add (Details member grid): a sheet with the token field and per-person result
  rows after Invite (Invited `checkmark`, Already a member, failed with
  reason).

States: user directory slow (suggestions show known people first, directory
results append); invalid ID (the token turns grey with a tooltip "No one with
this ID"); create failed (the reason under the form with Try Again).
Escape cancels New Message and restores the previous selection.

Checks: `newMessageReplacesToolbarItemsWithToField`; `toFieldGeometryMatchesReference`
(M60); `newMessageCreatesOrReusesTheDirectChat`; render of empty, typing and
selected states.

Additions (W14.10, CR-W14-19). Each names its gate (owner decision 15).

- Who can join (New Group or Room): a pop-up button in the System Settings
  style with parallel noun phrases: Only Invited People (`invite`), People
  in Design Team (`restricted`), People Who Ask to Join (`knock`), People in
  Design Team or Who Ask to Join (`knock_restricted`) and Anyone (`public`).
  No item has an ellipsis, because choosing one only reveals the space
  tokens in place (LANG 10.2). The space-naming items name the first space
  of the `allow` list ("People in Design Team and 2 More" when it holds
  several), and read "People in a Space" and "People in a Space or Who Ask
  to Join" before one is chosen. The pop-up lists only the rules of the room
  version Fabric will create: the default of the server's `m.room_versions`,
  or "1" when the capability is absent, as the spec says to assume (3.15's
  version features, with the advertised version each rule needs; a custom
  default version offers none of the three). The space-naming choices also
  need at least one joined space; without one they are absent. Choosing a
  space-naming rule shows a row of space tokens under the pop-up (the
  `allow` list, `m.room_membership`), with a `plus` button that lists the
  account's joined spaces. Choosing a rule that asks shows the footer
  "Requests to join appear in the member list. People who can invite choose
  who joins." (W14.8's Asked to Join group, CR-W14-19).
- Opened while a space is the Filter scope, the sheet preselects People in
  that space. When the version Fabric will create has no restricted joins,
  it preselects Only Invited People instead, the switch below stays on, and
  only then the pop-up's footer reads "example.org can't create
  conversations that only members of Design Team can join." Opened anywhere
  else, no footer explains the missing rules: nobody expects them there.
- Add to the space in scope: opened while a space is the Filter scope, the
  form ends with a switch "Add to Design Team", on by default, with the footer
  "Members of Design Team will find it when they browse the space." Creating
  the room then sends `m.space.child` into the space and `m.space.parent`
  into the room. The switch appears only where `RoomCapabilities` allows
  `m.space.child` in that space.
- Co-creators (owner decision 16, answer 3): when the version Fabric will
  create has additional creators (3.15's version features: version 12,
  offered by `m.room_versions`), each person token's `chevron.down` menu
  gains a checkable item "Co-creator" after Remove and Copy User ID. A ticked
  token reads "Alice Chen (Co-creator)". Once at least one person is ticked,
  the People section's footer reads "Co-creators have full control of the
  conversation, like you, and can't be demoted." Ticked people go into
  `creation_content.additional_creators`. On any other version the menu item
  and the footer do not appear.
- Email addresses and phone numbers (`third_party_invites.md`,
  identity-service-api.md, owner decision 16, answer 8). The "To:" capsule,
  New Group or Room's People field and the Add sheet take an email address,
  or a phone number in international form (a national number is read with
  the Mac's region), as a token. Typing one shows one suggestion row from the
  hashed lookup (`/hash_details`, then `/lookup` with `sha256` and the
  pepper): the bound Matrix person (avatar, name, user ID, "Found by email"
  or "Found by phone number" in secondary). An unbound email address instead
  gets the row "Invite alice@example.org by Email" with an `envelope` glyph,
  and New Message to it creates the conversation with `invite_3pid` when the
  user sends. Invitations go by email only: the identity server's
  `/store-invite` takes `medium` as "The literal string `email`"
  (`v2_store_invite.yaml`), so no server can hold an invitation for a phone
  number. An unbound phone number therefore gets no invitation row; in its
  place the panel shows "No one on Matrix uses this number." in 11 pt
  secondary, the token stays grey with the same help text, and nothing is
  sent. Add's per-person results gain "Invitation sent by email" and the
  reasons "Finding people by email and phone number is turned off in
  Settings.", "No one on Matrix uses this number." and "Your identity server
  needs you to accept its terms."
  - The first email or phone token of an account that has no
    `m.identity_server` answer opens the identity server sheet: title "Find
    People by Email and Phone Number?", text "Fabric asks an identity server
    to find who uses an address. Addresses are hashed before they're sent.",
    the server the homeserver's discovery recommends named in the default
    button "Use vector.im", then Choose Another… (a field for the server's
    address, checked with `GET /_matrix/identity/versions`) and Don't Use. The
    answer is stored in `m.identity_server` account data, so the account's
    other clients follow it; Settings > Accounts changes it later (W14.9).
    With no recommendation, the sheet offers Choose Another… and Don't Use.
  - A server that offers only `none` lookups (its `/hash_details`
    `algorithms` lists no `sha256`) gets a warning line in the identity
    server sheet, under the text, "vector.im receives addresses without
    hashing.", and lookups run only after the user presses its default
    button. When the account's stored server is found to offer only `none`
    at its first lookup on this Mac, the identity server sheet opens again
    with the warning before anything is sent.
  - When the identity server asks for terms (`GET /terms` lists a policy
    that `m.accepted_terms` does not hold), the terms sheet "Terms of
    vector.im" lists each policy as a link with a checkbox, and Agree (the
    default button, enabled once all are ticked; it accepts and records
    `m.accepted_terms`) and Not Now, as Apple's sheets for terms name their
    buttons. It is asked once per policy version.
  - Lookups never run while the identity server is unknown or turned off:
    the token then stays grey with the help text "Finding people by email
    and phone number is turned off. You can turn it on in Settings >
    Accounts." (the same sentence for either kind of token), and the field
    accepts only Matrix IDs.
- Find on Another Network… (`third_party_lookup.yaml`): the last item of the
  "To:" capsule's `plus` people picker. It opens a small sheet with a Network
  pop-up (protocols by `desc`), the protocol's `user_fields` as labelled text
  fields (placeholders from `field_types`, each checked against its `regexp`
  as Find a Channel… checks them, 3.16: help text in secondary, no red, Find
  disabled while a value fails), Cancel and Find; the results list matching
  people by Matrix ID with the field values in secondary, and choosing one
  adds the token. No match reads "No one found on IRC."
- Add: offered only where `RoomCapabilities` allows inviting (W14.8's member
  grid leaves its Add tile out otherwise; W14.8 checks it as
  `addCellNeedsTheInviteLevel`). If the account's power changes while the
  sheet is open, the field is disabled with "You can no longer invite people
  to this conversation."
- `matrix:` links to a person with `action=chat` (`appendices.md` Matrix URI
  scheme), clicked in a message or opened from outside Fabric: when the
  account already has a direct conversation with that person (DC 9.5's
  `DirectRooms.existing`, joined or invited), that conversation is selected
  and nothing is created. Otherwise the window enters New Message with the
  person in the "To:" capsule and the composer focused; the conversation is
  created only when the user sends (the confirmation the spec asks for), and
  Escape cancels as in New Message. A person link without an action keeps
  opening the person's details. Messages does the same with an `imessage:`
  link: the compose view is filled in and nothing is sent until the user
  sends. W14.9 adds the `Destination` case and W14.3 routes it (their checks
  are listed in CR-W14-19, and W14.10 depends on both); this surface reads
  the existing-conversation lookup through `RoomLinks`, as the transcript of
  New Message already does.
- Account limits: creating a room, joining or inviting that fails with
  `M_USER_LIMIT_EXCEEDED` shows [S21]'s limit line next to the control that
  failed.

Gates: the join rule pop-up reads the server's `m.room_versions` default,
the spec version the server advertises for each rule, and the account's
joined spaces; the co-creator menu item reads the same default; email and
phone tokens need a full account (the identity server's token comes from
`POST /openid/request_token`, which a guest may not call). A guest's email
token gets the W12.4 sentence "Guest accounts can't invite people by
email.", and a guest's phone token "Guest accounts can't find people by
phone number.", each as the token's help text with the token grey, through
`guestAccountOffersNoActionThatNeedsAFullAccount`; no lookup runs and no
identity server sheet opens. A full account also needs an identity server
it chose, and its terms accepted; an invitation by address is offered for
email only (`v2_store_invite.yaml`), never for a phone number; Find on
Another Network… appears only when `GET /thirdparty/protocols` lists a
protocol with `user_fields`, and never for a guest (a picker item that
exists only for this, left out, 3.15); a guest opening a `chat` link gets ES
1.4.7's sheet for starting a direct chat.

Keyboard: the join rule pop-up and space tokens are in the loop; in the
identity server and terms sheets Return is the default button and Escape is
Not Now or Don't Use. VoiceOver: an email suggestion reads "Invite
alice@example.org by email"; a co-creator token reads "Alice Chen,
co-creator", and its menu item reads "Co-creator, checked".

Checks (W14.10): `joinRulePopUpOffersOnlyTheRoomVersionsRules` (server
defaults 6, 8 and 10 through the proxy's capability rewrite, a custom
default `org.example.foo` that offers only the two rules of version 1, and
the capability removed, which leaves version 1's two rules; with default 10
and the proxy advertising only v1.2, People in Design Team or Who Ask to
Join is absent); `spaceNamingJoinRulesAbsentWithoutAJoinedSpace` (default
10, the account in no space: only Only Invited People, People Who Ask to
Join and Anyone); `askingJoinRuleShowsTheRequestsFooter`;
`newRoomInASpaceDefaultsToPeopleInThatSpace` and `newRoomInScopeJoinsTheSpace`
(production window over tuwunel); `newRoomInASpaceFallsBackWithoutRestricted`
(default 6 with a space in scope: Only Invited People preselected, the
switch on, the footer naming the space, and the created room is added to
the space; opened with no space in scope, no footer);
`addToSpaceSwitchAbsentWithoutSpaceChildPower` (the account below the
space's `m.space.child` level: no switch, and creating sends no
`m.space.child`); `coCreatorOptionOfferedOnlyForVersion12`
(the token menu's Co-creator item is offered with default 12, absent with
default 11 and under the spec-minimum profile, the footer appears only once
someone is ticked, and the created room's `m.room.create` names the ticked
people); `emailTokenFindsTheBoundPerson`; `unboundEmailInvitesByEmail`
(production composition with a FixtureHTTP identity server);
`unboundPhoneNumberOffersNoInvitation` (the FixtureHTTP identity server binds
no one to the number: the panel shows "No one on Matrix uses this number.",
no invitation row appears, and sending in New Message or Add sends no
`/invite` and no `/store-invite`); `phoneNumberTokenFindsTheBoundPerson`;
`identityServerIsAskedOnceAndStored`
(the answer lands in `m.identity_server` and a second account asks again);
`identityTermsAreAskedOnce` (the terms sheet's default button reads Agree);
`noneOnlyLookupWarnsAndWaits`;
`lookupNeverRunsWhenIdentityServerIsOff` (an email and a phone token both
show the turned-off sentence); `guestEmailAndPhoneTokensExplainAndLookNothingUp`
(a guest account: the email token shows the W12.4 sentence, the phone token
its own, no identity server sheet opens, and no `/openid` or identity
server request leaves); `findOnAnotherNetworkReturnsMatrixIds`
(FixtureHTTP appservice) and `findOnAnotherNetworkAbsentWithoutBridges`;
`networksAndFindOnAnotherNetworkAbsentForAGuest` (3.16);
`addSheetDisablesWhenInvitePowerIsLost`;
`chatLinkOpensTheExistingDirectConversation` and
`chatLinkWithNoDirectConversationPrefillsNewMessageAndCreatesNothingUntilSend`
(production `AppComposition` over tuwunel: no `createRoom` before the send,
exactly one after it); `guestChatLinkShowsTheFullAccountSheet` (a guest
account opens a `chat` link: the sheet shows, New Message does not open, and
no `createRoom` is sent); renders of the join rule pop-up with space tokens
and with the requests footer, the space-scope fallback, the co-creator token
and its menu, the email suggestion rows, an unbound phone number, the
identity server sheet with and without the unhashed warning, the terms
sheet, a guest's phone token, and Find on Another Network.

### 3.18 Room settings

References: 33 and 50b for the Edit button only.

- Change Name and Photo… (Details > Edit): a small sheet with the 96 pt
  avatar and an Edit button over it (Choose Photo…, and Remove Photo while
  the room has a photo), the name field, Cancel and Done.
- Room Settings… (admins and moderators): a sheet 600 pt wide with a grouped
  form in sections General, Access, History, Encryption, Permissions,
  Moderation, Stickers and Emoji (CR-W14-19), Advanced, as MAP §18 lists;
  long forms scroll; no tabs.
  Enabling encryption is a confirmation alert [S30]; Upgrade Room… explains
  first.

States: no permission (rows read-only with the footer "Only admins can change
this."); save failed (the sentence from `RoomAdminCopy` under the section with
Try Again); server ACL (editable for people whose power allows
`m.room.server_acl`, read-only for others, below).

Additions (W14.10, CR-W14-19). Every row below states its gate (owner
decision 15) and, for a guest, whether it stays and explains or is left out
(3.15's guest rule); the gates table after the sections collects them.

Change Name and Photo (the sheet W14.8 opens; the contents are W14.10's), in
the manner of Messages' and Contacts' name and photo editor:

- Choose Photo… opens an `NSOpenPanel` limited to images; an image dropped on
  the avatar does the same. The image shows in the 96 pt circle with a zoom
  slider under it and can be dragged to position, as in Contacts; Done
  uploads the crop and writes `m.room.avatar` with the returned `url`
  (`RoomSettingChange.photo`). While it is queued, the avatar shows the new
  image with an uploading ring. An image larger than the server's
  `m.upload.size` is refused before upload with "This photo is larger than
  example.org accepts (50 MB)." A failed upload or write shows the `RoomCopy`
  result sentence in the sheet's footer with Try Again.
- Remove Photo writes `m.room.avatar` without `url` (`.removePhoto`), and the
  room's monogram or composite avatar returns. It is in the Edit menu only
  while the room has a photo. There is no separate Use Monogram item: with
  no photo set, the monogram is what the room shows.
- Without power for `m.room.avatar` the Edit button is absent; without power
  for `m.room.name` the name is read-only text. W14.8's Details row
  "Change Name and Photo…" appears only when either is allowed (W14.8's
  check `changeNameHiddenWhenNameStateDenied`).
- A guest with that power sees the Edit button with both items. Remove Photo
  works (a state write a guest may make). Choose Photo… is a fixed item of
  the editor, so it stays and opens ES 1.4.7's sheet "Guest accounts can't
  set photos." with Create Account… and Not Now, since setting a photo is an
  upload.

Room Settings sections:

- Editability: each row is editable exactly when
  `RoomCapabilities.sendState` (DC 9.7, the W2.6 repair) allows its state
  event type: name, topic, avatar, join rules, guest access, history
  visibility, encryption, canonical alias, power levels, server ACL, policy,
  image packs and tombstone. Otherwise its value shows read-only and its
  add, remove and edit buttons are absent, with the section footer "Only
  admins can change this."
- General: Name, Topic, then one row "Address:", a pop-up of None, the
  room's main address and its alternative addresses (`m.room.canonical_alias`
  `alias` and `alt_aliases`, the room's curated list), which sets `alias`,
  and after a separator "Edit Addresses…". The server's own list of local
  aliases is not in the pop-up, because `getLocalAliases` asks clients not to
  show that uncurated list prominently; it stays in the Addresses sheet.
  Footer: "People can find and join this conversation with its addresses."
  Most rooms need nothing more, so the lists live in the sheet that item
  opens.
- Edit Addresses… opens a sheet titled "Addresses" (480 pt wide, Done as the
  default button), in the style of System Settings' lists:
  - "Alternative Addresses" (`alt_aliases`), a bordered list with `plus` and
    `minus` under it. + offers this server's addresses for the room that are
    not listed yet and "Other Address…" (a field taking `#name:server`); −
    removes the address from `alt_aliases`. Footer: "Shown with the main
    address. Each must lead to this conversation."
  - "All Addresses on example.org", a disclosure closed by default, because
    `getLocalAliases` says clients should not display this list prominently,
    as nobody curates it. Open, it is a bordered list of the server's
    aliases for the room (`GET /rooms/{roomId}/aliases`). + opens a field
    with ":example.org" as fixed trailing text and creates the address
    (`PUT /directory/room/{roomAlias}`); − asks "Delete the address
    #climbing:example.org?" ("People using this address can no longer find
    this conversation, and someone else can take it.", Cancel, Delete) and
    then deletes it and drops it from `alt_aliases` and `alias`.
  - Errors sit under the field that caused them, in 11 pt secondary.
    Creating an address: HTTP 409 (`directory.yaml`: an alias with that name
    exists; its errcode is `M_UNKNOWN`) reads "That address is already
    taken."; 400 `M_INVALID_PARAM` reads "That address is not valid."; any
    other refusal reads the `RoomAdminCopy` sentence. Writing
    `m.room.canonical_alias` (the Address pop-up and Alternative Addresses):
    `M_BAD_ALIAS` (`room_state.yaml`) reads "#climbing:example.org doesn't
    lead to this conversation." under the address just chosen or added,
    since each edit changes one address.
- Access: "Who can join:" is the pop-up of [S17] with the same five choices,
  listing only the rules of the room's own version (`m.room.create`
  `room_version`, "1" when absent) and the spec versions the server
  advertises (3.15's version features, so a custom version offers only Only
  Invited People and Anyone). A current rule is always shown, even one
  Fabric does not know, as its own text, read-only, and is never rewritten:
  saving other rows never turns `knock_restricted` or `restricted` into
  `knock` or `invite`, and never drops the `allow` list (today
  `RoomFormBackends.swift:105-110` collapses them). A space-naming rule shows
  the space tokens of its `allow` list under the pop-up, with + for the
  account's joined spaces; without a joined space the space-naming choices
  are absent, as in [S17]. A rule that asks shows [S17]'s requests footer.
  In a room whose version lacks rules that a version Upgrade Room… would
  offer has, the footer reads "Newer join options need a room upgrade." with
  a link to Advanced > Upgrade Room…. It shows only when Upgrade Room… is
  itself offered to this user (its row in the gates table) and at least one
  version it lists has a rule the room's version lacks; otherwise there is
  no footer, so the link never leads to an absent control or to the
  explanation. Then guest access (as PLAN W14.10 says) and "Visible in the
  Room Directory", a switch over `GET`/`PUT /directory/list/room/{roomId}`.
- History: "New members can read:" (Since They Were Invited, Since They
  Joined, Everything, Anyone, Even Without Joining). Its footer follows the
  pending choice before saving, and shows in the read-only state too. In an
  encrypted room: shared or world_readable reads "Encrypted messages sent
  with this setting may be shared with people invited later." It promises no
  more than `end_to_end_encryption.md` gives: only sessions created while the
  setting is shared or world_readable are marked shareable, and their keys
  reach a new member only when an inviter's client sends them, so messages
  sent under joined or invited never become readable this way; the sentence
  is the indication the spec asks for, that encrypted messages "may be
  shared with future room members". Joined reads "New members
  can't read messages sent before they joined."; invited reads "New members
  can't read messages sent before they were invited." In an unencrypted
  room only world_readable has a footer: "Anyone can read this conversation
  without joining." W14.8's Details subtitle for the Encryption row makes
  the same promise in its own words, "Earlier messages may be shared with
  new members" (CR-W14-19 asks W14.8 for that wording), so the two never
  disagree.
- Permissions: grouped rows, each a pop-up of Everyone, Moderators, Admins
  and Custom… (Custom… opens a popover with a number field and stepper; the
  pop-up then reads "Custom (75)"): Default Role (`users_default`, Member,
  Moderator or Admin); Send Messages (`events_default`); Change Settings
  (`state_default`); Invite People, Remove People, Ban People, Remove
  Messages (`invite`, `kick`, `ban`, `redact`); Notify Everyone
  (`notifications.room`); Change Name and Photo, Change Permissions
  (`events` for `m.room.name`, `m.room.avatar`, `m.room.power_levels`).
  Change Name and Photo writes both levels together. When the room holds two
  different levels for them (set by another client), the pop-up shows a
  dimmed first item "Mixed", as a pop-up shows a mixed selection, with the
  help tag "Name: Moderators. Photo: Everyone."; choosing a role sets both,
  and leaving it on Mixed writes neither. Below
  them, "Roles" lists the people above `users_default` (28 pt avatar, name,
  a pop-up Admin, Moderator, Member, Custom…), with + (a member picker, then
  the role) and − (back to the default role) under the list. The rules of
  `rooms/v12.md` 10.6 to 10.10 apply: a pop-up lists only levels up to the
  user's own, with the footer "You can give people up to your own role."; a
  person at or above the user's level is read-only, except the user's own
  row, which may be lowered after the alert "Lower Your Own Role?" ("You
  can't raise it again yourself.", Cancel, Lower Role); an action whose level
  is above the user's is read-only. In a room of version 12 or later the
  creators (the `m.room.create` sender and `additional_creators`) show
  "Creator" as fixed trailing text with no pop-up and are never written into
  `m.room.power_levels`. Before saving, the sheet runs
  `RoomCapabilities.powerLevelChange`; a violation shows as one sentence from
  `RoomAdminCopy` under the section, as System Settings shows a validation
  message, and nothing is sent. Changes go through `SharedDocumentEdit.powerLevels`.
  W14.8's member context menu offers the same roles as a Role submenu
  through the same backend and caps (W14.8's own design and its check
  `memberRoleSubmenuFollowsPowerLevelChange`).
- Moderation:
  - "Banned People" lists the members whose membership is `ban`: 28 pt
    avatar, name, the reason in 11 pt secondary and "Banned by Sam on Oct 3"
    (the date in the system's medium style without the year, D18's "Aug 28";
    with the year when it is not this year, "Oct 3, 2025"), with a trailing
    Unban button where the room's auth rules allow it.
    Unbanning is a `leave` membership sent by someone else, so the rules of
    `leave` decide (`rooms/fragments/v8-auth-rules.md` rules 4.5.3 and
    4.5.4, the same in every version): the user's power must be at or above the
    ban level and at or above the kick level, and the banned person's power
    must be below the user's (in version 12, a creator outranks everyone
    and no one outranks a creator). `RoomCapabilities` answers the three
    facts together for each row; when any fails the row has no Unban. Unban
    asks no confirmation (it can be undone) and queues `sync.membership`
    unban. The composer's slash suggestions list /unban next to /ban under
    the same gate (W14.7 lists it, W14.3's `RoomSlashCommands` runs it;
    CR-W14-19). With no bans the group reads "No one is banned."
  - "Blocked Servers" lists the `deny` patterns of `m.room.server_acl`, with
    + and − under the list. + takes a server name or pattern
    (`*.example.org`) and confirms with the alert "Block example.org?"
    ("People on example.org can no longer take part in this conversation.",
    Cancel, Block). An "Allowed Servers" disclosure shows the `allow` list
    ("All servers" for `*`) with the same buttons, and a switch "Allow
    Servers Named by IP Address" (`allow_ip_literals`, on when the field is
    missing, as the spec's default is true). With no ACL the group reads "No
    servers are blocked." and the first edit writes a whole new ACL: `allow`
    `["*"]` and `deny` holding the blocked server, because `allow` "defaults
    to an empty list when not provided, effectively disallowing every
    server", and an ACL without it would shut out every server, the user's
    own included. An ACL received without `allow`, or with an empty one,
    reads exactly that way: Allowed Servers reads "No servers" (never "All
    servers"), and the group's footer reads "This list lets no server take
    part, so the conversation can't be used." Every edit is checked against
    the ACL rules for the user's own server before it is sent; an edit that
    would leave it shut out is refused with the footer "This would remove
    your own server from the conversation." (in a room whose ACL already
    shuts it out, only an edit that lets it back in is accepted). Edits go
    through `SharedDocumentEdit.serverACL`, starting from the received
    content, or from `allow ["*"]` when there is none.
  - "Policy Server:" (owner decision 16, answer 2, `policy_servers.md`)
    shows the server named by `m.room.policy` `via`, or None, with Set… and
    Remove. A received `m.room.policy` always shows here as read-only text,
    on any server and for anyone (principle 15: display of received content
    never depends on the gates); Set… and Remove are the gated part. A policy
    event missing `via` or `public_keys.ed25519` shows "None", since the
    spec says the room then uses no policy server. When the `via` server has
    no joined member in the room, the spec says the room does not use it
    either: the row shows the server's name followed by "Not in use" in
    secondary, with the help tag "No one from policy.example.org has joined
    this conversation, so it checks nothing." Set… opens a small sheet with
    a "Server name" field; Fabric reads
    `https://<name>/.well-known/matrix/policy_server` and shows the
    `ed25519` key in monospaced secondary under the field, with the footer
    "Every message in this conversation will be checked by policy.example.org
    before others receive it." A server with no joined member in the room
    shows "No one from policy.example.org has joined this conversation." and
    Use Server stays disabled until one has; a failed read, or a response
    without `public_keys.ed25519`, shows "policy.example.org doesn't offer a
    policy server." Cancel and Use Server. Use Server writes `m.room.policy`
    with both required fields: `via` the server name as typed and
    `public_keys` the well-known response's whole `public_keys` object,
    every algorithm it lists kept as received, not only `ed25519`. Remove
    asks "Stop Using policy.example.org?" ("Messages will no longer be
    checked before others receive them.", Cancel, Remove) and then clears the
    content at once, without contacting the policy server.
- Stickers and Emoji (`image_packs.md`), also in Space Settings…, placed
  after Moderation and before Advanced: the room's packs (each
  `m.room.image_pack` state key): 28 pt pack photo, name and "12 images" in
  secondary. + and − under the list, and Edit… for the selected pack; − asks
  "Delete the pack "Cats"?" ("People can no longer use its emoji and
  stickers here.", Cancel, Delete). Using a room's pack in all of one's
  conversations is a personal choice, not a room setting, so it is not here:
  every member finds it as Use in All Conversations in the menu of the
  pack's tab in the sticker picker, with Manage Packs… (W14.7, [C13],
  CR-W14-22). In an encrypted room the section's footer reads "Images in
  packs aren't encrypted. example.org can see them." in 11 pt secondary with
  a leading `lock.open`, as `image_packs.md` asks clients to warn (the
  server named is the account's own). Edit… and + open a sheet 600 pt wide
  laid out like System Settings > Keyboard > Text Replacements, with the
  same footer under its table in an encrypted room:
  - Name, the pack photo (Choose Photo…, Remove) and "Use as:" checkboxes
    Emoji and Stickers (`usage`);
  - a table with the columns Image (32 pt thumbnail), Shortcode and
    Description, with + (a file panel for images, or drag images in; the
    shortcode starts as the file name with the invalid characters removed)
    and − under it;
  - a shortcode that breaks the grammar keeps its cell's normal look and
    shows `exclamationmark.triangle` in secondary at the cell's trailing
    edge, with the help text "Use 1 to 100 letters, digits, - or _." in
    11 pt secondary under the table naming the row; a duplicate shows
    "Already used in this pack." the same way (principle 5: red is not a
    validation colour);
  - an emoji smaller than 128 × 128 or a sticker smaller than 512 × 512 shows
    `exclamationmark.triangle` in secondary with "Small images may look
    blurry.", which blocks nothing;
  - Cancel and Save; Save is disabled while a shortcode is invalid or
    duplicated, uploads new images, then writes the pack's state event.
- Advanced:
  - "Room version:" shows the version. When the server lists
    `m.room_versions`, the row adds "Unstable" in secondary for a version the
    capability does not label stable (a version it omits is unstable to
    it). For people who may send `m.room.tombstone` in an unstable room, the
    footer reads "This conversation uses a room version example.org
    considers unstable. Upgrading to version 11 is recommended." (the
    capability's default).
  - One rule when the capability is absent: the spec says to assume the
    default "1" and only the stable versions, which Fabric cannot know
    beyond "1". So there is no Unstable label, no upgrade advice and no
    badge, and Upgrade Room… is replaced by "example.org doesn't list the
    room versions it offers, so this conversation can't be upgraded here."
    in 11 pt secondary for the people who could upgrade.
  - Upgrade Room… opens a sheet, not an alert, that explains first: title
    Upgrade "Climbing Club"?, text "Upgrading replaces this conversation with
    a new one. Members are asked to move to it, and earlier messages stay
    here."; a "Version:" pop-up of every version the capability lists except
    the room's own, stable ones first and unstable ones marked
    "(Unstable)", preselecting the default. Versions have no order
    (`rooms/_index.md`: "There is no implicit ordering or hierarchy to room
    versions", and a room may move from version 2 to version 1), so none is
    left out for being older and none is sorted by its digits; within each
    group they keep the order the server lists them in. When nothing remains
    (the server offers only the room's own version), Upgrade Room… is
    replaced by "No other room version is available on example.org." For a
    version with additional creators (3.15's version features), a
    "Co-creators" token field is prefilled with all the room's current
    creators except the user upgrading: in a room whose own version has
    additional creators, the `m.room.create` sender and
    `additional_creators`; in an older room, nobody, since its creator held
    no lasting role. The spec copies none of them to the new room
    ("not automatically copied"), so the sheet carries them; the footer
    reads "These people will also be creators of the new conversation."
    Cancel and Upgrade (`upgradeRoom` with `new_version` and
    `additional_creators`). W12.2's single-entry rules then apply unchanged.
  - Internal ID with a Copy button.
  - W14.8's Details row Room Settings… shows a small
    `exclamationmark.circle` with the help text "Upgrade recommended" for
    the same people, reading the same advice (W14.8's check
    `roomSettingsRowMarksRecommendedUpgrade`, CR-W14-19).

Gates (for a guest: "explains" is ES 1.4.7's sheet on a control that stays,
"absent" is left out, 3.15's guest rule):

| Control | Shown when | Otherwise |
|---------|-----------|-----------|
| Edit button over the avatar, Remove Photo | power for `m.room.avatar`; Remove Photo only while a photo is set | absent |
| Choose Photo… | the Edit button shows | a guest: explains |
| Address pop-up | power for `m.room.canonical_alias`; for a guest, a server that advertises v1.2 or later, from which `guest_access.md` lets guests write state (the pop-up reads only the room's own state and writes `m.room.canonical_alias`) | read-only row |
| Edit Addresses… | a full account: its lists read `GET /rooms/{roomId}/aliases` and write the directory routes, which are not on `guest_access.md`'s list | a guest: absent |
| Alternative Addresses +/− | power for `m.room.canonical_alias` | read-only list |
| All Addresses on example.org | the server answers `GET /rooms/{roomId}/aliases` | the disclosure is absent |
| Its + and − | creating or deleting an alias needs no power in the room (`directory.yaml`); the server alone decides who may, and its refusal shows under the field. This is the spec's own gate, not a product choice | none (the sheet is a full account's) |
| Visible in the Room Directory | a full account and the server answering the visibility read; editable with power for `m.room.canonical_alias` (a product choice: the spec leaves the permission to the server, and this is the room power that governs addresses) | absent when the read fails or returns an error; a guest: absent |
| Who can join choices | the room's version and the advertised spec version by 3.15's version features, and a joined space for the space-naming rules | the choice is absent |
| "Newer join options need a room upgrade." | Upgrade Room… is offered to the user and lists a version with a rule the room's version lacks | absent |
| Permissions and Roles pop-ups | power for `m.room.power_levels`, capped at the user's level; version 12 creators fixed | read-only |
| Unban, per banned person | power at or above both `ban` and `kick`, and the person's power below the user's (auth rules 4.5.3 and 4.5.4, through `RoomCapabilities`) | the button is absent on that row |
| Blocked Servers +/−, Allowed Servers +/−, IP switch | power for `m.room.server_acl` | read-only |
| Policy Server Set… and Remove | the server advertises v1.18 or later (`policy_servers.md`, `getWellknownPolicy`) and power for `m.room.policy`; no room version restricts it | Set… and Remove absent; a received `m.room.policy` still shows read-only, and with none the row is absent on an older server |
| Stickers and Emoji +, −, Edit… | power for `m.room.image_pack`; a plain state write that every server accepts (`room_state.yaml`), so no server version gates it | read-only list |
| A pack's image + and its pack photo's Choose Photo… | the editor is open | a guest: explains (both upload) |
| Pack encryption footer | the room is encrypted (`m.room.encryption`) | absent |
| Unstable label, footer and W14.8's badge | the server lists `m.room_versions`; the footer and badge only with power for `m.room.tombstone` | absent when the capability is absent |
| Upgrade Room… | power for `m.room.tombstone`; a full account; `m.room_versions` listed with at least one version other than the room's own | without power: absent; a guest: absent; replaced by its explanation when the capability is absent or no other version is offered |
| Co-creators (upgrade) | the chosen version has additional creators (3.15's version features) and the server advertises v1.16 or later (`additional_creators` on `/upgrade`) | absent |

Keyboard: the lists take ↑ and ↓, Delete is − and the + and − buttons are in
the loop; Return in a list field commits the row, Escape cancels it.
VoiceOver: a Banned People row reads "Alice Chen, banned by Sam on October
3, reason: spam" with an Unban action; a creator row reads "Creator, can't
be changed"; the pack table is a table with column headers, and a cell with
a shortcode problem reads its help text after its value.

Checks (W14.10): `roomSettingsRowsReadOnlyWithoutStateLevel`;
`roomAddressesSetMainAndAlternatives` and `addressRowsPublishAndRemoveAliases`
(production composition over tuwunel, through the Address pop-up and the
Edit Addresses sheet, asserting `m.room.canonical_alias` and the directory
`PUT` and `DELETE`); `addressPopUpListsOnlyCanonicalAddresses` (a room with
a main address, one alternative and two further local aliases: the pop-up
lists None, the main and the alternative address, and no
`GET /rooms/{roomId}/aliases` request leaves while the General section
shows); `localAddressesStartClosedInTheAddressesSheet`;
`takenAddressShowsReason` (the proxy answers `PUT /directory/room` with 409
`M_UNKNOWN`: "That address is already taken."; with 400 `M_INVALID_PARAM`:
"That address is not valid."; a canonical-alias write answered
`M_BAD_ALIAS` names the address); `directorySwitchSetsVisibility`;
`directorySwitchAbsentWhenVisibilityUnreadable` (the proxy fails
`GET /directory/list/room/{roomId}` with 500 and with 404: no switch, no
`PUT`); `addressesSheetAndDirectoryAbsentForAGuest` (a guest with
canonical-alias power: the Address pop-up writes `m.room.canonical_alias`
on a v1.2 server and is read-only behind a proxy advertising only v1.1;
no Edit Addresses…, no directory switch, and no directory request leaves);
`roomSettingsKeepKnockRestrictedAndAllowList`;
`restrictedRoomShowsPeopleInItsSpace`;
`accessJoinRulesFollowTheAdvertisedVersion` (a version 10 room behind a
proxy advertising v1.2: People in a Space or Who Ask to Join is absent, and
a room already using it still shows it read-only);
`upgradeLinkInAccessFollowsTheUpgradeOffer` (a version 6 room: with
`m.room_versions` offering 10 and tombstone power, the footer and its link
show; with the capability removed, with only versions 6 and 5 offered,
without tombstone power and for a guest, no footer);
`historySectionFooterNamesSharedEncryptedHistory`
(the footer per option in encrypted and unencrypted rooms, following the
pending choice); `permissionsPopUpsWritePowerLevels`;
`nameAndPhotoPermissionShowsMixedLevels` (levels 50 and 0: the pop-up reads
Mixed, Save writes neither until a role is chosen, then both);
`permissionsPopUpCapsAtOwnLevel`; `peerAtEqualLevelReadOnly`;
`selfDemotionAsksFirst`; `version12CreatorsShowAsFixedCreator`;
`powerLevelViolationBlocksSave`; `bannedPeopleListsReasonsAndUnbans`
(production window: unbanning queues `sync.membership` unban and the person
can rejoin; the row's date reads "on Oct 3" in the en_US locale);
`unbanAbsentBelowKickOrBanLevel` (kick 75, ban 50, the user at 50: no
Unban; kick 50, ban 75, the user at 50: no Unban; a banned person at the
user's own level: no Unban on that row; the user at 75 with kick and ban 50
and the person at 0: Unban offered);
`blockedServersAddAndRemoveWriteTheACL` (production window over tuwunel);
`firstBlockKeepsEveryOtherServerAllowed` (a room with no ACL: Block
evil.org writes content holding `allow ["*"]` and `deny ["evil.org"]`, and
nio on another server still sends to the room);
`aclWithoutAllowReadsAsNoServers` (a received ACL with `deny` only: Allowed
Servers reads "No servers" and the footer shows, never "All servers");
`ownServerCannotBeBlocked`; `policyServerSetShowsTheKeyAndWrites` (the
well-known response carries `ed25519` and a second algorithm: the sheet
shows the `ed25519` key, and the written `m.room.policy` holds `via` and
the whole `public_keys` object with both keys);
`policyServerWithoutAJoinedMemberReadsNotInUse` (an `m.room.policy` whose
`via` server has no joined member: the name with "Not in use"; once a user
of that server joins, the name alone);
`policyServerControlsAbsentBeforeV1_18` (the proxy advertises v1.17: Set…
and Remove absent, a room already carrying `m.room.policy` still shows its
server read-only, and a room without one shows no row);
`imagePackEditorRejectsInvalidShortcodes` (the help text and triangle show
and Save stays disabled, and `ColourAudit` finds no red);
`savingAPackWritesImagePackState` (production composition);
`packEncryptionNoticeOnlyInEncryptedRooms` (the section and editor footers
in an encrypted room, neither in an unencrypted one);
`unstableRoomVersionShowsUpgradeAdviceToAdminsOnly` (the proxy marks the
room's version unstable; a member without tombstone power sees the label and
no footer); `roomVersionsCapabilityAbsentShowsNoAdviceAndNoUpgrade` (the
capability removed: no Unstable label, no footer, and the explanation in
place of Upgrade Room…); `upgradeVersionListKeepsEveryOtherVersion` (a
version 10 room on a server offering 1, 6, 10, 11 and `org.example.foo`:
the pop-up lists 1, 6, 11 and `org.example.foo`, not 10; offering only 10:
the explanation in place of Upgrade Room…);
`upgradeSheetCarriesCoCreatorsAndUpgrades`
(production window over tuwunel; in a version 12 room created by Sam with
Alice as additional creator, upgraded by Alice, the field is prefilled with
Sam alone, and the new `m.room.create` names Sam);
`coCreatorsAbsentForVersionsBefore12`; `upgradeCoCreatorsAbsentBeforeV1_16`
(version 12 available, the proxy advertises v1.15: no Co-creators field,
and `/upgrade` carries no `additional_creators`);
`upgradeRoomAbsentWithoutTombstonePowerAndForAGuest`;
`changePhotoSheetUploadsAndSetsTheRoomAvatar`;
`removePhotoWritesAvatarWithoutUrl` (Remove Photo is in the menu only while
a photo is set); `photoEditHiddenWithoutPower`;
`guestChoosePhotoShowsTheFullAccountSheet` (with W14.11; the guest's Remove
Photo writes the state); renders of General with the Address pop-up, the
Addresses sheet with its disclosure closed and open, Access for a
restricted and a knock_restricted room and with the upgrade footer,
History's footers, Permissions with a creator and with a Mixed level,
Moderation with bans, blocked servers, an ACL without `allow`, and a policy
server (settable, not in use, and read-only on a v1.17 server), Stickers
and Emoji with its editor in an encrypted room and with an invalid
shortcode, Advanced with the upgrade advice, the Upgrade sheet and the
explanation for an absent capability, and the photo sheet with a chosen
photo and with no photo.

### 3.19 Multiple accounts

No capture (Messages has one account) [R].

- A window shows one account at a time. With two or more accounts, the Filter
  menu starts with an accounts section (avatar shown, display name, user ID as
  `NSMenuItem.subtitle`, checkmark on the current one); choosing another
  account switches the window. The Filter toolbar item carries the account
  avatar as a 14 pt badge composited on its image; the search placeholder names
  the account; the window title adds the user ID.
- Unread elsewhere: a dot on the account's menu row and `badge = .indicator`
  on the Filter item.
- Settings > Accounts follows Mail: a list with + and − on the left, details
  on the right [S24].

### 3.20 Health and status

No capture [R]; the owner is asked for one offline or account state (5.7).

The three tiers of MAP §20 are binding, with its mapping table of each fact
to a tier.

- Tier 1 and 2: [C19] lines in the sidebar footer.
- Tier 3: one [C20] card per account in `ContentPaneSlots.statusCard`, above
  the transcript and under the toolbar's soft edge, dismissible only where
  MAP §20 says.
- Migration: tier-1 line "Updating your messages… 42%" with the bar.
- Quit sheet: [S30].

States: several problems at once (tier 3 shows the highest severity; footer
shows two lines plus More…); a problem clears (the line fades out). VoiceOver:
a new tier-2 or tier-3 problem is announced once. Checks: one render per
`BannerContent` case; banner tests per `DeliveryProblem` map to the right
tier; `damagedUiDatabaseKeepsBackgroundDeliveryOffAndDrafts` (R1-IC-15)
unchanged.

### 3.21 Federation and server errors

No capture [R].

MAP §21's table is binding, including the wording. Visuals: inline text in
12 pt `secondaryLabelColor` with `exclamationmark.triangle.fill` multicolour at
12 pt, next to the control that failed, with Try Again as a small push button
where a retry makes sense; red only for a send that definitively failed;
"Joining…" with a Cancel link while the join queue retries.

Checks: render of each row of MAP §21 from the corpus (a second tuwunel
instance stopped for "isn't responding"; an ACL for "can't join").

Account limits (W14.10's forms, CR-W14-19; `M_USER_LIMIT_EXCEEDED`,
client-server `_index.md` "Standard error response", v1.18): when creating a
room, joining or inviting fails with it, the inline line sits next to the
control that failed: `exclamationmark.triangle.fill` and "You've reached a
limit on example.org." When `can_upgrade` is true it adds "This limit can be
raised." A "Learn More" small push button (no ellipsis: it opens a page and
asks for nothing more, LANG 10.2) opens `info_uri` in the default
browser, shown only for an `http` or `https` URI. There is no Try Again,
because the same request would fail again. No red. The line appears only
when the server sends the error, so no version gates it. Checks:
`userLimitErrorsShowLearnMore` (creating a room, joining and inviting,
each through fault-proxy rejections with and without `can_upgrade`, and
with an `info_uri` that is not http(s), which shows no button); renders of
the line.

### 3.22 Sign-in, registration, re-authentication

No Messages counterpart; Apple's account flows (LANG §12.5) [R].

- A window 520 × 600, no toolbar, `titlebarAppearsTransparent = true`, title
  hidden, not resizable, so its zoom button is disabled
  (`standardWindowButton(.zoomButton)?.isEnabled = false` as well). One step
  per page in a column 320 pt wide, centred horizontally and vertically in the
  space above the bottom bar (equal flexible space above the icon and below
  the last control), never pinned to the top: the app icon at
  96 pt (`NSApp.applicationIconImage`), `setupTitle` ("Sign in to Matrix"),
  one or two sentences of `setupBody`, then the fields at
  `.controlSize(.large)` with `.textContentType(.username)` and `.password`.
  The bottom bar holds Back (leading, `.buttonStyle(.glass)`,
  `.keyboardShortcut(.cancelAction)`) and Continue (trailing,
  `.buttonStyle(.glassProminent)`, `.keyboardShortcut(.defaultAction)`), as
  Setup Assistant places them.
- The app icon is "Fold" (owner decision 14), the Icon Composer document
  `Packaging/AppIcon.icon`, compiled by `actool` into the bundle's asset
  catalog with `CFBundleIconName` `AppIcon`. Its background fill and
  foreground layer stay separate, so macOS 27 draws it with the system's glass
  rim, highlights and appearance variants, and its default (light) and dark
  appearances follow the system. `Packaging/AppIcon-1024.png` (light) and
  `Packaging/AppIcon-Dark-1024.png` are its flat exports: renders use them
  (5.4), and the static `AppIcon.icns` actool writes beside the catalog is the
  fallback for anything that reads only `CFBundleIconFile`. (Owner: W14.1 wires
  the `.icon` into the bundle and ES 1.12; the art is final.)
- Step 1: "Use your Matrix ID, or the address of your server.", one field.
  Continue shows "Looking up example.org…" with a small spinner in place of
  the label. `confirmingServer` is an inline notice under the field with Use
  Anyway and Change; an insecure local server adds the triangle caption.
- Step 2 by method: password (the server's name and avatar at the top, the
  password field, Forgot Password? link), OAuth and SSO ("Continue with
  example.org", one button per identity provider, never third-party logos;
  opens `ASWebAuthenticationSession`), device grant (QR at 200 pt and the code
  in 28 pt monospaced digits, "Scan with a device where you're signed in",
  "Waiting…").
- "Setting up your account…" then the window continues into first run
  [S23].
- Re-authentication: a sheet on the main window, avatar, "Sign in again as
  @you:example.org", the method, AuthCopy's reassurance sentence.
- Guests (`guest_access.md`, owner decision 13, ES 1.4.7). The method page
  shows Continue as Guest as a secondary button under the methods when the
  server's legacy registration may be used and the server speaks Matrix v1.2
  or later. The guest page has the same
  column: `setupTitle` "Join as a Guest", two sentences (a guest can read and
  join rooms that allow guests without a password; it lives only on this Mac
  and can't be signed into again once removed), an optional Name field,
  Continue. A server that refuses guests gets "example.org doesn't allow
  guests." under the button, which then goes. First run shows only Get
  Notified.
- Create an Account (a guest's upgrade): a sheet on the main window with the
  guest's avatar, "Create an Account", one sentence that the conversations
  stay and the Matrix ID stays `@p77w6be7nt:example.org`, New Password and
  Verify, Continue; the server's UIA stages follow in the same sheet; it ends
  with the outcome's sentence from ES 1.4.7 ("Your account is ready." then the
  first-run pages a new sign-in shows; or "example.org can't turn guest
  accounts into full accounts." with Create New Account… and Cancel).
- "Needs a full account": where a guest reaches for an action it is not
  offered (the Add button, a dropped file, ⌘N), one alert-style sheet
  with the action's sentence ("Guest accounts can't send photos or files."),
  Create Account… (default) and Not Now. Context menus leave such items out.
- A guest's failed join and a room that stops allowing guests (ES 1.4.7): the
  failure line under the room's preview or invite reads "This room doesn't
  allow guests." or "example.org can't reach this room from a guest account.",
  with Create Account…; an invite keeps its Decline. A room whose server ended
  the guest's membership because it no longer allows guests (a leave in the
  guest's own name) stays in the list as left, with the line "This room no
  longer allows guests." and Create Account… where a member's line would be;
  a guest someone removed keeps the member's removal line and its reason.
- Remove Guest Account… (Settings > Accounts): an alert sheet, "Remove this
  guest account?", the sentence that it can't be signed into again, a "Leave
  conversations" checkbox (on by default, for a signed-in guest) with the
  line "Other people will see that you left.", Remove (destructive) and
  Cancel (default). For a guest whose upgrade is unresolved (interrupted, or
  ended with its result unknown) the sentence is "If example.org already
  created your account, you can still sign in as @p77w6be7nt:example.org with
  the password you chose. Otherwise this guest account can't be signed into
  again." and there is no checkbox. While Create an Account is still working,
  Remove Guest Account… is disabled with the help text "Creating your
  account…".
- Old guest session (a guest a full account on this Mac replaced, ES 1.4.7):
  listed under that account's "Old session data" in Settings > Accounts as
  "Old guest session", with Remove… only; its alert sheet reads "This removes the old guest
  session's data from this Mac. Your account @p77w6be7nt:example.org is not
  affected.", lists the keys at risk like any old session, and has no
  checkbox. The account's sessions list shows the old device once as an old
  session of this Mac, with Remove (asks for the password) and Not Now.
- A guest invites, removes and bans people with the same sheets and menu
  items as anyone (ES 1.4.7); only what needs an upload or a full account's
  routes shows the "Needs a full account" sheet. When a guest adds someone on
  another server, the person's row in the invite sheet (Add) shows a
  secondary-text line: "Invitations from a guest account may not reach people
  on other servers. A full account can invite them reliably." It is a hint,
  not an error: no icon, no red, and Invite stays enabled.
- A guest turning a room's guest access off gets an alert first: "Stop
  Allowing Guests?", "Everyone using a guest account, including you, will
  leave this room. You'll need a full account to join it again.", Stop
  Allowing Guests (destructive) and Cancel (default).
- Finish creating your account (a guest whose upgrade was interrupted): the
  re-authentication sheet with "Finish creating your account", the password
  field and Sign In; a refused password asks again; Remove Guest Account…
  sits at the sheet's leading edge.
- UIA prompts and the retired-device sheet as MAP §22.

States: discovery failed ("Couldn't find a Matrix server at example.org."
under the field); wrong password (the field shakes only without Reduce Motion,
and "The password is incorrect." under it); offline ("You're offline. Connect
to the internet to sign in."); server unsupported. VoiceOver: each page's
title is the window title; errors are announced. Checks: render of every
`SignInState`; OAuth flow unchanged (ES-S1 in W13.2).

### 3.23 First run

No capture [R].

In the sign-in window after the account exists, one page each, every page
skippable with "Not Now" or "Skip for Now" (leading) and the primary action
(trailing): Verify This Mac (only with other devices); Keep Your Messages Safe
(recovery key, only without recovery); Get Notified (explains, then the system
permission prompt and the Login Items step, each explained first); Done. A
skipped step becomes a tier-2 footer line or a Settings badge. The main window
opens behind with skeleton rows (never a blocking progress screen). Checks:
render of each page; skipping each leaves the right footer line.

### 3.24 Settings window

References: 45a (structure and form style only; its options are iMessage's).

- `NSTabViewController` with `tabStyle = .toolbar`, one `NSTabViewItem` per
  pane with its symbol and label; the selected pane's symbol and label take the
  accent colour on a rounded highlight, as the system draws it [M 45a]. Each
  pane hosts a SwiftUI form [C18] in `NSHostingController` with
  `sizingOptions = [.preferredContentSize]`, so the window is 600 pt wide and
  resizes its height per pane. The title follows the pane; the zoom button is
  disabled; the window restores the last pane; ⌘, opens it; no settings button
  in the main window (HIG settings). A round Help button sits at the bottom
  trailing corner of each pane [M 45a], opening Fabric Help at that pane.
- The window draws no line under its pane toolbar
  (`titlebarSeparatorStyle = .none`) [M 45a]. Unselected panes show their
  symbol and label in the system's secondary colour (#A2A1A5 and #969599 in
  45a), never dimmed as if disabled; the selected pane takes the accent on
  its rounded highlight. Fabric sets nothing for this; the render emulates it
  (5.4).
- Classic form geometry [M 45a, 600 pt window]: labels end in colons and are
  right-aligned on a column whose trailing edge is 196.5 pt from the window's
  leading edge; controls start 8.5 pt after it, at 205 pt. Text fields,
  pop-up buttons and full-width push buttons share one 238 pt column width
  (205 to 443 pt). Checkbox rows are 30 pt apart; a pop-up row 33 pt.
  Sections are divided by one separator across the window, inset 20 pt at
  each end, with 18 pt above and below; there are no inset hairlines between
  rows. A SwiftUI menu `Picker` sizes itself to its content on macOS and
  ignores a wider frame, so pop-ups are `NSPopUpButton`s (in SwiftUI through
  an `NSViewRepresentable` whose `sizeThatFits` returns the column width), and
  labels sit in a fixed-width trailing-aligned column rather than
  `.formStyle(.columns)`, whose label column follows each form's own labels
  and cannot share one edge across separated sections.
- Pane style (D13): Messages' classic form by default, the grouped form as the
  checkpoint 1 alternative. Contents follow MAP §24's table (General,
  Accounts, Notifications, Privacy & Security, Media, Calls, Storage,
  Advanced), with these Fabric rows:
  - General: Text size: a seven-step slider with tick marks and a small and a
    large "A" at its ends, thumb on the middle step by default [M 45a] (D36);
    Send read receipts (checkbox, help text: also controls typing
    notifications) [D17]; Return key behaviour; Show joins and leaves
    (default); Link previews in unencrypted conversations (ES 1.5.8); display
    density (Standard, Compact).
  - Privacy & Security: Allow invitations (checkbox, `invite_permission.md`:
    off sets the default action to block); Blocked People (the
    `ignore_users.md` list); encryption, recovery and devices [S14].
  - Accounts: a Mail-style list (avatar, name, ID) with + and − under it on
    the left (200 pt), the selected account's form on the right; presence
    ("Show when I'm online", `presence.md`). A guest's row reads "Guest" under its name;
    its form has Create Account…, the display name, this Mac's device name
    and Remove Guest Account…, and rows that need a full account are disabled
    with their sentence as help text (ES 1.4.7).
  `SettingsPane.appearance` becomes `.general`.

States: loading values (rows disabled for at most one frame, then filled);
background delivery needs approval (a row with "Allow in Login Items…" and the
tier-2 glyph); permission denied (a row with "Open System Settings…").
VoiceOver: panes are toolbar buttons with their names. Checks: tab style,
title, restoration, width 600 (M68), seven slider steps; lint ES4; renders of
every pane in both D13 styles for checkpoint 1; optional XCUI audit (ES-S7).

### 3.25 Calls

No capture; FaceTime (LANG §12.2) [R].

- Video call window: `NSWindow` with `.fullSizeContentView`, transparent
  titlebar, remote video filling it (`RTCMTLNSVideoView`, aspect fill); a
  clear-glass capsule at the top leading corner with a 20 pt avatar and the
  name; the self view at the bottom leading corner (`callSelfView`,
  `selfViewRadius`); at the bottom trailing corner a row of 44 pt circles in
  one `NSGlassEffectContainerView`: microphone and camera (white circles with
  `mic.fill` in `systemOrange` and `video.fill` in `systemGreen` while on;
  clear glass with `mic.slash.fill` and `video.slash.fill` while off), screen
  share (`rectangle.on.rectangle`, with CR-W11-5's availability rule), more
  (`ellipsis`, the device menu), End (`xmark` on `callEnd`).
- Controls and the name capsule hide after 3 s without pointer movement, and
  stay while VoiceOver or Full Keyboard Access runs or a menu is open.
- Audio call: a window 360 × 420 with the 96 pt avatar, name in 22 bold,
  status ("Calling…", "Connecting…", "12:04") in 13 secondary, and the same
  control row centred.
- In-app ring mirror: a glass panel at the top trailing edge of the screen,
  360 × 72, avatar 40, "Alice Chen" and "Video Call" in two lines, Decline (red
  circle `phone.down.fill`) and Accept (green circle `video.fill` or
  `phone.fill`).
- Calls exist only in conversations with exactly two members
  (`voip_events.md`); elsewhere no call control is drawn.
- Ended: the window keeps the end reason and Call Back until closed.
- Transcript call events: [C11].

Checks: `callWindowControlsAreLabelledAndActionable` unchanged; controls
auto-hide rules; render with a still image in place of the video view (Metal
views do not draw into `cacheDisplay`).

### 3.26 Media and gallery

References: 27e, 27f, 27g, 28, 34a.

- Click or Space on media opens Quick Look (`QLPreviewPanel`, ES's Quick Look
  window, CR-W11-2) with its own title bar: the file's kind as the title
  ("Photo"), share, full screen and "Open with Preview" [M 28]; for a stack
  [C25] or the gallery, previous and next arrows and the index-sheet button
  [M 27f]. Arrow keys move through the items.
- The gallery is the Details Photos and Documents tabs [S13]; a stack's grid is
  [C25]. There is no separate gallery window (Messages has none).
- Files open in their default app through the decrypted temporary copy (ES
  1.5.9) with Save… and drag-out.

Checks: `galleryShowsExactlyUnredactedFilesAndEvictsRedacted` unchanged;
Quick Look item order for stacks and tabs; renders.

### 3.27 Notifications

No capture (system UI).

- Communication notifications when the check of question Q2 passes: the
  poster donates an `INSendMessageIntent` per message (sender `INPerson` with
  the avatar as `INImage`, `speakableGroupName` for groups,
  `conversationIdentifier` = room ID) and posts
  `UNNotificationContent.updating(from:)`. Otherwise the current notifications
  stay with the same text.
- Title: the conversation name (sender for DMs); subtitle: the sender in
  groups, and the account when there are several; body: the preview per PN's
  privacy level.
- Actions per category follow the HIG: drop "Open" from `responseNotSent`,
  `health` and `quarantinedActivity`; keep Reply and Mark as Read, Accept and
  Decline, Call Back, Verify and Ignore.

Checks: content and action table tests with the recording presenter; PN
suites unchanged.

### 3.28 Dock

- Badge: PN's `DockBadge.value` through `NSDockTile.badgeLabel`, unchanged.
- Dock menu (`applicationDockMenu(_:)`): a "Mentions" section header, up to
  five conversations with mentions, separator, New Message.

### 3.29 Menus and keyboard

References: the menu bar in 10a, 12 and 24a (Messages, File, Edit, View,
Conversation, Format, Window, Help).

Menu bar in Messages' order:

| Menu | Items and keys |
|------|----------------|
| Fabric | About Fabric, Settings… ⌘,, Services, Hide Fabric ⌘H, Hide Others ⌥⌘H, Show All, Quit Fabric ⌘Q |
| File | New Message ⌘N, New Group or Room… ⇧⌘N, Create Space…, Browse Public Rooms… ⌘J, Close Window ⌘W, Print… ⌘P |
| Edit | Undo, Redo, Cut, Copy, Paste, Paste and Match Style ⌥⇧⌘V, Paste as Formatted Markdown, Delete, Select All, Find (Search ⌘F, Find in Conversation ⌥⌘F, Find Next ⌘G, Find Previous ⇧⌘G, Use Selection for Find without a key [D16]), Spelling and Grammar, Substitutions, Speech, Emoji & Symbols ⌃⌘Space |
| View | Show Sidebar ⌃⌘S, Show Details ⌥⌘I, Messages ⌃⌘1, spaces ⌃⌘2 to ⌃⌘6, Unread ⌃⌘7, People ⌃⌘8, Use Compact Rows, Show Times, Show Joins and Leaves, Bigger ⌘+, Smaller ⌘−, Actual Size, Enter Full Screen ⌃⌘F |
| Conversation | Reply… ⌘R, Reply in Thread… ⇧⌘R, Tapback… ⌘T, Edit Last Message ⌘E, Mark as Read or Unread ⇧⌘U, Hide Alerts ⌥⌘M, Pin, Start Video Call, Start Voice Call, Next Conversation ⌃Tab, Previous Conversation ⌃⇧Tab, Next Unread ⌥⇧↓, Previous Unread ⌥⇧↑, Go to Pinned 1 to 9 ⌘1 to ⌘9, First Unpinned ⌥⌘1, Jump to Latest ⌘↓, Jump to First Unread ⇧PageUp, Back ⌘[, Forward ⌘], Verify Alice…, Leave Conversation… |
| Format | Bold ⌘B, Italic ⌘I, Underline ⌘U, Strikethrough ⇧⌘X, Add Link… ⌘K, Inline Code ⌥⌘K, Quote, Bulleted List, Numbered List, Code Block |
| Window | Minimize ⌘M, Zoom, Fabric ⌘0, Call Window, Bring All to Front |
| Help | Fabric Help, Export Logs…, Report a Problem… |

The Go and Room menus of ES go; their items move as listed. ⌥⌘R, ⇧⌘M and ⇧⌘T
are freed. There is no New Window item and no Open in New Window (untraced,
section 1.4). Menu item images stay automatic (hidden on macOS 27) except the
groups of section 2.8. Every item maps to a row of the trace table (1.5).

Ownership (section 4.3): W14.3 builds the whole menu bar in wave B. Every item
sends a selector declared in `FabricMenuActions` (a protocol in
`Sources/FabricUI/Menus/`); until a wave-C package registers a responder for
it, `validateMenuItem(_:)` in the shell returns false, so the item is visible
and disabled. Each wave-C package implements its selectors in its own
responders. W14.3's `mainMenuFollowsTheSpecTable` checks titles, keys, order,
selectors and the trace mapping; W14.15's `everyMenuItemIsReachableAndEnabled`
checks the responder chain once every package is in.

Checks: the ES menu test, updated by CR-W14-6: unique key equivalents, none
reserved, the standard text-system equivalents bound to their standard actions
except ⌘F (Search) and ⌘E (Edit Last Message).

### 3.30 Alerts, sheets and confirmations

References: 43.

- `NSAlert` as a sheet on its window, which macOS 27 draws as in 43: a
  left-aligned bold title, the informative text, and two equal-width capsule
  buttons with the default (accent) one trailing [M 43]. The title states the
  situation; the informative text only when needed; destructive buttons named
  by their action with `hasDestructiveAction = true`; "Don't ask again" as
  `showsSuppressionButton`.
- Wording per MAP §30: Leave "Climbing Club"?; Unsend this message for
  everyone?; End this poll?; the quit sheet "Fabric can't notify you while
  it's closed" with one row per reason and its fix button; Report Message
  (reason pop-up, text, Cancel, Report, then a thank-you sentence); Export Logs
  as a save panel with an accessory sentence; destructive consents name the
  consequence and only their button constructs the consent (ES
  DestructiveConsent).

Checks: `alertButtonsFollowTheHIGOrder` over every alert the code builds;
renders.

Alerts W14.10 adds (CR-W14-19):

- A refused leave or decline (`server_notices.md`): when the server refuses
  `/leave`, an alert sheet on the main window titled Can't Leave "Server
  Notices" (the conversation's name) with one OK button. For
  `M_CANNOT_LEAVE_SERVER_NOTICE_ROOM` the informative text reads "Your
  server uses this conversation for notices about your account."; for any
  other refusal it is the `RoomAdminCopy` sentence for the error. Declining
  an invitation that is refused reads Can't Decline "Server Notices" with
  the same text. The conversation stays in the list and stays selected:
  queueing the leave no longer clears the shown room or the inspector (W14.3's
  window commands, CR-W14-19), which clear only once the leave is
  confirmed. Leave this Conversation stays offered in the server notices
  room (tag `m.server_notice`), because `server_notices.md` says servers
  should not prevent leaving it after joining; the alert explains a server
  that does. Declining is different: the spec says the invitation can't be
  rejected and an attempt "must result in a
  `M_CANNOT_LEAVE_SERVER_NOTICE_ROOM` error", so an invitation whose room
  is known to carry the `m.server_notice` tag shows no Decline (W14.7's
  [C14] invite bar leaves it out, CR-W14-19). Sync
  carries no room account data for invitations, so the tag is usually
  unknown at that point; then Decline is offered and the alert covers the
  refusal.
- Delete the address #climbing:example.org?, Block example.org?, Stop Using
  policy.example.org?, Delete the pack "Cats"? and Lower Your Own Role?, with
  the wording of [S18], each with its destructive button trailing.

Checks: `refusedLeaveKeepsTheConversationAndExplains` (production window,
scripted 403 `M_CANNOT_LEAVE_SERVER_NOTICE_ROOM` on `/leave` and on declining
an invitation, and a 403 `M_FORBIDDEN`; the selection and the inspector
stay through W14.3's queued-leave change); these alerts in
`alertButtonsFollowTheHIGOrder`. W14.7 checks the absent Decline
(`serverNoticeInvitationWithKnownTagHasNoDecline`: an invited room whose
`m.server_notice` tag is known offers Join and no Decline; with the tag
unknown, Decline is offered; CR-W14-19).

### 3.31 Empty, loading and error states

References: 40, 44.

MAP §31's table is binding, using [C21] (D33): in the transcript pane,
text-only states: No Conversation Selected (title only), "N Conversations
Selected" style titles where several rows are selected, store cannot open
(BannerCopy's sentence and its actions as small buttons); in the sidebar,
symbol states: No Conversations (New Message and Browse Public Rooms buttons),
empty filters, no search results; loading skeletons; members partial.

### 3.32 Accessibility shape

ES 1.8.9 stands. The additions of MAP §32 are binding: labels start with the
sender ("You" for own), then time, text, edit, reactions and state; status,
reactions and "N Replies" are actions of the message, not separate stops;
unread marks and seals are in labels; the reply overlay, the edit field and the
tapback picker are modal groups that return focus where they opened; Reduce
Transparency and Increase Contrast as section 3.0.

## 4. Implementation phase

### 4.1 Place in the plan

The order is:

```
W13.1 engine and agent hardening (revised, 4.6), W12.5 creation recovery,
retired-store salvage and held verifications, then W12.4 guest accounts (PLAN;
owner decision 13)
   │
   ▼
owner checkpoint 1 (5.7; approved 2026-10-09)
   │
   ▼
W14.0 prototype checks P1 to P7 and P9 to P11 (4.2)
   │
   ▼
W14 wave A: W14.1 design system ─┬─ W14.2 verification harness
   │                              │
   ▼                              ▼
W14 wave B: W14.3 window shell, toolbar, menus, focus ─┬─ W14.14 notifications and Dock
   │
   ▼
W14 wave C: W14.4, W14.5, W14.7 to W14.13 in parallel (nine packages);
            W14.6 starts when W14.5 and W14.7 are done
   │
   ▼
W14 wave D: W14.15 integration, critic loop, owner checkpoint 2
   │
   ▼
W15 test strength (PLAN wave 15)
   │
   ▼
W13.2 UI-dependent final gates (new, 4.6)
```

W13.2 depends on W14.15 and wave 15, so it runs last although its number is
lower. The plan runner executes packages as a dependency graph, and wave
numbers name packages rather than order them. PLAN's "Dependencies" rule gets
one sentence: "W13.2 depends on waves 14 and 15; it keeps its number because it
holds the final gates that W13 started." At most ten packages run at once, the
standing limit. Wave 14 adds no engine work: its packages may change
FabricPresentation view models and FabricUI, FabricAppRole and FabricPlatform
presentation code, and request the few data-side changes of 4.5 as change
records.

The owner's earlier rule holds: no UI polish lands in any package before
wave 14.

### 4.2 Shell layout

The sidebar divider snaps at the compact threshold. A bottom split-item accessory supplies its own content inset. Offscreen glass uses an opaque fallback. Enable the floating layout while the production window passes the geometry and contrast checks in section 2.9.12, including sidebar transitions and full screen.

### 4.3 Packages

Rules for every W14 package, in addition to PLAN §0:

- Each package owns the tests of the sources it owns: test files whose subject
  is in its folders, and new test folders named after those folders.
- String keys, `Package.swift` rows, lint rules, allowlist entries and
  `scripts/test.sh` suites are requested from the orchestrator, as every
  earlier wave did ("Apply W1x.y package requests").
- Every package's Done includes: its surfaces' renders in the matrix of 5.3,
  the rubric of 5.6 with no blocker and no major, the audits of 5.5 clean for
  its views, lint, a release build with warnings as errors, and the ES benches
  its row names within budget.
- A token changes only in W14.1 (or W14.15 later), never in a surface package.
  A token with an [M] source changes only with a new row in section 2.12.

| ID | Title and goal | Owns | Depends on | Tier | Acceptance checks |
|----|----------------|------|-----------|------|-------------------|
| W14.1 | Design system: the tokens of sections 2.2 to 2.10, `DisplayOptions`, `TranscriptScale`, `BubblePalette`, `TapbackGlyphRenderer`, components C1, C3, C5, C15, C18 (wrappers), C20 and C21, the relative-time styles of C4 and C7, the reference measurement data of 2.12, and a component gallery renderer that draws every component in every state | `Sources/FabricUI/Design/` (new), `Sources/FabricUI/Forms/FormHosting.swift`, `Sources/FabricPresentation/Formatting/`, `Tests/FabricDesignTests/Fixtures/ReferenceMeasurements.json` | W14.0 | opus | `designTokensMatchTheSpecTables`; `tokensMatchReferenceMeasurements`; `referenceMeasurementsReproduceFromOwnerCaptures` (opt-in); `colourRolesResolveInFourAppearances`; `lightValuesAreSystemDefinitions` (every role's light value is an AppKit colour or a listed ChatKit value); `textPairsMeetContrast` (exemptions exactly D24's list); `sentFillFollowsTheSpanModel`; `oneLineBubbleIsThirtyTwoPointsAtDefaultScale`; `onlyTheLastBubbleOfARunHasATail`; `tailStaysInsideTheBodyWidth`; `bubbleWidthNeverExceedsTheMaximum`; `rightToLeftMirrorsSides`; `tailPathMatchesFrozenPoints`; `monogramInitialsFollowTheRules`; `monogramGradientMatchesReference`; `roomMonogramColourIsStableAcrossRuns`; `timeLinesFollowTheRules` and `relativeTimesFollowMessagesRules` (en_US, de_DE, ja_JP, ar_EG, fixed clock and zone); `transcriptScaleHasSevenStepsWithThirteenInTheMiddle`; `displayOptionsReachFabricDrawing`; `componentGalleryRendersEveryStateInFourAppearances`; ES-B8 `layout.measure` within budget; the requested lint rule (no literal colour, font size or symbol name for a role of section 2 outside `Design/`) passes on the whole tree |
| W14.2 | Verification harness: `DesignScene` (the production `AppComposition` over a real transport to tuwunel), the design corpus, the render matrix runner with sidecars and sRGB output, the audits of 5.5, the critic packet builder with the reference mapping of 5.6 | `Tests/FabricDesignTests/` (new target, except the W14.1 fixture), `Sources/FabricTestHarness/Design/` (new), `Tests/Peers/design/` (new), `scripts/design-renders.sh` (new) | W13.1 | opus | `designCorpusSeedsEveryListedState`; `rendersAreSRGBAndWindowsNeverShow`; `renderOfTodaysWindowIsNotBlank`; `contrastSamplerFlagsTheDarkModeTextBug`; `glassAuditFlagsGlassInContent`; `customViewAuditFlagsUnlistedViews`; `featureAuditFlagsExcludedItems` (a fixture with a Send Later menu item fails); `sidecarRecordsFramesColoursAndLabels`; `motionRecorderSeesOnlyOpacityUnderReduceMotion`; `criticPacketNeverIncludesOwnerCapturesInTheRepository` (packets reference capture paths outside the repository only); `renderRunStopsEveryProcessItStarted` |
| W14.3 | Window shell: window chrome, split items with the resizing inspector, toolbar and title chip (P1's outcome), content-pane slots, narrow sidebar snap, the whole menu bar of [S29] with `FabricMenuActions` and stub validation, focus owners of CR-W14-5 | `Sources/FabricAppRole/Window/` (except the two files W14.13 takes), `Sources/FabricUI/Shell/` (new), `Sources/FabricUI/Menus/`, `Sources/FabricUI/Focus/` | W14.1, W14.2 | opus | `mainWindowChromeMatchesMessages`; `toolbarGeometryMatchesReference`; `splitItemsAreSidebarContentInspector`; `detailsPanelResizesTheTranscript`; `sidebarSnapsToNarrowBelow220`; `titleChipGeometryMatchesReference`; `titleChipTakesClicksInItsOverhang`; `titleChipHasOneGlassLayer`; `contentPaneSlotsHostComposerCardAndOverlay`; `mainMenuFollowsTheSpecTable` (titles, keys, order, selectors and trace rows; items without a registered responder are disabled, not missing); `commandFFocusesSidebarSearchInsideTheShortcut`; `overlayComposerFocusIsRestoredOnClose`; `windowTitleIsTheConversationName`; ES-B1 `app.coldLaunch`, `firstFrameMakesZeroRequestsAndZeroDecryptCalls` (C83, C74) and ES-B2 within budget; renders of [S3] at three sizes, light and dark |
| W14.4 | Sidebar: conversation rows, the height cache, pinned grid, Filter menu and spaces, sidebar search with suggestions and results, Low Priority, narrow and compact rows, the accounts section | `Sources/FabricUI/RoomList/` (except `MemberListViewController.swift`), `Sources/FabricUI/Focus/QuickSwitcher.swift` (removed), `Sources/FabricPresentation/RoomList/`, `Sources/FabricPresentation/Search/` | W14.3 | opus | `conversationRowGeometryMatchesReference`; `heightOfRowIsACacheLookup`; `rowLabelsCarryCountsAndState`; `everySwipeActionHasAMenuItemAndAKey`; `pinnedGridCentresPartialLines`; `pinnedGridHoldsNineInTagOrder`; `dragToGridPinsAndDragOutUnpins`; `filterMenuFollowsMessagesShape`; `filterButtonNeverShowsTheScope`; `twoHundredSpacesKeepTheMenuShort`; `outOfScopeMentionMarksTheFilterItem`; `searchHasNoFilterChips`; `searchSuggestionsShowRecentsAndPhotos`; `messageResultsAreMiniBubbles`; `twentyFastKeysAfterCommandFAllReachSidebarSearch`; kept unchanged: `focusedRowSurvivesReorderAndWindowShift` (C102, R1-P16), `mouseSelectedRoomKeepsListUnfrozenAndReorders` (R2-PERFORMANCE-14), `roomListRendersEachCommittedSkeletonSegment` (R2-PERFORMANCE-09), filter under one frame for 5,000 rooms (SEARCH-06/07); ES-B11 within budget; renders of [S4], [S5], [S6], [S15] rows, [S19] menu |
| W14.5 | Transcript core: bubbles and runs, content kinds of C6 (text, code, media, stickers, files, audio, location, link cards), date lines, the conversation header and room intro, status lines and receipts, typing, sending states, decryption and authenticity states, identity cards, system events and removal lines, the read marker, floating buttons | `Sources/FabricUI/Timeline/` (except `Timeline/Interactions/`), `Sources/FabricUI/Accessibility/`, `Sources/FabricPresentation/Timeline/`, `Sources/FabricPresentation/Layout/` | W14.3 | opus | `bubbleRowsMatchTheReferenceGeometry`; `runsBreakWhereTheSpecSays`; `lullInsertsATimeLine`; `everyEventHasATimeLine`; `sentBubbleFillFollowsScrollPosition`; `plainBubblesInRoomsWithoutEncryption`; `sentFileAndLinkCardsAreNeutral`; `conversationHeaderShowsAddressAndLock`; `removalIsAnEventLine`; `receiptChangesDoNotRelayoutRows` (PERF-15); `everyOutgoingPhaseRendersItsRow` ([S12] table); `identityChangeCardSitsAtThePointOfChange`; `reduceMotionLeavesOnlyOpacityAnimations`; kept unchanged: `accessibilityAuditFindsLabelsAndActionsOnEveryRow`, `messageFloodStaysWithinAnnouncementLimit`, `focusedRowSurvivesReorderAndWindowShift` (C102, R1-P16), `catchUpOf500MessagesShowsLatestWithGapThenFillsInOrder` (C53), `fuzzCorpusOf10000EventsRendersEveryRow` (C97), `idleUserIsNotFocusedThroughRealPublisher` (C5); ES-B2, ES-B3, ES-B4, ES-B6, ES-B8, ES-B11, ES-B13, ES-B14 within budget; renders of [S7] header, [S8], [S10], [S12], [S14] transcript parts, [S15] intro |
| W14.6 | Transcript interactions: the message menu with palette rows (C9), tapback clusters, picker and attribution, reply connectors, quotes and counts (C10), the reply overlay for replies and threads (C27), edit in place and edit history (C26), polls with the editor and Poll Details (C24), photo stacks and the photo grid (C25), popovers (C22) | `Sources/FabricUI/Timeline/Interactions/` (new), `Sources/FabricUI/Threads/` (new), `Sources/FabricPresentation/Threads/`, `Sources/FabricPresentation/Polls/` (new) | W14.5, W14.7 | opus | `messageMenuFollowsMessagesOrder`; `paletteRowsHoldClassicsThenRecents`; `recentRowFollowsRecentEmojiAccountData`; `tapbackClusterPlacementAndOrder`; `tapbackPickerKeysOneToSix`; `pickerDimsAndShowsAttribution`; `richReplyOpensOverlayAndClosesAfterSend`; `threadReplyKeepsTheOverlayOpen`; `overlayUsesTheFullTranscriptWidth`; `connectorAndQuoteFollowAdjacency`; `editFieldReplacesTheBubbleInPlace`; `editHistoryExpandsInline`; `pollWidthsFollowVoteShare`; `pollHasNoAddChoice`; `undisclosedPollHidesVotersUntilEnded`; `pollDetailsListsVotersAndNoVotes`; `photoStackGroupingRule`; `photoGridOpensAndReturns`; `reduceTransparencyMakesOverlaysOpaque`; `threadNotificationOpensTheOverlay`; ES-B20 within budget; renders of [S8.4], [S8.5], [S9], polls, stacks and editing |
| W14.7 | Composer: the glass capsule, Add menu, sticker picker, placeholders, draft previews inside the field, notice line, autocomplete look, replacement bars, the overlay composer mode | `Sources/FabricUI/Composer/`, `Sources/FabricPresentation/Composer/` | W14.3 | opus | `composerIsOneGlassGroupOfThree`; `composerGeometryMatchesReference` (M52); `composerGrowsToEightLinesThenScrolls`; `draftPreviewsGrowTheFieldTo300`; `addMenuHasExactlyFabricItems`; `stickerPickerHasOneTabPerPack`; `placeholderFollowsRoomEncryption`; `composerHasNoRecordButton`; `replacementBarPerSituation` (C14 table); kept unchanged: `imeCompositionIsNeverSentOrTransformed` (C103), `returnDuringMarkedTextCommitsAndDoesNotSend`, `composerKeepsTextWhenInboxReportsDiskFull` (C54); ES-B5 and ES-B6 within budget; renders of [S11] |
| W14.8 | Details panel: the inspector column, group, person and space content, member grid and full list, threads and pinned lists, Photos and Documents tabs, Change Name and Photo | `Sources/FabricUI/Details/` (new), `Sources/FabricUI/RoomList/MemberListViewController.swift`, `Sources/FabricPresentation/Members/` | W14.3 | opus | `detailsContentPerKind`; `detailsGeometryMatchesReference` (M53 to M59); `memberGridComesBeforeTheSwitches`; `memberGridShowsEightThenShowAll`; `detailsTabsAreInfoPhotosDocuments`; `photosTabIsThreeColumnsWithBottomBar`; `hideAlertsMapsToPushRules`; `groupsShowNoCallCircles`; `fiveThousandMembersScrollWithinFrameBudget`; kept unchanged: `partialMemberListIsLabelledPartial`; panel key-view loop and accessibility audit; renders of [S13] per kind and tab |
| W14.9 | Settings window: toolbar panes, every pane in Messages' classic form (D13, owner decision 4), Accounts in Mail's layout, devices list, text size, read receipts, invitations | `Sources/FabricUI/Forms/Settings/`, `Sources/FabricUI/Forms/Notifications/`, `Sources/FabricUI/Forms/Storage/`, `Sources/FabricUI/Forms/Sessions/`, `Sources/FabricUI/Forms/Advanced/`, `Sources/FabricPresentation/Settings/` (except `HealthBanner.swift`), `Sources/FabricPresentation/Navigation/Destination.swift` | W14.3 | sonnet | `settingsWindowUsesToolbarPanes` (tab style, title per pane, zoom disabled, last pane restored, width 600); `everyPaneUsesTheClassicFormStyle`; `textSizeSliderHasSevenSteps`; `sendReadReceiptsAlsoControlsTyping` (D17); `allowInvitationsWritesInvitePermission`; lint ES4; renders of [S24] every pane; ES-S7's SwiftUI audit recorded when run |
| W14.10 | Conversation forms: the New Message "To:" capsule and suggestions, New Group or Room, Add, Room Settings, Change Name and Photo sheet contents, public rooms and space browser, report, leave and encryption alerts; the room preview content pane [S15] over `RoomPreviewModel` in W14.3's content-pane slot, with W14.5's room intro and preview rule [C23] and transcript rows dimmed to 60 percent and read-only, and W14.7's [C14] bar with its join conditions; and the additions of DESIGN 3.15 to 3.18, 3.21 and 3.30 (CR-W14-19: preview and peek, directory join rules and networks, space management, join rules by room version, co-creators, email and phone invites with the identity server choice and terms, `action=chat` links, addresses and directory visibility, history footers, permissions and roles, banned people, server ACL, policy server, image packs, room version advice and upgrades, room photo, account limits, refused leaves), each offered only where its server or room fact allows it (owner decision 15); the entries CR-W14-19 assigns to W14.3, W14.7, W14.8 and W14.9 are built and checked there, among them W14.8's Asked to Join group in the member list | `Sources/FabricUI/Forms/Rooms/`, `Sources/FabricUI/Compose/` (new), `Sources/FabricPresentation/Directory/` | W14.3, W14.5 (the room intro and preview rule [C23] the preview pane shows), W14.7 (the [C14] bar and its join conditions), W14.9 (the `chat` destination), and the W2.1, W2.3, W2.6, W5.3, W7.1, W12.1 and W12.2 repairs whose headless paths its surfaces call (`RoomCapabilities`, the room photo write, addresses, upgrades, image packs, the identity service, third-party networks, previews, user limits, `action=chat`, refused leaves, the policy-server write of owner decision 16, answer 2) | sonnet | `newMessageReplacesToolbarItemsWithToField`; `toFieldGeometryMatchesReference`; `newMessageCreatesOrReusesTheDirectChat`; `newGroupSheetFieldsAndFooters`; `invitePerPersonResults`; `roomSettingsSectionsAndReadOnlyRows`; `directoryStatesUseTheFederationWording`; `alertButtonsFollowTheHIGOrder` for its alerts (the refused leave and decline, Delete the address, Block the server, Stop Using the policy server, Delete the pack, Lower Your Own Role included); `viewWorldReadableRoomPeeksWithoutJoining`; `worldReadablePreviewShowsDimmedLivePeek`; `closingPreviewStopsFollowing`; `previewOfARoomThatIsNotWorldReadableShowsNoPeek`; `previewFromLinkOffersJoinOnly` (a public room whose history is not world-readable, from a matrix.to link); `previewPaneShowsTheC14BarForItsFacts` (production window over tuwunel through the pane: a version 7 `knock` room offers Ask to Join and sends `POST /knock`, a version 10 `knock_restricted` room offers Join alone to a member of its allowed space, a proxy whose `m.room_versions` lacks 10 gives [C14]'s room-version caption; the pane's bar equals [C14]'s row for the same facts; the rows themselves are W14.7's checks); `previewPaneHandsC14ThePeekedVersion`; `guestPreviewRequestsNoRoomSummary` (a guest on a v1.15 server: no `/room_summary` request, [C14]'s row for the fallback's facts); public rooms and space browser rows show [C14]'s outcome for the room (the headless `DirectoryJoinAction`): `directoryKnockRoomAsksToJoin` (production sheet over tuwunel with fixture 14, Knock Club: the button reads Ask to Join and sending produces `POST /knock`, never `/join`), `inviteOnlyDirectoryRowShowsNoJoin`, `directoryRowWithoutJoinRuleOffersJoin` (spec-minimum proxy profile), `directoryRowMatchesItsPreviewBar` (each reachable [C14] row: the directory and space browser row's button or caption equals the preview bar's for the same room, account and server), `directoryKnockRowFollowsTheSummaryVersion`, `directoryRowWaitsDisabledForItsSummary` (the button drawn disabled while the summary is out, enabled or replaced when it answers or fails), `directoryKnockRowWithUnknownVersionFallsBack`, `directoryAndSpaceBrowserRowsShowTheRoomVersionCaption` (a proxy whose `m.room_versions` lacks 10: the version 10 room's directory and space browser rows show "example.org can't join this conversation", no `/join` or `/knock`), `guestDirectoryRowsReadNoRoomSummary`, `restrictedSpaceBrowserRowJoinsOnlyFromAnAllowedRoom`, `knockRestrictedSpaceBrowserRowOffersJoinToMembers`, `spaceBrowserRowsWithoutVersionFallBackBeforeV1_15` (the proxy advertises v1.14 and strips `room_version` and `allowed_room_ids`: [C14]'s outcomes for unknown facts, no room-version caption, no `/room_summary`); `networkPopUpScopesTheDirectory`; `networksSectionAbsentWithoutBridges`; `findAChannelUsesProtocolFields` (a failing value shows the help text with no red and Find disabled); `findOnAnotherNetworkReturnsMatrixIds` and `findOnAnotherNetworkAbsentWithoutBridges` (FixtureHTTP appservice); `networksAndFindOnAnotherNetworkAbsentForAGuest`; `addConversationsToSpaceAppearsInTheBrowser`, `removeFromSpaceDropsTheRow` and `newRoomInScopeJoinsTheSpace` (production window over tuwunel); `spaceManagementAbsentWithoutPower`; `joinRulePopUpOffersOnlyTheRoomVersionsRules` (v6, v8 and v10 server defaults, a custom default version, the `m.room_versions` capability removed, and default 10 behind a proxy advertising only v1.2); `spaceNamingJoinRulesAbsentWithoutAJoinedSpace`; `askingJoinRuleShowsTheRequestsFooter`; `newRoomInASpaceDefaultsToPeopleInThatSpace`; `newRoomInASpaceFallsBackWithoutRestricted` (default 6 with a space in scope: Only Invited People, the switch on, the footer; no footer without a space scope); `addToSpaceSwitchAbsentWithoutSpaceChildPower`; `restrictedRoomShowsPeopleInItsSpace`; `roomSettingsKeepKnockRestrictedAndAllowList`; `accessJoinRulesFollowTheAdvertisedVersion`; `upgradeLinkInAccessFollowsTheUpgradeOffer` (the footer only when Upgrade Room… is offered and lists a version with the missing rules); `coCreatorOptionOfferedOnlyForVersion12` (the token menu's Co-creator item offered with default 12, absent with default 11 and under the spec-minimum profile, the footer only once someone is ticked); `emailTokenFindsTheBoundPerson`; `unboundEmailInvitesByEmail` (production composition with a FixtureHTTP identity server); `unboundPhoneNumberOffersNoInvitation` (no invitation row, the explanation in its place, no `/invite` and no `/store-invite`); `phoneNumberTokenFindsTheBoundPerson`; `identityServerIsAskedOnceAndStored`; `identityTermsAreAskedOnce` (the default button reads Agree); `noneOnlyLookupWarnsAndWaits`; `lookupNeverRunsWhenIdentityServerIsOff`; `guestEmailAndPhoneTokensExplainAndLookNothingUp` (each token its sentence, no identity server sheet, no `/openid` or identity server request); `addSheetDisablesWhenInvitePowerIsLost`; `chatLinkOpensTheExistingDirectConversation` and `chatLinkWithNoDirectConversationPrefillsNewMessageAndCreatesNothingUntilSend` (production `AppComposition` over tuwunel: no `createRoom` before the send, exactly one after it); `guestChatLinkShowsTheFullAccountSheet`; `roomSettingsRowsReadOnlyWithoutStateLevel`; `roomAddressesSetMainAndAlternatives` and `addressRowsPublishAndRemoveAliases` (production composition over tuwunel, asserting `m.room.canonical_alias` and the directory `PUT` and `DELETE`); `addressPopUpListsOnlyCanonicalAddresses` (the main and alternative addresses only, no `GET /rooms/{roomId}/aliases` while General shows); `localAddressesStartClosedInTheAddressesSheet`; `takenAddressShowsReason` (409 `M_UNKNOWN` from `PUT /directory/room` reads taken, 400 `M_INVALID_PARAM` not valid); `directorySwitchSetsVisibility`; `directorySwitchAbsentWhenVisibilityUnreadable`; `addressesSheetAndDirectoryAbsentForAGuest` (the guest's Address pop-up writes on a v1.2 server and is read-only below it; no Edit Addresses…, no directory switch, no directory request); `historySectionFooterNamesSharedEncryptedHistory`; `permissionsPopUpsWritePowerLevels`; `nameAndPhotoPermissionShowsMixedLevels`; `permissionsPopUpCapsAtOwnLevel`; `peerAtEqualLevelReadOnly`; `selfDemotionAsksFirst`; `version12CreatorsShowAsFixedCreator`; `powerLevelViolationBlocksSave`; `bannedPeopleListsReasonsAndUnbans` (production window: unbanning queues `sync.membership` unban and the person can rejoin; the date reads "on Oct 3" in en_US); `unbanAbsentBelowKickOrBanLevel` (kick 75, ban 50, the user at 50: no Unban; kick 50, ban 75, the user at 50: no Unban; a banned person at the user's own level: no Unban on that row; the user at 75 with kick and ban 50 and the person at 0: Unban offered); `blockedServersAddAndRemoveWriteTheACL` (production window over tuwunel); `firstBlockKeepsEveryOtherServerAllowed` (no ACL, Block evil.org: the written content holds `allow ["*"]` and `deny ["evil.org"]`, and nio on another server still sends); `aclWithoutAllowReadsAsNoServers`; `ownServerCannotBeBlocked`; `policyServerSetShowsTheKeyAndWrites` (the written state holds `via` and the whole `public_keys`, with a second key algorithm kept); `policyServerWithoutAJoinedMemberReadsNotInUse`; `policyServerControlsAbsentBeforeV1_18` (the proxy advertises v1.17: Set… and Remove absent, an existing `m.room.policy` still shown); `imagePackEditorRejectsInvalidShortcodes` (help text and triangle, Save disabled, no red); `savingAPackWritesImagePackState` (production composition); `packEncryptionNoticeOnlyInEncryptedRooms`; `unstableRoomVersionShowsUpgradeAdviceToAdminsOnly`; `roomVersionsCapabilityAbsentShowsNoAdviceAndNoUpgrade`; `upgradeVersionListKeepsEveryOtherVersion` (every offered version but the room's own, older ones included; only the room's own offered gives the explanation); `upgradeSheetCarriesCoCreatorsAndUpgrades` (production window over tuwunel; the field prefilled with every current creator but the user upgrading); `coCreatorsAbsentForVersionsBefore12`; `upgradeCoCreatorsAbsentBeforeV1_16`; `upgradeRoomAbsentWithoutTombstonePowerAndForAGuest`; `changePhotoSheetUploadsAndSetsTheRoomAvatar` (production window: Choose Photo… then Done, and nio reads `m.room.avatar` with the uploaded url); `removePhotoWritesAvatarWithoutUrl` (Remove Photo only while a photo is set); `photoEditHiddenWithoutPower`; `guestChoosePhotoShowsTheFullAccountSheet` (with W14.11); `userLimitErrorsShowLearnMore` (creating a room, joining and inviting, fault-proxy rejections); `refusedLeaveKeepsTheConversationAndExplains` (production window, scripted 403 `M_CANNOT_LEAVE_SERVER_NOTICE_ROOM` on `/leave` and on declining an invitation, and a 403 `M_FORBIDDEN`); kept unchanged: W12.2's `upgradeShowsOneEntryCarriesTagsAndRules`, `aliasJoinNoDuplicateAndJoin504StillJoins`; lint ES4; renders of [S15] preview, peek and a guest's preview, [S16] (knock, waiting, needs-an-invitation, restricted and room-version rows, the network pop-up, Find a Channel with a failing field, Add Conversations), [S17] (join rule pop-up with space tokens and the requests footer, the space-scope fallback, the co-creator token and menu, email suggestion rows, an unbound phone number, a guest's phone token, the identity server sheet with and without the unhashed warning, the terms sheet, Find on Another Network), [S18] (General with the Address pop-up, the Addresses sheet, Access for restricted and knock_restricted rooms and with the upgrade footer, History footers, Permissions with a creator and a Mixed level, Moderation with bans, blocked servers, an ACL without `allow` and a policy server settable, not in use and read-only, Stickers and Emoji and its editor in an encrypted room and with an invalid shortcode, Advanced with the upgrade advice, the sheet and the absent-capability explanation, the photo sheet), [S21] rows it owns and the account-limit line, and [S30] alerts it adds |
| W14.11 | Sign-in, registration, re-authentication, first run, verification sheets, Verify This Mac, recovery key, own devices | `Sources/FabricUI/Auth/`, `Sources/FabricUI/Forms/Security/`, `Sources/FabricUI/Onboarding/` (new), `Sources/FabricPresentation/Security/`, `Sources/FabricPresentation/Session/` | W14.3 | sonnet | `everySignInStateRenders`; `firstRunStepsAreSkippableAndLeaveFooterLines`; `everyVerificationStepRenders`; kept unchanged: `everySecurityActionReachesTypedTerminalUnderInjectedFailures` (UI part), `dismissingDeviceRevokedSheetDeletesNothing` (C59), `keychainUnavailableShowsWaitingStateWithoutSignIn` (C56); lint L14 and ES4; renders of [S14] sheets, [S22], [S23] |
| W14.12 | Calls and media: FaceTime-style call windows, ring mirror, controls hiding, Quick Look for single items, stacks and the gallery tabs | `Sources/FabricUI/Calls/`, `Sources/FabricUI/Media/` | W14.3 | sonnet | `callControlsHideAfterThreeSecondsExceptUnderVoiceOver`; `ringMirrorLayout`; `callsOnlyInTwoMemberConversations`; `quickLookOrderFollowsStackAndTab`; kept unchanged: `callWindowControlsAreLabelledAndActionable`, `galleryShowsExactlyUnredactedFilesAndEvictsRedacted`; renders of [S25] (still image in place of video) and [S26] |
| W14.13 | Status and alerts: the three health tiers, footer lines, tier-3 cards, migration line, quit sheet, export logs, destructive consents, store-unavailable state | `Sources/FabricUI/Forms/Banners/`, `Sources/FabricUI/Forms/Support/`, `Sources/FabricPresentation/Settings/HealthBanner.swift`, `Sources/FabricAppRole/Window/MigrationProgress.swift`, `Sources/FabricAppRole/Window/ExportLogsSheet.swift` | W14.3 | sonnet | `everyBannerFactMapsToItsTier` (MAP §20 table); `atMostOneTierThreeCardPerAccount`; `footerShowsTwoLinesThenMore`; the W11.4 banner tests per `DeliveryProblem`, updated to tiers; kept unchanged: `damagedUiDatabaseKeepsBackgroundDeliveryOffAndDrafts` (R1-IC-15); `alertButtonsFollowTheHIGOrder` for the quit sheet and consents; renders of [S20], [S30], [S31] store state |
| W14.14 | Notifications and Dock: communication notifications behind the Q2 check, actions per the HIG, Dock badge and menu | `Sources/FabricPlatform/Notifications/`, `Sources/FabricAppRole/Dock/` (new), `Sources/FabricAppRole/AppDelegate.swift` | W14.1 | opus | `communicationNotificationsWorkInTheSignedBundle` (opt-in `platform` suite; its result is recorded as a fact and picks the branch); `communicationIntentCarriesSenderAvatarAndConversation` (recording presenter); `notificationActionsFollowTheHIGTable`; `dockMenuListsMentionsThenNewMessage`; the PN suites that use the presenter pass unchanged |
| W14.15 | Integration and final review: the full render matrix, the critic loop, cross-surface fixes, the accessibility and contrast sweep, menu reachability, owner checkpoint 2 | while it runs, any file under `Sources/FabricUI/`, `Sources/FabricAppRole/` and `docs/design/` that a finding names (it is alone in its wave), including the checkpoint 2 entry of `docs/design/approvals.md` | W14.1 to W14.14 | opus | every surface of the matrix passes the rubric with no blocker and no major; every audit of 5.5 clean on the whole matrix; `everyMenuItemIsReachableAndEnabled`; `accessibilityAuditPassesOnEverySurface`; the optional XCUI `swiftUIFormsPassAccessibilityAudit` (ES-S7) run once and its result recorded; ES-B1 to ES-B6, ES-B8, ES-B11, ES-B13, ES-B14 and ES-B20 run once in the bench suite as a smoke check (the gate is W13.2); checkpoint 2 approval recorded in `docs/design/approvals.md` |

W14.6 and W14.5 share the timeline: W14.5 owns the row and layout code and
exposes decoration slots on bubble rows (a top slot for tapback clusters, a
leading slot for connectors and quotes, a replaceable body for edit in place,
a stack item kind); W14.6 fills those slots from `Timeline/Interactions/`
without editing W14.5's files. W14.6 also uses W14.7's composer controller for
the overlay and the edit field, so it starts when both are done.

## 5. Verification

### 5.1 What is checked, and by whom

Every surface is checked without the owner's hands. The checks run in
process: no window is ever shown on screen, no screen is captured, and
nothing asks for a permission (no Screen Recording, no XCUITest except the
optional ES-S7, no Instruments, no notification or keychain prompts). The
owner looks twice, at the two checkpoints of 5.7.

| Layer | Checks | Runs in |
|-------|--------|---------|
| Tokens and components | exact values, the reference measurements of 2.12, geometry, contrast of every role pair | `unit` (W14.1) |
| Surfaces with real data | renders of the matrix in 5.3, with sidecars | `design` suite (W14.2's harness, every W14 package's renders) |
| Structure | the audits of 5.5 over every render's view tree | `design` |
| Behaviour | keyboard, focus, VoiceOver labels and actions, motion keys | `ui` and `design` |
| Performance | the ES benches each package names | `bench`, gated again in W13.2 |
| Look | the vision critic's rubric (5.6) against the owner's Messages captures | per package, then W14.15 over the whole matrix |
| Taste, glass and vibrancy on a real screen | owner checkpoints 1 and 2 | 5.7 |

### 5.2 The design corpus: real synced data

`DesignScene` (W14.2) builds the production app role as ES's `AppScene` does
(production `AppComposition`, `AppProcess`, runtime, stores, launch path,
`InterfaceParts(presentation: .offscreen, ...)`, a memory keychain, a quiet
presenter), with one difference: the transport is the real FabricNet
transport to a local tuwunel behind the fault proxy, so every message on
screen came through Fabric's sign-in, sync, decryption and send paths. The
account signs in through `SignInModel` with a password. Peers are matrix-nio
processes (`Tests/Peers/design/`, over the existing JSON-lines peer), with
end-to-end encryption on.

The harness injects production constants: `TranscriptRules.lullInterval`
becomes 2 s (the corpus pauses 3 s where it wants a date line),
`TranscriptRules.photoStackWindow` stays 60 s, and
`RoomListRules.quietMemberThreshold` becomes 50 (so the 60-member public room
arrives with Hide Alerts on). For labels such as "Yesterday" and weekday names,
renders of the same data are repeated with the presentation clock advanced by
one, three and ten days.

| # | Content | Made by | Shows |
|---|---------|---------|-------|
| 1 | Accounts: Omar Abdulla (`@me`), Alice Chen, Bob Martinez, Priya Nair, Sam Taylor, Mallory Quinn, Release Bot, 60 members `m01` to `m60`, and a second Fabric account "Omar (Work)" | harness registration (raw UIA) | names, monograms, composites, two accounts |
| 2 | DM with Alice: encrypted, verified (SAS between Fabric and Alice's nio device), 20 messages in runs, a photo, own last message read by Alice | nio and Fabric's composer | verified seal, Read 9:41 AM, gradient over a full transcript |
| 3 | DM with Bob: encrypted, unverified; Bob typing; own last message rejected by the fault proxy (403) | nio, fault proxy | typing bubble, Not Delivered, red icon menu |
| 4 | Design Review: encrypted group of 5, runs, an adjacent rich reply and one ten messages after its original, a thread of 5 replies with 1 unread, reactions (own heart, three thumbs up, ‼️, 🎉, a message with 12 reactions of 5 kinds), an own message edited twice, an own unsend and a moderator removal, three photos within 10 s, ten photos within 30 s, a PDF, an audio file with a waveform, a sticker from a room image pack, a location, a code block, a mention of you, an `@room`, an emoji-only message, a lull | nio `send_event` with the relation types, uploads through `raw_request` | most of [S8] to [S10], C24 to C27 |
| 5 | Polls in Design Review: one open with a vote by you, one undisclosed, one ended | nio and Fabric's poll editor | [C24] states |
| 6 | Weekend Climbing: unencrypted group of 4 with a link preview (`previews: .localFixtures`) | nio | green own bubbles, "Not Encrypted", "Unencrypted Message", link card |
| 7 | Fabric Community: unencrypted public room of 60 with joins and leaves and bot notices | nio, harness | large-room rules, collapsed churn, notices, hollow dot, room monogram |
| 8 | Space "Fabric Team" with subspace "Design", three joined rooms and one not joined; twelve further small spaces | nio | Filter menu spaces, sections, scope caption, "1 more conversation to join" |
| 9 | Invites: Sam to "Book Club"; Mallory to "Free Crypto" with an avatar and a topic link | nio | invite rows, intro, invite bar |
| 10 | Release Planning tagged low priority; six conversations tagged favourite, one of them a group | Fabric's own actions | Low Priority section, pinned grid with a composite, centred partial line |
| 11 | Account data: `m.recent_emoji` with five entries; a user image pack with eight stickers | harness through Fabric's account-data writes | palette recents row, sticker picker tabs |
| 12 | Old Project upgraded (tombstone) | nio `raw_request` to the upgrade endpoint | upgrade card and bar |
| 13 | Announcements: read-only by power levels | nio | "Only admins can send messages" |
| 14 | Knock Club: knock join rule, in the directory | nio | Ask to Join, Request sent |
| 15 | An undecryptable message in Design Review from a second Priya device that never shares its key | nio | `lock.slash` bubble and its Why popover |
| 16 | DM with Priya: verified, then Priya resets her identity; a send that the trust policy blocks | EI harness helpers, Fabric's composer | identity card, "Not Sent · Priya has a new device", paused composer bar |
| 17 | A send delayed 5 s; an upload throttled; a period with the network cut | fault proxy | Sending…, pending bubble, progress bar, "Offline · Fabric will reconnect", gap row "Offline" |
| 18 | Federation faults: a join of `#remote:remote.test` answered 502; a join refused by an ACL; a directory of `remote.test` answered 502 | fault proxy (tuwunel runs without federation, so this is a weaker oracle: real client, real server, injected answers) | the [S21] wording |
| 19 | Health: a soft logout (401 `M_UNKNOWN_TOKEN` with `soft_logout`), notifications not authorized (presenter double), disk full (BB storage fault) | fault proxy, doubles | tiers 1 to 3 |
| 20 | Large account: `seeded(.largeAccount)` (3,000 rooms), W13.1's template | harness | list at scale, skeleton segments |
| 21 | Sign-in variants: password, OAuth (`oauth: .native`), SSO, registration with a token | `InstanceVariant` | every `SignInState` |

`designCorpusSeedsEveryListedState` fails if any row is missing from Fabric's
store after sync, so a render can never pass on absent data.

### 5.3 The render matrix

| Set | Surfaces and states | Appearances | Sizes | Other |
|-----|---------------------|-------------|-------|-------|
| A, every state | every row of every state table in section 3, every component state in the W14.1 gallery | dark (judged against the captures), light (judged on structure, 5.6) | 1100 × 720, and 1728 × 1084 for the surfaces with a reference capture of that size | s = 13 pt |
| B, window sizes | main window with no selection, Design Review, Weekend Climbing, the reply overlay open, Details open, the sidebar narrow | dark, light | 760 × 480, 1100 × 720, 1680 × 1050 | |
| C, Increase Contrast | every render of set A | HC dark, HC light (`NSAppearance(named: .accessibilityHighContrastDarkAqua)` and `.accessibilityHighContrastAqua`, plus `DisplayOptions.increaseContrast`) | 1100 × 720 | |
| D, Reduce Transparency | main window, reply overlay, tapback picker, edit in place, Details, composer, sidebar footer | dark, light | 1100 × 720 | `DisplayOptions.reduceTransparency` |
| E, text size | the transcript states of set A | dark | 1100 × 720 | s = 20 and 26 pt |
| F, row styles | sidebar standard, compact, narrow | dark, light | 1100 × 720 | |
| G, locales (W13.2) | main window, Settings, sign-in | dark | 1100 × 720 | `ar` (right to left), `de_DE` |
| H, scale | the large account's list at the top, the middle, and while segments commit | dark | 1100 × 720 | |
| R, reference pairs | for each owner capture with a Fabric counterpart (5.6 mapping), the same state from the corpus at the capture's window size | dark | as the capture | side by side with the capture in the critic packet |

Motion is not rendered; the motion recorder of 5.5 checks it.

### 5.4 How a render is made

1. `DesignScene` starts tuwunel, the fault proxy and the peers, runs the
   corpus, composes the app role and signs in.
2. It drives the UI in code (selection, scroll position, menu commands,
   typing through `NSTextInputClient`) to reach the state.
3. It waits for real signals only (ES 1.13.6: `eventually(timeout:)`, no
   sleeps): the shown models report `ViewFreshness.live`, the
   `FrameScheduler` has no pending frame, and visible media interest is
   satisfied (after 5 s the render goes ahead and its sidecar says "media
   pending", which the rubric treats as a blocker unless the state is a
   loading state).
4. It sets the window's appearance explicitly, so the Mac's own appearance
   never leaks into a render; it sets `DisplayOptions`, `TranscriptScale`
   and the window size; it lays out and ticks one frame.
5. It renders the window's frame view (`contentView.superview`, so the
   toolbar and titlebar are included) with
   `bitmapImageRepForCachingDisplay(in:)` and `cacheDisplay(in:to:)` at 2x,
   converts the bitmap with `converting(to: .sRGB, renderingIntent:
   .default)`, and writes a PNG to
   `.build/design-renders/<run>/<surface>/<state>.<appearance>.<contrast>.<size>[.<variant>].png`.
   The raw bitmap is in the display's colour space and is written without a
   profile, so `systemBlue` reads as (62, 143, 247) unless converted.
6. It writes a sidecar JSON next to the PNG: window size, appearance, display
   options, scale, and for every view its class, frame in window
   coordinates, visibility, alpha, whether it is glass (and its style), its
   resolved layer colours in sRGB with the role that produced them, its text
   runs (string, font, size, weight, colour), its accessibility role, label
   and actions, and its next key view; for bubbles also the run position,
   tail flag and fill stops.
7. Windows stay off screen for the whole run (`isVisible` stays false, as in
   `AppScene`), and the suite stops tuwunel, the proxy and the peers at the
   end.

Known render artefacts (probe of 2026-10-08, `.build/design/probe` in the
worktree). The critic is told these and never fails a render for them:

- Glass draws as an opaque fallback: an `NSGlassEffectView` becomes a
  near-black (dark) or near-white (light) shape with a hairline (about #1C1C1C
  and #FBFBFB) where the captures show translucent glass (#3D3D3D to #444444
  over dark content, with highlights); a glass `NSButton` draws only its
  symbol.
- Materials draw flat: the sidebar is about #282828 in dark (captures: about
  #262628 to #27262F, tinted by the wallpaper) and #F0F0F0 in light; the
  inspector likewise.
- No vibrancy: secondary text, separators and `systemFill` boxes in the
  sidebar and inspector render with their plain colours, not the vibrant ones
  of the captures (#767678 previews, #444446 separators, #414247 boxes).
- A forced high-contrast appearance switches Fabric's own colours but not the
  system's (`systemBlue` and `labelColor` resolve unchanged). Set C therefore
  checks Fabric's colour pairs; the system controls' own high-contrast drawing
  is the system's job.
- Metal views draw nothing into `cacheDisplay`, so call renders put a still
  image view where `RTCMTLNSVideoView` goes.
- Open menus and popovers cannot be rendered offscreen; menus are checked by
  reading the `NSMenu`, popovers by rendering their content view.
- SwiftUI forms render correctly, but their accessibility tree is empty in
  process (ES E8). They are audited by lint ES4 and, optionally, by ES-S7.
- Fabric's own glass (`GlassBox` in the prototypes) is emulated in two passes:
  the content view is rendered without glass, then each platter is painted from
  that backdrop (blurred inside its own rect only, so neighbouring content does
  not bleed in, then tinted, rimmed and shadowed); the system toolbar platters
  are painted the same way and their content re-drawn on top.
- The sidebar's soft scroll edge (`preferredScrollEdgeEffectStyle = .soft`)
  makes the whole sidebar draw blank (white) offscreen. Renders keep the
  default hard edge and hide its `NSScrollPocket` and banner decoration, which
  draw the hairline that the soft edge does not have. Live, the soft edge
  applies.
- The window draws square corners; renders clip them to the measured 15 pt
  window radius [M 09, 45a].
- An offscreen app is never active, so the traffic lights draw as flat grey
  discs. Renders paint them as the captures show them: a vertical gradient
  sampled from 09 (red #F05349 to #EF6965, yellow #F8B400 to #FFCD2D, green
  #23C000 to #5DC343) with a light rim; a disabled zoom button stays grey
  (#444347 in dark [M 45a]). Toolbar symbols and pane labels draw in the
  faint inactive style; renders bring each part (symbol, label) to full
  strength separately and recolour it: `labelColor` in the main toolbar,
  `secondaryLabelColor` for unselected panes, the accent for the selected one.
- No vibrancy on glass: text on glass renders at its role's alpha (the chip's
  name #E2E2E2 instead of #FFFFFF). Renders draw label roles on glass at full
  opacity.
- The selection material renders flat: both the source list's selection and
  the pinned tile draw `systemBlue`, which equals the captures' #0091FF in
  dark; `controlAccentColor` resolves to #007AFF offscreen.
- The app icon renders flat from the PNG; renders add a rim and sheen to stand
  in for the system's treatment of a layered `.icon` (3.22).
- Font smoothing: renders turn it off (`AppleFontSmoothing = 0` in the
  process's volatile argument domain, nothing written to preferences), as
  layer-backed text on screen has none.
- Optional, not required for any Done: renders with the system's real Reduce
  Transparency and Increase Contrast, by letting `FabricTestDriver` switch
  them in System Settings > Accessibility > Display, journaled and restored
  like its other settings. That needs a new driver command (a change record on
  W0.7's driver) and runs only in the opt-in `platform` suite.

### 5.5 Automated checks

| Check | Asserts | Over |
|-------|---------|------|
| Token tests | every value of sections 2.2 to 2.10 | W14.1 unit tests |
| Reference measurements | every token with an [M] source equals its 2.12 value within tolerance; optionally re-measured from the owner's captures | W14.1 unit tests |
| Geometry | from sidecars: one-line bubble 32 ± 0.5 pt at 13 pt; radius 16; tails inside the body width; gaps; bubble edges at 20 and 55 pt; the maximum-width rule; row heights 86 and 52; avatar sizes; pinned grid metrics and centring; toolbar order, circles at y 26, the chip's frame; composer metrics; inspector width and the transcript's narrowing; details metrics | every render |
| `GlassAudit` | every glass view or glass bezel sits inside an allowed host (toolbar, composer container, edit field group, floating button host, details top bar and tabs, Photos bottom bar, tapback picker panel, photo grid controls, call controls, invite bar, New Message capsule); none descends from the transcript's document view, a table row, a card or the header | every render |
| `CustomViewAudit` | every `NSView` subclass in the tree is AppKit's, SwiftUI's, or listed in section 2.1 or in a package's registered list with a reason | every render |
| `ColourAudit` | every resolved colour maps to a role of section 2.6 within ΔE 1 for that appearance, or belongs to an image; in light mode every role resolves to a system definition; `systemRed` appears only on `failure` and destructive buttons | every render |
| `SymbolAudit` | every symbol image is in section 2.8's table and exists on this Mac | every render |
| `FeatureAudit` | no menu item title, button title, accessibility label or symbol in a render belongs to the exclusion list of section 1.4 (a table of strings and symbols: "Send Later", "Backgrounds", "Text Effects", "Attach Sticker", "Spam", "Recently Deleted", "Unknown Senders", "Translate", `waveform`, `mic` outside calls, and the rest); every menu item maps to a trace row of 1.5 | every render and the menu test |
| `ContrastSampler` | for each text run: its sidecar colour against the background sampled from the render around the run (median of the run frame's border pixels); 4.5:1 for small text, 3:1 for large text and meaningful glyphs; only D24's exemptions | sets A and C |
| Role pair contrast | exact ratios for every text and background role pair in four appearances | W14.1 unit tests |
| `AccessibilityAudit` | ES's audit, extended: every interactive element has a role and a label; row and message labels match [C4] and [S8]; custom actions and rotors present; no hover-only action; announcements capped | every AppKit surface |
| `KeyViewLoopAudit` | following `nextValidKeyView` from the initial first responder reaches every enabled control of the surface and returns | every surface |
| Menu test | the updated ES menu test (CR-W14-6); in W14.15 also every item reachable and enabled | `unit` |
| `MotionRecorder` | with `DisplayOptions.reduceMotion` on, the layers that animate during send, receive, tapback, overlay open, edit and typing gain only `opacity` animation keys, and typing gains none; with it off, the expected keys appear | `design` |
| Lint | no literal colour, font size or symbol name for a role of section 2 outside `Design/`; ES4 labels | `lint` |
| Benches | the ES rows each package names | `bench` |

### 5.6 The critic rubric

A vision-capable critic agent applies this rubric to each surface, per
package and then over the whole matrix in W14.15.

Privacy, binding on the critic: some reference captures show personal
conversations. The critic uses them only for look and layout. Its findings
never quote, transcribe, summarise or describe the text, names, photos or
people in a capture; they cite the capture by number and a region in points
("09, 340 to 936 x, 217 to 249 y"). Packets reference the captures in place
(`.build/design-refs/owner/dark/`, outside the repository) and never copy them
into the repository or into a render folder.

Inputs for one surface: the PNGs of all its states in the matrix with their
sidecars; the set R pairs; its section of this spec and the components it
uses; section 2.12; the reference captures mapped below; the list of render
artefacts of 5.4; the exclusion list of 1.4; and the prototypes the owner
approved at checkpoint 1.

Reference mapping (primary references first):

| Surface or component | Captures |
|----------------------|----------|
| [S3] window, toolbar | 09, 10a, 08, 12, 33 (with Details) |
| [S4] list, [C2], [C3], [C4] | 08, 09, 42, 50b (pinned selection), 41b (filtered), 28 (inactive selection), 44 (scope caption only) |
| [S5] Filter menu | 41a, 41b |
| [S6] search | 38, 39, 40 |
| [S7], [C16], [C23] chip and header | 09, 50a, 18, 33 |
| [S8] transcript, [C5], [C6], [C7], [C8], [C11] | 09, 10a, 10b, 19a, 20, 23c, 24d, 24j, 26a, 29b, 30b, 50a |
| [C9] tapbacks | 12, 13, 14, 50a, 50c |
| [S9], [C10], [C27] replies and threads | 09, 16, 17, 19b |
| [C24] polls | 24a, 49a, 49b, 49c, 49d |
| [C25] stacks and grid | 10a, 27b, 27d, 27e, 27h, 33 |
| [C26] edit | 18, 19a, 19b |
| [S10] receipts | 06, 09 (Delivered only) |
| [S11], [C13] composer | 04, 09, 16, 17, 21, 22, 23a, 24a, 24c, 25, 27a, 29a, 30a |
| [S12] sending | 06 (Delivered only) |
| [S13], [C17] details | 33, 34a, 34b, 50b |
| [S17] New Message | 01, 02, 03 |
| [S24] Settings | 45a (structure and form style only) |
| [S26] media | 27e, 27f, 27g, 28 |
| [S29] menus | 12, 22, 24a, 41a, the menu bar in 10a |
| [S30] alerts | 43 |
| [S31], [C21] empty states | 40, 44 |
| No capture: [S14] verification, [S15], [S16], [S18] to [S23], [S25], [S27], [S28], [C12] typing | judged against this spec, LANG and the HIG only; blockers only for structure, wrong components, glass misuse, red misuse, illegible text |
| Never imitated (features excluded by 1.4) | 22 (Send Later, Genmoji, Image Playground, Message Effects items), 23a to 23c (Apple stickers, Attach Sticker), 31, 32a, 32b (voice), 35a, 35b, 36a (backgrounds), 37a to 37c (Send Later), 44 (Recently Deleted), 45b, 45c, and the excluded rows of 33 and 50b |

Light mode: no light captures exist (OWNER-RULES 4). Light renders are judged
on structure (the same regions, components, order and geometry as the dark
render of the same state) and on colour roles (`ColourAudit` proves they are
system definitions). A light-mode difference from Messages' look is never more
than a minor.

Output, structured: for every item below, pass, fail or not applicable; for a
fail, its severity, the render file and the region in points, the reference
capture and region it was compared with, what is wrong, and the token or
component that fixes it.

Severity:

- **Blocker.** Structure or placement differs from the reference captures or
  this spec (a missing or extra element, wrong side, wrong order); a component
  other than the specified one; an excluded feature drawn (G17); glass in the
  content layer; red misused; text clipped, overlapping or illegible; a state
  missing or showing wrong or placeholder data; layout broken at one of the
  matrix sizes; a difference between light and dark other than colour.
- **Major.** A metric off its 2.12 value or token by more than 2 pt or 15
  percent, whichever is larger; a wrong type role (size or weight); a wrong
  colour role; a symbol that is not the one in section 2.8; wording that
  differs from Messages or from this spec; edges or baselines misaligned by
  more than 1 pt where the spec aligns them; the same thing treated two ways on
  two surfaces.
- **Minor.** Polish the critic would change that this spec does not decide.

A surface passes with no blocker and no major. Minors go to W14.15's list.

The critic never judges translucency or vibrancy from a render (5.4); it
judges that glass is present where section 2.9 says, with the right shape.

Global items, for every surface:

| Item | Question |
|------|----------|
| G1 | Next to 09, are the same regions in the same places: sidebar (Filter circle top trailing, search capsule, pins, rows), transcript (Compose circle 8 pt inside the leading edge, chip centred, Video Call circle 8 pt inside the trailing edge), composer 11 pt from the bottom? |
| G2 | Is the sidebar edge to edge, 320 pt, with no inset slab and no gap at the window edges? |
| G3 | Is there no visible window title, and a title chip only with a conversation open? |
| G4 | Is glass present exactly on the elements of section 2.9 and absent elsewhere? |
| G5 | Are bubbles, rows and cards flat colours without shadows or borders (except Increase Contrast edges and pinned avatar shadows)? |
| G6 | In healthy states, is the only encryption mark the header's lock line, with no banners and no warning glyphs? |
| G7 | Is red used only for Not Delivered and destructive buttons? |
| G8 | Does every text use a role of section 2.2, with no Light weights and no all-caps (except "HA HA")? |
| G9 | Do margins and gaps match section 2.3 and 2.12 within tolerance? |
| G10 | Do names, previews and times share baselines and columns, and do bubble edges align per side? |
| G11 | Are symbols SF Symbols, template on glass, matching the weight of the text beside them? |
| G12 | Do light and dark have the same layout, with no dark-on-dark or light-on-light text? |
| G13 | In Increase Contrast renders, are the edges present and every text pair clearly legible? |
| G14 | Are the words Messages' where Messages has them, title case on buttons and menus, sentence case in descriptions, "conversation" per D14, names instead of Matrix IDs where a name exists? |
| G15 | Is every state of the surface's table rendered, and is each distinct? |
| G16 | Is there no more chrome than Messages has, apart from the tunings of section 1.3? |
| G17 | Is nothing from the exclusion list of section 1.4 drawn, stubbed, disabled or hinted at? |

Surface items:

| Surface | Items |
|---------|-------|
| [S3] | Toolbar items exactly Filter, Compose, chip, Video Call (Show Sidebar only when collapsed; no Video Call in groups); circles 36 pt at y 26; chip avatar 40 over capsule 29 per P1, overhanging the toolbar row; transcript visibly continues under the toolbar area; composer floats with the transcript visible behind its row; with Details open the transcript narrows and the chip re-centres. |
| [S4] | Rows 86 pt with 40 pt avatars at 28 pt; unread dot centred at 19 pt; time on the name's baseline 22 pt from the edge; `bell.slash` under the time; two preview lines; separator from 74 pt; the selected row is the system's rounded accent selection inset 10 pt with white text and a white dot; pinned grid on a 104 pt pitch with partial lines centred, grey names, composites for groups; Low Priority closed. |
| [S5] | The Filter circle never changes; the menu has scopes with images, a "Filter By" header, no key equivalents shown; no Spam, Recently Deleted or Unknown Senders. |
| [S6] | Suggestions show recent avatars and Photos; results are mini bubbles with the conversation and time above and a chevron; no filter chips; no results uses the symbol state. |
| [S8] | Sent bubbles trailing, received leading, 20 pt from the edges; one-line bubbles are 32 pt capsules; tails curl under the run's last bubble; sender name above the first bubble, avatar beside the last (groups only); date lines in 10 pt semibold, also above every system event; the status line only under the newest own message, "Delivered • Edited" with Edited in accent; sent bubbles slightly lighter near the top; green own bubbles only in Weekend Climbing; files and link cards neutral; no per-person name colours. |
| [S9] | The overlay dims and blurs the transcript, shows the content at full width, centred vertically when short, with its own date lines; the composer reads "Reply"; no Done button; connectors and quotes per adjacency; "N Replies" in accent. |
| [C9] | Badges 28 pt, centred 8 pt above the top near the corner away from the sender; own badge blue with a white glyph, others grey with coloured glyphs; picker capsule 44 pt with 36 pt circles, the current reaction on accent, a separate emoji circle, the window dimmed, the attribution panel near the top centre. |
| [C24] | Option capsules above the question, widths by vote share, voted filled orange with avatars, others tinted with an empty circle; no Add Choice. |
| [C25] | Two to four photos fanned; five or more as a pile with "N Photos"; the grid with back, Reply and Save and the count at the bottom. |
| [C26] | The edit field at the bubble's own place with cancel and confirm circles; the rest dimmed; history as faded bubbles above with "Hide Edits". |
| [S10], [S12] | Typing bubble at the end with three dots; Read and Delivered texts; Not Delivered in red with the icon outside the bubble on the leading side; waiting states never red. |
| [S11] | Plus circle 30, field 32, emoji circle 30, one line, 11 pt margins and 10 pt gaps; placeholder per D4; the field grows upward into a rounded rectangle with 176 × 124 previews, circles staying at the bottom; no record button; Add menu exactly Photos…, Stickers, Files…, Location, Poll. |
| [S13] | A 300 pt column that narrows the transcript; close top leading, Edit top trailing; avatar 60 (composite for groups) and a 22 pt bold name; 36 pt action circles 16 apart; text tabs Info, Photos, Documents with a pill; the member grid (70 pt avatars and Add) before 47 pt switch rows in boxes 16 apart; Photos in three columns with the bottom bar. |
| [S14] | Identity card in the transcript, not a banner; verification sheet one column with the default button trailing; emoji large with names under. |
| [S17] | The "To:" capsule fills the toolbar row with a trailing plus; Compose, chip and Video Call are gone; the "New Message" row is selected in the list. |
| [S20] | Tier 1 and 2 in the sidebar footer, tier 3 as one card above the transcript; nothing red. |
| [S22], [S23] | One task per page; large title; Back bottom leading, Continue bottom trailing and prominent; app icon at the top. |
| [S24] | Toolbar panes with symbols and labels, the selected pane in accent; the title is the pane's name; 600 pt wide; the chosen form style; a seven-step text size slider with small and large A. |
| [S25] | Remote video full bleed; name capsule top leading; self view bottom leading; control circles bottom trailing with red End. |
| [S26] | Quick Look's own panel with the kind as its title and, for stacks, arrows and the index sheet. |
| [S30] | The system alert: left-aligned bold title, two equal capsule buttons, default trailing. |
| [S31] | Text-only states in the transcript pane; symbol states in the sidebar. |
| Others | Each bullet of the surface's section in 3 is one item. |
| Component gallery | Each component's metrics and states from section 2.11 as items; the bubble path is smooth with the tail as its only curl; monogram initials are optically centred. |

Process: a package runs its renders and the critic; it fixes and re-renders
until its surfaces pass, at most five rounds, then it stops and reports the
open findings to the orchestrator instead of looping.

### 5.7 Owner checkpoints

**Checkpoint 1: direction, before W14.1.** After the prototype phase, the
owner receives, in one message:

- the prototype renders: main window dark and light, the main window with
  Details open, the reply overlay, the tapback picker, edit in place, a poll,
  a photo stack and grid, Settings on the General pane in both D13 styles,
  sign-in;
- each next to its reference capture where one exists (set R);
- variant renders for D3 (green and blue own bubbles in an unencrypted room),
  D6 (only if P1 fell back to step 3), D13 (classic and grouped), D35 (the
  monogram in light mode with the dark gradient, and with a grey alternative
  derived from `systemGray`);
- the P7 tapback glyph board;
- the [CP1] decisions of section 1.7, each with its default;
- one paste-ready prompt, in the approval format the owner asked for, that
  their computer-use agent can follow, asking for "approve" or a change per
  item, and asking for the captures listed below.

The answers go into section 1.7 (the Confirm column) and into
`docs/design/approvals.md`, which the checkpoint step creates. Captures the
owner provides go into `.build/design-refs/owner/` (never committed) and become
rows of section 2.12 in W14.1.

Captures requested from the owner, dark mode only (no light captures will
come, OWNER-RULES 4), of their own Messages on macOS 27, of test
conversations they are happy to share (Fabric's tooling never captures the
screen). These are the states no current capture shows:

1. A Read receipt under an own message (state 07 of their checklist).
2. The typing indicator, in the transcript and in the sidebar row (11).
3. Sending… and Not Delivered with the red icon, and its retry menu open (05,
   46, 47), if they can be produced safely, for example by sending with Wi-Fi
   off.
4. An offline or account error state (48), if it occurs naturally.
5. The sidebar dragged to its narrow width.
6. A pinned conversation with an unread message, and one where someone is
   typing.
7. View > Show Times turned on.
8. A received message with tapbacks from two or more people, and a message
   with four or more different tapbacks.
9. An inline reply sent to a message several messages back, so the quote
   shows in the transcript.
10. A received photo (26, incoming).
11. The main window with no conversation selected.
12. A received message long enough to wrap at the maximum bubble width.

**Checkpoint 2: final screenshots, end of W14.15.** After the rubric passes
over the whole matrix, the owner receives contact sheets per surface (dark,
light, set R pairs), the Increase Contrast and window-size sets, the rubric
summary, and the signed `build/Fabric.app` to run against the corpus server or
their own account. They approve or list changes, and drop their own
screenshots of Fabric's main window, at both ends of the Liquid Glass slider
and in light and dark, into `.build/design-refs/owner/fabric/`. The critic
compares those with the references for glass and vibrancy fidelity, the one
thing offscreen renders cannot show. Changes become one W14.15 round; approval
is recorded in `docs/design/approvals.md`; wave 15 and then W13.2 follow.

### 5.8 Verification map

| Surface | Package | Renders (sets) | Specific checks beyond the audits |
|---------|---------|----------------|-----------------------------------|
| [S3] window, toolbar | W14.3 | A, B, C, D, R | chrome and toolbar geometry, the resizing inspector, sidebar snap, ES-B1, ES-B2 |
| [S4] list | W14.4 | A, C, F, H, R | row geometry, height cache, labels, swipe and menu parity, ES freeze tests |
| [S5] Filter, spaces | W14.4 | A, C | menu shape and keys, unchanged button, mention indicator |
| [S6] search | W14.4 | A, C, R | first responder in the shortcut, one-frame filter, no chips |
| [S7] chip, header | W14.3, W14.5 | A, B, C, R | chip geometry and clicks (P1) |
| [S8] transcript | W14.5 | A, B, C, E, R | bubble geometry, gradient by scroll, ES-B2 to B4, B6, B8, B11, B13, B14 |
| [S8.4], [S8.5], [S9] interactions | W14.6 | A, B, C, D, R | message menu order, picker, overlay, edit, polls, stacks, ES-B20 |
| [S10] receipts, typing | W14.5 | A, C | PERF-15, announcements |
| [S11] composer | W14.7 | A, C, D, E, R | IME rules, heights, Add menu contents, ES-B5, ES-B6 |
| [S12] sending states | W14.5 | A, C | the phase table |
| [S13] details | W14.8 | A, B, C, D, R | content per kind, geometry, member scale |
| [S14] encryption | W14.5, W14.11 | A, C | identity card, every verification step |
| [S15] invites, previews | W14.4, W14.5, W14.7, W14.10 | A, C | intro and invite bar; the preview pane, its peek, and its bar equal to [C14]'s rows (W14.10) |
| [S16] directory | W14.10 | A, C | federation wording |
| [S17], [S18] forms | W14.10 | A, C, R | To capsule, lint ES4, alert order |
| [S19] accounts | W14.4 | A | menu section, title |
| [S20] health | W14.13 | A, C, D | tier mapping |
| [S21] federation | W14.10, W14.5 | A | wording table |
| [S22], [S23] sign-in, first run | W14.11 | A, C, G | every state, skip paths |
| [S24] settings | W14.9 | A, C, G, R | toolbar panes, restoration, both D13 styles until CP1 |
| [S25] calls | W14.12 | A, C | controls hiding |
| [S26] media | W14.12 | A, C, R | Quick Look order, gallery tests |
| [S27] notifications | W14.14 | none (system UI) | content and action tables, the Q2 platform check |
| [S28] Dock | W14.14 | none | Dock menu test |
| [S29] menus | W14.3, W14.15 | none | menu test; reachability in W14.15 |
| [S30] alerts | W14.10, W14.13 | A, C, R | HIG button order |
| [S31] empty states | each owner | A, C, R | present for every empty case, right kind per pane |
| [S32] accessibility | W14.5, W14.6, W14.15 | all | `AccessibilityAudit`, key-view loop |

## Appendix A. API verification

The language doc's probes (LANG appendix) cover the window, split view,
toolbar, glass, corner, list, text, colour, accessibility, symbol, menu,
media, motion and SwiftUI APIs it names. Revision 1's probes,
`.build/design/probe/spec_check.swift` to `spec_check4.swift`, and this
revision's `.build/design/m2/probe/spec_check5.swift` typecheck with `xcrun
swiftc -typecheck -target arm64-apple-macos27.0` against MacOSX27.0.sdk (exit
status 0). Together they cover:

- Split view and window: overriding
  `splitView(_:constrainSplitPosition:ofSubviewAt:)` in an
  `NSSplitViewController` subclass; `NSSplitViewItem(sidebarWithViewController:)`
  and `(inspectorWithViewController:)` with `minimumThickness`,
  `maximumThickness`, `allowsFullHeightLayout`, `isCollapsed` and
  `automaticallyAdjustsSafeAreaInsets`; `addTopAlignedAccessoryViewController`
  and `addBottomAlignedAccessoryViewController` with
  `NSSplitViewItemAccessoryViewController.preferredScrollEdgeEffectStyle` and
  `automaticallyAppliesContentInsets`; `NSWindow.setFrameAutosaveName`,
  `minSize`, `subtitle`, `titlebarAppearsTransparent`,
  `standardWindowButton(_:)`, `toolbar?.isVisible`;
  `NSToolbar.centeredItemIdentifiers`, `insertItem(withItemIdentifier:at:)` and
  `removeItem(at:)`; `NSToolbarItem.view`, `isBordered`,
  `visibilityPriority` and `badge = .indicator`; `NSMenuToolbarItem.menu`;
  `NSToolbarItem.style = .prominent` with `backgroundTintColor`;
  `NSTitlebarAccessoryViewController.preferredScrollEdgeEffectStyle`;
  `NSView.mouseDownCanMoveWindow` and `hitTest(_:)` overrides;
  `NSVisualEffectView` `blendingMode = .withinWindow`, `material =
  .contentBackground` and `.menu`, `state`.
- Corners: overriding the read-only `NSView.cornerConfiguration` getter with
  `NSViewCornerConfiguration.uniformCorners(radius:)`, `.capsule` and
  `NSViewCornerRadius.containerConcentric(_:)`; `viewDidChangeEffectiveCornerRadii()`;
  `effectiveCornerRadii` (`NSViewCornerRadii.topLeft`);
  `invalidateCornerConfiguration()`.
- Glass: `NSGlassEffectView` (`cornerRadius`, `effectIsInteractive`,
  `contentView`, `style = .clear`), `NSGlassEffectContainerView.spacing`;
  `NSButton.bezelStyle = .glass` with `borderShape = .circle` and `.capsule`,
  `tintProminence = .primary` and `bezelColor`; `NSSegmentedControl` with
  `segmentStyle` and `borderShape`.
- Controls: `NSTabViewController.tabStyle = .toolbar`,
  `NSTabViewItem(viewController:)` with `image`;
  `NSHostingController.sizingOptions = [.preferredContentSize]`; `NSPopover`
  `behavior = .transient`; `NSTokenField.tokenStyle = .rounded`;
  `NSProgressIndicator` `.bar` and `.spinning`; `NSSwitch`; `NSAlert` with
  `showsSuppressionButton` and `NSButton.hasDestructiveAction`;
  `NSMenu.presentationStyle = .palette`, `selectionMode`, `selectedItems`;
  `NSMenuItem.sectionHeader(title:)`, `preferredImageVisibility = .visible`,
  `NSMenuItemBadge(count:)`, `NSMenuItem.badge`, `subtitle`,
  `keyEquivalentModifierMask`; `NSTableViewRowAction` with `image` and
  `backgroundColor`; `NSTableView.style = .sourceList`, `rowSizeStyle =
  .custom`, `usesAutomaticRowHeights`, `noteHeightOfRows(withIndexesChanged:)`,
  `refusesFirstResponder`, `floatsGroupRows`; the delegate's
  `tableView(_:heightOfRow:)` and `tableView(_:rowActionsForRow:edge:)`;
  `NSTableCellView.backgroundStyle`; `NSScrollView.drawsBackground`;
  `NSApplication.orderFrontCharacterPalette(_:)`; `NSSharingServicePicker`;
  `NSCursor.pointingHand`; `NSWorkspace.icon(for:)`;
  `NSApplicationDelegate.applicationDockMenu(_:)`;
  `NSView.viewDidChangeEffectiveAppearance()`; `NSView.toolTip`,
  `focusRingType`; `NSAccessibility.post(element:notification: .layoutChanged)`;
  `NSAppearance(named:)` with `.accessibilityHighContrastAqua` and
  `.accessibilityHighContrastDarkAqua`; `NSApp.userInterfaceLayoutDirection`;
  `NSDockTile.badgeLabel`; dragging (`registerForDraggedTypes`,
  `draggingEntered`, `performDragOperation`).
- Drawing: `CAShapeLayer` with `NSBezierPath.cgPath`; `CAGradientLayer` with
  a mask; `CALayer.cornerCurve = .continuous`; `CASpringAnimation` (mass,
  stiffness, damping, `settlingDuration`); `CAKeyframeAnimation`;
  `CATransaction.setDisableActions(_:)`;
  `NSClipView.postsBoundsChangedNotifications` and
  `NSView.boundsDidChangeNotification`; `NSView.displayLink(target:selector:)`;
  `NSTextField.maximumNumberOfLines`, `lineBreakMode`; every
  `NSFont.preferredFont(forTextStyle:)` style; `monospacedSystemFont`,
  `monospacedDigitSystemFont`; `NSFontDescriptor.withDesign(.rounded)` with
  `.heavy`; `NSColor(name:dynamicProvider:)` with `bestMatch(from:)`;
  `NSColor.systemFill` and its secondary to quinary variants, `systemIndigo`,
  `.systemTeal`, `.systemMint`, `.systemCyan`, `.systemBrown`, `.systemPink`,
  `.systemPurple`, `.systemOrange`, `.systemYellow`, `.systemGray`,
  `findHighlightColor`, `placeholderTextColor`, `linkColor`;
  `NSImage.SymbolConfiguration(pointSize:weight:scale:)`,
  `(paletteColors:)`, `(colorRenderingMode: .gradient)` and `applying(_:)`;
  `NSBitmapImageRep.converting(to:renderingIntent:)` and `retagging(with:)`;
  `NSNotification.Name.NSCalendarDayChanged`;
  `PersonNameComponentsFormatter` with `style = .abbreviated`.
- Media and system: `QLPreviewPanel.shared()`, `QLThumbnailGenerator` with
  `QLThumbnailGenerator.Request(fileAt:size:scale:representationTypes:)`,
  `AVPlayerView.controlsStyle`, `CIFilter.qrCodeGenerator()`, `LPLinkView`,
  `ASWebAuthenticationSession`; `INPerson`, `INImage`, `INSendMessageIntent`
  with `speakableGroupName` and `conversationIdentifier`,
  `INInteraction.donate`, `UNMutableNotificationContent.updating(from:)`.
- SwiftUI: `Form` with `.formStyle(.columns)` and `.formStyle(.grouped)`;
  `Section` header and footer; `Toggle` with `.toggleStyle(.checkbox)` and
  `.switch`; `Picker` `.pickerStyle(.menu)`;
  `Slider(value:in:step:label:minimumValueLabel:maximumValueLabel:)`;
  `LabeledContent`; `.textSelection(.enabled)`; `.buttonStyle(.glassProminent)`
  and `.glass`; `.controlSize(.large)`; `.keyboardShortcut(.defaultAction)` and
  `.cancelAction`; `.font(.largeTitle.bold())`; `TextField` and `SecureField`
  with `.textContentType(.username)` and `.password`; `ProgressView`;
  `ContentUnavailableView(_:systemImage:description:)`,
  `ContentUnavailableView.search` and `.search(text:)`; `.monospacedDigit()`;
  `.symbolRenderingMode(.hierarchical)`;
  `.contentTransition(.symbolEffect(.replace))`; `.accessibilityLabel`.

Two notes from the probes. `NSView.cornerConfiguration` has no setter in this
SDK; the override pattern of section 2.4 is the way to use it. The image
palette menus of C9 are built by hand (`presentationStyle = .palette` on a
menu of image items): `NSMenu.palette(colors:titles:template:onSelectionChange:)`
takes colours only.

Every SF Symbol name in this spec exists on this Mac (each checked with
`NSImage(systemSymbolName:accessibilityDescription:)` by
`.build/design/m2/probe/syms`).

## Appendix B. Questions for the owner

Answered at checkpoint 1 on 2026-10-09 (`docs/design/approvals.md`): item 1
(D3 and D8 approved; the other [CP1] defaults stand, D13 is owner decision 4),
item 2, item 4 (the owner delegated the schedule, owner decision 7) and item 6
(the light gradient stands as owner decision 5 states it; the owner saw
main-light with the full span and asked for no change; checkpoint 2 shows it
again). Items 3 and 5 stay open.

1. Approve or change each [CP1] decision of section 1.7: D3 green bubbles in
   rooms without encryption, D4 placeholders, D8 spaces in the Filter menu, D13
   the Settings form style (Messages' classic form, which the screenshot shows,
   or System Settings' grouped form, which your original brief named), D14
   "conversation", D15 ⌘K for links and the switcher in ⌘F, D16 ⌘E for Edit
   Last Message, D17 one checkbox for receipts and typing, D20 no hover bar,
   D24 Messages' bubble contrast in standard contrast.
2. D35: settled by owner decision 6 (the dark gradient in dark, the system
   grey monogram in light).
3. Provide the captures of section 5.7 that you can; each settles an [R] item.
4. Approve the plan change of 4.6 (W13.1 split, new W13.2 after wave 14), so
   the rows can be written into `docs/PLAN.md` on `develop`.
5. Question Q2 of the surface map stays open until W14.14's platform check:
   do communication notifications work in Fabric's signed bundle without an
   embedded provisioning profile?
6. Light-mode sent bubbles (owner decision 5, section 2.7): following your
   decision literally, light runs from ChatKit's light top stop #5AC8FA (a
   light cyan) at the top of the transcript to system blue #0088FF at the
   composer. The cyan top bubbles carry white text at about 2:1 and look unlike
   any light-mode bubble Apple ships in its screenshots. Keep it, start the
   light gradient lower (for example the dark span 0.6, which ends at #24A2FD
   and never reaches system blue), or use flat system blue in light? See
   main-light.png.
