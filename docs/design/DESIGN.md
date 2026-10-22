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
| Low priority (`tags.md`; ES 3.2 "Favourites and low-priority sections") | A collapsed "Low Priority" group row at the end of the list, set and cleared from the row's context menu (Move to Low Priority) and by dragging onto or out of the group row [S4] | Messages has no tags. |
| User tags (`tags.md`: `u.*` and names with no namespace) | Under Filter By, a Tags submenu; the conversation context menu's Tags submenu and the New Tag sheet [S4], [S5] | Messages has no tags. Finder's tags are the model: several per item, chosen from a list with checkmarks. Mail's Move To is the model for placing them after the common items. |
| Mentions list (owner decision 16, answer 17; PN's notification records, W7.2) | Under Filter By, "Mentions" replaces the list with the messages that mentioned you or `@room` or matched a keyword or highlight rule, newest first, as search's message results [S5] | Messages has no list of mentions; a 5,000-member room needs one. The list holds the highlight records only (a pill or `m.mentions` naming you, an `@room` mention, a keyword, a highlight rule), not records that only notify, as owner decision 16, answer 17 says [S5]. |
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
| Invitation blocking (`invite_permission.md`, DC 9.2) | Settings > Privacy & Security > "Allow invitations" [S24], drawn when the server advertises v1.18 or later | Messages has no invitations. |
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
| Account moderation (`admin.md`, `admin.yaml`, capability `m.account_moderation`; CR-W14-21) | A Server Administration page in a person's Details and the member menu, offered only on a server that advertises v1.18 or later and whose `m.account_moderation` capability allows lock or suspend, for a person on that same server [S13] | Messages has no server administrators. |
| Pending invitations by email or phone (`third_party_invites.md`) | An "Invited" group in the full member list names each by its display name only [S13] | Messages has no invitations; Matrix keeps them as room state until someone accepts. |
| Shared history and key sharing per conversation (`end_to_end_encryption.md` shared history and key sharing; EI 1.18, 1.30; CR-W14-21) | The Encryption row's second line "Earlier messages may be shared with new members"; an encryption pane with "Send message keys to:" [S13] | Messages decides both for the user; Matrix leaves them to the sender's client. |
| A person's local time (`profile.yaml` `m.tz`, owner decision 16, answer 7) | A Local Time row in the person's Details [S13] | Messages has no time zones; Matrix profiles can carry one. |
| Key sharing policy (EI 1.18, `end_to_end_encryption.md`) | Settings > Privacy & Security > "Send message keys to:" [S24] | Messages has no choice; Matrix lets the sender decide which devices get message keys. |
| Account management (`password_management.yaml`, `account_deactivation.yaml`, `administrative_contact.yaml`, OAuth 2.0 account management) | Settings > Accounts in Mail's three tabs; on OAuth servers the server's account page opens in the browser [S24] | Messages' account settings are iMessage's; a Matrix account is managed on its own server. |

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

"Name and Photo Sharing" is iMessage's sharing of a card with contacts.
The Matrix profile (name, photo, time zone), contact addresses, password and
devices that [S24] Accounts edits come from the specification (1.5), not from
iMessage's account settings, so rubric G17 does not fail them.

### 1.5 Feature trace

Each Fabric feature this spec draws, with its source and where it appears. The
menu test of W14.3 and rubric item G17 use this table.

| Feature | Source | Drawn in |
|---------|--------|----------|
| Text, emote, notice messages; Markdown and HTML formatting; spoilers | `instant_messaging.md`, ES 1.8.5, 1.8.6 | [C6], [C13] |
| Images, video, audio (playback), files | `content_repo.md`, ES 1.5 | [C6], [C25], [S26] |
| Media captions (send with one attachment, v1.10) | `instant_messaging.md` "Media captions" | [C13], [C6] |
| Stickers (show, send from image packs) | `stickers.md`, `image_packs.md` | [C6], [C13] |
| Custom emotes (`:` results with disambiguation, never auto-resolved; kept in edits: the [C26] edit field is W14.7's `ComposerTextView`, which loads a message's emotes as [C13]'s emote attachments) | `image_packs.md` "Sending custom emotes", "Emote picker suggestions"; ES 1.7.6 | [S11], [C13], [C26] |
| Image packs in all conversations (the picker's pack header, Use in All Conversations, Manage Packs…) | `image_packs.md` "User image packs", "Image pack source priority", "Abusive content" | [C13] |
| Pack images aren't encrypted (footer in encrypted conversations) | `image_packs.md` "Encrypted image packs" | [C13], [S11] |
| Location (show, send one-off) | DC 12.x, `m.location` | [C6], [C13] |
| Polls (show, vote, create, end) | DC 8.10, DC 12.x | [C24] |
| Reactions, and taking one back (redacted or cancelled, never a duplicate annotation); Conversation > Tapback… ⌘T | `event_annotations.md` | [C9], [S8.4], [S29] |
| Recent emoji | `recent_emoji.md` | [C9] |
| Rich replies of every content kind, with quote states and the spoken reply context; Conversation > Reply… ⌘R | `rich_replies.md` (any event since v1.3) | [C10], [C25], [C27], [S8.5], [S29] |
| Threads and the thread list; Conversation > Reply in Thread… ⇧⌘R (never from an event carrying `m.relates_to`) | `threading.md`, `threads_list.yaml` | [C10], [C27], [S13], [S8.5], [S29] |
| Edits and edit history; Conversation > Edit Last Message ⌘E | `event_replacements.md` | [C26], [S8.5], [S29] |
| Redaction (own: Undo Send; others: Remove, with an optional reason), offered by the `m.room.redaction` event level and the `redact` level | `redaction.yaml`, `m.room.power_levels.yaml`, DC 9.7 | [C11], [S8.5], [S30] |
| Read receipts (public and private), typing | `receipts.md`, `typing_notifications.md` | [C8], [C12], [S24] |
| Read marker | `read_markers.md` | [S8.1] |
| Mentions and pills; mentions of you (an accent pill for a pill of you; the "@" mark and the spoken "mentions you" for messages the push rules highlighted, the Mentions list's records) | `mentions.md`, `push.md` (`.m.rule.is_user_mention`, `.m.rule.is_room_mention`), owner decision 16, answers 6 and 17 | [C6], [S11] |
| Search (local and server) | `search.md`, W6.3 | [S6] |
| Spaces | `spaces.md` | [S5], [S16] |
| Favourites and low priority | `tags.md` | [C2], [S4] |
| Move to Low Priority and back (set and clear `m.lowpriority`; the Conversation menu item, CR-W14-24) | `tags.md`, `tags.yaml` setRoomTag and deleteRoomTag | [S4], [S29] |
| User tags (show, filter, add, remove) | `tags.md` (`u.*`, names with no namespace), `tags.yaml` | [S4], [S5] |
| Mark as Unread | `read_markers.md` "Unread markers" (added in v1.12; no server requirement), `m.marked_unread` | [S4], [S29] |
| Forget a conversation the account left, or was removed or banned from; removed and banned conversations held in the list until forgotten (owner decision 16, answer 18) | `leaving.yaml` `forgetRoom`, `capabilities.yaml` `m.forget_forced_upon_leave`, `definitions/sync_filter.yaml` `room.include_leave`, `client-server-api` "Leaving rooms" (kick and ban), DC 10.5, DC 16 | [S4], [C4], [C14], [S29], [S30] |
| Held conversation bars: "You left this conversation", "You were removed from this conversation" and "You were banned from this conversation", each with Forget Conversation… (on the removed and banned bars, Remove from List… where the server forgets on leave or for a guest, as on the held row) and, where the join conditions allow, Rejoin or Ask to Join, or Go to New Room in an upgraded room (owner decision 16, answer 18) | `_index.md` "Room membership", `leaving.yaml`, `m.room.member` (`sender`, `reason`) | [C14], [S4] |
| Copy Link to Conversation (room link with `via`) | `appendices.md` "Routing" and matrix.to | [S4] |
| Hide Alerts for any conversation | `push.md` room and override rules, `pushrules.yaml` | [S4], [S13] |
| Mentions list (highlight records only: mentions of you, `@room`, keywords, highlight rules) | owner decision 16, answer 17, PN notification records with their kind (W7.2), `push.md` `.m.rule.is_room_mention` | [S5], [S28] |
| Pinned messages (Pin and Unpin at the `m.room.pinned_events` state level) | ES 1.8.5 actions, `m.room.pinned_events`, DC 13.3 | [S8.5], [S13] |
| Copy Link (a permalink with `via` servers), Forward, Report (`reportEvent`), View Source, Share | ES 1.8.5 actions, `appendices.md` "Routing", `report_content.md` | [S8.5], [S30] |
| Direct messages, New Message | `dm.md` | [S17] |
| Room creation, invites, knocks, previews, upgrades | `create_room.yaml`, `inviting.yaml`, `knocking.yaml`, `room_previews.md`, `room_upgrades.md` | [S15], [S17], [S18] |
| Room links that ask to join (`matrix:` URI `action=join`, CR-W14-24) | `appendices.md` Matrix URI scheme (query `action`), `joining.yaml`, `knocking.yaml`, the v1.12 and v1.14 changelogs (`server_name` deprecated, then removed) | [S15], [S30] |
| Join and Ask to Join by join rule, allow list, room version, server version and guest access; Cancel Request, Ask Again; Join, Decline and Block on an invite | `knocking.yaml`, `_index.md` "Knocking on rooms", "Restricted rooms" and "Joining rooms", `rooms/_index.md` "Feature matrix", `capabilities.yaml` `m.room_versions`, `guest_access.md`, `leaving.yaml`, `ignore_users.md` | [C14], [S15] |
| Go to New Room (one gate, [C14]'s `offer(for:)`: the successor's version in `m.room_versions` and its join rule from its summary for a full account, its guest access for a guest; replaced by a caption where the join can't work; shown only on the [C14] bar, joined, held after a leave from this Mac or a removal, or in a preview whose state names the successor; [C11]'s tombstone line states the upgrade with no action) | `room_upgrades.md`, `room_summary` (v1.15), `guest_access.md`, `capabilities.yaml` `m.room_versions` | [C14], [C11] |
| Send permissions (read-only composer, Add menu items, slash command refusals; a guest's Stickers, Poll and encrypted sends only on servers that advertise v1.2) | room version auth rules (`rooms/v12.md` rule 8), DC 9.7, `guest_access.md` | [C13], [C14], [S11] |
| Invitation blocking | `invite_permission.md` (v1.18) | [S24] |
| Ignore users (Block) | `ignore_users.md` | [S13] |
| Directory and aliases | `directory.yaml`, `list_public_rooms.yaml` | [S16] |
| Mutual rooms (Shared Conversations) | `mutual_rooms.md` | [S13] |
| Presence | `presence.md` | [S13] |
| Server notices | `server_notices.md` | [S4] |
| Moderation (remove, ban, unban), room settings, ACL (edited by those with power, shown to others) | `banning.yaml`, `kicking.yaml`, `server_acls.md`, MAP §18 | [S13], [S18] |
| Encryption, verification, recovery, devices | EI, `device_management.md`, `secrets.md` | [S14] |
| Calls (voice and video), and who may place and answer one (two joined members, the room's power to send `m.call.invite` and `m.call.answer` as sent on the wire, `placeCall`) | `voip_events.md` ("Security considerations" for two members), `m.room.power_levels`, ES 1.6.1, ES 1.6.7, CR-W14-17 | [S25] |
| Screen sharing during a call, the call window of a call placed by sharing (the menu item that places it is W14.3's, CR-W14-24), and the ring, answer and window of an incoming call placed by sharing | `voip_events.md` "Streams", `sdp_stream_metadata.yaml` (`m.screenshare`), `m.call.negotiate.yaml`, `m.call.sdp_stream_metadata_changed.yaml`, CR-W14-17 (replaces CR-W11-5's always-disabled control) | [S25] |
| Call hold and resume | `m.call.negotiate.yaml` lines 5-8, `m.room.power_levels`, ES 1.6.4, CR-W14-17 | [S25] |
| Voice to video upgrade, remote upgrade and downgrade | `m.call.negotiate.yaml` lines 5-6, `m.room.power_levels`, ES 1.6.4, CR-W14-17 | [S25] |
| Remote camera off, remote screen share, and which incoming streams are drawn | `voip_events.md` "Streams", `m.call.sdp_stream_metadata_changed.yaml`, `sdp_stream_metadata.yaml` (`video_muted`, purposes), CR-W14-17 | [S25] |
| Share My Screen: a call that starts by sharing a screen or window (`sdp_stream_metadata` purpose `m.screenshare`; owner decision 16, answer 4, CR-W14-24) | `voip_events.md` "Streams", `components/sdp_stream_metadata.yaml` | [S25], [S29] |
| Notifications and push rules | `push.md`, PN | [S13], [S24], [S27] |
| Link previews in unencrypted rooms | ES 1.5.8 | [C6] |
| Gallery (photos and documents) | ES 5.1 gallery query, ES 1.8.1 | [S13], [S26] |
| Multiple accounts | `AccountKey`, MAP §19 | [S19] |
| Sign-in, registration, OAuth, SSO, device grant | `login.yaml`, `sso_login.md`, ES 1.4.3 | [S22] |
| OAuth 2.0 aware sign-in and account creation (`oauth_aware_preferred`, `action=register`, `prompt=create`) | `_index.md` "OAuth 2.0 aware clients", `sso_login_flow.yaml`, `sso_login_redirect.yaml`, `registration.yaml`, EI S14 | [S22] |
| Identity provider pictures on sign-in buttons | `sso_login_flow.yaml` (`icon`), owner decision 16, answer 1 | [S22] |
| Sign-in with an email address or phone number | `login.yaml`, `user_identifier.yaml` | [S22] |
| Password requirements and the weak-password refusal | `_index.md` "Password management" (`M_WEAK_PASSWORD`) | [S22] |
| Terms acceptance at registration | `_index.md` "Terms of service at registration", `m.login.terms_params.yaml` | [S22] |
| Phone number registration stage | `_index.md` `m.login.msisdn`, `registration.yaml` `/register/msisdn/requestToken` | [S22] |
| Browser steps of interactive authentication (`m.oauth`, SSO, fallback) | `_index.md` `m.oauth` and "Fallback", `m.oauth_params.yaml` | [S22] |
| Password reset when signed out | `password_management.yaml`, `request_token_response.yaml` (`submit_url`) | [S22] |
| Server discovery problems and user limits at sign-in | `_index.md` "Well-known URIs", `M_USER_LIMIT_EXCEEDED` | [S22] |
| Sign-in codes (get one; sign in with one) | `login_token.yaml`, `m.get_login_token` capability, `login.yaml` (`get_login_token`) | [S14], [S22] |
| Key storage state and its repairs | `end_to_end_encryption.md` "Recommended client behaviour", EI 1.26 | [S14], [S24] |
| Key backup on and off | `m.key_backup` (v1.19), EI 1.27 | [S14], [S24] |
| This Mac's verification and identity reset, export and import of message keys (Settings rows) | `end_to_end_encryption.md` "Cross-signing", "Key exports"; EI | [S14], [S24] Privacy & Security |
| Verification: emoji or numbers, requests without a shared method, own-device requests, why a verification ended | `end_to_end_encryption.md` "Key verification framework", SAS and QR sections | [S14] (with the own-device request line W14.11 draws in the [S20] footer), [S27] |
| Health tiers, quit sheet, export logs | ES 1.8.11, PN | [S20], [S30] |
| Active server notices (pinned `m.server_notice` events) | `server_notices.md` (client behaviour), `m.room.pinned_events` | [S20] |
| Resource limit with the administrator's contact | `M_RESOURCE_LIMIT_EXCEEDED` (`admin_contact`), DC 6.3 | [S20] |
| Locked account's hidden interface, suspended account's card | client-server API, account locking (v1.12) and suspension (v1.13); ES 1.4.5 | [S3], [S20], [S31] |
| Contact Server Support | `support.yaml` (v1.10), ES 3.1 | [S29], [S30] |
| Consents and outcomes of signing out everywhere and deactivation | `logout.yaml` (`logout_all`), `account_deactivation.yaml` (`erase` v1.10), EI 1.34 | [S30] (the buttons and their gates: [S24], 3.24.1) |
| Display density | ES 1.8.4 | [C4] |
| Transcript text size | ES 1.8 (Bigger, Smaller, Actual Size) | [S24], [S29] |
| Message times | ES 1.8.9 | [D19] |
| Jump to date (CR-W14-26) | `room_event_by_timestamp.yaml` (v1.6), DC 9.9 Jump to date, DC 7.5 | [S8.6], [S29] |
| Opening a linked or searched message, and why it cannot be shown (CR-W14-26) | `event_context.md`, `event_replacements.md` Permalinks, DC 7.5 | [S8.6] |
| Not Delivered, Try Again and Delete Message for unsent messages; account and server limits on sending (CR-W14-26) | `instant_messaging.md` (unsent messages), `_index.md` (`M_USER_LIMIT_EXCEEDED`, `M_RESOURCE_LIMIT_EXCEEDED`, account locking and suspension) | [S12], [C8] |
| Media captions, custom emotes and inline images (show) (CR-W14-26) | `instant_messaging.md` (captions, `img`), `image_packs.md` | [C6] |
| System lines for membership changes and reasons, knocks, server ACL changes, third-party invites, the policy server and upgrades, with links between an upgraded room and its predecessor (Go to Earlier Room or Join Earlier Room, offered to a guest by the old room's guest access; a join refused with `M_FORBIDDEN` ends it, account restrictions and limits keep it), and calls Fabric did not ring for (CR-W14-26) | `m.room.member` transition table, `server_acls.md`, `third_party_invites.md`, `policy_servers.md`, `room_upgrades.md`, `guest_access.md`, `voip_events.md` Invitees | [C11] |
| Message authenticity, messages from unverified devices, history shared with keys (CR-W14-26) | `end_to_end_encryption.md`, EI 1.23, 1.30, owner decision 16, answer 5 | [S8.3], [C11] |
| Account moderation (lock, suspend, sessions and connections) | `admin.md`, `admin.yaml`, capability `m.account_moderation` | [S13] |
| Pending third-party invitations | `third_party_invites.md`, `m.room.third_party_invite` | [S13] |
| Remove, Cancel Invitation, Ban and Role in the member menu, role text from power levels (Creator for room version 12 creators) | `kicking.yaml`, `banning.yaml` (`ban`), rooms v12 power rules | [S13] |
| Shared history indication | `end_to_end_encryption.md` (shared history), `history_visibility.md`, EI 1.30 | [S13] |
| Message key sharing per conversation | `end_to_end_encryption.md` (sharing with cross-signed devices), EI 1.18, owner decision 16, answer 15 | [S13] |
| Status messages and last active times of others | `presence.md`, `presence.yaml` (getPresence) | [C17], [S13] |
| A person's local time | `profile.yaml` (`m.tz`), owner decision 16, answer 7 | [S13] |
| Report a conversation | `report_content.yaml` `reportRoom`, v1.13 | [S13], [S30] |
| Report a person | `report_content.yaml` `reportUser`, v1.14 | [S13], [S30] |
| Details of a conversation the account was removed or banned from or left from this Mac (what was received, Forget Conversation… or Remove from List… in place of Leave) | `leaving.yaml` `forgetRoom`, `capabilities.yaml` `m.forget_forced_upon_leave`, `m.room.member` own membership, owner decision 16, answer 18 (removed or banned conversations held until forgotten; one left on another device leaves the list) | [S13] |
| A guest's state writes (moderation, roles, name and photo, settings, pins) from v1.2 | `guest_access.md` (`PUT /rooms/{roomId}/state/{eventType}/{stateKey}`, added in v1.2) | [S13] |
| Message a person from their page | `dm.md`, DC 9.5 `DirectRooms.existing` | [S13], [S17] |
| Own profile name, photo and time zone | `profile.yaml`, `content_repo.md`, `m.profile_fields` (`m.set_displayname`, `m.set_avatar_url` below v1.16) | [S24] Accounts |
| Own presence and status message | `presence.md`, `presence.yaml` | [S24] Accounts |
| Contact addresses (email and phone) | `administrative_contact.yaml`, `m.3pid_changes`, `request_token_response.yaml` | [S24] Accounts |
| Identity server choice, terms, discoverability | `identity-service-api.md` (registration, terms, `/validate` sessions), `bind3PID`, `unbind3pidFromAccount`, `m.identity_server`, `m.accepted_terms`, client-server `_index.md` "Notes on identity servers" | [S24] Accounts |
| Password, sign out everywhere and deactivation (W14.13's consents) | `password_management.yaml`, `logout.yaml`, `account_deactivation.yaml`, `m.change_password`, OAuth 2.0 account management | [S24] Accounts |
| Devices list, rename, sign out, Get Sign-In Code… (W14.11's sheet) | `device_management.md`, `login_token.yaml`, `m.get_login_token`, OAuth `org.matrix.device_delete`, `org.matrix.device_view`, `org.matrix.devices_list` | [S14], [S24] Accounts |
| Other apps that get notifications (pushers) | `pusher.yaml`, `push.md` | [S24] Notifications |
| Blocked People list | `ignore_users.md` | [S24] Privacy & Security |
| Key sharing policy | `end_to_end_encryption.md`, EI 1.18 | [S24] Privacy & Security |
| Account suspended or locked | client-server `_index.md` "Account locking", "Account suspension" | [S20], [S24] |
| Room previews and peeking (the preview pane and its live peek of world-readable rooms; a guest's summary and directory list read without its token, ES 1.3.7, the list without search terms; the bar's join conditions are [C14]'s, the intro and summary [C23]'s) | `room_previews.md`, `room_summary.yaml`, `peeking_events.yaml`, `history_visibility.md`, `guest_access.md`, `list_public_rooms.yaml` | [S15], [S16] |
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
| Authenticity in notifications (bridged messages warned as from an unconfirmed sender, messages from unverified devices without content) | `end_to_end_encryption.md` lines 68 to 71 and 81 to 91, EI 1.23, PN 1.7.10, owner decision 16 answer 5, CR-W14-16 | [S27] |
| Dock menu "Not Delivered" section listing conversations whose messages are blocked or failed (opens each at its oldest such message) | `instant_messaging.md` (unsent messages), 3.11's failure table | [S28] |
| Dock menu "Show All Mentions" opening the Mentions list (one per account, in a submenu, with several accounts) | the highlight records of the stored, bounded history of highlight and notify decisions that W7.2's repair adds (CR-W14-16), owner decision 16 answer 17 and the owner's ruling of 2026-10-22 on it (highlight records only) | [S28] |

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
| D2 | Sent bubbles take Messages' position gradient between ChatKit's two blue stops, with the visible transcript spanning t = 0 (top) to t = 0.6 (bottom) in dark [M 09, 10a] and t = 0 to 1 in light, so light reaches system blue at the composer (owner decision 5; section 2.7). Flat colour is the fallback only if P5 or ES-B4 fails. | The captures show a subtle shift, about #3E9AFF near the top to #1F95FF near the composer, which this model reproduces within ΔE 1.5. | P5 passed (W14.0, 2026-10-22: 0.018 ms p99 per frame); ES-B4 still gates in W14.5 and W13.2 |
| D3 | Own messages in a room without end-to-end encryption use ChatKit's green bubble pair. Other people's bubbles stay grey. | Green already means "not end-to-end encrypted" to every Messages user. | Approved by the owner, 2026-10-09 |
| D4 | Composer placeholder: "Message" in encrypted conversations, "Unencrypted Message" in others, "Reply" in the reply overlay [M 17]. | Messages names the channel ("iMessage" [M 09]); Fabric names the one fact that differs. | Stands: no change asked at checkpoint 1 (2026-10-09) |
| D5 | Conversation rows are 86 pt with a 40 pt avatar and a two-line preview [M 08, 09]. View > Use Compact Rows gives 52 pt rows (ES 1.8.4). | Measured pitch and selection height. | |
| D6 | The title chip is a 40 pt avatar above a 29 pt glass capsule with the name and a faint `chevron.right`, overlapping by about 3.5 pt, spanning 7.5 to 73 pt from the window top [M 09]. Groups show a 35 pt member composite on its faint disc, 9 to 44 pt, resting on the capsule's top edge, above "N People ›" [M 50a]. P1 tried a centred toolbar item view first, then a centred overlay in the content layer; the 28 pt single-row capsule was the last fallback. | Messages' chip clearly overhangs the toolbar row. | Settled by P1 (W14.0, 2026-10-22): the toolbar item view, 52 pt tall by Auto Layout, with the window routing clicks in the overhang (C16) |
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
| D21 | The six classic reactions (❤️ 👍 👎 😂 ‼️ ❓) render as Fabric-drawn colourful glyphs: SF Symbols with palette colours and a vertical gradient Fabric draws (2.8; P7 found the system's gradient mode draws flat), and "HA HA" as SF Pro Rounded heavy text [M 12, 13]. Other keys render as emoji or pack images. A cluster shows up to three badges plus a count when more people reacted [C9]. | Apple's tapback art cannot ship; system symbols with system colours give the same dimensional look. | CP2 |
| D22 | Display names are never coloured per person [M 50a]. Two people with the same name are told apart by the server part of the user ID in secondary text. | Colour cannot carry identity for colour-blind users. | |
| D23 | People without a photo get the violet-grey monogram gradient in dark [M 09, 50a] and the system grey monogram in light (owner decision 6). Groups use member composites [M 09, 50a, 50b]. Rooms without a photo and without members to compose (public rooms seen before joining, rooms over 50 members) get a monogram on one of eight system hues picked from the room ID. | Messages' look; a 5,000-member room has no meaningful composite. | Settled by owner decision 6 |
| D24 | In standard contrast, bubble and poll colours match Messages even where white text is below 4.5:1. Under Increase Contrast every pair meets 4.5:1 (section 2.6). | The basis is Messages; Increase Contrast is the system's answer for people who need more. | Stands: no change asked at checkpoint 1 (2026-10-09) |
| D25 | Compose sits 8 pt inside the transcript's leading edge [M 09]. | Measured. | |
| D26 | Call is a menu toolbar item with the `video` glyph [M 09]: Video Call, Voice Call, a separator and Share My Screen… (CR-W14-24). It is shown in a joined conversation under 3.29's call facts (exactly two joined members, power to send `m.call.invite`, `placeCall`). While the account's call in this conversation rings, connects or is live it becomes a green prominent "Join" item, enabled (a Join that answers a ring is disabled offline, and where the room refuses the user `m.call.answer` the item stays the disabled `video` item, 3.25), until that call ends; 3.29 gives every call state. | FaceTime's own Join; one control. | |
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

Owner decisions 15 and 16 (2026-10-22) change the design as follows. Decision
15 is the gating rule of 3.0. Of decision 16's answers, these change surfaces;
the others change only the engine or record a choice.

| Answer | What changes | Where |
|--------|--------------|-------|
| 1 | Each sign-in provider button shows the server's `icon` small and leading; the name alone when it cannot be fetched. | [S22] |
| 2 | Room Settings > Moderation gains a Policy Server row with Set… and Remove. | [S18] |
| 3 | New Group or Room gains a per-person Co-creator option under People, for room version 12 or later. | [S17] |
| 4 | The call window's Share My Screen works at any time once a call is connected, and Share My Screen… in the Conversation menu and the toolbar's Call menu places a call that starts by sharing. | [S25], [S29] |
| 5 | A message from a device its owner has not cross-signed is collapsed behind Show Message; notifications and previews leave out its text. | 3.8.3, [S4], [S27] |
| 6 | A pill that names you is drawn in the accent colour; a mention without a pill gets an "@" mark beside the bubble. | [C6] |
| 7 | Settings > Accounts gains "Share my time zone"; a person's details show their local time. | [S24], [S13] |
| 8 | A one-time sheet chooses the identity server; Settings can change it. | [S17], [S24] |
| 9 | Maths messages are typeset (W12.6), with the LaTeX source on demand. | [C6] |
| 15 | The key-sharing policy has a setting and a per-conversation override. | [S24], [S13] |
| 17 | A Mentions list of highlight records only (mentions of you, `@room`, keywords and highlight rules), reached from the Filter menu and the Dock menu's Show All Mentions item. | [S5], [S28] |
| 18 | A conversation you were removed or banned from stays in the list as a held conversation, with a line saying so and Forget Conversation…; one you left on another device leaves the list. | [S4], [C14], [S29] |
| 19 | A formula's tooltip on hover and its VoiceOver reading give its LaTeX source; formulas show the sender's HTML until W12.6 lands. | [C6] |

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
| `codeRadius` | 6 | code blocks and inline code backgrounds; the reply quote's thumbnail [C10] | [R] |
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
| `searchFieldFrame` | 8 to 312 pt across, 62 to 98 pt from the window top (36 pt tall) in a 320 pt sidebar | `NSSearchField` with `controlSize = .extraLarge` in the accessory (P4: `.large` is 28 pt tall on this SDK, `.extraLarge` exactly 36); see 2.9 for the insets | [M 09] |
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
| `tapbackGlyphs` | `systemYellow` (thumbs up), `systemOrange` (thumbs down), `systemBlue` (HA HA), `systemRed` (‼), `systemPurple` (?) | same | same | same | filled with Fabric's vertical gradient, lifted `tapbackGlyphLift` toward white at the top (2.8) [M 12, 13, 71] |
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
- The fallback of D2 replaces `fill` with the bottom stop. It is not taken:
  P5 (4.2) measured the recolour at 0.018 ms of main-thread time per frame at
  p99 in a release build, against a 1 ms budget; only an ES-B4 failure would
  bring it back.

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
| Filter menu, Matrix filters (CR-W14-18) | under Filter By: `at` (Mentions), `tag` (Tags); `at` also on the empty Mentions list | Filter menu, sidebar | look [M 41a] |
| Go Up, jump to latest | `chevron.up`, `arrow.down` | floating buttons | [R] |
| Mention jump, mention mark | `at` | floating button, sidebar gutter | [R] |
| Mark as Unread or Read, Hide or Show Alerts | `message.badge.filled.fill` (Mark as Unread), `message.fill` (Mark as Read), `bell.slash.fill` (Hide Alerts), `bell.fill` (Show Alerts); `bell.slash` in a muted row | swipe actions, rows | [M 09]; the glyph changes with the title, as Mail's Unread and Read swipes and Messages' bell do [R] (CR-W14-18) |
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
| Opens the server's website | `arrow.up.forward.app`, trailing on the button | Settings buttons that open the account page [S24] | [R] |
| Contact addresses | `envelope`, `phone`, hierarchical | Settings > Accounts email and phone list | [R] |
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
.bold)` and `SymbolConfiguration(paletteColors: [glyph colour])`, and Fabric
fills it with its own vertical gradient: the symbol's coverage, from the glyph
colour blended `tapbackGlyphLift` (0.146) toward white at the top to the glyph
colour at the bottom [M 71], which gives the dimensional look of [M 12, 13].
The renderer draws the symbol, then the gradient over it with the source-in
blend mode. P7 (4.2) found that `SymbolConfiguration(colorRenderingMode:
.gradient)` draws pixel for pixel what `.flat` draws in Fabric's drawing, so
the system mode cannot give the look. "HA HA" is two lines of 7 pt SF Pro
Rounded heavy (`withDesign(.rounded)`) whose glyph outlines clip the same
gradient. On an own badge every glyph is white and flat. P7 rendered the six
at 1x and 2x on grey and blue badges, with the system mode and with Fabric's
gradient, for checkpoint 2.

### 2.9 Glass and materials

Three layers, back to front (LANG §3.2): content (transcript, list contents),
structural material (the system sidebar and inspector), floating controls
(glass).

| Element | Glass | API | Source |
|---------|-------|-----|--------|
| Toolbar items: Filter, Compose, Video Call, Show Sidebar | system | plain `NSToolbarItem` with an SF Symbol `image`, `isBordered = true`; `NSMenuToolbarItem` for Filter and Call; Fabric draws no background | [M 09] |
| Join (live call) | system, tinted | `NSToolbarItem.style = .prominent`, `backgroundTintColor = .systemGreen` | [R] |
| Title chip capsule | glass | [C16]; exactly one glass layer (P1 found no toolbar item platter on a view item with `isBordered = false`) | [M 09] |
| New Message "To:" capsule | glass | [S17] | [M 01 to 03] |
| Sidebar search field | system | `NSSearchField`, `borderShape = .capsule`, `controlSize = .extraLarge` (P4), in a top-aligned split-item accessory with `automaticallyAppliesContentInsets = false` (otherwise the accessory insets its view 10 pt a side and the capsule lands at 18 to 302) and `preferredScrollEdgeEffectStyle = .soft` (the default hard edge draws a full-width hairline under the accessory, which Messages does not have [M 09, 41b, 50a]); the field's frame is `searchFieldFrame`, its cell centres the placeholder and the magnifier on the capsule's midline | [M 09] |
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
- Order (CR-W14-18, `tags.md`): tiles follow `m.favourite`'s `order`, 0
  first; favourites without an `order` come after those with one, then by
  recent activity. The order comes from W3.4's sort key and the grid never
  re-sorts it. Favourites past nine continue as conversation rows in the same
  order, each with `pin.fill` [C4].
- In a space scope the grid shows that space's favourites only. With the
  Unread or People filter on, the grid is hidden [M 41b]; so it is with
  Mentions or a tag filter [S5].
- Writing the order: every pin goes through `RoomActions.pin` with an order
  inside [0, 1] (`tag.yaml`). Unpin and drag out send `RoomActions.unpin`,
  which removes `m.favourite`. The tile moves on the echo, as every list change
  does. Only favourites with an `order` are counted as neighbours, because
  `tags.md` puts every favourite without one after them and Fabric writes no
  order for a room it was not asked to move:
  - Context-menu Pin places the room after the last ordered pin
    (`PinOrder.appending`: 0.5 when no favourite has an order, otherwise
    midway between the highest order and 1). When no number lies strictly
    between the highest order and 1 (another client wrote 1, or an order above
    1), Pin renumbers with `PinOrder.spread` as a drop does (below), the pinned
    room last. With favourites without an order on the account (written by
    other clients), it lands before them, so "last" means last of the ordered
    pins. With nine or more favourites before it, the room becomes the next
    `pin.fill` row [C4] instead of a tile.
  - A drop, whether a new pin or a move inside the grid, writes
    `PinOrder.between` the nearest ordered tile before the drop point and the
    nearest after it (0 when there is none before, 1 when there is none
    after), so the tiles on either side keep their orders. A drop point at or
    among favourites without an order snaps to just after the last ordered
    pin: the insertion indicator never shows between two of them, because a
    room cannot be ordered among rooms that have no order.
  - When no number lies strictly inside the gap and inside [0, 1] (a drop
    before a first tile whose order is 0 or below, two neighbours with equal
    orders, or a gap too narrow for a `Double` midpoint), the drop renumbers:
    `PinOrder.spread` gives the ordered pins, the dropped room in its new
    place, the orders i / (n + 1) for i = 1 to n, and `RoomActions.pin` writes
    each room whose order changes. A pin changes other rooms' orders only
    here and in the context-menu Pin with no number above the last ordered
    pin. `PinOrder.spread` is W14.4's addition to `PinOrder.swift`
    (`Sources/FabricPresentation/RoomList/`).
  - Orders as received: the grid shows every favourite where its `order`
    sorts, as W3.4's key gives it, including an order below 0 or above 1 that
    another client wrote (Fabric shows what it receives); an `order` that is
    not a number reads as none (`TagContent`). Fabric never writes an order
    outside [0, 1]: a computed order that would fall outside it renumbers
    through `PinOrder.spread`, which brings the out-of-range orders back inside
    with the other rooms whose order changes.
- Pinning a Low Priority conversation takes it out of Low Priority:
  `RoomActions.pin` removes `m.lowpriority` before it adds `m.favourite`.
- Gating fact: the account (`AccountCapabilities.tagRoom`). Room tags are in
  every version Fabric speaks, so no server version hides them. A guest has no
  tags (ES 1.4.7): Pin and Unpin are absent from its menus, and its grid and
  rows accept no drop. A favourite synced from another client is always shown.
- Checks: geometry at sidebar widths 220, 320 and 420, with 1, 2, 3, 5 and 9
  pins (partial lines centred); drag pin and unpin through
  `NSDraggingDestination` in process; the grid is one accessibility list whose
  items read "Pinned, Alice, unread"; the written `order` of a context-menu pin
  (no ordered pins; three ordered pins; three ordered pins and two favourites
  without an order, where the new tile is fourth and the two follow it; nine
  favourites, where the new room is a `pin.fill` row), a drop between two
  tiles, a drop before the first tile, a drop among favourites without an
  order (it lands after the last ordered pin), and the renumbering cases (a
  first tile at 0, equal neighbours, a context-menu Pin with the last ordered
  pin at 1, a drop beside a received order of 1.5), where only the rooms
  whose order changes are written and every written order is inside [0, 1];
  renders of the grid with nine tiles and two `pin.fill` rows.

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
  after the time with a tooltip, ES C88), from an unverified device ("Alice
  sent a message from an unverified device" in place of the text, never the
  text itself, when the latest message is collapsed by 3.8.3's
  `notCrossSigned` row; owner decision 16, answer 5). Group previews start
  with the sender's first name and a colon.
- Space badge: in the Messages scope, a room that belongs to exactly one
  top-level space shows that space's avatar as a [C1] badge, when the room's
  avatar is a single circle (a photo or a room monogram). A room shown as a
  member composite carries no badge (C1).
- Pinned beyond nine: `pin.fill` at 10 pt after the name, in `m.favourite`
  order after the ninth tile [C2].
- Leaving (CR-W14-18): while a leave started on this Mac is queued and not
  yet confirmed by the server, the row keeps its joined look and its menu,
  and the preview reads "Leaving…" in `rowPreview`, as the composer bar reads
  "Joining…" [C14]. A refused leave returns the row to its joined preview
  (3.30's Can't Leave alert says why).
- Left (CR-W14-18): a held row [S4], with no unread mark, the time
  unchanged, and one of these previews in `rowPreview`. "You left this
  conversation": a leave from this Mac (from the row's own menu, swipe or
  VoiceOver action, or from the Conversation menu, whether or not the row was
  selected), once the server has confirmed it. "You were removed from this
  conversation" or "You were banned from this conversation": a removal or a
  ban, whenever it happened and whichever conversation was open (owner
  decision 16, answer 18); when the membership event gives a `reason`, the
  second preview line holds it in quotation marks, truncated at the tail, as
  [C11]'s line does ("Posting spam links"). A leave from another
  device has no left variant: that row leaves the list [S4].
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
  trailing corner, mirrored in right-to-left layouts. The control points were
  fitted in prototype check P9 (4.2) to the silhouettes of both tails of 09
  and are frozen. For a sent bubble whose body's bottom trailing corner is
  (X, Y), in points times `s`, y down: the side edge runs straight down from
  the top corner's arc to (X, Y − 13.5); a cubic to the waist (X − 7.5,
  Y − 2.25) with controls (X − 1, Y − 7.5) and (X − 5.25, Y − 4); a cubic to
  the tip (X − 6.25, Y + 5) with controls (X − 9.5, Y + 1.75) and (X − 6.5,
  Y + 3.5); a cubic back to the bottom edge at (X − 17, Y) with controls
  (X − 9.25, Y + 6.25) and (X − 12.5, Y + 2); then the bottom edge runs
  straight to the bottom leading corner's arc. There is no bottom trailing arc.
  The lowest point of the tail is 5.23 pt below the body and 7.39 pt in from
  the side edge (`tailDrop` and `tailInset` within their tolerance), and no
  point passes the side edge. Received bubbles mirror the path. Against 09 at
  8x this path scores an intersection over union of 0.956 (sent) and 0.958
  (received) over the tail region.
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
  the bubble's text colour; `@room` the same. Bold, italic, underline and
  strikethrough render as sent [M 24d].
- Mentions of you (owner decision 16, answer 6; `mentions.md`, `push.md`):
  each message item carries two facts, both from the A123 repair (4.4):
  which of its pills name the account's user, and whether the account's
  push rules highlighted it (the `highlight` tweak of PN's evaluation of
  the event, W7.2). The rules that highlight are the default
  `.m.rule.is_user_mention` when `m.mentions.user_ids` lists the user, the
  default `.m.rule.is_room_mention` when `m.mentions.room` is true and the
  sender's power level reaches the room's `notifications.room` level
  (`m.room.power_levels`, 50 when absent; the
  `sender_notification_permission` condition, `push.md` 564 to 596), a
  keyword, and any other highlight rule the account holds, including the
  legacy display-name and `@room` rules a server older than v1.17 may still
  serve. An `m.mentions.room` from a sender below that level highlights
  nothing and mentions no one. The own-mention flag is set when either fact
  holds. It is never set on the account's own messages, so neither the
  accent pill nor the mark below ever applies to a sent bubble, and the mark
  cannot land on the leading side where the failure icon sits [S12]. A pill
  that names you is bold in
  `controlAccentColor` on a received bubble (the colour `statusInteractive`
  already uses); a pill naming you inside your own message (a note to
  yourself) stays in the bubble's text colour, as every pill there does.
  Pills of other people stay in the text colour.
  A highlighted message without a visible pill of you (only `m.mentions`, a
  keyword or `@room`) gets the mention mark: `at` at 12 pt × s in `unread`
  colour, outside the bubble on the side away from the sender, `space6` from
  the bubble edge, centred on the bubble's last line; it is the same "@" the
  sidebar uses for a mention (principle 6). When the bubble also has an
  authenticity glyph [S8.3], the mark sits nearer the bubble and the glyph
  `space4` beyond it; with View > Show Times the time follows both. The mark is
  not a control and not a separate VoiceOver stop. A highlighted message's
  label adds "mentions you" after the body, with or without a pill of you.
  The highlight is the fact that makes a highlight record, so the mark,
  "mentions you" and the Mentions list (owner decision 16, answer 17: the
  highlight records only, never records that only notify) hold the same
  messages. A pill of you on a message the push rules did not highlight is
  the one difference: since v1.17 a pill alone highlights nothing
  (`mentions.md` 6 to 7, `push.md` 381 to 384 and 417 to 418), so a bridged
  message or an older client's message whose `m.mentions` leaves the user
  out draws the accent pill, as `mentions.md` 84 to 88 asks of a mention of
  the current user whether or not it notifies, but carries no mark, its
  label adds no "mentions you" (VoiceOver reads the pill's text as part of
  the body), and the Mentions list does not hold it. Whether the message
  notified is the push rules' answer and shows only in the notification and
  the unread counts. Received content always shows; nothing here depends on
  the server's version.
- Custom emotes and inline images (`image_packs.md` 105 to 150,
  `instant_messaging.md` `img`): ES's `MessageTextView` draws each
  `InlineImage` span from its `mxc` source through FabricMedia's
  `MediaRepository` (the thumbnail, authenticated media where the server
  offers it, cached); no other scheme is ever fetched. A custom emote
  (`data-mx-emoticon`) is one line height tall, so it follows the transcript
  text size (image_packs.md 144 to 147: the client overrides the height, and
  the omitted `width` keeps the image's aspect ratio); its width comes from
  that ratio, at most three line heights, a wider emote being scaled down to
  fit. ES's `InlineWriter` reserves the width from the `img` tag's `width`
  and `height` when both are present and a one-line-height square otherwise;
  when the image arrives with another ratio the row is re-measured as an
  anchored update (ES C93). Another inline picture keeps its declared aspect
  ratio, at most two line heights tall and never wider than the text column.
  Loading follows the 3.0 rule: nothing for 150 ms, then the reserved rect in
  `skeleton`. A
  fetch that fails re-measures that row with the image's `alt` text (an
  emote's `:shortcode:` when it has none) in the text colour, applied as an
  anchored update (ES C93), so a broken emote reads as words, never as a grey
  box. Hovering an emote shows its `title` (the `:shortcode:`) as a standard
  tooltip; hovering a picture shows its `alt` text. VoiceOver reads the `alt`
  text in the message's label. An animated emote plays and pauses as the
  Animated images bullet below says, but has no play circle, no Return and
  no "Play" action: when the user's settings stop playback it stays on its
  first frame, as Messages leaves an inline Genmoji still, and a message
  whose only animation is an emote has no "Play" custom action (the action
  belongs to a message that is itself an animated image or sticker). A
  message made only of one to
  three emotes or emoji (mixed allowed) follows the emoji-only rule: `bare`,
  each emote one `bubbleEmojiOnly` line tall (the MAY of image_packs.md 148).
  Messages draws Genmoji and inline images the same way, at text height inside
  the bubble with nothing around them. Received content: never gated.
- Maths (`instant_messaging.md` Mathematical messages; owner decision 16,
  answer 9): an inline (`span`) or block (`div`) formula with
  `data-mx-maths` draws as W12.6's typesetter lays it out, in the bubble's
  text colour and transcript scale; a block formula takes its own line. A
  formula the typesetter cannot set, or any formula before W12.6 lands,
  shows the sender's HTML version. The LaTeX source is the on-demand view:
  hovering a formula shows its source as a standard tooltip, as an emote
  shows its shortcode, and VoiceOver reads the source in the message's
  label. Owner decision 16, answer 19 confirms this source view and that,
  until W12.6 lands, every formula shows the sender's HTML version (the A65
  repair, W3.5, 4.4) with the tooltip and the label still giving the LaTeX
  source; `mathsFormulaShowsItsLaTeXSourceOnHover` checks both, before and
  after W12.6. Received content: never gated.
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
- Captions (`instant_messaging.md` 355 to 388: a media event whose `filename`
  is present and differs from `body` carries a caption, which clients MUST
  render): the caption is a text bubble of its own directly under the media
  bubble or file card, in the same run, `runInnerGap` apart, on the sender's
  side and in the sender's bubble fill. It draws `formatted_body` when the
  event has one (ES `MessageTextView`, the Text rules above, mentions and
  emotes included) and the plain `body` otherwise. The media bubble or card
  loses its tail to the caption bubble, as the text bubble does to a link card
  [M 26a]. A file card's name line always shows `filename`, never the caption.
  Stickers have no caption. A captioned image stands alone outside any photo
  stack [C25], because a stack has nowhere to put its caption. C25's grouping
  bullet, W14.6's `photoStackGroupingRule` and W14.6's Depends text carry
  this exception beside the rich-reply one, in these words: "a media event
  whose `filename` is present and differs from `body` (a captioned image or
  video) stands alone and ends the stack before it" (CR-W14-26's request to
  W14.6). The message's VoiceOver label
  reads the kind, then the caption. Received content: never gated.
- Animated images (MEDIA-11, ES 40-edge-and-surface 1780 to 1785): an image
  or sticker whose decoded source has more than one frame animates inside its
  reserved box, its frames advanced by the window's display link only while
  `AnimationPolicy` allows: autoplay on, Reduce Motion off, the cell visible,
  the window key and the app active.
  - When the window stops being key, the app goes inactive or the cell
    scrolls out of view, the image stops on the frame it was showing and
    shows nothing over it, as Messages and Safari pause; it goes on from that
    frame when the condition ends.
  - When the user's settings stop playback (Auto-play animated images off, or
    Reduce Motion on), the cell shows the first frame and, at its bottom
    trailing corner 6 pt in, a 24 pt circle of `mediaDim` with `play.fill` in
    white. Clicking the circle plays the animation once; so does Return while
    the transcript has keyboard focus and that image or sticker is the
    selected message (2.x Keyboard: Return opens; Space keeps Quick Look for
    images). While the circle shows, the message has a "Play" VoiceOver custom
    action that does the same. The play circle is the only control here, and
    it is not a separate VoiceOver stop.
  Autoplay has no app setting, as in Messages and Safari: `AutoplaySetting`
  is the system's own setting, System Settings > Accessibility > Display >
  Auto-play animated images (`AccessibilitySettings.animatedImagesEnabled`,
  observed through its change notification), so it is `off` whenever the
  user turned that off; Reduce Motion stops playback on its own as well
  (CR-W14-26 states this for ES 1.5.4 and `AnimationPolicy`). The circle, the
  key and the action play once under either setting, since the user asked.
- Where the animated frames come from (the fact is the server's advertised
  version; the image always shows, only its motion depends on it):
  - Unencrypted media on a server that advertises v1.11 or later: the media
    interest (`RepositoryMediaInterest`) asks for the server thumbnail with
    `.animatedIfAvailable`, which sends `animated=true` (authenticated
    `GET /media/thumbnail`, or the legacy thumbnail endpoint where the server
    lacks authenticated media; `authed-content-repo.yaml` and
    `content-repo.yaml`, both v1.11). A server that cannot animate returns a
    still thumbnail, and the decoded frame count decides.
  - Unencrypted media on a server below v1.11: a thumbnail is always still
    there (the request carries no `animated`), so for an image whose
    `info.mimetype` is `image/gif`, `image/webp`, `image/apng` or `image/png`
    the interest asks for the original instead when its `info.size` is
    within the automatic-download limit (1 MiB, MEDIA-05, ES 1.5.6);
    otherwise, or without `info.size`, the cell shows the still thumbnail with
    no play circle. For an image, Quick Look (Space or a click) opens the
    original, which animates there; a sticker never opens Quick Look, so a
    large sticker below v1.11 simply stays still.
  - Encrypted media (the server never thumbnails it): the original under the
    same automatic-download limit, decrypted as ES 1.5.6 says; above it the
    sender's `thumbnail_file`, which animates only if the sender made it so.
  The interest hands the cell the animated image, not its first frame.
  Received content: never gated.
- Stickers: `bare`, up to 160 pt, with the status line under it like any
  message [M 23c]. Hovering a sticker shows its `body` as a tooltip after the
  standard delay (`stickers.md` 11 to 13), and its VoiceOver label is
  "Sticker: <body>", not the bare word. A sticker never opens Quick Look:
  click selects it like a bubble, as Messages treats a sticker. Animated
  stickers follow the Animated images bullet. Its play circle is not one of
  the controls `stickers.md` 11 to 13 rules out (a download link, a light-box
  on click): it shows only when the user's own setting stopped motion, plays
  the sticker once in place and opens nothing, so the sticker still shows as
  itself, with no control over the file.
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
  Maps". No map snapshot, so no request leaves for a third party. The
  description is the event's `body` in `cardTitle` type; under it the
  coordinates from `geo_uri` in `cardSubtitle` type, formatted for the locale
  ("37.7749° N, 122.4194° W"). "Open in Maps" is a small push button that
  hands `NSWorkspace` an Apple Maps URL built from the `geo:` URI (latitude and
  longitude as `ll`, the `u=` uncertainty as the span, the description as the
  label), only when the user clicks it. A `geo_uri` that does not parse shows
  the description alone, without coordinates or the button. VoiceOver:
  "Location: <body>", with Open in Maps as an action. Received content: never
  gated.
- Polls: [C24].
- Link previews (unencrypted rooms only, ES 1.5.8) [D28]: a `card` bubble of
  its own under the message's text bubble, `runInnerGap` apart, with its own
  tail; the text bubble loses its tail [M 10a, 30b]. The image fills the top
  (aspect 1.91:1, at most 180 pt high); the 41 pt footer below it holds the
  title in 13 semibold (two lines) and the site name in 11 regular, in
  `cardFooter` and `cardText`. Cards are never filled with the sent gradient.
- Checks: render of each kind in the corpus; `sentFileAndLinkCardsAreNeutral`;
  heights measured off the main thread (ES-B8 holds);
  `captionedMediaShowsItsCaptionBubble`; `inlineEmoteDrawsItsImageNotAPlaceholder`;
  `inlineEmoteFallsBackToAltText`; `receivedCustomEmoteDrawsAtLineHeightWithTitleTooltip`;
  `stickerTooltipIsItsBody`; `stickerAccessibilityLabelCarriesBody`;
  `animatedStickerAdvancesFramesWhileVisibleAndKey`;
  `animatedStickerShowsFirstFrameWithPlayUnderReduceMotion`;
  `animatedStickerStaysStillWhenSystemAutoplayIsOff`;
  `animatedImagePausesWithoutPlayCircleWhenWindowIsNotKey`;
  `pausedAnimationPlaysFromKeyboardAndVoiceOver`;
  `stickerCellRequestsAnimatedThumbnail`; `locationCardShowsDescriptionAndCoordinates`;
  `openInMapsUsesTheGeoURI`; `ownMentionPillIsAccentColoured`;
  `ownMentionWithoutPillShowsTheMentionMark`;
  `mathsFormulaShowsItsLaTeXSourceOnHover` (PLAN W14.5 describes each).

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
- Texts: "Sending…" (after 2 s), the waiting reasons of [S12], "Unsending…"
  (after 2 s, while the message's own unsend is on its way, [S12]), "Delivered"
  [M 09], "Read 9:41 AM" (one-to-one) [R], "Read by Alice, Bob and 12 others"
  (groups, `statusInteractive`, opens the readers popover [C22]), "Not
  Delivered" or "Not Sent · reason" in `failure` [R].
- Edited: "Delivered • Edited" with "Edited" in `statusInteractive` [M 19a];
  on an older own message that was edited, only "Edited" [M 20]. Clicking
  "Edited" expands the history inline and the word becomes "Hide Edits" [C26].
- Failure also places `exclamationmark.circle.fill` (palette white on red,
  17 pt) outside the bubble on its leading side, vertically centred; it is a
  button that opens the fix menu [R].
- The fix menu's items act on the row's `TransactionId`: Try Again sends
  `RoomActions.retryOutgoing` (the headless `RetryOutgoingCommand`) and the
  row returns to "Sending…"; Delete Message sends `discardOutgoing` and the
  echo leaves the transcript with the `standard` fade. The same items are
  VoiceOver custom actions of the message and are in its context menu [S8.5].
  Each item appears only for the failures [S12] lists it under.
- Readers: the status reads other people's receipts (`m.read`, from the
  account's receipt store; `m.read.private` is only ever the user's own). It
  says "Delivered" until someone other than the user has a receipt at or
  after the message, then "Read 9:41 AM" (one-to-one, the reader's receipt
  time) or "Read by Alice, Bob and 12 others" (groups, the newest readers
  named first). The readers popover [C22] lists each reader with the 28 pt
  avatar, name and receipt time, newest first.
- Threads (`receipts.md` threaded receipts, v1.4): in the thread overlay [C27]
  the status line sits under the newest own reply and counts a receipt when
  it is threaded for that thread or unthreaded (which covers every thread); a
  `main` receipt never marks a thread reply read. On a server that advertises
  no version with threaded receipts every receipt is unthreaded, so the same
  rule needs no switch.
- Changes crossfade with `quick`.
- Checks: `receiptChangesDoNotRelayoutRows` (ES PERF-15 kept); render of each
  text; the failure button is reachable by keyboard and VoiceOver;
  `statusLineShowsReadersFromOthersReceipts`; `threadStatusUsesThreadReceipts`;
  `threadStatusFallsBackToUnthreadedReceipts`; `failedMessageTryAgainDeliversIt`;
  `deleteFailedMessageRemovesItsEcho`.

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
  selected (`selectionMode = .selectAny`, the item's `state = .on`). Then
  "Tapback Details…" (when the message has reactions). P7 (4.2) read this
  structure back from `NSMenu`: two items whose submenus are palettes of six
  items, every palette item with its image and accessibility label, and
  `preferredImageVisibility = .visible` kept on both palette rows and the
  three items after them.
- Which recents show: the palette's second row and the picker capsule take
  the most recent `m.recent_emoji` entries Fabric can draw as one emoji: a
  value that is exactly one emoji listed in Unicode's `emoji-test.txt`, for
  the Unicode version the system's Apple Color Emoji draws (a character with
  Emoji_Presentation such as 😀, a base followed by U+FE0F such as ❤️, a
  keycap such as 1️⃣, a flag, or a modifier or ZWJ sequence). An entry the
  file lists as unqualified or minimally-qualified, which other clients
  sometimes write ("❤", "©", "☺"), is a recognised emoji: it shows in its
  fully-qualified form ("❤️", "©️"), choosing it reacts with and records that
  form, and when both forms are among the recents it takes one slot, at the
  more recent entry's place (DC 8.4 groups reaction keys with variation
  selectors removed, so the reaction it gives joins the same badge). Any
  other value is skipped without using a slot, as `recent_emoji.md` asks
  ("ignoring entries with unrecognised values of `emoji` when deciding what
  to display"): shortcode text, an `mxc://` URI, an empty or multi-emoji
  string, a component alone (a skin-tone modifier, a regional indicator),
  and a character `emoji-test.txt` does not list on its own ("1", "#", "*"),
  which would draw as plain text. The write path still keeps every entry as
  it was written (DC 13.3). Row 2 always ends with Add Emoji…;
  with no entry to draw it holds Add Emoji… alone at its leading edge, and
  the picker capsule holds the six classics only. A guest records no recents
  (DC 9.10), so it always has that layout. No server fact gates the recents:
  they are the account's own account data (owner decision 15: what Fabric
  receives is always shown).
- Gating. Two facts decide the palette, read from the room's
  `RoomCapabilities` (DC 9.7, with the room version's power rules, so a
  room-version-12 creator counts above every level), the room's encryption
  (`RoomFactsSource.encryption`, DC 9.4) and the account's membership
  (`RoomFacts.ownMembership`):
  - adding a reaction needs the account joined and its power at least the
    level of the event type that goes on the wire (from `events`, or else
    `events_default`, 0 when absent; `RoomCapabilities.send`). In a room
    that is not encrypted that type is `m.reaction`. In an encrypted room
    Fabric encrypts reactions (EI 1.17's one decision covers text, media,
    reactions and edits), so the server checks only `m.room.encrypted`, and
    the palette follows that level; the room's `m.reaction` level has no
    effect there, because the server never sees that type. This is the rule
    [C14] uses for the composer (W14.7, CR-W14-22), so the palette and the
    field never disagree. In an upgraded room (an `m.room.tombstone` with a
    `replacement_room`) adding is denied for every power level, as [C14]
    replaces the field there whatever the level (3.8.5's upgraded-room
    rule, CR-W14-20);
  - taking back a confirmed reaction needs the account joined and allowed to
    redact its own events (`RoomCapabilities.redact(own)`: its power at least
    the `m.room.redaction` event level, `redaction.yaml`) and, for a guest, a
    server that advertises v1.18 or later (`AccountCapabilities`, EI S13;
    guests gained redaction in v1.18). This holds in encrypted rooms too:
    a redaction is never encrypted, whether a full account sends it through
    `/redact` or a guest through `PUT /send/m.room.redaction` (3.8.5, "The
    type on the wire").
  No advertised version gates adding for a full account. For a guest,
  adding also needs a server that advertises v1.2 or later, the rule
  [C14]'s guest send row and ES 1.4.7 apply (`guest_access.md`: before
  v1.2 a guest may send only `m.room.message`, CR-W14-22); guest sign-in
  already requires v1.2 (ES 1.4.3), so this hides the palette only when a
  later `/versions` read advertises less. Annotations entered the spec in v1.7
  (`event_annotations.md`, with the server's `M_DUPLICATE_ANNOTATION`
  check), but a reaction is an ordinary room event whose relation sits in
  its content, which servers of every version store and relay; DC builds
  reaction groups from the events it holds and treats bundled aggregations
  as hints (DC 8.4, 8.9), and Fabric never sends a duplicate itself (below),
  so an older server's missing check changes nothing the user sees.
  The palette shows what the account may do. With adding allowed: both rows
  as above, and the picker and ⌘T, without the user's reactions it may not
  take back (below). With adding denied and taking back allowed: one row
  holding only the user's own reactions on this message, selected, so a
  pointer user can take back what a VoiceOver user can. With adding denied
  otherwise: no palette rows. A held conversation [S4] keeps its transcript
  under [C14]'s bar for its membership, and its messages have no palette,
  because the account's membership is not `join`: one the account left on
  this Mac, one it was removed from (membership `leave` set by a moderator,
  or a guest's removal when guest access changed) and one it was banned from
  (membership `ban`, "You're banned from this conversation"). The owner's
  2026-10-22 decision on removed and banned conversations
  (owner-decisions.md) keeps those two in the list as held conversations
  with Forget Conversation…, so their menus are common and long-lived.
  While an answer is not yet known, a temporary state, the palette's items
  are drawn disabled: while the room's power levels have not arrived
  (`RoomCapabilities` unknown), and while the room's encryption is `unknown`
  and the `m.reaction` and `m.room.encrypted` levels give different answers
  (when both answers agree, that answer decides at once). The menu reads the
  facts each time it opens, so the next menu after they arrive shows the
  live rows or none.
- Tapback… (⌘T) in the Conversation menu acts on the selected message, or
  the last one when none is selected (surface map 8.4). It follows 3.29's
  rule for items gated by room facts (owner decision 15, CR-W14-24), as Pin
  and the call items there do; its row is in 3.29's W14.6 table. It is
  hidden (`isHidden`) while the shown conversation's facts deny adding a
  reaction: the account's membership is not `join` (a held conversation), or
  its power is below the level of the type on the wire. So in an announcement
  room where a member may not react, the item is not there, as the palette is
  not, and ⌘T beeps (3.29's rule for the key of a hidden item). It is
  disabled only in temporary states: no joined conversation shown, the facts
  that decide adding not yet known (above), or no message it applies to (an
  empty transcript, or a selected item with no message menu or no event ID
  yet).
- Taking a reaction back: in Messages, choosing your current tapback again
  takes it away; Fabric does the same through `RoomActions.toggleReaction`.
  Choosing a reaction that shows selected (its palette item, its picker circle
  by click, by keys 1 to 6 or by Return, or the same emoji in the Character
  Viewer) removes the user's reaction with that key: a confirmed reaction is
  redacted, and one still sending is cancelled and never reaches the server.
  Choosing an unselected key adds a reaction beside the others, because
  Matrix lets one person give several. Fabric never sends a second
  annotation with a key the user already gave (`event_annotations.md`,
  "Avoiding duplicate annotations"). The badge leaves with `tapbackSpring`
  reversed (a fade under Reduce Motion), and the cluster closes up; while the
  redaction is on its way the key shows unselected, and choosing it again
  goes through `toggleReaction`, which never leaves two annotations with one
  key.
- When the server refuses the redaction of a reaction (for example
  `M_FORBIDDEN` after the levels changed), the redaction is cancelled as the
  refusal arrives, so it never holds the conversation's later sends; the
  badge returns with `tapbackSpring` (a fade under Reduce Motion), and the
  alert "This reaction couldn't be removed." gives the reason sentence of the
  [S12] rejection table and one OK button [S30], which only dismisses it.
- Where adding is allowed and taking back is denied (a confirmed reaction in
  a room whose `m.room.redaction` level is above the account's power, or a
  guest on a server below v1.18), a key the user already gave and cannot take
  back is left out of the palette and the picker: the classics row and the
  picker capsule hold the other classics in their usual order, and the
  recents skip that key, the next recent taking its slot. Choosing it could
  only send a duplicate annotation, which Fabric never sends, and the fact
  itself stays on screen where Fabric shows received content: the badge on
  the bubble (`tapbackOwn`), Tapback Details… and the message's VoiceOver
  reactions summary ("You reacted with heart"). There is no Remove action.
  Keys 1 to 6 stay bound to their classics, so the key of a classic left out
  chooses nothing and AppKit's beep sounds, as for any key without an
  action; the same emoji chosen in the Character Viewer sends nothing and
  beeps. So the user is not left wondering where a classic went, the menu
  shows the line "You can't remove your reactions in this conversation." as
  the section header (`NSMenuItem.sectionHeader(title:)`, secondary text, not
  a control) of the palette's section: the menu's first item, directly above
  the palette rows it explains, so it reads as their heading and never as the
  heading of Tapback Details… and the reply items that follow. It shows only
  while a key of this message is left out; for a guest below v1.18 it reads
  "Guest accounts can't remove reactions on example.org." with the account's
  server name. The picker shows the same line 6 pt under its capsule, one
  line of `statusLine` type in `statusText`, in the same non-activating panel
  (not a control), because ⌘T is the main keyboard path and its keys 1 to 6
  then no longer match the circles in view; VoiceOver reads it as the
  capsule's help. A reaction
  still sending can always be cancelled, since cancelling never reaches the
  server, so its key stays in the palette, selected.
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
  P11 (4.2) built it this way: the panel is `[.borderless,
  .nonactivatingPanel]`, returns `true` from `canBecomeKey` and `false` from
  `canBecomeMain`, `becomesKeyOnlyIfNeeded = false`, and holds the three
  pieces in one `NSGlassEffectContainerView`; it is attached with
  `addChildWindow(_:ordered: .above)` when it opens. The dim is one view over
  the transcript filling `overlayTint` with the target bubble's path cut out
  (even-odd fill), so the bubble keeps its own pixels; on close the window
  makes the message its first responder again.
- Tapback Details… and a click on a cluster open the same attribution panel
  with the window dimmed [M 50c]; with more than four reactors it becomes the
  Tapback Details popover [C22] listing each reaction with its people.
- Motion: `tapbackSpring` pop; Reduce Motion fades.
- VoiceOver: part of the message's label ("Alice reacted with heart; 3 people
  reacted with thumbs up"); the cluster is an action of the message, not a
  separate stop. A selected palette item or picker circle reads "Heart,
  selected" with the help "Removes your reaction". The message gains one
  custom action per reaction the user may take
  back, "Remove Heart Reaction", under the same gating as the click. A
  reaction is named by its key: a classic by its palette item's label
  ("Heart"); another emoji by its Unicode short name as VoiceOver speaks it,
  in title case ("Party Popper, selected", "Remove Party Popper Reaction");
  an image-pack key by the pack image's `body`, or else its shortcode without
  colons ("Remove Party Parrot Reaction"); any other text key by the text in
  quotes ("Remove "+1" Reaction").
- Checks: placement on both sides and in RTL against section 2.12; ordering;
  count capsule threshold; palette rows read from the `NSMenu` (P7);
  `recentRowFollowsRecentEmojiAccountData`; `recentRowSkipsUnrecognisedEmoji`;
  `paletteWithoutRecentsHoldsAddEmojiAlone`;
  `choosingASelectedReactionRemovesIt`; `removingASendingReactionCancelsIt`;
  `choosingTheSameTapbackNeverSendsASecondAnnotation`;
  `refusedReactionRemovalRestoresTheBadge`;
  `removeReactionIsAVoiceOverAction`;
  `selectedReactionIsNotAControlWithoutTheRedactionLevel`;
  `ownReactionsStayRemovableWithoutTheReactionLevel`;
  `paletteAbsentBelowTheReactionLevel` (both kinds of room: the
  `m.reaction` level in a room that is not encrypted, the
  `m.room.encrypted` level in an encrypted one);
  `replyAndEditAbsentBelowTheSendLevel` (its upgraded room: an admin's
  palette holds only the admin's own reactions, with no picker and no
  Tapback…);
  `actionItemsDisabledWhileLevelsAreUnknown`;
  `menuBarMessageItemsFollowTheirFacts`;
  `guestRedactionFollowsTheAdvertisedVersion`;
  `threadsEditsAndReactionsNeedNoAdvertisedVersion` (section 4.3's W14.6
  row); picker keys; dim and attribution render; renders of the palette with
  and without recents and with a reaction left out below its section
  header, and of the picker with its caption; Reduce Transparency makes the
  dim opaque.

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
- Every content kind can be a reply, and any kind can be quoted
  (`rich_replies.md`, since v1.3). A reply that is a photo, video, audio clip,
  file, sticker, location or poll [C6, C24] carries the same connector and
  quote as a text reply: the quote sits above the media frame, the card, the
  sticker or the poll's first option capsule, on the original sender's side,
  and the connector ends level with the middle of that first element. An
  original that is not text is quoted by its kind in `quoteText` [R]:
  "Photo", "Video", "Audio", the file's name, "Sticker", "Location", or
  "Poll: " and the question. Any other original is quoted by the line [C11]
  gives it in the transcript, without its button ("Video call · 12 min",
  "Alice named the conversation "Climbing""): a call event, a state event that
  a reply names (a permalink reply can name any event), or a verification
  request. An original [C11] has no line for, such as an event type Fabric
  does not know, is quoted as "Message". The quote is never blank, and
  VoiceOver reads the same words ("replying to Alice: Message"). The quote is
  display, so no server or room fact gates it.
- A photo, video or sticker original also shows its thumbnail, as surface
  map 9's "reduced, faded copy" asks: a square as tall as the quote's two
  lines (times s), with `codeRadius` corners, at the quote's leading edge
  inside its padding, and the word beside it. The thumbnail is the one the
  media cache already holds for that event (ES 1.5.3); the quote path never
  starts a download. With none held, the quote shows the word alone, and a
  thumbnail that arrives later fills in without changing the quote's height.
  The stroke and text colours carry the fade; the image is drawn as is.
- The quote follows the original's state and updates in place when the store
  changes, without moving the rows around it (the quote's two lines are
  reserved):
  - still waiting for its keys: `lock.circle.dotted` and "Waiting for this
    message…" in italic, as [S8.3] does;
  - undecryptable: `lock.slash` and the short reason from
    `UndecryptableReason` ("Sent before you joined");
  - collapsed because it came from a device its owner has not cross-signed
    (owner decision 16, answer 5; `end_to_end_encryption.md`: such messages
    "SHOULD NOT be displayed"): the words of 3.8.3's "From an unverified
    device" row, which W14.5 owns (CR-W14-26), in italic: "Sent from a
    device Alice hasn't verified", with no text and no thumbnail of the
    original. The quote takes that row's strings rather than defining its
    own, so the bubble and its quote always say the same thing; 4.4 asks for
    the row before W14.6 starts. It becomes the ordinary quote in place once
    the user chooses Show Message on the original or the device is
    cross-signed;
  - from someone the user blocked (`m.ignored_user_list`, `ignore_users.md`;
    DC 9.9 hides that sender's events at read time, so the original has no
    row): "Message from someone you blocked" in italic, with no text, no
    thumbnail, no name and no connector, since the original has no bubble to
    start one. The quote is not a button and there is no Show Original
    action: there is nothing the user has agreed to see. It becomes the
    ordinary quote in place when the user unblocks the sender (Settings'
    Blocked People [S24], or the Person row [S13]). "Blocked" is the word
    the Person row's Block Alice… and Blocked People use for an ignored
    user;
  - not loaded: "Original message not loaded" until it is fetched;
  - removed: "Message removed".
  In each of these states the quote shows nothing of the original's content.
  Nor does the reply itself: ES's `ReplyFallback.strip` removes a reply's
  fallback (the `mx-reply` block and leading "> " lines, `rich_replies.md`),
  so the original's text never reaches the screen by that path.
- Thread root (`m.thread`): under the root's bubble, "5 Replies" in
  `replyCount` aligned to the bubble text, then " · Bob, Priya" in
  `statusText`, then a 6 pt unread dot when the thread has unread replies
  [R]. It is a button that opens the thread [C27]. Thread replies do not
  appear in the main transcript.
- VoiceOver: a reply's label adds "replying to Alice: " and the first line of
  the original right after the sender ("Bob, replying to Alice: Should we ship
  Friday?, 9:41 AM, Yes, after review"), or the kind for an original that is
  not text ("replying to Alice: Photo"). In the states above the quote's
  state replaces the line, never the original's text, in full clauses with
  the visible strings' contractions: "replying to a message from Alice that's
  waiting to be decrypted"; "replying to a message from Alice that can't be
  decrypted, sent before you joined" (the reason as [S8.3] words it);
  "replying to Alice: message from an unverified device, hidden" (after the
  name, the spoken words of 3.8.3's row, as W14.5 words them); "replying to
  a message from someone you blocked"; "replying to a message that isn't
  loaded"; "replying to a removed message". The label changes with the
  quote. The custom action Show Original opens the reply overlay on the
  original [C27], where a collapsed original stays collapsed behind Show
  Message, so the connector and quote are never the only way there; a reply
  to someone the user blocked has no Show Original, as its quote is no
  button.
- Checks: render of the hook, the long connector, own and other quotes, a reply
  to a removed message, a thread root with and without unread, an image reply
  and a sticker reply, an image quote with its thumbnail and without one, a
  quote of an original from an unverified device, a quote of a blocked
  sender's message;
  `mediaStickerLocationAndPollRepliesShowTheirQuote`;
  `quoteOfAnyOtherEventIsNeverBlank` (replies to a call event, to an
  `m.room.name` state event and to an event of a type Fabric does not know:
  the first two quoted by their [C11] line, the third as "Message", each
  spoken the same way);
  `quoteThumbnailComesOnlyFromTheCache`;
  `quoteShowsUndecryptedAndRemovedOriginals`; `replyLabelNamesTheOriginal`.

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
- A call invite Fabric did not ring for, from PN's ring decision
  (`RingDecision.noRing(NoRingReason)`, carried as
  `CallEventKind.ignored(reason)`). `voip_events.md` Invitees asks that such
  an invite still be shown, annotated as ignored. Three reasons have a line
  of their own:
  - `publicRoom` and `silentByRules`: "Call from Alice · Silenced" ("Video
    call from Alice · Silenced"), the word Phone uses for a call it did not
    ring. The reason is in the line's tooltip and accessibility label: "Calls
    in public conversations don't ring." or "Your notification settings
    silenced this call."
  - `notForMe` (the invite's `invitee` names another user): "Call from Alice
    to Bob" ("Video call from Alice to Bob"), with no "Silenced", because the
    user was not called. Tooltip and label: "This call was for Bob."
  None of these is a missed call, so none has Call Back, and none of these
  lines carries an action: the line reports the invite and never answers
  it. What the toolbar's call item [D26] offers while such a call is live
  is 3.29's call-state table (W14.3), whose rows count only the calls that
  ring for the user or that the user placed; W14.5 adds nothing to it. The
  other reasons (`ownCall`, `alreadySettled`, `expired`,
  `unknownAgeOutsideLive`, `catchUpArrival`) keep the ordinary call lines
  above and never read "Silenced".
- Membership lines follow the `m.room.member` transition table (`_index.md`
  room membership; `m.room.member.yaml`). The previous membership is
  `unsigned.prev_content`'s `membership`, and `leave` when `prev_content` is
  absent, as `m.room.member.yaml` requires ("If not present, the user's
  previous membership must be assumed as leave"); Fabric never substitutes
  the event `unsigned.replaces_state` names, even when it holds it. Each cell
  has one line, in the form of the base line above; Alice is the member (the
  `state_key`) and Bob the sender when they differ. These lines replace ES's
  subject-only `member*` strings ("Alice was removed"), which name no one who
  acted:

  | From → to | Line |
  |-----------|------|
  | leave → invite | "Bob invited Alice" |
  | leave → join, invite → join | "Alice joined the conversation" |
  | invite → leave, by Alice | "Alice declined the invitation" |
  | invite → leave, by Bob | "Bob cancelled Alice's invitation" (the act of W14.8's Cancel Invitation…) |
  | join → leave, by Alice | "Alice left the conversation" |
  | join → leave, by Bob | "Bob removed Alice" |
  | join → ban | "Bob removed and banned Alice" |
  | leave → ban, invite → ban, knock → ban | "Bob banned Alice" |
  | ban → leave | "Bob unbanned Alice" |
  | leave → knock | "Alice asked to join" |
  | invite → knock (re-knocking) | "Alice asked to join again" |
  | knock → invite | "Bob accepted Alice's request to join" |
  | knock → leave, by Alice | "Alice withdrew the request to join" |
  | knock → leave, by Bob | "Bob declined Alice's request to join" |
  | join → join | the profile line: "Alice is now Al", "Alice updated the profile photo" (hidden with Show Joins and Leaves off) |
  | invite → invite, leave → leave, ban → ban, knock → knock ("No change"), and every "Must never happen" cell | no line |

  When the member or the sender is the user, "You" or "you" takes the name
  ("You left the conversation", "Bob removed you").
  A `reason` in the content goes on the line's second line in quotation
  marks, truncated at the tail, under any of these lines (for example "Bob
  removed Alice", "Alice left the conversation" or "Bob declined Alice's
  request to join" over "Posting spam links"). The full reason is in the
  tooltip and the accessibility label.
  Which lines fold: joins; a member's own leaves and declined invitations
  (the member is the sender), each without a reason; invites; cancelled
  invitations; and profile lines follow 3.8.2 (hidden above
  `churnMemberThreshold`, folded into a collapsed run below it, Show Joins
  and Leaves overriding). Removals (join → leave sent by someone else),
  bans, unbans, both knock requests ("asked to join" and "asked to join
  again"), the knock outcomes above, and any line carrying a `reason` always
  stand as lines of their own, in every room size
  and with Show Joins and Leaves off: they are acts of a person on another,
  and a reason never has to fit inside a run. A collapsed run therefore
  never holds a reason, and its disclosure lists names only. Such a line
  also ends the run before it, so "3 people joined" and "Bob removed Alice"
  stay in order. In a conversation the user was removed or banned from,
  which stays in the list as a held conversation (owner decision 16, answer
  18), that line ("Bob removed you", "Bob banned you", with its reason) is
  the transcript's last line, so the transcript says why it is held; Forget
  Conversation… is offered where [S4] and [C14] place it, never on the
  line.
- Server ACL changes (`server_acls.md` Client behaviour, `m.room.server_acl`),
  from the difference between the event and its previous content: one server
  added to `deny` or removed from `allow`: "Bob stopped evil.example from
  taking part"; one server taken back off `deny`: "Bob let evil.example take
  part again"; anything else, including the first ACL and an
  `allow_ip_literals` change: "Bob changed which servers can take part" with
  the `chevron.down` disclosure of a collapsed run, which lists "Not allowed:
  evil.example, spam.example", "Allowed again: good.example" and "Servers
  addressed by IP: not allowed" in `systemEvent` type.
- Third-party invites (`third_party_invites.md`): an `m.room.third_party_invite`
  with content reads "Alice invited <display_name>"; one whose content is
  empty (revoked) reads "Alice cancelled the invitation for <display_name>",
  the name taken from the previous content ("Alice cancelled an invitation"
  when it is unknown). An `m.room.member` event with membership `invite`
  that carries `third_party_invite` is the invitee's homeserver inserting
  the invite once the address is bound (`third_party_invites.md`,
  `m.room.member.yaml`): Sam has accepted nothing and may still join or
  decline. It reads "Bob's invitation to <display_name> went to Sam" (Bob
  the sender, Sam the `state_key`, the name from
  `third_party_invite.display_name`), and this line replaces the table's
  leave → invite line ("Bob invited Sam") for such an event, so the event
  has one line, never both; Sam's join or decline later takes the table's
  invite → join or invite → leave line. Fabric shows the `display_name` the
  inviter's client chose and never looks up or shows an email address or
  phone number itself.
- Policy server (`policy_servers.md` 20 to 23, 79 to 82): an `m.room.policy`
  with `via` and an `ed25519` key reads "Bob set policy.example as the policy
  server"; one whose content is wiped or lacks a required field reads "Bob
  turned off the policy server", because such a room uses no policy server.
- Room upgrade (`room_upgrades.md` 9 to 23): the tombstone is a line of
  this component, not a [C20] card: "Bob upgraded this conversation to a new
  room", at the tombstone's place in the transcript (normally its end). The
  line carries no button and no VoiceOver action. Go to New Room has one
  place, the [C14] bar (W14.7), which shows in a room whose
  `m.room.tombstone` names a `replacement_room` and applies the action's
  gates there: the new room's version against `m.room_versions` (no button
  and the caption "This conversation continues in a new room example.org
  can't join"), the [S21] failure with Try Again, and, through CR-W14-26's
  request to W14.7, the new room's guest access for a guest. So two
  identical buttons never sit one above the other, and the line never offers
  a join the bar says cannot work (owner decision 15). The line is received
  content and always shows, also when `replacement_room` is not a valid room
  ID (no Go to New Room shows anywhere then).
- Predecessor: in a room whose `m.room.create` names a `predecessor`, the
  creation line, which the transcript reaches at the top of history, reads
  "This conversation continues from an earlier room" with "Go to Earlier
  Room" in `statusInteractive`. It opens the old room at its tombstone (at
  `predecessor.event_id` when present; otherwise at the old room's
  `m.room.tombstone`, as v1.16 asks) through the focused view [S8.6]
  (`RoomUpgradeNavigation.goToPredecessor`, the A32 repair, 4.4). When the
  user is not in the old room the action reads "Join Earlier Room" and joins
  with `via` set to the server of the create event's sender. Gating: for a
  full account it is offered whenever `predecessor.room_id` is a valid room
  ID; a guest (ES 1.4.7) is offered it while the old room's guest access
  allows a guest or is unknown, and when that fact says guests are refused
  the action is gone and a second line reads "The earlier room doesn't
  allow guests." A guest's token reaches no room summary (`getRoomSummary`
  is not on `guest_access.md`'s list, 3.15), so the fact comes from room
  state, as [C14]'s guest rule reads it: the old room's
  `m.room.guest_access` in the state Fabric holds for the old room (the
  guest was in it), else in the answer to a `GET /rooms/{roomId}/state`
  read of the old room, which `guest_access.md` lets a guest make and the
  server answers when the room is world-readable. `can_join` allows a
  guest; another value, or no such event in that state, refuses one; a read
  that is refused or fails leaves the fact unknown. A guest still in the old
  room always meets `can_join`, because the server removes guests when a
  room stops allowing them (`guest_access.md`). Its failures have two
  places, by step:
  - The join (Join Earlier Room) fails inline, under this line, in
    `systemEvent` type. Only a refusal that holds for the room ends the
    action: `403 M_FORBIDDEN` gives "The earlier messages aren't available
    to you." and the action goes. A refusal that names a temporary state of
    the account keeps the action as it is (owner decision 15, and W14.13's
    rule for a suspension in [S20]: every control stays) and gives that
    state's own wording, with no Try Again because Join Earlier Room stays
    beside the line:
    - `403 M_USER_SUSPENDED` (v1.13): "Your account is suspended, so you
      can't join the earlier room until example.org lifts the suspension."
    - `M_USER_LIMIT_EXCEEDED` (v1.18): [S21]'s account-limit line, "You've
      reached a limit on example.org.", with "This limit can be raised."
      when `can_upgrade` is true and Learn More for an `http` or `https`
      `info_uri`.
    - `M_RESOURCE_LIMIT_EXCEEDED`: [S12]'s "example.org has reached a usage
      limit.", with the contact of W14.13's rule for its resource-limit card
      [S20] (Contact Administrator…, the "Administrator: …" line or Contact
      Server Support…).
    W14.13's own card or state for these errors shows as well, as for any
    request they refuse. The old room's servers unreachable, and any other
    failure, give the [S21] wording with Try Again.
  - Once the user is in the old room (already, or after the join), opening
    it at its tombstone is a focus, and a focus failure follows 3.8.6: the
    old room shows its live end under the window-modal alert of 3.8.6's
    table (a 403 from `/context` is "Message Not Available" with OK; a
    transient failure "Couldn't Load Message" with Try Again), and this
    line keeps its action.
  A room without a predecessor has no such line. The line mirrors [C14]'s
  "This conversation continues in a new room".
- History shared on invite (`end_to_end_encryption.md` 1677 to 1679, EI
  1.30): above the first message decrypted with keys from a history bundle,
  the line "Alice shared earlier messages with you" (Alice is the inviter
  of `MessageAuthenticity.sharedByInviter`). Each such message's tooltip adds
  " · Shared with you by Alice" after its time, and its VoiceOver label adds
  "shared with you by Alice". The line stays when the room intro scrolls away.
- Every line here is received content and is never gated; only the actions
  carry the facts named beside them.
- Not glass, not a bubble. Breaks a run.
- Checks: `membershipLinesFollowTheSpecTable`; `systemLinesCarryMembershipReasons`;
  `ignoredCallLineShowsItsReason`; `serverACLChangeIsAnEventLine`;
  `thirdPartyInviteLineNeverShowsTheAddress`; `wipedPolicyServerIsAnEventLine`;
  `tombstoneLineStatesTheUpgradeWithNoButton`;
  `upgradedRoomLinksBackToPredecessor`;
  `predecessorOffersJoinWhenNotAMemberViaCreateSender`;
  `predecessorActionFollowsTheOldRoomsGuestAccess`;
  `removalsAndReasonsNeverFoldIntoRuns`; `historyBundleMessagesShowSharedBy`.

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
- Source (`typing_notifications.md` 3 to 21): the room's `m.typing` list,
  which replaces the previous one each time it arrives, kept per account by
  FabricSync's `EphemeralState` and handed to the timeline through the
  runtime's `TypingModel` (the A79 repair, which W14.5 depends on, 4.4).
  The bubble never shows the user's own typing. It goes when the list
  empties, when sync stops (offline, paused) and when the conversation is
  left. Received typing always
  shows; sending typing is [D17]'s setting and is never sent by a guest.
- Checks: `typingBubbleAppearsWhenAnotherUserTypes` (production composition: B
  types, A's transcript shows the bubble and the label "Bob is typing"; B
  stops, it goes); `ownTypingNeverShows`.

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
  = false`; the transcript scrolls beneath it and its bottom content inset
  follows the accessory's height by itself. Margins `composerMargin` (11 pt)
  on the sides and bottom [M 09], inside the accessory's view, which spans the
  transcript's width down to the window's bottom edge. P2 (4.2) settled the
  setting: with `true` the accessory insets its view 10 pt a side and 9 pt at
  the bottom, which puts the circles 21 pt in and the field 20 pt up.
- Plus: a 30 pt `NSGlassEffectView` circle (`cornerRadius = 15`,
  `effectIsInteractive = true`) holding a borderless `NSButton` with `plus`
  [M 09]. It opens the Add menu [M 22 for the look]: Photos…, Stickers,
  Files…, Location, Poll. Each item shows its image (24 pt circle, section
  2.8) with `preferredImageVisibility = .visible`. In an unencrypted room,
  Poll is hidden where the room's power levels forbid `m.poll.start`; in an
  encrypted room the encrypted-level rule below decides instead.
- Add menu gating (CR-W14-22): each item is shown only where the room lets
  the user send the event type it produces, as `RoomCapabilities.send(_:)`
  answers (DC 9.7, the W2.6 repair, which applies the room version's power
  rules, the creators of a version 12 room included). In an unencrypted
  room each item follows its own type: Photos…, Files… and Location need
  `m.room.message`, Stickers `m.sticker`, Poll the poll start type Fabric
  sends. In an encrypted room the server checks only the type on the wire,
  `m.room.encrypted`, so there every item follows that one level. An admin's
  level for `m.poll.start` or `m.sticker` has no effect in an encrypted room,
  because the server never sees those types, and Fabric does not apply it
  there either. While the answer is unknown (power levels not loaded yet)
  every item shows. A promotion or demotion that arrives by sync changes the
  items the next time the menu opens. For a guest (`AccountCapabilities`,
  ES 1.4.7) the menu opens as for anyone and keeps every item the room
  allows: Stickers (room packs), Location and Poll work as usual, and
  Photos… and Files…, which need an upload, open the "Needs a full account"
  sheet [S22] with "Guest accounts can't send photos or files." They are
  neither hidden nor disabled, since the Add button is a control that is
  always there (ES 1.4.7). The one exception is the server's version: a
  guest may send event types other than `m.room.message` only from v1.2
  (`guest_access.md`, `PUT /rooms/{roomId}/send`: "changed-in v1.2: Guests
  can now send *any* event type rather than just `m.room.message`
  events"). On a server that advertises no version from v1.2 (only r0.x,
  v1.0 or v1.1), a guest's Add menu in an unencrypted room leaves out
  Stickers (`m.sticker`) and Poll (the poll start type), since the server
  refuses both; Location, an `m.room.message`, stays, and Photos… and
  Files… explain as above. In an encrypted room there every send is an
  `m.room.encrypted` event, which such a server refuses from a guest, so
  the field is replaced by [C14]'s guest send row ("Guest accounts can't
  send messages in this conversation" with Create Account…) and the menu is
  not reachable. When `/versions` has not been read yet, the guest's items
  and field stay, and a refused send takes the [S22] guest wording. When the room denies the type on the wire
  (`m.room.message` in an unencrypted room, `m.room.encrypted` in an
  encrypted one) the field is replaced [C14], so the menu is not reachable.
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
- Captions (`instant_messaging.md` "Media captions", added in v1.10;
  CR-W14-22): on a server that advertises v1.10 or later, text typed with
  exactly one draft attachment is that attachment's caption. While the field
  holds one attachment and no text, the placeholder reads "Add a Caption"
  (and VoiceOver reads "Add a Caption, text field"). Return sends one media
  message: `filename` is the file's name, `body` the caption's plain text,
  `format` and `formatted_body` only when the caption has formatting,
  `m.mentions` from its pills (the W12.1 caption repair builds the content).
  With two or more attachments, or on a server that advertises only versions
  before v1.10, the attachments go first, in order, and the text follows as
  its own message, as Messages sends a photo and its text; the placeholder
  stays the conversation's [D4]. A caption whose plain text is exactly the
  file's name is sent the same way, as its own message after the
  attachment: the spec reads a `body` equal to `filename` as the file's name
  and not a caption, so sent as one message it would arrive without being
  drawn as one. The reply overlay's relation (`m.in_reply_to` or `m.thread`)
  applies to every message one Return sends. [C6] draws a received caption
  under the media (MAP §8.1).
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
  44 pt stickers. The tab row, the pack header and, in an encrypted room, the
  footer keep their heights; the grid takes what remains and scrolls inside
  it, never fewer than two sticker rows. Opening the footer's disclosure
  (below) grows the popover by the text's height past 280 pt rather than
  shrinking the grid; closing it returns to 280 pt. Clicking a sticker sends it as `m.sticker` at once (Messages'
  sticker draft step is not copied: Matrix stickers have no caption). Recents
  are the last 16 stickers sent from this Mac.
- Sticker sending (`stickers.md`, `image_packs.md` "Sending stickers";
  CR-W14-22): a click, or Return or Space on the selected sticker, sends
  through the headless sticker command (`SendRoomEventCommand.sticker`, the
  W14.7 headless repair), never through the text send path and its default
  message kind: `m.sticker` with `body` (the image's body, else its
  shortcode), `info` (the image's, else `{}`) and `url`, from
  `StickerContent(packImage:)`. The local echo is a sticker row [C6], the
  popover closes, and Recents gains the sticker. From the reply overlay the
  sticker carries the overlay's relation. Recents lists only stickers whose
  pack is available in this conversation (a room's pack is offered only in
  that room unless it is used in all conversations, `image_packs.md`). With no
  pack available, the grid's place shows "No Sticker Packs" in 13 pt
  secondary and, under it in 11 pt secondary, "Packs from this conversation,
  its space, or that you use in all conversations appear here." Gating: the
  Add menu's Stickers rule above, and the packs present in the room's state
  and the account data. `image_packs.md` carries an added-in v1.19 tag, but
  Fabric does not use it as a gate: the module defines no endpoint, only
  room state and account-data events that every server version stores and
  sends unchanged, and packs were in use before v1.19 (as MSC2545). Hiding
  the picker on a server that advertises an older version would hide packs
  that work there. The same holds for the pack menus, Manage Packs… and the
  `:` emote results.
- Pack header (`image_packs.md` "Image pack source priority"; CR-W14-22):
  between the tab row and the grid, the selected pack's 28 pt avatar, its
  name in 13 semibold and, under it in 11 pt secondary, the room that
  defines it and its images counted by usage: "From Design Review · 8
  stickers", with "12 emoji" or "8 stickers, 12 emoji" as the pack holds
  them. An image whose usage is both (stated, or inherited from a pack that
  names none) counts in both. The pack's attribution, when it has one, is
  the header's tooltip and is read by VoiceOver after the room line; it takes
  no line of its own, so the header stays two lines, as light as Messages'
  sticker drawer. With Recents selected the header reads "Recents" alone. Every pack comes from
  a room's `m.room.image_pack` state (this conversation, its space, or a
  room named in `m.image_pack.rooms`), so the header always names a room.
  This is the picker's only pack information, drawn in place, as Photos
  titles the album above its grid; there is no second popover. VoiceOver
  reads the header as static text before the grid, and the grid is labelled
  with the pack's name.
- Sticker picker keyboard and VoiceOver: the popover opens with focus on the
  grid; Tab moves from the tab row to the grid and, in an encrypted
  conversation, to the footer button below, then back to the tab row; arrows
  move inside the tab row and the grid; Escape closes it and returns focus to
  the field. Each sticker is a button labelled with its body, else its
  shortcode; each tab with its pack's name, the clock tab "Recents".
- Pack tab menu (`image_packs.md` "User image packs" and "Abusive content";
  CR-W14-22), following Messages' sticker drawer and the macOS habit of
  managing an item from its tab's context menu: secondary-clicking a pack's
  tab, Full Keyboard Access's Show Contextual Menu on it, or its VoiceOver
  action "Show Menu" opens an `NSMenu`:
  - "Use in All Conversations", checked while the pack's source is
    `enabledGlobally`. Choosing it adds or removes the pack's reference
    (room ID and state key) in `m.image_pack.rooms` through
    `ImagePackPreferences` (the W12.2 repair), and the pack appears in or
    leaves every other conversation's picker and `:` results. A pack this
    conversation or its space defines stays here either way.
  - A separator, then "Manage Packs…".
  The Recents tab's menu holds Manage Packs… alone.
  Gating: both items write account data, which a guest account cannot
  (`guest_access.md`), so a guest's tabs have no menu. Offline, the change
  queues and the checkmark follows at once (ES).
- Manage Packs…: choosing it closes the picker first, then shows the sheet
  on the window, so no popover stays over a sheet. Done, or Escape, closes
  the sheet and returns focus to the composer field. The sheet is
  window-modal, 420 pt wide (SwiftUI grouped form),
  titled "Stickers and Emoji", the name Room Settings gives its pack section
  [S18], since a referenced pack supplies custom emoji in `:` results as well
  as stickers, with the sentence "Packs you use in all conversations." in
  secondary, then one row per `m.image_pack.rooms`
  reference: the pack's 28 pt avatar, its name, and the defining room's name
  in 11 pt secondary. A reference Fabric cannot read (the user left the room,
  or the pack was removed) reads "Unavailable Pack" with the room ID in
  secondary and a monogram [D23]. Each row ends with a Remove push button;
  Remove asks nothing and the row goes. Nothing is lost that a pack tab
  can't bring back: an available pack is turned on again with its tab's Use
  in All Conversations, and an Unavailable Pack is one no picker shows; if
  the user rejoins its room, or the pack is defined again, its tab offers
  the same item. With no references the form reads "You don't use any packs in all
  conversations." Done is the default button. This is how a user drops a pack
  that turned abusive or whose room they left; the reference list is the W12.2
  repair's, which reads references whose room is not loaded.
- Pack images aren't encrypted (`image_packs.md` "Encrypted image packs";
  CR-W14-22): in a conversation with `m.room.encryption`, the picker ends with
  a footer under the grid, a hairline and then one 11 pt secondary line with
  `lock.open`: "Stickers aren't encrypted, so your server can see them."
  The line is a borderless inline `NSButton` (secondary text, no bezel), the
  last stop of the picker's key-view loop, and works as a disclosure inside
  the same popover: clicking it, or Space or Return while it has focus,
  shows under it, in the same 11 pt secondary, "Sticker and custom emoji
  images are stored on servers without encryption. The message is
  encrypted, but your server can see the image and when it's loaded." The
  popover grows to hold the text (motion `quick`; with Reduce Motion, at
  once), and pressing the line again hides it. No second popover opens (the
  HIG shows one popover at a time). The text starts hidden each time the
  picker opens. VoiceOver reads the line after the grid as a disclosure
  button with that line as its label, "collapsed" or "expanded" as its
  value and "Shows more about sticker privacy" as its help; its press action
  toggles the text, which is read next as static text. The `:` panel's
  footer [S11] is a static line with no disclosure, "Custom emoji aren't
  encrypted, so your server can see them." Every footer for this fact,
  these two and Room Settings' pack footer [S18] ("Pack images aren't
  encrypted, so your server can see them.", W14.10), is one sentence of the
  shape "… aren't encrypted, so your server can see them.", naming what is
  unencrypted and then who can see it, so the fact reads the same wherever
  it shows. "Your server" is the account's own homeserver, which stores the
  images; the explanation under the picker's line says the same words.
  Neither is a banner or an alert, as Messages and Mail state a property
  inline (principle 4); unencrypted conversations show nothing. Gating: the
  room's encryption, the same read as the placeholder [D4].
- Custom emotes in the field (ES 1.7.6 RENDER-04, CR-W12-14; CR-W14-22): an
  emote is an inline image attachment one line high, its width following the
  image's aspect ratio, with its shortcode as tooltip and its alt text as
  VoiceOver label. It selects, moves and deletes as one character; copying it
  puts `:shortcode:` on the pasteboard as plain text. Reading the field back
  gives `RichInline.customEmote` with the original `mxc` URI, alt and title,
  so a sent or edited message keeps `<img data-mx-emoticon src alt title
  height="32">`. The edit field of [C26] is the same `ComposerTextView`, so
  editing a message that holds emotes keeps them; `ComposerDocumentWriter`
  stops writing an emote as its alt text and `ComposerSerializer`'s comment
  says so. No gating: this keeps what the message already holds.
- Location (Add menu; `m.location`; CR-W14-22), following Messages' Send My
  Current Location (one step, no draft): choosing Location asks the injected
  `LocationSource` (the W14.7 headless location repair) for one fix. The
  first use shows the system's permission prompt. While the fix is found, for
  at most 15 s, the plus circle shows a small indeterminate
  `NSProgressIndicator` in place of `plus`, and Location is disabled in the
  menu (a temporary state, principle 15). The circle stays the same button:
  clicking it, or pressing it from the keyboard, opens the Add menu as
  usual, with Location disabled and every other item as before. VoiceOver
  reads it as "Add" with the value "Finding your location", and the value
  goes when the fix is sent or fails. The fix is sent at once as `m.location` with `geo_uri`
  `geo:37.33182,-122.03118;u=35` (RFC 5870, the uncertainty in whole metres)
  and `body` "Location: 37.33182, -122.03118". There is no address lookup,
  so nothing leaves for a third party, as with the [C6] location card the
  message then shows as. When permission is denied or restricted, Location
  stays in the menu and choosing it shows the notice line "Fabric can't use
  your location. Allow it in System Settings › Privacy & Security › Location
  Services." followed by an Open Settings link in `statusInteractive`; no fix
  within 15 s shows "Your location isn't available right now." Neither is red
  (principle 5). Gating: the Add menu's rule for the type on the wire
  (`m.room.message` in an unencrypted room, `m.room.encrypted` in an
  encrypted one); the Mac's
  permission is the user's own setting, not a server fact, so the item stays
  and explains.
- Poll editor: [C24].
- Notice line (ES `ComposerNotice`): 11 pt secondary text with a multicolour
  `exclamationmark.triangle.fill`, directly above the capsule, never a banner.
  It also carries the location sentences above and the slash command refusals
  of [S11].
- Text context menu: the system menu of `NSTextView`, with a palette row of
  Bold, Italic, Underline, Strikethrough at the top [M 24a]; no Text Effects.
- No send button; Return sends [M 09].
- Checks: container structure; heights for 1, 4, 8 and 12 lines and with one,
  three and ten draft images; the IME rules of ES 1.8.6 unchanged (C103);
  renders of every mode; the CR-W14-22 checks of [S11] and W14.7's row
  (captions, sticker sending, the pack header, pack references, the pack
  encryption footer, emotes in the field, location, Add menu gating), each
  with a render of the state it adds.

#### C14 Composer replacement bar (owner W14.7)

When sending is not possible, the field is replaced, keeping the container:

| Situation | Bar |
|-----------|-----|
| No permission to post | centred caption in `scopeCaption` type naming who may post (below): "Only admins can send messages", "Only admins and moderators can send messages" or "You can't send messages in this conversation" |
| Invite | glass buttons Decline, Block Sam…, and Join as a prominent glass button (`NSButton.tintProminence = .primary`) |
| Preview of a room not joined | Join (or "Ask to Join" for knock rooms; then "Request sent"), as the join conditions below allow |
| Writing a request | a Cancel glass button where the plus circle was, the field with the placeholder "Add a message (optional)", and Send Request as a prominent glass button where the emoji circle was, beside the field and not inside it; no plus or emoji circle; Return sends, Escape or Cancel goes back to Ask to Join (CR-W14-22) |
| Request pending (own membership `knock`) | caption "Request sent" and a Cancel Request glass button (CR-W14-22) |
| Request not accepted (the knock ended in a leave someone else sent) | caption "Your request to join wasn't accepted" and Ask Again while the knock conditions hold (CR-W14-22) |
| Needs an invitation (join rule `invite` or `private`; a knock or restricted rule that the user's server or the room's version can't use; a restricted room whose allow list is known and empty) | caption "You need an invitation to join this conversation" with no button (CR-W14-22) |
| Restricted room, the user in none of the allowed rooms | caption "Only members of Fabric Team can join this conversation", naming an allowed room or space, with no button (CR-W14-22) |
| Room version the server doesn't offer | caption "example.org can't join this conversation" with no button (CR-W14-22) |
| Banned, in a preview (a room that is not a held conversation [S4], such as one opened from a link) | caption "You're banned from this conversation" with no button (CR-W14-22) |
| Banned from a held conversation (owner decision 16, answer 18) | caption "You were banned from this conversation" and Forget Conversation…, or Remove from List… where Forget isn't offered, under the forget fact below; no join button |
| Removed from a held conversation (a `leave` someone else sent while the user was joined; owner decision 16, answer 18) | caption "You were removed from this conversation"; Rejoin or Ask to Join where the join conditions give Join or Ask to Join, or Go to New Room in that place in an upgraded room; Forget Conversation…, or Remove from List… where Forget isn't offered, under the forget fact below |
| Guest account in a knock room | caption "Guest accounts can't ask to join" and Create Account… ([S22]; CR-W14-22) |
| Guest account where a row gives Join and the room's guest access is known and not `can_join` | caption "This conversation doesn't allow guests" and Create Account… ([S22]; CR-W14-22) |
| Guest account in an encrypted conversation on a server that advertises no version from v1.2 | caption "Guest accounts can't send messages in this conversation" and Create Account… ([S22]; CR-W14-22) |
| Joining (after Join, Rejoin or Go to New Room) | caption "Joining…"; while the join queue retries a server that doesn't answer, the [S21] line under it and a Cancel link, as 3.21 and MAP §21 give "Joining…" everywhere (CR-W14-22) |
| Room upgraded (joined, or a preview whose state names the successor) | caption "This conversation continues in a new room" and Go to New Room, or in its place, as Go to New Room's gate below decides, "This conversation continues in a new room example.org can't join", "This conversation continues in a new room you need an invitation to join" or "This conversation continues in a new room only members of Fabric Team can join" with no button, or for a guest "The new room doesn't allow guests" with Create Account… ([S22]) (CR-W14-22) |
| You left (a held conversation the user left from this Mac) | caption "You left this conversation"; Rejoin or Ask to Join where the join conditions give Join or Ask to Join, or Go to New Room in that place in an upgraded room; Forget Conversation… under the forget fact below, and no other button where it isn't offered (CR-W14-18) |
| Sending paused by trust policy (C69) | caption "Sending is paused until you verify Alice or choose Send Anyway" over the field, field kept |

Every caption in this table is one sentence with no closing period, matching
the captions the bar already had.

Which row shows: the bar reads the user's own membership and the room's
state in this order, and the first match wins (owner decision 16, answer
18, for the held rows):

1. A step the user started and that is still running: Writing a request
   (after Ask to Join or Ask Again) or Joining… (after Join, Rejoin or Go to
   New Room).
2. Membership `invite`: the invite bar.
3. Membership `knock`: Request sent.
4. Membership `ban`: in a held conversation [S4], "You were banned from
   this conversation"; anywhere else, "You're banned from this
   conversation".
5. Membership `leave` that follows the user's own `knock` and was sent by
   someone else: Request not accepted.
6. Membership `leave` in a held conversation: "You left this conversation"
   when the user sent it (a leave from this Mac); "You were removed from
   this conversation" when someone else sent it. A leave from another of
   the user's devices is not held (the row leaves the list, owner decision
   16, answer 18), so its bar never shows.
7. Membership `leave`, or none, outside a held conversation (a preview
   [S15]): Room upgraded when the state Fabric holds for the room (a peeked
   world-readable room's, or a left room's own) has an `m.room.tombstone`
   naming a `replacement_room` that is a valid room ID, since joining a
   room that has been replaced only leads the user to a dead end;
   otherwise the bar the join conditions give. A summary carries no
   tombstone, so a preview from the summary alone shows the join
   conditions' bar, and a joined old room then shows row 8.
8. Membership `join` in a room whose `m.room.tombstone` names a
   `replacement_room` that is a valid room ID: Room upgraded, whatever the
   room's power levels say about posting. An upgrade normally raises the old
   room's `events_default` and `invite` to the greater of 50 and
   `users_default` + 1 (`room_upgrades.md` "Server behaviour", step 6), so
   most members are also denied `m.room.message` there; that is the case
   this bar exists for, and it must never read as a read-only room. A
   tombstone whose `replacement_room` is missing or not a valid room ID
   gives no Room upgraded bar, and the rows below decide.
9. Membership `join`, a guest account, an encrypted room, and a server
   that advertises no version from v1.2 (only r0.x, v1.0 or v1.1): the
   guest send row, "Guest accounts can't send messages in this
   conversation" with Create Account… ([S22]). Every send in an encrypted
   room is an `m.room.encrypted` event, and before v1.2 a guest may send
   only `m.room.message` (`guest_access.md`, `PUT
   /rooms/{roomId}/send`, changed in v1.2). While `/versions` has not been
   read, this row is skipped and a refused send takes the [S22] wording.
10. Membership `join` and the room denies the type on the wire: No
    permission to post.
11. Membership `join` and sending paused by trust policy: the pause caption
    over the field.
12. Membership `join`: the field.

Held-conversation bars (You left, Removed, Banned from a held
conversation) always keep their line and their list slot (below), whatever
the join conditions say. Only the join slot follows the join conditions:
Rejoin where they give Join, Ask to Join (which opens Writing a request)
where they give Ask to Join, and nothing where they give a caption. That
caption is not shown on a held bar, which already says why the field is
gone, so after leaving an invite-only room the bar still reads "You left
this conversation" with Forget Conversation…. A banned user's join slot is
always empty, Go to New Room included. In a room whose `m.room.tombstone`
names a `replacement_room` that is a valid room ID, the You left and
Removed bars' join slot holds Go to New Room in place of Rejoin or Ask to
Join, under Go to New Room's gate below: the old room is no longer used, so
rejoining it would not bring the user back to the conversation. Where the
gate gives a caption in place of the action, the slot is empty, as for a
join condition's caption; the transcript's tombstone line [C11] above
already says the conversation moved. Rejoin, Ask to Join or Go to New Room
is the prominent glass button at the trailing end, the list slot's button
a glass button before it, as the invite bar orders Decline before Join.
When the removal or ban gave a `reason`, the transcript's removal line
[C11] directly above the bar shows it (W14.5); the bar does not repeat it.
List slot (the forget fact): a held bar offers the same way out of the
list as the held row's menu and the Conversation menu over it [S4], under
the same facts, so the row and the bar never disagree:
- Forget Conversation… opens the forget alert [S30] and then
  `RoomActions.forget`, the same action and fact as [S4]'s Forget
  Conversation…: a full account (`AccountCapabilities.forget`) on a server
  whose `m.forget_forced_upon_leave` is not `enabled` true (absent, false
  or not yet known). Every held bar offers it under that fact.
- Where Forget Conversation… is not offered (the server forgets on leave,
  kick and ban, or the account is a guest, who cannot forget, ES 1.4.7),
  the Removed and Banned bars offer Remove from List… in its place: [S4]'s
  remove alert (3.30, "Alerts W14.4 adds"), and then, only after Remove,
  `RoomActions.removeFromList`, which sends no request, drops the held room
  from the list and schedules the forgotten-room compaction. Those rows are
  kept until the user acts (owner decision 16, answer 18), so without it the
  bar would show a conversation the user can't leave from where they are
  looking. The You left bar shows no list button there: its row goes when
  another conversation is selected (CR-W14-18).

Additions of CR-W14-22:

- No permission to post: shown when `RoomCapabilities.send(_:)` (DC 9.7,
  the W2.6 repair) denies the type on the wire (`m.room.message` in an
  unencrypted room, `m.room.encrypted` in an encrypted one; a level set
  only for `m.room.message` in an encrypted room changes nothing here) to
  the user's power under the room version's rules
  (`rooms/v12.md` auth rule 8; a creator of a version 12 room is never
  denied). The caption follows the level that type requires, using the role
  names of the member list (3.13), which are the levels room creation gives
  admins (100) and moderators (50). It names a role only when everyone with
  that role can post, so the reader, who may hold one of those roles, is
  never told something false:
  - above 50 and at most 100: "Only admins can send messages";
  - at most 50 and above the room's `users_default`: "Only admins and
    moderators can send messages";
  - any other level (above 100, where admins can't post either, or at or
    below `users_default`, where the user's own level is set lower): "You
    can't send messages in this conversation".
  At a required level of 75 a moderator at 50 reads "Only admins can send
  messages", never the moderators caption. The caption is not shown while
  the answer is unknown: the field stays editable and a refused send takes
  the [S12] path. A promotion or demotion that arrives by
  sync switches between the field and the caption, or between captions, at
  once; a draft typed before a demotion is kept and returns with the field.
- The bar's state comes from `RoomPreviewModel` (its `RoomPreviewAction`),
  the room's own membership (its `sender` included, which tells a leave
  from a removal) and whether [S4] holds the conversation, in the order
  above. Join and Rejoin are `MembershipAction.join`, Decline is `.leave`,
  Ask to Join and Ask Again are `.knock(via:)` with the typed text as the
  `StatedReason` (none when empty), Cancel Request is `.leave`, which
  retracts the knock (`_index.md` "Knocking on rooms").
- Join conditions (owner decision 15). Join, Ask to Join, Ask Again and Rejoin
  each read these facts: the versions the user's server advertises
  (`GET /versions`), the room versions it offers (`m.room_versions` in
  `GET /capabilities`, both held in `ServerFacts`), the account's access
  (`AccountCapabilities`, ES 1.4.7), and the room's join rule, allow list
  and version (`RoomPreviewSummary`'s `joinRule`, `allowedRooms` and
  `roomVersion`, or the room's own state for a room the user left), with,
  for a guest, the room's guest access (below). The rows, first match
  wins:
  - The user is banned: the banned caption.
  - The room's version is not among `m.room_versions`' available versions
    (when the capability is missing, the spec says only version "1" is
    available): the room-version caption, since the user's server cannot
    take part in the room. When the preview carries no version, or
    `/capabilities` has not been read yet, this row is skipped and a refused
    join takes the [S21] path.
  - `public`, or no join rule: Join.
  - `restricted` (the server advertises v1.2 or later, where restricted
    joins were added, and the room's version supports them, below): Join
    when the user is joined to at least one of the allowed rooms or spaces.
    When the allow list is known and empty, the needs-an-invitation
    caption: the spec says a user who meets no condition can't join
    (`_index.md` "Restricted rooms"). When the source carries no allow list
    (below), Join, and only the server can tell. Otherwise the restricted
    caption names the first allowed room or space Fabric knows by name
    ("Only members of Fabric Team can join this conversation"), or reads
    the needs-an-invitation caption when it knows none of their names. On a
    server that advertises only v1.0 or v1.1, the needs-an-invitation
    caption.
  - `knock` (the server advertises v1.1 or later, where `POST /knock` was
    added, and the room's version supports knocking): Ask to Join for a
    full account (`AccountCapabilities.knock`), the guest caption for a
    guest. On a server that advertises only v1.0, the needs-an-invitation
    caption.
  - `knock_restricted` (the server advertises v1.3 or later, where this
    rule was added, and the room's version supports it): Join alone when
    the user is joined to one of the allowed rooms or spaces, since that
    join succeeds and a request would add nothing; otherwise Ask to Join
    alone for a full account and the guest caption for a guest. Never both.
    When the allow list is not known (below), Ask to Join, since the rule
    lets anyone ask and a join could be refused.
    On a server that advertises only v1.2 or older, the needs-an-invitation
    caption, because such a server can neither knock on nor make a
    restricted join to the room.
  - `invite`, `private` or a rule Fabric does not know: the
    needs-an-invitation caption.
  Room versions and join rules follow 3.15's version-features rule (W14.10,
  CR-W14-19), which every surface that joins, links, lists or creates rooms
  shares: the feature matrix (`rooms/_index.md`) lists knocking in versions
  "7" to "12", restricted joins in "8" to "12" and `knock_restricted` in
  "10" to "12". Fabric matches the room's version string against those
  lists and never compares versions as numbers. A rule in a version that
  lacks it (a `knock` rule in a version "6" room, `restricted` in "7",
  `knock_restricted` in "8" or "9") is not applied by the room's servers,
  so only an invitation lets the user in: the needs-an-invitation caption.
  A version v1.19 does not define (a custom string such as
  `org.example.v13`) has none of the three features whatever its name, so a
  `knock`, `restricted` or `knock_restricted` rule there also gives the
  needs-an-invitation caption; `public` still gives Join once the
  `m.room_versions` row has passed. Only a version that could not be read
  at all is trusted: Fabric offers what the rule gives, and a refusal takes
  the [S21] path.
  Allow lists: the list is known only from a source that states it, the
  same three 3.15's preview pane hands over: the summary's
  `allowed_room_ids` when the field is present, the peeked
  `m.room.join_rules` `allow` list of a world-readable room, and a left
  room's own `m.room.join_rules` `allow` list. In the summary only an
  explicit `[]` is known to be empty: `room_summary.yaml` makes the field
  optional ("Empty or omitted otherwise"), and `im.nheko.summary` servers,
  which the summary gate also accepts, may leave it out, so an omitted
  field is not known. In a `join_rules` event, an empty or missing `allow`
  on a `restricted` rule is known to be empty, since `m.room.join_rules`
  says that no `allow` conditions make the room effectively invite-only. A
  directory entry (`/publicRooms`) carries no allow conditions, so until
  the summary or the peek arrives, or on a server outside the preview
  pane's summary gate (3.15: v1.15, or `im.nheko.summary`) with no peek,
  the list is not known. The conditions take the list as optional, absent
  when not known, and do not read `RoomPreviewSummary.allowedRooms`'s empty
  array as "not given".
  Guests: where a row above gives Join (Rejoin included), a guest account
  whose room's guest access is known and is not `can_join` gets the
  guest-access caption with Create Account… in place of Join, because
  servers let a guest join only rooms whose `m.room.guest_access` is present
  and `can_join` (`guest_access.md`). A guest learns the room's guest access
  from the sources 3.15's preview pane hands over, in its order, the first
  that answers deciding: a peeked world-readable room's
  `m.room.guest_access` (`GET /rooms/{roomId}/state`, which
  `guest_access.md` lets a guest call), where a value other than
  `can_join`, or a state that holds no such event, means guests can't
  join; the summary's `guest_can_join`, read under the summary gate
  without the guest's token (ES 1.3.7: `room_summary.yaml` lets a server
  answer a token-less read for a `public`, `knock`, `knock_restricted` or
  world-readable room, and `/room_summary` is not on `guest_access.md`'s
  list of endpoints a guest's token may call); for a room opened from Browse
  Public Rooms, the directory chunk's `guest_can_join` (`GET /publicRooms`
  needs no access token in `list_public_rooms.yaml`, and every chunk
  carries the required `guest_can_join`), also read without the guest's
  token; and a left room's own stored `m.room.guest_access`, read as the
  peeked one. No request carries the guest's token to `/room_summary`.
  While no source has answered, Join stays, as ES 1.4.7 allows
  ("or not yet known"), and a refusal takes the guest wording of [S22].
  Ask Again and Rejoin are the same actions again, so they follow these
  conditions at the moment the bar is drawn: after a refusal, a room that
  turned invite-only shows the needs-an-invitation caption in place of Ask
  Again, and a guest sees the guest caption. On a held conversation's bar
  the conditions fill only the join slot, as the held-conversation rule
  above says: the line and Forget Conversation… stay whatever they give. A
  join rule or guest access change that arrives by sync redraws the bar at
  once.
- Why Ask to Join is written on the bar here and in a sheet from a link:
  the bar is on screen whenever the room is (a preview, a held
  conversation), so the request is written where the button was, with no
  window in front of the room; a link with `action=join` [S15] can be
  opened from anywhere, before any bar is on screen, so 3.15 asks in its Ask
  to join sheet with its own message field and then shows this bar in its
  pending state. Both send the same `.knock(via:)` with the text as reason.
- Knock outcomes: an invite that answers the knock turns the bar into the
  invite bar; a join the server made for the user (auto-accept) opens the
  conversation with its field; a refused knock request shows the [S21]
  wording with Try Again. Offline, Send Request queues (ES) and the pending
  caption shows at once.
- Invite bar: Join shows "Joining…", then the field once the join is in
  sync; a failure shows the [S21] wording (a guest's per [S22]) with Try
  Again. Decline sends the leave; the row leaves the list and the selection
  moves as after Leave this Conversation. Block Sam… (`ignore_users.md`)
  shows an alert sheet [S30]: title "Block Sam?", informative text "You
  won't see messages or invitations from Sam, and this invitation will be
  declined. Sam can see that you declined, not that you blocked them.", then
  Cancel as the default button and Block with `hasDestructiveAction = true`
  in the HIG order (3.30's rule for destructive buttons: the decline can't
  be taken back). Block makes one account-data write of
  `m.ignored_user_list` that adds the inviter (the invite's sender) and
  keeps every other entry (the W4.2 ignore repair), then the decline; the
  bar and the invite row go. Cancel sends nothing. Once the inviter is
  ignored, the server may reject the invite for the user
  (`ignore_users.md`), so the leave can find no invite to decline: a leave
  refused while the user's membership is already `leave` counts as done,
  with no [S21] failure, and only a refusal that leaves the invite in place
  shows the [S21] wording. Unblocking is in Settings > Privacy & Security >
  Blocked People [S24]. Gating: ignoring works on every server version but
  writes account data, which a guest account cannot
  (`AccountCapabilities.ignoreUser`), so a guest's invite bar has Decline
  and Join only. Decline is left out when the invited room is known to
  carry the `m.server_notice` tag, since `server_notices.md` says such an
  invitation can't be rejected; with the tag unknown, the usual case, since
  sync carries no room account data for invitations, Decline stays and
  3.30's refused-decline alert covers the refusal (CR-W14-19). Block is
  also left out when the invite's sender is not
  known (an invite whose stripped member event carries no sender), since
  there is no one to ignore.
- Go to New Room calls `RoomUpgradeNavigation.goToSuccessor` (the W14.7
  headless upgrade repair). When the user is joined to the successor it is
  selected at once. Otherwise the bar reads "Joining…" while Fabric joins
  the room named by the tombstone's `replacement_room` by room ID with `via`
  set to the tombstone sender's server (`room_upgrades.md`), then selects
  it; the old room's tags and settings carry over
  (`MigrateRoomSettingsCommand`). A failure shows the [S21] wording with Try
  Again (a guest's per [S22]).
- Go to New Room's gate (owner decision 15). This is the action's one gate:
  `RoomUpgradeNavigation.offer(for:)` (part of the same headless repair)
  computes it, and this bar is the one place that shows its answer: the
  Room upgraded row (a joined old room, or a preview whose state names the
  successor) and the join slot of the You left and Removed bars. [C11]'s
  tombstone line (W14.5) states the upgrade with no button and no
  VoiceOver action, so Go to New Room never shows twice and never
  differently. In order, first match wins:
  - The tombstone's `replacement_room` is missing or not a valid room ID:
    no action anywhere (and, per the order above, no Room upgraded bar).
  - The user is joined to the successor: Go to New Room, which selects it;
    nothing else is checked.
  - A full account, under the preview pane's summary gate (3.15: the server
    advertises v1.15 or later, or lists `im.nheko.summary`;
    `room_summary`): Fabric reads the successor's summary through
    `DirectoryReader.summary(of:via:)` with the tombstone sender's server as
    `via` when the bar is first drawn, and runs the join conditions above on
    its `room_version`, `join_rule` and `allowed_room_ids`. The
    room-version row gives "This conversation continues in a new room
    example.org can't join", naming the user's server, with no button. Join
    gives Go to New Room, which joins. Ask to Join (a `knock` successor, or
    a `knock_restricted` one whose allowed rooms the user is in none of)
    gives Go to New Room, which here opens the successor's preview [S15]
    (W14.10's pane) with its bar at Ask to Join and sends nothing until the
    user asks. The needs-an-invitation caption gives "This conversation
    continues in a new room you need an invitation to join", and the
    restricted caption gives "This conversation continues in a new room only
    members of Fabric Team can join" (the invitation wording when Fabric
    knows none of the allowed rooms' names), each with no button; both are common
    after an upgrade, because servers copy the join rules to the new room
    but not the memberships (`room_upgrades.md` "Server behaviour", step 3).
  - A guest: the successor's guest access decides, read when the bar is
    first drawn with `GET /rooms/{roomId}/state/m.room.guest_access/` (on
    `guest_access.md`'s list for guests). A `200` answer whose
    `guest_access` is not `can_join` gives "The new room doesn't allow
    guests" with Create Account… ([S22]) and no Go to New Room; `can_join`
    gives Go to New Room. Any error (the successor is not world-readable, or
    the user's server is not in it) leaves it unknown. The guest's gate
    reads no summary of the successor.
  - Anything not known (the summary unread, failed or outside the gate, a
    guest's state read failed): Go to New Room, since unknown means
    offered, and a refused join takes the [S21] path ([S22] for a guest).
  The gate's answer is the same wherever the bar shows it. On the Room
  upgraded row it gives the action or one of the captions above. In a held
  bar's join slot it gives Go to New Room or, in place of a caption,
  nothing (the held-conversation rule above). Every state that reaches the
  old room keeps a way to the successor while the gate offers one: joined
  (row 8), left from this Mac or removed (row 6), and previewed with the
  room's state (row 7). Only a ban leaves the slot empty. A conversation
  the user left on another device is not held and leaves the list (owner
  decision 16, answer 18); opened again from a link, it is a preview, and
  row 7 applies once its state is read.
- Keyboard and VoiceOver: every bar button is in the key-view loop; the
  prominent button is the bar's default, so Return presses it while the bar
  has focus. The bar is a group labelled by its caption or, for an invite,
  "Invitation from Sam Taylor"; Request sent and the other captions are read
  as its value. While writing a request the field has focus and the loop is
  Cancel, the field, Send Request; Return in the field sends and Escape does
  what Cancel does. VoiceOver reads the field as "Add a message (optional),
  text field".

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
- Implementation, decided by P1 (4.2): step 1, with two additions that P1
  showed it needs. The steps were tried in this order:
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
     avatar at its leading end. This fallback needs the owner's approval
     before it is accepted.

  As written, step 1 leaves the overhang dead (the toolbar lays a
  frame-sized item view out 36 pt tall, 8 to 44 pt, so a click at 45 pt
  lands on the toolbar's item viewer, which can move the window, and a click
  at 60 pt on the transcript), and step 2 leaves the avatar dead (the title
  bar lies above the content in the frame view, so clicks at 10 and 45 pt
  land on the title bar and the spacer's viewer). The chosen build:
  - The toolbar item's view is a `TitleChipView` sized by Auto Layout
    (`translatesAutoresizingMaskIntoConstraints = false`, width the chip's,
    height 52 pt, the toolbar row). The toolbar keeps its 52 pt row and lays
    the view out from 0 to 52 pt, so the chip is drawn from 7.5 pt inside it:
    avatar 7.5 to 47.5, capsule 44 to 73, spilling 21 pt below the view
    (nothing clips it). The view returns `false` from
    `mouseDownCanMoveWindow`, so the whole titlebar band under the chip is
    its own and no click there starts a window drag; its `hitTest(_:)` claims
    only the drawn chip.
  - The main window's `sendEvent(_:)` delivers a left mouse-down inside the
    chip's drawn area to the chip before the usual routing, which is what
    makes the 21 pt below the row (where the hit view is the transcript)
    take clicks. Nothing else in the window is routed this way.
  - The capsule is the chip's only glass: the toolbar wraps the item in its
    `NSGlassContainerView`, which groups glass and draws none, and adds no
    item platter to a view item with `isBordered = false`.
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
  member rows, as secondary text: "Online", "Last active 2 hours ago"), then
  the person's status message on its own line in the same style, at most two
  lines. The wording of every presence state is [S13]'s presence rule (the
  long form here, the short form in member rows); with no presence received
  there is no line.
- Action circles: 36 pt circles in `boxFill`, 16 pt apart, centred, with 15 pt
  symbols in `labelColor` (`tertiaryLabelColor` when unavailable) [M 33]; no
  visible labels; accessibility labels. Person: Voice Call (`phone.fill`),
  Video Call (`video.fill`), Search in Conversation (`magnifyingglass`). Rooms
  with more than two members show only Search in Conversation: Fabric's calls
  are one-to-one (`voip_events.md`), so there is no group call to offer. A
  person page pushed from a member list shows one circle, Message
  (`message.fill`) [S13].
- Tabs: text tabs, `detailsTab` type, with a 28 pt glass pill behind the
  selected one and no track [M 33, 34a]: Info, Photos, Documents. The row
  starts at the 16 pt leading inset (not centred), and a full-width
  `separatorColor` hairline sits 16 pt under it, at the top of the scrolling
  content [M 50b]. Built as three borderless `NSButton`s (11 pt titles,
  semibold and `labelColor` when selected, regular and
  `secondaryLabelColor` otherwise) with one `NSGlassEffectView` pill
  (`cornerRadius = 14`, 28 pt tall) that moves behind the selected button.
  P10 (4.2) ruled out `NSSegmentedControl` (`segmentStyle = .automatic`,
  `borderShape = .capsule`): it draws a grey track behind every segment and a
  divider between unselected ones, where 33 shows only the selected pill.
  The buttons are a tab group for accessibility (`NSAccessibility.Role.tabGroup`
  with each button a radio button), and ← → move between them.
- Grouped box (`GroupedBoxView`): `boxFill`, `boxRadius`, rows of 47 pt with
  16 pt insets and hairlines inset 16 pt at both ends, `boxGap` (16 pt)
  between boxes [M 50b];
  rows are switches (`NSSwitch`), disclosure rows (`chevron.right` trailing),
  value rows (a pop-up trailing) or action rows (accent text; destructive rows
  in `failure`). Two forms join them (CR-W14-21):
  - Static value row: 47 pt, the title in `boxRow` type (after a leading
    symbol where the row's rule names one) and, where the row has one, the
    value trailing in `boxRow` type and `secondaryLabelColor`,
    tail-truncated; no control, no chevron and no hover or pressed state. It is not in
    the key-view loop; VoiceOver reads title and value as one static text
    element ("Local time, 4:12 PM, 9 hours ahead").
  - Subtitle row: any of the kinds above with one or two lines of
    `detailsSubtitle` type (11 regular, `secondaryLabelColor`) under the
    title, 2 pt from the title's line box, the pair centred vertically with
    10 pt above and below it: 52 pt with one subtitle line, 66 pt with two,
    never less than `boxRowHeight`. The trailing control or chevron centres
    on the whole row. Hairlines keep their 16 pt insets. A subtitle that
    does not fit is tail-truncated with the full text as tooltip, unless the
    row's own rule says otherwise. VoiceOver appends the subtitle to the
    row's label.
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
  = .soft`) so the list scrolls under it. P4 (4.2) showed the list's bottom
  content inset clearing it; with the accessory's default
  `automaticallyAppliesContentInsets = true` its view is inset 10 pt a side
  and sits 9 pt above the window's bottom edge, and the line's layout takes
  those as its margins.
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
  the point of change), verification request, server notice. A room upgrade
  is [C11]'s tombstone line and [C14]'s bar, never a card (CR-W14-26).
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
  line. Invites add "Sam Taylor invited you" in 13 semibold.
- Preview of a room the user has not joined: the intro draws what 3.15's
  room preview pane (W14.10, CR-W14-19) gives it, the summary's avatar, name,
  topic, canonical address, joined member count and lock line, or the
  directory row's or peeked state's on a server without summaries. What the
  bar under it offers, for each join rule, room version, allowed room and
  guest access, and the server versions that gate the summary and knocking,
  are [C14]'s join conditions and 3.15's version-features rule; this
  section does not restate them. W14.5 draws the intro and the dimmed peeked rows; W14.10's
  checks cover the preview.
- The preview's one line under the intro: when no peeked rows show under it
  (3.15: a room that is not world-readable, or a peek the server refuses),
  the intro adds one line in 11 pt secondary, and its words follow what
  [C14]'s bar offers for the room at that moment, so the line never names
  an action the bar does not have: "Ask to join to see messages" where the
  bar offers Ask to Join or Ask Again; "Join to see messages" where it
  offers Join; no line where the bar shows a caption (a guest in
  a knock room, a `knock` rule in a room version without knocking, a server
  below v1.1, an invitation needed) or "Request sent", since the bar's
  caption already says what can happen. Like [C14]'s captions, the line has
  no closing period. 3.15's "Join to see messages" is
  this line's Join case, never a second line. When the peek fails because
  the server does not answer, MAP §21's "Messages from this room aren't
  available right now" with Try Again takes the place instead, alone. A
  join rule or guest access change that redraws the bar redraws the line
  with it. Check: `previewIntroLineFollowsTheBar` (PLAN W14.5).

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
- Gating (owner decision 15, 3.8.5's rule for voting, CR-W14-20): voting is
  offered on an open poll while the account's membership is `join`, the room
  is not upgraded (no `m.room.tombstone` with a `replacement_room`), and its
  power reaches the level of the response's type on the wire:
  `m.poll.response`, or `m.room.encrypted` in an encrypted room, from
  `events` or else `events_default` (`RoomCapabilities.send`). While the
  power levels, or the encryption that decides the answer, are not yet
  known, the capsules are disabled buttons with no vote actions, as the
  palette is. Once the poll has ended, voting stops. Where voting is denied
  (a held conversation the account was removed or banned from, a member
  below the level, an upgraded room, an ended poll) the capsules stay as
  display, with the same widths, fills, counts and voters, since what
  Fabric receives is always shown. They are not buttons, have no empty
  `circle` (an option without voters shows nothing at its trailing end), and
  the poll has no vote actions. A click on voter avatars still opens Poll
  Details.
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
  3 options, you voted Wednesday") with a vote action per option while
  voting is offered (above), and none otherwise.
- Checks: render of open, voted, ended and undisclosed polls in both sides,
  and of an open poll where voting is denied;
  `pollHasNoAddChoice`; editor states; `pollDetailsListsVotersAndNoVotes`;
  `pollVotingFollowsMembershipAndTheResponseLevel` (section 4.3's W14.6
  row).

#### C25 Photo stack and photo grid (owner W14.6)

- Grouping (D31): consecutive `m.image` (and `m.video`) events from one sender
  within `photoStackWindow` (60 s) of each other, with nothing between them,
  form one stack item. A stack breaks a run like any message. An image or
  video that is a rich reply never joins a stack: it stands alone with its
  connector and quote [C10], and the images before and after it form separate
  stacks. Likewise a media event whose `filename` is present and differs
  from `body` (a captioned image or video) stands alone and ends the stack
  before it, since a stack has nowhere to put its caption ([C6],
  CR-W14-26).
- A reply to a photo inside a stack: the connector starts at the stack's one
  tail (the top item's in a fanned stack, the front item's in a pile), since
  only that item has a tail, and runs as [C10] says. The quote, which shows
  whenever the original is a stacked photo other than the item the tail
  belongs to (even when the stack is just above), names that photo by its
  thumbnail and "Photo", so the reader sees which one was answered; clicking
  the quote or the connector opens the reply overlay on that photo [C27].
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
  new stack; a text between breaks it; `replyBreaksAPhotoStack`: an image
  reply between two images gives three items); render of 2, 3, 4, 5 and 10 items;
  render of a reply to the second photo of a fanned stack (connector from the
  stack's tail, quote with that photo's thumbnail);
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
| M71 | `tapbackGlyphLift` | 0.146 (0.091 to 0.181) | 13 | ink of the thumbs-down, "!!" and "?" glyphs in the picker, centres x 2760, 2910, 2987, rows 560 to 622, saturated pixels only | mean colour of the top sixth of each glyph's ink against the bottom sixth, as a blend toward white: 0.091, 0.146, 0.181; median taken (P7) | 0.05 |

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
| Server and room support | Owner decision 15. An action, control, field or option is offered only where it works for the account's server and, for a room action, for that room. Each one names the fact that gates it: the spec versions in `GET /versions` and its `unstable_features`, an entry of `GET /capabilities` (`m.change_password`, `m.room_versions`, `m.set_displayname`, `m.set_avatar_url`, `m.3pid_changes`, `m.get_login_token`, `m.profile_fields`), the room's version (knocking 7 or later, restricted joins 8, `knock_restricted` 10, additional creators 12; redaction and power rules by version), the authentication API (legacy or OAuth 2.0, `oauth_aware_preferred`), guest or member access (`AccountCapabilities`, ES 1.4.7) or the user's power in the room. Unsupported means not shown at all: no greyed item, no menu entry. Disabled is only for a temporary state: offline where the action cannot queue, an operation in progress, nothing selected. Where hiding would leave the user unable to tell why something expected is missing (a room version the server does not offer, for example), one line of secondary text sits where the control would be. Received content is always shown, whatever these facts say. Each surface's checks cover both sides: offered on a full server, absent with the `spec-minimum` proxy profile and with an older advertised version (W14.15). |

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
  96 pt when dragged below 220 pt [S4]. Swift marks the method `override`, but
  NSSplitViewController has no implementation of it at run time
  (`instancesRespond(to:)` is false), so the override never calls `super`;
  P6 (4.2) showed real divider drags to 150 and 230 pt ending at 96 and 230.
- Toolbar (`allowsUserCustomization = false`, `displayMode = .iconOnly`),
  items in order: Filter (`NSMenuToolbarItem`, `showsIndicator = false`),
  `sidebarTrackingSeparator`, Compose, flexible space, title chip [C16]
  (`centeredItemIdentifiers`), flexible space, Video Call [D26] (its menu
  holds Video Call, Voice Call, a separator and Share My Screen…; shown only
  where 3.29's call facts hold: exactly two joined members, the user's power
  to send `m.call.invite` under the room version's power rules, and
  `AccountCapabilities` `placeCall`, in a joined conversation; Join, or the
  `video` item enabled or disabled, by 3.29's call states),
  `inspectorTrackingSeparator`.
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
| Account locked (the window's account is `session(.restricted(.locked))`, [S20]; CR-W14-25) | W14.13's two locked views in place of the sidebar's list and the transcript, no composer (the shell reads the account's `SessionPresentation`, ES 1.4.2, and hosts the views W14.13 registers in `LockedAccountSlots.sidebar` and `.pane`, as wave-C packages fill the content-pane slots); the "No conversation selected" toolbar with Compose disabled; File > New Message, New Group or Room…, Create Space… and Browse Public Rooms… disabled; the Filter menu's scopes and filters (Messages, the spaces, Unread, People) and their View menu items disabled, and Edit > Find's Search, Find in Conversation, Find Next and Find Previous disabled, since the search field and transcript they act on are not drawn; the Filter menu's accounts section still switches accounts; from the first frame after a relaunch while the stored lock holds ([S20]); back to the list, as it was, when the session is `active` again |
| Offline | normal window plus the footer line |
| Details open | the transcript narrows by 300 pt; the chip re-centres on it and Video Call moves to its trailing edge [M 33] |
| Narrow window (760 × 480) | opening Details collapses the sidebar (Show Sidebar appears) so the transcript keeps 400 pt |
| Wide window (1680 × 1050) | bubbles stop at their maximum width; extra width is margin |

Keyboard: ⌃⌘S toggles the sidebar (View > Show Sidebar), ⌥⌘I Details, ⌘0
brings the main window forward. VoiceOver: toolbar items labelled "Filter",
"New Message", the conversation name with "Show details" as hint, "Video
Call". The call item's label follows its title: while it reads Join it is
labelled "Join", with the hint "Answers the call" for a call ringing for
the user and "Shows the call window" otherwise; the Conversation menu's
items keep their own titles. Motion: the inspector opens with the system's
own animation; the sidebar snap uses `standard`.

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
  Mark as Read, Hide Alerts or Show Alerts; separator; Move to Low Priority
  (or Remove from Low Priority on a row in that group), Tags ›; separator;
  Copy Link to Conversation; separator; Leave Conversation…. On a held row
  (below: left from this Mac, removed or banned) the menu is Copy Link to
  Conversation; separator; Forget Conversation…. Where Forget is not offered
  (the server forgets on leave, or a guest) it is Copy Link to Conversation
  alone on a row left from this Mac, and Copy Link to Conversation;
  separator; Remove from List… on a removed or banned row. An
  item whose gating fact does not hold is left out, and a
  separator with nothing after it goes too (ES 1.4.7: Apple's apps leave out
  what does not apply).
- Swipe actions (`tableView(_:rowActionsForRow:edge:)`): leading edge Mark as
  Unread on a read row and Mark as Read on an unread or marked row, as the
  menu item flips, the glyph changing with the title
  (`message.badge.filled.fill` for Mark as Unread, `message.fill` for Mark as
  Read, both `systemBlue`); trailing edge Hide Alerts (`bell.slash.fill`) or
  Show Alerts (`bell.fill`), both `systemIndigo`, and Leave (destructive
  style). A swipe follows its menu item's gating fact: a held row offers
  no swipe, and a guest's trailing edge holds Leave only.

Row actions (CR-W14-18). Each action states the fact that offers it. "Absent"
means not in the context menu, the swipe, the Conversation menu [S29] or the
row's VoiceOver actions; "disabled" is used only for the temporary states
named. One exception, the rule of Apple's menus (a context menu leaves out
what does not apply to the item clicked; the menu bar keeps its items and
disables them): an invite row's own menu, swipe and VoiceOver actions leave
out the items its "Absent when" column names, but with an invite or a room
preview shown, the Conversation menu shows Pin, Mark as Read or Unread,
Hide Alerts, Move to Low Priority, Tags › and Copy Link to Conversation
disabled, because an invite or a preview is temporary (the user may still
join, owner decision 15) and no joined conversation is shown (3.29). Over a
held row [S4] the Conversation menu leaves out every one of these items
except Copy Link to Conversation, as the held row's own menu does. For a
guest it leaves out only the items the table below marks absent for a
guest (Pin, Hide Alerts, Move to Low Priority and Tags ›); Mark as Read or
Unread and Copy Link to Conversation stay.

| Action | What it does | Offered when | Absent when | Disabled while |
|--------|--------------|--------------|-------------|----------------|
| Pin, Unpin | [C2]: `RoomActions.pin` with `PinOrder.appending` (or `PinOrder.spread` when no number fits above the last ordered pin), `RoomActions.unpin` | a joined room on a full account (`AccountCapabilities.tagRoom`) | a guest; a held row | never (offline edits queue, 3.0) |
| Mark as Unread | `RoomActions.markUnread`: room account data `m.marked_unread` `{"unread": true}`, and nothing else: no receipt, no `m.fully_read` (`read_markers.md`) | every joined room that is read, on every server and account. Gating fact: none from the server. The flag is plain room account data (`PUT /user/{userId}/rooms/{roomId}/account_data/{type}`), which every version Fabric speaks has, and the module, though added in v1.12, places no requirement on servers (`read_markers.md` "Server behaviour"), so no advertised version hides it. A guest, which cannot write account data, keeps its flag on the Mac until it becomes a full account (DC 9.10); one rule for every account: the item is offered, and only where the flag is stored differs | a held row; an invite | never (while a leave from this Mac is queued, the row keeps its joined menu) |
| Mark as Read | the existing receipt path (PN `ReceiptGate`, PN 1.11), which also clears a set flag. For a guest the gate submits the same commands and DC 9.10 holds the receipt, the fully-read marker and the cleared flag on the Mac until the account is upgraded (PN 1.11's "Guest account" row), so the item works the same for every account | a joined room that is unread or marked unread | a held row; an invite | never |
| Hide Alerts, Show Alerts | the same edit as W14.8's Hide Alerts switch (MAP §13's mapping), through W7.2's per-room notification backend; Show Alerts removes it, returning the room to the account default | a joined room on a full account (`AccountCapabilities.setRoomNotificationLevel`) | a guest (push rules need a full account, ES 1.4.7); a held row | the room's first `RoomNotificationState` read is still loading |
| Move to Low Priority, Remove from Low Priority | `RoomActions.moveToLowPriority` (removes `m.favourite` first when the room is pinned, then adds `m.lowpriority`), `RoomActions.removeFromLowPriority` | a joined room on a full account (`tagRoom`) | a guest; a held row | never |
| Tags › | adds or removes a user tag (below) | a joined room on a full account (`tagRoom`) | a guest; a held row | never |
| Copy Link to Conversation | puts the room's matrix.to link on the general pasteboard (below); sends nothing | every joined row and every held row, on any account, guests included | invite rows (the room's members and power are not known yet) | never |
| Leave Conversation… | the leave alert [S30]; once Leave is chosen the leave is queued and the row reads "Leaving…" [C4] | a joined room | a held row, where Forget Conversation… (or Remove from List…) takes its place | the leave is queued and not yet confirmed (the item shows, disabled; a refused leave enables it again) |
| Forget Conversation… | the forget alert [S30], then `RoomActions.forget` | a held row (left from this Mac, removed or banned) of a full account (`AccountCapabilities.forget`) on a server that does not forget on leave: `ServerFacts.capabilities` has no `m.forget_forced_upon_leave`, has it with `enabled` false, or is not known (never read, or every read so far failed) (`client-server-api` "`m.forget_forced_upon_leave` capability", added in v1.18: with `enabled` false a client may tell leaving and forgetting apart, and when the capability is not present clients should assume the server does not forget; Fabric applies that default to facts it does not know rather than wait on a read that may keep failing, and a refresh that learns `enabled` true hides the item) | the server's `m.forget_forced_upon_leave` has `enabled` true: the server forgot the room with the leave, kick or ban, exactly as if `/forget` had been called, so there is nothing left to forget; a guest (forgetting needs a full account, ES 1.4.7); every joined or invited row | never: a row is held only once its leave, removal or ban is confirmed, so nothing is left to wait for |
| Remove from List… | the remove alert [S30]; then, with no request to the server, the row leaves the list and the room's data on this Mac is deleted by the forgotten-room compaction (`RoomActions.removeFromList`, a request of 4.4) | a removed or banned held row where Forget Conversation… is not offered: the server's `m.forget_forced_upon_leave` has `enabled` true (the server has already forgotten the room, so the row would otherwise stay for good), or the account is a guest | a row left from this Mac (it goes when another conversation is selected); every row where Forget Conversation… is offered; every joined or invited row | never |

- Mark as Unread's effect: the row shows the unread dot [C3] (hollow when
  alerts are hidden, as for any unread room), its label says "marked unread",
  the item's title flips to Mark as Read, the room is listed under Filter By >
  Unread and Next Unread stops on it. Opening the conversation clears the flag
  (`read_markers.md`, DC 11.3); Mark as Read on a row that is only marked
  clears the flag and sends no receipt.
- Hide Alerts' state: the title, the row's `bell.slash` [C4] and the hollow
  dot [C3] read `RoomNotificationState.alertsHidden` from W7.2's per-room read,
  so a room that has no push rule reads "Hide Alerts" and can be muted from
  the row. The menu item, the trailing swipe and ⌥⌘M send the same edit.
- Low Priority: dragging a row onto the Low Priority group row moves it there,
  and dragging a row out of the group onto the list removes the tag, as
  dragging to the grid pins. Moving a pinned row takes it out of the grid,
  because favourites take precedence in the section rule (W3.4). Rows inside
  the group follow `m.lowpriority`'s `order`, rooms without one last, then by
  recent activity; the group never re-sorts what W3.4's key gives it. There is
  no swipe and no key, as Messages has neither for its own list placement; the
  item is in the Conversation menu [S29] and is a VoiceOver action of the row.
- Tags ›: a submenu listing the account's user tags (W3.4's distinct-tags
  read) by display name in display-name order, each with a checkmark when the
  room carries it (a room may carry several), then a separator and "New
  Tag…". Choosing a tag adds it to the room or removes it (`PUT` or `DELETE
  /user/{userId}/rooms/{roomId}/tags/{tag}`, with the tag's own name, so a tag
  that has no namespace stays bare). A `u.` tag shows the text after `u.`; a
  tag with no namespace shows its name as it is; unknown `m.*` tags and
  `tld.name.*` tags of other clients are never shown (`tags.md`). Fabric
  reads `tld.name.*` literally: a tag is another client's when, after
  splitting at its dots, it has at least three non-empty parts and does not
  start with `m.` or `u.` (`com.example.x`, `im.vector.hidden.x`); Fabric
  writes no such tags of its own. A tag with one dot, or with an empty part,
  fits none of the namespaces and is a bare user tag shown as it is
  (`work.q3` shows as "work.q3"), as `tags.md` says of "any tag not
  matching the above rules". Two tags with the same display name (a bare
  `work` and `u.work`) show as one item, checked when the room carries
  either; choosing it on a room that carries one or both removes them all,
  and on a room that carries neither adds `u.work`. Filter By > Tags [S5]
  merges them the same way. With no user tags the submenu holds only New
  Tag…. The same submenu is in the
  Conversation menu [S29] for the shown conversation, under the same fact, as
  Finder's File menu holds its Tags; it has no key.
- New Tag… opens a sheet [C18] titled "New Tag" with one field, "Name:", and
  Cancel and Add (default). Add writes `u.<name>` to the room. It is disabled
  while the trimmed name is empty, and while `u.<name>` is longer than 255
  bytes in UTF-8 (`tags.md`'s limit), when the line "This name is too long."
  shows under the field in `secondaryLabelColor`. A name equal to an existing
  tag's display name adds that tag (the `u.` one when a bare tag and a `u.`
  tag share the name). Return adds, Escape cancels.
- Copy Link to Conversation copies the link as a URL and as plain text: the
  canonical alias's link (`https://matrix.to/#/%23climbing%3Aexample.org`)
  when the room has one, otherwise the room ID's link with up to three `via`
  servers from the shared permalink builder (W12.1; `appendices.md`
  "Routing": the highest-power server at level 50 or more, creators first in
  room version 12, then by joined population, never an ACL-denied server or
  an IP literal), every component percent-encoded. The link is never put
  together in the UI.
- Held rows (CR-W14-18, owner decision 16, answer 18). DC 10.5's query does
  not list a room the account has left, so the sidebar keeps a held row, in
  the left variant of [C4], in two cases with two lifetimes.
  (1) A leave from this Mac. Leave Conversation… from the row's context
  menu, its trailing swipe, its VoiceOver action or the Conversation menu
  queues the leave. While it is queued the row keeps its joined look and
  menu, reads "Leaving…" [C4], and shows Leave Conversation… disabled; the
  selection and the inspector stay (3.30, W14.3's queued-leave change).
  Once the server confirms the leave, the row it acted on is held, in its
  place, whether or not it was selected (a right-click or a swipe does not
  select it), reading "You left this conversation". When the server refuses
  the leave, the row returns to its joined preview and full menu, and 3.30's
  Can't Leave alert says why. A row left from this Mac is let go when
  another conversation is selected, when the scope or a filter changes, or
  when another leave from this Mac is confirmed, so at most one such row is
  held at a time; selecting it keeps it and shows its transcript with the
  "You left" bar [C14]. Answer 18 does not cover this case, and this rule
  keeps it: the user chose to leave, as with a leave from another device,
  which leaves the list, and the row is held only so that Forget is at hand
  right after.
  (2) A removal or a ban. A conversation the user was removed from (the own
  membership becomes `leave`, sent by another user, over `join`) or banned
  from (it becomes `ban` over `join`) stays in the list as a held row,
  whichever conversation was open when it happened and whether or not the
  row was ever opened. It stays through selection, scope and filter
  changes, other held rows and relaunches, until the user forgets it (or
  removes it from the list, below). It reads "You were removed from this
  conversation" or "You were banned from this conversation", with the
  reason on the second line when one was given [C4]. It is always a
  conversation row: a pinned or Low Priority room leaves the grid or the
  group, and Fabric writes nothing to its tags. It keeps its place by its
  last activity, has no unread mark, and is listed wherever its stored
  facts place it (the Messages scope, a space that lists it, People for a
  direct conversation, a tag it carries), except under Unread. Selecting it
  shows its transcript, which ends with W14.5's [C11] line ("Bob removed
  you"), and W14.7's held-conversation bar [C14], "You were removed from
  this conversation" or "You were banned from this conversation", with
  Forget Conversation… under the forget fact below (CR-W14-18's request to
  W14.7, 4.4). The rows come from the store, not from the
  sidebar: DC 10.5's list keeps these rooms until they are forgotten, across
  relaunches and continuity resets, and a new store learns them from an
  initial sync that includes left rooms (`include_leave`), a headless
  request of 4.4. Later changes: an invitation or a join (Rejoin where
  [C14]'s join conditions allow, or a join from another device) turns the
  row back into an ordinary row; an unban (a `leave` sent by another user
  over the `ban`) keeps it held and changes its line to "You were removed
  from this conversation". A ban or a refusal while the user was only
  invited or asking to join is not a removal from a conversation the user
  was in: the invite row or the request ends as 3.15 and [C14] say.
- A leave from another device (a `leave` the user sent that this Mac did not
  queue) is not held: the row leaves the list on the sync that records it,
  even while the conversation is open (answer 18: the user chose it). An
  open conversation's transcript then shows No Conversation Selected, as
  after Forget, and the inspector closes.
- Forget Conversation… on a held row opens the forget alert (3.30, "Alerts
  W14.4 adds"): Forget "Climbing Club"? / "Its messages are removed from
  this Mac and from your account. You can't undo this." / Cancel, Forget
  (destructive). Cancel sends nothing. Only Forget constructs the
  `DestructiveConsent` (DC 16) and submits `MembershipCommand(.forget)`
  through `RoomActions.forget` (W14.3), which sends `POST
  /rooms/{roomId}/forget` and schedules the forgotten-room compaction; the
  row leaves at once, and if it was open the transcript shows No
  Conversation Selected. The [C14] bar's Forget Conversation… button
  (W14.7) opens the same alert, does the same and follows the same fact.
- Conversation menu over a held row: selecting a held row shows its
  conversation, and the Conversation menu [S29] follows the row's menu.
  Forget Conversation… (or Remove from List…) takes the place of Leave
  Conversation…, under the same facts and with the same alert; Pin, Mark as
  Read or Unread, Hide Alerts, Move to Low Priority and Tags › are hidden;
  Copy Link to Conversation stays. W14.4 registers the
  `forgetConversation(_:)` and `removeFromList(_:)` responders, which act on
  the shown held conversation.
- A server whose `m.forget_forced_upon_leave` has `enabled` true forgets the
  room with the leave, kick or ban itself. Rows are still held, so leaving,
  removal and bans look the same on every server, but there is nothing to
  forget: no Forget item, no forget alert, no `POST /forget`, and the
  [C14] bar shows no Forget Conversation… button (W14.7). A
  row left from this Mac holds Copy Link to
  Conversation only and goes as (1) says. A removed or banned row would
  otherwise stay for good, so its menu holds Copy Link to Conversation;
  separator; Remove from List…, which opens the remove alert (3.30, "Alerts
  W14.4 adds"): Remove "Climbing Club" from the List? / "Its messages are
  removed from this Mac. Your server has already forgotten this
  conversation." / Cancel, Remove (destructive). Only Remove constructs the
  `DestructiveConsent` and calls `RoomActions.removeFromList` (4.4), which
  sends nothing, drops the held room from DC's list and schedules the
  forgotten-room compaction. A guest, who cannot forget (ES 1.4.7), gets the
  same Remove from List… on a removed or banned row. Remove from List… is
  offered in three places, under the same fact: the held row's context
  menu (and its VoiceOver action), the Conversation menu over the held
  conversation [S29], and the Removed and Banned bars of [C14] (W14.7),
  in the place Forget Conversation… takes where it is offered, so the row
  and the bar never disagree. The You left bar shows no list button, since
  its row goes when another conversation is selected.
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
| Leave from this Mac queued | the row unchanged but for "Leaving…" [C4] and a disabled Leave Conversation…; a refused leave restores its joined preview |
| Left from this Mac (confirmed) | the held row [C4] with its own menu (above) until another conversation is selected, the scope or a filter changes, or another leave from this Mac is confirmed |
| Removed or banned (whichever conversation was open) | the held row [C4] with its line and Forget Conversation…, kept through selection, scope and filter changes and relaunches until forgotten (owner decision 16, answer 18) |
| Left from another device | no row: it leaves the list, and an open transcript shows No Conversation Selected |
| Server forgets on leave (`m.forget_forced_upon_leave` `enabled` true) | a row left from this Mac with Copy Link to Conversation only; a removed or banned row with Copy Link to Conversation and Remove from List… |
| Guest account | no Pin, Unpin, Hide Alerts, Low Priority, Tags or Forget anywhere (a removed or banned row offers Remove from List…); the grid and the Low Priority group row accept no drop; favourites and tags already on the account are shown as received |

Keyboard: ↑ ↓ move, Return opens and keeps focus in the list (ES 1.8.7),
type-select by name, ⌘1 to ⌘9 pins, ⌥⌘1 first unpinned, ⌃Tab and ⌃⇧Tab next
and previous conversation, ⇧⌘U Mark as Read or Unread, ⌥⌘M Hide Alerts.
VoiceOver: [C4] labels; the pinned grid is a list named "Pinned"; swipe
actions are custom actions, and so is every context-menu item the row offers
(Pin, Mark as Unread, Hide Alerts, Move to Low Priority, Copy Link to
Conversation, Leave, Forget, Remove from List), named as the menu names them and offered under
the same facts; Tags stay in the context menu (VO-Shift-M) and the
Conversation menu, as submenus are not custom actions. The New Tag sheet's
field is labelled "Name", its visible label without the colon; the sheet's
title gives the context. Motion: inserts and moves animate with `standard`
(fade under Reduce Motion), and never while frozen.

Checks: `conversationRowGeometryMatchesReference` (M10 to M19, all variants);
`heightOfRowIsACacheLookup` (a counting delegate shows no layout work in
`heightOfRow`); label format; menu and swipe equivalence; reorder freeze tests
of ES pass unchanged; skeleton render; empty-filter render. Row actions
(CR-W14-18), each run in the production window over tuwunel and read back
from the server's request log: `markAsUnreadWritesTheFlagNotTheReadMarker`;
`markAsUnreadWorksWhenTheServerAdvertisesOnlyV1_11`;
`leadingSwipeFlipsWithTheMenuItem`;
`contextMenuPinAppendsAndUnpinRemovesTheTag`;
`lowPriorityActionMovesTheRowAndBack`; `lowPriorityRowsFollowTagOrder`;
`tagsSubmenuTogglesTags`; `newTagWritesUPrefixedNameWithin255Bytes`;
`bareTagNameShowsAsIs` (with `work.q3` shown as it is and `com.example.x`
never shown); `tagsWithTheSameDisplayNameShowAsOne`;
`copyLinkToConversationUsesAliasOrViaServers`;
`hideAlertsFromTheRowWorksForARoomWithoutARule`;
`forgetLeftConversationRemovesItAfterConsent`;
`leaveFromAnUnselectedRowHoldsItAndOffersForget` (also: "Leaving…" and the
joined menu while the leave is queued, and a refused leave restoring the
joined row); `removalOrBanKeepsAHeldRowUntilForgotten` (a kick and a ban
while another conversation is open, each kept with its line and Forget
through selection, scope and filter changes and a relaunch);
`leaveFromAnotherDeviceRemovesTheRowEvenWhenOpen`;
`forgetAbsentWhereTheServerForgetsOnLeave`;
`removeFromListWhereForgetIsNotOffered`;
`conversationMenuOverHeldLeftRowOffersForgetNotLeave`;
`conversationMenuDisablesRowItemsOverAPreviewOrAnInvite`;
`guestRowMenuOffersNoTagPushRuleOrForgetItems`; the menu-parity render of
every row menu (joined, leaving, Low Priority, invite, held left, removed,
banned, held left and removed on a server that forgets on leave, guest), and
of the Conversation menu over a held conversation, a preview and an
invite.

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
 │   ◌ Mentions                            │  at (CR-W14-18)
 │   ◌ Tags                             ›  │  tag; only with user tags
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
  ⌃⌘6, Unread ⌃⌘7, People ⌃⌘8, Mentions ⌃⌘9.
- Mentions (CR-W14-18, owner decision 16, answer 17): the third item under
  Filter By. Choosing it replaces the conversation rows with the Mentions
  list: the messages that mentioned you, mentioned `@room`, or matched a
  keyword or highlight rule, from Fabric's own notification records (W7.2's
  bounded history of highlight and notify decisions), encrypted
  conversations included, newest first. Only the highlight records are
  listed, as owner decision 16, answer 17 says: a pill or `m.mentions`
  naming you, an `@room` mention (`m.mentions` with `room: true`, the
  `.m.rule.is_room_mention` rule, or the legacy `.m.rule.roomnotif` text
  rule), a keyword, a highlight rule. Records that only notify are left out,
  even in a conversation set to alert for every message: they are already in
  the transcript and under Unread, and in a busy room they would bury the
  messages addressed to you. W7.2 keeps both kinds for the notification
  summary it serves, and stores each record's kind (highlight or notify), a
  request of 4.4 the list depends on; the list reads the highlight kind
  only. It narrows to the current scope (a space shows mentions in its conversations)
  and turns Unread, People and Tags off, as they choose conversations and it
  lists messages; choosing one of them turns Mentions off. Each row is a
  message result of [S6]: the conversation's name and the time in
  `searchMeta`, the message as a mini bubble with the sender's 28 pt avatar
  in groups, and `chevron.right`. There is no query, so the bubble's text is
  at full opacity with no semibold words (search's 80 percent and semibold
  matches do not apply); only your pill is drawn in the accent colour (owner decision 16, answer 6). Return or a click opens the transcript at the message with
  `searchFlash`; Mentions stays chosen. A message removed since leaves the
  list. Searching (⌘F) while Mentions is chosen searches the current scope as
  [S6] always does, not only the mentions; the results replace the list, and
  Escape, or clearing the field, returns to the Mentions list with Mentions
  still chosen. The Dock menu's "Show All Mentions" item [S28] (W14.14)
  opens the main window on the Messages scope with Mentions chosen. Gating fact: none from the server or the room;
  the records are made on this Mac, so every account has the item, guests and
  servers of every version included.
- Tags (CR-W14-18, `tags.md`): the last item under Filter By, with a submenu
  of the account's user tags by display name (W3.4's distinct-tags read) and a
  checkmark on the one chosen. Choosing a tag lists the conversations that
  carry it (`RoomListFilter.userTag`), combined with the scope and with Unread
  or People like the other filters; choosing it again turns it off; one tag at
  a time. The rows follow that tag's `order` (`tags.md`: 0 first, rooms whose
  tag has no `order` after those with one, then recent activity), as W3.4's
  per-tag query gives it from the `order` its user-tag index stores; the list
  never re-sorts it, and Unread or People only narrow it. The same order holds
  for the grid's `m.favourite` [C2] and the Low Priority group, so every list
  under a tag follows the order other clients write. It has no key, because
  the tags are the user's own. Gating fact: the
  account holds at least one user tag; the item is absent otherwise, so a
  guest, which holds no tags, never sees it. Tags are named and merged as
  [S4]'s Tags › names them: a bare `work` and `u.work` are one item that
  lists rooms carrying either, and `work.q3` is a user tag.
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
list); no user tags (no Tags item); Mentions with none recorded (the [C21]
symbol state with `at`, "No Mentions" and "Messages that mention you appear
here."); Mentions loading: no placeholder, because the records are on this
Mac and the first page is a local read within ES-B11's budget; the list area
stays empty until it arrives, so no skeleton of another shape jumps when it
fills; a tag filter with no
match ("No Conversations Tagged Work", the [S4] empty-filter state).
Keyboard: the shortcuts above from anywhere; the menu opens with Space on the
focused toolbar item. VoiceOver: "Filter, menu button"; space items
read "Climbing Club, unread"; the current scope is announced when it changes,
and so are Mentions and a tag filter ("Mentions", "Tagged Work"). The Mentions
list is a list named "Mentions" whose rows read like search results: "Climbing
Club, Sam, @Omar can you sign off on the plan, 9:12 AM".

Checks: `filterMenuFollowsMessagesShape` (scopes with images, a "Filter By"
section header, no key equivalents displayed); shortcuts unique;
`twoHundredSpacesKeepTheMenuShort`; `filterButtonNeverShowsTheScope`; the
mention indicator appears for an out-of-scope mention;
`mentionsListShowsRecordedMentionsNewestFirst` (production window: a keyword
match, a pill mention and an `@room` mention by an admin (`m.mentions` with
`room: true`) in an encrypted room appear, newest first; a plain message
does not, even in a room whose push rule notifies for every message; a row
opens the transcript at its event; a missing kind turns it red); `mentionsListOfferedToAGuest`;
`searchFromMentionsReturnsToMentionsOnEscape`;
`filterByTagsListsUserTagsOnly`; `tagFilterCombinesWithScope`;
`tagFilterRowsFollowTheTagsOrder` (rooms tagged `u.work` with orders 0.7, 0
and 0.2, one without an order and an older one without an order, written by
nio: the list reads 0, 0.2, 0.7, then the two unordered rooms newest first,
and a new message in the 0.7 room does not move it);
`tagsFilterAbsentWithoutUserTags`; render of the Mentions list with a pill
at full opacity.

### 3.6 Search

References: 38, 39, 40.

- `NSSearchField` (`borderShape = .capsule`, `controlSize = .extraLarge`) in a
  top-aligned `NSSplitViewItemAccessoryViewController` of the sidebar,
  `automaticallyAppliesContentInsets = false`,
  `preferredScrollEdgeEffectStyle = .soft` (2.9), inset 8 pt [M 09]; P4 (4.2)
  showed the list scrolling beneath it.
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
- Server search (CR-W14-18; DC 14.9, `search.md`). Messages has no server
  search, so the row follows the group's own trailing-link style, the "Show
  More" row that already ends a group of results. It is the last row of the
  Messages group, in `searchSection`'s "Show More" style (13 pt,
  `controlAccentColor`, no glass), and follows `SearchModel`'s server
  progress:

  | Progress | Row |
  |----------|-----|
  | `.offered`, `.more` | "Search Older Messages on the Server"; a click or Return asks for the next page |
  | `.searching` | a small `NSProgressIndicator` (spinning, `.small`) and "Searching the Server…" in `secondaryLabelColor` |
  | `.failed` | "Couldn't search the server." with Try Again, the error-row style above, shown once per query |
  | `.finished` | no row; when the server added no result, the `scopeCaption` line "No older messages found on the server." |
  | `.unsupported` | no row; the coverage note adds "example.org doesn't search older messages." |

  Gating facts: the account is a full account (`AccountCapabilities`
  `.serverSearch`; a guest has no server search, DC 9.10, so it never sees
  the row); the searched scope holds at least one unencrypted room whose
  coverage is `gapsRemain` (the server does not search
  encrypted rooms, `search.md`; the W6.3 repair gives the model this rule), so
  a scope of encrypted rooms only shows just the coverage note "Encrypted
  conversations are searched on this Mac only."; and the server searches:
  `search.yaml` is in every version Fabric speaks, but a server that answers
  the request with `M_UNRECOGNIZED` (404 or 405) is taken as not searching, and
  the row is gone for that account until Fabric relaunches (`.unsupported`).
  `.unsupported` is W14.4's addition to `ServerSearchProgress`
  (`Sources/FabricPresentation/Search/SearchModel.swift`). It is set from
  `ServerSearchFailure.unrecognized`, a case the W6.3 repair adds (a
  request of 4.4, which W14.4 depends on) in
  `Sources/FabricSearch/Server/ServerSearch.swift` for FabricNet's existing
  classification `NetworkFailure.rejected(.unrecognized, status:)`
  (`M_UNRECOGNIZED`, a 404 or 405 with no Matrix error body, or a 501), which
  today's `ServerSearchFailure.failed(FailureClass)` cannot tell from other
  rejections. Every other failure stays `.failed`.
  Offline is temporary: the row stays, disabled, and the note's line "Server
  results appear when you're back online." says why.
- Server results (W6.3 repair): every result of a server page is listed,
  merged with the local hits by event ID, newest first. A hit only the server
  found adds "On Server" to its `searchMeta` line ("Design Review · On Server ·
  3/14/25") and to its VoiceOver label; a hit found both ways, or only on this
  Mac, shows nothing more. Server hits put the server's `highlights` words in
  semibold instead of the query terms, so a stemmed match ("planning" for
  "plans") shows the word that matched. A name or topic change the server
  found is a result row with the conversation's name and time in `searchMeta`
  and the change as a [C11] event line ("Alice named the conversation “Budget
  2027”", "Alice changed the topic to “Q3 planning”") in place of a mini
  bubble; opening it opens the transcript at that event with `searchFlash`.

States: no results (`ContentUnavailableView.search(text:)`: "No Results",
"Check the spelling or try a new search." [M 40], then the coverage note and,
where it is offered, the server search row); offline (local results only, the
note adds "Server results appear when you're back online."); indexing (the
note's second line); error (a row "Search isn't available right now." with
Try Again). VoiceOver: results are a list with group headings; the result
count is announced after typing stops for 1 s; the server search row is a
button with its title, and "Searching the server" and the new count are
announced. The row is in the results' key-view loop; arrows reach it like any
result. Escape clears the field and restores the list, which is the Mentions
list when Mentions is chosen [S5].

Checks: `twentyFastKeysAfterCommandFAllReachSidebarSearch` (replaces ES's
quick-switcher test); filter under one frame for 5,000 rooms (SEARCH-06/07);
`searchHasNoFilterChips`; render of suggestions, results, no results and
scoped search; `serverSearchRowFollowsOfferedSearchingFailedFinished`;
`encryptedOnlyScopeShowsNoServerSearchRow`;
`serverSearchRowAbsentForAGuest`;
`serverThatDoesNotSearchHidesTheRowAndSaysSo`;
`serverOnlyHitShowsOnServerInMetaAndVoiceOver`; `serverHitBoldsItsHighlights`;
`roomNameChangeResultRendersAsSystemLine`; a render of results with a server
page.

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
  line per run below it. Details > Show Joins and Leaves overrides. Removals,
  bans, unbans, knocks and their outcomes, and any membership line with a
  reason are never hidden or folded [C11].
- Mentions of you are an accent pill or, for a message the push rules
  highlighted without a pill, the "@" mark beside the bubble [C6]; the "@"
  floating button finds them.

#### 3.8.3 Edits, removals and decryption states

| Item | Look |
|------|------|
| Edited | [C26]: "Edited" in the status (newest own) or under the bubble (other messages, any sender) in `statusLine` type; click expands the history |
| Edit not decrypted | "Edited · Waiting for the edit" in secondary until it decrypts |
| Removed | [C11] event line "You unsent a message", "Alice unsent a message" or "Bob removed a message"; no bubble [M 20] |
| Awaiting decryption | received bubble, `lock.circle.dotted` at 12 pt and "Waiting for this message…" in italic secondary; height reserved so nothing jumps when it decrypts |
| Undecryptable | the same bubble with `lock.slash` and the short reason from EI's `UndecryptableReason`; click opens the "Why?" popover [C22] with the full sentence and the one fix (Restore from Recovery Key…, Verify This Mac…) |
| Unsupported | received bubble, "This message can't be shown in Fabric." in secondary; View Source in the context menu (developer setting) |
| Authenticity warning | `exclamationmark.shield` at 12 pt in secondary (red only for `otherUsersDevice`) outside the bubble on the side away from the sender; click opens a popover with the case's sentence and, only where the table below names one, its fix [S14] |
| From an unverified device (`notCrossSigned`; owner decision 16, answer 5; `end_to_end_encryption.md` 68 to 72, EI 1.23) | collapsed: a received bubble holding "Sent from a device Alice hasn't verified" in italic secondary and "Show Message" in `statusInteractive`; the shield stays beside it. Show Message expands the bubble in place to the message (an anchored update) for as long as the conversation stays open; the shield remains. VoiceOver: "Alice, message from an unverified device, hidden", with Show Message as an action. The conversation row's preview and the notification read "Alice sent a message from an unverified device", never the text |
| Encrypted by another user's device (`otherUsersDevice(U)`, the spec's MUST for bridges, `end_to_end_encryption.md` 81 to 90) | the message shows normally with the red shield; never hidden. Only a session whose creator device its owner cross-signed reaches this row: the spec accepts such messages only "provided the session creator's device is cross-signed", and EI 1.20's payload validation gives every other session from another user's device `invalid(.senderMismatch)`, which is the Undecryptable row above and never shows the text, so this row never shows an untrusted bridge's text |

Popover sentences, one per `MessageAuthenticity` case that draws the shield
(`verified` and `crossSignedUnverifiedUser` draw nothing; `sharedByInviter` is
the [C11] shared-history line):

| Case | Sentence | Fix |
|------|----------|-----|
| `notCrossSigned` | "Alice hasn't verified the device that sent this message, so Fabric can't be sure Alice sent it." | none; Show Message |
| `identitylessDevice` | "This message came from an app that doesn't support verification, so Fabric can't confirm who sent it." | none |
| `unauthenticatedSource` | "The key to this message came from a backup or another device, so Fabric can't confirm who sent it." | none |
| `deletedDevice` | "The device that sent this message has been signed out, so Fabric can't check it anymore." | none |
| `otherUsersDevice(U)` | "This message was encrypted by U's device, not Alice's. A bridge may have sent it." | none |
| `senderIdentityChanged` | "Alice's identity changed after this message arrived." | Verify Alice… |

The row re-renders when trust changes (a verification, an identity change, a
better copy of the key), so a shield appears or goes without reopening the
conversation. Received messages always show; only the shield and the
collapse depend on trust, never on the server's version. Checks:
`bridgeSessionMessageShowsRedAuthenticityGlyph`;
`authenticityGlyphPopoverNamesTheCase`;
`unverifiedDeviceMessageIsCollapsedWithShowMessage`;
`showMessageRevealsAndKeepsTheShield`.

#### 3.8.4 Reactions

[C9]. ⌘T and the context-menu palette add; choosing a reaction that shows
selected takes it back (redacted once confirmed, cancelled while sending);
Tapback Details… and a click on a cluster show who reacted. Gating as C9
states: a joined account; for adding, the level of the type on the wire
(`m.reaction`, or `m.room.encrypted` in an encrypted room); for taking a
confirmed reaction back, the `m.room.redaction` event level (and v1.18 for a
guest), in every room; a reaction the user may not take back is left out of
the palette and picker while its badge stays; disabled while those facts are
not yet known; no advertised version gates adding.

Words. As in Messages, "Tapback" names the controls that add one: Tapback…
(⌘T), Tapback Details…, the picker and the Tapback custom action. Every
sentence about one person's choice on a message says "reaction": the
VoiceOver summary ("Alice reacted with heart"), Remove Heart Reaction, the
palette's section header, "This reaction couldn't be removed." and Tapback
Details' rows. New strings follow the same split.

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
  delete-on-this-Mac-only, so the menu has no Delete item; the Delete key on
  a selected own message is Undo Send…. Labels in title case.
- When each item is offered, and what it does. Every item names the fact that
  gates it (owner decision 15). Six general rules apply to every item:
  - Membership. Every item that sends something to the room (the palette,
    taking back a reaction, Reply…, Reply in Thread…, Edit, a vote in a poll
    [C24], Undo Send… and the Delete key, Remove…, Pin or Unpin, End Poll…,
    Report…) is offered
    only while the account's membership in the room is `join`
    (`RoomFacts.ownMembership`; `RoomCapabilities` has no membership input).
    Every other membership denies them, `leave` and `ban` alike. A held
    conversation [S4] keeps its transcript under [C14]'s bar for its
    membership: one the account left on this Mac ("You left"), one it was
    removed from (a kick, membership `leave` sent by a moderator, or a
    guest's removal when guest access changed) and one it was banned from
    (membership `ban`, "You're banned from this conversation"). The owner's
    2026-10-22 decision keeps removed and banned conversations in the list as
    held conversations with Forget Conversation… (a conversation left on
    another device leaves the list), so these menus are common. Their
    messages offer only the items that send nothing to the room (Tapback
    Details…, Copy, Copy Link, Forward…, Share…, Poll Details, View Source).
    A level the account still holds in the room's power levels after it left
    or was removed or banned does not count.
  - Power. "Allowed" reads the room's `RoomCapabilities` (DC 9.7, with the
    room version's power rules, so a room-version-12 creator counts above
    every level). An item whose answer is denied is absent.
  - Upgraded room. A room whose state holds an `m.room.tombstone` with a
    `replacement_room` continues in the new room, and [C14] replaces its
    field with the "Room upgraded" row whatever the account's power. Power
    cannot decide here: `room_upgrades.md` asks the server only to raise
    `events_default` and `invite` in the old room to the greater of 50 and
    `users_default` + 1, so moderators and admins, the person who upgraded
    the room among them, keep the send level, and a server that skips the
    change leaves everyone's. Fabric's decision (CR-W14-20): in an upgraded
    room the items that add to the conversation are absent for every power
    level. These are adding a reaction (the palette's rows hold only the
    user's own reactions to take back, as when adding is denied, and the
    picker and ⌘T are absent), Reply…, Reply in Thread…, Edit, and voting in
    a poll [C24]. The two-finger swipe, ⌘R, ⇧⌘R, ⌘E, Up in an empty composer
    and the matching VoiceOver actions go with them. So "exactly when [C14]
    shows the field" holds in an upgraded room too, and no item opens
    [C27]'s "Reply" composer over a field the bar has replaced. The items
    that tidy or moderate what the old room already holds keep their own
    gates there: taking back a reaction, Undo Send… and the Delete key,
    Remove…, Pin or Unpin, Report…, and End Poll…, so a poll's creator can
    still close a poll the upgrade froze and, for an undisclosed poll, show
    its results. The tombstone is read from the room state Fabric holds,
    which is the fact [C14]'s row and Go to New Room read: with none held
    the room is not upgraded, and a tombstone that arrives later withdraws
    the items from the next menu, as a power change does.
  - The type on the wire. A level is read for the event type the server
    receives. In an encrypted room (`RoomFactsSource.encryption` is
    `encrypted`, DC 9.4) Fabric encrypts every message, reaction, edit and
    poll event it sends (EI 1.17), so the server checks only
    `m.room.encrypted`: there the palette, Reply…, Reply in Thread…, Edit,
    voting in a poll and End Poll… follow the `m.room.encrypted` level (from
    `events`, or else `events_default`), and the room's levels for
    `m.room.message`, `m.reaction`, `m.poll.response` and `m.poll.end` have
    no effect, because the server never sees those types. Two kinds of item keep their own type in every room,
    because Fabric never encrypts them: redactions, so Undo Send…, the
    Delete key, Remove… and taking back a reaction read the
    `m.room.redaction` level; and Pin or Unpin, which sends the
    `m.room.pinned_events` state event. A redaction leaves by one of two
    paths, and neither passes through the room-event encryption step, because
    `sync.redact` is its own command kind, not a `sync.sendRoomEvent`. A full
    account sends `PUT /rooms/{roomId}/redact/{eventId}/{txnId}` with the
    `reason` in the body. A guest, which may not call `/redact`, sends `PUT
    /rooms/{roomId}/send/m.room.redaction/{txnId}` on a server that
    advertises v1.18 or later (DC's guest table, EI S13; `room_send.yaml`:
    since v1.18 servers accept it for every room version and move `redacts`
    to the top level in versions before 11), whose content holds `redacts`
    and, when given, `reason`. In an encrypted room both reach the server as
    plaintext `m.room.redaction`. [C14] applies
    the same rule to the composer (W14.7, CR-W14-22), so the menu and the
    field always agree. While the room's encryption is `unknown`, an item
    whose plaintext type and `m.room.encrypted` give the same answer follows
    that answer; one whose answers differ is not yet known (next rule).
  - Facts not yet known. While `RoomCapabilities` is unknown (the room's
    power levels have not arrived), or the room's encryption is unknown and
    an item's two answers differ, a temporary state, the items that act on
    the room at once (the palette, taking back a reaction, voting in a poll,
    Undo Send… and the Delete key, Remove…, Pin or Unpin, End Poll…) are
    drawn disabled; the
    menu reads the facts each time it opens, so the next menu after they
    arrive offers each item or leaves it out. The items that open the
    composer (Reply…, Reply in Thread…, Edit) follow the composer instead,
    which DC 9.7 keeps live while the answer is unknown ([C14] replaces the
    field only once sending is denied): what is typed queues, the send step
    fetches the encryption state first (DC 9.4), the server decides, and a
    refusal shows as Not Delivered with the text kept [S12]. An action taken
    at once has no text to keep, and offering it would only end in a refusal
    alert, so the two differ.
  - Access. Guest accounts follow `AccountCapabilities` (ES 1.4.7): the menu
    leaves out what needs a full account or a newer server.
- Each item's own gate, applied after the general rules:
  - Reply… and Reply in Thread… are offered when the account may send the
    composer's type (`m.room.message`, or `m.room.encrypted` in an encrypted
    room; `RoomCapabilities.send`, from `events` or else `events_default`)
    and the room is not upgraded (no `m.room.tombstone` with a
    `replacement_room`, the general rule above), that is, exactly when [C14]
    shows the field. Edit (own messages) follows the same rule, because an
    edit is a message that replaces the original (`event_replacements.md`)
    and is encrypted like one. The two-finger swipe, ⌘R, ⇧⌘R, ⌘E, Up in an
    empty composer and the VoiceOver actions follow the same rule. Where
    sending is denied (an announcement room with `events_default` 50 for a
    member at 0), the composer shows [C14]'s no-permission caption instead
    of the field and none of these items appear, as the palette does not, so
    the menu never leads into a composer that cannot send. The same holds in
    an upgraded room for every power level: when Alice, at 100, upgrades a
    room, its bar reads "This conversation continues in a new room" with Go
    to New Room, and her menus, swipe and keys offer no Reply…, Reply in
    Thread… or Edit, though her level still reaches the send level. All three need the message's event ID: while it has
    none they are disabled, as Copy Link is.
  - Reply in Thread… also needs a message that can be a thread root
    (`threading.md`: "It is not possible to create a thread from an event
    which itself is the child of an event relationship (i.e., one with an
    `m.relates_to` property with a `rel_type` property)"). The same module's
    server rule is wider: "Servers SHOULD reject client requests which
    attempt to start a thread off an event with an `m.relates_to` property",
    with HTTP 400 `M_UNKNOWN`. A rich reply carries `m.relates_to` (its
    `m.in_reply_to`), so a server that applies the rule as written refuses a
    thread started from it. Fabric follows the wider rule: Reply in Thread…
    is absent on any message whose content carries `m.relates_to` (a rich
    reply, a thread reply, an `m.reference`), so the item never leads to a
    refusal. Reply… still answers such a message. Inside the thread overlay [C27] every message belongs to
    the thread, so Reply in Thread… is absent there and ⇧⌘R is disabled;
    Reply… on a message in the overlay answers within the same thread (an
    `m.thread` relation to the root, `m.in_reply_to` naming the message and
    `is_falling_back` false, `threading.md` "Replies within threads"). On a
    root whose thread already exists, Reply in Thread… opens that thread.
  - No advertised version gates Reply…, Reply in Thread…, Edit or the
    palette. Threads and edits entered the spec in v1.4 (`threading.md`,
    `event_replacements.md`), annotations in v1.7, and replies to any event
    kind in v1.3, but each is an ordinary room event whose relation sits in
    its content, which servers of every version store and relay. DC builds
    threads, edits and reaction groups from the events it holds and treats
    bundled aggregations as hints (DC 8.3 to 8.5, 8.9), so a server's
    version changes only what the server adds (bundles, its own
    duplicate-annotation check), never whether the event is accepted or
    shown.
  - Tapback Details… and Poll Details show what Fabric received; Copy puts
    the message's text or file on the pasteboard; Share… opens the system
    share sheet; View Source follows the developer setting. None of them
    sends anything, and no server or room fact gates them.
  - Forward… sends nothing to this room. It opens the conversation chooser,
    which lists only conversations where the account is joined and may send
    the forwarded event's type on the wire there (each destination's
    `RoomCapabilities.send`: `m.room.encrypted` in an encrypted destination,
    the message's own type otherwise; a destination whose encryption is
    unknown is listed unless both answers deny, since the forward goes
    through the send queue like any message and a refusal shows as Not
    Delivered there [S12]). Forward… is absent when no conversation
    qualifies, for example for a guest joined to one room that denies it
    that type; the check stops at the first destination that qualifies,
    reading each room's memoised `RoomCapabilities`.
  - Copy Link copies the event's permalink from the shared permalink builder
    (FabricPresentation, W12.1's repair), never a string assembled in the
    view: `https://matrix.to/#/` and the percent-encoded room ID and event
    ID, then up to three `via` servers chosen by `appendices.md` "Routing"
    (the server of the highest user at power 50 or more, creators first in
    room version 12, then by joined population; never a server the room's ACL denies, never an IP literal)
    from `PermalinkServers`. The room ID is used even when the room has an
    address, because addresses move. No server fact gates it. While the
    message is on its way and has no event ID yet (`OutgoingPhase` `queued`,
    `sending`, `waiting` or `uploading`), it is disabled. A message that
    failed or was blocked (`failed`, `blocked`) has no event ID until Try
    Again succeeds; its menu is the Not Delivered menu of [S12] (Try Again,
    Delete Message, Copy), so the items that need an event ID are absent.
  - Pin or Unpin reads "Unpin" when the event is in the room's
    `m.room.pinned_events` list and "Pin" otherwise. It is offered when the
    account may send that state event (`RoomCapabilities.sendState` for
    `m.room.pinned_events`: the `events` entry, or else `state_default`, 50
    when the key is absent), in encrypted rooms too, guests included, since
    guests may send state events from v1.2 and Fabric offers guest accounts
    only on v1.2 or later (ES 1.4.7). It is absent where the event cannot
    be pinned: state events, system lines [C11] and removed messages have no
    message menu. It is disabled and absent as Copy Link is. It applies at
    once with no alert, through the pinned-events edit of DC 13.2 and 13.3,
    which fetches the latest list, keeps its order and the entries Fabric
    does not know, and verifies the result, so a pin another member made
    after the menu opened survives instead of being overwritten. Details >
    Pinned Messages [S13] shows the result.
  - Undo Send… (own messages) is offered when the account may redact its
    own events: its power is at least the `m.room.redaction` event level,
    from `events` or else `events_default` (`redaction.yaml`;
    `RoomCapabilities.redact(own)`), in every room. A guest is offered it
    only on a server that advertises v1.18 or later (EI S13). The Delete key
    on a selected own message follows the same rule and does nothing (the
    system beep) where Undo Send… is absent.
  - Remove… (other people's messages) is offered when the account may
    redact other users' events: its power is at least both the
    `m.room.redaction` event level and the room's `redact` level (50 when
    the key is absent; `redaction.yaml` asks for both;
    `RoomCapabilities.redact(others)`). So with `events["m.room.redaction"]`
    at 100 and `redact` at 50, an account at 50 has no Remove…, while with
    the event level at 0 and `redact` at 100 the same account has Undo Send…
    and no Remove…. The target's power does not matter: a moderator may
    remove a creator's message. It is never offered on the account's own
    messages, which use Undo Send…. Guests as Undo Send…. It opens the alert
    "Remove this message for everyone?" with the informative text "Everyone
    in this conversation will see that you removed it.", an `NSTextField`
    accessory with the placeholder "Reason (Optional)" (its text, trimmed,
    is sent as the redaction's `reason`; empty sends none), and Cancel and a
    destructive "Remove" [S30]. The result is the [C11] removal line ("Bob
    removed a message").
  - Report… (other people's messages) opens the Report Message sheet [S30],
    whose contents W14.10 owns, with the event as its target
    (`ReportTarget.event`), and submits `POST
    /rooms/{roomId}/report/{eventId}` with the reason through the production
    `ServerReporter`. It is offered only in a conversation the account has
    joined (since v1.8 servers refuse event reports from anyone else,
    `report_content.md`), never on the account's own messages or on a
    message without an event ID, and never to a guest (reports need a full
    account, ES 1.4.7). No power level gates it.
  - End Poll… is offered on a poll the account started, while it is open
    (the poll's creator ends it, [C24], DC 8.10), when the account may send
    the poll's end on the wire (`m.poll.end`, or `m.room.encrypted` in an
    encrypted room; `RoomCapabilities.send`).
  - Voting in a poll [C24] (a click on an option, a click that takes the
    vote back, and the per-option VoiceOver vote actions) is offered on a
    poll that is open, while the account's membership is `join`, in a room
    that is not upgraded, when the account's power reaches the level of the
    response's type on the wire: `m.poll.response`, or `m.room.encrypted` in
    an encrypted room, from `events` or else `events_default`
    (`RoomCapabilities.send`). It is not a menu item, but it sends to the
    room at once, so the general rules apply to it as to the palette: while
    the facts are not yet known the capsules are drawn as disabled buttons
    with no vote actions. Once the poll has ended, voting stops. Where
    voting is denied (a held conversation the account was removed or banned
    from, an announcement room with `events_default` 50 for a member at 0,
    an upgraded room, an ended poll), the capsules stay as display: widths,
    fills, counts and voters as [C24] gives them (owner decision 15: what
    Fabric receives is always shown), but they are not buttons, show no
    empty `circle` affordance and carry no vote actions, and Poll Details
    stays.
- A redaction on its way. While an unsend or a removal is queued or sending
  (offline, or behind a slow server), the message shows it through [S12]'s
  row for a redaction on its way, which W14.5 draws in its rows. Both
  packages read one headless fact, the item's pending redaction (4.4's
  request: each timeline item whose event a `RedactCommand` still queued or
  sending targets carries it, as `queued` or `sending` and as an unsend or a
  removal, kept in step with the outgoing queue and cleared in the frame the
  redaction lands or is cancelled). It is not an `OutgoingPhase` of the
  message, which was sent long ago, so neither package derives it from the
  phase. After 2 s
  the bubble takes `bubblePending`; on the newest own message the status
  line [C8] already reserves reads "Unsending…"; no other message gains a
  line, so no row changes height. The message's VoiceOver label carries the
  state ("unsending" or "being removed"). Never red. While its redaction is
  queued, a pending operation and so a temporary state, that message's Undo
  Send… and Remove… are drawn disabled, the Delete key does nothing, and
  their VoiceOver actions are withheld, so no second redaction can be
  queued. The confirmed redaction gives the [C11] line.
- A refused redaction. When the server refuses it (for example
  `M_FORBIDDEN` after the power levels changed), the refused redaction is
  cancelled as the refusal arrives, so it never holds the conversation's
  later sends. The pending look ends, the message keeps its bubble and its
  items, and the alert "This message couldn't be removed." (a removal) or
  "This message couldn't be unsent." (an Undo Send… or the Delete key) gives
  the reason sentence of the [S12] rejection table and one OK button, which
  only dismisses it.
- An own message that has not gone keeps Copy and Share…, which use the
  text and files on this Mac (the red icon's menu offers Copy too), and has
  Delete Message in place of Undo Send…, which has nothing to unsend. Copy
  Link, Forward… and Pin need the event ID the server has not given it, and
  W14.6's rule for them (Copy Link) holds, split by whether the row can
  still be sent:
  - Rows that will send by themselves (`queued`, `sending`, `uploading`, the
    `waiting` rows, the suspended wait included): those items are shown and
    disabled, a temporary state that ends when the server accepts the
    message.
  - `blocked` and `failed` rows: those items are absent. The row's group 5
    holds the fixes [S12] lists for it (Try Again, Send as File, Review
    Devices…, Send Anyway, Learn More, Contact Administrator…, Contact
    Server Support…, each only where [S12] lists it), then Delete Message.
    A row whose Try Again succeeds gets the ordinary menu with its event ID;
    a row with no Try Again (`blocked(.contentTooLarge)`,
    `blocked(.fileTooLarge)`, `failed(.encryptionUnsupported)`,
    `failed(.notJoined)`, `failed(.targetGone)`) never gets an event ID, so
    nothing there waits to be enabled.
  W14.5 exposes each row's fix list and this split from the outgoing phase;
  W14.6 builds the menu from it (CR-W14-26's request to W14.6).
- Two-finger swipe right on a bubble starts Reply….
- Selection: click selects a message (`bubbleSelected`); Space opens selected
  media in Quick Look; the Delete key on a selected own message is Undo
  Send…, under its gate.
- Keyboard: ⌘R Reply…, ⇧⌘R Reply in Thread…, ⌘T Tapback, ⌘E Edit Last Message
  [D16], Up in an empty composer edits too (ES), ⌘↓ latest, ⇧PageUp first
  unread. ⌘R, ⇧⌘R, ⌘T and ⌘E are the keys of the Conversation menu's
  Reply…, Reply in Thread…, Tapback… and Edit Last Message. The first three
  act on the selected message, or the last one when none is selected; Edit
  Last Message acts on the account's last own message (D16). They follow 3.29's rule for items
  gated by room facts (owner decision 15; their rows are in 3.29's W14.6
  table). Each is hidden (`isHidden`) while the shown conversation's facts
  deny it: membership not `join` (a held conversation), or the account's
  power below the level of the type on the wire (the composer's type for
  Reply…, Reply in Thread… and Edit Last Message, the reaction's for
  Tapback…), so in an announcement room a member at 0 sees none of them,
  and the key of a hidden item beeps (3.29). Each is disabled only in a
  temporary state or while no message applies: no joined conversation
  shown; for Tapback…, the facts that decide adding not yet known (the
  other three follow the composer, which stays live meanwhile); no message
  it applies to (an empty transcript, Edit Last Message with no own message
  that can be edited, Reply in Thread… when its target carries
  `m.relates_to` or inside the thread overlay); or a target message with no
  event ID yet.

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
| Opening a linked message, a search result or a date | [S8.6]: the rows stay until the focused window is placed |
| Linked message cannot be shown | [S8.6]: the rows stay, under an alert that says why |
| Editing | [C26] |
| Increase Contrast | HC bubble stops and edges, HC reply lines |
| Text at 20 and 26 pt | everything in section 2.3 marked × s scales; the maximum width rule holds; avatars stay 28 |

VoiceOver: one element per message, role group, label in ES order: sender
("You" for own), the reply context of a rich reply ("replying to Alice: " and
the original's first line, or the quote's state words, never hidden text,
[C10]), time, body, "edited", reactions summary,
thread summary, state ("Not Delivered", "Read by 3 people"); links are child
elements; custom actions Reply, Tapback, Tapback Details (when there are
reactions), Remove Heart Reaction (one per reaction the user may take back,
[C9]), Reply in Thread, Show Original (replies), Edit and Undo Send (own),
Remove (moderators, on other people's messages), Copy, Copy Link, Forward,
Pin or Unpin, Share, Report (other people's messages), End Poll (the poll's
creator, under End Poll…'s gate), Poll Details (polls), the per-option vote
actions of [C24], View Source; every action is present exactly when its
menu item is offered, under the same gating (an item drawn disabled has no
action until it is enabled); rotors Messages, Unread
Messages, Mentions, Links, Days. New incoming messages announced per ES 1.8.9
(at most once per 5 s).

Motion: send (`bubbleSpring` rise from the composer while the field clears),
receive (`bubbleSpring` scale from 0.9 and fade), status crossfade (`quick`),
reaction pop (`tapbackSpring`), and nothing at all for history loading
(anchored updates, ES C93).

Checks: bubble geometry in the corpus renders against section 2.12 (M24 to
M35); `sentBubbleFillFollowsScrollPosition`; `messageMenuFollowsMessagesOrder`
(groups and order of the list above, no Messages-only items); the gating of
every group (`replyAndEditAbsentBelowTheSendLevel`,
`sendingItemsAbsentOutsideJoinedRooms`,
`actionItemsDisabledWhileLevelsAreUnknown`,
`menuBarMessageItemsFollowTheirFacts`,
`removeOfferedOnlyAtTheRedactLevel`,
`undoSendWithheldBelowRedactionEventLevel`,
`guestRedactionFollowsTheAdvertisedVersion`,
`removeSendsTheReasonThroughTheProductionComposition`,
`pendingRemovalShowsItsStateAndOffersNoSecondRedaction`,
`refusedRemovalShowsTheReasonAndFreesTheConversation`,
`reportMessageReachesReportEventThroughTheProductionReporter`,
`reportAbsentOnOwnMessagesForGuestsAndOutsideJoinedRooms`,
`forwardListsOnlyDestinationsThatMaySend`,
`copyLinkCarriesViaServers`, `pinAndUnpinWriteThePinnedEvents`,
`pinAbsentBelowThePinnedEventsLevel`, `copyLinkAndPinWaitForTheEventId`,
`replyInThreadAbsentOnRelatedEventsAndInsideThreads`,
`threadsEditsAndReactionsNeedNoAdvertisedVersion`,
`pollVotingFollowsMembershipAndTheResponseLevel`,
in section 4.3's W14.6 row, each with an encrypted room where the type on
the wire matters, and the first and fourth with an upgraded room); ES-B2, ES-B3,
ES-B4, ES-B6, ES-B8, ES-B11, ES-B13, ES-B14 within budget; anchored updates
(C93) and focus survival (R1-P16) tests unchanged; accessibility audit with
the new labels; Reduce Motion animation-key test.

#### 3.8.6 Opening a message: links, results and Jump to Date

A permalink (`matrix.to` or `matrix:` with an event), a search result, a
notification, Go to Earlier Room [C11] and Jump to Date all open the
transcript on a focused window around one event (DC 7.5,
`TimelineModel.focus(on:)`, `GET /rooms/{roomId}/context/{eventId}`). A reply
quote is not one of them: clicking it opens the reply overlay [C27] (W14.6,
[C10]). One exception to the failure rule below: when the user is not in
the old room, Join Earlier Room's join fails inline under the [C11] line
(unreachable servers, a 403), as [C11] says; only the focus that follows a
join that worked, or Go to Earlier Room in an old room the user is in,
follows this section's alert, over the old room's live end.

- While it resolves, the transcript keeps its rows (3.0 loading rule: nothing
  for 150 ms, then skeleton bubbles). When the event is placed, the transcript
  scrolls so the message sits in the middle of the visible rows and its
  bubble flashes `searchFlash` for 1 s, as a search result does [S6]. A date
  jump flashes the date line instead (below).
- A link to an edit (`event_replacements.md` Permalinks): the link names the
  `m.replace` event. Fabric resolves it to the original it replaces and
  focuses that, which shows its newest version with "Edited" [C26]. The flash
  lands on the original's bubble.
- When the focused window cannot place its event (`TimelineModel`'s focus
  state), the transcript stays as it was: the rows that were showing when the
  link was followed, or the conversation's live end when the link came from
  outside it (a notification, another conversation, sidebar search). Over it
  a window-modal alert (3.30) gives the reason, as Mail explains a message it
  cannot find without clearing the mailbox. The alert takes key focus, so
  Return presses its default button and Escape presses Cancel; focus goes
  back to the composer when it closes. VoiceOver reads the alert as any
  alert. Nothing here is red (principle 5): no message failed to send.

| Focus state (`FocusResult`) | Title | Informative text | Buttons |
|-----------------------------|-------|------------------|---------|
| `notFound` (404) | "Message Not Found" | "It may have been removed, or it isn't in this conversation." | OK |
| `forbidden` (403, history visibility) | "Message Not Available" | "It's from a part of this conversation's history you can't see." | OK |
| `unavailable(FailureClass)` | "Couldn't Load Message" | the [S21] sentence for the failure ("example.org isn't responding.", "You're offline.") | Cancel, Try Again (default) |
| `storeFailed` | "Couldn't Load Message" | "Fabric couldn't read this conversation on this Mac." | Cancel, Try Again (default) |

Try Again calls `TimelineModel.retryFocus()`; the transcript stays as it was
while it resolves, and the alert returns if it fails again. OK and Cancel
only dismiss the alert.

Jump to Date (`room_event_by_timestamp.yaml`, DC 9.9). Messages has no such
action; the matching Apple app is Calendar, whose Go to Date… is ⇧⌘T (owner
decision 1), so the item takes that key. The sheet itself is Fabric's own,
built from the 3.30 sheet rules and AppKit's graphical date picker; no
Calendar capture backs its layout or wording, so it claims no match with
Calendar's sheet.

- Where: Conversation > Jump to Date… ⇧⌘T [S29]. It opens a window-modal sheet on the main window
  (3.30 sheet rules) titled "Jump to Date": an `NSDatePicker` with
  `datePickerStyle = .clockAndCalendar` and `datePickerElements =
  .yearMonthDay` (date only), `maxDate` today and `minDate` the room's
  creation day when it is known; Cancel leading and Jump trailing as the
  default button. Return jumps, Escape cancels.
- Jump calls `TimelineModel.focus(at: start of the chosen local day,
  direction: .forward)`, which sends the stable `GET
  /_matrix/client/v1/rooms/{roomId}/timestamp_to_event` (FabricAPI
  `GetEventByTimestamp`). The server returns the first event at or after
  that moment, not the closest one. While it resolves the sheet stays, Jump
  is disabled and a small spinning `NSProgressIndicator` sits beside it.
  Days in these sentences are written as weekday, month and day, with the
  year when it is not the current one ("Sunday, March 1"; `Date.FormatStyle`
  with the autoupdating locale, as C7 formats days).
  - Found on that day: the sheet closes, the transcript opens on the focused
    window with the day's first shown message under its date line [C7], and
    that date line, not a bubble, flashes `searchFlash` once.
  - Found on a later day: the same, at the first message of that day; its
    date line shows the real day and is what flashes, so the day the user
    sees is the day they got. Nothing is added to the transcript. VoiceOver
    announces once "No messages on Sunday, March 1. The next ones are from
    Tuesday, March 3."
  - No message on or after the day (404 `M_NOT_FOUND`): the sheet stays open
    with the line "There are no messages on or after Tuesday, March 3." in
    `emptyBody` type under the picker.
  - A failure: the [S21] sentence under the picker; Jump tries again.
  - The event the server names is one the transcript does not draw (a hidden
    state event): the window centres on the next drawn item after it.
- Afterwards Jump to Latest ⌘↓ and the floating capsule return to the live
  end, as after any focus.
- Gating (owner decision 15): the item is shown only when the account's server
  advertises v1.6 or later in `GET /versions` (where `timestamp_to_event`
  becomes stable) and the account may use it
  (`AccountCapabilities.availability(of: .jumpToDate)` is `.offered`; a
  guest's is `needsFullAccount`, ES 1.4.7, so a guest never sees the item).
  `org.matrix.msc3030` in `unstable_features` does not count: Fabric sends
  only the stable path, which a server advertising the unstable feature alone
  may not serve. Otherwise the Conversation menu has no Jump to Date item at
  all: W14.3 hides it in the Conversation menu's `menuNeedsUpdate(_:)` from
  these facts, as it hides every item of 3.29's table of gated items, where
  this item has its row; W14.5 registers only the responder of
  `jumpToDate(_:)`. A hidden item takes no key, so ⇧⌘T then beeps and sends
  nothing (3.29's key rule). It is disabled only while no joined
  conversation is shown (none, a preview or an invite is selected) and
  while the account is offline; over
  a held conversation [S4] it is hidden, as every item of 3.29's table
  of gated items is. The facts are those of the window's account, so the
  item is hidden or shown whether or not a conversation is selected; its row
  in 3.29 says the same in the menu's terms.

Checks: `focusFailureShowsAnAlertAndKeepsTheRows` (from a fault proxy
answering 404, 403 and 502 to `/context`, and an injected store failure, a
link followed inside a conversation: the rows that showed before are still
there, the alert has the table's title, text and buttons, and no [C21] state
replaces the transcript; a link from a notification: the conversation shows
its live end under the alert; renders light and dark); `tryAgainRefocuses`;
`permalinkToEditHighlightsTheOriginal`;
`jumpToDateSheetRendersItsStates` (render, light and dark: the picker, the
resolving spinner, the no-message line and a failure);
`jumpToDateScrollsToThatDaysFirstMessage` (the date line flashes, no bubble
does); `jumpToDateWithNoLaterMessageSaysSo`;
`jumpToDateToAnEmptyDayLandsOnTheNextDay` (a day with no messages followed
by one with messages: the later day's date line is at the top and flashes,
the rows above and below it do not move after it lands, and the VoiceOver
announcement names both days in the same format);
`jumpToDateOfferedFromV16` (production window on tuwunel: the item is
present and enabled and sends `timestamp_to_event`; it is present and
disabled with no conversation selected and again while offline, and hidden
over a held conversation); `jumpToDateAbsentBelowV16`
(the fault proxy advertises only v1.5, with `unstable_features` stripped as
`spec-minimum` strips them: the Conversation menu has no Jump to Date item,
both with a conversation selected and with none, ⇧⌘T does nothing, and no
`timestamp_to_event` request leaves; the same with v1.5 and
`org.matrix.msc3030` advertised); `guestHasNoJumpToDateItem` (shared with
W14.11; a guest on tuwunel, which advertises v1.6 or later: no item with a
conversation selected or with none, ⇧⌘T beeps, no `timestamp_to_event`
request leaves and `guest_forbidden` stays zero). These pass once W14.3's
hiding (3.29's row) is in, which W14.5's Depends names; W14.3's
`mainMenuFollowsTheSpecTable` covers the same row. W14.15's
`everyMenuItemIsReachableAndEnabled` reaches Jump to Date… through the
production window on tuwunel, which advertises v1.6 or later.

### 3.9 Replies and threads

References: 09, 16, 17, 19b.

- Composing: [C27] (D10). Reply… shows the original alone over the dimmed,
  blurred transcript with the composer reading "Reply" [M 16]; sending makes
  an `m.in_reply_to` rich reply, closes the overlay and scrolls to the new
  reply. Reply in Thread… shows the thread [M 17]; sending makes an `m.thread`
  reply and the overlay stays open. It is offered only on a message that can
  be a thread root, and inside a thread Reply… answers within it [S8.5].
- In the transcript: rich replies of every content kind (text, photos,
  video, audio, files, stickers, locations, polls) show the connector and,
  when the original is not just above, the quote [C10], which follows the
  original's decryption, removal, unverified-device and blocked-sender states
  and never shows text the original's bubble hides; VoiceOver reads the reply context and
  offers Show Original. Thread roots show "N Replies"; thread
  replies stay out of the main transcript.
- Details > Threads lists the room's threads, most recently active first,
  each row: the root sender's 28 pt avatar, the first line of the root, "5
  replies · 2 hours ago", and an unread dot (`threads_list.yaml`).

States: loading (skeleton bubbles in the overlay); empty thread (root only);
offline (cached replies, the composer queues); root removed (the [C11] line
as the root). Keyboard, VoiceOver and motion: [C27].

Checks: open and close paths for each entry point; rich reply closes and
thread reply keeps the overlay; full-width layout; focus return; Reduce
Transparency render; `threadNotificationOpensTheOverlay`;
`replyInThreadAbsentOnRelatedEventsAndInsideThreads`.

### 3.10 Receipts and typing

References: 06, 09 (Delivered). Read and typing are not captured [R].

Receipts: [C8] status line under the newest own message only [D11]; the
readers popover [C22] lists each reader with avatar and time, then "Delivered
to the conversation, not yet read by 9 others". Other people's receipts are not
drawn; the newest message's accessibility label carries "read by 3 people".
Typing: [C12]. Sending receipts and typing follow Settings > General > "Send
read receipts" and the per-conversation switch in Details [D17].

The status line's "Read" and "Read by…" come from other people's receipts in
the account's receipt store, and in the thread overlay from the thread's
receipts [C8]; the typing bubble comes from the room's `m.typing` list [C12].
Both are received content and show on every server.

Checks: `receiptChangesDoNotRelayoutRows`; popover content; typing announce
limit; `statusLineShowsReadersFromOthersReceipts`;
`threadStatusUsesThreadReceipts`; `typingBubbleAppearsWhenAnotherUserTypes`.

### 3.11 Composer

References: 04, 09, 16, 17, 21, 22, 23a, 24a, 24c, 25, 27a, 29a, 30a, 49a.

[C13] and [C14]. Autocomplete for `@`, `#`, `:` and `/` keeps ES's popup
rules (never key, at most 50 results) and takes the look of the New Message
suggestions [M 02]: a menu-style panel (`NSVisualEffectView`, `material =
.menu`, system corner radius) with rows of 28 pt: a 20 pt avatar, the name and
the ID in secondary, the selected row on a rounded `controlAccentColor` fill
with white text. Image-pack emoji show their images in `:` results.

Emote results (`image_packs.md` "Emote picker suggestions"; CR-W14-22):

- `:` lists the images with emoticon usage that `ImagePackSuggestions.matching`
  finds in the packs available here. Each row shows the 20 pt image where
  the avatar goes, `:shortcode:`, and the pack's name in secondary.
- When two packs share a shortcode, both rows appear, told apart by the pack
  name (and the `shortcode/pack` text the suggestion carries), in the
  spec's source order: packs used in all conversations, then this
  conversation's, then its space's.
- A shortcode that breaks the spec's grammar (letters, digits, `-` and `_`,
  at most 100 bytes) is still listed and chosen like any other, in the
  normal text colour and never dimmed or hidden, showing its characters as
  the pack holds them, so the user can tell which image it is
  (`image_packs.md` "Shortcode grammar" asks that such shortcodes be shown
  so users can identify and correct them). The row has no marker. The `:`
  panel is for choosing: it never takes key status and closes as the user
  types, so a marker could carry no explanation and no way to act, and the
  shortcode's own text already lets the user identify the image. Correcting
  it is the pack editor's job: Room Settings > Stickers and Emoji [S18]
  (W14.10) flags the same shortcode with `exclamationmark.triangle` and its
  help text for anyone with the power to send `m.room.image_pack`, the people
  who can fix it. The two places share the fault's grammar check
  (`image_packs.md` "Shortcode grammar") and differ only in what each place
  is for.
- Nothing is resolved on its own: a fully typed `:cat_wave:` stays text and
  is sent as text. Only choosing a row (Return, Tab or a click) inserts the
  emote, as an emote attachment [C13] that is sent as
  `RichInline.customEmote`.
- In an encrypted conversation, while the panel lists pack images, it ends
  with a hairline and one static 11 pt secondary line with `lock.open`,
  "Custom emoji aren't encrypted, so your server can see them." It is not a
  button and has no disclosure: the panel never takes key status and closes as
  the user types, so nothing in it could be pressed. VoiceOver reads it after
  the last row. The sticker picker's footer [C13] carries the longer
  explanation.
- Gating: images with emoticon usage available to this conversation, from
  room state and account data; the v1.19 added-in tag of `image_packs.md` is
  not a gate, for the reason given with the sticker picker [C13].

Slash commands that need power (ES 1.8.6 rule 10; CR-W14-22): the `/`
suggestions list `/invite`, `/kick`, `/ban` and `/topic` only where
`RoomCapabilities` lets the user invite, kick, ban or send `m.room.topic` in
this room, and list them while the answer is unknown. `/unban` is listed
beside `/ban` only where the room lets the user unban someone (the user's
level reaches both `ban` and `kick`, Room Settings' Unban gate [S18];
CR-W14-19), and W14.3's `RoomSlashCommands` runs it. A typed `/invite`,
`/kick`, `/ban` or `/topic` that the room's rules refuse is not sent (the
W2.6 slash-command repair), and the notice line [C13] says why in one
sentence, one per command:

| Typed | Refused because | Notice line |
|-------|-----------------|-------------|
| `/invite` | the user's level is below `invite` | "You can't invite people to this conversation." |
| `/kick` | the user's level is below `kick` | "You can't remove people from this conversation." |
| `/kick` | the target's level is the same as the user's or higher | "Alice Chen's role is the same as yours or higher, so you can't remove them." |
| `/ban` | the user's level is below `ban` | "You can't ban people from this conversation." |
| `/ban` | the target's level is the same as the user's or higher | "Alice Chen's role is the same as yours or higher, so you can't ban them." |
| `/topic` | the user can't send `m.room.topic` | "You can't change the topic of this conversation." |

The typed text stays in the field, so the user can change or delete it.
This is ES 1.8.6 rule 10's handling of a command Fabric can tell is invalid
before sending it (a missing or invalid argument stays with a notice). Rule
10's sheet still covers a command that was carried out and then failed,
which includes every refusal while the room's power levels are unknown: by
then the composer is already empty.

States:

| State | Shows |
|-------|-------|
| Normal, encrypted | placeholder "Message" |
| Unencrypted | placeholder "Unencrypted Message" |
| Reply overlay | placeholder "Reply" [M 17] |
| Editing a message | the composer stays visible and disabled; the edit field is in the transcript [C26] |
| Draft attachments | previews inside the grown field [M 25, 27a] |
| One draft attachment, server v1.10 or later | the text is its caption; placeholder "Add a Caption" while there is no text [C13] |
| Draft link preview | the card with a remove button inside the field [M 30a] |
| Poll editor | [C24] |
| Sticker picker open in an encrypted conversation | the footer "Stickers aren't encrypted, so your server can see them." [C13] |
| `:` results with pack images in an encrypted conversation | the footer "Custom emoji aren't encrypted, so your server can see them." |
| Finding the location | a small progress indicator in the plus circle; Location disabled [C13] |
| Location not allowed, or no fix | notice line with the sentence of [C13] |
| Slash command refused by the room's rules | notice line with that command's sentence, text kept |
| `:` result whose shortcode breaks the grammar | listed and chosen like any other row, in the text colour, with no marker |
| Submission failed before leaving (disk full) | notice line above the capsule, text restored (ES rule 9) |
| No permission, invite, preview, knock states, upgraded, left, removed, banned, paused by trust policy | [C14] |
| Offline | normal; messages queue |

Keyboard: Return sends, ⌥Return and ⇧Return insert a line break, Escape
cancels the reply overlay, Up in an empty field edits the last own message in
place, ⌘B ⌘I ⌘U ⇧⌘X format, ⌘K Add Link [D15], ⌃⌘Space emoji. VoiceOver:
the field is labelled with the placeholder text ("Message, text field"); plus
is "Add", emoji is "Emoji". Motion: growth animates height with `quick`.

Checks: ES 1.8.6 rule tests unchanged; ES-B5, ES-B6; heights per line count
and per draft count; `addMenuHasExactlyFabricItems` (Photos…, Stickers,
Files…, Location, Poll; nothing else); render of every state. CR-W14-22
adds, through the production window over tuwunel:
`emoteAutocompleteListsBothPacksOnSharedShortcode`,
`typedShortcodeIsNeverAutoResolved`, `chosenEmoteIsSentAsDataMxEmoticonImg`,
`customEmoteSurvivesEditRoundTrip`, `packMediaWarningShowsOnlyInEncryptedRooms`,
`malformedShortcodeIsListedAndChosen` (a pack image whose shortcode holds a
space is listed in the text colour with its space shown and no marker, and
choosing it inserts the emote; the editor's triangle for the same pack is
W14.10's `imagePackEditorRejectsInvalidShortcodes`),
`slashCommandRefusalsShowNoticeAndKeepText` (each row of the table above,
nothing sent), `slashModerationSuggestionsFollowPower`, and the caption,
sticker, location and gating checks of W14.7's row.

### 3.12 Sending states and Not Delivered

References: 06 (Delivered). The failure states are not captured [R]; the
owner is asked for them (section 5.7).

| `OutgoingPhase` | Bubble | Status line | Other |
|-----------------|--------|-------------|-------|
| `queued`, `sending` | normal for 2 s, then `bubblePending` | after 2 s "Sending…" | |
| `waiting(Prerequisite)` | `bubblePending` after 2 s | "Waiting for network", "Joining…", "Waiting for encryption keys", "Waiting for the keychain" | never red |
| `waiting` while the account is suspended (the server answered the send `403 M_USER_SUSPENDED`, `_index.md` account suspension, v1.13; BB 5.1 parks the intent `accountRestricted`, W0.4 repair) | `bubblePending` after 2 s | "Waiting · Account Suspended" in secondary, never red, because it sends by itself when the suspension lifts, like every other wait | the status line stays plain text, as on the other waiting rows; its tooltip and the message's accessibility label carry this row's own sentence (W14.5's string, not one of W14.13's [S20] texts) "Your account is suspended. This message will be sent when example.org lifts the suspension."; no Try Again, because the send retries by itself: BB 5.1 parks the intent (`accountRestricted`, `needsUser`: park, visible state), the W0.4 repair's rate-limited retry of a parked `accountRestricted` intent resends it, and when a retry succeeds W12.1's repair clears the suspension by CR-W14-25's clearing rule (W14.13, [S20] Suspended account: a later success of a refused kind clears it, a `/sync` does not); Delete Message and Copy are in the message's context menu [S8.5] and its VoiceOver custom actions, reached as on any message; the row preview [C4] uses the same caption |
| `uploading(done, total)` | normal | "Sending…" | 3 pt progress bar inside the media |
| `sent` | normal | "Delivered" (accepted by your server) [M 06, 09] | |
| A redaction of this message on its way: Undo Send… or Remove… queued or sending (CR-W14-20; W14.5 draws it, W14.6 starts it, [S8.5]). Not an `OutgoingPhase`: both read the item's pending redaction (4.4's request), and W14.5's `pendingRedactionRendersItsRow` checks it | normal for 2 s, then `bubblePending`, on own and received messages | after 2 s "Unsending…", only on the newest own message, where [C8] reserves the line; no line on any other message, so no row changes height | never red; the accessibility label carries "unsending" or "being removed"; the pending look ends when the redaction lands (the [C11] line) or is refused (the bubble returns as it was, [S8.5]'s alert) |
| `blocked(.contentTooLarge / .fileTooLarge)` | normal | "Not Sent · Too Large" in `failure` | red icon; menu: Send as File (text), Delete Message, Copy |
| `blocked(.trustPolicy)` | normal | "Not Sent · Alice has a new device" | red icon; menu: Review Devices…, Send Anyway, Delete Message; composer bar [C14] |
| `failed(.rejected(code))` | normal | "Not Delivered" | red icon; menu header is the sentence from the RoomAdminCopy-style table; Try Again, Delete Message, Copy |
| `failed(.rejected(M_USER_LIMIT_EXCEEDED))` (v1.18, `_index.md` 151 to 176) | normal | "Not Delivered · Limit Reached" in `failure` | red icon; menu: disabled "You've reached a limit on your account at example.org.", a second disabled line "Your server says this limit can be raised." only when `can_upgrade` is true, Learn More (opens `info_uri` in the default browser; present only when `info_uri` is an `http` or `https` URL), Try Again, Delete Message, Copy |
| `failed(.rejected(M_RESOURCE_LIMIT_EXCEEDED))` (`_index.md` 120 to 130; the `adminContact` the W6.1 repair keeps) | normal | "Not Delivered" in `failure` | red icon; menu: disabled "example.org has reached a usage limit.", then the contact by W14.13's rule for its resource-limit card [S20], with the same labels: Contact Administrator… (opens `admin_contact` through `NSWorkspace.open` when it is a `mailto:` or `https:` URI); any other value as a second disabled line "Administrator: …" with no item; with no `admin_contact` and a support document that lists a contact or page, Contact Server Support… (opens [S30]'s sheet); then Try Again, Delete Message, Copy |
| `failed(.noAnswer)` (the room-send retry profile gave up after its bounded backoff, `instant_messaging.md` 141 to 147, W0.2 repair) | normal | "Not Delivered" in `failure` | red icon; menu: disabled "Your server didn't respond, so this message wasn't sent.", Try Again, Delete Message, Copy (D12: the give-up is definitive for the user) |
| `failed(.encryptionUnsupported)` | normal | "Not Sent · Encryption not supported" | no Try Again |
| `failed(.notJoined / .targetGone)` | normal | "Not Sent · You left this conversation" | |
| `failed(.attachmentUnreadable / .localFault)` | normal | "Not Delivered" | Try Again, Delete Message |

"Delete Message" here removes a message that never left (the local echo), so
it is not a local delete of a sent message. The menu behind the red icon is an
`NSMenu` whose first item is the full reason, disabled. A failure the user is
not looking at shows in the row preview [C4], in the `responseNotSent`
notification (PN) and in the Dock menu. Federation failures never produce Not
Delivered (MAP §12).

Messages queued behind a Not Delivered one keep "Sending…" or their waiting
reason until it is retried or deleted (C54), and a message waiting for the
network never turns Not Delivered. Try Again returns a row to "Sending…" and
then, once the server accepts it, "Delivered". Each fix is offered only where
its fact holds: Try Again for the phases above that list it, Learn More only
with an `http(s)` `info_uri`, Contact Administrator… only with a `mailto:` or
`https:` `admin_contact`, Contact Server Support… only when the account's
support document lists a contact or page; nothing in this table depends on
the server's advertised version, since each row starts from an answer the
server gave. The labels are W14.13's: Contact Administrator… always opens the
contact the server's error named, Contact Server Support… always opens the
support sheet, so the row's menu and the account's card [S20], seen
together, use one word for one destination.

A locked account has no row here. The server answers every request but
logout `401 Unauthorized` with `M_USER_LOCKED` and `soft_logout: true`
(`_index.md` 2625 to 2650); FabricNet classifies it as
`authentication(.accountRestricted(.locked))` before any token rule, so no
re-authentication starts, and BB 5.1 parks the send. The spec asks clients to
hide the normal interface while the lock applies, and W14.13's locked state
[S20] replaces the transcript and sidebar, so no transcript row can show the
lock. When the lock lifts the transcript returns and a parked message goes
on as "Sending…" and then "Delivered".

Checks: render of every row of this table from the corpus (fault proxy for
rejections, trust policy for blocked, a too-large file); red appears only on
blocked and failed (`ColourAudit`); `gaveUpSendShowsNotDeliveredWithTryAgain`
(a fault proxy answers 502 to `PUT /send` until the give-up: the row shows Not
Delivered, the icon menu offers Try Again, Delete Message and Copy, and Try
Again, with the proxy healed, reaches Delivered); `suspendedAccountSendWaitsWithoutRed`
(the fault proxy answers `PUT /send` with `403 M_USER_SUSPENDED`: the row
shows "Waiting · Account Suspended", its status line is not a control, its
tooltip and label carry the sentence, `ColourAudit` finds no red, the
context menu offers Delete Message and Copy and no Try Again; when the proxy
stops refusing, the parked intent's rate-limited retry (W0.4 repair) sends it
and the row reaches Delivered without a click; while it waits, the context
menu shows Copy Link, Forward… and Pin disabled);
`lockedAccountSendResumesAfterUnlock` (the proxy answers every request but
logout with `401 M_USER_LOCKED` and `soft_logout: true` while a send is
queued: no re-authentication sheet, no transcript row is visible under
W14.13's locked state, and after the lock lifts the same transaction ID is
sent once and the row reads Delivered); `userLimitFailureOffersLearnMore` (a
rejection carrying `info_uri` and `can_upgrade: true` shows both lines and
Learn More, which hands `NSWorkspace` the URL; one with a `ftp:` `info_uri` and
no `can_upgrade` shows neither); `resourceLimitedSendOffersContactAdministrator`
(403 `M_RESOURCE_LIMIT_EXCEEDED` with a `mailto:` contact offers Contact
Administrator…; with a plain-text contact the menu shows "Administrator: …"
and no item; with no contact and a support document listing an admin, the
menu offers Contact Server Support…; with neither, no contact item).

### 3.13 Details panel

References: 33, 34a, 34b, 50b.

[C17]. Info tab per kind, top to bottom:

| Kind | Info tab |
|------|----------|
| Group | member grid (up to eight members, recent speakers and admins first, then Add, which shows only when the user's power reaches the room's `invite` level; a 12-member room shows eight and Show All) [M 50b]; box: Show All 24 People (disclosure, only when the grid cannot show everyone: past eight members, or when the room holds invited people, pending third-party invitations or requests to join, which the count includes; with requests the row adds "3 Asked to Join" in secondary so the grid leads to them, CR-W14-19); box: Hide Alerts (switch), Notify for Every Message (switch, only where the room's default is mentions-only, `push.md`), Send Read Receipts (switch, the per-room override), the three switches absent for a guest (ES 1.4.7); box: Encryption (`lock.fill` "Encrypted" with a disclosure to the encryption pane and, where history is shared, the subtitle "Earlier messages may be shared with new members"; or `lock.open` "Not Encrypted" as a static value row with no disclosure and no value), Threads (count, unread dot, disclosure), Pinned Messages (count of displayable pins, disclosure; when it shows is below); box: Show Joins and Leaves (switch); box: Change Name and Photo… (only when the user may send `m.room.name` or `m.room.avatar`), Room Settings… (only when the user's power lets them change something there, below); box: Report Conversation… (from v1.13, absent for a guest, below); box: Leave this Conversation (red; Forget Conversation… in a conversation the user is no longer in, below) |
| Person (a one-to-one conversation's own Details) | header with the user ID, presence, status message and seal; box: Local Time (static value, only when the person shares a time zone, below); box: Hide Alerts, Notify for Every Message (only where the room's default is mentions-only, which the default one-to-one rules never make it, below), Send Read Receipts, the three switches absent for a guest; box: Verify Alice… (or "Verified" with the seal), Shared Conversations (`mutual_rooms.md`, count, disclosure; absent for a guest); box: Encryption (as in Group), Pinned Messages (as in Group); box: Block Alice… or Unblock Alice (`ignore_users.md`; absent for the account's own user and for a guest), Report… (from v1.14, absent for a guest, below); box: Server Administration (disclosure, only when the account's server advertises v1.18 or later and its `m.account_moderation` allows lock or suspend, for a person of that server other than the user, below); box: Leave this Conversation (red; Forget Conversation… in a conversation the user is no longer in, below) |
| Space | header with address and member count; box: Browse Conversations (disclosure to [S16]; absent for a guest, who cannot browse spaces, ES 1.4.7), Invite People… (only when the user's power reaches the space's `invite` level), Add Conversations… (only when the user's power allows `m.space.child` in the space; it opens W14.10's sheet of [S16], CR-W14-19); box: Space Settings… (only when the user's power lets them change something there, as Room Settings…); box: Leave Space… (red) |

- Conversation rows and person rows. In the Person kind, Hide Alerts, Notify
  for Every Message, Send Read Receipts, Encryption, Pinned Messages and
  Leave this Conversation act on the one-to-one conversation whose Details
  are open, together with the Voice Call, Video Call and Search in
  Conversation circles and the Photos and Documents tabs. They appear only
  there. Local Time, Verify, Shared Conversations, Block or Unblock,
  Report… and Server Administration act on the person, whatever
  conversation they were reached from, as does the person page's one
  circle, Message (below).
- Person page. Clicking a member in the grid or the full member list, or
  Return on a focused member, pushes that person's page inside the panel
  with a back button, as the other pages are pushed. It holds the header with the
  user ID, presence, status message and seal; box: Local Time; box: Verify
  Alice… (or "Verified"), Shared Conversations; box: Block Alice… or
  Unblock Alice, Report…; box: Server Administration; each row with the
  gate the Person kind gives it. It has no tabs and none of the
  conversation rows, since no conversation with that person is open.
  Under the header it has one action circle of [C17], Message
  (`message.fill`, accessibility label "Message Bob"), as Contacts' card and
  Messages' contact view lead with theirs. It is not a conversation row: it
  selects the account's direct conversation with the person when one exists
  (DC 9.5's `DirectRooms.existing`, joined or invited, the lookup 3.17's
  `action=chat` link uses), and otherwise enters New Message with the person
  in the "To:" capsule and the composer focused [S17], creating nothing
  until the user sends. It is absent on the user's own page, and for a guest
  with no direct conversation with the person (a guest cannot create one:
  `guest_access.md` does not list `createRoom`). The member menu's Message
  does the same. The user's own page holds the
  header and Local Time only: Shared Conversations is absent for oneself
  (`mutual_rooms.yaml` refuses the user's own ID with `M_INVALID_PARAM`),
  as are Block, Report… and Server Administration, and the user's own
  verification is [S14]'s. Presence is asked once when the page opens, as
  for the Person kind.
- Show All opens the full member list inside the panel with a back button:
  the groups Asked to Join (in a room whose version has knocking, 3.15's
  version-features rule), Joined and Invited under `searchSection` headers, rows of
  `memberRow` (28 pt avatar, name, verification seal, short presence and
  status message in secondary, role as trailing text), ES's AppKit member
  table for thousands of rows, "Loading all members…" under the count while
  partial (STARTUP-09).
  - Asked to Join (CR-W14-19) lists the members whose membership is
    `knock`: 28 pt avatar, name, the request's reason in 11 pt secondary
    and the time in the system's style, with trailing Accept, an invite of
    that person, shown when the user's power reaches `invite`, and Decline,
    a `leave` the user sends for that person, shown when the user's power
    reaches `kick` and is above the person's (`rooms/fragments/v8-auth-rules.md`
    rules 4.4 and 4.5, through `RoomCapabilities`). The group shows to every
    member, since display never depends on the gates; its buttons show only
    as gated. Decline asks nothing, because the person can ask again.
    VoiceOver reads "Alice Chen asked to join, reason: …" with Accept and
    Decline actions. [S17]'s and [S18]'s footer "Requests to join appear in
    the member list." points here.
  - Invited holds invited members and, after them, each pending third-party
    invitation (`m.room.third_party_invite`, `third_party_invites.md`) by its
    `display_name` only, never an email address or phone number, with the
    [C1] monogram of that name and "Invited by Alice" (the event's sender) in
    secondary. An invitation is pending while its content carries a
    `display_name` (a revocation empties it) and its token, the state key,
    is not in the room's accepted-token set; once it is accepted, the
    person is listed as a member instead. The set cannot be read from
    current state alone. Only the invite membership that redeems an
    invitation carries `third_party_invite.signed.token` (`m.room.member`'s
    `third_party_invite`, present when the event "is the successor to an
    `m.room.third_party_invite` event"); the person's join or decline then
    replaces that invite in room state, while the `m.room.third_party_invite`
    event stays with its `display_name`, since the spec never removes it.
    So the store adds to the set the token of every `m.room.member` event
    Fabric receives for the room, from sync state and timeline, `/members`
    and scrollback alike, and of each such event's `unsigned.prev_content`,
    which on a join or leave that replaced the invite is the invite's
    content, token included (`prev_content` is "the `content` of the
    previous state event that was replaced by this event"). It keeps the set
    for as long as it keeps the room, and never removes a token, since a
    token is redeemed once. That covers invite then join and invite then
    decline seen only through an initial sync. When neither names the
    token, because the person's membership event was replaced again (a new
    display name, say) before this Mac first received the room, or because
    the server left `prev_content` out (it is "only returned if [...] the
    client has permission to see the previous event"), Fabric cannot tell
    the invitation from one still waiting: it is listed as pending, as the
    room's state still holds it, beside the person's own row if they joined,
    and leaves the group once a member event naming the token arrives
    (scrolling back past the invite, say) or a revocation empties it.
    Fabric does not guess by display name, which anyone can share. These
    rows have no context menu. Every member sees them: they are room state the account
    received. VoiceOver: an invited member reads "Alice Chen, invited"; a
    pending invitation reads "Sam, invitation pending, invited by Alice".
  - Banned people are not members and are not listed here. Their one home
    is Room Settings › Moderation › Banned People [S18], as Messages keeps
    its Blocked list in Settings; Unban there follows
    `RoomCapabilities.unban(target)`: the user reaches both the `kick` and
    the `ban` level and has more power than the banned person (rooms v12
    authorization rules, `banning.yaml` `unban`).
  - The role text comes from `RoomCapabilities.role(of:)` (the W2.6 repair):
    "Creator" for a room creator in room version 12 or later, whose power is
    infinite there (rooms v12), the word [S18]'s Roles list uses; "Admin" at
    power 100 or more; "Moderator" at 50 or more; "Bot" as before; nothing
    otherwise.
  - Member context menu: Message (as the person page's circle), Verify…,
    Mention, Copy User ID; separator; Role (submenu, below); separator;
    Block… or Unblock (below), Report… (the person's report, under its gate
    in Reports below), Server Administration (below); separator; Remove From
    Conversation… and Ban… on a joined member, Cancel Invitation… and Ban…
    on an invited one. The destructive group ends the menu, as in Apple's
    menus, and the person items sit together as the invite bar groups Block
    with its decline [C14]. Each moderation item shows exactly when the
    room's power rules allow it, and is absent otherwise, never disabled:
    Remove From Conversation… and Cancel Invitation… on
    `RoomCapabilities.kick(target)` (the user's power reaches the `kick`
    level and the target's is strictly lower, so a moderator never sees it
    on an equal or higher member or on a room creator); Ban… on
    `ban(target)` (the same with the `ban` level). A guest moves people
    through the state write as power levels allow (ES 1.4.7), so the same
    rules apply to a guest on a server that advertises v1.2 or later (State
    writes by a guest, below). Until the room's state has arrived with its
    `m.room.power_levels` (a room just joined or opened from an invitation)
    the moderation items and Role are left out, and they appear when it
    arrives. A refusal shows `RoomAdminCopy`'s sentence.
  - Role offers the roles [S18]'s Roles list offers, Admin (100), Moderator
    (50) and Member (the room's `users_default`), with a checkmark on the
    member's current one; a member at another level shows a checked "Custom
    (75)" first, which changes nothing when chosen. The submenu shows when
    `RoomCapabilities.sendState` allows `m.room.power_levels` and the member
    is the user or has less power than the user; it is absent for a creator
    in room version 12 or later, whose power is fixed. Each role is present
    only when `RoomCapabilities.powerLevelChange` accepts giving it to that
    member, so no one is offered a role above their own (rooms v12). Choosing
    one writes through `SharedDocumentEdit.powerLevels`, the backend [S18]
    uses, and the trailing role text moves on the echo; lowering the user's
    own role first asks with [S18]'s alert for that case, its wording and
    buttons unchanged, so the two surfaces never differ.
  - Remove From Conversation… asks with an alert [S30]: "Remove Alice from
    “Design Review”?", "Alice can join again if the conversation allows it.",
    an optional Reason field (sent as the `reason`), Cancel and Remove.
    Cancel Invitation… sends the same kick and asks "Cancel Alice's
    invitation to “Design Review”?", "Alice can still join if the
    conversation allows it without an invitation.", the Reason field, Keep
    Invitation and Cancel Invitation. Ban… asks "Ban Alice from “Design
    Review”?", "Alice can't join again unless the ban is lifted.", the Reason
    field, Cancel and Ban.
- State writes by a guest. A guest changes a room only through `PUT
  /rooms/{roomId}/state/{eventType}/{stateKey}`, which `guest_access.md`
  allows guests only from v1.2 ("added in v1.2"); before it a guest may send
  messages and no state. So for a guest every item of this panel that writes
  room state needs the server to advertise v1.2 or later, besides its power
  gate: Accept and Decline in Asked to Join, Remove From Conversation…,
  Cancel Invitation…, Ban…, Role, the Edit capsule and Change Name and
  Photo…, Room Settings… and Unpin in Pinned Messages. On an older server
  they are absent for a guest. A full account is not affected.
- Photos tab [M 34a]: a three-column grid of square thumbnails with 2 pt gaps,
  edge to edge inside the column, from the gallery query (ES 5.1); a bottom
  glass bar holds a `line.3.horizontal.decrease` glass circle at its leading
  end (Photos, Videos, All) and "16 Photos" centred in `searchMeta` type.
  Double-click opens Quick Look over the gallery's items.
- Documents tab [M 34b]: a three-column grid of 50 pt document thumbnails
  (`QLThumbnailGenerator`) with the name (two lines) and date in 11 pt under
  each, and the same bottom bar.
- Hide Alerts and Notify for Every Message map to push rules as MAP §13 says,
  for every conversation, including one that has no room or override rule
  yet:
  - Hide Alerts on: while "Notify me when my name is mentioned" ([S24]) is
    on, it writes the room rule (`PUT /pushrules/global/room/{roomId}`,
    actions `[]`), so mentions and keywords still notify; while that setting
    is off, it writes the override (`PUT
    /pushrules/global/override/{roomId}`, actions `[]`, condition
    `event_match` on `room_id`), so nothing notifies. Off removes whichever
    exists, or both if both do.
  - A rule stays as it was written. Changing "Notify me when my name is
    mentioned" later does not rewrite conversations already hidden: their
    switch still reads on, and Off removes the rule they carry. Only Hide
    Alerts turned on after the change follows the new setting. Rewriting
    every hidden room's rule from Settings would be a bulk edit of push rules
    the user did not ask for, and a rule written on another device for its
    own reasons would be lost.
  - Notify for Every Message on writes the room rule with `notify` and the
    default sound; off removes it. It is present only when the room's default
    level, worked out from the one-to-one, encrypted and message underrides,
    is mentions-only. In a one-to-one conversation the default
    `.m.rule.room_one_to_one` and `.m.rule.encrypted_room_one_to_one`
    underrides notify for every message, so the Person kind shows the switch
    only after the account has changed those rules elsewhere; the Person
    renders do not include it, and `notifyForEveryMessageAppearsOnlyInMentionsOnlyRooms`
    covers that case with scripted rules.
  - The two switches are one setting, so turning one on turns the other off.
    Each shows the state read from the room's rules (the W7.2 read,
    `NotificationSettingsEditor.roomSetting`), moves on the echo, and follows
    a change made on another device.
  - Gating: both are absent for a guest (per-room notification levels need a
    full account, ES 1.4.7); push rules exist in every spec version, so
    nothing else gates them. Send Read Receipts is absent for a guest too,
    who never sends receipts (ES 1.4.7). Offline, the edit queues like any
    account-data edit.
- Room Settings… and Space Settings… show when the user's power lets them
  change at least one thing in the sheet: `RoomCapabilities.sendState`
  allows one of the state event types [S18] edits, or the user reaches both
  the `kick` and the `ban` level, which Banned People needs. With the
  default power levels that means admins and moderators, as [S18] and MAP
  §18 say. Inside, what the user cannot change is read-only ([S18]'s
  no-permission state). For anyone else the row is absent: every control of
  the sheet changes the room's state, which they may not change, and the
  personal choices about a room (its notifications here, using its sticker
  packs elsewhere) are not in the sheet.
  - When [S18] recommends an upgrade, Room Settings… carries the mark W14.10
    defines for it (CR-W14-19): `exclamationmark.circle` before the trailing
    edge, with the help text "Upgrade recommended", which VoiceOver reads
    after the row's name. Its gate is [S18]'s: the server lists
    `m.room_versions`, that capability does not label the room's version
    stable, and the user's power allows `m.room.tombstone`; otherwise there
    is no mark. W14.10 places it on Room Settings… only. Check:
    `roomSettingsRowMarksRecommendedUpgrade`.
- Reports (`report_content.yaml`):
  - Report Conversation… (Group kind) sends `POST /rooms/{roomId}/report`
    (`reportRoom`) and shows only when the server advertises v1.13 or later,
    the version that added it. Report… on a person (Person kind, person page
    and member menu) sends `POST /users/{userId}/report` (`reportUser`) and
    shows only from v1.14, never for the user's own account. Both are absent
    for a guest, who cannot report (ES 1.4.7).
  - The Person kind has no Report Conversation…, so a one-to-one
    conversation on a v1.13 server offers no report in Details. This is
    intended: with two people in it, reporting the conversation and
    reporting the person are one act to the user, and the person's report
    is the one that names who to look at. On v1.13 each of their messages
    stays reportable with the message menu's Report… [S8.5].
  - Each opens a sheet on the window [S30] in the Report Message sheet's
    shape (460 pt wide, title, one sentence in secondary, the field, the
    buttons), which W14.8 draws over the existing `ReportModel` with the
    targets `ReportTarget.room` and `ReportTarget.user`; W14.10's Report
    Message sheet is unchanged. Report Conversation…: the title Report
    “Design Review”, the sentence "Your report goes to the administrators of
    example.org. It doesn't remove anything for others." (the account's
    server, which receives the report). Report…: the title Report Alice and
    the sentence "Your report goes to the administrators of example.org. It
    doesn't block Alice." Both then hold a multi-line "Reason (Optional)"
    field, the window's first responder, of up to 2,000 characters
    (`ReportModel.reasonLimit`), with no reason pop-up: both endpoints take
    free text only. The request always carries `reason`, empty when the
    field is, since the spec requires the key and lets it be blank. Buttons:
    Cancel and Report, Report the default and not destructive, since a
    report changes nothing for anyone.
  - Sending: the buttons give way to a progress row "Sending…" with Cancel.
    Sent: "Thanks. Your report was sent to example.org's administrators."
    (the Report Message sheet's sentence) and Done. After a person's report,
    Block Alice… sits before Done while the account does not ignore Alice,
    because `report_content.yaml` suggests it ("Clients may wish to ignore
    users after reporting them"); it opens the Block alert below.
  - Failures keep the form and the typed reason, with one line under the
    field: `M_NOT_FOUND`, "example.org couldn't find this conversation." or
    "example.org couldn't find Alice's account."; a rate limit or another
    refusal, `RoomAdminCopy`'s sentence; no answer within
    `ReportModel.limit` (30 s), "Fabric stopped waiting. The report may
    still arrive." with Done and Try Again.
- Pinned Messages opens a list inside the panel with a back button, as Show
  All does, titled "Pinned Messages":
  - Rows are mini bubbles as in [S6]'s message results (the sender's 28 pt
    avatar, name and time in `searchMeta` type, one to three lines of the
    body), in the order of the room's `m.room.pinned_events` list.
  - Only displayable pins are listed and counted: an event the account can
    fetch (a 403 or 404 leaves it out) that is neither redacted nor a state
    event. A pin that cannot be decrypted yet shows the transcript's
    decryption placeholder [S8.3]. Pins still being fetched are skeleton
    rows; the count follows as they arrive.
  - The Details row shows whenever `m.room.pinned_events` lists at least one
    event that is displayable or not yet resolved. While pins resolve it has
    no trailing count, and the count appears with the first displayable one.
    Pins the store already holds resolve at once, so most rooms open with
    the count in place. The row leaves only when every listed pin has turned
    out undisplayable, so a room with pins never inserts it late and moves
    the boxes below.
  - In the conversation tagged `m.server_notice`, pinned `m.server_notice`
    messages are left out of the list and the count: they are active notices,
    which the server-notice card of [S20] shows, and `server_notices.md` keeps
    them out of the normal pinned events interface. Every other pin in that
    room is listed as in any conversation. When every pin there is a notice,
    the row is absent.
  - Clicking a row, or Return on it, opens the transcript at the event and
    flashes the bubble with `searchFlash` for 1 s, as a search result does.
    The row's context menu and VoiceOver actions: Unpin, present only when the
    user's power allows sending `m.room.pinned_events` (the message menu's
    rule, [S8.5]), and Copy Link.
  - When the last displayable pin goes while the list is open, it shows "No
    Pinned Messages" ([C21], text only); the Details row is gone when the
    user returns.
- Shared Conversations (Person kind, `mutual_rooms.md`):
  - On a server that advertises v1.19, opening the person's Details asks for
    the first page once, so the count is current when the row appears.
  - The trailing count is the number of conversations the list will hold,
    as far as Fabric knows, and it never goes up past the final number or
    back down while pages merge. Before any page arrives, and on an older
    server, it is the number of conversations the store knows. While the
    server still reports a `next_batch`, it is the larger of the server's
    `count` and the number of distinct rows already merged (the store's and
    the server's together). The server's `count` is already the total
    across all pages ("the total count even if the response is batched",
    `mutual_rooms.yaml`), and a conversation the store knows is usually on a
    later page, so the store-only rows are not added to it. Once the list is
    complete (no `next_batch`), or the server has stopped answering, it is
    the number of distinct rows the page shows. It falls only when a
    conversation is left, or when the server's pages end short of its own
    `count`.
  - The disclosure opens a list inside the panel with a back button: compact
    conversation rows ([C4] compact: 32 pt avatar and name), conversations
    both sources know first, then those only the store knows, then those only
    the server lists, as `MutualRoomsModel` (W14.10's, used unchanged) orders
    them. The account is joined to every one of them. One the store has no
    summary for yet is named and pictured from the room summary
    `RoomPreviewModel` reads, never by its room ID, with a skeleton name
    until it arrives. Clicking a row, or Return, opens that conversation.
  - The store's list shows at once and the server's pages merge in as they
    arrive, with one skeleton row at the end while a page loads. "Show More"
    ends the list while the server reports a `next_batch`, and asks for the
    next page with it as `from`.
  - Rows already shown keep their place while pages merge: a page that
    confirms a conversation the store listed changes nothing on screen, and
    conversations only the server lists are added after the rows shown, in
    the model's order, with the `standard` row insert (a fade under Reduce
    Motion). `MutualRoomsModel`'s grouped order applies in full the next
    time the page opens. Keyboard focus and selection stay on their
    row.
  - Gating: Fabric asks the server only when it advertises v1.19, the
    module's version. On an older server the list is the store's alone, with
    no Show More. The caption "Showing conversations on this Mac." in
    `scopeCaption` type shows only while the store's list may be incomplete,
    that is while one of the account's joined conversations has a partial
    member list (STARTUP-09); with every member list complete it is the full
    answer and has no caption. When a server that advertises v1.19 does not
    answer, or refuses an expired `from` (the spec lets a token expire after
    10 minutes), the store's list stays with the caption "Your server didn't
    list shared conversations; showing the ones on this Mac." ([S21]) and
    Try Again, which starts again from the first page. The row is absent for
    a guest (mutual rooms need a full account, ES 1.4.7).
- Presence (`presence.md`), the line in the person header and in member rows:
  - Online with `currently_active` true reads "Online" and never a last-active
    time (the spec: clients must consider the user currently active,
    irrespective of the last active time). Online without it reads "Online",
    or "Online, last active 12 minutes ago" once `last_active_ago` is 5
    minutes or more. `unavailable` reads "Away". Offline with
    `last_active_ago` reads "Last active 2 hours ago"; offline without it
    reads "Offline".
  - Member rows use the short form, which fits one line of the 300 pt
    column: "Online" for every online state, "Away", "Last active 2h ago"
    (`Date.RelativeFormatStyle` with `unitsStyle: .narrow`, which gives "2h
    ago" under en_US) and "Offline". The long form is for the person header.
  - When no presence was ever received for the person (a server with presence
    off, or a guest account, whose runtime does no presence under owner
    decision 13) there is no line, never a guessed "Offline".
  - The last-active time is the report's arrival time minus
    `last_active_ago` (W6.1 keeps both), in [C7]'s relative style, refreshed
    as time passes without laying out other rows again. Reports arrive live
    from the runtime's ephemeral state (the W9.1 repair), so the line follows
    within one sync.
  - The status message (`status_msg`) follows: in the header on its own line,
    at most two lines, truncated with the full text as tooltip and
    accessibility value; in a member row after the short presence, "Online
    · In a meeting", one line, truncated.
  - Opening a person's Details asks the server once for their presence (`GET
    /presence/{userId}/status`, W6.1), so the line is current; the presence
    endpoints are in every spec version. A refusal (presence off) shows no line
    and is not asked again while the panel is open; a guest never asks.
  - VoiceOver reads the long form and the status in the header's and the
    row's labels: "Alice Chen, verified, @alice:example.org, Online, In a
    meeting".
- Local Time (Person kind and person page, owner decision 16, answer 7): a box
  of its own under the header, holding one static value row of [C17],
  "Local Time", with the person's current
  time trailing, "4:12 PM", followed by ", 9 hours ahead" (or "behind") when
  their offset differs from the Mac's. It sits apart from the actions below,
  as Contacts sets a card's information apart from its actions. It comes
  from the `m.tz` field of the person's profile, read with the profile
  Details already reads when it opens. The time follows the clock minute by
  minute. VoiceOver: "Local time, 4:12 PM, 9 hours ahead".
  - Gating: the box shows only when the account's server advertises v1.16 or
    later and the profile carries an IANA zone the Mac knows; otherwise
    there is no box. Answer 7 reads: "A person's details show their local
    time when they share m.tz. Both only where the server supports profile
    fields (v1.16 and m.profile_fields)." Of those two facts only v1.16
    applies to reading: the `m.profile_fields` capability says which fields
    the user may change (client-server API, "`m.profile_fields`
    capability"), not which fields of another person can be read, so it
    gates "Share my time zone" in Settings [S24] and not this box.
  - This is the decided exception to owner decision 15's rule that received
    content is shown whatever the server supports. Before v1.16 no spec
    version defines `m.tz`, so a value under that key comes from an
    unstable implementation whose format Fabric cannot rely on, and answer
    7 ties the display to profile field support.
- Block (`ignore_users.md`), the Person row and the member menu:
  - For a person the account does not ignore, the row reads "Block Alice…"
    (the menu item "Block…") and asks with an alert [S30]: "Block Alice?",
    "You won't see messages or invitations from Alice. Alice isn't told.",
    Cancel and Block, the trailing default button with
    `hasDestructiveAction`, since Unblock takes it back at once. The invite
    bar's Block Sam… [C14] keeps Cancel as its default instead, because the
    decline it adds can't be taken back.
    Block writes `m.ignored_user_list` with the person added and every
    other entry kept (the W4.2 repair's ignore edit).
  - For an ignored person the row reads "Unblock Alice" (the menu item
    "Unblock") and applies at once, removing only that entry.
  - The row follows the synced list, so a change from another device flips
    it. Offline, the edit queues and the row changes on the echo. The wording
    matches the invite bar's Block Sam… [C14] and Settings' Blocked People
    [S24].
  - Gating: absent for the account's own user and for a guest (blocking
    people needs a full account, ES 1.4.7); account data exists in every spec
    version, so nothing else gates it.
- Encryption (both kinds):
  - In an unencrypted conversation the row is a static value row of [C17],
    `lock.open` "Not Encrypted", with no disclosure and no pane: there is nothing more
    to say, and turning encryption on is Room Settings' job [S18]. When the
    room turns encryption on while the panel is open, the row becomes
    "Encrypted" with its disclosure.
  - In an encrypted conversation whose history is shared with new members
    (`HistorySharingDisplay.sharedWithNewMembers`, W8.3's read: history
    visibility `shared` or `world_readable`, so its sessions carry
    `shared_history`), the Encryption row becomes a subtitle row of [C17] with
    the subtitle "Earlier messages may be shared with new members", the form
    Apple's Settings uses for a row's explanation. It is absent for
    `notShared` and unknown, and it follows a synced history-visibility change
    while the panel is open. VoiceOver: "Encrypted, earlier messages may be
    shared with new members". This is the spec's shared-history indication,
    shown only here [S14].
  - In an encrypted conversation the row opens the encryption pane inside
    the panel with a back button, titled "Encryption". Its first box repeats
    the row, with one sentence in secondary under it: "Messages in this
    conversation are end-to-end encrypted.", followed, when history is shared,
    by "Messages sent now may be shared with people who join this conversation
    later, because its history is shared with new members."
  - A second box holds the pop-up row "Send message keys to:" (EI 1.18,
    owner decision 16, answer 15), as Send Read Receipts is the per-room
    override of its Settings row. Items: "Use Default (Devices Their Owners
    Verified)", naming the account's current choice in Settings › Privacy &
    Security [S24]; a separator; then that row's three items with exactly
    its labels and policies: "Devices Their Owners Verified"
    (`crossSignedOnly`), "Also People Who Don't Verify"
    (`crossSignedOrIdentityless`) and "Only People I've Verified"
    (`verifiedUsersOnly`). One line of secondary text under it names the
    chosen item's effect: "Devices their owners haven't verified can't read
    your new messages here.", "People who haven't set up verification can read your
    new messages on any of their devices." or "Only people you've verified
    can read your new messages here." Choosing an item issues
    `setSharingPolicy(.room(id), policy)` (the W6.2 repair) for messages sent
    from then on; Use Default clears the override. The policy lives on this
    Mac, so no server fact gates it and it stays enabled offline.
- Server Administration (`admin.md`, `admin.yaml`; CR-W14-21):
  - Gating: the account's server advertises v1.18 or later, the version that
    added the suspend and lock endpoints and the capability, and its `GET
    /capabilities` reports `m.account_moderation` with `lock` or `suspend`
    true (both default to false, so an absent capability or the
    spec-minimum profile shows nothing); the person is a user of the
    account's own server (the endpoints take only server-local users); and
    the person is not the account's own user. The capability alone is not
    enough: a server that reports it while advertising a version before
    v1.18 shows nothing. (tuwunel, which advertises v1.18 and v1.19, reports
    the capability to any of its administrators, which is what
    `lockingFromThePersonPanelLocksTheUser` relies on.) A guest's server
    never grants it. Then the Person kind and the person page have the box
    "Server Administration" (disclosure) after Block and Report, and the
    member context menu has "Server Administration" after Block and
    Report…, above the destructive group; both open a page inside the panel with a back button,
    so neither carries an ellipsis. No Messages counterpart exists; the page
    sits with the other person actions as Messages places Block, in the
    grouped-box form of [C17].
  - First box: Suspend Account (a switch subtitle row of [C17], only when
    `suspend` is true), with the subtitle "A suspended account can read but
    not send.", and Lock Account (the same, only when `lock` is true), with
    "A locked account can't be used until it's unlocked." Each shows the state read when the page opens (`GET
    /_matrix/client/v1/admin/suspend/{userId}` and `…/lock/{userId}`); until
    the answers arrive the rows are disabled skeletons.
  - Turning a switch on asks first [S30]: "Suspend Bob's account?", "Bob will
    be able to read but not send messages until you lift the suspension.", Cancel
    and Suspend; "Lock Bob's account?", "Bob won't be able to use the account
    until you unlock it.", Cancel and Lock, in the switch subtitle's terms. Confirming sends `PUT
    …/suspend/{userId}` with `{"suspended": true}` or `PUT …/lock/{userId}`
    with `{"locked": true}` through `edge.adminModeration` (the W5.3 repair);
    Cancel sends nothing. Turning a switch off sends at once. The switch
    moves on the server's answer.
  - Sessions: a `searchSection` header "Sessions", then one box per device
    from `GET /_matrix/client/v3/admin/whois/{userId}`, captioned with the
    device ID ("Not linked to a device" for the empty key some servers use).
    Each connection is a subtitle row of [C17] with nothing trailing, so
    every line has the full width of the box: the IP address as the title,
    truncated in the middle with the full text as tooltip when it does not
    fit (a full IPv6 address can run to 39 characters); "Last seen 2 hours
    ago" ([C7]) on the first subtitle line; the user agent on the second,
    truncated in the middle with the full text as tooltip. A connection
    without a user agent has one subtitle line. Read-only, and not in the
    key-view loop; VoiceOver reads each row as one element, "2001:db8::1,
    last seen 2 hours ago, Fabric/1.0". Absent when the server refuses the
    lookup.
  - Footer in secondary: "Only administrators of example.org can see this."
  - States. `admin.yaml` answers `M_FORBIDDEN` on these reads and writes
    when the caller is not a server administrator, when the target is
    another administrator, and (writes only) when the caller acts on their
    own account, which this page never offers. The page opens only while
    `m.account_moderation` says the account may lock or suspend, so a
    refusal most often means Bob is an administrator too. Fabric tells the
    two causes apart by reading `GET /capabilities` once more (a
    `ServerFacts` refresh) when the first `M_FORBIDDEN` arrives:
    - The capability still allows lock or suspend, or the refresh fails and
      the last facts stand: the switches give way to the secondary line
      "You can't suspend or lock Bob's account. Administrators of
      example.org can't act on each other's accounts." with no Try Again,
      since asking again gets the same answer.
    - The capability no longer allows either: "You're no longer an
      administrator of example.org." The Details box and the menu item leave
      under their gate when the user goes back.
    - `M_NOT_FOUND` ("The user ID is not found, or is deactivated"): "Bob
      doesn't have an active account on example.org." with no Try Again and
      no Sessions.
    - Another failure: "Couldn't load Bob's account." with Try Again.
    - A switch's `PUT` refused with `M_FORBIDDEN` or `M_NOT_FOUND` returns
      the switch to the state read last and shows the same line.
    - Offline: the switches are disabled with the footer line.
- A conversation the account is no longer in (CR-W14-21; owner decision 16,
  answer 18, and [S4]'s held rows, CR-W14-18). Every
  gate above reads the user's power (`RoomCapabilities`), which has no
  membership input, so on its own it would still offer a removed moderator
  the items his last `m.room.power_levels` allowed. Details therefore also
  reads the account's own membership (`RoomFacts.ownMembership`, as W14.6's
  message menu does, 3.8.5). While it is `leave` or `ban`, the open
  conversation is one of [S4]'s held rows, and [S4] decides which rows are
  held and for how long: a conversation the user was removed from (`leave`
  sent by another user) or banned from stays held until forgotten, whatever
  was open when it happened; one left from this Mac is held until [S4]
  lets it go (another conversation selected, say); one left on another device (a `leave` the user
  sent that this Mac did not queue) is not held, so its row leaves the list
  and the inspector closes with the conversation. While a leave from this
  Mac is queued the panel keeps its joined rows, with Leave this
  Conversation disabled, as [S4]'s row keeps its joined menu; a refused
  leave enables it again. Over a held row the panel shows what the account
  received and acts on nothing in the room:
  - Kept: the header; the member grid and Show All, without Add; Threads;
    Pinned Messages, without Unpin; Encryption, whose pane leaves out the
    "Send message keys to:" box, since nothing more is sent from here; Show
    Joins and Leaves; Search in Conversation; the Photos and Documents tabs;
    and every person row (Local Time, Verify, Shared Conversations, Block or
    Unblock, Report…, Server Administration), each under its own gate,
    since they act on the person and not on the room.
  - Left out: Hide Alerts, Notify for Every Message and Send Read Receipts;
    the Edit capsule, Change Name and Photo… and Room Settings…; the Voice
    Call and Video Call circles; Add; Accept and Decline in Asked to Join;
    and in the member menu Mention (there is no composer), Role, Remove From
    Conversation…, Cancel Invitation… and Ban….
  - Report Conversation… stays under its v1.13 gate: `reportRoom` does not
    need the caller in the room ("The caller is not required to be joined to
    the room to report it."), and someone removed or banned from a
    conversation may well want to report it.
  - Leave this Conversation becomes whichever of Forget Conversation… and
    Remove from List… the held row's menu offers, under [S4]'s facts, in red.
    Forget Conversation…: a full account (`AccountCapabilities.forget`) on a
    server whose `m.forget_forced_upon_leave` is not `enabled` true; it
    opens the forget alert [S30] and acts through `RoomActions.forget`.
    Remove from List…: a removed or banned row where Forget is not offered
    (the server forgot the room with the kick or ban, or the account is a
    guest); it opens the remove alert [S30] and acts through
    `RoomActions.removeFromList`, sending nothing. A row left from this Mac
    on a server that forgets on leave offers neither, and the box is absent.
    Each acts as the row's menu, the Conversation menu [S29] and the [C14]
    bar do, and is never disabled: a row is held only once its leave,
    removal or ban is confirmed. Afterwards the row leaves the list and the
    inspector closes, as the transcript shows No Conversation Selected.
  - The panel follows the membership live: when a removal or ban arrives
    while it is open, its rows change on the sync that records it; a menu
    already open keeps its items until it closes, and an item chosen from it
    then gets the server's refusal through `RoomAdminCopy`. A removal or ban
    while another conversation is open changes nothing on screen; selecting
    the held row later, or after a relaunch, opens these same Details. A
    rejoin brings every row back under its gate.

States: loading (header from the summary at once, boxes skeleton); partial
members; offline (actions that need the server show disabled with the footer
line explaining); error (a box row "Couldn't load members." with Try Again);
a person whose server does not answer (a secondary line "Their server isn't
responding" under the user ID; Verify disabled with the reason); the pages
inside the panel (member list, person page, Pinned Messages, Shared
Conversations, Encryption, Server Administration) keep their own loading, failure and empty
states above. Keyboard: Tab through the panel; Escape closes it; ⌥⌘I toggles;
in a page, ⌘[ or the back button returns to what pushed it (the Info tab, or
the member list for a person page opened from it), and arrows and Return
move through and open list rows. VoiceOver: the panel is a group named
"Details"; the grid is a list; each page is a group named by its title, and
its lists are lists. Motion: the system inspector animation; tab switch
crossfades; pages push and pop with the navigation slide (a fade under Reduce
Motion).

Gating (owner decision 15). Every action, control and
option of the Info tab, its pages and the member menu names its gating fact
above: the account's access (`AccountCapabilities`, ES 1.4.7), the user's
power in the room or space (`RoomCapabilities`), the room's encryption and
history visibility, the server's advertised versions (v1.2 for a guest's state writes, v1.13
and v1.14 for the two reports, v1.16 for Local Time, v1.18 for Server
Administration, v1.19 for asking the server about shared conversations) and its capabilities
(`m.account_moderation`). An unsupported item is absent; only a temporary
state (offline, loading, a pending operation) disables one. Some need no
server fact, and say why: Verify… (verification works on every version, and
a guest verifies by SAS, EI 1.24), the key sharing pop-up (a policy of this
Mac), Show Joins and Leaves (a display setting of this Mac) and Leave this
Conversation (every account may leave). The account's own membership
(`RoomFacts.ownMembership`) decides the held conversation's panel above,
where Forget Conversation… takes Leave's place under [S4]'s fact. Rows that only open received content
(Show All, Threads, Pinned Messages, the Photos and Documents tabs) are
shown whatever the server supports, as are presence, pins, pending
invitations and roles. The one decided exception is Local Time, above.

Checks: renders per kind and tab against M53 to M59; `memberGridComesBeforeTheSwitches`;
5,000-member list scroll within ES-B4's frame budget; partial label test;
accessibility audit; the CR-W14-21 checks of row W14.8 (section 4.3), each
gated item tested both offered where its fact holds and absent where it does
not; renders of the member list with the Invited group and the member menu
with Role, Pinned Messages (resolving, complete), Shared Conversations
(complete, Show More, local-only caption, server failure), the Encryption
row unencrypted, the encryption pane (encrypted with shared history),
Server Administration (both switches, one switch, another administrator's
account, an account that is no longer active), the person header with
presence, status message and Local Time, Bob's person page pushed from
"Design Review"'s member list with its Message circle, the Details of a held
conversation the user was removed from, and the Report “Design Review” and
Report Alice sheets (form, sent, failure).

### 3.14 Encryption, verification and devices

References: 09 (the header's lock line). Verification is not in any capture;
its look follows Apple's account-approval sheets (LANG §12.5) [R].

The rule table of MAP §14.1 is binding. Visuals:

- Encrypted conversations show only the header line "Encrypted" [C23]; rooms
  without end-to-end encryption show "Not Encrypted" there, green own
  bubbles [D3] and the placeholder of [D4].
- Shared history: the spec asks clients to show that encrypted messages may be
  shared with future members (`end_to_end_encryption.md`, EI 1.30). Fabric
  shows it only as the Details Encryption row's second line "Earlier messages
  may be shared with new members" and in the encryption pane [S13], never as a
  banner or line in the transcript, which stays silent when normal (principle
  4).
- Message key sharing: the account's choice is Settings › Privacy & Security
  › "Send message keys to:" [S24]; a conversation overrides it in its
  encryption pane [S13].
- Verified person: `checkmark.seal.fill` in `controlAccentColor` after the
  name in the chip, Details and member list; never in bubbles.
- Identity change: a [C20] card in the transcript at the point of change,
  `exclamationmark.triangle.fill` multicolour, title "Alice's identity
  changed", body "This can happen when Alice resets their account or signs
  in on a new device. Verify Alice again to be sure.", buttons Not Now and
  Verify Alice…. Fabric never words a person's text with a gendered pronoun:
  it uses the name, or the singular "their" where repeating the name reads
  badly, as Apple's own copy does. Own identity changes are a tier-3 card
  [S20].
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
- Emoji or numbers (`end_to_end_encryption.md`: "If multiple SAS methods are
  available, clients should allow the users to select a method"). When the
  agreed `short_authentication_string` holds both `emoji` and `decimal`
  (`VerificationComparison` carries symbols and numbers), a segmented control
  "Emoji | Numbers" (`Picker`, `.pickerStyle(.segmented)`) sits centred above
  the codes, Emoji selected. Numbers shows the three 4-digit groups in 28 pt
  monospaced digits separated by dashes ("4917 – 1028 – 3355"). The sentence
  follows the selection: "Check that these symbols are the same on Alice's
  screen." or "Check that these numbers are the same on Alice's screen."
  Switching only changes the display and sends nothing; They Don't Match and
  They Match keep their places and focus. When only one method was agreed
  there is no control and that method shows. Left and Right Arrow switch the
  control when it has focus; VoiceOver reads the numbers digit by digit.
- Failed step: one sentence per terminal cause of `VerificationResult`, in the
  sheet's failed step, as Apple's Contact Key Verification mismatch alert
  words it; Done leading, Try Again trailing. A cause that tells the user
  what not to trust has two forms, because the two flows verify different
  things. In a person's flow ("Verify Alice") what was being verified is
  Alice's identity, so the sentence names it. In an own-device flow (Verify
  This Mac, or a request from another of the user's devices) it names the
  other device by its display name in quotes, or "your other device" when
  it has none.
  - The sheet's own Cancel (or Escape) cancels with `m.user` and closes the
    sheet, as Apple's sheets do; it shows no failed step.
  - Cancelled here, from anywhere other than the open sheet (the card's or
    the notification's Ignore, another window of Fabric for the same flow):
    "You cancelled the verification."
  - The user's own They Don't Match (`m.mismatched_sas`): person, "You said
    the symbols didn't match, so nothing was verified. Don't trust Alice's
    identity until you verify Alice again."; own device, "You said the
    symbols didn't match, so nothing was verified. Don't trust “Work iPhone”
    until you verify it again." ("numbers" when Numbers was selected).
  - Scanned code does not match the expected keys (spec "the code is
    incorrect"): person, "This code isn't Alice's. Nothing was verified.";
    own device, "This code isn't from “Work iPhone”. Nothing was verified."
  - Reciprocate secret does not match (spec "an attack was attempted"):
    `exclamationmark.triangle.fill` multicolour, title "Verification
    Stopped", then "Someone may have tried to interfere with this
    verification." and, person, "Don't trust Alice's identity until you
    verify Alice again."; own device, "Don't trust “Work iPhone” until you
    verify it again."
  - SAS MAC or commitment mismatch (`m.key_mismatch`,
    `m.mismatched_commitment`, found by the device after the codes were
    compared): person, "The security keys didn't match. Don't trust Alice's
    identity."; own device, "The security keys didn't match. Don't trust
    “Work iPhone”."
  - Several requests from one device: "The other device started more than one
    verification, so they were all stopped. Try again from one device."
  - Timeout and a cancel by the other side keep their sentences.
- An incoming request from another person appears as a [C20] card in the
  conversation ("Alice wants to verify. Verify…"); one from another of the
  user's own devices, which arrives as to-device messages and has no
  conversation, appears as a footer line (the own-device bullet below).
  Both also arrive as a notification; neither is ever an unsolicited sheet.
- The request card (W14.5, in the transcript at the request's position)
  offers Verify… only while the request's flow is `requested`, and the
  notification is withdrawn (PN) the moment that ends. It ends at the first
  of these (`end_to_end_encryption.md` 597 to 604 and 620 to 626), and the
  card becomes a [C11] line in the past tense for the one that happened:

  | What ends it | Line |
  |--------------|------|
  | the deadline: 10 minutes after the request's `origin_server_ts` (its `timestamp` for a to-device request) or 2 minutes after this Mac received it, whichever comes first | "Alice's request to verify expired" |
  | an `m.key.verification.cancel` for it sent by Alice | "Alice cancelled the request to verify" |
  | an `m.key.verification.ready` for it sent by the user from another device (`from_device` is not this Mac's device ID): for an in-room request this is how the spec tells the user's other devices it was answered, and Alice sends no cancel | "You answered Alice's request on another device" |
  | for a to-device request, Alice's cancel with code `m.accepted` | "You answered Alice's request on another device" |
  | an `m.key.verification.cancel` for it sent by the user from another device | "You declined Alice's request on another device" (for code `m.timeout`, the expired line) |
  | the user verified on this Mac | "You verified Alice" |
  | the user ignored it on this Mac (the card's or the notification's Ignore) | "You ignored Alice's request to verify", the past tense of the button's verb |

  A request whose methods Fabric supports none of carries the sentence and
  the one button of the next bullet (W14.11's wording, which 3.27's
  notification shares): Ignore sends the cancel with code `m.user` (the
  spec's manual rejection) and turns the card into the ignored line;
  Ignore is offered while the flow is `requested`, ends by the same table,
  and is the only button (no Verify…).
  The card is received content and always shows; only its buttons carry the
  `requested` fact. Checks: `verificationRequestCardEndsAtThePromptDeadline`
  (production window, a request received at T: at T+2 min the card has no
  Verify… and reads the expired line, and the notification is gone; a cancel
  from Alice gives the cancelled line at once; an in-room request whose
  `origin_server_ts` is 9 minutes old lapses 1 minute after arrival; a second
  nio device signed in as the user sends `m.key.verification.ready` for the
  in-room request: Verify… is gone at once and the card reads "You answered
  Alice's request on another device", and the check fails while Verify…
  remains; that device's cancel with code `m.user` instead gives "You
  declined Alice's request on another device", not Alice's cancelled line);
  `unsupportedMethodRequestOffersIgnoreSendingMUser` (nio sends a request
  whose `methods` list only an unknown method: the card shows the sentence
  and Ignore and no Verify…; Ignore sends one `m.key.verification.cancel`
  with `code` `m.user`, which nio reads back, and the card becomes "You
  ignored Alice's request to verify"; a request with `m.sas.v1` has Verify…
  and no such sentence).
- An incoming request with no method Fabric supports
  (`VerificationStep`'s no-supported-method case; `end_to_end_encryption.md`:
  tell the user "no supported method was found, and allow him to manually
  reject the request", without cancelling it; the gating fact is the
  request's `methods` against the methods Fabric offers): the prompt reads
  "Alice wants to verify, but their device doesn't offer a method Fabric
  supports." with Ignore only, and for an own device "Your other device
  “Work iPhone” wants to verify, but it doesn't offer a method Fabric
  supports." Ignore is the name PN's `verificationRequest` category and 3.27
  already give this answer (`cancelVerification` with `m.user`), so card,
  footer line and notification share one verb. There is no Verify… and no
  Accept, and Fabric sends nothing until the user clicks Ignore. One owner
  per view: W14.11 owns the wording and the action (the prompt content in
  `Sources/FabricPresentation/Security/`, which W14.5's card, W14.11's
  own-device footer line and W14.14's notification read); W14.5 draws the person's
  card in the transcript and tests its behaviour
  (`unsupportedMethodRequestOffersIgnoreSendingMUser`,
  `verificationRequestCardEndsAtThePromptDeadline`).
  When the prompt goes (`end_to_end_encryption.md`: the prompt "should be
  automatically dismissed 10 minutes after the `timestamp` ... or
  `origin_server_ts` ... or 2 minutes after Bob's client receives the
  message, whichever comes first", and "hidden if an appropriate
  `m.key.verification.cancel` message is received"): at the earlier of the
  request's timestamp (`origin_server_ts` in a room) plus 10 minutes and its
  receipt on this Mac plus 2 minutes; at once when a matching
  `m.key.verification.cancel` arrives; and at once when another of the
  user's devices answers with `m.key.verification.ready`, since the spec has
  the other devices ignore a request one device accepted. In each case
  nothing is sent, the card's button goes and the card becomes the
  past-tense line of the table above, as every request card does (W14.5),
  the own-device footer line fades out, and the notification is withdrawn
  at the same moment. The notification is W14.14's: PN 1.7.10's
  `verificationRequestUnsupported` category, with the same sentence and
  Ignore only (3.27).
- A request from another of the user's own devices (to-device, so no
  conversation to hold a card). Its place in the window is a tier-2 footer
  line [C19] of that account, MAP §20's tier for something the user should
  act on while nothing is lost, as "This Mac unverified" already is (States
  below). This is the common case of a new phone asking this Mac to verify.
  The line shows the device glyph of the Devices list (`iphone`,
  `laptopcomputer`, `desktopcomputer`, hierarchical) in place of the tier-2
  triangle, since nothing is wrong, and has one small button:
  - With a method Fabric supports: "“Work iPhone” wants to verify." and
    Verify…, which opens the verification sheet on that account's main
    window at the request's accept step (the user asked for it, so it is
    not unsolicited).
  - With none: "“Work iPhone” wants to verify, but Fabric doesn't support
    its methods." and Ignore, which sends the cancel with `m.user`; the
    line's help tag and VoiceOver help carry the full sentence of the bullet
    above.
  A device with no display name reads "Your other device". The line follows
  the same `requested` rule and ends by the same table as the person's card
  (the deadline, a cancel, an answer or decline on another device, Verify…
  or Ignore here), then fades out with no past-tense line, because the
  footer shows states, not history. With several open requests the line
  shows the newest; the rest stay in Notification Center. W14.11 draws this
  line itself, as it draws the lines of skipped first-run steps (3.23):
  `OwnVerificationRequestPrompt` in `Sources/FabricPresentation/Security/`
  holds its content, actions and end, and W14.11 adds it to the account's
  footer lines, built with W14.13's [C19] view (no new look) and placed
  among the tier-2 lines, so the footer's rules
  hold for it: shown at once, at most two lines, the rest under More….
  This is why W14.11 starts after W14.13 (4.1). W14.11's check
  `ownDeviceRequestLineShowsInTheFooterUntilTheRequestEnds` (4.3) drives it
  in the production window and fails when the request reaches the window
  only as a notification. W14.13 is asked to list the fact in MAP §20's
  table (4.4); nothing waits on that. The notification is W14.14's
  `verificationRequest` or `verificationRequestUnsupported` category.
- Sign-In Code (`login_token.yaml`, v1.7; Apple's "Get Verification Code" in
  System Settings > Apple Account > Sign-In & Security). In Settings >
  Accounts, the selected member account's Devices tab has a "Get Sign-In
  Code…" push button (3.24.3), shown only for an account signed in
  through the legacy API (its stored `CredentialAPI` is `.legacy`, EI 1.10)
  when `/capabilities` lists `m.get_login_token` with `enabled: true`
  (absent when it is not listed, the spec's SHOULD, or false; for an
  account signed in through the OAuth 2.0 API, since a client "MUST only
  use the API that was used to obtain their current access token"
  (`_index.md`) and the endpoint's UIA does not work with that API; and for
  a guest, whose access does not include the endpoint). The gate is the
  account's session, not the server: on a server that runs both APIs, an
  account signed in with its password has the button and one signed in
  through OAuth does not. It first runs
  the UIA sheet, which the server always shows for this endpoint, then opens
  a window-modal sheet: title "Sign-In Code"; the token in `recoveryKey` type
  in a grouped box with Copy; "Use this code once to sign in on another
  device. Anyone with it can sign in as you."; a countdown to the code's
  expiry from `expires_in_ms` ("Expires in 2 minutes" for a server that gives
  120000), which becomes "This code has expired." with Get New Code; Done
  (default). Rate limit (`login_token.yaml` asks servers to allow about one
  request per minute): an `M_LIMIT_EXCEEDED` answer to Get Sign-In Code… or
  Get New Code shows a sentence in the sheet where the code sits, with Get
  New Code disabled until `retry_after_ms` has passed (60 seconds when the
  answer has none), a temporary state under owner decision 15; then the sentence
  goes and Get New Code runs the UIA sheet again as the first press did. The
  sentence counts down the remaining wait in the expiry line's style: under
  a minute, whole seconds rounded up ("Try again in 30 seconds."); from a
  minute, whole minutes rounded up ("Try again in a minute.", "Try again in
  5 minutes."). The token never reaches logs, state restoration or the
  pasteboard except through Copy. The code's other side is [S22]'s Use a
  Sign-In Code…. VoiceOver: the code reads as its characters one by one;
  the countdown is a static text whose value is read when focused, never
  announced on each tick; one announcement is posted when 30 seconds are
  left ("The sign-in code expires in 30 seconds.") and one when the code
  expires ("This code has expired."). Focus starts on Copy; Tab moves Copy,
  Get New Code (when shown), Done.
- Verify This Mac: a sheet with two large choice rows, "Use Another Device"
  and "Use Recovery Key", and a quiet "Reset Identity…" link leading to the
  destructive consent [S30].
- Recovery key: a grouped box holding the key in `recoveryKey` type in groups
  of four, Copy and Save to File… buttons, then a confirmation field asking
  for the last group.
- Key storage line (Privacy & Security's recovery row, member accounts only;
  guests have no secret storage): it reads `SecurityOverview.keyStorage`, the
  EI 1.26 verdict, never the default-key pointer alone. Each verdict gives one
  secondary-text line and at most one trailing push button, the way System
  Settings shows an account problem with its fix. Every status line in this
  group, here and under Key Backup, is a sentence ending with a period:
  - `consistent`: "Recovery is set up."
  - `noSecretStorage`: "Recovery isn't set up.", Set Up Recovery….
  - `crossSigningMissingFromSecretStorage`, `backupKeyMissingFromSecretStorage`:
    "Your recovery key doesn't hold all your keys yet.", Finish Setting Up…,
    which asks for the recovery key or passphrase and writes the held secrets.
  - `secretEncryptedWithNonDefaultKey`: "Some keys are stored under an older
    recovery key.", Update Recovery…, which asks for the current key, and the
    older key when this Mac does not hold the secret.
  - `secretAlsoEncryptedUnderOtherKeys`: "Copies of your keys are also stored
    under another key.", Remove Other Copies…, through the destructive consent
    [S30] that names the consequence: anyone holding the other key loses
    access to those copies.
  - `backupKeyMismatchesBackupVersion`, `backupUntrusted`: "Key backup can't
    be trusted on this Mac.", Enter Recovery Key…, with "Reset Key Backup…"
    as the quiet link beside it. This is the only place Reset Key Backup…
    appears, and only for these two verdicts: it runs `resetBackup` (EI 1.27)
    through the destructive consent [S30], which names the server's `count`
    of keys at risk (C73) and has Cancel as its default.
  - `publicKeysNotPublished`: "Setting up encryption didn't finish.", Finish
    Setting Up….
  - `privateKeysMismatchPublished`: "Your identity was reset on another
    device.", Verify This Mac….
  - `backupDisabledByPreference`: "Recovery is set up." (the verdict is
    reached only after every secret check has passed), no button and no
    warning; the Key Backup checkbox below is off.
  - `loading`: the rows disabled for at most one frame.
  After a repair the verdict is read again, and a next verdict shows its own
  line and fix. Keyboard and VoiceOver: the line is a static text element
  read before the button; the push button reads its title with the line as
  its hint ("Finish Setting Up…", hint "Your recovery key doesn't hold all
  your keys yet."); Reset Key Backup…, where present, is a separate element
  with the link role, after the button in Tab order. With Keyboard
  Navigation off, Tab skips both, as it skips push buttons in System
  Settings; VoiceOver reaches them either way.
- Key Backup (member accounts only; `room_keys` is not a guest endpoint): in
  the classic form a checkbox "Back up message keys" in Privacy & Security's
  encryption group, under the recovery row, as Messages Settings offers
  "Enable Messages in iCloud". A secondary help line under it comes from
  `KeyBackupStatus` ("Message keys are backed up to your server.", "Backing
  up… 120 keys left.", "Message keys aren't backed up."). The checkbox
  follows the stored `m.key_backup` preference (v1.19, EI 1.27): `enabled`
  checks it and `disabled` clears it. An unset preference (the spec lets the
  client decide, `end_to_end_encryption.md` "Server-side key backups") follows
  `KeyBackupStatus`, what Fabric actually does: checked only while Fabric
  backs up to a trusted current version, and otherwise (no version, an
  untrusted one, backup not running) unchecked with "Message keys aren't
  backed up.", so the box never claims a backup that is not happening.
  A stored `enabled` while Fabric is not backing up (no version, or an
  untrusted one) keeps the box checked, because the box shows the user's
  choice, and the help line still comes from `KeyBackupStatus` ("Message
  keys aren't backed up."). The key storage line above carries the problem
  and its fix wherever its verdict names one (`backupUntrusted` and
  `backupKeyMismatchesBackupVersion`, with Enter Recovery Key…); the
  checkbox row adds no warning or button of its own. Checking it runs `enableBackup` (with the
  recovery-key prompt when one is needed). Unchecking it shows an alert in the
  HIG order [S30]: "Turn Off Key Backup?", "Keys for new messages won't be
  saved to your server. Keys already backed up stay there, and you can turn
  backup on again at any time. Your other devices may also stop backing up.",
  Cancel and Turn Off; Turn Off runs `SecurityAction.disableBackup`, which
  writes `{"enabled": false}`. When another client wrote `enabled: false` the
  box is unchecked with the help line "Key backup was turned off on another
  device." While an operation runs the row shows a small spinner and is
  disabled. The row has no reset link; Reset Key Backup… belongs to the key
  storage line above.
- Devices (Settings > Accounts > account > Devices): rows of 44 pt with the
  device glyph (`laptopcomputer`, `desktopcomputer`, `iphone`) hierarchical,
  name, "This Mac" or "Last seen 2 days ago" in secondary, the seal trailing;
  selecting shows Rename… and Sign Out…. The list sits on the account's
  Devices tab; its OAuth sign-out, rename sheet and Get Sign-In Code…
  are in 3.24.3.

States: unverified (nothing shown anywhere for others); this Mac unverified
(first-run step, a Settings badge on Privacy & Security, one dismissible
footer line [C19]); verification failed or cancelled by the other side (the
failed step); the other person's server unreachable (Verify disabled with
the sentence). VoiceOver: the emoji step reads "Dog, Key, Guitar, Rocket,
Cactus, Pizza, Anchor"; focus starts on They Match. Motion: steps crossfade.

Checks: render of every `VerificationStep` (the comparison in both
selections, the no-supported-method prompt's content, the own-device
request line in both forms and every failed cause included);
`everySecurityActionReachesTypedTerminalUnderInjectedFailures` (UI part)
unchanged; card render; header line render; the checks for this section's
additions are in the W14.11 row of 4.3.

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
- Previews from links or the directory: the same intro and peek, with
  [C14]'s bar for an unjoined room (no Decline or Block). What that bar
  offers, Join, Ask to Join, Request sent or a caption, is [C14]'s join
  conditions; the room preview pane below says how the pane gets the facts.
- Room links (W14.3 routes them, CR-W14-24). A link to a room, by alias or
  room ID, clicked in a message or opened from outside Fabric, opens in the
  account it was clicked in (an outside link in the account the window
  shows). It shows the conversation at once when the account has joined it,
  the invite when it holds one, and otherwise this preview with its bar and
  no question: a link without `action` only names the room
  (`appendices.md`, Matrix URI scheme: "Lack of an `action` simply indicates
  that the URI is identifying a resource"). The preview opens with the
  link's `via` servers, and the bar's Join and Ask to Join use them. This
  replaces the join question that alias links ask today and that the A99
  repair (R020) gives room-ID links. Event links keep that repair's path
  (the join question, then the transcript at the event), because only a
  joined room can show the event.
- A `matrix:` room link with `action=join` asks at once. `appendices.md`:
  "The client should prompt for confirmation prior to joining the room, if
  the user isn't already part of the room". The link opens as above, and as
  soon as the preview has its first answer (or has failed) an `NSAlert` sheet
  on the window (3.30) asks the question the bar would answer. The sheet
  follows the same decision as the bar (`RoomPreviewAction`, the A35
  repair's join-rule rule, which [C14]'s join conditions define and the
  preview pane of W14.10 shows, CR-W14-22 and CR-W14-19), so a link never
  offers what the bar under it does not. The facts come from the
  stored room, the room summary (`GET
  /_matrix/client/v1/room_summary/{roomIdOrAlias}`, `room_summary.yaml`,
  requested under the preview pane's summary gate: a server that advertises
  v1.15 or later, or lists `im.nheko.summary`), the preview's
  peeked state, or a directory entry for the room that Fabric already holds
  (it carries `join_rule` but no `room_version`,
  `public_rooms_chunk.yaml`). The allowed rooms of a restricted rule come
  from the summary's `allowed_room_ids` or from the `allow` list of the
  stored or peeked `m.room.join_rules`; the account's own memberships say
  whether it has joined one. Room versions follow 3.15's version-features
  rule (W14.10, CR-W14-19): a version has knocking, restricted joins or
  `knock_restricted` only when v1.19 defines it with that feature (knocking 7
  to 12, restricted 8 to 12, `knock_restricted` 10 to 12). Versions are
  opaque strings, never compared by their digits, so "a version with
  knocking" below means exactly that list. A version that is read but that
  v1.19 does not define, such as `org.example.foo`, is known and has none of
  the features. A rule also needs the spec version that added it to be
  advertised in `GET /versions` by the account's server: `knock` v1.1
  (`knocking.yaml`: `POST /knock` was added in v1.1), `restricted` v1.2 and
  `knock_restricted` v1.3, as [C14]'s join conditions read them. On a server
  that does not advertise it, the rule takes the invitation row, as the bar
  shows the needs-an-invitation caption there. (Sign-in accepts only a server that
  advertises some v1.x version, ES 1.4.3 and `unsupportedVersions` of 1.2.4,
  so this fact fails only when a later read of `/versions` advertises less.)
  The first row that matches decides:

  | The room, as the account knows it | What the link does | Sheet buttons (default trailing) | Sent on the default button |
  |-----------------------------------|--------------------|----------------------------------|----------------------------|
  | Own membership `join` | opens the conversation at the live end; no sheet | none | nothing |
  | Own membership `invite` | the invite [S15] with 'Join "Climbing Club"?' over it | Cancel, Join | the invite's join |
  | Own membership `knock` (a request is pending) | the preview with its bar in the pending state ("Request sent", Cancel Request); no sheet | none | nothing; no second knock |
  | Own membership `ban` | the preview with the bar's banned caption; no sheet | none | nothing |
  | Own membership `leave` that ended a knock (someone refused the request) | the preview with the bar's "Your request to join wasn't accepted" and Ask Again where the knock conditions hold; no sheet | none | nothing |
  | The room's version, when known, is not among `m.room_versions`' available versions | the preview with the bar's room-version caption ("example.org can't join this conversation"); no sheet | none | nothing |
  | A guest account, a row below that gives Join, and a room whose guest access is known and not `can_join` | the preview with the bar's guest-access caption ("This conversation doesn't allow guests") and Create Account… ([C14]); no sheet | none | nothing |
  | A guest account and a room where a member would get the Ask to join sheet (a row below) | ES 1.4.7's "Needs a full account" sheet (3.22; W14.11 draws it): "Guest accounts can't ask to join conversations." | Not Now, Create Account… | nothing |
  | Join rule `public`, or no join rule known | 'Join "Climbing Club"?' | Cancel, Join | `POST /join/{roomIdOrAlias}` with the link's servers (a guest: `POST /rooms/{roomId}/join`, ES 1.4.7) |
  | `restricted` in a version with restricted joins, on a server that advertises v1.2 or later, and the account has joined a room its `allow` list names, or the list is not known | 'Join "Climbing Club"?' | Cancel, Join | `POST /join/{roomIdOrAlias}` with the link's servers |
  | `restricted` in a version with restricted joins, on a server that advertises v1.2 or later, and the account has joined none of the allowed rooms of a known, non-empty list | the preview with the bar's restricted caption ("Only members of Design Team can join this conversation"); no sheet | none | nothing |
  | `knock` in a version with knocking, on a server that advertises v1.1 or later, and the account may knock (`AccountCapabilities` `knock`) | 'Ask to join "Climbing Club"?' with a message field as the accessory, its placeholder "Add a message (optional)" as in the bar's request field ([C14]), since both send the knock's `reason` | Cancel, Ask to Join | `POST /knock/{roomIdOrAlias}` with the link's servers and the message as `reason`; the bar then shows its pending state |
  | `knock_restricted` in a version with `knock_restricted`, on a server that advertises v1.3 or later, and the account has joined an allowed room | 'Join "Climbing Club"?' (the bar under it offers Join alone, [C14]) | Cancel, Join | `POST /join/{roomIdOrAlias}` with the link's servers |
  | `knock_restricted` in a version with `knock_restricted`, on a server that advertises v1.3 or later, the account has joined none of the allowed rooms or the list is not known, and the account may knock | 'Ask to join "Climbing Club"?' with the message field | Cancel, Ask to Join | `POST /knock/{roomIdOrAlias}` as for `knock` |
  | A `knock`, `restricted` or `knock_restricted` rule whose room version could not be read at all (only a directory entry's `join_rule`: no summary, because the server advertises nothing from v1.15 and no `im.nheko.summary`, and no peek, because the room is not world-readable) | the rule's row above, read as if the version has the rule | as that row | as that row |
  | Join rule `invite` or `private`, a rule Fabric does not know, a `restricted` rule whose allow list is known and empty, or a knock or restricted rule in a known version without that feature (an older version, or one v1.19 does not define) or on a server that does not advertise the version that added the rule, and no invite held | the preview with the bar's needs-an-invitation caption ("You need an invitation to join this conversation", [C14]); no sheet | none | nothing |

  A rule with no known room version is trusted: the room's own server
  publishes `join_rule` from the room's current state, and a rule the
  version does not define needs a hand-written state event. Hiding Ask to
  Join on that guess would hide it from every knock room a server before
  v1.15 lists, so Fabric offers it and the server's refusal explains the
  rare case. The bar reads such a rule the same way (its "version unknown"
  rows). A version Fabric did read is never guessed at: an unrecognised one
  takes the invitation row, where the bar offers nothing either.

  Wording: the title names the room by its name, else its alias, else
  reads "Join this conversation?" ("Ask to join this conversation?"). The
  informative text holds up to three parts, in this order: the room's
  address and member count when known ("#climbing:example.org · 212
  people"); with more than one account signed in, the account the request
  goes from (new wording: "You're joining as @omar:example.org." on the Join
  sheet, "You're asking as @omar:example.org." on the Ask to join sheet);
  and on the Ask to join sheet only, "The people who manage it decide
  whether to let you in." The Join sheet over an invite follows the same
  order: the address and count, then the account line when more than one
  account is signed in. Cancel leaves the preview with its bar, so the user
  can still join from it. While the join runs, the bar reads "Joining…" with
  Join disabled (the only disabled state). A joined room then replaces the
  preview at the live end. A refused join or knock shows what [C14] shows
  for it (the [S21] wording under the bar, with Try Again where [C14] gives
  it), so a link and the bar never word one refusal two ways.
  When the sheet appears: only while the link's room is still the shown
  destination when its preview first answers. If the user selects another
  conversation, or opens another link, before then, the pending sheet is
  dropped, and the preview's bar stays the way to join if the user comes
  back. Opening the same link again while its sheet is up brings that sheet
  forward; opening another link while it is up ends it as Cancel would and
  follows the new link, so a second sheet never stacks. `action=join` on an
  event link or a person link is ignored, since the spec gives it meaning
  only on room links (the A98 repair, R111, still parses it there).
  `action=chat` is 3.17's.
  Servers: the link's `via` servers go with the join and the knock.
  `joining.yaml` and `knocking.yaml` add the `via` query parameter in v1.12
  (`x-addedInMatrixVersion`). Before it the parameter was `server_name`,
  which the v1.12 changelog deprecates (MSC4156) and the v1.14 changelog
  removes (MSC4213), so a server that advertises nothing from v1.12 needs
  `server_name`. FabricAPI's `JoinRoom` and its knock
  counterpart send only `via` today. Choosing the name from the advertised
  versions is an engine change this surface needs and W14.3 does not own
  (CR-W14-24 records it for the plan); until it lands, such a server ignores
  the servers and joins only rooms it can reach without them. This surface
  only passes the servers.
  Gating facts (owner decision 15): the account's own membership; the room's join
  rule read with its room version under the version-features rule above, or
  alone when the version could not be read; whether the account has joined a
  room the `allow` list names; the account's access (`AccountCapabilities`
  `joinRoom` and `knock`, and for a guest's join the room's guest access, ES
  1.4.7); the server's advertised versions: v1.1 for Ask to join (`POST
  /knock`), v1.15 or `im.nheko.summary` for the summary request and v1.12 for the servers'
  parameter name. Keyboard: on the Ask to join sheet the message field is
  the initial first responder (`initialFirstResponder`), so typing goes
  into it at once; Return presses Ask to Join from the field, Escape is
  Cancel, and Tab moves to the buttons. On the Join sheet Return is Join and
  Escape is Cancel. VoiceOver reads the sheet as a system alert.
- The bar's states and actions for invites and knocks, Block on an invite,
  and when Join and Ask to Join are offered are in [C14] (CR-W14-22):
  writing a request, Request sent with Cancel Request, not accepted with Ask
  Again, needs an invitation, a restricted room the user can't join yet, a
  room version the server doesn't offer, banned, a guest in a knock room,
  a guest where guests can't join.

States: loading preview (intro skeleton); preview failed (the [S21] wording
with Try Again); invite withdrawn ("This invitation was withdrawn." caption,
Remove); a link's join sheet over a loading preview never appears (it waits
for the preview's first answer or failure), nor over a destination the user
chose meanwhile. Checks: renders of an invite, a world-readable preview, a
knock; renders of every knock row of [C14]. W14.3 checks the links' routing
with the checks of 4.3: the destination and its intent, the row of the table
chosen (the sheet, or none), and the requests sent; it renders the two sheets
on its window, light and dark. What the preview draws under a link (the bar,
its captions, the guest line) comes from W14.10, W14.7 and W14.11, which
follow W14.3. So W14.10's checks open each no-sheet row from a
`matrix:…?action=join` link and find the bar's caption or pending state
(`joinLinkPreviewShowsTheBarItsSheetFollowed`) and render the Join and Ask to
join sheets over a preview, light and dark; W14.11 renders the guest sheet
opened from a link.

Room preview pane (W14.10 builds it over `RoomPreviewModel` in W14.3's
content-pane slot, from W14.5's room intro and preview rule [C23], its
transcript rows, and W14.7's bar [C14]; CR-W14-19). The pane owns how it
opens and closes, the peek, and its keyboard and VoiceOver. What the bar
offers is [C14]'s join conditions and rows alone: Join, Ask to Join and the
request field, Request sent with Cancel Request, Ask Again after a refused
request, and each caption, decided by the join rule, the allowed rooms, the
room's version against the server's `m.room_versions`, the spec version the
server advertises for that rule, and the account's access. The intro is
[C23]'s; [C23] takes its facts from this pane, so the summary gate and its
fallbacks are stated once, below. This section does not repeat [C14] or
[C23], so the pane, the directory rows, the space browser rows [S16] and a
link's join sheet (3.15) cannot drift from them.

- It opens from Browse Public Rooms' View [S16], from a matrix.to or
  `matrix:` room link and an alias link (`RoomLinks`), and from the
  directory's "Have an address?" field. A room the account has joined opens as
  the conversation instead. While the preview shows, no sidebar row is
  selected and the title chip names the room; Escape, Back or choosing a
  conversation closes it.
- The intro is [C23]'s preview: the summary when the summary gate allows it
  (the server advertises v1.15 or lists `im.nheko.summary`; the unstable
  path needs the FabricAPI repair CR-W14-26 names), otherwise the
  directory row that opened the pane or the peek's `initialSync` state. A
  guest reads the summary too, under the same gate, without its access
  token: ES 1.3.7 sends optional-token reads, `getRoomSummary` among them,
  with no token for a guest. `room_summary.yaml` lets a server answer a
  token-less read only for some rooms: "Servers MAY allow unauthenticated
  access to this API if at least one of the following conditions holds
  true", a join rule of `public`, `knock` or `knock_restricted`, or
  `world_readable` history. A room opened from View is world-readable. A
  room opened from a link or an address has no rule known before the read,
  so the read goes, and the server refuses it for a room outside those
  conditions. A guest sends no summary request for a room whose known facts
  already put it outside them (3.16's `restricted` rows that are not
  world-readable). A server may also refuse any token-less read
  (`M_MISSING_TOKEN`, 401 or 403). That refusal is the read's own failure, never a session problem,
  and the pane falls back as DC's guest table says: to the room's state
  through the listed `GET /rooms/{roomId}/state` (which a world-readable
  room answers), otherwise to the directory row that opened the pane. A
  full account whose summary fails takes the same fallbacks with its token.
- Peek (`room_previews.md`): in a room whose history visibility is
  `world_readable`, the transcript under the intro shows the recent messages
  of `initialSync`, dimmed to 60 percent and read-only (no message menu, no
  tapbacks, no hover). While the preview is open it keeps following the room
  through `GET /events` with the previous response's `end`: new messages
  appear at the bottom with no unread marks, no receipts and no
  notifications. Closing the preview stops following; no peek request leaves
  after the close. A room that is not world-readable, or a server that answers
  `initialSync` with `M_UNRECOGNIZED`, 404, 405 or `M_FORBIDDEN`, shows the
  intro alone with at most one line in 11 pt secondary under it, worded from
  the outcome [C14] gives the bar for the same facts: "Join to see messages"
  where the bar offers Join; "Ask to join to see messages" where it offers
  Ask to Join or Ask Again (the line [C23] names for a knock preview, drawn
  once, never beside a second line); and no line where the bar shows a
  caption or the pending "Request sent", since the bar already says why. Like
  [C23]'s line and [C14]'s captions it has no closing period. A peeked room
  shows no such line, because its messages are on screen. MAP §21's
  "Messages from this room aren't available right now" with Try Again stays
  for a server that does not answer.
- The facts the pane hands [C14]: the room version from the summary's
  `room_version`, or else from the `m.room.create` event of the peek's
  state; the allowed rooms from the summary's `allowed_room_ids`, or else
  from the peeked `m.room.join_rules` `allow` list. When neither source gives
  one (a server outside the summary gate, a refused summary, a room that is
  not world-readable), the fact is unknown and [C14] treats it as its join
  conditions say. For a guest the pane also hands [C14] the room's guest
  access, from these sources in this order, the first that answers
  deciding: the peeked `m.room.guest_access` (a value other than `can_join`,
  or a state that holds no such event, means guests can't join); the
  summary's `guest_can_join`; the `guest_can_join` of the directory entry
  that opened the pane (a required field of `public_rooms_chunk.yaml`); a
  left room's own stored `m.room.guest_access`, read as the peeked one.
  Each of these is known guest access, so a room whose source says guests
  can't join shows [C14]'s "This conversation doesn't allow guests" with
  Create Account… in the pane and in its directory row alike (3.16). Only
  with none of them is guest access unknown, and then Join stays, as [C14]
  says. [C14]'s Guests paragraph takes this same list and order, and reads
  the summary and the directory without the guest's token rather than
  saying a guest's token reaches neither; W14.7 makes that change under
  CR-W14-19, with its `guestJoinFollowsGuestAccess` (4.5).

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
history on a server that answers `initialSync`; the summary is read under
the pane's summary gate (v1.15 or `im.nheko.summary`) for every account, a
guest's without its token (ES 1.3.7) and never for a room whose known facts
rule out a token-less answer under `room_summary.yaml` (a `restricted` room
that is not world-readable). The line under a peekless intro
follows the bar's outcome. Everything on the bar follows [C14].

Keyboard: the bar's keys are [C14]'s; Escape closes the preview when the bar
has no request field open. VoiceOver: the dimmed transcript is a group named
"Preview of Climbing Club"; its messages read as usual and offer no actions.

Checks (W14.10): `viewWorldReadableRoomPeeksWithoutJoining` (production
composition: View builds `RoomPreviewModel` from `DirectoryReaderPreviews`,
the recent events show and the account's membership stays absent);
`worldReadablePreviewShowsDimmedLivePeek` (nio posts while the preview is
open and the message appears with no unread mark); `closingPreviewStopsFollowing`;
`previewOfARoomThatIsNotWorldReadableShowsNoPeek` (no `initialSync` peek
rows; the line under the intro follows the bar: a `public` room reads "Join
to see messages", a version 7 `knock` room "Ask to join to see messages"
and only that one line, a room with a pending request, an `invite` room, a
banned user, a `restricted` room whose allowed rooms the account is not in
and a room whose version `m.room_versions` lacks show no line; no line ends
with a period); `previewFromLinkOffersJoinOnly` (a public room whose history
is not world-readable, opened from a matrix.to link: Join alone, no peek,
"Join to see messages");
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
`guestPreviewReadsTheSummaryWithoutItsToken` (a guest account on a server
that advertises v1.15, `tokenlessReads: .allowed`: the pane opens from a
link, and the `/room_summary` request carries no `Authorization` header and
no `access_token`; a `public` room whose summary says `guest_can_join`
false shows [C14]'s "This conversation doesn't allow guests" with Create
Account…; the proxy then answers the summary 401 `M_MISSING_TOKEN`, and
again 403: for a world-readable room the pane reads `GET
/rooms/{roomId}/state` with the guest's token and the bar shows [C14]'s row
for the state's facts, for a room that is not world-readable the row for
unknown facts, and the account stays signed in with no session error);
renders of a preview, a peek and a guest's preview (the bar's rows are
W14.7's renders).

### 3.16 Public rooms and space browser

No Messages counterpart; App Store's search list (MAP §16) [R].

- Sheet 560 × 600 (SwiftUI): title "Browse Public Rooms"; a search field and
  a server pop-up ("on example.org", recent servers, Other…); a list of rows:
  40 pt avatar, name in 13 semibold, topic in one line of 12 secondary, member
  count in 11 secondary, and at the trailing end what [C14] offers for the
  room (the additions below), with View before it for a world-readable room
  (View opens the preview and closes the sheet); "Load More"
  at the end; an address field "Have an address?" with Open at the bottom;
  Done as the default button.
- Space browser: the same list grouped by subspace, each row with [C14]'s
  outcome as above, and Join All in the footer, which joins only the rows
  that offer Join (the additions below); per-row states Joined (`checkmark`), Queued ("Will
  join shortly"), Failed (reason in `failure` only when the join was refused,
  otherwise secondary).

States: loading (skeleton rows); empty ("No Public Rooms on example.org");
remote server unreachable ("matrix.org isn't responding." with Try Again);
offline ("Browsing public rooms needs a connection." with the list disabled);
a guest's refused directory ("example.org doesn't show its room directory to
guests." with Create Account…, the additions below).
Checks: renders; federation wording.

Additions (W14.10, CR-W14-19):

- Join rule per row (the headless `DirectoryJoinAction`): a row offers what
  [C14]'s join conditions give the preview bar for the same room, account
  and server, in [C14]'s words, so a room never offers one thing in its row
  and another in its preview. The row's outcome is one of:
  - Join.
  - Ask to Join, which opens a popover anchored to the button holding
    [C14]'s request field ("Add a message (optional)") and Send Request.
  - A pending request: "Request sent" as a third line in 11 pt secondary
    under the topic, with Cancel Request as a small push button.
  - A refused request: [C14]'s caption "Your request to join wasn't
    accepted" as that third line, with Ask Again as the button while
    [C14]'s knock conditions still hold. When [C14] withdraws Ask Again (the
    room turned invite-only, or the account is a guest), the row shows the
    caption [C14] puts in its place instead.
  - A guest's caption with its button: "Guest accounts can't ask to join"
    (a knock row) or "This conversation doesn't allow guests" (a row that
    would give Join, in a room whose guest access is known and not
    `can_join`), each as the third line with Create Account… as the button.
  - A caption alone, as the third line with no button: "You need an
    invitation to join this conversation", "Only members of Fabric Team can
    join this conversation", "example.org can't join this conversation",
    "You're banned from this conversation".
  A world-readable room's row (the chunk's `world_readable`) also shows
  View before that outcome, whatever the outcome is, Join, Ask to Join, Ask
  Again, Request sent or a caption, because the pane peeks every
  world-readable room; a row that is not world-readable has no View. A
  request that fails shows [C14]'s outcome, the [S21] wording under the row
  with Try Again. The account's own membership (a pending knock, a ban, a
  refused knock) comes from Fabric's store, as for the bar.
- The facts for a directory row: the chunk's `join_rule`; a chunk without
  one (a server before v1.1, where the field begins, or the field omitted)
  is `public`, because `public_rooms_chunk.yaml` says such a room "is
  assumed to be `public`". The chunk carries no room version and no allowed
  rooms, so for `knock`, `restricted` and `knock_restricted` rows only
  (they are few) Fabric reads the room summary as each row comes into view,
  under the pane's summary gate (the server advertises v1.15 or lists
  `im.nheko.summary`). A guest's read goes without its token (3.15, ES
  1.3.7), so a guest reads it only for the rows `room_summary.yaml` lets a
  server answer without one: `knock` and `knock_restricted` rows, and a
  `restricted` row whose chunk says `world_readable`. A guest's
  `restricted` row that is not world-readable sends no summary request; its
  facts stay unknown, and it shows [C14]'s outcome for unknown facts at
  once, enabled, with no waiting state. For a guest, the chunk's `guest_can_join` (a required field) is known guest
  access, so a row that would give Join to a room whose chunk says `false`
  shows "This conversation doesn't allow guests" with Create Account…, as
  the room's preview does (3.15). While that read
  is out, the row shows the button the rule gives with unknown facts (Ask to
  Join for `knock` and `knock_restricted`, Join for `restricted`) disabled,
  a temporary state; when it answers, the row shows [C14]'s outcome for the
  summary's `room_version` and `allowed_room_ids`; when it fails, or when no
  summary is read, the facts stay unknown and the row shows [C14]'s outcome
  for unknown facts, enabled. A `public` row reads no summary, so its version
  is unknown and [C14] skips the room-version row for it.
- A guest's directory (ES 1.4.7's Finding row, ES 1.3.7). The list is `GET
  /publicRooms` sent without the guest's token, and Load More pages it with
  `since`. The search field is absent for a guest: search terms need `POST
  /publicRooms` with its `filter`, which is not on `guest_access.md`'s list,
  `GET /publicRooms` takes no filter, and ES 1.4.7 puts directory search
  terms under "Needs a full account". A field that exists only for that is
  left out under 3.15's guest rule; the server pop-up stays, alone at the
  trailing end of the header. When the server refuses the token-less list
  (`M_MISSING_TOKEN`, 401 or 403), the list area shows ES 1.3.7's sentence
  "example.org doesn't show its room directory to guests." in [C21]'s text
  style with Create Account… (3.22's upgrade, W14.11) as a small push
  button under it. The sentence names the account's server, which refused
  the read, whichever directory the pop-up chose. The "Have an address?"
  field stays, because links, aliases and previews still join, and the
  refusal is the read's own, never a session problem. A default tuwunel
  refuses the token-less directory (EI T6), so this is what most guests
  see. The space browser is not a guest's: ES 1.4.7 puts space browsing
  under "Needs a full account", and W14.8 leaves Browse Conversations out
  of a guest's Space Info, so the guest captions in these rows are
  directory rows' alone.
- Space browser rows read the hierarchy chunk, which carries `join_rule`,
  and from v1.15 also `room_version` and `allowed_room_ids`
  (`space_hierarchy.yaml`), so no summary is read and every row, `public`
  ones included, gets [C14]'s room-version caption when its version is not
  among `m.room_versions`. The usual allowed room is the space being
  browsed, so a `restricted` or `knock_restricted` child offers its members
  Join. On a server before v1.15, whose chunk lacks those fields, the facts
  are unknown and the rows follow [C14] for unknown facts, as directory rows
  do. The per-row states gain "Request sent".
- Join All (space browser footer) joins only the rows whose [C14] outcome
  is Join, each with the `via` servers of its `m.space.child`. It never
  knocks, and it sends no `/join` for a row that shows Ask to Join, Ask
  Again, Request sent or a caption; those rows keep their outcome, which
  already says why. Today's `SpaceExplorerModel` queues every unjoined child
  (`Sources/FabricUI/Forms/Rooms/SpaceExplorerModel.swift:186-192`), so
  W14.10 changes it to take the rows `DirectoryJoinAction` gives Join. Join
  All is absent when no row offers Join. While the browser is still reading
  the rows' facts (a hierarchy page loading, or `/capabilities` not yet
  read), it is drawn disabled, the same temporary state as a waiting row,
  and it joins the rows that offer Join when it is pressed. Joined rows then
  take the per-row states above.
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
against `m.room_versions`, the allowed rooms and the account's access (for
a guest, the guest access the chunk or summary gives). View appears only
for a world-readable room. Join All joins only rows that offer Join and is
absent when none does. The row's summary read happens only under the
pane's summary gate, a guest's without its token and only for `knock`,
`knock_restricted` and world-readable `restricted` rows. For a guest the
search field is absent (search terms need a full account, ES 1.4.7), the
list is read without the token and its refusal shows the guest sentence
with Create Account…, and the space browser is not reached.
The Networks section appears only when `GET /thirdparty/protocols` lists at
least one protocol, only for the account's own server, and never for a guest
(`AccountAction.thirdPartyLookup`; a section that exists only for this, so
it is left out, 3.15). Find a Channel… appears only while a protocol
instance is chosen; with Matrix or All Networks chosen, or no Networks
section, it is absent.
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
and a space browser row can reach, the row's button or caption has the
same title or text as the bar of the same room's preview for the same
account and server; a refused request's row shows the caption with Ask
Again, and after the room turns invite-only the needs-an-invitation
caption alone; the guest cases, the guest-access caption and "Guest
accounts can't ask to join", run on directory rows only, because a guest
never opens the space browser);
`directoryRowShowsViewOnlyForWorldReadableRooms` (world-readable `public`,
`knock` and `invite` rooms show View beside Join, beside Ask to Join and
beside the needs-an-invitation caption; the same rooms with `shared`
history show no View); `directoryKnockRowFollowsTheSummaryVersion` (v1.15 proxy: a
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
`guestDirectoryRowsReadTheSummaryWithoutItsToken` (a guest account on a
v1.15 server, `tokenlessReads: .allowed`: a `knock` row, a
`knock_restricted` row and a world-readable `restricted` row read
`/room_summary` with no `Authorization` header and no `access_token` and
show [C14]'s rows for its facts, the knock row [C14]'s guest caption with
Create Account…; a `restricted` row whose chunk says `world_readable`
false sends no `/room_summary` request at all and shows [C14]'s outcome
for unknown facts at once, enabled, never drawn waiting; a `public` row
whose chunk says `guest_can_join` false shows "This conversation doesn't
allow guests" with Create Account…, and its preview's bar shows the same,
while one whose chunk says true offers Join; with the proxy refusing the
token-less summary 401 `M_MISSING_TOKEN`, the rows that read it show
[C14]'s outcome for unknown facts, enabled, and the account stays signed
in); `guestDirectoryHasNoSearchField` (production sheet over a guest
account, `tokenlessReads: .allowed`: no search field and the server pop-up
present, the list comes from a `GET /publicRooms` with no `Authorization`
header, Load More sends `since`, and no `POST /publicRooms` leaves; a full
account's sheet on the same server has the field and its search sends the
`filter`); `guestDirectoryRefusedShowsTheGuestSentence` (a guest account on
`tokenlessReads: .serverDefaults`, where tuwunel refuses the token-less
directory: the list area reads "example.org doesn't show its room directory
to guests." with Create Account…, which opens W14.11's upgrade; the "Have
an address?" field still opens a room's preview; the account stays signed
in with no session error; renders light and dark);
`joinAllJoinsOnlyRowsThatOfferJoin` (production window over tuwunel behind
a proxy whose `m.room_versions` lacks 10: a space holding a `public`
child, a version 7 `knock` child, an `invite` child and a version 10
`public` child; Join All sends `/join` for the first child only, no
`/knock` leaves, and the other rows keep Ask to Join and their captions; a
space holding only the `knock` and `invite` children shows no Join All;
while the hierarchy page is held by the proxy, Join All is drawn disabled);
`restrictedSpaceBrowserRowJoinsOnlyFromAnAllowedRoom` (a child restricted
to the browsed space offers Join; one restricted to a space the account is
not in shows "Only members of Fabric Team can join this conversation" and sends no
`/join`); `knockRestrictedSpaceBrowserRowOffersJoinToMembers` (Join alone,
no Ask to Join, for a member of the browsed space);
`spaceBrowserRowsWithoutVersionFallBackBeforeV1_15` (the proxy advertises
v1.14 and strips `room_version` and `allowed_room_ids` from the hierarchy
chunk: the rows show [C14]'s outcomes for unknown facts, no room-version
caption, and no `/room_summary` request leaves);
`networkPopUpScopesTheDirectory` (FixtureHTTP appservice: choosing the
instance sends `third_party_instance_id` and shows Find a Channel…; with
Matrix and with All Networks chosen there is no Find a Channel…);
`networksSectionAbsentWithoutBridges`
(an instance with no appservice: no Networks section, no third-party request
beyond the protocols read); `networksAndFindOnAnotherNetworkAbsentForAGuest`
(a guest on the FixtureHTTP appservice instance: no Networks section, no Find
on Another Network…, no `/thirdparty` request); `findAChannelUsesProtocolFields`
(a value failing its `regexp` shows the help text with no red, `ColourAudit`
finds none, and Find stays disabled);
`addConversationsToSpaceAppearsInTheBrowser` and `removeFromSpaceDropsTheRow`
(production window over tuwunel); `spaceManagementAbsentWithoutPower`;
renders of a knock row, a waiting row, a needs-an-invitation row, a
restricted row with its caption, a room-version row, a refused request's
row with Ask Again, a guest's guest-access row, a world-readable knock row
with View, a space browser footer with Join All, the network pop-up,
Find a Channel with a failing field, Add Conversations, a guest's sheet
without the search field and a guest's refused directory.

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
    address, checked as Settings' Other… sheet checks it, 3.24.4) and Don't
    Use. The
    answer is stored in `m.identity_server` account data, so the account's
    other clients follow it; Settings > Accounts changes it later (W14.9).
    With no recommendation, the sheet offers Choose Another… and Don't Use.
  - A server that offers only `none` lookups (its `/hash_details`
    `algorithms` lists no `sha256`) opens the shared unhashed-lookup sheet
    (3.24.4) before the first lookup through it, whether it was just chosen
    or is the account's stored server: "Send Addresses Without Hashing?"
    with the line "vector.im receives addresses without hashing.", Cancel
    (default) and Continue. Lookups run only after Continue, which is kept
    per account and server on this Mac; Cancel sends nothing and leaves the
    token grey.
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
identity server and terms sheets Return is the default button. In the terms
sheet Escape is Not Now. In the identity server sheet Escape changes
nothing, as the HIG asks of Escape: it closes the sheet without an answer,
writes nothing to `m.identity_server`, runs no lookup, leaves the token grey
with no help text, and the sheet asks again at the next email or phone
token. Don't Use writes `base_url: null` for the account on every client
(3.24.4), so only a click chooses it, never a key. VoiceOver: an email suggestion reads "Invite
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
`identityServerSheetEscapeWritesNothing` (Escape on the sheet: no
`m.identity_server` write, no lookup, the token grey, and the next email
token opens the sheet again; Don't Use clicked then writes `base_url`
null); `identityTermsAreAskedOnce` (the terms sheet's default button reads Agree);
`noneOnlyLookupWarnsAndWaits` (the shared unhashed-lookup sheet of 3.24.4: no lookup before Continue, for a just-chosen and for a stored server);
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
identity server sheet, the unhashed-lookup sheet, the terms sheet, a guest's phone token, and Find on Another Network.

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

Guest state writes, stated once for every row here: a guest makes each
state write of this section (Remove Photo, the name, the topic, the Address
pop-up and Alternative Addresses, guest access, permissions and roles, the
server ACL, the policy server, Unban, which DC's guest table sends as a
member state write, and a pack's −, or an edit that adds no image) through
`PUT /rooms/{roomId}/state`, which `guest_access.md` lists from v1.2. ES
1.4.3 signs a guest in only on a server that advertises v1.2 or later, so
the gate holds for every signed-in guest; if a later `/versions` read
advertises less, each such row is read-only for the guest, as it is without
power. No row below repeats this gate.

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
  result sentence in the sheet's footer with Try Again, except
  `M_USER_LIMIT_EXCEEDED` (a storage quota is its spec's first example),
  which shows [S21]'s account-limit line there instead, with Learn More and
  no Try Again (3.21).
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
    on any server and for anyone (owner decision 15: display of received content
    never depends on the gates); Set… and Remove are the gated part. A policy
    event missing `via` or `public_keys.ed25519` shows "None", since the
    spec says the room then uses no policy server. When the `via` server has
    no joined member in the room, the spec says the room does not use it
    either: the row shows the server's name followed by "Not in use" in
    secondary, with the help tag "No one from policy.example.org has joined
    this conversation, so it checks nothing." Fabric never writes a `via`
    without a joined user, so this row shows only a received value, or one
    whose server's users have since left.
    Set… opens a small sheet with a "Server name" field and Cancel. Use
    Server is offered only for a server that has a user joined to the
    conversation (a joined member whose user ID's server name is the typed
    name): `m.room.policy.yaml` says of `via` "MUST have a joined user in
    the room", and `policy_servers.md` says a room whose `via` server has
    no joined user does not use a policy server. For such a server, Fabric
    reads `https://<name>/.well-known/matrix/policy_server` and shows the
    `ed25519` key in monospaced secondary under the field, with the footer
    "Every message in this conversation will be checked by policy.example.org
    before others receive it." and Use Server beside Cancel, drawn disabled
    while the read is out (a temporary state). For a server with no joined
    user, the sheet reads nothing and sends nothing: in place of the key,
    the footer and Use Server it shows "Someone from policy.example.org
    needs to join this conversation first." in 11 pt secondary, with Cancel
    alone (owner decision 15: what the room's facts do not allow is not
    shown, and the sentence says why). If a user of that server joins while
    the sheet is open, the sheet reads the well-known and Use Server
    appears. A failed read, or a response without `public_keys.ed25519`,
    shows "policy.example.org doesn't offer a policy server." under the
    field, and Use Server stays disabled until the name changes, as a field
    that fails its format keeps Find disabled in 3.16. Use Server writes `m.room.policy`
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
  CR-W14-22). In an encrypted room the section's footer reads "Pack images
  aren't encrypted, so your server can see them." in 11 pt secondary with a
  leading `lock.open`, as `image_packs.md` asks clients to warn, in the
  sentence shape of W14.7's sticker picker footer ("Stickers aren't
  encrypted, so your server can see them.", [C13]). Edit… and + open a sheet 600 pt wide
  laid out like System Settings > Keyboard > Text Replacements, with the
  same footer under its table in an encrypted room:
  - Name, the pack photo (Choose Photo…, Remove) and "Use as:" checkboxes
    Emoji and Stickers (`usage`). At least one stays checked: while only one
    is checked it is disabled, since an empty `usage` would mean every
    usage (`m.room.image_pack.yaml`: "If absent or empty, all usage types
    are assumed"). With both checked Save writes no `usage`; with one,
    `usage` holds `emoticon` or `sticker` alone. A received pack with no or
    an empty `usage` shows both checked;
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
    duplicated, uploads new images and a new pack photo, then writes the
    pack's state event. A failed upload or write shows the `RoomCopy` result
    sentence under the table with Try Again, except `M_USER_LIMIT_EXCEEDED`,
    which shows [S21]'s account-limit line there, with Learn More and no Try
    Again (3.21); the sheet stays open with the edits kept.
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
| Every state-write row, for a guest | the row's own gate, and a server that advertises v1.2 or later (`PUT /rooms/{roomId}/state` on `guest_access.md`'s list, the guest state-write rule above) | read-only, as without power |
| Address pop-up | power for `m.room.canonical_alias` (the pop-up reads only the room's own state and writes `m.room.canonical_alias`, so a guest may use it, under the guest state-write rule above) | read-only row |
| Edit Addresses… | a full account: its lists read `GET /rooms/{roomId}/aliases` and write the directory routes, which are not on `guest_access.md`'s list | a guest: absent |
| Alternative Addresses +/− | power for `m.room.canonical_alias` | read-only list |
| All Addresses on example.org | the server answers `GET /rooms/{roomId}/aliases` | the disclosure is absent |
| Its + and − | creating or deleting an alias needs no power in the room (`directory.yaml`); the server alone decides who may, and its refusal shows under the field. This is the spec's own gate, not a product choice | none (the sheet is a full account's) |
| Visible in the Room Directory | a full account and the server answering the visibility read; editable with power for `m.room.canonical_alias` (a product choice: the spec leaves the permission to the server, and this is the room power that governs addresses) | without that power: the switch shows the read state, read-only, with the section footer; absent when the read fails or returns an error; a guest: absent |
| Who can join choices | the room's version and the advertised spec version by 3.15's version features, and a joined space for the space-naming rules | the choice is absent |
| "Newer join options need a room upgrade." | Upgrade Room… is offered to the user and lists a version with a rule the room's version lacks | absent |
| Permissions and Roles pop-ups | power for `m.room.power_levels`, capped at the user's level; version 12 creators fixed | read-only |
| Unban, per banned person | power at or above both `ban` and `kick`, and the person's power below the user's (auth rules 4.5.3 and 4.5.4, through `RoomCapabilities`) | the button is absent on that row |
| Blocked Servers +/−, Allowed Servers +/−, IP switch | power for `m.room.server_acl` | read-only |
| Policy Server Set… and Remove | the server advertises v1.18 or later (`policy_servers.md`, `getWellknownPolicy`) and power for `m.room.policy`; no room version restricts it. Use Server in the Set… sheet also needs a user of the typed server joined to the conversation (`m.room.policy.yaml`: `via` "MUST have a joined user in the room") | Set… and Remove absent; a received `m.room.policy` still shows read-only, and with none the row is absent on an older server. Without a joined user of the typed server, the sheet shows "Someone from policy.example.org needs to join this conversation first." in place of Use Server and writes nothing; a received value whose server has no joined user reads "Not in use" |
| Stickers and Emoji +, −, Edit… | power for `m.room.image_pack`. `image_packs.md` was added in v1.19, but no advertised version gates it, on purpose: the write is a plain state event that every server stores and serves (`room_state.yaml`), only clients read it, and so it works on a server that advertises less (owner decision 15 gates on what works, not on the module's added-in) | read-only list |
| A pack's image + and its pack photo's Choose Photo… | the editor is open | a guest: explains (both upload) |
| "Use as:" checkboxes | always; the only checked box is disabled, so `usage` is never written empty | none |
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
`directorySwitchReadOnlyWithoutAliasPower` (a member below the
`m.room.canonical_alias` level sees the switch in the state the visibility
read gave, read-only with the footer, and no `PUT /directory/list/room`
leaves);
`directorySwitchAbsentWhenVisibilityUnreadable` (the proxy fails
`GET /directory/list/room/{roomId}` with 500 and with 404: no switch, no
`PUT`); `addressesSheetAndDirectoryAbsentForAGuest` (a guest with
canonical-alias power: the Address pop-up writes `m.room.canonical_alias`
on a v1.2 server; no Edit Addresses…, no directory switch, and no directory
request leaves); `guestStateWritesFollowTheV1_2Gate` (a guest with state
power on a v1.2 server writes the name, Remove Photo and a permission
through `PUT /rooms/{roomId}/state`; once the proxy's `/versions` advertises
only v1.1, the Address pop-up, the name, the Edit button and the
Permissions pop-ups are read-only and no state write leaves);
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
pending choice, and in the read-only state for a member below the
`m.room.history_visibility` level, following the room's setting); `permissionsPopUpsWritePowerLevels`;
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
typed server has a user joined to the room, and its well-known response
carries `ed25519` and a second algorithm: the sheet shows the `ed25519` key, and the written `m.room.policy` holds `via` and
the whole `public_keys` object with both keys);
`policyServerWithoutAJoinedMemberReadsNotInUse` (an `m.room.policy` whose
`via` server has no joined member, written by nio: the name with "Not in
use"; once a user of that server joins, the name alone; in the Set… sheet,
a server with no joined member shows "Someone from policy.example.org needs
to join this conversation first." with Cancel alone, no Use Server, no
well-known request and no `m.room.policy` write; when a user of that
server then joins, the sheet reads the well-known and offers Use Server);
`policyServerControlsAbsentBeforeV1_18` (the proxy advertises v1.17: Set…
and Remove absent, a room already carrying `m.room.policy` still shows its
server read-only, and a room without one shows no row);
`imagePackEditorRejectsInvalidShortcodes` (the help text and triangle show
and Save stays disabled, and `ColourAudit` finds no red);
`savingAPackWritesImagePackState` (production composition; with Emoji
alone checked the written pack's `usage` is `["emoticon"]`, with both
checked no `usage` is written, the only checked box is disabled so `usage`
is never empty, and a received pack with an empty `usage` opens with both
checked); `packEncryptionNoticeOnlyInEncryptedRooms` (the section and
editor footers read "Pack images aren't encrypted, so your server can see
them." in an encrypted room, neither shows in an unencrypted one);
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
server (settable, not in use, read-only on a v1.17 server, and the Set…
sheet for a server with no joined user), Stickers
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

Server and account facts (CR-W14-25). Each names the fact that gates it
(owner decision 15); none is drawn without that fact. "example.org" stands
for the account's server name, "@you:example.org" for its user ID.

- Contact links in these cards and states. An administrator contact the
  server sends (`admin_contact`) becomes a "Contact Administrator…" button
  only when it is a `mailto:` or `https:` URI; the button opens it through
  `NSWorkspace.open`. Any other value is shown as selectable secondary text
  ("Administrator: …") with no button. Where the card names no contact and
  the account's support document lists a contact or a support page
  (`supportOffer` `offered`, [S30]; not for `unknown`), the button is
  "Contact Server Support…", which opens that sheet. Neither
  button is drawn when neither fact exists; nothing is disabled for want of
  a contact.
- Active server notice (`serverNotice(active)`, from W3.4's active-notices
  read). Gating fact: a room of the account tagged `m.server_notice` whose
  `m.room.pinned_events` lists an `m.server_notice` message sent in that room
  (`server_notices.md`, client behaviour). A server notice anywhere else is
  ignored, as the spec requires. The spec shows such a notice "through
  special UI and not through the normal pinned events interface", so W14.8
  leaves it out of Details > Pinned Messages and its count ([S13],
  CR-W14-21); a pinned ordinary message in that room stays there. The notice is a tier-3 [C20]
  card: the title "Message from example.org", the notice's `body` as the
  secondary text (three lines at most, truncated; the whole text is in the
  conversation), then Contact Administrator… (only with an `admin_contact`,
  by the rule above) and Show Notice (the trailing, primary button, with no
  key equivalent: an inline card never takes Return from the composer). Show
  Notice opens the server notices conversation at the event, which flashes
  in `searchFlash` as a message reached from a link does. The notice's
  `server_notice_type` decides the rest:
  - `m.server_notice.usage_limit_reached` (the server is refusing
    something): `exclamationmark.triangle.fill` multicolour. With
    `limit_type` `monthly_active_user` the text reads "example.org has
    reached its limit of monthly users. New connections are refused until an
    administrator raises it." in place of the body; any other limit shows the
    body. Not dismissible while the notice stays pinned.
  - Any other type (an announcement): `info.circle.fill` in
    `secondaryLabelColor`, the body, and dismissible; dismissing hides that
    notice (by event ID) until another notice is pinned.
  With several active notices the card shows a usage-limit notice before any
  announcement, then the newest by `origin_server_ts`, and a last secondary
  line "and 1 more notice" ("and 2 more notices"). A card fades out when its
  notice is unpinned. The notices' place among the account's other tier-3
  facts is the ranking below.
- Resource limit (`delivery(.resourceLimited(adminContact:, message:))`, the
  `DeliveryProblem` the W6.1 repair adds). Gating fact: the server answered a
  request of the account with `M_RESOURCE_LIMIT_EXCEEDED` (DC 6.3). The spec
  says the error "will appear on routes which attempt to modify state" of any
  kind, and the fact does not record which, so the wording names none. A
  tier-3 card: `exclamationmark.triangle.fill` multicolour, the title
  "example.org has reached a usage limit", the body "example.org may refuse
  messages and other changes from @you:example.org until an administrator
  raises the limit.", and, when the error carries one, a second line
  "example.org says: “…”" with the server's `error` text, as Mail quotes a
  server's reply; then the contact by the rule above.
  - Clearing: W6.1 clears the fact, and the card fades out, when a later
    state-changing request of the account succeeds: the sync engine's own
    retry under the `maintenance` profile when `/sync` was refused (DC 6.3),
    a new send, Try Again on a refused message, or any other change.
    Messages the limit refused stay Not Delivered with their reason [S12].
  - Dismissing: while the sync engine's `maintenance` retry waits on the
    limit, the card has no close button, because that retry clears it by
    itself. Otherwise nothing retries without the user, so the card is
    dismissible; dismissed, it stays away until the server refuses another
    request with `M_RESOURCE_LIMIT_EXCEEDED`.
- Ranking. The one-card rule of MAP §20 holds across these facts. The
  account's tier-3 card is, in this order: a health card of MAP §20's other
  tier-3 rows; the suspended card; the resource-limit card; a server notice.
  A dismissed card no longer ranks. Each fact below the shown card becomes a
  tier-2 [C19] line with its title and one button ("Your account is
  suspended" with Contact Server Support… by the rule above, while not
  dismissed; "Message from example.org" with Show Notice; "example.org has
  reached a usage limit" with Contact Administrator… when the error names a
  contact). One pair merges
  instead of ranking: when a pinned `m.server_notice.usage_limit_reached`
  notice and a resource limit are both active, they are the same limit, so
  the notice's card stands for both, in the resource limit's place, and no
  resource-limit card or line is drawn. It keeps the notice's text and takes
  the error's `admin_contact` for Contact Administrator… when the notice has
  none. When the notice is unpinned while the limit holds, the resource-limit
  card returns.
- Locked account (`session(.restricted(.locked))`). Gating fact: the server
  answered a request of the account with `401 M_USER_LOCKED` (account
  locking, v1.12), which W12.1's repair reports to `RestrictionBoard`. The
  spec asks clients to hide the normal interface while the lock applies, so
  this is not a card: the main window shows the account's locked state in
  place of its list and transcript. The shell switches to it ([S3] States,
  W14.3); the two views are W14.13's.
  - Sidebar: the [C21] symbol state with `lock.fill`, "Account Locked" and
    "Ask your server's administrator to unlock it." in place of the
    conversation list, pinned grid and search field. No row is drawn, so no
    name or preview of the account shows.
  - Transcript pane: the [C21] text-only state, title "Your Account Is
    Locked", body "example.org has locked @you:example.org. Your
    conversations and keys stay on this Mac and return when the lock is
    lifted.", the server's reason as "example.org says: “…”" when the error
    carries one, and Contact Server Support… as a small push button when the
    account's support document lists a contact or a support page
    (`supportOffer` `offered`, [S30]). The spec lets clients use server
    contact discovery to appeal a lock, and the document is not a
    client-server request, so the lock does not refuse it. For `unknown` and
    `absent` the pane has no button; while the offer is `unknown`, Help >
    Contact Server Support… stays the way in, and the pane gains the button
    when a read finds a contact or a support page.
  - No composer, no title chip, and no Sign In Again: signing in again cannot
    lift a lock (ES 1.4.5). The toolbar is the "No conversation selected"
    toolbar with Compose disabled, and File > New Message, New Group or
    Room…, Create Space… and Browse Public Rooms… are disabled while the lock
    holds (a temporary state). The Filter menu's scopes and filters, their
    View menu items, and Edit > Find's Search ⌘F, Find in Conversation,
    Find Next and Find Previous are disabled too, because the search field
    and transcript they act on are not drawn; ⌘F does nothing. Only the
    Filter menu's accounts section works [S19]; other accounts are
    unaffected.
  - Settings > Accounts keeps the account's form. Sign Out… and, where
    3.24.1 draws it, Sign Out of All Devices… work, because the spec exempts both logout requests from the
    lock; any other operation ends in the Account Locked alert of 3.24.8.
  - Clearing: the spec asks clients to keep making rate-limited requests to
    `/sync` to detect when the lock is lifted. W12.1's repair clears the
    board when one of them succeeds; the states fade out with `quick` and the
    list returns as it was, without a relaunch. Nothing was deleted.
  - Relaunch: W12.1's repair stores the lock of each account (the fact and
    the server's reason, nothing else) when it reports it, and removes it
    when it clears the board or the account is removed. At launch the board
    starts from the stored locks, so a locked account's window shows the
    locked views from the first frame and no conversation name, preview or
    composer appears before them. The first rate-limited `/sync` that
    succeeds clears it as above. If the lock was lifted while Fabric was
    closed, the locked views show until that `/sync` answers, which is a
    brief wait online; offline they stay until Fabric reconnects, and
    nothing is queued meanwhile because no composer is drawn.
- Suspended account (`session(.restricted(.suspended))`). Gating fact: the
  server answered a request of the account with `403 M_USER_SUSPENDED`
  (account suspension, v1.13), which W12.1's repair reports to
  `RestrictionBoard`. The spec leaves what a suspended user may do to the
  server ("deliberately left as an implementation detail") and only
  recommends what to forbid, so Fabric disables nothing for a suspension.
  Every control stays as it is, and a refusal shows where its action shows
  its result: a refused send is the [S12] waiting row "Waiting · Account
  Suspended" (CR-W14-26), which sends by itself when the suspension ends; a
  refused Settings operation ends in the Account Suspended alert of 3.24.8;
  any other refused action shows its surface's failure line.
  - A tier-3 card: `exclamationmark.triangle.fill` multicolour, the title
    "Your account is suspended", the body "You can read your conversations,
    but example.org may refuse messages and other changes until it lifts the
    suspension.", the server's reason line when the error carries one, and
    Contact Server Support… by the rule above. Dismissible, because reading
    continues; dismissed, it stays away until the next launch.
  - Clearing: `RestrictionBoard` records the kinds of request the server
    refused with `M_USER_SUSPENDED`, and W12.1's repair clears the suspension
    when a later request of a recorded kind succeeds. That request is the
    rate-limited retry of a parked `accountRestricted` intent (W0.4's repair;
    a waiting message resends this way) or the user doing the action again.
    The card then fades out with `quick`. A successful `/sync` clears
    nothing, because reading continues while suspended. The board is not
    stored: after a relaunch the card returns when the server next refuses a
    request with `M_USER_SUSPENDED`, which a parked intent's first retry
    does at launch.

Keyboard and VoiceOver for these: each card's buttons and each state's button
are in the key-view loop, and no card has a default button. A new notice (by
event ID), a resource limit, a lock and a suspension are each announced once,
with the card's or the state's title, at `.high` priority as other tier-3
problems.

States: several problems at once (tier 3 shows the highest severity; footer
shows two lines plus More…); a problem clears (the line fades out). VoiceOver:
a new tier-2 or tier-3 problem is announced once. Checks: one render per
`BannerContent` case; banner tests per `DeliveryProblem` map to the right
tier (`resourceLimited` to tier 3); `damagedUiDatabaseKeepsBackgroundDeliveryOffAndDrafts` (R1-IC-15)
unchanged; renders of the server-notice card (a usage-limit notice with the
monthly-users sentence, an announcement with its close button, "and 1 more
notice", the tier-2 line under a health card, the usage-limit notice standing
for a resource limit with the error's contact), the resource-limit card (with
a `mailto:` contact, with a contact shown as text, and dismissible), the
locked sidebar and pane (with and without Contact Server Support…), and the
suspended card.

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
room, joining, inviting or one of W14.10's uploads fails with it (Choose
Photo… in Change Name and Photo, a pack's images and its pack photo, 3.18;
a storage quota is the spec's first example of the limit), the inline line
sits next to the control that failed, in place of the `RoomCopy` sentence
and its Try Again: `exclamationmark.triangle.fill` and "You've reached a
limit on example.org." When `can_upgrade` is true it adds "This limit can be
raised." A "Learn More" small push button (no ellipsis: it opens a page and
asks for nothing more, LANG 10.2) opens `info_uri` in the default
browser, shown only for an `http` or `https` URI. There is no Try Again,
because the same request would fail again. No red. The line appears only
when the server sends the error, so no version gates it. Checks:
`userLimitErrorsShowLearnMore` (creating a room, joining, inviting, the
room photo upload and a pack's image and pack photo uploads, each through
fault-proxy rejections with and without `can_upgrade`, and with an
`info_uri` that is not http(s), which shows no button; none shows Try
Again); renders of the line, in a form and in the photo sheet's footer.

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
  Setup Assistant places them; the method page has Continue only with the
  password method (step 2's order below).
- The app icon is "Lace" (owner decision 14), the Icon Composer document
  `Packaging/AppIcon.icon`, compiled by `actool` into the bundle's asset
  catalog with `CFBundleIconName` `AppIcon`. Its background fill and
  foreground layer stay separate, so macOS 27 draws it with the system's glass
  rim, highlights and appearance variants, and its default (light, periwinkle
  tile) and dark (graphite tile) appearances follow the system.
  `Packaging/AppIcon-1024.png` (light) and `Packaging/AppIcon-Dark-1024.png`
  are its flat exports: renders use them (5.4), and the static `AppIcon.icns`
  actool writes beside the catalog is the fallback for anything that reads
  only `CFBundleIconFile`. Tests render both appearances unattended with Icon
  Composer's `ictool` (`/Applications/Xcode.app/Contents/Applications/Icon
  Composer.app/Contents/Executables/ictool Packaging/AppIcon.icon
  --export-image --output-file <png> --platform macOS --rendition
  Default|Dark --width 1024 --height 1024 --scale 1 --design-generation
  26`), which reproduces the two exports byte for byte, and read the compiled
  catalog's light and dark stacks with `assetutil --info`; Xcode's own
  `xcrun ictool` does not take these options. (Owner: W14.1 wires the `.icon`
  into the bundle and ES 1.12; the art is final.)
- Step 1: "Use your Matrix ID, or the address of your server.", one field.
  Continue shows "Looking up example.org…" with a small spinner in place of
  the label. `confirmingServer` is an inline notice under the field with Use
  Anyway and Change; an insecure local server adds the triangle caption.
- Step 2 by method: password (the server's name and avatar at the top, the
  password field, Forgot Password? link), OAuth and SSO ("Continue with
  example.org", one button per identity provider; opens
  `ASWebAuthenticationSession`), device grant (QR at 200 pt and the code
  in 28 pt monospaced digits, "Scan with a device where you're signed in",
  "Waiting…").
- What step 2 offers (owner decision 15, features follow what the server
  supports). Every method, link and button on the method page comes from
  `SignInOptions`, which reads the server found on step 1: `GET /login`'s
  flows, `GET /auth_metadata` and `GET /versions`. A method, link or button
  the server does not support is not drawn at all; nothing on these pages is
  disabled for a missing feature, only for a request in flight or a probe's
  temporary failure (the probe rule below). Step 1 never
  offers account creation, because the server is not known yet.
- Order and style on step 2 (Apple Account's sign-in page: the field, then
  two secondary links, "Forgot Password?" and "Create Apple Account"). From
  top to bottom, each item drawn only when its own bullet below allows it:
  1. The server's name and avatar.
  2. The methods, in this order, each drawn when `SignInOptions` offers it:
     the account field and the password field; the "Continue with
     example.org" button and the identity provider buttons; Sign In with
     Another Device…. One rule decides the password method (the account
     field, the password field and the bottom bar's Continue): it is drawn
     exactly when `GET /login` lists `m.login.password` and no flow carries
     `oauth_aware_preferred: true`. Whether `GET /auth_metadata` answers
     neither adds nor removes it, because "a homeserver may support one of
     those two APIs, or both" (`_index.md` "Client Authentication"),
     and only `oauth_aware_preferred` asks a client to offer one flow
     alone. So a server with both APIs that lists `m.login.password`
     without the flag gets the password fields and, below them, "Continue
     with example.org" for its OAuth 2.0 API, as Fabric's `SignInOptions`
     offers today; signing in with the password gives a legacy session. A
     page with the password fields and any of the browser buttons below
     them ("Continue with example.org", for OAuth or for an SSO flow that
     lists no providers, or the provider buttons) has an "or" divider
     between the two: the password fields first, then the divider, then
     the browser buttons. The divider is a 1 pt line in `separator` on
     each side of the word "or" in `scopeCaption`, the full column width,
     as sign-in pages that offer Sign in with Apple beside a password set
     the two apart. It is drawn only there, between the password fields
     and the first browser button; no other pair of methods gets one.
  3. Forgot Password?, a link button (`.buttonStyle(.link)`, secondary text,
     `.controlSize(.small)`) right-aligned directly under the password field,
     the place Apple gives it, so it sits above the divider when providers
     follow.
  4. Create Account…, a link button (`.buttonStyle(.link)`, body size)
     centred under the last method.
  5. The uncommon ways in: Use a Sign-In Code… and then Continue as Guest…
     (the guest page's entry, CR-W12-16, which moves here from its own
     button), centred under Create Account…, in that order whichever are
     present. When both are present they sit in a pull-down titled "Other
     Sign-In Options" (`Menu` with `.menuStyle(.borderlessButton)`,
     `.fixedSize()`, body size). When only one is present it is a link
     button with its own title (`.buttonStyle(.link)`, body size) in the
     pull-down's place, because a menu of one item hides a single action
     behind an extra click. When neither is, nothing is drawn there.
  The bottom bar holds Back, and Continue only when the page shows the
  password method; Continue signs in with it. A method page without the
  password method (a server that does not list `m.login.password`, or one
  whose SSO flow carries `oauth_aware_preferred`) has Back alone, so the
  page never shows two Continue buttons or one that does nothing. No other
  button or link sits on the page.
- Keyboard and VoiceOver on step 2. With Keyboard Navigation on (System
  Settings > Keyboard), Tab follows the visual order: the account field, the
  region pop-up when it shows, the password field, Forgot Password?, the
  "Continue with example.org" button, each provider button, Sign In with
  Another Device…, Create Account…, Other Sign-In Options (or the single link
  in its place), Back, Continue; Shift-Tab reverses it. With Keyboard
  Navigation off, Tab moves between the text fields only, as macOS does.
  Return is Continue when the page has it; Escape is Back. Focus starts in
  the first empty field, or on the first method button when the page has no
  field. The pull-down's accessibility label is "Other Sign-In Options" with
  the pop-up button role, and its items read their titles; the "or" divider
  is one static text element reading "or". Errors under a field are announced
  when they appear and read as the field's help.
- Identity provider buttons (owner decision 16, answer 1):
  each provider of an `m.login.sso` flow is a button at `.controlSize(.large)`
  with its `name`. When the provider has an `icon` (`sso_login_flow.yaml`), its
  picture sits leading the name at 16 pt, aspect fit, fetched before sign-in
  through the unauthenticated `GET /_matrix/media/v3/thumbnail` that the
  schema names for IdP icons. With no `icon`, or when the fetch fails, the
  button shows the name alone, with no placeholder. Fabric ships no brand
  artwork and never draws a logo from `brand`. VoiceOver reads the name only.
- Account field (password method, by the rule of item 2: `m.login.password`
  listed and no `oauth_aware_preferred` flow, with or without
  `auth_metadata`): when step 1 gave a server address rather than
  a Matrix ID, the page adds one field above the password field, labelled
  "Matrix ID, Email or Phone Number" (Apple Account's "Email or Phone Number"),
  `.textContentType(.username)`, `.controlSize(.large)`. The model's
  classifier picks the identifier (`login.yaml`, `user_identifier.yaml`): a
  Matrix ID or bare user name sends `m.id.user`; an email address sends
  `m.id.thirdparty` with medium `email`; a number (digits with optional
  spaces, dashes, dots and parentheses, with or without a leading "+")
  sends `m.id.phone` with `phone` as typed and `country` from the region
  pop-up. While the field reads as a number, the region pop-up of the
  phone stage (below) appears under it, the Mac's region selected, so a
  person abroad can say where a national number is dialled from; it goes
  when the text stops reading as a number. The spec defines `country` as
  the country the number "should be parsed as if it were dialled from" and
  leaves canonicalising to the server, so "+44 7700 900123" typed with the
  United States selected sends `{country: "US", phone: "+44 7700 900123"}`
  and reaches the British number; Fabric never derives a country from a
  calling code and never sends medium `msisdn` at sign-in. A user name made
  only of digits ("12345", a valid localpart) therefore reads as a number:
  a user with such a name types the full Matrix ID ("@12345:example.org"),
  which sends `m.id.user`. When a number without "+" is refused, the
  wrong-password sentence adds "If 12345 is your user name, enter
  @12345:example.org instead." so that user is never stuck. When step 1 gave
  a Matrix ID the page has no account field, as today. Gating: no server
  fact advertises sign-in by email or
  phone number before sign-in (`GET /login` lists only `m.login.password`,
  and `/capabilities` needs a signed-in account), so the field is offered
  wherever `m.login.password` is, and a server that has no such address
  answers with the wrong-password sentence of the States below, the
  principle's explanation where nothing can be checked first.
- A server whose `m.login.sso` flow carries `oauth_aware_preferred: true`
  (v1.18; `_index.md` "OAuth 2.0 aware clients"): the page offers that flow
  only. One prominent "Continue with example.org" uses native OAuth when the
  server publishes `auth_metadata`; otherwise it opens
  `/login/sso/redirect` with `action=login` and reads "Continue" (the spec's
  MAY). The page has no password or account field, no Forgot Password?, no
  per-provider buttons and no Other Sign-In Options (so no Use a Sign-In
  Code… and no Continue as Guest…). Sign In with Another Device… stays only
  when the native OAuth metadata lists the device authorization grant.
- Create Account… is item 4 of the order above (the place of Apple Account's
  "Create Apple Account"). Its route comes only from `SignInOptions`, and the
  first that applies wins:
  1. OAuth whose metadata lists `create` in `prompt_values_supported`: the
     browser sheet with `prompt=create` (ES 1.4.3 "Registration").
  2. `m.login.sso` with `oauth_aware_preferred: true`, or a legacy server
     that lists `m.login.sso` without `m.login.password` and advertises v1.18
     or later: the browser sheet on `/login/sso/redirect` with
     `action=register`. `POST /register` is never sent (`registration.yaml`).
  3. Legacy registration may be used (EI S14), `m.login.password` is listed,
     and the registration probe finds registration open: the Create Account
     page below. Neither `GET /login` nor `GET /versions` says whether a
     server accepts new accounts, so the gating fact is the probe:
     `POST /register` with the body `{}`, no `auth` and no access token
     (`kind=user`), the request the UIA API asks a client to make first
     (`_index.md` "User-interactive API in the REST API"). A 401 with
     `flows` means open, and those flows are the ones the Create Account
     page's stages follow. A 403 (`M_FORBIDDEN`, "the homeserver does not
     permit registering the account", `registration.yaml`) means closed: no
     Create Account…. A 2xx, which a UIA endpoint never gives without
     `auth`, or any other 4xx also means no Create Account…. A temporary
     answer follows the probe rule below. The probe is never sent when
     route 1 or 2 applies or when S14 forbids `/register`. It is headless:
     W11.4's audit repair (or W12.4's sign-in work, 4.4) adds it to
     `SignInOptions`, and W14.11 only reads the result.
  4. Otherwise there is no Create Account… on the page.
- Probes (the registration probe above and the reset probe of Forgot
  Password? below). Both are unauthenticated, and `SignInOptions` sends a
  probe only after `GET /login` and `GET /auth_metadata` have both answered
  for the server (an `/auth_metadata` 404 or `M_UNRECOGNIZED` is an answer:
  the server has no OAuth 2.0 API), and only when the link it gates can
  still be drawn. The registration probe needs `m.login.password` listed, no
  flow carrying `oauth_aware_preferred: true`, neither route 1 nor route 2
  above, and EI S14 allowing `/register`. The reset probe needs the page to
  show the password method (item 2's rule: `m.login.password` listed and no
  `oauth_aware_preferred` flow, so a server with both APIs is probed too). A
  server where neither applies gets no
  probe, so an `oauth_aware_preferred` server never sees `POST /register`
  (`registration.yaml`'s MUST NOT). When both apply they are sent together.
  Step 1's Continue keeps "Looking up example.org…" until the probes it sent
  have answered, so the method page is drawn once and complete; a probe with
  no answer 5 s after it was sent counts as a timeout, the temporary answer
  below. A definitive answer (a 401 with `flows`, a 403, or one of the
  answers each probe treats as "not offered") is kept for that server while
  the sign-in window is open, so Back to step 1 and Continue again with the
  same server sends no second probe; servers rate-limit `/register`
  strictly. A temporary answer (429, 5xx, a timeout, or offline) is a
  temporary state under owner decision 15: the link the probe gates is drawn
  in its place but disabled, with one line in `scopeCaption` under it,
  aligned as the link is: "Checking with example.org…", which is also the
  link's VoiceOver hint. When both links wait at once, the line is drawn
  once, under Create Account… (the lower of the two), and serves as both
  links' hint. The probe is sent again after `retry_after_ms` for a 429 (5 s
  when the answer has none) and after 5, 15 and 45 s for the others;
  offline, when the network returns. A definitive answer then draws the link
  enabled, or removes it, and the line goes (or moves under the link still
  waiting). When three retries have ended in temporary answers, the line
  reads "example.org didn't answer. Go back and continue to try again.", the
  link stays disabled, and the next step 2 load for the server probes again.
  While the window is offline the page's offline sentence replaces these
  lines.
- Create Account page (route 3): the same column, `setupTitle` "Create
  Account", "Choose a name and password for your account on example.org.",
  then User Name (with ":example.org" as a trailing secondary label inside the
  field), Password and Verify Password (`.textContentType(.newPassword)`,
  the labels of 3.24.2's Change Password, which every new-password pair in
  this window uses), and under
  Password a secondary help line: "Use at least 8 characters with upper- and
  lower-case letters, a number and a symbol." (`_index.md` "Password
  management", the spec's SHOULD). Continue with a password that misses a part
  names the missing parts under the field, where "The password is incorrect."
  sits, for example "Add a number and a symbol." or "Use at least 8
  characters."; nothing is sent. A server `M_WEAK_PASSWORD` shows "example.org
  says this password is too weak." in the same place. The guest upgrade's New
  Password field carries the same help line and the same two failures. The
  server's UIA stages then follow as pages in this window. A refusal with
  `M_USER_LIMIT_EXCEEDED` here has its own sentence, since no account exists
  yet: "example.org can't create more accounts right now." with the same
  Learn More link as the sign-in sentence in the States below.
- Use a Sign-In Code… is the first of the uncommon ways in (item 5 of the
  order above), present only when the server's `m.login.token` flow has `get_login_token: true`
  (v1.7, `login.yaml`) and no flow carries `oauth_aware_preferred: true`. It
  opens a page in the same column: `setupTitle` "Enter Sign-In Code", "Enter
  the code from a device where you're signed in to example.org.", one field at
  `.controlSize(.large)`, Continue. A refused code reads "This code is
  incorrect or has expired." under the field. The name keeps it apart from
  the OAuth device grant's "Sign In with Another Device…", which is unchanged.
- Forgot Password? (item 3 of the order above, password method only; a
  server that does not list `m.login.password` and one with
  `oauth_aware_preferred` have no password fields, and their own page in
  the browser offers the reset; a server with both APIs whose page shows
  the password fields is probed like any other, because the password it
  resets is the legacy one those fields send). Gating: the
  reset probe. `POST /account/password` allows a request without an access
  token and uses UIA (`password_management.yaml`), which "never succeeds
  without auth" and "must still give a 401 response" with the flows
  (`_index.md`), so `SignInOptions` sends `POST /account/password` with no
  `auth` and no access token, when the probe rule above allows. The UIA
  rule asks only that the first request leave out `auth`, not the
  endpoint's own fields, and `password_management.yaml` requires
  `new_password`, so the body is `{"new_password": "…"}` and never `{}`: a
  server that checks the body before the UIA step (the ruma-based Conduit,
  conduwuit and tuwunel do) would answer `{}` with a 400 and hide a reset
  it offers. The placeholder is 32 random characters made for each probe
  with `SecRandomCopyBytes`, holding upper- and lower-case letters, digits
  and a symbol, so a server that checks strength first finds it strong. It
  can never take effect: a request with neither an access token nor `auth`
  names no account, and the spec has a UIA request without `auth` never
  succeed. It is never stored, logged or reused. A 401 whose `flows` hold
  an `m.login.email.identity` or `m.login.msisdn` stage draws Forgot
  Password?, and the media those stages name decide what the reset page
  accepts. A 401 whose flows hold neither, a 401 with no `flows` (tuwunel
  answers `M_MISSING_TOKEN` this way), a 403, a 2xx or any other 4xx draws
  no link, and no reset request is ever sent. A 400 with `M_BAD_JSON`,
  `M_NOT_JSON`, `M_MISSING_PARAM` or `M_WEAK_PASSWORD` also draws no link
  and is logged as a fault, since the body matches the schema and such an
  answer means the probe, not the server, is wrong. A temporary answer
  follows the probe rule. The probe is headless: W5.3's reset repair adds it
  to `SignInOptions` (4.4), and W14.11 only reads the result.
  When a definitive answer drew no link and the server then refuses a
  password on this page, a second line in secondary text sits in Forgot
  Password?'s place, right-aligned under the refusal sentence: "To reset
  your password, contact example.org's administrator." (owner decision 15's
  short explanation, since a user who forgot the password looks for the
  link at exactly that moment). It is not drawn before a refusal, while a
  probe waits, or on a page without the password method. Forgot Password?
  continues in the same window, one step per page, Back and Continue in the
  bottom bar (`password_management.yaml`):
  1. "Reset Your Password", with the field following the probe's media.
     Email only: "Enter the email address on your account at example.org.",
     one field labelled "Email Address", `.textContentType(.emailAddress)`;
     Continue with text that is not an email address shows "Enter an email
     address." under the field and sends nothing. Phone only: "Enter the
     phone number on your account at example.org.", the region pop-up of
     the phone stage (below, the Mac's region selected) and one field
     labelled "Phone Number", `.textContentType(.telephoneNumber)`; text
     that is not a number shows "Enter a phone number." and sends nothing.
     Both: "Enter the email address or phone number on your account at
     example.org.", one field labelled "Email or Phone Number", classified
     as the account field is, with the region pop-up under it while the
     text reads as a number. An email address goes to
     `/account/password/email/requestToken`; a number goes to
     `/account/password/msisdn/requestToken` with `country` from the pop-up
     and `phone_number` as typed, so a person abroad picks the region a
     national number is dialled from, as on the registration phone page.
  2. For an email address, "Check Your Email": "If example.org has an account
     with alice@example.org, it sent a link there. Open the link, then click
     Continue.", the address shown in full as the user typed it, with Resend
     Email as a link-style button. The sentence promises no account, because
     the spec lets a server send a sign-up email instead of answering
     `M_THREEPID_NOT_FOUND`. For a phone number, or when the token response
     has `submit_url`, "Enter the Code": "If example.org has an account with
     +44 7700 900123, it sent a code there.", one large field
     `.textContentType(.oneTimeCode)` whose text is passed through unchanged,
     and Resend Code. A phone number whose response has no `submit_url` reads
     "If example.org has an account with +44 7700 900123, it sent a text
     message there. Follow its link, then click Continue." with no field.
  3. "Choose a New Password": New Password and Verify Password with the help
     line of the Create Account page, and a checkbox "Sign out of your other
     devices" (3.24.2's wording), on by default (`logout_devices`). The
     default differs from Change Password's on purpose: the spec defaults
     `logout_devices` to true, and a forgotten password may be one someone
     else now knows, while Change Password is used by someone signed in who
     knows the current one. Continue sends `POST /account/password` with
     `new_password` and no `auth`, reads the 401's `session` and flows, then
     sends the 3PID stage the user completed.
  4. "Your password was changed." with Sign In, which returns to step 2 for
     the same server with the password field empty and focused. When step 1
     of sign-in gave a server address, the account field holds what step 1
     of the reset held (the email address or phone number). When it gave a
     Matrix ID, the page is that Matrix ID's password page, which has no
     account field (the account-field bullet above).
  States, under the field unless stated: "example.org has no account with
  that address." (`M_THREEPID_NOT_FOUND`); "example.org doesn't accept this
  email address." or "example.org doesn't accept this phone number."
  (`M_THREEPID_DENIED`, which `password_management.yaml` defines as the
  server not allowing that identifier as a contact option, so the sentence
  names the address, as the phone stage's does); "example.org can't reset a
  password by phone number." or "… by email address."
  (`M_THREEPID_MEDIUM_NOT_SUPPORTED`, which the probe makes rare: it remains
  for a server whose flows change between the probe and the request); "Open
  the link in the email first." under Continue while the server still
  refuses the stage; "That code isn't right."; a weak password as on the
  Create Account page; offline as step 1. Fallback only: when the 401 that
  step 3's Continue reads holds neither 3PID stage (the server's flows
  changed after the probe), the page shows "example.org doesn't offer
  password reset. Contact your server's administrator." in place of the
  fields, with Back, and back on the method page Forgot Password? goes.
- "Setting up your account…" then the window continues into first run
  [S23].
- Re-authentication: a sheet on the main window, avatar, "Sign in again as
  @you:example.org", the method, AuthCopy's reassurance sentence.
- Guests (`guest_access.md`, owner decision 13, ES 1.4.7). The method page
  offers Continue as Guest… as the second of the uncommon ways in (item 5)
  when
  the server's legacy registration may be used and the server speaks Matrix
  v1.2 or later. The guest page has the same
  column: `setupTitle` "Join as a Guest", two sentences (a guest can read and
  join rooms that allow guests without a password; it lives only on this Mac
  and can't be signed into again once removed), an optional Name field,
  Continue. A server that refuses guests gets "example.org doesn't allow
  guests." under Continue on the guest page, and back on the method page the
  item goes (and Use a Sign-In Code…, when present, becomes the single link
  in the pull-down's place).
  First run shows only Get Notified.
- Create an Account (a guest's upgrade): a sheet on the main window with the
  guest's avatar, "Create an Account", one sentence that the conversations
  stay and the Matrix ID stays `@p77w6be7nt:example.org`, New Password and
  Verify Password, Continue; the server's UIA stages follow in the same sheet; it ends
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
- UIA prompts and the retired-device sheet as MAP §22. A stage appears only
  when the flow the planner chose names it; during registration each stage is
  a page in this window's column, and for an account operation it is the UIA
  sheet on the window that asked, with the HIG button order. The stages added
  here:
  - Terms (`m.login.terms`, `_index.md` "Terms of service at registration",
    `m.login.terms_params.yaml`): `setupTitle` "Terms and Conditions",
    "example.org asks you to agree to these before creating your account.",
    then one row per policy, a checkbox reading "I agree to the" and the
    policy's name as a link that opens, in the default browser, the
    translation for the user's first preferred language that the policy has.
    Matching reads a translation's code with "_" as "-" (the schema allows
    `en_US` for `en-US`) and compares case-insensitively: for each of
    `Locale.preferredLanguages` in order, a translation with the same tag,
    then one with the same language subtag (`en-GB` takes `en_US` when there
    is no `en-GB` or `en`); then an `en` translation; then the first code in
    sorted order. Continue stays disabled until every box is ticked, then
    submits the stage once; Back ends the exchange. An empty `policies` map
    is valid by the schema and asks nothing of the user, so the stage is
    submitted once without a page. Any invalid parameter stops
    registration (`_index.md`: "If a client encounters an invalid
    parameter, registration should stop with an error presented to the
    user"): a missing `policies` key or one that is not an object, a policy
    that is not an object, a policy without a string `version`, a policy
    with no translation, or any translation of any policy that is not an
    object, has no string `name`, or has a `url` that is missing or is not a
    valid URI with the scheme `https` or `http` (`m.login.terms_params.yaml`:
    the URL "MUST be a valid URI with scheme https:// or http://"). One
    invalid translation stops registration even when another translation of
    the same policy is valid; Fabric never drops it and shows the rest. Keys
    the schema does not name are ignored. The page then shows no rows and
    reads "example.org sent terms Fabric can't show, so registration
    stopped." with Back only, and nothing is submitted.
  - Phone number (`m.login.msisdn`, `_index.md`; `registration.yaml`
    `/register/msisdn/requestToken`), following Apple Account's "Email or
    Phone Number" and code pages. Page 1: `setupTitle` "Add a Phone Number",
    "example.org will send a code by text message.", a pop-up button of
    regions, each with its calling code as Apple Account's phone field shows
    it ("United Kingdom (+44)"; names from `Locale`, calling codes from a
    table of the ITU-T E.164 country codes that Fabric ships, sorted by name,
    the Mac's region selected) and a phone field
    with `.textContentType(.telephoneNumber)` at `.controlSize(.large)`;
    Continue shows the inline spinner as step 1 does. The table is
    `Sources/FabricPresentation/Session/CallingCodes.swift`, a static
    region-to-code list in W14.11's own folder (no resource, so no
    `Package.swift` change); the account field and the reset page use the
    same pop-up. Page 2: `setupTitle`
    "Enter the Code", "Enter the code sent to +44 7700 900123.", one field
    with `.textContentType(.oneTimeCode)`, a Resend Code link below it
    (secondary, where Forgot Password? sits), Continue. A wrong code shows
    "That code isn't right." under the field (the field shakes only without
    Reduce Motion). When the token response has no `submit_url`, page 2 reads
    "Follow the link in the text message, then click Continue." with no field.
    A number already on another account reads "This phone number is already
    used by another account." under the field (`M_THREEPID_IN_USE`), and a
    number the server does not allow reads "example.org doesn't accept this
    phone number." (`M_THREEPID_DENIED`). As a sheet the same two pages carry
    one field each.
  - Browser steps (`m.oauth`, v1.17, only on cross-signing reset; `m.login.sso`
    and `m.login.recaptcha` through the fallback page; any type Fabric does
    not handle natively, through the fallback page). First state: one
    sentence per stage type: "To reset your identity, confirm the reset on
    example.org's account page." for `m.oauth`; "Confirm it's you in your
    browser." for `m.login.sso` when it re-authenticates an account
    operation; "Complete the check in your browser." for
    `m.login.recaptcha`, which proves a person is there and, during
    registration, comes before any account exists; "Complete this step for
    example.org in your browser." for `m.login.sso` during registration and
    any other type. "Continue in Browser" (default) opens the `m.oauth`
    `url` or `/_matrix/client/v3/auth/<type>/fallback/web?session=…` in the
    default browser. Second state: "Finish in your browser, then click
    Done.", with Done (default). Done resubmits `auth` with the session
    only; if the server still lists the stage, the first state returns with
    "example.org hasn't confirmed yet." under the sentence. The step never
    spins without a typed outcome. The buttons follow the form the step
    takes. As a page of the sign-in window (registration) it uses the
    window's bottom bar like every other page: Back leading, which ends the
    exchange as Back does on the other stage pages, and Continue in Browser,
    then Done, trailing and prominent. As the UIA sheet of an account
    operation it has Cancel leading and Continue in Browser, then Done,
    trailing, in the HIG order.

States: discovery failed ("Couldn't find a Matrix server at example.org."
under the field); wrong password (the field shakes only without Reduce Motion,
and "The password is incorrect." under it, or "The account or password is
incorrect." when the page has the account field); offline ("You're offline.
Connect to the internet to sign in."); server unsupported. Also:

- `.wellKnownUnavailable` (every FAIL_PROMPT of `_index.md` "Well-known
  URIs": `.well-known/matrix/client` answered with a status other than 200
  or 404, or an empty or unreadable body, steps 3.2 and 3.3.1; a 200 body
  whose `m.homeserver` is missing or has no `base_url`, step 3.4.1; and an
  `m.identity_server` that is present without a `base_url`, step 6): the
  `confirmingServer` notice under the step 1 field reads "example.org
  couldn't share its server settings right now.", with Use Anyway and
  Change. For an identity server without `base_url`, Use Anyway continues
  with the discovered homeserver and no identity server.
- `.identityServerInvalid` and `.identityServerUnreachable` (the declared
  `m.identity_server` is not a URL, or `/_matrix/identity/v2` does not answer;
  FAIL_ERROR): "example.org recommends an identity server Fabric can't use
  (id.example.org).", under the step 1 field with Change only, since the
  spec stops the sign-in.
- `M_USER_LIMIT_EXCEEDED` (v1.18) refusing a sign-in, under the step 2
  method: "Your account on example.org has reached a limit." with a "Learn
  More" link (no ellipsis: it opens a page and asks nothing more, as 3.21's does) that opens `info_uri` in the default browser (only an `https`
  or `http` URI; otherwise no link), and, when `can_upgrade` is true, the
  second sentence "example.org may let you raise this limit." Refusing a
  registration, under the Create Account page's Continue or a stage's: no
  account exists yet, so the sentence is "example.org can't create more
  accounts right now." with the same Learn More link and no second
  sentence.

VoiceOver: each page's title is the window title; errors are announced; each
terms checkbox reads "I agree to the" and the policy name, and the link is its
own element. Checks: render of every `SignInState`; OAuth flow unchanged
(ES-S1 in W13.2); the checks for this section's additions are in the W14.11
row of 4.3.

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
    density (Standard, Compact). What the receipts box sends is in 3.24.7.
  - Privacy & Security: Allow invitations (checkbox, `invite_permission.md`,
    added in v1.18: off writes `m.invite_permission_config` with
    `default_action: block`, on writes it without `default_action`; drawn only
    when the server advertises v1.18 or later, 3.24.1); Blocked People (the
    `ignore_users.md` list, 3.24.6); then the encryption group of 3.24.6, top
    to bottom "This Mac:", "Recovery:", "Key Backup:" and "Message keys:"
    (W14.11's rows [S14] in W14.9's slots, CR-W14-23) and "Send message
    keys to:" (the key sharing policy).
    The devices list is under Accounts (3.24.3), as MAP §24 moves it.
  - Accounts: a Mail-style list (avatar, name, ID) with + and − under it on
    the left (200 pt), the selected account's form on the right, in three
    tabs laid out in 3.24.1 to 3.24.4; presence ("Show when I'm online",
    `presence.md`). A guest's row reads "Guest" under its name; its form
    has the same three tabs with Create Account…, the display name, this
    Mac's device name (Rename… on Devices) and Remove Guest Account… (ES
    1.4.7), and 3.24.1 lists the rows it leaves out.
  - Rows W14.11 draws inside these panes, as [S14] specifies them: in Privacy
    & Security's encryption group, this Mac's verification (Verify This
    Mac…, whose sheet holds Reset Identity…), the key storage line with its
    one repair button (and Reset Key Backup… for the two backup verdicts)
    and the "Back up message keys" checkbox with its help line (these three
    for member accounts only), then the export and import of message keys
    (every account: the file is written and read on this Mac, ES 1.4.7); on
    a member account's Devices tab under Accounts, Get Sign-In Code… (only
    on a legacy server with `m.get_login_token` enabled) and the old session
    data row. W14.9 builds a slot for each in its forms, in the classic
    geometry (a labelled row in the encryption group, "This Mac:",
    "Recovery:", "Key Backup:" and "Message keys:", above "Send message keys
    to:";
    Get Sign-In Code… at the content inset's leading edge under the device
    list, at the button's natural width, 3.24.3; "Old session data:" ending
    the Devices tab), and W14.11 supplies the views from `Forms/Security/`,
    as W14.6 fills W14.5's slots. A slot whose view reports nothing to show
    (a guest, a server without the capability) takes no space.
  - Guests and owner decision 15: the rows above are absent for a guest, under
    the pane's guest line (below, "Guests").
  `SettingsPane.appearance` becomes `.general`.

Rows that belong to one account. General's rows are app-wide: Send read
receipts and Link previews apply to every full account, and a guest sends no
receipts and gets no previews whatever they say (ES 1.4.7, 1.5.8, PN 1.11),
so General has no account pop-up. Notifications and Privacy & Security hold
rows that belong to one account. With two or more accounts signed in, each
of these panes has an "Account:" pop-up (avatar and name, as the accounts
list shows them) that heads its per-account section, and only the rows
inside that section follow the chosen account; with one account the pop-up
is absent and the rows stay where they are. As Mail scopes a setting to one
account only under that account's name, an app-wide row never sits under
the pop-up:

- Notifications opens with its app-wide section: "Receive messages while
  Fabric is closed" (the background login item, PN 1.2.3's
  `registry.sqlite` preference, with its "Allow in Login Items…" state
  below), the notification sound, and the link to System Settings >
  Notifications > Fabric. A separator follows, then the Account: pop-up and
  the per-account section: Notifications on this Mac and the preview
  privacy choice (the account's `notify_prefs` row, PN 1.12), Notify me
  when my name is mentioned, keywords and the other push-rule rows (PN
  1.12), and Other apps (3.24.5).
- Privacy & Security has no app-wide row, so the pop-up sits above its first
  section and every row follows it: Allow invitations, Blocked People,
  W14.11's This Mac, Recovery, Key Backup and Message keys slots, and Send
  message keys to: (the policy is stored per account,
  `setSharingPolicy(.account, …)`).

Accounts has its own list.

Guests (owner decision 15, ES 1.4.7). Being a guest is a fact about the
account's access, not a temporary state, so in every pane a row a guest
cannot use is left out, never drawn disabled. Where a pane leaves rows out,
one line of secondary help text sits where the first of them would be, once
per pane:

- General, only when every signed-in account is a guest: Send read receipts
  and Link previews are left out, with "Guest accounts don't send read
  receipts or show link previews." With at least one full account they are
  drawn, since they apply to it.
- Notifications with a guest chosen: every push-rule row of PN 1.12 (Notify
  me when my name is mentioned, keywords, direct chats, group rooms, calls,
  invites and Everything off on every device) and Other apps are left out,
  since neither `/pushrules` nor `/pushers` is on `guest_access.md`'s list,
  with "With a full account you can also choose keywords and which messages
  notify you." Notifications on this Mac and the preview privacy choice
  stay, since they are kept on this Mac.
- Privacy & Security with a guest chosen: Allow invitations, Blocked People,
  This Mac, Recovery and Key Backup are left out, with "With a full account
  you can also choose who may invite you, block people, verify this Mac and
  set up recovery and key backup." On a server that advertises no v1.18,
  where a full account has no Allow invitations either (3.24.1), the line
  drops that clause: "With a full account you can also block people, verify
  this Mac and set up recovery and key backup." Message keys: and Send
  message keys to: stay, since guests encrypt too and both work on this
  Mac.
- Accounts: the guest's form, in 3.24.1.

The line is plain text, not a button; Create Account… lives in the guest's
Accounts form. When the chosen account becomes a full account (W12.4's
upgrade), its rows appear at the next commit.

States: loading values (rows disabled for at most one frame, then filled);
background delivery needs approval (a row with "Allow in Login Items…" and the
tier-2 glyph); permission denied (a row with "Open System Settings…").
VoiceOver: panes are toolbar buttons with their names. Checks: tab style,
title, restoration, width 600 (M68), seven slider steps; lint ES4; renders of
every pane in both D13 styles for checkpoint 1; optional XCUI audit (ES-S7).

#### 3.24.1 What the server allows (account rows)

Messages has no counterpart for the rows below; their layout follows Mail
Settings > Accounts (Account Information, Server Settings) and System
Settings' Apple Account pane [R]. Every row added here follows owner decision
15 ("Features follow what the server and room support", 2026-10-22): it is
drawn only when the account's server, its sign-in API and the account's
access allow it, and is disabled only for a temporary state
(offline where a row says so, an operation running, no selection, or the
server's facts not read yet). The facts come from `ServerFactsJob` (ES 1.2.5:
`/versions`, `/capabilities`, `/media/config`), the account's discovery
(legacy or OAuth 2.0: `GET /auth_metadata` answers, with its
`account_management_uri` and `account_management_actions_supported`) and
`AccountCapabilities` (ES 1.4.7). "OAuth" below means the server answers
`auth_metadata`; "account page" means it also publishes an http(s)
`account_management_uri`; an action is "listed" when
`account_management_actions_supported` contains it.

| Row or control | Drawn when | Otherwise |
|----------------|------------|-----------|
| Name: field (3.24.2) | v1.16 or later: `m.profile_fields` lets the user change `displayname` (absent capability: allowed; `enabled: false`, an `allowed` list without it, or a `disallowed` list with it: managed). Below v1.16: `m.set_displayname` absent or enabled. Guests too (ES 1.4.7) | the name as read-only text, help text "example.org manages your name." |
| Clearing the name | v1.16 or later (`deleteProfileField`) | an emptied field returns to the current name |
| Photo: Choose Photo… | full account; `avatar_url` allowed by `m.profile_fields` (v1.16 or later) or by `m.set_avatar_url` (older) | the photo without "Edit", help text "example.org manages your photo."; a guest's form has no photo row |
| Remove Photo | as Choose Photo…; v1.16 or later; only while the account has a photo (`avatar_url` set), as 3.18 offers a room's Remove Photo | not in the photo menu |
| Status: field | full account (`setPresence` is not on `guest_access.md`'s list) | absent |
| Show when I'm online | every account (a guest sets `set_presence` on `/sync`, ES 1.4.7) | |
| Share my time zone | full account; v1.16 or later; `m.profile_fields` lets the user change `m.tz` | absent |
| Email and phone: list | full account | absent |
| its + and − | full account; legacy; `m.3pid_changes` absent or enabled | legacy with `enabled: false`: absent, help text "example.org doesn't allow changing these addresses or who can find you by them.", which also stands for the find-me checkboxes below; OAuth: absent, and the Account row's sentence covers them (3.24.2). The find-me checkboxes follow this capability too (3.24.2) |
| Find-me checkbox on each email and phone row, with the line "People can find you by checked addresses." | full account (registering with an identity server needs `POST /openid/request_token`, which a guest may not call); the Identity server row is not None, so it is drawn under Ask When Needed and under a chosen server (3.24.4); legacy and OAuth alike; `m.3pid_changes` absent or enabled, since `POST /account/3pid/bind` and `/account/3pid/unbind` are endpoints of the Admin Contact Information API the capability governs (3.24.2). Its state is in 3.24.2 | absent under None: the rows have no checkbox and the line goes. Absent with `m.3pid_changes` `enabled: false`, and in the line's place: on a legacy server the + and − row's help text, "example.org doesn't allow changing these addresses or who can find you by them."; on OAuth "example.org doesn't allow changing who can find you by these addresses." |
| Password: Change Password… | full account; legacy; `m.change_password` absent or enabled | legacy with `enabled: false`: the row's text "example.org doesn't allow changing your password here." |
| Account: Manage Account… (in place of the Password row) | full account; OAuth with an account page | OAuth without one: the row's text "example.org doesn't let apps change your password, email or phone, or deactivate your account." |
| Sign Out of All Devices… (3.24.2; W14.13's consent, 3.30) | full account; legacy (the native consent, `logout.yaml`) | absent; on OAuth absent whatever the account page lists, `org.matrix.devices_list` included, since no account management action signs out every session (3.30) |
| Deactivate Account… (3.24.2; W14.13's consent, 3.30) | full account; legacy (the native consent), or OAuth with an account page that lists `org.matrix.account_deactivate` (a link with that action). Inside W14.13's native consent, the "Also erase my messages" checkbox is drawn only when the server advertises v1.10 or later (`erase` is `x-addedInMatrixVersion` 1.10 in `account_deactivation.yaml`) | OAuth with an account page that does not list it: absent, and Manage Account…'s one help sentence names deactivation ("Change your password, email and phone, or deactivate your account, on example.org's website.", 3.30); OAuth without an account page: absent, and the Account row's sentence says so ("… or deactivate your account.") |
| Devices list and Rename… (3.24.3) | every account (a guest renames this Mac only, ES 1.4.7) | |
| Sign Out… on another device | full account; legacy | OAuth: the first listed of `org.matrix.device_delete`, `org.matrix.device_view` and `org.matrix.devices_list` as a link, otherwise a line (3.24.3) |
| Get Sign-In Code… (W14.11's button and sheet in W14.9's slot, 3.24.3) | full account; legacy (`POST /login/get_token` authenticates by UIA, which "is not compatible with the OAuth 2.0 API", client-server `_index.md` "OAuth 2.0 API"); `m.get_login_token` present with `enabled: true` (absent means unable) | absent; on OAuth also when the capability says `enabled: true` |
| Old session data (W14.11's row in W14.9's slot, 3.24.3) | this Mac holds a retired store or an old guest session of the account (ES 1.4.7) | absent |
| Identity server: (3.24.4) | full account | absent |
| Other apps: (3.24.5) | full account; the last `getPushers` answer lists at least one pusher, or the first read failed (the row then holds the failure, a temporary state) | absent, also while the first read runs |
| Allow invitations (3.24) | full account; v1.18 or later in `/versions` (`invite_permission.md` is added in v1.18; only such a server refuses invites with `M_INVITE_BLOCKED` and keeps them out of `/sync`) | absent; for a guest, under the guest line of 3.24. Below v1.18 nothing is written, since the server would still accept the invitations and the user's other clients would still show them |
| Blocked People (3.24.6) | full account (ES 1.4.7) | absent, under the guest line of 3.24 |
| This Mac: (W14.11's verification row in W14.9's slot, 3.24.6) | full account (`/keys/device_signing/upload` and `/keys/signatures/upload` are not on `guest_access.md`'s list, so a guest has no cross-signing identity to verify this Mac against or to reset) | absent, under the guest line of 3.24 |
| Recovery: and Key Backup: (W14.11's rows in W14.9's slots, 3.24.6) | full account (`room_keys` and secret storage are not guest endpoints) | absent, under the guest line of 3.24 |
| Message keys: (W14.11's export and import in W14.9's slot, 3.24.6) | every account (ES 1.4.7: the export file is written from and read into this Mac's store, so no server fact gates it) | |
| Send message keys to: (3.24.6) | every account (guests encrypt too); the policy lives on this Mac, so no server fact gates it | |

Until `ServerFactsJob` has answered once for a new account, the server-gated
controls are drawn disabled and nothing is sent on a guess; Sign Out… on
another device in particular never sends a deletion before Fabric knows the
server is not OAuth. When a later answer withdraws a capability, its row goes
at the next commit.

A guest gets the same three tabs as a full account; only their rows differ.
Account Information: Create Account… (a push button in the column) with one
line of secondary help text under it, "With a full account you can also set
a photo and a status, add email and phone, and block people."; then Name,
Matrix ID and Show when I'm online; then Remove Guest Account… where a full
account has Sign Out… (3.22). Devices: the list (this Mac only) with
Rename…, which is the "this Mac's device name" row of ES 1.4.7. Server
Settings: Server only. Every other row this table marks "full account" is
left out, and the help line is not repeated per row. The panes every
account shares follow the same rule (3.24, "Guests"): a guest's rows there
are left out under one line per pane, never drawn disabled.

#### 3.24.2 Accounts: Account Information

The selected account's form opens with Mail's tab row (SwiftUI `TabView`,
which macOS draws as Mail's top tabs): Account Information, Devices, Server
Settings, the same three for every account; the tab is restored per account.
The tab box starts 20 pt after the accounts list and ends 20 pt before the
window's trailing edge (340 pt wide at the 600 pt window). Inside it, with a
16 pt content inset on each side, the classic form rules above hold, measured
from the tab box rather than the window: labels trailing-aligned in a 112 pt
column and ending in colons, controls starting 8 pt after it and filling to
the trailing inset (188 pt at 600 pt; 112 + 8 + 188 = 308 pt, the box less
its two insets), separators across the content inset. The longest label is
"Old session data:" on Devices, about 104.4 pt at 13 pt, with "Email and
phone:" at 103.7 pt; the render check of 4.3 measures every label against
its column and every control against the trailing inset. Push buttons that
end a tab (the account-ending group below, and Get Sign-In Code… on
Devices) are not in the control column: they keep their natural width and
sit at the content inset's leading edge, as System Settings places Sign
Out… at the foot of an account pane; the widest, Sign Out of All Devices…
on a legacy server or Deactivate Account… with `arrow.up.forward.app` on
OAuth (3.30), stays under 190 pt of the 308. A full account's
Account Information on a legacy server, top to bottom (help texts left out
of the drawing):

```
                 ╭──────╮
                 │ photo│  64 pt, "Edit" on hover and focus
                 ╰──────╯
           Name: [ Alice Chen         ]
      Matrix ID: @alice:example.org
  ─────────────────────────────────────
                 [✓] Show when I'm online
         Status: [ Add a status       ]
                 [ ] Share my time zone
  ─────────────────────────────────────
Email and phone: ╭──────────────────────╮
                 │ [✓] ✉ alice@example.org│
                 │ [ ] ☏ +44 7700 900123  │
                 ╰──────────────────────╯
                 [+|−]
       Password: [ Change Password…     ]
  ─────────────────────────────────────
  [ Sign Out… ]
  [ Sign Out of All Devices… ]
  [ Deactivate Account… ]
```

- Photo (`profile.yaml`, `content_repo.md`: "an avatar the user wants to
  use"). The account's [C1] avatar at 64 pt, as Contacts' My Card and Users &
  Groups show it. Pointer hover and keyboard focus show "Edit" in 10 pt
  semibold white on a dark band across the photo's lower third. A click, Space
  or Return opens a small menu: Choose Photo…, and Remove Photo only while the
  account has a photo (3.24.1); without one the menu holds Choose Photo…
  alone. Choose Photo… opens `NSOpenPanel` (`allowedContentTypes = [.image]`,
  one file); dropping an image file on the photo does the same. The chosen
  image then opens a sheet "Photo" (420 pt), as Users & Groups' picture editor
  does: the image in a 200 pt circle, dragged to move it inside the circle, a
  zoom slider under it (from the image filling the circle to four times that),
  Cancel and Save (default). Save crops the square behind the circle, scales
  it to at most 1,024 pixels on a side, uploads it and sets `avatar_url` to
  the returned `mxc` URI; Remove Photo sends `deleteProfileField` at once (the
  photo is the user's own and comes back with Choose Photo…). States:
  uploading (the photo at 50 percent opacity with a small spinner over it);
  too large (the cropped file is larger than the `m.upload.size` of the
  server's `/media/config`: nothing is uploaded and "This photo is larger than
  example.org accepts." shows under the photo); failed (the [S21] line with
  Try Again under the photo). This is the Matrix profile; Messages' "Name and
  Photo Sharing" stays excluded (1.4). VoiceOver: one button "Profile photo"
  with the action Choose Photo, and Remove Photo while a photo is set; in the
  Photo sheet the image is an adjustable element whose arrow keys move it, and
  the slider reads "Zoom".
- Name: a text field that commits on Return or when it loses focus and
  reverts on Escape (`setProfileField` `displayname`; an emptied field sends
  `deleteProfileField`). Matrix ID: read-only text, selectable.
- Show when I'm online: unchanged checkbox, now with the help text "When this
  is off, people see you as offline." Off sends `set_presence=offline` on
  `/sync` (DC `sync.setPresence`); the choice survives a relaunch. Guests have
  it too.
- Status: a text field, placeholder "Add a status", committed on Return or
  when it loses focus, cleared by emptying it; it sends the user's presence
  with `status_msg` (`setPresence`). While Show when I'm online is off it is
  disabled with the help text "People see your status only while Show when
  I'm online is on."
- Share my time zone (owner decision 16, answer 7): a
  checkbox, off by default, help text "People see your local time in your
  details." On sets the `m.tz` profile field to the Mac's time zone
  identifier and sets it again when the system time zone changes; off
  removes the field.
- Email and phone (`administrative_contact.yaml`): a bordered list as wide
  as the column (rows of 24 pt: the find-me checkbox below where 3.24.1
  draws it, then `envelope` or `phone`, hierarchical, then the address,
  truncated in the middle with the whole address as its tooltip), with + and
  − under it as the accounts list has. The list is
  `GET /account/3pid` and follows changes made elsewhere when the pane
  opens. States: loading (two skeleton rows [C21]); empty ("No Email or
  Phone" centred in secondary text inside the list, + still under it);
  offline (the last answer, + and − disabled, the footer line [C19]); a
  failed read (its [S21] line inside the list with Try Again). + is a menu:
  Add Email Address… and Add Phone Number…, each a sheet [S30] 420 pt wide:
  - Email: "Add Email Address", one field, Continue, which sends
    `requestToken` (`/account/3pid/email/requestToken`). Phone: "Add Phone
    Number", a Country pop-up (default: the Mac's region) and the number,
    Continue (`/account/3pid/msisdn/requestToken`).
  - The answer, not the kind of address, picks the next page
    (`request_token_response.yaml`). With a `submit_url`, the code page:
    "Enter the code sent to alice@example.org." (or "+44 7700 900123."), one
    field at `.controlSize(.large)` that passes the code to `submit_url`
    unchanged, Resend Code (leading), Cancel and Verify (default). Without
    one, the server confirms the address by itself: for an email "Check Your
    Email", "Open the link in the email from example.org, then click
    Continue.", with Resend Email (leading), Cancel and Continue (default);
    for a phone, "example.org will confirm this number. Click Continue after
    you get its text message.", with Resend Text, Cancel and Continue.
    Resend Code, Resend Email and Resend Text send `requestToken` again with
    the same `client_secret` and a `send_attempt` one higher
    (`request_email_validation`, `request_msisdn_validation`), so the server
    keeps the session and sends one new message; the first Continue sends
    `send_attempt` 1 with a new client secret, and only Cancel ends the
    session, so adding the address again starts a new one.
  - Verify or Continue then adds the address (`add3PID`), whose UIA stages
    follow in the same sheet (MAP §22); the sheet closes and the list shows
    the address.
  - Errors under the field: "That code isn't right."; "The link in the email
    hasn't been opened yet."; "This code has expired. Send a new one to try
    again."; "This address is already used by another account."
    (`M_THREEPID_IN_USE`); "example.org doesn't accept this address."
    (`M_THREEPID_DENIED`).
  - − asks first: alert "Remove alice@example.org?", "example.org won't use
    it to reach you or to reset your password.", Remove (destructive) and
    Cancel (default). Remove sends `delete3pidFromAccount` with `id_server`
    set to the identity server in use, when one is chosen (3.24.4). When the
    answer's `id_server_unbind_result` is `no-support` and the address's
    find-me box was checked or mixed (below; under Ask When Needed every
    box is mixed), the line
    "alice@example.org may still be linked on vector.im." (or "on an
    identity server." when none is chosen) shows in secondary text under
    the list until the pane closes, as W14.13's deactivation outcome words
    the same case; `success`, or an address whose box was unchecked, shows
    nothing.
  - VoiceOver: rows read "Email, alice@example.org" or "Phone number, +44 7700
    900123"; + reads "Add Email or Phone Number" and − "Remove"; Delete
    removes the selected address through the same alert.
- Let people find me (`identity-service-api.md` "Establishing
  associations", `bind3PID`): a checkbox at the start of each row of the
  email and phone list, as Messages' "You can be reached for messages at:"
  list puts one on each address, drawn as 3.24.1 says, with the help line
  "People can find you by checked addresses." under the list in every state
  (the column has no header, so this sentence is what says what the boxes
  do); while the boxes are mixed a second sentence follows it. Each box acts
  on its own row's address, whichever row is selected; the list being
  offline or still loading disables the boxes (temporary states). VoiceOver
  reads each box "Let people find me by alice@example.org", with the value
  checked, unchecked or "not checked yet". A box's state:
  - Under Ask When Needed: every box shows the mixed state (a dash), and the
    help line reads "People can find you by checked addresses. Fabric
    hasn't checked vector.im yet." with the discovery's suggestion, or
    "People can find you by checked addresses. Fabric hasn't checked an
    identity server yet." without one. No lookup runs
    and nothing is sent. Fabric does not know the state: with no
    `m.identity_server` account data the spec tells other clients to use
    their default identity server (client-server `_index.md`, "Notes on
    identity servers"), so an address bound through another client may
    already be findable, and an unchecked box would say it is not.
  - Under a chosen server: that server's hashed lookup of the address
    (`/hash_details`, then `/lookup`; the lookup W14.10 uses for
    invitations). Opening the pane never registers with the identity
    server, never requests an OpenID token and never shows a sheet: the
    lookup runs only when this Mac already holds the account's access token
    for that server (from an earlier bind, the Other… sheet or W14.10's
    lookups) and, for a server that offers only `none` lookups, the user has
    already continued past its unhashed warning (3.24.4). While it runs the
    boxes are disabled. When it cannot run on those terms, or answers
    `M_TERMS_NOT_SIGNED` or 401, every box shows the mixed state (a dash),
    and the help line reads "People can find you by checked addresses.
    Fabric hasn't checked vector.im yet." A failed lookup shows the same
    mixed boxes with the [S21] line and Try Again under the list.
  Clicking an unchecked or mixed box binds that address through the identity
  server, in this order, each step in one sheet on the Settings window
  (under Ask When Needed the box is mixed, so the lookup of step 2 runs
  once a server is chosen):
  1. Under Ask When Needed, the identity server question of 3.24.4 comes
     first; Don't Use writes None and the checkboxes go.
  2. Fabric registers with the server (3.24.4) when it holds no access token
     for it, shows the unhashed warning of 3.24.4 when it applies, and shows
     the terms sheet when the server answers `M_TERMS_NOT_SIGNED`. For a
     mixed box Fabric then runs the lookup: when the address is already
     findable, the box becomes checked and nothing more is sent.
  3. Fabric opens a validation session at the identity server itself
     (`/validate/email/requestToken` or `/validate/msisdn/requestToken`, with
     a new client secret and `send_attempt` 1). The sheet "Confirm
     alice@example.org" then reads, for an email, "vector.im sent an email
     to alice@example.org. Open its link, or type the code it contains, then
     click Continue.", with an optional code field; for a phone, "Enter the
     code vector.im sent to +44 7700 900123.", with the field required.
     Resend (leading), Cancel and Continue (default). Resend asks the
     identity server again with the same client secret and a `send_attempt`
     one higher, so the session stays the same. A typed code goes unchanged
     to the identity server's `submitToken`.
  4. Fabric sends `bind3PID` with that session's `sid`, the client secret,
     the server and its access token, and the box stays checked.
  Errors under the field: "vector.im hasn't confirmed this address yet. Open
  the link in its email first." (the session is not validated); "That code
  isn't right." (`M_TOKEN_INCORRECT`); "This code has expired. Send a new one
  to try again." (`M_SESSION_EXPIRED`). Cancel at any step binds nothing and
  returns the box to its earlier state. Unchecking a checked box sends
  `unbind3pidFromAccount` with the address and the server at once, since it
  only removes the address from lookups.
  The find-me boxes follow `m.3pid_changes`. The capability says whether the
  user "is able to add, remove, or change 3PID associations on their
  account", and "only affects a user's ability to use the Admin Contact
  Information API, not endpoints exposed by an Identity Service"
  (client-server `_index.md`, "`m.3pid_changes` capability"). `POST
  /account/3pid/bind` and `POST /account/3pid/unbind` are homeserver
  endpoints of that API (`administrative_contact.yaml`, rendered under
  "Adding Account Administrative Contact Information", which defines
  "bind" and "unbind"); the endpoints it excludes are the identity server's
  own (`/validate`, `/lookup`, `/terms`, `/account/register`). So with
  `enabled: false` the boxes and "People can find you by checked
  addresses." are left out and the line of 3.24.1 says why in its place, so
  Fabric never registers with an identity server, asks for terms or sends a
  validation message for a bind the homeserver would refuse (an LDAP-backed
  server is the spec's example). A server that advertises the capability
  enabled, or not at all, and refuses the bind or unbind anyway (an error
  answer such as 403 `M_FORBIDDEN`; the restrictions of 3.24.8 keep their
  alert) shows its [S21] line under the list, with no Try Again since
  asking again gets the same answer, and the box returns to its earlier
  state.
- Password (legacy): Change Password… opens a sheet "Change Password", in
  the order of Apple's own: Current Password (drawn when this account signed
  in with a password), New Password and Verify Password (secure fields,
  `.textContentType(.newPassword)` on the last two), under New Password the
  secondary help line "Use at least 8 characters with upper- and lower-case
  letters, a number and a symbol." (client-server `_index.md` "Password
  management": "Clients SHOULD enforce that the password provided is
  suitably complex. The password SHOULD include a lower-case letter, an
  upper-case letter, a number and a symbol and be at a minimum 8 characters
  in length."; the same line and behaviour as W14.11's Create Account page,
  CR-W14-23), and a checkbox "Sign out of your other devices" (off by
  default; `logout_devices` is sent false unless checked, EI 3.1). Continue
  is enabled once the fields are filled and New and Verify match. Continue
  with a new password that misses a part names the missing parts under New
  Password, as W14.11's page does ("Add a number and a symbol.", "Use at
  least 8 characters."), and sends nothing. Otherwise Continue sends
  `changePassword`; when the server's UIA answer offers
  `m.login.password`, Current Password answers that stage without a second
  prompt, and any other stage follows in the same sheet as MAP §22 draws it.
  A refused current password reads "The password is incorrect." under that
  field. The sheet ends with "Your password was changed." and Done, or with
  `M_WEAK_PASSWORD`'s "example.org says this password is too weak." under
  New Password.
- Account (OAuth): the row's label is "Account:" in place of "Password:".
  With an account page it holds Manage Account… with `arrow.up.forward.app`
  trailing, which opens the page with no action, and one help sentence,
  never two (3.30): "Change your password, email and phone on
  example.org's website." when Deactivate Account… is drawn, and "Change
  your password, email and phone, or deactivate your account, on
  example.org's website." when the page does not list
  `org.matrix.account_deactivate`, which refers the user to the page as
  `account_deactivation.yaml` requires of an OAuth 2.0 aware client. The
  email and phone list above it carries no help
  text of its own. Without an account page the row holds only the sentence
  "example.org doesn't let apps change your password, email or phone, or
  deactivate your account.", which also stands for the Deactivate
  Account… button that is left out (3.24.1).
- The form ends, after a separator, with the account-ending group: regular
  push buttons at their natural width, stacked at the content inset's
  leading edge, each drawn as 3.24.1 says (System Settings ends an account
  pane with Sign Out…; the other two are rarer):
  - Sign Out… (unchanged).
  - Sign Out of All Devices… and Deactivate Account…: W14.13's departure
    actions, one design with W14.13 (3.30 "Account departure", CR-W14-25).
    Regular buttons, not red, as Remove Guest Account… is. Their consents,
    the erase checkbox, the UIA stages that follow in the sheet, the
    progress, the outcomes (including the line for an identity server
    unbind that answered `no-support`) and the locked state are W14.13's;
    this section and 3.24.1 own where and when the buttons are drawn. On a
    legacy server each opens W14.13's native consent through the
    `AccountDepartureSlot` W14.9 declares in `FabricPresentation/Settings/`
    and W14.13 fills (4.4), since W14.13 builds after W14.9. On OAuth, Sign
    Out of All Devices… is absent whatever the account page lists, since no
    account management action signs out every session (3.30). Deactivate
    Account… is a link with `arrow.up.forward.app` trailing, drawn only
    when the account page lists `org.matrix.account_deactivate`, and opens
    the page with that action; no consent is shown there and nothing is
    sent. It is left out when its action is not listed, since it would open
    the same page as Manage Account… above it, whose one help sentence then
    names deactivation.

Keyboard: the photo, every field and button are in the key-view loop in the
order drawn; in the email and phone list, Space toggles the selected row's
find-me box and Delete removes the selected address through the same alert.

#### 3.24.3 Accounts: Devices

- The tab holds the devices list of [S14] (44 pt rows, glyph, name, "This
  Mac" or "Last seen 2 days ago", the seal), in a bordered list as wide as
  the content inset, This Mac first. Under it, for the selected row: Rename…
  and, for another device, its sign-out (below), side by side at their
  natural width. Under them, at the content inset's leading edge, the
  Get Sign-In Code… slot (below). Sign Out of All Devices… is an account
  action and sits in Account Information's account-ending group (3.24.2).
- Rename… opens a sheet "Rename Device" with one field and the help text
  "Device names are visible to people you talk to." (`device_management.md`,
  security considerations), Cancel and Save; Save sends `updateDevice`. A
  guest renames this Mac here.
- Legacy server: Sign Out… asks first with the alert Sign Out "Alice's
  iPhone"?, with Sign Out (destructive) and Cancel (default), and the UIA
  sheet follows (MAP §22).
- OAuth with an account page: the list, Last seen and Rename… stay as above.
  With another device selected, its button opens `account_management_uri`
  in the default browser with the first listed of these actions, and carries
  `arrow.up.forward.app` trailing, which says the button leaves Fabric for
  the server's website: `org.matrix.device_delete` ("Sign Out…", with
  `device_id=<id>`); `org.matrix.device_view` ("Show Device…", with
  `device_id=<id>`); `org.matrix.devices_list` ("Show Devices…"). The
  titles leave the server's name out so they fit beside Rename… whatever
  the name's length; VoiceOver reads them "Sign Out on example.org", "Show
  on example.org" and "Show Devices on example.org". With none listed there
  is no button, and the line "To sign out this device, use Manage Account…
  in Account Information." sits in secondary text under the list. Fabric never sends `deleteDevice` or
  `deleteDevices` to an OAuth server; the list reads `/devices` again when
  the window becomes active.
- OAuth without an account page: no sign-out button; with another device
  selected, the line "example.org doesn't let apps sign out other devices."
  in secondary text under the list.
- Get Sign-In Code… slot: W14.9 builds the row and draws it only while
  3.24.1's gate holds (full account, legacy server, `m.get_login_token`
  enabled); W14.11 fills it from `Forms/Security/` with the button and its
  Sign-In Code sheet ([S14], CR-W14-23): the UIA stage, the code with Copy,
  the countdown from `expires_in_ms` and Get New Code are W14.11's. The
  other side, where the code is typed, is [S22]'s Use a Sign-In Code… on
  another device's sign-in page, Fabric's included (W14.11; 4.4).
- Old session data slot (3.22, ES 1.4.7): when this Mac holds a retired
  store or an old guest session of the account, the tab ends, after a
  separator, with the label "Old session data:" and W14.11's row in the
  control column (PLAN W14.11 owns it: the bordered list, "Old guest
  session" or the old device's name, Remove… and its alert as 3.22 words
  it). W14.9 builds the label and the slot; a slot whose view reports
  nothing takes no space, and the separator goes with it.

#### 3.24.4 Accounts: Server Settings and the identity server

- Server: the server name, read-only. Identity server: an `NSPopUpButton`
  in the column, with the help text "Used to find people, and to let people
  find you, by email address or phone number." Its items:
  - while the account has no `m.identity_server` account data (or one
    without `base_url`): "Ask When Needed" (checked; choosing it writes
    nothing);
  - the server in use, checked (`base_url`);
  - when discovery declares a server that is not in use, a section header
    "Suggested by example.org" (`NSMenuItem.sectionHeader`) and under it
    "vector.im", so the closed pop-up never carries the suggestion's words;
  - "None", checked when `base_url` is null;
  - a separator, then Other….
  A server address longer than the column truncates in the middle, with the
  whole address as the tooltip; the fixed items fit (4.3).
  Choosing an item writes `m.identity_server` (None writes `base_url: null`);
  nothing is ever written as a migration. The row follows changes another
  client makes. Under None every identity feature is left out: the find-me
  checkboxes of 3.24.2 and their line, and W14.10's email and phone invitations by W14.10's
  own rule (CR-W14-19). Under Ask When Needed both are drawn and their first
  use asks.
- Other… opens a sheet "Identity Server" with one field ("https://"), Cancel
  and Use. Use checks the server (https only, then the v2 status check,
  `GET /_matrix/identity/v2`, the check client-server `_index.md`
  "Well-known URIs" gives for an identity server; Fabric does not ask
  `/_matrix/identity/versions`, added only in v1.1 of the identity API, so an
  older working v2 server is accepted), registers with it, reads its lookup
  algorithms (`/hash_details`; the unhashed warning below when only `none` is
  offered), and only then writes the choice. Registering is the OpenID
  exchange: `POST /user/{userId}/openid/request_token` on the homeserver, then
  the identity server's `/account/register`, which returns the access token
  later lookups, validations and binds carry. While it checks, "Checking…"
  with a small spinner sits at the leading end of the sheet's button row, the
  field and Use are disabled, and Cancel stops the check. Errors under the
  field: "Identity servers must use https."; "id.example.org isn't an identity
  server."; "id.example.org isn't responding."
- First use (owner decision 16, answer 8): the
  first time an identity feature is used while the row reads Ask When Needed
  (checking a find-me box, or W14.10's first email or phone token), one
  question per account. It is the sheet W14.10 words (CR-W14-19): "Find
  People by Email and Phone Number?", "Fabric asks an identity server to find
  who uses an address. Addresses are hashed before they're sent.", Use
  vector.im (default), Choose Another… and Don't Use (writes None); without
  a suggestion, Choose Another… and Don't Use. Choose Another… shows, in the
  same sheet as W14.10 draws it, a field for the server's address in place
  of the three buttons, with Cancel and Use; its checks, "Checking…" state
  and error lines are the Other… sheet's above, so the field and the Other…
  sheet are one component. The answer is written to `m.identity_server`, so
  the user's other clients follow it. One implementation serves both
  packages (4.4).
- Unhashed lookups (W14.10's warning, CR-W14-19): before the first lookup
  through a server whose `/hash_details` offers only `none`, a sheet "Send
  Addresses Without Hashing?" with W14.10's line "vector.im receives
  addresses without hashing.", Cancel (default) and Continue. Continue is
  kept per account and server on this Mac; Cancel ends the feature that
  asked, so a find-me box returns to its earlier state. Opening Settings
  never shows it (3.24.2).
- Terms (`M_TERMS_NOT_SIGNED`): W14.10's sheet "Terms of vector.im": each
  policy not yet in `m.accepted_terms` as a link that opens its URL in the
  default browser, with a checkbox; Not Now and Agree (default, enabled
  once every box is ticked). Agree posts the accepted URLs to the
  identity server's `/terms` and appends them to `m.accepted_terms`; Not Now
  ends the feature that asked, so the find-me box returns to its earlier
  state. Opening Settings never shows it (3.24.2).

#### 3.24.5 Notifications: other apps

The pane follows the Account: pop-up of 3.24 ("Rows that belong to one
account").

- Other apps (`pusher.yaml`): Fabric registers no pusher, so this row is
  drawn only when the account's pushers list holds someone else's (3.24.1).
  A pusher's name depends on its `kind`: an `http` pusher is "<app> on
  <device>" from `app_display_name` and `device_display_name` ("Element on
  Pixel 8"); an `email` pusher, whose `pushkey` is the address the server
  emails, is "Email to alice@example.org". The row "Other apps:" names the
  first, "Element on Pixel 8", or "Element on Pixel 8 and 1 other", in
  secondary text, with a Details… push button, and the help text "These
  apps and addresses also get notifications for @alice:example.org from
  example.org."
- Details… opens a sheet "Other Apps" (480 pt): the same help text, a
  bordered list (rows of 44 pt: for `http` the `app_display_name` with the
  `device_display_name` in secondary text under it; for `email` "Email" with
  the address under it), − under the list, and Done (default). − asks
  first, with a destructive button that repeats the title's verb:
  - `http`: alert "Stop Notifications to Element on Pixel 8?", "Element on
    Pixel 8 stops getting notifications for this account until it's set up
    again.", Stop Notifications (destructive) and Cancel (default);
  - `email`: alert "Stop Notification Emails to alice@example.org?",
    "example.org stops emailing alice@example.org about this account's
    notifications.", Stop Emails (destructive) and Cancel (default).
  Confirmed, it posts the pusher with `kind: null` and the row goes when the
  removal intent settles. States in the sheet: offline (the last answer, −
  disabled, the footer line [C19]); a failed removal (its [S21] line under
  the list with Try Again); empty after the last removal ("No other apps get
  notifications." centred in secondary text; the pane's row goes when the
  sheet closes).
- The pane reads the list when it opens and draws no row while that first
  read runs (most accounts have no other app, and a row that appears only to
  vanish would mislead). A failed first read is a temporary state, so the
  row is drawn: "Other apps:" with the read's [S21] line in place of the
  names and Try Again in place of Details…, until a read answers.
- VoiceOver: the sheet's rows read "Element, Pixel 8" or "Email,
  alice@example.org"; − reads "Stop Notifications" or "Stop Emails" for the
  selected row; Delete removes the selected row through the same alert.

#### 3.24.6 Privacy & Security: blocked people and key sharing

- Blocked People (`ignore_users.md`): as Messages' Blocked list, a bordered
  table in the column, at most 200 pt tall, sorted by name: a 28 pt [C1]
  avatar, the display name, and the user ID in secondary text (D22). + and −
  under it. + opens a sheet "Block Someone" with one field ("@name:example.org",
  checked as a Matrix user ID before Block is enabled), Cancel and Block; −
  unblocks the selected people at once, as Messages does. Each change is one
  `m.ignored_user_list` edit through DC's shared-document editor, which keeps
  the other entries. The table follows changes from other devices. States:
  loading (two skeleton rows [C21]); empty ("No Blocked People" centred in
  secondary text). A guest has no table (3.24, "Guests"). VoiceOver: rows
  read "Name, user ID"; Delete unblocks the selected row.
- Encryption group, after a separator, top to bottom: "This Mac:" (W14.11's
  verification row: whether this Mac is verified, with Verify This Mac…,
  whose sheet holds Reset Identity…, the cross-signing reset), "Recovery:"
  (W14.11's key storage line and its repair button), "Key Backup:"
  (W14.11's "Back up message keys" checkbox and help line) and "Message
  keys:" (W14.11's export and import of message keys,
  `end_to_end_encryption.md` "Key exports"), all in slots W14.9 builds
  (CR-W14-23; for a guest the This Mac, Recovery and Key Backup slots report
  nothing and take no space, and Message keys stays, 3.24.1), then "Send
  message keys to:". This Mac comes first because 3.14's Settings badge
  for an unverified Mac leads to this pane and must land on a row that
  fixes it; Recovery follows because its repair button is the other one
  the user may need; exporting keys is a rare manual step and the policy a
  choice made once.
- Send message keys to: (EI 1.18, `end_to_end_encryption.md`, owner decision 16, answer 15): a pop-up in
  the column with W14.8's three names, default first (CR-W14-21 uses the
  same names and order for a conversation's override, with "Use Default
  (…)" above them):
  - "Devices Their Owners Verified" (the default, `crossSignedOnly`);
  - "Also People Who Don't Verify" (`crossSignedOrIdentityless`: also every
    device of people who have not set up verification);
  - "Only People I've Verified" (`verifiedUsersOnly`).
  Each closed title fits the 238 pt column (`NSPopUpButton` fitting widths
  about 231, 226 and 195 pt); W14.8's earlier middle name, "Also People
  Without Verification", needs about 242 pt and would be cut, so W14.8's
  override takes this one too (4.4). Help text, which may wrap: "Devices that don't
  get keys can't read your new messages in encrypted conversations. People
  who don't verify haven't set up verification at all." The pop-up
  shows the stored policy; choosing issues `setSharingPolicy(.account, …)`.
  Placement follows System Settings > Privacy & Security, where a policy is
  a pop-up row in a group.

#### 3.24.7 General: read receipts

The Send read receipts checkbox [D17] keeps its words. Unchecked, the next
read position goes out as `m.read.private` on servers that advertise v1.4 or
later, and nothing is sent on older ones (PN 1.11.3); checked, `m.read` (and
typing notifications, D17).

#### 3.24.8 Refused by an account restriction

A Settings operation that ends in `.failed(.accountRestricted)`
(`M_USER_SUSPENDED` 403 or `M_USER_LOCKED` 401, ES 1.4.5) closes its sheet
or spinner and opens an alert sheet on the Settings window:

- "Account Suspended", "example.org has suspended @alice:example.org, so
  this can't be changed now. You can still read your conversations."
- "Account Locked", "example.org has locked @alice:example.org, so this
  can't be changed now. Your conversations and keys stay on this Mac until
  the lock is lifted."

OK is the default button. When example.org's support document lists a
contact or a support page, Contact Server Support… sits before it and opens
W14.13's support sheet (CR-W14-25); otherwise there is no second button.
W14.9 builds before W14.13, so the alert asks a support slot W14.9 declares
in `FabricPresentation/Settings/` (`RestrictionSupportSlot`: the account's
offer, `offered` or not, and an open action). With nothing registered it
answers "not offered" and the alert has OK alone; W14.13 registers its
`supportOffer` and sheet there (4.4), as W14.3's `FabricMenuVisibility`
lets W14.13 answer for the Help item. Only `offered` draws the button: an
alert is shown once, so an unread or failed support read draws none. No
alert offers Try Again or sign-in, since signing in again lifts neither.
While an account is locked, W14.13's [S20] state hides its conversations in
the main window as the spec asks; Settings keeps the account's form so the
user can sign out. Operations: password, deactivation, device sign-out,
profile name and photo, status, email and phone, find-me, the identity
server, other apps, blocked people.

Checks for 3.24.1 to 3.24.8 are in the W14.9 row of 4.3 (CR-W14-27).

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
  share (`rectangle.on.rectangle`; its states under Screen sharing below,
  which replace CR-W11-5's always-disabled rule, CR-W14-17), more
  (`ellipsis`: Hold Call or Resume Call when its facts below hold, then the
  device menu), End (`xmark` on `callEnd`).
- Controls and the name capsule hide after 3 s without pointer movement, and
  stay while VoiceOver or Full Keyboard Access runs or a menu is open.
- Audio call: a window 360 × 420 with the 96 pt avatar, name in 22 bold,
  status ("Calling…", "Connecting…", "12:04") in 13 secondary, and the same
  control row centred.
- In-app ring mirror: a glass panel at the top trailing edge of the screen,
  360 × 72, avatar 40, "Alice Chen" and "Video Call" in two lines, Decline (red
  circle `phone.down.fill`) and Accept (green circle `video.fill` or
  `phone.fill`). An invite placed by sharing rings as a share (Receiving a
  call placed by sharing, below).
- Answering follows the answering fact, the second row of the fact table
  below. It gates every way to answer: the ring mirror's Accept, [D26]'s
  Join while the call rings for the user, and the ring notification's
  Answer. Where the room refuses the user `m.call.answer`, the mirror draws
  Decline alone, and Decline stops the ring on this Mac, sending
  `m.call.reject` only where the room lets the user send it, with no failure
  shown. An answer the server still refuses (the levels changed after the
  ring began) ends the attempt in the ended window with the reason
  "Couldn't answer the call".
- Calls exist only in conversations with exactly two joined members. This is
  Fabric's rule (ES 1.6.1), taken from `voip_events.md` "Security
  considerations" ("Calls should only be placed to rooms with one other user
  in them"); the module itself allows calls in rooms with more members.
  Elsewhere no call control is drawn. The full rule for placing a call is
  the first row of the fact table below.
- Ended: the window keeps the end reason and Call Back until closed. Call
  Back follows the same placing fact as Start Video Call.
- Transcript call events: [C11].

The rest of this section is CR-W14-17. It covers the call window's screen
sharing, hold, the voice to video upgrade and what the peer sends. The
sources are `voip_events.md` (its `version` rule and "Streams"),
`m.call.negotiate.yaml`, `sdp_stream_metadata.yaml` and
`m.call.sdp_stream_metadata_changed.yaml`. Messages hands calls to FaceTime,
so FaceTime's call window is the model (owner decision 1). FaceTime on the Mac
has no hold and cannot turn an audio call into a video call, so those two
follow the iPhone's Phone and FaceTime apps.

The Conversation menu's Share My Screen… and its place in the toolbar's Call
menu [D26], after a separator, are W14.3's items (3.29, CR-W14-24). This
section draws the window it opens, the window of a call placed by sharing.

What gates the additions (owner decision 15). Call events travel as ordinary
room events, so the server's advertised versions and `/capabilities` gate
none of these controls. A call through a server that advertises only v1.1
offers the same controls as one through a v1.19 server. The gating facts
belong to the call and the room:

| Fact | Source | Gates |
|------|--------|-------|
| A call can be placed here: the conversation has exactly two joined members, counted from the room's member state; the room lets the user send `m.call.invite`, as `RoomCapabilities.send(_:)` answers (DC 9.7, the W2.6 repair, the composer's send rule of CR-W14-22): the type on the wire, which is `m.room.encrypted` in an encrypted room because Fabric encrypts call signalling there like any event (ES 1.6) and the server then checks only that level, so an admin's level for `m.call.invite` is not applied there; read by the room version's power rules (`RoomVersionRules`: the `events` entry, else `events_default`; a room version 12 creator, the `m.room.create` sender or one of its `additional_creators`, is above every level although `users` never lists it; a room without `m.room.power_levels` takes the version's defaults); and `AccountCapabilities` offers `placeCall` (guests included, ES 1.4.7). Read again when the members, the room's encryption or `m.room.power_levels` change | Fabric's rule (ES 1.6.1), taken from `voip_events.md` "Security considerations" ("Calls should only be placed to rooms with one other user in them"); `m.room.power_levels` and the room version's authorization rules; ES 1.6; ES 1.4.7 | every way to place a call: Start Video Call, Start Voice Call and Share My Screen… in the Conversation menu and the toolbar's Call menu [D26] (W14.3 draws and checks them, 3.3, 3.29); Call Back in an ended call window (this section, W14.12 checks it); the Call Back of [C11]'s "Missed call from Alice" (W14.5 draws and checks it); and the `missedCall` notification's Call Back action (PN 1.7.10, W14.14 checks it, 3.27). When the fact is false the menu items, the [D26] toolbar item, the ended window's Call Back and [C11]'s Call Back are not drawn, never drawn disabled; [C11]'s line keeps its text. The notification is posted with its Call Back, because the fact can change before the user acts on it: activated while the fact is false, the action opens the conversation and places nothing, with no alert, and the conversation's absent call items say the rest. The placing items are disabled only while offline, with no joined conversation shown, or while a call of the account rings, connects or is live, and [D26] then follows 3.29's call states (Join, enabled, for this conversation's call; while that call rings for the user, only where the next row holds) |
| A call can be answered here: the room lets the user send `m.call.answer`, as `RoomCapabilities.send(_:)` answers, read as the first row reads `m.call.invite`: the type on the wire, `m.room.encrypted` in an encrypted room, by the room version's power rules, a version 12 creator absent from `users` included. The spec sets no such gate, but the server enforces it. Read again while the call rings, when the room's encryption or `m.room.power_levels` changes | `m.room.power_levels` and the room version's authorization rules; ES 1.6 | every way to answer a call that rings for the user. All three reach one answer action in the call UI (this section, W14.12), and that action sends no `m.call.answer` while the fact is false: the ring mirror's Accept; [D26]'s Join while this conversation's call rings for the user (W14.3 draws it, 3.29); and the Answer action of the `ring` and `callWaiting` notifications, which activates `Destination.call(account, room, call, .answer)` (PN 1.7.10, 40-edge 1.6.7; W14.14 posts them, 3.27). When the fact is false the mirror draws Decline alone, and [D26] does not read Join: it is the `video` menu item, disabled, as while any call of the account rings, where the first row holds, and is not drawn where the first row fails. The Conversation menu's placing items stay disabled, as while any call rings. The notification keeps its Answer, because the fact can change before the user acts on it: activated while the fact is false, Answer opens the conversation, where the mirror shows Decline alone, and sends nothing, with no alert. A change while the call rings adds or removes the mirror's Accept and [D26]'s Join at once, with no new ring. W14.12 checks all three (`ringMirrorAcceptFollowsThePowerToAnswer`) |
| The call can renegotiate: neither the invite nor the selected answer has `version` 0. Only the number `0` is version 0; any other value (`"1"`, the number `1`, the string `"0"`, `"2"`, `"1.1"`) counts as `"1"`, so the version is never parsed as an integer | `voip_events.md` lines 15-17; `m.call.negotiate.yaml` ("both the invite event and the accepted answer event") | Hold Call and Resume Call; Turn On Camera; the screen share circle of a call placed without sharing |
| The peer describes its streams: the peer's invite (Fabric answering) or its selected answer (Fabric calling) carries `sdp_stream_metadata` | `voip_events.md` "Streams" (otherwise a client "shouldn't send more than one stream") | the screen share circle of a call placed without sharing; Turn On Camera in a call placed by sharing |
| Both sides may negotiate: the room lets the user send `m.call.negotiate`, as `RoomCapabilities.send(_:)` answers, and lets the peer send it, by the same rule read for the peer's user ID (`RoomPowerLevels.requiredLevel(toSend:as:)` against `effectivePower(of:creators:)`). As in the first row, the type checked is the one on the wire, `m.room.encrypted` in an encrypted room, read by the room version's power rules, a version 12 creator absent from `users` included. Every offer needs the other side's answering `m.call.negotiate`, so both sides count | `m.room.power_levels` and the room version's authorization rules; ES 1.6; `m.call.negotiate.yaml` ("the client must respond with another `m.call.negotiate` event") | Hold Call and Resume Call; Turn On Camera; the screen share circle of a call placed without sharing |

When the facts are known:

- Fabric answering: the invite carries the peer's `version` and
  `sdp_stream_metadata`, and Fabric's answer always carries `version` `"1"`
  and its own metadata. The facts are known when the window opens.
- Fabric calling: they are known once an answer is selected (the answer
  Fabric's `m.call.select_answer` names, or a version 0 peer's first answer).
- Power: read from the room's state throughout the call, and read again when
  `m.room.power_levels` or the room's encryption changes. A change adds or
  removes the controls it gates at once.

The rules:

- While a fact is unknown (Fabric calling, before an answer is selected), the
  controls it gates are not drawn. The outgoing window shows "Calling…" with
  only the microphone, the camera's mute in a video call, more (the device
  menu alone) and End; a call placed by sharing also shows its screen share
  circle in the sharing state, enabled, so a live share can be stopped while
  it rings (below).
- When a fact is known to be false, the controls it gates are not drawn and
  their menu items are absent. They are never drawn disabled first. An
  incoming call from a version 0 invite, or from one without
  `sdp_stream_metadata`, never shows the controls those facts gate.
- When every fact holds, the controls are drawn. They are disabled only in
  these temporary states, with the reason as help text and accessibility
  label (3.0):
  - the answer is selected but the call has not connected: "Available when
    the call connects";
  - a renegotiation is in flight (an ICE restart, a hold, a resume, an
    upgrade, or a share starting or stopping): the action's own text below;
  - the call is on hold: "The call is on hold".
- The control row keeps its order (microphone, camera, screen share, more,
  End) as circles come and go: when an answer is selected, and when a power
  or metadata change adds or removes a control. In the video window End stays
  at the bottom trailing corner and the row grows and shrinks at its leading
  end; in the audio window the row stays centred. A circle that appears or
  leaves fades and scales from 0.8 while its neighbours slide, with
  `standard` motion; under Reduce Motion it is a `quick` fade and the
  neighbours move without animation.
- The microphone mute, the camera mute of a video call, and stopping a share
  (in either kind of call) have no gate. Each stops the track on this Mac
  at once, and `m.call.sdp_stream_metadata_changed` only tells the peer. When
  the room's power levels refuse that event, the mute still holds and no
  failure is shown; the peer may then see black video.
- Failure texts ("Couldn't share your screen", "Couldn't put the call on
  hold", "Couldn't resume the call", "Couldn't turn on the camera") show for
  3 s even when the menu that started the action has closed and the
  controls have hidden, because a negotiation can fail seconds later:
  - In the audio window the text takes the status line.
  - In the video window it takes the name capsule, and the capsule shows
    for those 3 s even while the controls are hidden; the control row stays
    hidden. The text crossfades in and back to the name with `quick`. A
    second failure within the 3 s replaces the text and restarts the 3 s.
  - Each failure text is announced once, as the state changes below are.
- What the peer sends is always drawn, whatever its version (owner decision
  15). Remote hold, remote video, remote camera off and remote screen share
  have no gate.

Screen sharing (owner decision 16, answer 4: the user can start and stop
sharing at any time once the call is connected, and can also share before the
call). The two kinds of call lay out their streams differently. The circle's
off label is "Share My Screen", the wording of W14.3's menu item, where
answer 4 names FaceTime's "Share Screen" button; the circle and the menu item
change together or not at all.

- A call placed by sharing (W14.3's Share My Screen…):
  - Streams. Before an answer Fabric cannot know whether the peer reads
    `sdp_stream_metadata`, and a peer that does not uses only the first
    incoming stream. So the invite sends exactly one stream, purpose
    `m.screenshare`, holding the microphone's audio track and the screen's
    video track. No camera track is negotiated. The stream has the share's
    own ID, not the user-media ID (`LocalMedia.streamID`,
    `fabric-usermedia`, today), set by the A105 repair. The microphone circle
    reports through that stream's `audio_muted`, and stopping and restarting
    the share through its `video_muted`. A peer without metadata hears the
    microphone and sees the screen; a peer with metadata draws a shared
    screen.
  - A recorded deviation from the purpose definitions. `sdp_stream_metadata.yaml`
    defines `m.usermedia` as "Stream that contains the webcam and/or
    microphone tracks" and `m.screenshare` as "Stream with the screen-sharing
    tracks", so the microphone belongs in an `m.usermedia` stream. Fabric
    puts it in the `m.screenshare` stream anyway. Two streams would break the
    "Streams" rule for a peer without metadata ("the client should only use
    the first incoming stream and shouldn't send more than one stream"),
    and Fabric cannot know before the answer whether the peer sends
    metadata. That
    peer would get either the voice or the screen, never both. Labelling the
    one stream `m.usermedia` would make a peer with metadata draw the screen
    as a camera, aspect fill and cropped. The cost: a peer with metadata may
    read that stream's `audio_muted` as the share's own audio rather than
    the caller's microphone, and a peer that plays audio only from
    `m.usermedia` streams would not hear the caller. Fabric's receive rule
    below plays the audio of both purposes, so a Fabric peer hears it. Once
    the call can renegotiate and the peer describes its streams, the camera
    goes into a separate `m.usermedia` stream; the microphone does not move,
    because moving it would cut the voice during the renegotiation.
  - The window opens as the video window in the sharing state (below). Until
    the peer sends video, the remote area shows the camera-off state.
  - The screen share circle is drawn from the moment the window opens, in the
    sharing state. It is enabled at every stage except hold, because stopping
    and restarting change no SDP. Stop Sharing stops the screen track and
    capture at once and sets `video_muted` true through `m.call.sdp_stream_metadata_changed`,
    as turning a camera off does. The stream stays, because it carries the
    microphone. The circle then reads "Share My Screen" in its off state, like
    the camera circle when the camera is off. Pressing it opens the picker:
    the chosen content feeds the same track (a source change on this Mac, no
    renegotiation) and `video_muted` returns to false. Cancelling changes
    nothing.
  - A peer that does not read the metadata (a version 0 peer, or one whose
    answer carries no `sdp_stream_metadata`) is not told of a stop: its
    WebRTC stack shows the last frame held, or black, until the share
    restarts, and it still hears the microphone. Fabric has no other way to
    tell it and does not renegotiate for it.
  - A stop, a restart or a microphone mute made while the call rings is sent
    before any answering device has joined, and that device may not apply
    it. So right after an answer is selected, if any mute state differs from
    the invite's `sdp_stream_metadata`, Fabric sends one
    `m.call.sdp_stream_metadata_changed` with the current states.
  - With no camera on, the self view is the share preview alone. After Stop
    Sharing the preview and its capsule leave (with `standard` motion, a
    `quick` fade under Reduce Motion) and the bottom leading corner stays
    empty until the share restarts or the camera turns on: a self-view tile
    is drawn only while this side has video to preview.
  - The camera circle reads "Turn On Camera" (clear glass,
    `video.slash.fill`) when the three call facts of the table hold (it can
    renegotiate, the peer describes its streams, both sides may negotiate),
    and is not drawn
    otherwise or before an answer is selected. Pressing it adds a second
    stream, purpose `m.usermedia`, holding the camera's video track, through
    `m.call.negotiate`. The microphone stays in the first stream. From then
    on the camera circle mutes and unmutes as in any video call.
- A call placed without sharing (Start Video Call, Start Voice Call, or an
  answered call):
  - The screen share circle is drawn when the same three call facts hold,
    labelled
    "Share My Screen". Pressing it opens the same picker. The chosen content
    is added as a second stream, purpose `m.screenshare`, holding the
    screen's video track only, through `m.call.negotiate`; meanwhile the
    circle is disabled with "Starting screen sharing…". The microphone and
    camera keep their state in the `m.usermedia` stream. Cancelling changes
    nothing.
  - Stop Sharing, whether from the circle, the system's menu bar item or a
    shared window that closes, first stops the share on this Mac at once:
    the screen track stops sending, capture ends, and `video_muted` turns
    true through `m.call.sdp_stream_metadata_changed`, as in a call placed
    by sharing. No frame of the screen leaves the Mac after that moment. Only
    then is the stream removed through `m.call.negotiate`. Meanwhile the
    circle shows its off state, disabled with "Stopping screen sharing…".
  - A removal that fails leaves the share stopped: the stream stays in the
    call, muted, and no error is shown, because nothing the user asked for
    failed. The circle reads "Share My Screen" again; choosing content then
    feeds that muted stream and sets `video_muted` false, without a
    renegotiation, as in a call placed by sharing.
  - In a voice call the share brings video into the call, so the window
    becomes the video window (the layout rule under the camera upgrade). The
    self view shows the share, and the remote area shows the camera-off state
    unless the peer sends video. When the share stops and neither side sends
    other video, the window returns to the audio window.
- Sharing state (both kinds):
  - The circle is drawn filled, like the other on-state circles: a white
    circle with `rectangle.on.rectangle` in `systemPurple`, the colour of the
    system's screen-recording indicator. Its label is "Stop Sharing".
  - The self view shows a live preview of the shared content, with a
    clear-glass "Sharing Screen" capsule at its top, its text in the system
    Body style of 2.2 (13 regular) in white, like the held label over
    video. The capsule
    belongs to the self view, not to the controls' glass group, so it stays
    when the controls hide after 3 s (`controlsHide`), as FaceTime keeps its
    sharing indicator.
  - A camera that is on keeps sending, and keeps its own preview: a second
    `callSelfView` tile with `selfViewRadius` sits `space8` above the share
    preview, as FaceTime keeps the user's tile during a share. Its
    accessibility label is "Your camera". It leaves with `standard` motion
    (a `quick` fade under Reduce Motion) when the camera turns off or the
    share ends, and the share preview, or the camera preview after a share,
    stays at the bottom leading corner.
  - Sharing always shows the video window, so the audio window never shows a
    share.
  - The macOS screen-recording indicator and its menu bar item are left to
    the system. Changing the shared content there takes effect in the call.
    Stopping there, or closing the shared window, ends the share as Stop
    Sharing does.
- Picker and capture failures:
  - Fabric shows `SCContentSharingPicker` without asking for the Screen &
    System Audio Recording permission first: choosing content in the system's
    picker is the consent to capture it. So `CaptureAccessPolicy`'s screen
    path (the A105 repair) neither preflights nor requests screen-recording
    access (`CGPreflightScreenCaptureAccess`, `CGRequestScreenCaptureAccess`)
    before the picker or before capture; it learns of a refusal only from
    ScreenCaptureKit's error. The camera and microphone paths are unchanged.
  - Capture refused: only when ScreenCaptureKit refuses to start the chosen
    capture with its user-declined error (`SCStreamError.Code.userDeclined`),
    which is the system's privacy setting refusing Fabric, Fabric shows the
    standard alert as a sheet on the call window ([S30]).
    - Title: "Fabric can't share your screen".
    - Informative text: "Allow Fabric in System Settings › Privacy & Security ›
      Screen & System Audio Recording."
    - Buttons: Cancel, then Open System Settings as the default button.
  - Every other failure (the picker cannot be shown, the stream fails to
    start, or the negotiation fails) during a call shows no alert and leaves
    the call as it was, with the failure text "Couldn't share your screen"
    (the failure-text rule above).
  - Before a call placed by sharing, the same rules hold for W14.3's Share
    My Screen… (CR-W14-24). Only the user-declined error shows the alert
    above, as a sheet on the main window, and no call is placed. Any other
    failure before the invite is sent (the picker cannot be shown, or
    capture fails to start) places no call either and shows a standard
    alert titled "Couldn't share your screen" with OK, since no call window
    exists to carry the text. W14.12 builds both alerts and W14.3's
    responder presents them; W14.12's checks
    `refusedScreenCaptureShowsSystemSettingsAlert` and
    `failedShareSaysCouldntShareYourScreen` cover both entry points.

Receiving a call placed by sharing (3.29 hands this side to this section). An
invite is placed by sharing when its `sdp_stream_metadata` lists an
`m.screenshare` stream and no `m.usermedia` stream, as Fabric's own invite
does (above) and as another client's may. An invite without metadata cannot
be told apart and rings as the video call it looks like.

- Ring mirror: the second line reads "Screen Sharing" in place of "Video
  Call", the name of what the caller offers, as Apple's Screen Sharing app
  names it. Accept is the green circle with `phone.fill`, because accepting
  sends the user's voice and no camera; its accessibility label is "Accept",
  as for any call.
- The answer: Fabric's answer carries one stream, purpose `m.usermedia`,
  holding the microphone's audio track and no video track. Accepting never
  starts the camera, and
  [D26]'s Join (3.29) and the ring notification's Answer answer the same
  way, under the answering fact.
- The window opens as the video window in the remote screen share state
  below: the shared screen aspect fit, the name capsule reading "Alice is
  sharing their screen", no peer camera tile, and no self-view tile, since
  this side has no video to preview.
- The camera circle reads "Turn On Camera" under the voice call's upgrade
  rule (the call can renegotiate and both sides may negotiate; the invite
  already describes its streams), and pressing it adds a video track to the
  `m.usermedia` stream through `m.call.negotiate`, as an upgrade does. The
  screen share circle follows the rules for a call placed without sharing.
- When the caller stops the share (`video_muted` true), the remote area
  shows the camera-off state, because the screen's video is still
  negotiated; the window returns to the audio window only when no video is
  negotiated.
- Transcript: [C11]'s line for this call reads "Screen sharing · 12 min" in
  place of "Video call · 12 min", on both sides, since the kind is read from
  the invite. A missed one stays "Missed call from Alice" with Call Back,
  which places an ordinary call under the first fact row. W14.5 draws [C11]
  and owns the line's check; this section decides its words.

Hold (the iPhone Phone app's in-call hold):

- The more menu (`ellipsis`) starts with "Hold Call" when all its facts hold,
  then a separator, then the device menu. While this side holds the call,
  the item reads "Resume Call". Hold is not added to the control row. It has
  no key equivalent; Full Keyboard Access reaches it through the more
  circle. While the item is disabled (before connect, or during another
  renegotiation), its reason is its accessibility help.
- This side holds the call. Its offer through `m.call.negotiate` sets the
  existing media inactive or send only (meanwhile the item is disabled with
  "Putting the call on hold…"). WebRTC's hold recommendation lets a holder
  that sends only keep sending (music on hold), so the direction alone does
  not stop the media. Fabric sends nothing while it holds:
  - From the moment Hold Call is chosen, before the offer is sent, every
    sender of this side (microphone, camera, screen) has its track replaced
    by none, so no microphone audio and no camera or screen frame reaches
    the peer, whatever direction the offer uses, while the offer is in
    flight, or if the peer ignores the direction. Screen capture pauses.
  - Each track's mute state is kept as it was. Resume Call puts every track
    back on its sender once the resume's answer is applied, at the mute
    state it had before the hold: a microphone muted before the hold stays
    muted, and a share continues with the same content.
  - A hold that fails puts the tracks back at once, as they were; a resume
    that fails leaves them off.

  What the window shows while this side holds:
  - Audio window: the status line reads "On hold" in place of the duration,
    in the sentence case of "Calling…" and "Connecting…".
  - Video window: the remote video becomes its last frame, held still and
    blurred (a Gaussian blur of the image, not a material) under `mediaDim`,
    with a centred "On hold" in 22 bold white. The self view dims to 50
    percent. The name capsule keeps the name.
  - When the remote area shows the camera-off state (the peer's camera was
    off, or no video is negotiated in the video window), there is no frame
    to blur: the 96 pt avatar stays, unblurred, and the held label sits
    `space12` below it.
  - The microphone, camera and screen share circles are disabled with the
    reason "The call is on hold" and keep the look of their kept mute
    states, so the row shows what Resume Call restores.
- The other side holds the call. Held means the peer's offer turns the audio
  m-lines already negotiated in the call (the microphone's, whichever stream
  carries it) send only or inactive. Video m-lines do not count, and an
  m-line new in that offer never counts: a peer that adds an `m.screenshare`
  stream offers it send only, and that is a remote screen share, not a hold.
  - Audio window: the status line reads "Alice put the call on hold".
  - Video window: the same still, blurred frame, or the avatar of the
    camera-off state, with the held label reading "Alice put the call on
    hold" in place of "On hold". The name capsule keeps the name, so the
    fact is stated once.
  - Only End and the more menu stay active, so this side can still hold or
    end the call.
- Both sides hold. Hold Call stays offered while the peer holds, so both can
  hold at once. The peer's hold wins the label: while the peer holds, the
  status line or the held label reads "Alice put the call on hold", whether
  or not this side holds too. When the peer resumes and this side still
  holds, it reads "On hold"; when this side resumes and the peer still
  holds, it keeps "Alice put the call on hold" and the media circles stay
  disabled. The more menu always follows this side alone: "Resume Call"
  while this side holds, "Hold Call" otherwise.
- A hold that fails leaves the call as it was, with the failure text
  "Couldn't put the call on hold". A resume that fails leaves the call on
  hold, with the failure text "Couldn't resume the call" (the failure-text
  rule above).
- Hold writes no timeline event, so the transcript's call tiles ([C11]) are
  unchanged. Window › Call Window is unchanged.

Camera upgrade and downgrade (FaceTime on the iPhone, where the camera button
of an audio call turns it into a video call):

- In a voice call, the audio window's camera circle is clear glass with
  `video.slash.fill` and the label "Turn On Camera" when the call can
  renegotiate and both sides may negotiate. It is not drawn otherwise, or
  before an answer is selected.
- Pressing it:
  1. Fabric asks for camera access if needed (`CaptureAccessPolicy`).
  2. A sending video track is added to the `m.usermedia` stream through
     `m.call.negotiate`. Meanwhile the circle is disabled with the help text
     "Turning on the camera…".
  3. When the answer is applied, the window becomes the video window with
     `standard` motion: remote video or the camera-off state below fills it,
     and the self view sits at the bottom leading corner. Under Reduce
     Motion this is a `quick` crossfade.
- Camera access refused: the standard alert, titled "Fabric can't use the
  camera", with the informative text "Allow Fabric in System Settings ›
  Privacy & Security › Camera.", Cancel, and Open System Settings as the
  default button. Nothing is negotiated; the call stays voice and the circle
  stays "Turn On Camera".
- An upgrade that fails keeps the audio window, with the failure text
  "Couldn't turn on the camera" (the failure-text rule above).
- In a video call, turning the camera off is the mute it is today. It is
  instant and is announced to the peer by `video_muted` in
  `m.call.sdp_stream_metadata_changed`. Fabric never sends a downgrade
  through `m.call.negotiate`, so the camera turns back on instantly. This is
  a recorded W14.12 choice: the spec allows a downgrade but does not require
  one.
- The window's layout follows whether the call has negotiated video in
  either direction, a camera's or a screen's. Mute states never resize it.
  When video is negotiated but neither side sends any, the video window
  shows the camera-off state rather than shrinking to the audio window.
- The other side adds video to a voice call: the window becomes the video
  window showing their video, and the camera circle stays "Turn On Camera"
  where it is drawn. The other side removes all video through
  `m.call.negotiate`, and this side sends none: the window returns to the
  audio window.

What the peer sends (`voip_events.md` "Streams"; `sdp_stream_metadata.yaml`
purposes `m.usermedia` and `m.screenshare`). These states come from the spec,
not from the references (1.4, 1.5).

- Which streams are drawn:
  - When the peer's invite or answer carried `sdp_stream_metadata`, a stream
    that the latest metadata does not list, or lists with a purpose other
    than `m.usermedia` and `m.screenshare`, is never drawn or played.
  - When it carried none, only the first incoming stream is used, shown as
    the peer's camera.
  - A track that belongs to no stream is ignored.
  - Each stream is drawn only in its own view, never into the other's.
- Which audio is played: the audio tracks of every listed `m.usermedia` and
  `m.screenshare` stream (without metadata, the first stream's). A stream's
  audio keeps playing when its `video_muted` turns true, so a peer that
  stops a share started before the call is still heard. As "Streams"
  recommends, `audio_muted` never silences a track on this Mac. Fabric draws
  no remote microphone mute, so an `m.screenshare` stream's `audio_muted`
  (which a call placed by sharing, Fabric's or another client's, may use for
  the caller's microphone) changes nothing on screen. A104's rule that extra
  streams are not rendered covers drawing only; it never drops this audio.
- Remote camera off: the peer's `m.usermedia` stream has `video_muted` true,
  or carries no video, or the peer sends no `m.usermedia` stream. The remote video view is hidden, not left black or
  frozen. In its place:
  - black fills the video area, and the peer's 96 pt avatar [C1] sits
    centred alone, as FaceTime shows a participant whose camera is off. The
    name stays in the name capsule only;
  - the name capsule, the self view and the control row stay where they
    are;
  - the remote view's accessibility label reads "Alice's camera is off".
- Remote screen share: the peer sends an `m.screenshare` stream whose
  `video_muted` is not true.
  - The shared screen fills the window, aspect fit (not fill), so nothing is
    cropped. Black fills the margins.
  - The peer's camera, when it is on, moves to a tile at the top trailing
    corner, `callSelfView` size with `selfViewRadius`.
  - The name capsule reads "Alice is sharing their screen".
  - In a voice call the window becomes the video window while the share
    lasts, with no camera tile when the peer's camera is off.
  - The share ends when the stream is removed, or when its `video_muted`
    turns true (a peer that stops a share started before the call, as Fabric
    does). The window then returns to the full-bleed camera, the camera-off
    state, or the audio window when the call has no video negotiated.
- Accessibility: Fabric announces these changes once each, within ES 1.8.9's
  cap:
  - "Call on hold" and "Call resumed";
  - "Alice put the call on hold" and "Alice resumed the call";
  - "Alice is sharing their screen" and "Alice stopped sharing";
  - "Alice's camera is off";
  - each failure text: "Couldn't share your screen", "Couldn't put the call
    on hold", "Couldn't resume the call", "Couldn't turn on the camera".

  The remote view's label carries the current state ("Alice's screen",
  "Alice's camera is off").

  While a remote share is drawn, the camera-off state is not drawn and not
  announced: a peer sharing with no camera, such as a caller who placed the
  call by sharing, is announced once as "Alice is sharing their screen" at
  connect, never also as "Alice's camera is off". If the share ends with the
  camera still off, "Alice stopped sharing" is announced, and the camera-off
  state then shows with its label but no second announcement.

Checks: `callWindowControlsAreLabelledAndActionable` unchanged; controls
auto-hide rules; render with a still image in place of the video view (Metal
views do not draw into `cacheDisplay`). The CR-W14-17 additions are checked
through the production composition, with a recording media engine, a fake
peer whose `version`, `sdp_stream_metadata` and power level each test sets,
an injected `SCContentSharingPicker` result, injected picker, capture and
negotiation failures, injected stop and content-change events from the
system's sharing menu bar item, and a recording accessibility announcer. No
test opens a real picker or triggers a permission prompt (ES 1.6.6 E5).
W14.3 checks the placing fact on its menu items and [D26]
(`callItemsAreOfferedOnlyWhereACallCanBePlaced`) and the invite of a call
placed by sharing (`shareMyScreenPlacesACallWhoseVideoIsTheChosenScreen`,
CR-W14-24). W14.12's checks add the microphone in that invite, the window
that follows, the alerts before the call, the placing fact on the ended
window's Call Back (with the menu items and [D26] agreeing with it in an
encrypted room), the answering fact on all three ways to answer, and the
receiving side of a call placed by sharing. W14.3 is built before W14.12,
so W14.12's checks drive [D26] in the production window. [C11]'s Call Back
is W14.5's to check, and the notification's Call Back and the posting of
the ring notification's Answer W14.14's (the first two fact rows).

- Placing and answering a call:
  - `callsOnlyInTwoMemberConversations` (unchanged)
  - `callBackFollowsThePowerToInvite` (production composition, an ended
    call window in a two-member room: with `m.call.invite`'s level above
    the user's in an unencrypted room, through its `events` entry and
    through `events_default`, Call Back is absent, never disabled; an
    `m.room.power_levels` change that lowers the level brings it back
    without reopening the window, and one that raises it removes it again;
    a third member joining removes it; for a guest account it is shown; in
    an encrypted room whose `m.call.invite` entry is above the user's level
    while `m.room.encrypted`'s is not, it is shown, and in one whose
    `m.room.encrypted` entry is above the user's level while
    `m.call.invite`'s is not, it is absent; in both encrypted rooms the
    Conversation menu's Start Video Call, Start Voice Call and Share My
    Screen… and the toolbar's [D26] (W14.3's items) are shown exactly when
    Call Back is, so an item shown where Call Back is absent, or hidden
    where it is shown, turns it red; in a room version 12 room whose
    `events_default` is 100, it is shown to the creator, whom `users` does
    not list; the same under the `spec-minimum` proxy profile)
  - `ringMirrorAcceptFollowsThePowerToAnswer` (production composition and
    window, an incoming call that rings for the user in a two-member room.
    Where the levels refuse the user `m.call.answer`, in an unencrypted room
    through its `events` entry and through `events_default`, and in an
    encrypted room through `m.room.encrypted`'s entry whatever
    `m.call.answer`'s says: the mirror draws Decline alone, and Decline stops
    the ring and sends no refused event; [D26] does not read Join and is the
    `video` menu item, disabled, or no item where the room also refuses
    `m.call.invite`; opening `Destination.call(account, room, call,
    .answer)`, as the ring notification's Answer does, shows the
    conversation with the mirror's Decline alone, sends no `m.call.answer`
    and shows no alert. With the level within reach, including an encrypted
    room whose `m.call.answer` entry is above the user's level while
    `m.room.encrypted`'s is not, and a room version 12 creator absent from
    `users` with `events_default` 100: Accept is drawn, [D26] reads Join, and
    the mirror's Accept, [D26]'s Join and that destination each send one
    `m.call.answer`. An `m.room.power_levels` change while the call rings
    adds or removes Accept and Join without a new ring. An answer the server
    refuses after Accept ends in the ended window with "Couldn't answer the
    call". A Join or an answer sent where the mirror draws Decline alone
    turns it red)

- Before the answer and before connect:
  - `controlsWaitForTheFactsBeforeTheAnswer` (Fabric calling: before an
    answer is selected the window has no screen share circle, no Turn On
    Camera and no Hold Call; after a version `"1"` answer with metadata they
    appear disabled with "Available when the call connects" and are enabled
    on connect; after a version 0 answer they never appear)
- Screen sharing during a call:
  - `screenShareControlSharesThroughNegotiate` (one `m.call.negotiate` adds a
    second stream, purpose `m.screenshare`, video only; the camera and
    microphone keep their state)
  - `cancelledPickerDuringCallChangesNothing`
  - `sharingStateShowsCapsuleAndFilledControl` (the capsule stays after the
    controls hide)
  - `stopSharingRemovesTheScreenStream` (the recording engine shows the
    screen track stopped and capture ended, and `video_muted` true sent,
    before the `m.call.negotiate` that removes the stream; the fake peer
    delaying its answer sends no further screen frame meanwhile; a removal
    the peer refuses or lets expire leaves the stream muted, shows no error
    and puts the circle back to "Share My Screen", and a new picker choice
    then unmutes that stream without `m.call.negotiate`)
  - `localShareInVoiceCallOpensTheVideoWindowWithPreview` (and stopping it
    returns to the audio window)
  - `systemMenuBarItemStopsOrChangesTheShare` (a stop from the menu bar
    item and a closed shared window stop the track and capture at once,
    before any `m.call.negotiate`, as the circle does)
  - `refusedScreenCaptureShowsSystemSettingsAlert` (the user-declined error
    only, during a call and before a call placed by sharing; its title, text
    and buttons in the HIG order; before the call no invite is sent; no
    screen-recording access is preflighted or requested at any point)
  - `failedShareSaysCouldntShareYourScreen` (during a call, a picker that
    cannot be shown, a stream that fails to start and a failed negotiation:
    no alert, the failure text for 3 s, shown with the controls hidden too,
    the call unchanged; before a call placed by sharing, the "Couldn't share
    your screen" alert and no invite)
- A call placed by sharing:
  - `callPlacedBySharingSendsOneStreamWithTheMicrophone` (the invite's
    metadata lists one stream, purpose `m.screenshare`, holding the audio
    and screen tracks and no camera track; the microphone circle sets that
    stream's `audio_muted`; the outgoing window shows the circle in the
    sharing state, enabled, and Stop Sharing works before the answer)
  - `stopSharingInACallPlacedBySharingMutesTheScreenTrack` (with a version 0
    peer and with a version `"1"` peer: no `m.call.negotiate` is sent,
    `video_muted` turns true, the circle stays as "Share My Screen", and a
    new picker choice restarts the share on the same track without
    `m.call.negotiate`; with no camera, the share preview leaves and no
    self-view tile is drawn until the restart; a stop made while the call
    rings is followed, right after the answer is selected, by one
    `m.call.sdp_stream_metadata_changed` with `video_muted` true, and none
    is sent when nothing changed since the invite)
  - `incomingCallPlacedBySharingRingsAsAShare` (the fake peer's invite lists
    one `m.screenshare` stream and no `m.usermedia` stream: the ring mirror
    reads "Screen Sharing" with a `phone.fill` Accept; accepting, from the
    mirror and from [D26]'s Join, sends an answer whose metadata lists one
    `m.usermedia` stream, and the recording engine shows an audio track and
    no video track and the camera never started; the window opens in the
    remote screen share state with no self-view tile; with a version `"1"`
    invite and both sides able to negotiate, Turn On Camera is drawn; the
    peer's `video_muted` turning true shows the camera-off state; an invite
    with an `m.usermedia` stream, or with no metadata, rings as "Video
    Call")
  - `callPlacedBySharingCameraCircleFollowsThePeer` (a version `"1"` answer
    with metadata: Turn On Camera appears once the answer is selected and
    adds an `m.usermedia` stream through `m.call.negotiate`; a version 0
    answer, or one without metadata: no camera circle at any stage)
- Hold:
  - `holdMenuItemTogglesHoldAndStatusShowsOnHold` (drives
    `CallUserAction.setHold` through the production registry; in a video
    call with the camera on and a share running, the recording engine
    records no audio, camera or screen frame sent from the moment Hold Call
    is chosen until the resume's answer is applied, with the offer inactive
    and again with it send only, and with the fake peer delaying its
    answer; after Resume Call each track sends again at its earlier mute
    state, so a microphone muted before the hold stays muted and sends
    nothing)
  - `holdPausesTheShareAndResumeContinuesIt`
  - `remoteHoldShowsHeldStateAndDisablesMediaControls` (the centred label
    states the hold and the capsule keeps the name; over the camera-off
    state the avatar stays unblurred with the label below it)
  - `remoteScreenShareOfferIsNotReadAsHold` (a peer's `m.call.negotiate`
    adding a send-only `m.screenshare` m-line shows the share, no held
    label, and leaves the microphone, camera and share circles enabled; a
    later offer turning its existing audio m-line send only is read as hold)
  - `bothSidesHoldingShowsThePeersHold` (the peer holds, then this side
    holds: the label reads "Alice put the call on hold" and the more menu
    "Resume Call"; the peer resumes: "On hold"; in the other order, this
    side resuming while the peer holds keeps the peer's label and the
    circles disabled)
  - `failedHoldLeavesTheCallAsItWas` (the tracks send again at once, at
    their mute states)
  - `failedResumeLeavesTheCallHeldAndSaysCouldntResume`
- Camera upgrade:
  - `cameraControlInVoiceCallUpgradesAndSwitchesLayout`
  - `refusedCameraAccessDuringUpgradeShowsAlertAndKeepsVoice`
  - `failedUpgradeKeepsTheAudioWindow` ("Couldn't turn on the camera" for
    3 s)
  - `remoteVideoUpgradeSwitchesToVideoLayout`
  - `remoteVideoDowngradeReturnsToTheAudioWindow`
  - `cameraOffInVideoCallMutesWithoutRenegotiating`
- Remote streams:
  - `remoteCameraOffShowsAvatarNotBlackVideo` (the avatar alone, the name in
    the capsule only)
  - `remoteScreenShareFillsWindowWithCameraTile`
  - `remoteScreenShareEndedRestoresCameraLayout` (by removal and by
    `video_muted`)
  - `streamsWithoutMetadataUseOnlyTheFirst`
  - `unlistedOrUnknownPurposeStreamsAreNotDrawn` (an unlisted stream, a
    stream with an unknown purpose and a streamless track are neither drawn
    nor played)
  - `screenShareStreamAudioIsPlayed` (the fake peer sends the invite that
    `callPlacedBySharingSendsOneStreamWithTheMicrophone` records from
    Fabric: one `m.screenshare` stream with audio and screen tracks. Fabric
    answering plays that audio track, keeps playing it after the stream's
    `video_muted` turns true and while its `audio_muted` is true, and draws
    nothing for `audio_muted`; an `m.usermedia` stream's audio beside it is
    played too)
- Accessibility:
  - `callStateChangesAreAnnouncedOnce` (each announcement above once per
    change, the four failure texts included, none repeated by a redraw; a
    peer sharing with no camera is announced as sharing only, never also as
    camera off, and after its share stops only "Alice stopped sharing" is
    announced)
- Gating:
  - offered when supported: `negotiatedControlsOfferedForEveryVersionButZero`
    (invite and answer at `"1"`, `1`, `"0"` (a string, so it counts as
    `"1"`), `"2"` and `"1.1"`, with Fabric calling
    and with Fabric answering, metadata present and both power levels high
    enough: Hold Call, Turn On Camera and the screen share circle are drawn)
  - absent when unsupported: `negotiatedControlsAbsentWhenEitherSideIsVersionZero`
    (Fabric calling with a version 0 answer, and Fabric answering a version 0
    invite: the item and circles are never drawn, disabled or not, at any
    stage, while remote video is still shown)
  - `screenShareAbsentWhenPeerSendsNoStreamMetadata` (in both directions;
    in the same voice call Hold Call and Turn On Camera are still drawn,
    so a control hidden for want of metadata that does not need it fails)
  - `negotiatedControlsAbsentWithoutPowerToNegotiate` (in an unencrypted
    room, the user's level below the `m.call.negotiate` entry, the peer's
    level below it, and `events_default` above both with no entry; an
    `m.room.power_levels` change during the call removes and restores them;
    in an encrypted room whose `m.call.negotiate` entry is above both levels
    while `m.room.encrypted`'s is not, the controls are drawn, and with
    `m.room.encrypted`'s above the peer's level they are absent; in a room
    version 12 room with `events_default` 100, where the user is the
    creator not listed in `users` and the peer's level reaches 100, they
    are drawn)
  - `mutesHoldWhenTheRoomRefusesStreamMetadataChanges`
  - `callControlsIgnoreAdvertisedVersions` (under the `spec-minimum` proxy
    profile, and with a server advertising only v1.1, a version 1 peer gets
    the same controls)
- Renders of [S25], each with still images in place of the video views: an
  outgoing call before the answer, an outgoing call placed by sharing before
  the answer, sharing in a video call with the camera tile above the share
  preview, a share started from a voice call, held by this side, held by the
  peer, held over the camera-off state, upgraded, remote camera off, remote
  screen share with the camera tile, a failure text in the name capsule
  with the controls hidden, the ring mirror of a call placed by sharing
  ("Screen Sharing", `phone.fill` Accept), the window of an answered call
  placed by sharing, and the ring mirror with Decline alone.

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
- The intent shows nothing the privacy level hides, because the system draws
  its person's name and avatar and its group name whatever the posted title
  says:
  - `full`: as above, the intent's `content` being the body of PN's table or
    of the content table below.
  - `senderOnly`: the intent is donated, since the title and subtitle already
    name the sender and the conversation, and its `content` is the body
    ("New message", or the content table's body), never the preview.
  - `hidden`: no intent is donated for any message, whatever its
    authenticity. The notification is the plain app-icon one with PN's hidden
    row: title "Fabric", no subtitle, body "New activity", and no sender
    name, avatar, conversation name or `conversationIdentifier`, on both Q2
    branches.
- Title: the conversation name (sender for DMs); subtitle: the sender in
  groups, and the account when there are several; body: the preview per PN's
  privacy level.
- Actions per category follow the HIG: drop "Open" from `responseNotSent`,
  `health` and `quarantinedActivity`; keep Reply and Mark as Read, Accept and
  Decline, Call Back, Verify and Ignore.
- A verification request whose `methods` hold none that Fabric offers
  (`end_to_end_encryption.md`: tell the user and let them reject it, without
  cancelling) posts in the category `verificationRequestUnsupported` (PN
  1.7.10, CR-W14-23): Ignore only, no Verify; the body is the card's
  sentence of [S14] ("Alice wants to verify, but their device doesn't offer
  a method Fabric supports."), and the placeholder when previews are hidden
  stays "Verification request". Ignore sends `cancelVerification` with
  `m.user`, as the `verificationRequest` category's Ignore does. The
  notification is withdrawn when [S14]'s card goes: the earlier of the
  request's timestamp plus 10 minutes and its receipt plus 2 minutes, a
  matching cancel, or another own device's `m.key.verification.ready`.

Message content table. A message notification also carries the sender's
authenticity when it is one of two exceptions: the session was created by
another user's cross-signed device (EI `otherUsersDevice(owner)`, a bridge
bot encrypting for its users, spec `end_to_end_encryption.md` lines 81 to 91,
which says the client "MUST annotate the message with a warning"), or the
sending device is not cross-signed by its owner (EI `notCrossSigned`, spec
lines 68 to 71, collapsed by owner decision 16, answer 5). PN's builder puts
it in the typed text (W7.2's repair, CR-W14-16); W14.14's presenter lays it
out as below. Alice is the claimed sender and "Telegram Bridge" the session
owner's name in the warning line (below); both are wrapped in FSI/PDI like any
sender label (PN 1.7.10).

Only the body changes. Title and subtitle stay those of the bullets above in
every row but `hidden` (the room, or Alice in two-member rooms; Alice in groups; the
account when there are several), and other messages keep PN 1.7.10's table.

| Authenticity | Privacy | Body |
|--------------|---------|------|
| `otherUsersDevice` | `full` | line 1: "Unconfirmed sender, via Telegram Bridge"; line 2: the preview |
| `otherUsersDevice` | `senderOnly` | "Unconfirmed sender, via Telegram Bridge" alone, in place of "New message" |
| `notCrossSigned` | `full` and `senderOnly` | "Alice sent a message from an unverified device", and no preview of any kind (text, emote, file name, poll question, media kind) in the body, the intent's `content` or the presented row |
| either | `hidden` | "New activity", title "Fabric", no subtitle, as for any message; on the Q2 branch no intent is donated, so no sender name or avatar shows (the bullet above) |

- The bridge line is the warning the spec asks for: it says first that the
  sender is not confirmed, then whose session carried the message. It is one
  line of its own in the body, never folded into the title or subtitle and
  never replacing the sender's name: plain body text, no symbol, no colour
  (system notification text has none). It leads the body because the reader must
  meet the caution before the text written under Alice's name, as Mail puts
  its cautions ("Mail thinks this message is Junk Mail.") above the message, not
  after it; Messages' system notes ("Sent as Text Message") follow the
  content only because they are not cautions. Placed first, it is also what
  a Notification Center stack and VoiceOver show and read first.
- One line: the line holds at most 46 visible characters in the base
  language, counted as grapheme clusters without the FSI and PDI marks
  around the name (each mark is a cluster of its own, so the posted string
  is up to 48). The fixed text takes 24, so the session owner's name in the
  line is at most 22, chosen so that it never hides who the owner is:
  - DC's label for the session owner when it is a display name of at most
    22 visible characters that is not ambiguous in the room (DC's
    "name (user ID)" form), holds no default-ignorable code point
    (zero-width characters, joiners, bidi controls: Unicode's
    `Default_Ignorable_Code_Point`), and neither equals nor contains Alice's
    display name once both are reduced to a comparison form: NFKC, then
    transliterated to Latin (`StringTransform.toLatin`, so a Cyrillic "А"
    or Greek "Α" compares as "A"), then folded case-, diacritic- and
    width-insensitively with whitespace runs collapsed to one space (DC's
    search normalisation, D17, plus the transliteration);
  - otherwise the session owner's user ID: a display name is never cut, so
    a bot named "Alice", "Alice " followed by padding, "Аlice" with a
    Cyrillic first letter or "Al" and "ice" joined by a zero-width space
    shows as "@telegrambot:t2bot.io", never as a name that reads as
    Alice's. The user ID is also what shows while a name is pending (PN
    1.7.10).
  - A user ID longer than 22 visible characters keeps its server name
    whole and loses the end of its localpart, marked "…"
    ("@whatsappbridgebot:example.org" shows as "@whatsapp…:example.org");
    the localpart keeps at least its first character. When the server name
    leaves no room for that, the user ID is shown whole and the line wraps:
    the server name is what tells the bot from Alice, so it is never cut.
  Why Fabric can't confirm the sender, and what to do, stays with the
  bubble's glyph and its popover (3.8.3, W14.5).
- String keys of their own: `notificationUnconfirmedSenderVia` (the session
  owner's name in the line) and `notificationFromUnverifiedDevice` (the
  claimed sender's label). Neither is shared with the bubble or its popover,
  whose text W14.5 defines in 3.8.3 and surface-map 14.1.
- On the Q2 branch at `full` and `senderOnly` the intent's sender `INPerson`
  stays the claimed sender with the claimed sender's avatar; the session
  owner never becomes the person or the avatar. At `hidden` there is no
  intent. The body is the table's body, so the warning and the
  withheld content survive `updating(from:)`.
- Other authenticity values (`unauthenticatedSource`, `deletedDevice`,
  `identitylessDevice`, `senderIdentityChanged`, `crossSignedUnverifiedUser`,
  `sharedByInviter`, `verified`) change nothing here: the body is PN
  1.7.10's, with no warning line and no sentence, and the transcript's glyph
  carries them (3.8.3). `identitylessDevice` (a user who publishes no
  cross-signing identity) deliberately follows EI 1.23's split, which keeps
  it apart from `notCrossSigned`, so the notification shows the preview as
  the bubble shows the message; if EI and W5.1 ever collapse it too, the
  notification takes the `notCrossSigned` row with the bubble.
- A placeholder that late decryption turns into a message (PN 1.7.6) takes
  its row of the table in the same silent update: a bridged message gains
  the warning line, and an unverified device's message gets the sentence and
  never its content.
- A notification keeps the row it was built with at commit time. A later
  change in the message's authenticity (the device cross-signed afterwards,
  the session creator's keys arriving after the first `/keys/query`) shows
  in the transcript (3.8.3), not in a posted notification: it is not one of
  PN 1.7.8's update causes, and content withheld at commit time is never
  added later.
- A reply in a thread from a bridged or unverified device takes the same
  row. Thread grouping and the Reply and Mark as Read actions are unchanged;
  Reply answers in the thread (PN 1.8.7).
- VoiceOver reads the notification's title, subtitle and body in order, so
  the warning line is heard before the preview.
- Gating fact: none. These lines annotate received content, which owner
  decision 15 (3.0) shows whatever the server, room version or account
  access; they follow only the event's authenticity, which EI computes per
  message. They appear identically for guest and member accounts and on a
  server that advertises only an old spec version.

Checks: content and action table tests with the recording presenter; PN
suites unchanged; the authenticity rows of the content table on both Q2
branches, for text, emote, file, poll and media messages; at `hidden` the Q2
branch donates no intent and shows no sender name, avatar or conversation
name; the seven other
authenticity values keep PN 1.7.10's body; both authenticity cases through
the production composition.

### 3.28 Dock

- Badge: PN's `DockBadge.value` through `NSDockTile.badgeLabel`, unchanged.
- Dock menu (`applicationDockMenu(_:)`), in this order: the "Not Delivered"
  section and its separator, only while a message is not delivered (below);
  a "Mentions" section header; up to five conversations with highlights from
  every signed-in account, newest highlight first; "Show All Mentions"; a
  separator; New Message. "Show All Mentions" belongs to the section, so it
  sits above the separator, never below it.
- Records: the section and the list it opens read only the highlight records
  of the stored, bounded history of highlight and notify decisions that
  W7.2's repair adds (CR-W14-16): mentions of the user, @room, keyword and
  highlight-rule matches. A record that only notifies (a room whose rule
  notifies for every message) is in neither, by the owner's ruling of
  2026-10-22 on decision 16, answer 17 (the Mentions list holds highlight
  records only).
- "Show All Mentions" opens the Mentions list (owner decision 16, answer 17,
  which names the Dock menu's Mentions header as the route). The header
  stays a `sectionHeader`, which a menu never lets the user choose, so the
  route is the section's last item, right after the conversations whose
  list it continues.
- Choosing a conversation activates Fabric and opens it in the main window,
  first switching the window to the conversation's account when it shows
  another, as choosing an account in the Filter menu does (3.19).
- One account signed in: "Show All Mentions" activates Fabric, brings the
  main window forward (opening it if it is closed) and calls W14.4's
  Mentions route: the entry point of [S5] that sets the window's scope to
  Messages, leaving any space scope, and chooses Filter By > Mentions with
  Unread, People and Tags off. The list is then the account's highlight
  records in all its conversations, encrypted rooms included, newest first;
  "All" in the title means all conversations.
- Two or more accounts signed in: each conversation item carries its
  account's display name as `NSMenuItem.subtitle`, and "Show All Mentions"
  is a submenu of the accounts, drawn and ordered as the Filter menu's
  accounts section draws them (avatar, display name, user ID as subtitle,
  3.19) but without a checkmark, since choosing one is an action, not a
  state. Choosing an account switches the window to it, as the Filter menu
  does, then calls the same route. A window shows one account at a time
  (3.19), and every account, guest or member, has its own list, as W14.4
  reads answer 17's "every account"; the submenu puts each account's list one
  choice away, so no item named "All" opens a list that leaves out a mention
  listed above it. (Opening on the account of the newest listed mention was
  rejected: with mentions in two accounts it still hides one account's.)
- With no mentions the header is followed by "Show All Mentions" alone; with
  one account it opens the list's empty state that W14.4 gives it ("No
  Mentions", [C21]), and with several the submenu still lists every account.
  Offline it stays enabled: the list reads stored records.
- "Not Delivered" section: this is the Dock menu place that 3.11 gives a
  failure the user is not looking at. It is drawn only while a message of a
  signed-in account is in one of the red phases of 3.11's table, `blocked` or
  `failed` ("Not Delivered" or "Not Sent · …"), read from `RoomSummary`'s
  send-queue state, the fact the row's failed preview [C4] reads. Items: a
  "Not Delivered" section header, then up to five conversations that hold
  such a message, newest failure first, then a separator before the
  "Mentions" header. With several accounts each item carries its account's
  display name as `NSMenuItem.subtitle`, as the mention items do. Choosing
  one activates Fabric, switches the window to the conversation's account
  when it shows another (3.19), opens the conversation and scrolls to its
  oldest message that is still not delivered, the one holding back any
  queued behind it (C54); that row's red icon carries the reason and the
  fixes. The Dock menu offers no Try Again itself, because it has no room for
  the reason and a retry should not be made blind. A conversation leaves the
  section when none of its messages is blocked or failed (sent after Try
  Again, deleted, or the conversation forgotten). Messages that wait
  (`queued`, `sending`, every `waiting(...)` reason, a suspended account's
  parked send) never show red, so they never list their conversation. A
  sixth such conversation is not listed; its row preview still says "Not
  Delivered". The section has no "Show All" item, because the sidebar has no
  filter for failed sends to open.
- Temporary states: while an account's store cannot be read (the window's
  "Store cannot open" state [S31], or the keychain unavailable, C56), and
  while the account is locked (`session(.restricted(.locked))`, account
  locking, v1.12; 3.20 hides its list so that no name or preview of the
  account shows, as the spec asks), the menu lists none of that account's
  conversations in either section, and its "Show All Mentions" entry is
  disabled (the item itself with one account, that account's submenu item
  with several). The entry would call W14.4's route, which chooses Filter By
  > Mentions, and the locked window disables that filter (3.3). The entry is
  enabled again, and the conversations return, once the store opens or the
  lock lifts (W12.1's repair clears `RestrictionBoard` when a rate-limited
  `/sync` succeeds). A lock stored before a relaunch applies from the first
  menu Fabric builds, as it does to the window's first frame (3.20). Each is a
  temporary state, so the entry is disabled, not removed (owner decision 15).
  Other accounts' conversations and entries are unaffected.
- New Message is enabled exactly when File > New Message is (3.29): it is
  disabled while the window's account is locked, as 3.3 and 3.20 disable
  File > New Message, and enabled again when the lock lifts or the window
  switches to an account that is not locked. A locked account the window
  does not show leaves it enabled, since New Message opens in that window.
- With no account signed in (the window shows sign-in [S22]) the Mentions
  section is absent: there are no records to list.
- Accessibility: standard menu items; VoiceOver reads the "Not Delivered"
  header when it is drawn and each of its conversations' names, the
  "Mentions" header, each conversation's name (with several accounts, then
  its account: "Book Club, Personal"), "Show All Mentions" (with several
  accounts, "Show All Mentions, menu", then each account's name), and a
  disabled entry as dimmed; the arrows and Return work as in any menu. The
  window then announces "Mentions", as W14.4's scope change does.
- Gating fact: none. The Mentions list comes from Fabric's own notification
  records, which every account keeps, guest or member, whatever the server
  advertises; the spec's `GET /notifications` is not used. The "Not
  Delivered" section reads Fabric's own send queue. Neither depends on a
  server fact; only the temporary states above disable an entry.

### 3.29 Menus and keyboard

References: the menu bar in 10a, 12 and 24a (Messages, File, Edit, View,
Conversation, Format, Window, Help).

Menu bar in Messages' order:

| Menu | Items and keys |
|------|----------------|
| Fabric | About Fabric, Settings… ⌘,, Services, Hide Fabric ⌘H, Hide Others ⌥⌘H, Show All, Quit Fabric ⌘Q |
| File | New Message ⌘N, New Group or Room… ⇧⌘N, Create Space…, Browse Public Rooms… ⌘J, Close Window ⌘W, Print… ⌘P |
| Edit | Undo, Redo, Cut, Copy, Paste, Paste and Match Style ⌥⇧⌘V, Paste as Formatted Markdown, Delete, Select All, Find (Search ⌘F, Find in Conversation ⌥⌘F, Find Next ⌘G, Find Previous ⇧⌘G, Use Selection for Find without a key [D16]), Spelling and Grammar, Substitutions, Speech, Emoji & Symbols ⌃⌘Space |
| View | Show Sidebar ⌃⌘S, Show Details ⌥⌘I, Messages ⌃⌘1, spaces ⌃⌘2 to ⌃⌘6, Unread ⌃⌘7, People ⌃⌘8, Mentions ⌃⌘9, Use Compact Rows, Show Times, Show Joins and Leaves, Bigger ⌘+, Smaller ⌘−, Actual Size, Enter Full Screen ⌃⌘F |
| Conversation | Reply… ⌘R, Reply in Thread… ⇧⌘R, Tapback… ⌘T, Edit Last Message ⌘E, Mark as Read or Unread ⇧⌘U, Hide Alerts ⌥⌘M, Pin, Move to Low Priority or Remove from Low Priority, Tags › (CR-W14-18), Copy Link to Conversation (CR-W14-18), Start Video Call, Start Voice Call, Share My Screen…, Next Conversation ⌃Tab, Previous Conversation ⌃⇧Tab, Next Unread ⌥⇧↓, Previous Unread ⌥⇧↑, Go to Pinned 1 to 9 ⌘1 to ⌘9, First Unpinned ⌥⌘1, Jump to Latest ⌘↓, Jump to First Unread ⇧PageUp, Jump to Date… ⇧⌘T (only where the server and account offer it, [S8.6]), Back ⌘[, Forward ⌘], Verify Alice…, Leave Conversation…, or over a held conversation Forget Conversation… or Remove from List… (CR-W14-18) |
| Format | Bold ⌘B, Italic ⌘I, Underline ⌘U, Strikethrough ⇧⌘X, Add Link… ⌘K, Inline Code ⌥⌘K, Quote, Bulleted List, Numbered List, Code Block |
| Window | Minimize ⌘M, Zoom, Fabric ⌘0, Call Window, Bring All to Front |
| Help | Fabric Help, Export Logs…, Report a Problem…, Contact Server Support… (hidden when the window's account's support document lists no contact or support page, [S30]) |

Sidebar items (CR-W14-18, W14.4). View's Mentions ⌃⌘9 chooses the Filter
menu's Mentions [S5] and is on every account. In the Conversation menu, Tags ›
(the account's user tags with checkmarks, a separator, New Tag…) and Copy
Link to Conversation follow W14.3's Move to Low Priority, without keys, and
act on the shown conversation under the gating facts of their [S4] row
actions. One rule covers the row items of this menu (Pin, Mark as Read or
Unread ⇧⌘U, Hide Alerts, Move to Low Priority, Tags › and Copy Link to
Conversation), the same rule as the gated-items paragraph below. For a
guest, Pin, Hide Alerts, Move to Low Priority and Tags › are hidden
(`isHidden`), as they need a full account (tags need
`AccountCapabilities.tagRoom`, push rules
`AccountCapabilities.setRoomNotificationLevel`, ES 1.4.7); Mark as Read or
Unread and Copy Link to Conversation stay. Over a held conversation,
which the user is no longer in, every row item except Copy Link to
Conversation is hidden. Shown and disabled while no joined conversation is
shown: none selected, a room preview, or an invite, because the user may
still join (owner decision 15: a temporary state); the guest's hidden items
stay hidden there. A row's own context menu leaves out what does not apply
to it, as Apple's context menus do, so an invite row's menu has none of
these items ([S4]'s row actions). Mark as Read or Unread reads Mark as
Unread for a read conversation and Mark as Read otherwise, on every server
and account.

A held conversation is the term [S4] defines (CR-W14-18); this section
uses it and does not define it. Under owner decision 16, answer 18, the
Conversation menu meets three cases. A leave started on this Mac (the
Conversation menu's Leave Conversation…, or the row's menu, swipe or
VoiceOver action) is held once the server confirms it; while the leave is
queued the conversation is still joined, and the menu keeps its joined items
and shows Leave Conversation… disabled until the server confirms or refuses
it (CR-W14-19). A conversation the user was removed or banned from is held
and stays in the list with a line saying so, whichever conversation was
open when it happened, and selecting it later shows the same menu. A
conversation the user left on another device is never held: it leaves the
list, and if it was shown the menu reads as with no conversation selected.

Over a held conversation, Leave Conversation… gives its place to the
item [S4] puts there for the held row: Forget Conversation…, shown on a full
account (`AccountCapabilities.forget`) unless the server's
`m.forget_forced_upon_leave` has `enabled` true; never disabled, because a
row is held only once its leave, removal or ban is confirmed; it opens the
forget alert (3.30). Where Forget is not shown, a removed or banned
conversation offers Remove from List… in its place (the server forgets on
leave, or a guest; [S4], the remove alert of 3.30), and a conversation left
from this Mac offers neither. Pin, Mark as Read or Unread, Hide Alerts,
Move to Low Priority and Tags › are hidden there; Copy Link to Conversation
stays. W14.3 declares the selectors `copyConversationLink(_:)`,
`toggleUserTag(_:)`, `newTag(_:)`, `forgetConversation(_:)` and
`removeFromList(_:)` in `FabricMenuActions` with the rest of the bar
(`removeFromList(_:)` is CR-W14-18's request to W14.3, 4.4). Its
Conversation menu's `menuNeedsUpdate(_:)` decides whether Tags › is shown,
by the same facts as Pin, and hides the joined-room items when the shown
conversation's own membership is `leave` or `ban`. W14.4 registers the five
responders and fills the Tags submenu's items in the submenu's own
`menuNeedsUpdate(_:)`; it never hides Tags › itself. These paragraphs are
the one text for the sidebar items and the held conversation; W14.3's
gated-items text and its checks follow them (CR-W14-18's request to W14.3,
4.4).

The Go and Room menus of ES go; their items move as listed. ⌥⌘R, ⇧⌘M and ⇧⌘T
are freed; ⇧⌘T then goes to Jump to Date…, Calendar's key for its Go to Date
(CR-W14-26). There is no New Window item and no Open in New Window (untraced,
section 1.4). Menu item images stay automatic (hidden on macOS 27) except the
groups of section 2.8. Every item maps to a row of the trace table (1.5).

The message items' rows for W14.3's table of gated items (W14.6,
CR-W14-20). Reply…,
Reply in Thread… and Tapback… act on the selected message, or the last one
when none is selected; Edit Last Message on the account's last own message
(D16). All four read the
facts of 3.8.5 and [C9] for the shown conversation. Over a held
conversation [S4] (left on this Mac, removed or banned) each is hidden, as
the table's other items are, because the account's membership is not
`join`. In an upgraded room (an `m.room.tombstone` with a
`replacement_room`, where [C14] shows its "Room upgraded" row) each is
hidden too, for every power level, under 3.8.5's upgraded-room rule. None
is disabled offline, because each one's send queues. W14.6's
transcript responder implements the four selectors. It answers through
`FabricMenuVisibility` whether each item shows (the mechanism the Help
menu's Contact Server Support… uses), so W14.3's Conversation menu
`menuNeedsUpdate(_:)` hides it, and its `validateMenuItem(_:)` gives the
enabled state.

| Item | Shown when (gating fact) | Disabled only while | Does |
|------|--------------------------|---------------------|------|
| Reply… ⌘R | the account's membership is `join` and its power reaches the send level of the composer's type on the wire (`m.room.message`, or `m.room.encrypted` in an encrypted room; `RoomCapabilities.send`), and the room is not upgraded (no `m.room.tombstone` with a `replacement_room`, which hides it for an admin too), exactly when [C14] shows the field. No advertised version gates it (3.8.5) | no joined conversation is shown; the transcript has no message a reply can answer; the target has no event ID yet | opens the reply overlay [C27] on the target |
| Reply in Thread… ⇧⌘R | as Reply… | as Reply…, and while the target's content carries `m.relates_to` or the thread overlay is open (`threading.md`, 3.8.5) | opens the overlay on the target's thread, starting one when it has none |
| Tapback… ⌘T | the account's membership is `join` and its power reaches the level of the reaction's type on the wire (`m.reaction`, or `m.room.encrypted` in an encrypted room; [C9]), and the room is not upgraded (3.8.5) | no joined conversation is shown; the room's power levels, or the encryption that decides the answer, are not yet known; no message to react to; the target has no event ID yet | opens the [C9] picker on the target |
| Edit Last Message ⌘E | as Reply… (an edit is sent as a message, `event_replacements.md`) | no joined conversation is shown; the account has no own message here that can be edited; that message has no event ID yet | starts edit in place [C26] on the account's last own message that can be edited (D16) |

Ownership (section 4.3): W14.3 builds the whole menu bar in wave B. Every item
sends a selector declared in `FabricMenuActions` (a protocol in
`Sources/FabricUI/Menus/`); until a wave-C package registers a responder for
it, `validateMenuItem(_:)` in the shell returns false, so the item is visible
and disabled. Each wave-C package implements its selectors in its own
responders. W14.3 also declares `FabricMenuVisibility` beside
`FabricMenuActions` and implements the Help menu's `menuNeedsUpdate(_:)`
(CR-W14-25), which the gated Help item below uses. W14.3's
`mainMenuFollowsTheSpecTable` checks titles, keys, order, selectors and the
trace mapping; W14.15's `everyMenuItemIsReachableAndEnabled` checks the
responder chain once every package is in.

Help > Contact Server Support… (CR-W14-25) is gated by a server fact, so it
is hidden (`isHidden = true`) rather than disabled where that fact says there
is nothing to show. Its own mechanism: the Help menu's `menuNeedsUpdate(_:)`
(W14.3) asks the registered responder of
`FabricMenuActions.contactServerSupport(_:)` whether to show the item,
through `FabricMenuVisibility` (with no responder registered the item is
shown and disabled like every stub). W14.13's responder answers from the
window's account's `supportOffer` (`offered`, `unknown` or `absent`, [S30]):
shown for `offered` and `unknown`, hidden for `absent`, and back when a later
read finds a contact or a support page. Both menu checks treat it as present
on a server that publishes a support document and hidden on one that answers
404.

Items gated by server, room or account facts (owner decision 15, CR-W14-24). Each
is hidden (`isHidden = true`) when its fact says the action cannot work for
the account or for the shown conversation. Hiding is decided in the
Conversation menu's `menuNeedsUpdate(_:)` and in validation, and the item
comes back when the facts change. An item is disabled only for the temporary
states listed: no joined conversation shown (none is selected, or a preview
or an invite is shown, which the user may still join), offline, and pending
work. The call items are the one exception: their facts describe the joined
room, so they are hidden over a preview or an invite (their row says why).
Over a held conversation [S4] (CR-W14-18; the cases above), every item
of this table is hidden, as the row's own menu hides them, and [S4]'s held-row
item takes Leave Conversation…'s place; the user has left, so this is not a
temporary state. The tag items follow one rule: Pin, Move to Low Priority
and W14.4's Tags › are hidden for a guest and over a held conversation,
and shown and disabled with no conversation, a preview or an invite.

Key equivalents of hidden items: a hidden item takes no key, so W14.3 handles
⌥⌘M in the main window's `performKeyEquivalent(with:)` while Hide Alerts is
hidden for a guest. With a joined conversation shown, it shows ES 1.4.7's
explanation sheet (3.22) with the new sentence "Guest accounts can't change
alerts.", Create Account… and Not Now, as ⌘N does, and sends nothing. In
every other case, a key whose item is hidden or disabled beeps
(`NSSound.beep()`), as AppKit does for an unavailable key equivalent.

The two new items have no key equivalent; their selectors are
`FabricMenuActions.toggleLowPriority(_:)` and `shareMyScreen(_:)`. W14.3
implements the responders of every row below in `MainWindowController`,
because it owns `RoomActions` and the call entry point, except Jump to Date…,
whose responder is W14.5's; W14.3 decides that item's visibility with the
rest. W14.4's context menu
calls the same `RoomActions` with the same facts (its row actions of 3.4,
CR-W14-18), and W14.12 draws the call window that follows. Tags › and Copy
Link to Conversation are W14.4's (CR-W14-18); this table does not repeat
them.

| Item | Shown when (gating fact) | Disabled only while | Does |
|------|--------------------------|---------------------|------|
| Pin, or Unpin when the conversation is pinned | the account may tag rooms (`AccountCapabilities` `tagRoom`; a guest's tags need a full account, ES 1.4.7). Tags are in every spec version, so no advertised version gates it | no joined conversation is shown | `RoomActions.pin` or `unpin`. Pin first removes `m.lowpriority` from a Low Priority conversation, so Unpin later returns it to the main list, not to Low Priority |
| Hide Alerts ⌥⌘M, or Show Alerts | the account may set per-room notification levels (`AccountCapabilities` `setRoomNotificationLevel`, the per-room notification row of ES 1.4.7: push rules need a full account). Push rules are in every spec version, so no advertised version gates it | no joined conversation is shown; the room's first `RoomNotificationState` read is still loading | the per-room notification edit of 3.4 and 3.13, through W7.2's backend |
| Move to Low Priority (after Pin), or Remove from Low Priority | shown: the account may tag rooms (`tagRoom`), as for Pin. Title: Remove from Low Priority when the conversation's stored tags hold `m.lowpriority`, otherwise Move to Low Priority | no joined conversation is shown (the item then reads Move to Low Priority) | `RoomActions.moveToLowPriority`, which first removes `m.favourite` from a pinned conversation because favourites take precedence (DC 10.5), or `removeFromLowPriority`: `PUT` or `DELETE /user/{userId}/rooms/{roomId}/tags/m.lowpriority` (`tags.yaml`). The edit is queued, so it works offline. The title follows the stored tags, so a change made on another device flips it after sync |
| Start Video Call, Start Voice Call | the shown conversation has exactly two joined members (`voip_events.md`, ES 1.6.1, 3.25), counted from the room's member state, never only from the sync summary's optional counts; the room lets the user send `m.call.invite` as `RoomCapabilities.send(_:)` answers (DC 9.7, the composer's send rule of CR-W14-22): the level is read for the type on the wire, which is `m.room.encrypted` in an encrypted room because call signalling is encrypted there like any event (ES 1.6.4) and the server checks only that type, so a level set for `m.call.invite` does not apply there; the level and the user's power are read by the room version's power rules (`RoomVersionRules`: `RoomPowerLevels.requiredLevel(toSend:as:)` takes the `events` entry, else `events_default`; `effectivePower(of:creators:)` puts a room version 12 creator, the `m.room.create` sender or one of its `additional_creators`, above every level although `users` never lists it; a room without `m.room.power_levels` uses the version's defaults), and read again when the members, the room's encryption or `m.room.power_levels` change; the account may place calls (`AccountCapabilities` `placeCall`, which guests have, without a relay). Call events are room events, so no advertised version or `/capabilities` entry gates them (3.25). A joined conversation is shown: over a preview or an invite the items are hidden, because the count includes the user only after the join (a room previewed with two members holds three once the user joins, and an invite to a one-to-one room has one joined member until the user accepts) and an invite's stripped state carries no member list or power levels; they appear once the join lands, if the facts hold | no conversation is selected; offline; the account has a call that rings, connects or is live in any conversation, this one included (`CallSessionRegistry` places one call at a time and refuses a second with `sessionInRoom` or `anotherCallActive`). The call states below say what [D26] shows meanwhile | places the call (3.25) |
| Share My Screen… (after Start Voice Call) | exactly when Start Video Call is shown, by the same three facts | as for Start Video Call | shows the system `SCContentSharingPicker`, then places a call with the camera off whose one stream, labelled `m.screenshare` in the invite's `sdp_stream_metadata` (`voip_events.md` "Streams"), carries the chosen screen or window and the microphone (3.25's streams rule for a call placed by sharing, CR-W14-17), through `AccountCalls`' screen-share entry point (the A105 repair, R064). The call window opens in its sharing state (3.25). A cancelled picker sends nothing. Failures follow 3.25's picker and capture rules: only ScreenCaptureKit's user-declined error (`SCStreamError.Code.userDeclined`) shows the "Fabric can't share your screen" alert with Open System Settings, as a sheet on the main window; any other failure before the invite (the picker cannot be shown, or capture fails to start) shows the "Couldn't share your screen" alert with OK. No call is placed in either case. W14.12 builds both alerts and checks them; W14.3's responder presents them |
| Jump to Date… ⇧⌘T (after Jump to First Unread; CR-W14-26) | the window's account's server advertises v1.6 or later in `GET /versions` (`room_event_by_timestamp.yaml`; `org.matrix.msc3030` alone does not count, since Fabric sends only the stable path), and `AccountCapabilities.availability(of: .jumpToDate)` is `.offered` (hidden for guests, ES 1.4.7). Decided from the window's account, so with no conversation selected the item is still hidden on a server below v1.6; hidden over a held conversation, as the table's other items. W14.3 hides it in the Conversation menu's `menuNeedsUpdate(_:)` from these facts, as for every row here | no joined conversation is shown; offline | opens the [S8.6] sheet. The responder is W14.5's: its transcript responder implements `FabricMenuActions.jumpToDate(_:)`; until it is registered the item is shown disabled where the facts hold and hidden where they do not |

The toolbar's Call menu [D26] holds Video Call, Voice Call, a separator and
Share My Screen… (CR-W14-24). The toolbar's call item is where a call with
the shown person starts, so it offers every way to start one; the separator
sets the rarer item apart, and W14.12's 3.25 draws only the window it opens.
The [D26] item is shown exactly when the call rows above are shown, with two
differences: with no conversation selected the toolbar holds none (3.3), and
it reads Join for the account's call in this conversation even where a
placing fact has since failed, because answering or returning to a call
places nothing. So when a third member joins during a live call, or a power
change raises `m.call.invite`'s level above the user's, the placing items in
both menus hide and [D26] stays the enabled Join until the call ends; it
then follows the facts again and leaves the toolbar. So a failed placing fact
removes the `video` item and the placing items, never Join. Over a preview,
an invite or a held conversation [D26] is hidden. In each call state:

| The account's calls | [D26] in the toolbar | Video Call, Voice Call and Share My Screen… in [D26]'s menu and the Conversation menu |
|---------------------|----------------------|-------------------------------------------------------------------------------------|
| none ringing, connecting or live | the `video` menu item; disabled only offline. Hidden over a preview or an invite, and with no conversation selected the toolbar holds no [D26] at all (3.3's states, Messages' empty toolbar) | enabled; disabled only offline or with no conversation selected; hidden over a preview or an invite |
| a call in this conversation rings for the user (the peer called) | the green prominent Join item; it answers the call as the ring mirror's Accept does (3.25), sending one `m.call.answer`. Enabled, except offline: an answer cannot be sent then, so Join stays and is disabled until the connection returns while the call still rings. Join is drawn only while the room lets the user send `m.call.answer` (3.25's answering fact); otherwise [D26] is the `video` menu item, disabled, as in the last row | [D26] has no menu while it reads Join; in the Conversation menu, disabled |
| a call in this conversation rings for the peer (the user called), connects or is live | the green Join item, enabled, also offline, since it sends nothing; it brings the call window forward, as Window > Call Window does | as in the row above |
| a call in another conversation rings, connects or is live | the `video` menu item, disabled | disabled |

The toolbar and the menu bar never disagree: a placing item is enabled in one
exactly when it is enabled in the other, and Join's two actions are the ring
mirror's Accept and Window > Call Window, so the menu bar needs no Join item.
W14.3 builds both.

The placing fact is stated once, here: the "Shown when" cell of the Start
Video Call row (members, power read for the type on the wire by the room
version's power rules, `placeCall`). The states that hide or disable the
placing items and [D26] (no conversation selected, a preview, an invite, a
held conversation, offline, a call under way) and the rule that Join
stays until its call ends are this section's too. 3.25's fact table
(W14.12, CR-W14-17) applies the same placing fact to the other ways to
place a call (the ended window's Call Back, [C11]'s Call Back and the
missed-call notification's). Where its row speaks of the Conversation menu
or [D26], this section decides.

Why this title and place: Messages' Buddies menu once offered "Invite to
Share My Screen" and "Ask to Share Screen" (recall [R], CP2). Matrix has no
counterpart to asking for someone else's screen. Fabric's item places a call
whose video is the screen, and the peer answers it as it answers Start Video
Call, so the item sits with the call items and is worded like them. Sharing
during a call follows FaceTime's in-call control (owner decision 1). The
receiving side belongs to 3.25: W14.12 decides there what the ring mirror's
second line and the [C11] call event say for an invite whose one video
stream is `m.screenshare`.

Checks: the ES menu test, updated by CR-W14-6: unique key equivalents, none
reserved, the standard text-system equivalents bound to their standard actions
except ⌘F (Search) and ⌘E (Edit Last Message); W14.3's gated-item checks of
4.3 (offered where the fact holds, absent where it does not, disabled only in
the listed temporary states), and W14.6's `menuBarMessageItemsFollowTheirFacts`
for the four message items.

### 3.30 Alerts, sheets and confirmations

References: 43.

- `NSAlert` as a sheet on its window, which macOS 27 draws as in 43: a
  left-aligned bold title, the informative text, and two equal-width capsule
  buttons with the default (accent) one trailing [M 43]. The title states the
  situation; the informative text only when needed; destructive buttons named
  by their action with `hasDestructiveAction = true`; "Don't ask again" as
  `showsSuppressionButton`.
- Wording per MAP §30: Leave "Climbing Club"?; Unsend this message for
  everyone?; Remove this message for everyone? (informative text "Everyone in
  this conversation will see that you removed it.", a "Reason (Optional)"
  field as the accessory, Cancel and a destructive Remove, [S8.5]); This
  message couldn't be removed. (a removal), This message couldn't be
  unsent. (an unsend) and This reaction couldn't be removed. (the rejection's reason sentence and OK, which only dismisses: the
  refused redaction was already cancelled, [S8.5], [C9]); End this poll?; the quit sheet "Fabric can't notify you while
  it's closed" with one row per reason and its fix button; Report Message
  (reason pop-up, text, Cancel, Report, then a thank-you sentence); Export Logs
  as a save panel with an accessory sentence; destructive consents name the
  consequence and only their button constructs the consent (ES
  DestructiveConsent).
- From a room link that asks to join (3.15, CR-W14-24): Join "Climbing
  Club"? (Cancel, Join) and Ask to join "Climbing Club"? with a message
  field as the accessory view and the window's initial first responder,
  its placeholder "Add a message (optional)" as in the bar's request field
  (Cancel, Ask to Join). Neither is destructive; the informative
  text holds the room's address and count, then at most two short sentences
  in 3.15's order; and the request is sent only by the default button.
- Details alerts of [S13] (CR-W14-21), each with the cancelling button
  leading and the action trailing as the default button with
  `hasDestructiveAction`: Block Alice? (Block); Remove Alice from “Design
  Review”?, Cancel Alice's invitation to “Design Review”? and Ban Alice from
  “Design Review”? (an optional Reason field as the accessory view; Remove,
  Keep Invitation and Cancel Invitation, Ban); Suspend Bob's account?
  (Suspend); Lock Bob's account? (Lock). Unblock, a role change and turning
  a Server Administration switch off apply at once; lowering one's own role
  asks with [S18]'s alert for it. Forget Conversation… in the Details of a
  held conversation opens [S4]'s forget alert unchanged. The two report
  sheets of [S13], in the Report Message sheet's shape: Report “Design
  Review” and Report Alice, one sentence naming the server that receives
  the report, a "Reason (Optional)" text field with no reason pop-up,
  Cancel and Report (default, not destructive), then "Thanks. Your report
  was sent to example.org's administrators." with Done (and Block Alice…
  after a person's report while Alice is not blocked); failures keep the
  form with [S13]'s line under the field.
- Settings' account alerts [S24] (3.24.2 to 3.24.8): Remove
  alice@example.org?; Sign Out "Alice's iPhone"?; Stop Notifications to
  Element on Pixel 8? (Stop Notifications) and Stop Notification Emails to
  alice@example.org? (Stop Emails); Send Addresses Without Hashing?; Account
  Suspended and Account Locked, with OK and, when the account's support
  document lists a contact or a support page (`supportOffer` `offered`),
  Contact Server Support…. Settings also presents sheets other
  packages word: W14.13's departure consents (Sign Out of All Devices? and
  Deactivate @you:example.org?, CR-W14-25) and W14.10's identity server
  question and terms sheet (CR-W14-19); 4.4 records the hand-offs.

Account departure (CR-W14-25 with CR-W14-27; EI 1.34's `AccountDeparture`).
One design, two owners. W14.9 builds the buttons: Sign Out of All Devices…
and Deactivate Account… sit in Account Information's account-ending group,
under Sign Out… (3.24.2). W14.13 builds what a native button opens: the two
consent alerts, the progress state and every outcome below, which 3.24.2
does not repeat. When each button is drawn is one rule, stated in the next
paragraph. CR-W14-27 has W14.9 draw the buttons "as W14.13's 3.30 places
and gates them", so 3.24.1's two rows, 3.24.2's Account row and
account-ending bullet, W14.9's `departureButtonsFollowTheServer` and
W14.13's `departureConsentNeverOpensOnAnOAuthServer` all state this rule in
these words and no other.

When each button is drawn. Both need a full account (a guest has neither,
3.24.1). Whether the server supports the OAuth 2.0 API is the fact that
"One spec rule" below explains; while it is still being read, both buttons are drawn
disabled, the one temporary state (owner decision 15).

- Legacy server: Sign Out of All Devices… and Deactivate Account… are
  regular push buttons, each opening its native consent below.
- OAuth server: Sign Out of All Devices… is absent, whatever the account
  page's `account_management_actions_supported` lists, `org.matrix.devices_list`
  included. Deactivate Account… is a link with `arrow.up.forward.app`
  trailing, drawn only when the account page lists
  `org.matrix.account_deactivate`, and it opens the page with that action;
  otherwise it is absent. Neither shows a consent or sends a request.
- Manage Account…'s help text on OAuth with an account page (3.24.2's
  Account row) is one sentence, never two stacked ones. When Deactivate
  Account… is drawn: "Change your password, email and phone on
  example.org's website." When the page does not list
  `org.matrix.account_deactivate`: "Change your password, email and phone,
  or deactivate your account, on example.org's website." 3.24.2's Account
  row uses these two sentences. Without an account page neither
  button is drawn, and the Account row's one sentence for that case
  (3.24.2) stands for both.
- So the account-ending group's widest button is Sign Out of All Devices…
  on a legacy server and Deactivate Account… with `arrow.up.forward.app` on
  OAuth; no button pairs Sign Out of All Devices… with that symbol.

How a native button reaches the consent. W14.9 builds before W14.13, so
W14.9 declares `AccountDepartureSlot` in `FabricPresentation/Settings/`
(3.24.2) and its buttons call whatever is registered there. W14.13 registers
its consent presenter in that slot when the app composes its Settings
window, as it registers its locked views in `LockedAccountSlots` and its Help
responder through `FabricMenuVisibility`. With nothing registered the
buttons stay drawn and a press only logs a fault, so W14.13's checks press
W14.9's real buttons, never a stand-in. The same holds for the restriction
alert of 3.24.8: W14.13 registers each account's `supportOffer` and its
Contact Server Support sheet in W14.9's `RestrictionSupportSlot`, so the
alert's Contact Server Support… appears for `offered` and opens this
section's sheet on the Settings window.

One spec rule binds the consent presenter as well as the buttons. Native or
not follows the server's current OAuth 2.0 support, which is whether `GET
/auth_metadata` answers (the account's discovery that 3.24.1 calls "OAuth",
read again at launch and at each sign-in). It never follows how the account
signed in (the credentials' `auth_api`). For deactivation this is the spec's
rule: OAuth 2.0 aware clients "MUST NOT use" `/account/deactivate` when the
server supports the OAuth 2.0 API and must refer the user to the account
management URL (`account_deactivation.yaml`), so on OAuth Deactivate
Account… is a link to the account page, drawn only when the page lists
`org.matrix.account_deactivate`. For Sign Out of All Devices it is
Fabric's own choice: `logout.yaml` puts no OAuth restriction on `POST
/logout/all`, but on an OAuth server the account page owns the user's
sessions, as `device_management.yaml`'s "MUST NOT" on deleting devices
there shows. The account management actions include no action that signs
out every session (`org.matrix.devices_list` only shows the list, client-server
`_index.md` "Account management URL actions"), so on OAuth Sign Out of All
Devices… is absent, whatever the page lists; the Devices tab's per-device
links and Manage Account… lead to the page where the user can end sessions
(3.24.3). So the presenter checks the same fact and builds no
native consent of either kind while the server answers `/auth_metadata`,
even for an account that signed in through legacy `/login`. It opens
nothing, logs a fault, and no `/account/deactivate` or `/logout/all` request
leaves, even if a native button were drawn by mistake.

The consents, alert sheets in the HIG order [M 43], each building its
`DestructiveConsent` through its destructive button only:

- Sign Out of All Devices: title "Sign Out of All Devices?", the text "This
  signs @you:example.org out everywhere, including this Mac. Devices that
  sign in again need your recovery key to read earlier encrypted messages.",
  then, when this Mac holds message keys that are in no trusted backup, the
  keys-at-risk line of the Sign Out… consent (EI 1.11); Cancel (default) and
  Sign Out of All Devices (destructive). The request is `POST /logout/all`,
  which takes no further authentication.
- Deactivate: title "Deactivate @you:example.org?", the text "You can't use
  this account or get its Matrix ID back. This Mac's conversations and keys
  for it are removed.", the checkbox "Also erase my messages" (off by
  default) with the secondary line "People who join conversations later
  won't see what you sent.", and Cancel (default) and Deactivate
  (destructive). The checkbox is drawn only when the server advertises v1.10
  or later in `/versions` (`erase` was added in v1.10, 3.24.1); without it
  the request carries no `erase`. After Deactivate the server's
  authentication stages follow in the same sheet (MAP §22's UIA prompts; the
  password stage reads "Enter the password for @you:example.org to
  deactivate it.").
- After the destructive button the sheet follows the departure's progress,
  which `AccountDeparture` publishes from the intent's row after each commit
  that touches it, read in the order `OwnerOperations` reads an
  interruption (EI 1.34). There are four states: not yet written; waiting
  for the user's answer to an authentication stage (the payload holds the
  server's challenge, and the intent is parked `interactiveAuthRequired` at
  `awaitAuthentication`); queued behind another operation of
  `.serial(.accountSecurity)` (`IntentRecords.lanePlace` answers `.queued`);
  and in flight (no challenge stored and the intent heads its lane, so the
  engine may send its request at any moment).
- What the sheet shows in each. Not written, queued and in flight: "Signing
  out of all devices…" or "Deactivating…" with a small spinner in place of
  the buttons. Waiting for the user: the stage's prompt (MAP §22) in place
  of the spinner. Cancel is drawn in the first three states and only there:
  beside the spinner while the intent is unwritten or queued, and as the
  prompt's own Cancel at a stage. In flight there is no Cancel, because the
  request may already have left. Cancel comes back only when the server
  answers that request with another stage (a wrong password included),
  whose prompt has its Cancel. `POST /logout/all` asks no stage, so Sign Out
  of All Devices never reaches that state, and once its Cancel goes it does
  not return.
- What Cancel does. Every Cancel removes the intent in the owner before the
  departure answers, and a row the cancel removed reads as cancelled, never
  as a success. The departure answers `stayed(.ended(.cancelled))` and the
  sheet closes: nothing that took effect was sent, and nothing goes out
  later, also after a relaunch.
  - Unwritten or queued: `AccountDeparture.cancel()` cancels the intent
    (`IntentEngine.cancel`, IntentControl's cancel, as a failed account
    operation's intent is removed, EI 1.34, C54) and only then cancels the
    run. If the intent headed its lane as the user clicked (the cancel
    answers `bytesFrozen` or `alreadySettled`), the spinner stays and the
    sheet shows the outcome the run answers, usually
    `stayed(.interrupted(.mayHaveLeft))`.
  - At a stage: the prompt's Cancel is the run's `.cancel` reply, which
    `OwnerOperations` writes as IntentControl's cancel of the intent.
    `awaitAuthentication` is a local step whose payload is editable in place
    (`AccountOperationKind`), so the cancel answers `.cancelled` and removes
    the row; nothing but the user's answer moves a parked intent, so this
    cancel cannot race the engine. The challenge answered a request that
    did nothing, so the sheet never shows the `mayHaveLeft` sentence after a
    stage's Cancel.

Outcome (`DepartureOutcome`), the sheet's last state with OK (default)
unless the row says it closes. No outcome offers Try Again: a failed account
operation shows its reason and another attempt is a new operation (EI 1.34,
C54). The sheet closes without a sentence only where a row says so.

| Outcome | Sign Out of All Devices | Deactivate |
|---------|-------------------------|------------|
| `journalEntered` | closes; the account leaves the list as after Sign Out… | "Your account was deactivated."; when the identity server's unbind answered `id_server_unbind_result` `no-support`, also "Your email address or phone number may still be linked on the identity server."; after OK the account leaves the list as after Sign Out… |
| `journalEnteredUnconfirmed` | "example.org didn't confirm it, but this Mac is signed out." and "Sign in on another device to check whether your other sessions ended."; after OK the account leaves the list as after Sign Out… | "example.org didn't confirm it, but this Mac is signed out." and "Sign in on another device to check whether the account was deactivated."; after OK the account leaves the list as after Sign Out… |
| `sessionEndedElsewhere` | "This Mac's session for @you:example.org ended another way, so your other devices weren't signed out."; the retired-session sheet of MAP §22 follows | "This Mac's session for @you:example.org ended another way, so the account wasn't deactivated."; the retired-session sheet follows |
| `refused(.sessionAlreadyEnded)` | "This Mac was already signed out of @you:example.org, so nothing was sent."; the retired-session sheet follows | the same |
| `journalNotEntered` | "example.org ended this Mac's session, but Fabric couldn't remove this Mac's copy of the account yet. Fabric will ask you about it again." | "example.org deactivated @you:example.org, but Fabric couldn't remove this Mac's copy of the account yet. Fabric will ask you about it again." |
| `stayed(.ended(.failed))` | the failure's reason in the [S21] wording, with OK only | the same |
| `stayed(.ended(.parked(.accountRestricted)))` | the Account Locked or Account Suspended alert of 3.24.8 | the same |
| `stayed(.ended(.parked))`, any other reason | the account's health sentence from [S20] | the same |
| `stayed(.interrupted(.mayHaveLeft))` | "Fabric stopped waiting, but example.org may already have signed out your devices. If it did, this Mac will show that it was signed out." | "Fabric stopped waiting, but example.org may already have deactivated @you:example.org. If it did, this Mac will show that it was signed out." |
| `stayed(.notOwned)` | "Fabric's background process is using @you:example.org right now, so nothing was changed. Wait a moment, then try again." | the same |
| `stayed(.storeUnreadable)` | "Fabric can't read this account's data on this Mac right now, so nothing was changed. Check Settings > Storage." | the same |
| `refused(.consentForAnotherSubject)` | "Fabric couldn't confirm which account this was for, so nothing was sent." (a fault, also logged) | the same |
| `stayed(.ended(.cancelled))`, `stayed(.interrupted(.held(.notWritten)))` | closes; the user cancelled (beside the spinner or at an authentication stage), and the intent was removed or never written, so nothing left | the same |
| `stayed(.interrupted(.held(.queued)))` (the run ended some other way than the sheet's Cancel, which removes the intent first) | "Fabric stopped waiting before anything was sent, but the request to sign out your devices is still on this Mac and may go out later.", with Cancel Request beside OK | "Fabric stopped waiting before anything was sent, but the request to deactivate @you:example.org is still on this Mac and may go out later.", with Cancel Request beside OK |
| `stayed(.interrupted(.held(.awaitingUser)))` (the run ended some other way than the stage's Cancel, while the stage waited for the user) | does not occur: `/logout/all` asks no authentication stage | the sheet first removes the parked intent through `AccountDeparture.cancel()`, as the stage's Cancel would, then shows "Fabric stopped waiting for your answer, so @you:example.org wasn't deactivated." with OK only; if that removal cannot be written, the sentence goes on "The request is still on this Mac and holds back other account changes until it's removed.", with Cancel Request beside OK |

`stayed(.ended(.succeeded))` does not reach the sheet: a recorded success
enters the journal.

Cancel Request. The `queued` row leaves an intent still queued behind
another operation, and the `awaitingUser` row's fallback leaves one parked
for an answer it will not get; neither has sent anything that took effect,
so both can still be removed. Cancel Request (leading, not destructive; OK
stays the trailing default) removes the intent through the same path as
the progress state's Cancel: `AccountDeparture.cancel()`, which cancels the
departure's intent in the owner (`IntentEngine.cancel`) whether or not its
run is still going. When the cancel removes the row, the sheet closes and
nothing is sent later, also after a relaunch. A parked intent's cancel,
once written, always removes it, since its step is local. A queued intent
may head its lane in the meantime (the cancel answers `bytesFrozen` or
`alreadySettled`); then the sheet shows the
`stayed(.interrupted(.mayHaveLeft))` sentence of its action with OK only.
OK alone leaves the request on this Mac, as the sentence says.

Contact Server Support (CR-W14-25; `support.yaml`, owner W14.13). A sheet
with a grouped form [C18] titled "Support for example.org", each contact laid
out like a card in Contacts: a label per row, the value, and the row's
action. The sheet takes its account from whoever opens it, and opens on that
window; it has no account pop-up, so the opener, the sheet and its Message
button agree on one account:

- Help > Contact Server Support…, the cards of [S20] and the locked pane pass
  the main window's account, and the sheet opens on the main window (choose
  another account in the Filter menu first, [S19]).
- The Account Suspended and Account Locked alerts of 3.24.8 pass the account
  selected in Settings > Accounts, and the sheet opens on the Settings
  window. With the main window showing account A and Settings showing B,
  B's alert opens B's server's contacts, and Message starts the conversation
  from B in the main window, which switches to B as the Filter menu does.

- Gating fact: the support document at
  `https://example.org/.well-known/matrix/support` (added in v1.10). The
  document itself is the gate, not `/versions`, because another web server
  may serve it. W14.13 reads it through W12.2's
  `DirectoryReader.supportContacts` at launch and at each sign-in, for every
  account, and again when the sheet opens, and publishes each account's
  `supportOffer`, which the Help item reads for the window's account and
  3.24.8 for the Settings account: `offered` when the last read found at least one
  usable contact or an `https:` support page; `unknown` while no read has
  finished or the last read failed (a temporary state the sheet explains);
  `absent` when the server answered 404 or the document lists nothing
  usable. The Help item is shown for `offered` and `unknown` and hidden for
  `absent` (3.29), so a read that has not finished or failed can be tried
  again from the sheet. Every other Contact Server Support… button (the
  cards and the locked pane of [S20], and 3.24.8's alerts through
  `RestrictionSupportSlot`) is drawn for `offered` only, and a card or the
  pane gains it when a later read finds a contact or a support page.
- One section per contact, its label the role: "Administrator"
  (`m.role.admin`), "Security" (`m.role.security`), "Contact" for any other
  role. Rows: the Matrix ID as selectable text with a Message button that
  closes the sheet and, in the main window, opens the direct conversation
  with that person or starts one [S17]; the email address as a link that opens a new message through
  `mailto:`. Message is drawn for a full account (`AccountCapabilities`) and
  left out for a guest. It is disabled with the help text "Your account is
  locked." while the account is locked, because the window cannot show a
  conversation then [S20]. For a suspended account it stays enabled, since
  the spec leaves what a suspended user may do to the server, though the
  spec's recommended list forbids invites, so many servers refuse to start
  the conversation. That refusal shows where starting a conversation shows
  its result, as 3.20's rule for a suspension says; this sheet promises no
  state of its own for it. While the account is suspended the form's first
  line, in secondary text above the sections, reads "While your account is
  suspended, example.org may not let you start a conversation. You can
  still send email.", which puts the email rows forward as the reliable
  route. A contact without a Matrix ID or email address is skipped.
- A last section "Support page" with the page's host in secondary text and
  Open Support Page, drawn only when `support_page` is an `https:` URL;
  another value is shown as selectable text.
- Done (default, trailing) closes the sheet; Escape too.
- States: loading (skeleton rows [C21] after 150 ms); "example.org doesn't
  list support contacts." as centred secondary text when the read answers
  404 while the sheet is open, after which the item hides; failure in the
  [S21] wording ("example.org isn't responding.") with Try Again; offline,
  the contacts of the last read this launch under a first line of the
  sheet's own in secondary text, "You're offline. These contacts may have
  changed since Fabric last checked.", or "You're offline. Connect to the
  internet to see example.org's support contacts." with Try Again when
  there is none.
- Keyboard and VoiceOver: Tab moves through Message, the email links, Open
  Support Page and Done; each contact section is one element ("Administrator,
  @admin:example.org, admin@example.org") with the actions Message and Send
  Email.

Checks: `alertButtonsFollowTheHIGOrder` over every alert the code builds,
including the two departure consents; renders, including both consents (with
and without the erase checkbox, with the keys-at-risk line), the progress
state with and without Cancel, Deactivate's password stage with its Cancel,
every row of the outcome table (the `queued` row and the `awaitingUser`
row's fallback with Cancel Request), and the support sheet in each state (with the
suspended line, offline with and without earlier contacts, and on the
Settings window).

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
  confirmed. A confirmed leave keeps the row held only until another
  conversation is selected ([S4]), and a leave made on another device takes
  the conversation out of the list at once; only a removal or a ban keeps a
  conversation listed as held until it is forgotten, with its line and
  Forget Conversation… (owner decision 16, answer 18). A refused leave
  changes nothing: the user is still joined, so the row is neither held nor
  gone. Leave this Conversation stays offered in the server notices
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

Alerts W14.4 adds (CR-W14-18, owner decision 16, answer 18). W14.4 builds
them with the rest of the held rows of [S4]; they use this section's
`NSAlert` sheet and its button order.

- Forget: Forget "Climbing Club"? (the conversation's name) / "Its messages
  are removed from this Mac and from your account. You can't undo this." /
  Cancel, then Forget (destructive, `hasDestructiveAction = true`). It opens
  from a held row's context menu or VoiceOver action, from the Conversation
  menu's Forget Conversation… over a held conversation [S29], and from the
  [C14] held bar's Forget Conversation… button (W14.7), under [S4]'s fact
  for Forget Conversation….
  Cancel sends nothing. Only Forget constructs the `DestructiveConsent` (DC
  16) and calls `RoomActions.forget`, which sends `POST
  /rooms/{roomId}/forget` and schedules the forgotten-room compaction.
- Remove from List: Remove "Climbing Club" from the List? / "Its messages
  are removed from this Mac. Your server has already forgotten this
  conversation." / Cancel, then Remove (destructive). For a guest, whose
  server keeps the room, the informative text reads "Its messages are
  removed from this Mac." It opens from Remove from List… on a removed or
  banned held row's context menu or VoiceOver action, from the
  Conversation menu over it [S29] and from the Remove from List… button of
  the [C14] Removed and Banned bars (W14.7), under [S4]'s fact. Cancel
  changes nothing. Only Remove constructs the `DestructiveConsent` and calls
  `RoomActions.removeFromList`, which sends nothing.

Checks: both alerts in `alertButtonsFollowTheHIGOrder`; renders of both
opened from a held row, light and dark, and of the forget alert opened from
the [C14] bar's Forget Conversation… (W14.4 renders the alert; the bar
itself is W14.7's render).

### 3.31 Empty, loading and error states

References: 40, 44.

MAP §31's table is binding, using [C21] (D33): in the transcript pane,
text-only states: No Conversation Selected (title only), "N Conversations
Selected" style titles where several rows are selected, store cannot open
(BannerCopy's sentence and its actions as small buttons), a locked account
("Your Account Is Locked", [S20]); in the sidebar,
symbol states: No Conversations (New Message and Browse Public Rooms buttons),
empty filters, no search results, a locked account ("Account Locked" with
`lock.fill`, [S20]); loading skeletons; members partial.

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
W14 wave B: W14.3 window shell, toolbar, menus, focus
   │
   ▼
W14 wave C: W14.4, W14.5, W14.7, W14.8, W14.9 and W14.12 in parallel;
            W14.6 starts when W14.5 and W14.7 are done,
            W14.10 when W14.5, W14.7 and W14.9 are done,
            W14.13 when W14.8 and W14.9 are done,
            W14.11 when W14.9, W14.13 (the footer its lines sit in)
              and the repairs of 4.4 are done,
            W14.14 when W14.4 and the FabricNotify repairs of 4.4
              (CR-W14-16) are done (PLAN's "Depends on" column)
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
| W14.3 | Window shell: window chrome, split items with the resizing inspector, toolbar and title chip (P1's outcome), content-pane slots, narrow sidebar snap, the whole menu bar of [S29] with `FabricMenuActions` and stub validation, focus owners of CR-W14-5; the gated items of 3.29 (Pin, Hide Alerts, Move to Low Priority or Remove from Low Priority, Start Video Call, Start Voice Call and Share My Screen… in the Conversation menu, the visibility of Jump to Date… ⇧⌘T, whose responder is W14.5's (CR-W14-26), and the toolbar Call menu [D26] with its Share My Screen… item and its Join states) with their hiding rules and responders, over `RoomActions.pin`, `unpin`, `moveToLowPriority` and `removeFromLowPriority`, which the A72 repair (R066) adds to `RoomActions` over the existing `.roomTags` edit (`TagPatch`, `SharedDocumentEditor`; if that repair has not landed, W14.3 adds them the same way), and over the A105 repair's (R064) `AccountCalls` screen-share entry point; and the routing of room links over the A99 repair's link path (R020) and the A98 repair's `MatrixURIAction` (R111): without `action` to the preview, with `action=join` to the row of 3.15's link table that the preview's `RoomPreviewAction` chooses, a Join or Ask to join sheet or none (3.15, 3.29, CR-W14-24); the locked-account window state with `LockedAccountSlots`, and `FabricMenuVisibility` with the Help menu's `menuNeedsUpdate(_:)` (CR-W14-25) | `Sources/FabricAppRole/Window/` (except the two files W14.13 takes), `Sources/FabricUI/Shell/` (new), `Sources/FabricUI/Menus/`, `Sources/FabricUI/Focus/`; in `Sources/FabricPresentation/Navigation/Destination.swift` only the room link's intent (a `RoomLinkIntent` of `.view` or `.join` on the `.room` destination, set by `DestinationParser` from `MatrixURIAction`), and W14.9, which follows W14.3, owns the rest of that file; in `Sources/FabricPresentation/Directory/RoomPreviewModel.swift` only the facts `RoomPreviewAction` reads for 3.15's link table (the room version, whether the account has joined an allowed room, a pending or refused knock) where the A35 repair has not added them, and W14.10, which follows W14.3, owns the rest of that directory | W14.1, W14.2, W12.4, and the A35, A72, A98, A99 and A105 repairs (the join-rule decision, the room actions, URI actions, link routing and screen-share calls) | opus | `mainWindowChromeMatchesMessages`; `toolbarGeometryMatchesReference`; `splitItemsAreSidebarContentInspector`; `detailsPanelResizesTheTranscript`; `sidebarSnapsToNarrowBelow220`; `titleChipGeometryMatchesReference`; `titleChipTakesClicksInItsOverhang`; `titleChipHasOneGlassLayer`; `contentPaneSlotsHostComposerCardAndOverlay`; `mainMenuFollowsTheSpecTable` (titles, keys, order, selectors and trace rows; items without a registered responder are disabled, not missing; Jump to Date… ⇧⌘T is shown on tuwunel, which advertises v1.6 or later, and hidden with `/versions` rewritten to advertise only v1.5, again with v1.5 plus `org.matrix.msc3030`, for a guest and over a held conversation, where ⇧⌘T beeps, CR-W14-26; Contact Server Support… asks `FabricMenuVisibility` from the Help menu's `menuNeedsUpdate(_:)` and is hidden when its responder answers `absent`, shown otherwise, CR-W14-25); `commandFFocusesSidebarSearchInsideTheShortcut`; `overlayComposerFocusIsRestoredOnClose`; `windowTitleIsTheConversationName`; `lowPriorityItemFollowsTheTagAndTheAccount` (production window over tuwunel: for a member account the Conversation menu holds the item right after Pin, with no key, reading Move to Low Priority; choosing it on a pinned conversation sends `DELETE …/tags/m.favourite` then `PUT …/tags/m.lowpriority`, and after the echo the item reads Remove from Low Priority; choosing that sends one `DELETE …/tags/m.lowpriority` and the title returns; a tag nio sets for the same user from another device flips the title after sync; the same holds under `FABRIC_PROXY_PROFILE=spec-minimum` and with `/versions` rewritten to advertise only v1.1; for a guest account (tuwunel `guests: .allowed`, `guest_strict`) the item is hidden and `guest_forbidden` stays zero; for a member it stays visible and is disabled, reading Move to Low Priority, with no conversation shown, with a room's preview shown and with an invite selected, and it is hidden over a held conversation; Tags › beside it follows the same rule: hidden for the guest, visible and disabled for a member with no conversation shown, with a room's preview shown and with an invite selected (with and without W14.4's responders registered), and hidden over a held conversation; an item, Tags › included, that stays visible for the guest, hides for a member over a preview or an invite, or keeps its title after the echo turns it red); `pinAndAlertItemsFollowTheAccount` (production window over tuwunel: for a member, Pin on a Low Priority conversation sends `DELETE …/tags/m.lowpriority` then `PUT …/tags/m.favourite`, and Unpin then leaves the conversation in the main list; Hide Alerts is disabled until the room's first notification state read ends, then enabled; for a guest with a joined conversation shown, Pin, Hide Alerts and Move to Low Priority are hidden, and ⌥⌘M shows ES 1.4.7's explanation sheet "Guest accounts can't change alerts." with Not Now and Create Account…, sends nothing, and `guest_forbidden` stays zero; for a guest with no conversation shown ⌥⌘M beeps and shows no sheet; for a member all three are visible and disabled with no conversation, a preview or an invite shown, and hidden over a held conversation, where ⌥⌘M beeps; a silent ⌥⌘M for the guest, or a request it sends, turns it red); `conversationMenuFollowsHeldConversations` (production window over tuwunel, the three cases of owner decision 16, answer 18, as 3.29 reads them; the forget facts' own cases are W14.4's: Leave Conversation… from the Conversation menu, while the fault proxy holds `/leave`, leaves the menu's joined items in place with no Forget Conversation…; once the leave is confirmed the menu holds Forget Conversation… where Leave Conversation… was, hides Pin, Mark as Read or Unread, Hide Alerts, Move to Low Priority, Tags ›, Jump to Date…, the three call items and [D26], and keeps Copy Link to Conversation; nio's admin removes the user from conversation B while conversation A is open, and in a second run bans the user: selecting B's held row then shows that same menu; a leave by nio's session of the same user on another device, while that conversation is shown, takes it out of the list, and the menu then reads as with no conversation selected: the gated items visible and disabled, no Leave Conversation… or Forget Conversation… enabled, and no [D26] in the toolbar; a joined-room item visible over a held conversation, a Leave Conversation… there, a menu that differs between the confirmed leave, the removal and the ban, or a Forget Conversation… after a leave on another device turns it red); `callItemsAreOfferedOnlyWhereACallCanBePlaced` (production window: in a two-member conversation the Conversation menu holds Start Video Call, Start Voice Call and Share My Screen… in that order and the toolbar Call menu [D26] holds Video Call, Voice Call, a separator and Share My Screen…, also under `spec-minimum`, which strips the sync summary's member counts, and with `/versions` advertising only v1.1; every one of them, and [D26] itself, is hidden in a three-member conversation, in an unencrypted two-member room whose power levels set `m.call.invite` above the user's level in `events`, in one whose `events` has no `m.call.invite` entry and whose `events_default` is above the user's level, in an encrypted two-member room whose `events` sets `m.room.encrypted` above the user's level, and over a held conversation; they are shown in a room version 12 two-member room to its creator, whom `users` does not list while `events_default` is 100, and in an encrypted two-member room to a member at 0 while `events` sets `m.call.invite` at 100 and `m.room.encrypted` at 0, where the call the member places is accepted; they are shown for a guest account in a two-member room; every one of them, and [D26], is hidden over the preview of a two-member room and over an invite to a one-to-one room, and appears once the join lands where the facts then hold; with no call anywhere they are disabled only with no conversation selected and offline, and with no conversation selected the toolbar holds no [D26]; while a call in that conversation rings for the user, [D26] reads Join, is enabled, its accessibility label is "Join", and answering through it sends one `m.call.answer`, and the Conversation menu's three items are disabled; offline during that ring [D26] still reads Join, is disabled and sends nothing, and is enabled again when the connection returns; while that conversation's call rings for the peer, connects or is live, [D26] reads Join, is enabled, also offline, and pressing it brings the call window forward and sends nothing, and the three items are disabled; with that call live, a third member joining, and in a second run a power change raising `m.call.invite`'s level above the user's, hides the Conversation menu's three items while [D26] stays Join, enabled, and still brings the call window forward, and once the call ends [D26] is hidden; while a call in another conversation rings, connects or is live, [D26] is the `video` item, disabled, and every one of the six items is disabled; in a two-member conversation with a live invite Fabric did not ring for (`publicRoom` in a public room, `silentByRules` in a muted one), [D26] is in 3.29's first row, the `video` menu item with no Join (CR-W14-26); while a call rings for the user in a room that refuses the user `m.call.answer` at its level, [D26] is the `video` item, disabled, with no Join (3.25's answering fact); a Join where the room refuses `m.call.answer`, a disabled Join other than an answering Join offline, a Join that leaves the toolbar while its call is under way, a call item or [D26] shown over a preview or an invite, a Join for another conversation's call, a placing item enabled while any call of the account rings, connects or is live, a placing item hidden in an encrypted room by `m.call.invite`'s level alone, or a menu item and its toolbar item that disagree turn it red); `shareMyScreenPlacesACallWhoseVideoIsTheChosenScreen` (production composition with a recording `CallMediaEngine` and the A105 repair's injected picker result and filter resolver, so no picker or permission prompt appears: the Conversation menu item and the [D26] item with a chosen screen each send one `m.call.invite` whose `sdp_stream_metadata` holds exactly one stream, purpose `m.screenshare`, read back by nio (W14.12 checks the tracks it carries); a cancelled picker sends no invite); W14.3 checks the routing of room links (the destination and its intent, the row of 3.15's link table chosen, the sheet or none, the proxy log); what the preview draws under a link is checked by W14.10 and W14.11 (3.15): `joinLinkToAnUnjoinedRoomAsksBeforeJoining` (capability test through the production `AppComposition` against tuwunel: a `matrix:r/…?action=join` link and a `matrix:roomid/…?via=…&action=join` link to a public room, each clicked in a message and opened through `application(_:open:)`, route to `Destination.room` with intent `.join`, ask the content pane for that room's preview with the link's `via`, and show the 'Join "…"?' sheet once the preview has answered; the proxy log holds no join request until Join is pressed and exactly one after, carrying the link's `via`; Cancel sends nothing and leaves the preview in the content pane; with the preview's answer held back by the fault proxy, selecting another conversation, and in a second run opening a link to another room, before the answer arrives shows no sheet over the new destination when it arrives, and the log holds no join; returning to the first room shows its preview and bar with no sheet; opening another link while a sheet is up closes it as Cancel and follows the new link with one sheet at most); `joinLinkToAJoinedRoomOpensIt` (the conversation opens at the live end, no sheet, no join request); `roomLinkWithoutActionShowsThePreviewWithoutAsking` (alias and room-ID links without `action` route with intent `.view` to the room's preview with the link's `via`; no sheet, and no join or knock request); `joinLinkFollowsTheJoinRuleAndRoomVersion` (one tuwunel room per row of 3.15's link table, each opened from an `action=join` link: an invited account gets the Join sheet over the invite, Join sends exactly one join and Cancel none; a banned account, an account whose knock is pending and an account whose knock was refused get no sheet, and the log holds no join and no further knock; a `knock` room of version 7 shows the Ask to join sheet with its message field, placeholder "Add a message (optional)", as first responder, so text typed at once lands in the field, and Return there sends one `POST /knock` with the typed message as `reason`; a `knock` room of version 6 and a `knock_restricted` room of version 9 get no sheet and no request; a `restricted` room of version 8 shows the Join sheet when the account is in the space its `allow` list names and no sheet and no request when it is in none; a `knock_restricted` room of version 10 shows the Join sheet when the account is in its allowed space and the Ask to join sheet when it is in none; an invite-only room gets no sheet; with `/versions` rewritten to advertise only v1.14 and no `im.nheko.summary`, no `/room_summary` request is sent, a world-readable room's sheet names the room from the preview's state, a knock room that the directory listed and that is not world-readable shows the Ask to join sheet and Ask to Join sends one `POST /knock`, a `knock_restricted` room listed the same way shows the Ask to join sheet and Ask to Join sends one `POST /knock` (the allowed rooms are not known, so the bar asks too, [C14]), and a `restricted` room listed the same way, whose allowed space the account is not in, shows the Join sheet, and Join sends exactly one join, refused, and no knock; with `/versions` rewritten after sign-in to advertise only r0.6.1 and the server's facts refreshed, a `knock` room of version 7 gets no sheet and the log holds no `POST /knock`, and a `knock_restricted` room of version 10 whose allowed space the account is not in gets no sheet and no request; with `/versions` rewritten after sign-in to advertise only v1.2 and the server's facts refreshed, a `restricted` room of version 8 whose allowed space the account is in shows the Join sheet, and a `knock_restricted` room of version 10 whose allowed space the account is not in gets no sheet and no request; with the fault proxy rewriting the summary's `room_version` of a version 7 `knock` room to `org.example.foo`, the link gets no sheet and no knock; with two accounts signed in, the Join sheet's informative text reads the address and count, then "You're joining as …", and the Ask to join sheet's reads the address and count, "You're asking as …", then "The people who manage it decide whether to let you in."; a row that chooses another sheet, any join or knock before the default button, or a knock on a server that advertises nothing from v1.1 turns it red); `joinLinkFollowsTheGuestAccess` (guest account, `guest_strict`: a `can_join` room shows the Join sheet and Join sends one `POST /rooms/{roomId}/join`; a knock room asks for ES 1.4.7's full-account explanation for knocking and sends no knock; a room whose guest access is `forbidden` gets no sheet and no request; `guest_forbidden` stays zero); `joinActionIsIgnoredOnEventAndPersonLinks` (an event link with `action=join` takes the event link's path; a person link with `action=join` shows the profile); `lockedAccountWindowStateSwapsListAndTranscript` (production window, a `RestrictionBoard` report of `.locked` for the window's account and stand-in views in `LockedAccountSlots`: the stand-ins show in place of the list and transcript with no row and no composer, Compose and File > New Message, New Group or Room…, Create Space… and Browse Public Rooms… are disabled, the Filter menu's scopes and filters, their View menu items and Edit > Find's items are disabled and ⌘F does nothing, the Filter menu's accounts section switches to another account whose list shows, and the list returns when the board clears; a board that starts with a stored lock shows the stand-ins from the first frame; with the account active none of this shows); ES-B1 `app.coldLaunch`, `firstFrameMakesZeroRequestsAndZeroDecryptCalls` (C83, C74) and ES-B2 within budget; renders of [S3] at three sizes, light and dark; renders of the Join and Ask to join sheets on the window, light and dark; the entries CR-W14-19 hosts here: `queuedLeaveKeepsTheSelectionUntilConfirmed` (the shown conversation and the inspector stay while a leave is queued and clear only once it is confirmed), `chatLinkRoutesToNewMessageOrTheDirectConversation` (a person link with `action=chat` selects the existing direct conversation, or opens New Message with the person filled in and creates nothing before the send) and `unbanSlashCommandFollowsTheUnbanGate` (`/unban` in `RoomSlashCommands` runs only where Room Settings' Unban gate holds) |
| W14.4 | Sidebar: conversation rows, the height cache, pinned grid, Filter menu and spaces, sidebar search with suggestions and results, Low Priority, narrow and compact rows, the accounts section; the row actions of DESIGN.md [S4] with their gating facts (pin order, Low Priority, Mark as Unread, Hide Alerts for any room, user tags and the New Tag sheet, Copy Link to Conversation, the held rows (a leave from this Mac held until another conversation is selected; removed and banned conversations kept until forgotten, owner decision 16, answer 18) with Forget Conversation… and Remove from List… and their alerts in 3.30, and the Conversation menu's Tags, Copy Link, Forget and Remove from List responders), the Mentions list of highlight records (owner decision 16, answer 17) and Tags filter of [S5], and server search in sidebar results [S6] (CR-W14-18) | `Sources/FabricUI/RoomList/` (except `MemberListViewController.swift`), `Sources/FabricUI/Focus/QuickSwitcher.swift` (removed), `Sources/FabricPresentation/RoomList/`, `Sources/FabricPresentation/Search/` | W14.3, W12.4; the audit repairs it builds on: the room-actions repair (`RoomActions.markUnread`, `pin`, `unpin`, `moveToLowPriority`, `removeFromLowPriority`, `PinOrder`), W3.4's tag order and user tags (its per-tag query ordered by the tag's `order`), W6.3's server search results and eligibility and its `ServerSearchFailure.unrecognized` (DESIGN 4.4), W7.2's per-room notification read and mention history with each record's kind, highlight or notify (DESIGN 4.4), W12.1's permalink builder; and these headless requests of DESIGN 4.4: DC 10.5's list keeping a room whose own membership is `ban`, or `leave` sent by another user over `join`, until it is forgotten or removed from the list, across relaunches and continuity resets, with left rooms included (`include_leave`) in a new store's initial sync; `RoomActions.removeFromList` and the `removeFromList(_:)` selector (W14.3); W14.3's Conversation menu following 3.29's sidebar-items and held-conversation paragraphs (DESIGN 4.4) | opus | `conversationRowGeometryMatchesReference`; `heightOfRowIsACacheLookup`; `rowLabelsCarryCountsAndState`; `everySwipeActionHasAMenuItemAndAKey`; `pinnedGridCentresPartialLines`; `pinnedGridHoldsNineInTagOrder` (with a tenth and an eleventh favourite continuing as rows in tag order, and a favourite without `order` after them); `dragToGridPinsAndDragOutUnpins` (the written `order` lies between the drop's nearest ordered neighbours; a drop before the first tile writes one below it; a drop among favourites without an `order` lands after the last ordered pin; a drop before a first tile at 0, or between equal neighbours, renumbers with `PinOrder.spread` and writes only the rooms whose order changes); `filterMenuFollowsMessagesShape`; `filterButtonNeverShowsTheScope`; `twoHundredSpacesKeepTheMenuShort`; `outOfScopeMentionMarksTheFilterItem`; `searchHasNoFilterChips`; `searchSuggestionsShowRecentsAndPhotos`; `messageResultsAreMiniBubbles`; `twentyFastKeysAfterCommandFAllReachSidebarSearch`; row actions and filters (CR-W14-18), each in the production window over tuwunel and read back from the server's request log: `markAsUnreadWritesTheFlagNotTheReadMarker` (on a read conversation the context-menu item, the leading swipe and ⇧⌘U each call `RoomActions.markUnread`; the server receives `PUT .../account_data/m.marked_unread` with `{"unread": true}`; the row shows the unread dot, the item flips to Mark as Read, the room is under Filter By > Unread, no receipt or `m.fully_read` write is queued, and opening the conversation clears the dot; a guest's flag stays on the Mac); `markAsUnreadWorksWhenTheServerAdvertisesOnlyV1_11` (the fault proxy rewrites `/versions` to advertise v1.11 only: the item, the leading swipe and ⇧⌘U are each offered on a read row and each still sends `PUT .../account_data/m.marked_unread` with `{"unread": true}`; an item hidden or a write missing turns it red); `leadingSwipeFlipsWithTheMenuItem` (the leading swipe reads Mark as Unread with `message.badge.filled.fill` on a read row and Mark as Read with `message.fill` on an unread or marked row, as the menu item and ⇧⌘U do; a title or a glyph of the other state turns it red); `contextMenuPinAppendsAndUnpinRemovesTheTag` (Pin on an untagged row puts it after the last ordered pin and the server receives `PUT .../tags/m.favourite` with an `order` in [0, 1] above every other pin's; with two favourites without an `order` written by nio, the new tile comes before them; with the last ordered pin at 1, written by nio, Pin renumbers with `PinOrder.spread`, the new room last and above every other pin, and writes only the rooms whose order changes; a received order of 1.5 is shown where it sorts and is written back inside [0, 1] only when a renumbering moves it; with nine favourites the room becomes a `pin.fill` row; Pin on a Low Priority row sends `DELETE .../tags/m.lowpriority` first; Unpin sends `DELETE` and returns the row to the list); `lowPriorityActionMovesTheRowAndBack` (an untagged row moves into the collapsed group with `PUT .../tags/m.lowpriority`; on a pinned row `DELETE .../tags/m.favourite` comes first and the grid loses it; the item's title flips; Remove from Low Priority sends `DELETE` and returns the row; dragging onto and out of the group row does the same; the item is in the [S4] menu-parity render); `lowPriorityRowsFollowTagOrder`; `tagsSubmenuTogglesTags` (checkmarks follow the room's tags; choosing one sends `PUT` or `DELETE .../tags/u.work`); `newTagWritesUPrefixedNameWithin255Bytes` (Add is disabled for an empty name and for a 254-byte name with the too-long line; a 253-byte name writes `u.` and the name, 255 bytes); `bareTagNameShowsAsIs` (a synced `work` shows as "work" and `work.q3` as "work.q3"; `m.unknown` and `com.example.x` never show); `tagsWithTheSameDisplayNameShowAsOne` (nio writes a bare `work` to one room and `u.work` to another: the Tags submenu and Filter By > Tags show one "work" item, the filter lists both rooms, the item is checked on each, choosing it removes the tag that room carries, and on a third room it writes `u.work`; New Tag… with "work" writes `u.work`); `filterByTagsListsUserTagsOnly`; `tagFilterCombinesWithScope`; `tagFilterRowsFollowTheTagsOrder` (rooms tagged `u.work` by nio with orders 0.7, 0 and 0.2 and two without an order list as 0, 0.2, 0.7, then the unordered two newest first; a new message in the 0.7 room does not move it); `tagsFilterAbsentWithoutUserTags`; `copyLinkToConversationUsesAliasOrViaServers` (the pasteboard holds the alias link for a room with a canonical alias, and for a multi-server room without one the percent-encoded room ID link with the builder's `via` servers in rank order); `hideAlertsFromTheRowWorksForARoomWithoutARule` (for a room with no push rule the swipe, the menu item and ⌥⌘M each send the edit W14.8's switch sends; the row then shows `bell.slash` and the hollow unread dot, and the trailing swipe, which read Hide Alerts with `bell.slash.fill`, reads Show Alerts with `bell.fill`; Show Alerts deletes the rule; a title or a glyph of the other state turns it red); `forgetLeftConversationRemovesItAfterConsent` (after Leave the held row offers Forget Conversation… in place of Leave; the alert's Cancel sends nothing; Forget sends one `POST /rooms/{roomId}/forget`, schedules the forgotten-room compaction and the row leaves; with the held row selected, the Conversation menu holds Forget Conversation… in place of Leave Conversation…, hides Pin, Mark as Read or Unread, Hide Alerts, Move to Low Priority and Tags ›, keeps Copy Link to Conversation, and its Forget opens the same alert and sends one `POST /forget`; joined rows never show the item; the alert's buttons are Cancel then a destructive Forget); `leaveFromAnUnselectedRowHoldsItAndOffersForget` (Leave Conversation… from the context menu of a row that is not selected, and from its trailing swipe, holds that row in place with the left variant while another conversation stays open; its menu offers Forget Conversation…, which sends one `POST /forget`; selecting another conversation lets the row go; with `/leave` held back by the fault proxy, the row reads "Leaving…", keeps its joined menu with Leave Conversation… disabled and stays selected, and takes "You left this conversation" only once the leave is answered; with `/leave` answered 403 `M_FORBIDDEN`, the row returns to its joined preview and full menu, enabled Leave included); `removalOrBanKeepsAHeldRowUntilForgotten` (with another conversation open, nio kicks the user from one room with the reason "spam" and bans the user from another: each row stays in its place with "You were removed from this conversation" over the reason in quotation marks, or "You were banned from this conversation", and offers Copy Link and Forget Conversation…; both stay through selecting other conversations, a scope and a filter change and a relaunch of the app; a fresh sign-in on a new store lists them again; Forget on each sends one `POST /forget` and the row leaves for good; an unban by nio changes the banned line to the removed one; an invitation from nio turns the row into an invite row; a row that leaves early, or a removal shown as "You left", turns it red); `leaveFromAnotherDeviceRemovesTheRowEvenWhenOpen` (nio's session of the same user leaves the open conversation and an unselected one: both rows leave the list on that sync, the open one's pane shows No Conversation Selected, and nothing is held); `forgetAbsentWhereTheServerForgetsOnLeave` (the fault proxy's `/capabilities` advertises `m.forget_forced_upon_leave` `{"enabled": true}`: after Leave the held row's menu holds Copy Link to Conversation only, no Forget item, no alert and no `POST /forget` appear, and the "You left" bar has no Forget Conversation… button; the Conversation menu over the selected held row holds neither Leave nor Forget; a row removed by nio offers Copy Link and Remove from List… and no Forget (the held bars' buttons are W14.7's checks); with the entry absent, `enabled` false, or the facts not known because `/capabilities` answers 500 on a fresh store, the item is offered and enabled in the row menu and the Conversation menu); `removeFromListWhereForgetIsNotOffered` (with `m.forget_forced_upon_leave` `{"enabled": true}`, and in a second run for a guest account: a row removed by nio stays held through selection changes and a relaunch, its menu and the Conversation menu offer Remove from List…, whose alert's Cancel changes nothing; Remove sends no request, the row leaves, and a relaunch does not bring it back); `conversationMenuOverHeldLeftRowOffersForgetNotLeave` (a held row from a confirmed leave on this Mac, one from a removal and one from a ban, each made while the conversation was open and again while another was: each, selected, shows its line and a Conversation menu whose last item is Forget Conversation…, with no Leave Conversation…, Pin, Mark as Read or Unread, Hide Alerts, Move to Low Priority or Tags ›, and with Copy Link to Conversation enabled; an item left visible, or a hidden Copy Link, turns it red); `conversationMenuDisablesRowItemsOverAPreviewOrAnInvite` (with a room preview shown, and with an invitation shown: Pin, Mark as Read or Unread, Hide Alerts, Move to Low Priority, Tags › and Copy Link to Conversation are in the Conversation menu and disabled, ⇧⌘U beeps and sends nothing, and the invite row's context menu holds none of them; for a guest, Pin, Hide Alerts, Move to Low Priority and Tags › are absent instead, while Mark as Read or Unread and Copy Link to Conversation are shown and disabled; a hidden item that should be disabled turns it red); `guestRowMenuOffersNoTagPushRuleOrForgetItems` (with a guest account no Pin, Unpin, Hide Alerts, Low Priority, Tags or Forget appears in a menu, swipe or VoiceOver action, and the grid accepts no drop; Mark as Unread and Copy Link stay; a removed row offers Remove from List…); `rowActionsOfferedUnderTheSpecMinimumProfile` (a full account behind the spec-minimum proxy profile is offered every row action above and each reaches the server); `mentionsListShowsRecordedMentionsNewestFirst` (a keyword match, a pill mention and an `@room` mention by an admin (`m.mentions` with `room: true`) in an encrypted room are listed, newest first; a plain message is not, even in a room whose rule notifies for every message; a row opens the transcript at its event; the Dock menu's Show All Mentions item opens the list on the Messages scope); `mentionsListOfferedToAGuest` (also under the spec-minimum profile); `searchFromMentionsReturnsToMentionsOnEscape`; `serverSearchRowFollowsOfferedSearchingFailedFinished`; `encryptedOnlyScopeShowsNoServerSearchRow`; `serverSearchRowAbsentForAGuest`; `serverThatDoesNotSearchHidesTheRowAndSaysSo` (the fault proxy answers `/search` with 404 `M_UNRECOGNIZED`, and in a second run with 405 and no body: the row goes, the note says so; a 500 shows the `.failed` row instead); `serverOnlyHitShowsOnServerInMetaAndVoiceOver`; `serverHitBoldsItsHighlights`; `roomNameChangeResultRendersAsSystemLine`; kept unchanged: `focusedRowSurvivesReorderAndWindowShift` (C102, R1-P16), `mouseSelectedRoomKeepsListUnfrozenAndReorders` (R2-PERFORMANCE-14), `roomListRendersEachCommittedSkeletonSegment` (R2-PERFORMANCE-09), filter under one frame for 5,000 rooms (SEARCH-06/07); ES-B11 within budget; renders of [S4], [S5], [S6], [S15] rows, [S19] menu, the [S4] row menus (joined, leaving, Low Priority, invite, held left, removed, banned, held left and removed on a server that forgets on leave, guest), the Conversation menu over a held conversation, a preview and an invite, the forget and remove alerts, the swipe actions in both states, the grid with nine tiles and two `pin.fill` rows, the New Tag sheet, the Mentions list and its empty state, and search results with a server page |
| W14.5 | Transcript core: bubbles and runs, content kinds of C6 (text with mentions of you, inline emotes and images, code, media with captions, animated images, stickers, files, audio, location, link cards), date lines, the conversation header and room intro (the intro also inside W14.10's preview pane), status lines and receipts (threads included), typing, sending states with their fixes (Try Again, Delete Message, account and server limits) and the row for a redaction on its way ([S12], "Unsending…", CR-W14-20), decryption and authenticity states (messages from unverified devices collapsed), identity cards, system events and removal lines (membership reasons and knock outcomes, server ACL changes, third-party invites, policy server removal, upgrade and predecessor lines, shared history, silenced calls, verification request cards), the read marker, floating buttons, the focused-event states and Jump to Date (CR-W14-26) | `Sources/FabricUI/Timeline/` (except `Timeline/Interactions/`), `Sources/FabricUI/Accessibility/`, `Sources/FabricPresentation/Timeline/`, `Sources/FabricPresentation/Layout/` | W14.3 (its Conversation menu hides Jump to Date… from 3.29's row), W12.4, W10.2's per-item pending-redaction read (DESIGN 4.4, CR-W14-20), and the audit repairs A86, A21, A22, A89, A60, A61, A56, A59, A32, A55, A66, A123, A65, A58, A71, A79, A45, A46, A47 and A99 (`.build/audit/plan.json`), which DESIGN 4.4's W14.5 entry maps to the surfaces and checks that need them | opus | `bubbleRowsMatchTheReferenceGeometry`; `runsBreakWhereTheSpecSays`; `lullInsertsATimeLine`; `everyEventHasATimeLine`; `sentBubbleFillFollowsScrollPosition`; `plainBubblesInRoomsWithoutEncryption`; `sentFileAndLinkCardsAreNeutral`; `conversationHeaderShowsAddressAndLock`; `removalIsAnEventLine`; `receiptChangesDoNotRelayoutRows` (PERF-15); `everyOutgoingPhaseRendersItsRow` ([S12] table, including `failed(.noAnswer)`, the suspended wait and the user-limit and resource-limit rows); `pendingRedactionRendersItsRow` (CR-W14-20, fed by the per-item pending-redaction read, not by an `OutgoingPhase`: offline, a queued unsend of the newest own message gives `bubblePending` and "Unsending…" in its status line after 2 s, never red; one of an older own message and a queued removal of a received message give `bubblePending` alone, with "unsending" or "being removed" in the label; no row's height changes; the look ends when the redaction lands or is refused); `identityChangeCardSitsAtThePointOfChange`; `reduceMotionLeavesOnlyOpacityAnimations`; CR-W14-26 additions, each through the production composition (`DesignScene` over tuwunel) and failing when the surface is missing: `gaveUpSendShowsNotDeliveredWithTryAgain` (fault proxy answering 502 to `PUT /send` until the give-up; Try Again with the proxy healed reaches Delivered); `failedMessageTryAgainDeliversIt`; `deleteFailedMessageRemovesItsEcho`; `suspendedAccountSendWaitsWithoutRed` (`PUT /send` answered `403 M_USER_SUSPENDED`: "Waiting · Account Suspended", a status line that is not a control, `ColourAudit` finds no red, Delete Message and Copy in the context menu, Copy Link, Forward… and Pin shown and disabled, and no Try Again; when the proxy stops refusing, the parked intent's rate-limited retry (W0.4 repair) reaches Delivered without a click); `lockedAccountSendResumesAfterUnlock` (every request but logout answered `401 M_USER_LOCKED` with `soft_logout: true`: no re-authentication, no transcript row under W14.13's locked state, and after the lock lifts the same transaction ID is sent once and reads Delivered); `userLimitFailureOffersLearnMore` (offered with an `http(s)` `info_uri`, absent with another scheme; the `can_upgrade` line only when true); `resourceLimitedSendOffersContactAdministrator` (Contact Administrator… with a `mailto:` or `https:` `admin_contact`; "Administrator: …" and no item with plain text; Contact Server Support… with no contact and a support document that lists one; nothing with neither); `focusFailureShowsAnAlertAndKeepsTheRows` (404, 403, 502 and a store failure: the rows that showed stay, or the live end for a link from a notification, under a window-modal alert with the [S8.6] title, text and buttons; no [C21] state replaces the transcript); `tryAgainRefocuses`; `permalinkToEditHighlightsTheOriginal`; `jumpToDateSheetRendersItsStates` (light and dark: picker, resolving, no message, failure); `jumpToDateScrollsToThatDaysFirstMessage` (the date line flashes, no bubble does); `jumpToDateWithNoLaterMessageSaysSo`; `jumpToDateToAnEmptyDayLandsOnTheNextDay` (the later day's date line is at the top and flashes, nothing is added to the transcript, and VoiceOver announces both days in one format); `jumpToDateOfferedFromV16` (offered when supported: the item is present and enabled and sends `timestamp_to_event`; present and disabled with no conversation selected and again offline; hidden over a held conversation); `jumpToDateAbsentBelowV16` (absent when unsupported: with the fault proxy advertising only v1.5 and `unstable_features` stripped as `spec-minimum` strips them, and again with v1.5 plus `org.matrix.msc3030`, the Conversation menu has no Jump to Date item with a conversation selected or with none, ⇧⌘T beeps and sends nothing, and no `timestamp_to_event` request leaves; the hiding is W14.3's, from 3.29's row); `guestHasNoJumpToDateItem` (shared with W14.11: a guest on tuwunel, which advertises v1.6 or later, has no item with a conversation selected or with none, ⇧⌘T beeps, no `timestamp_to_event` request leaves and `guest_forbidden` stays zero); `captionedMediaShowsItsCaptionBubble` (a received `m.image` with `filename` dog.jpg, a different `body` and a `formatted_body`; fails when the caption is absent or plain, or when the image joins a stack with the image before it); `inlineEmoteDrawsItsImageNotAPlaceholder` (the reserved rect's pixels match the fixture emote); `inlineEmoteFallsBackToAltText`; `receivedCustomEmoteDrawsAtLineHeightWithTitleTooltip` (received and sent bubbles, the hover tooltip shows the shortcode; a 2:1 emote is one line tall and two line heights wide, not squeezed square); `stickerTooltipIsItsBody`; `stickerAccessibilityLabelCarriesBody`; `animatedStickerAdvancesFramesWhileVisibleAndKey`; `animatedStickerShowsFirstFrameWithPlayUnderReduceMotion`; `animatedStickerStaysStillWhenSystemAutoplayIsOff` (the system's Auto-play animated images off, Reduce Motion off: first frame and the play circle, no frame advances); `animatedImagePausesWithoutPlayCircleWhenWindowIsNotKey` (the window resigns key, then the app deactivates: frames stop on the current frame and no play circle is drawn; they go on when the window is key again); `pausedAnimationPlaysFromKeyboardAndVoiceOver` (with Reduce Motion on, a selected image and a selected sticker each play once on Return, and the message's "Play" custom action plays it; with Reduce Motion off the action is absent; a message whose only animation is a custom emote has no "Play" action and no play circle under Reduce Motion, and Return does not play it); `stickerCellRequestsAnimatedThumbnail` (on tuwunel's own `/versions` the thumbnail request carries `animated=true`; with `/versions` rewritten to advertise only v1.10 the thumbnail request carries no `animated` and a 400 KiB GIF sticker is fetched as the original and animates, while a 3 MiB one shows its still thumbnail without the play circle); `locationCardShowsDescriptionAndCoordinates`; `openInMapsUsesTheGeoURI` (the URL handed to `NSWorkspace` is checked; an unparsable `geo_uri` has no button); `ownMentionPillIsAccentColoured` (a received pill of the user is bold in the accent colour; with `m.mentions` listing the user the label adds "mentions you" and PN stores a highlight record for it; with `m.mentions` leaving the user out (a bridged message) on a server whose push rules hold no legacy body rule, the pill is still accent-coloured, but no mark shows, the label has no "mentions you" and PN stores no highlight record, so the Mentions list does not hold it; another person's pill and a pill of the user inside the user's own message keep the text colour); `ownMentionWithoutPillShowsTheMentionMark` (`m.mentions` only, a keyword and `@room` from a moderator show the mark and the label's "mentions you", each with a highlight record stored; an `m.mentions.room` from a sender below `notifications.room` shows no mark and no "mentions you"; with the account's `.m.rule.is_user_mention` disabled, an `m.mentions`-only message shows neither and stores no highlight record; the account's own message never shows it; another person's pill stays in the text colour); `mathsFormulaShowsItsLaTeXSourceOnHover` (an inline and a block formula: the tooltip and the message's VoiceOver label carry the exact LaTeX source, typeset or fallen back to the sender's HTML; before W12.6 lands every formula shows the sender's HTML and the tooltip and label still give the source; owner decision 16, answers 9 and 19); `bridgeSessionMessageShowsRedAuthenticityGlyph` (a session created by another user's cross-signed device: the text with the red shield; one whose creator device is not cross-signed: the Undecryptable row, no text, no red shield); `authenticityGlyphPopoverNamesTheCase`; `unverifiedDeviceMessageIsCollapsedWithShowMessage`; `showMessageRevealsAndKeepsTheShield`; `historyBundleMessagesShowSharedBy`; `statusLineShowsReadersFromOthersReceipts`; `threadStatusUsesThreadReceipts`; `threadStatusFallsBackToUnthreadedReceipts`; `typingBubbleAppearsWhenAnotherUserTypes` (B types, A's transcript shows the bubble and "Bob is typing"; B stops, it goes); `ownTypingNeverShows`; `membershipLinesFollowTheSpecTable` (one event per cell of [C11]'s table, each by the member and by another sender where the table splits them: the line equals the table's string with the names filled in, and there is no line for the no-change and must-never-happen cells or a leave without `prev_content`, also when Fabric holds the event `replaces_state` names; invite → leave by another sender reads "Bob cancelled Alice's invitation"; a leave → invite carrying `third_party_invite` gives only the third-party line, never "Bob invited Sam" as well); `removalsAndReasonsNeverFoldIntoRuns` (in a room above `churnMemberThreshold` with Show Joins and Leaves off, a removal with a reason, a ban and a declined knock each show their line and reason while joins are hidden; below it they end the run instead of joining it); `systemLinesCarryMembershipReasons`; `ignoredCallLineShowsItsReason` (`publicRoom` and `silentByRules` read "· Silenced" with their reason; `notForMe` reads "Call from Alice to Bob" with "This call was for Bob." and no "Silenced"; none of these lines has Call Back or any other action, also while the call is live (what [D26] shows then is W14.3's `callItemsAreOfferedOnlyWhereACallCanBePlaced`); an `ownCall`, `alreadySettled`, `expired`, `unknownAgeOutsideLive` and `catchUpArrival` invite each shows its ordinary call line without "Silenced"); `serverACLChangeIsAnEventLine`; `thirdPartyInviteLineNeverShowsTheAddress` (an `m.room.third_party_invite` reads "Alice invited <display_name>", a revoked one "Alice cancelled the invitation for <display_name>", and the bound `m.room.member` invite "Bob's invitation to <display_name> went to Sam" as that event's only line; no line or label holds the address); `wipedPolicyServerIsAnEventLine`; `tombstoneLineStatesTheUpgradeWithNoButton` (design corpus row 12, Old Project upgraded: the line reads "Bob upgraded this conversation to a new room" and has no button and no VoiceOver action, for a member and for a guest, and the window holds at most one Go to New Room, the [C14] bar's; it fails when the transcript offers Go to New Room); `upgradedRoomLinksBackToPredecessor` (design corpus row 12, Old Project upgraded: at the top of the new room the line's Go to Earlier Room selects the old room; absent in a room without a predecessor); `predecessorOffersJoinWhenNotAMemberViaCreateSender` (an account not in the old room sees Join Earlier Room, whose join carries `via` the create sender's server; the old room's server unreachable through the fault proxy gives the [S21] wording with Try Again; `403 M_FORBIDDEN` to the join gives "The earlier messages aren't available to you." with no action, rendered; `403 M_USER_SUSPENDED` gives the suspension sentence, `M_USER_LIMIT_EXCEEDED` the account-limit line (with "This limit can be raised." only when `can_upgrade` is true, Learn More only for an `http(s)` `info_uri`) and `M_RESOURCE_LIMIT_EXCEEDED` the usage-limit line with Contact Administrator… for a `mailto:` `admin_contact`, each with no Try Again and Join Earlier Room still offered, and when the proxy stops refusing, Join Earlier Room joins; it fails when any of the three removes the action or reads "aren't available"; for a member of the old room whose `/context` answers 403 or 502, the old room shows its live end under [S8.6]'s Message Not Available or Couldn't Load Message alert and the line keeps its action); `predecessorActionFollowsTheOldRoomsGuestAccess` (a guest account on tuwunel at the top of a new room whose predecessor it is not in, the old room world-readable: with the old room's `m.room.guest_access` `can_join`, Join Earlier Room is offered and its join succeeds with `via` the create sender's server; with `forbidden`, and again with no `m.room.guest_access` event, no action and "The earlier room doesn't allow guests."; with the old room not world-readable, so the state read is refused and the fact unknown, Join Earlier Room is offered; a guest in the old room is offered Go to Earlier Room; a full account in the `forbidden` case is offered Join Earlier Room; it fails when the action is offered to the refused guest or hidden from an allowed or unknown one); `previewIntroLineFollowsTheBar` (the intro inside W14.10's preview pane, rooms not world-readable: a `knock` room in version 7 previewed by a full account on a server advertising v1.1 or later shows "Ask to join to see messages" once and no "Join to see messages"; the same room previewed by a guest, a `knock` room in version 6, and that room with the server advertising only v1.0 show the bar's caption and neither line; a `public` room shows "Join to see messages" once; a world-readable `knock` room shows its peeked rows and neither line; it fails when both lines show or when the line names an action the bar lacks); `verificationRequestCardEndsAtThePromptDeadline` (at T+2 min no Verify…, the expired line and the notification withdrawn; a cancel from Alice gives the cancelled line at once; a `ready` from the user's second nio device removes Verify… at once with "You answered Alice's request on another device", failing while Verify… remains; that device's cancel gives "You declined Alice's request on another device"); `unsupportedMethodRequestOffersIgnoreSendingMUser` (a request listing only an unknown method shows the sentence and Ignore without Verify…; Ignore sends one cancel with `code` `m.user`, read back by nio, and the card reads "You ignored Alice's request to verify"); kept unchanged: `accessibilityAuditFindsLabelsAndActionsOnEveryRow`, `messageFloodStaysWithinAnnouncementLimit`, `focusedRowSurvivesReorderAndWindowShift` (C102, R1-P16), `catchUpOf500MessagesShowsLatestWithGapThenFillsInOrder` (C53), `fuzzCorpusOf10000EventsRendersEveryRow` (C97), `idleUserIsNotFocusedThroughRealPublisher` (C5); ES-B2, ES-B3, ES-B4, ES-B6, ES-B8, ES-B11, ES-B13, ES-B14 within budget; renders of [S7] header, [S8], [S10], [S12], [S14] transcript parts, [S15] intro, [S8.6] focus alerts and the Jump to Date sheet |
| W14.6 | Transcript interactions: the message menu with palette rows (C9), tapback clusters, picker and attribution, reply connectors, quotes and counts (C10), the reply overlay for replies and threads (C27), edit in place and edit history (C26), polls with the editor and Poll Details (C24), photo stacks and the photo grid (C25), popovers (C22) | `Sources/FabricUI/Timeline/Interactions/` (new), `Sources/FabricUI/Threads/` (new), `Sources/FabricPresentation/Threads/`, `Sources/FabricPresentation/Polls/` (new) | W14.5 (also [C6]'s rule that a media event whose `filename` is present and differs from `body`, a captioned image or video, stands alone and ends the stack before it, which C25's grouping follows, CR-W14-26), W14.7; the audit repairs it draws on, which DESIGN 4.4 asks to be planned before it starts: W2.6 (`RoomCapabilities`), W4.2 (pinned events), W10.2 (reply marks on every item kind; the per-item pending-redaction read, also W14.5's input), W12.1 (redaction rights and reason, `toggleReaction`, the permalink builder, the guest redaction path), W7.1 (`M_DUPLICATE_ANNOTATION`); and on develop, DESIGN text from two sibling records: CR-W14-26's 3.8.3 row for messages from unverified devices (the quote's words) and CR-W14-22's [C14] rule for encrypted rooms (the composer's level, which the menu shares) | opus | `messageMenuFollowsMessagesOrder`; `paletteRowsHoldClassicsThenRecents`; `recentRowFollowsRecentEmojiAccountData`; `tapbackClusterPlacementAndOrder`; `tapbackPickerKeysOneToSix`; `pickerDimsAndShowsAttribution`; `richReplyOpensOverlayAndClosesAfterSend`; `threadReplyKeepsTheOverlayOpen`; `overlayUsesTheFullTranscriptWidth`; `connectorAndQuoteFollowAdjacency`; `editFieldReplacesTheBubbleInPlace`; `editHistoryExpandsInline`; `pollWidthsFollowVoteShare`; `pollHasNoAddChoice`; `undisclosedPollHidesVotersUntilEnded`; `pollDetailsListsVotersAndNoVotes`; `photoStackGroupingRule` (a rich reply, and a media event whose `filename` is present and differs from `body`, a captioned image or video, each stand alone and end the stack before them, [C6], CR-W14-26); `photoGridOpensAndReturns`; `reduceTransparencyMakesOverlaysOpaque`; `threadNotificationOpensTheOverlay`; `recentRowSkipsUnrecognisedEmoji` (shortcode, `mxc://`, empty and multi-emoji entries, a lone skin-tone modifier and characters `emoji-test.txt` does not list on their own ("1", "#") take no slot and are kept by the write path; "❤️" and "1️⃣" show; the unqualified "❤" and "©" show as "❤️" and "©️", and choosing one sends and records the fully-qualified form; "❤" and "❤️" both among the recents take one slot); `paletteWithoutRecentsHoldsAddEmojiAlone` (a new account and a guest: row 1 the classics, row 2 Add Emoji… alone at its leading edge, the picker capsule the classics only); `choosingASelectedReactionRemovesIt` (production window: palette item, picker click, key and Return, and Character Viewer each give one `sync.redact` of the confirmed annotation); `removingASendingReactionCancelsIt` (offline: the queued annotation is cancelled, nothing reaches the server); `choosingTheSameTapbackNeverSendsASecondAnnotation`; `refusedReactionRemovalRestoresTheBadge` (an `M_FORBIDDEN` from the fault proxy on the reaction's redaction: the badge returns, the alert gives the reason, and the next message sends before OK is pressed); `removeReactionIsAVoiceOverAction` (a classic by its label, another emoji by its Unicode short name, "Remove Party Popper Reaction", an image-pack key by its `body`, a text key in quotes); `selectedReactionIsNotAControlWithoutTheRedactionLevel` (`m.room.redaction` at 50 for a member at 0 who may react and gave a heart: the heart is absent from the palette's classics row and the picker capsule, the other five classics keep their order, the section header "You can't remove your reactions in this conversation." is the menu's first item, directly above the palette rows, the picker shows the same line under its capsule, key 1 in the picker and the heart from the Character Viewer send nothing, there is no Remove action, and the badge and the VoiceOver reactions summary still show the heart; with `m.room.redaction` at 0 the heart is in the palette, selected, and no header shows); `ownReactionsStayRemovableWithoutTheReactionLevel` (`m.reaction` at 50 and `m.room.redaction` at 0 for a member at 0 who gave a heart before the change: the menu holds one palette row with the heart alone, selected, and choosing it gives one `sync.redact`, as the Remove Heart Reaction action does; without an own reaction, no palette rows); `paletteAbsentBelowTheReactionLevel` (`m.reaction` above the member's level in a room that is not encrypted: no palette rows, no picker and no Tapback action, and the Conversation menu's Tapback… is hidden (`isHidden`) while that conversation is shown, so ⌘T beeps and sends nothing, and is shown and enabled once a conversation where the member may react is shown; in an encrypted room, `m.reaction` at 100 hides nothing for a member at 0 and the reaction it sends is accepted, while `m.room.encrypted` above the member's level hides the palette, the picker and the Tapback action; under the `spec-minimum` proxy profile, whose power levels omit `events` and `events_default`, a member at 0 is offered the palette); `mediaStickerLocationAndPollRepliesShowTheirQuote`; `quoteOfAnyOtherEventIsNeverBlank` (replies to a call event, to an `m.room.name` state event and to an event of a type Fabric does not know: the first two quoted by their [C11] line, the third as "Message", each spoken the same way); `quoteThumbnailComesOnlyFromTheCache` (an image quote shows the cached thumbnail; with the cache emptied it shows "Photo" and the media log holds no request from the quote path; a thumbnail filled in later leaves the row heights unchanged); `replyBreaksAPhotoStack`; `quoteShowsUndecryptedAndRemovedOriginals` (waiting, undecryptable, from an unverified device of its sender in 3.8.3's words with no text or thumbnail until Show Message or until the device is cross-signed, from a sender the user blocked ("Message from someone you blocked", no text, thumbnail, name, connector or Show Original, the ordinary quote once unblocked), removed and not loaded, each updating in place; a reply whose body carries a fallback quote of such an original shows none of it); `replyLabelNamesTheOriginal` (label and the Show Original action; the spoken form of each quote state, "replying to Alice: message from an unverified device, hidden", "replying to a message from someone you blocked" and "replying to a message that isn't loaded" included, never the hidden text); `replyAndEditAbsentBelowTheSendLevel` (an announcement room with `events_default` 50: a member at 0 has no Reply…, Reply in Thread…, Edit or End Poll… on any message, no swipe reply, the Conversation menu's Reply…, Reply in Thread… and Edit Last Message hidden (⌘R, ⇧⌘R and ⌘E beep and send nothing), no matching VoiceOver actions, and the composer shows [C14]'s no-permission caption; at 50 all are offered; in an encrypted room, `m.room.message` and `m.poll.end` at 100 hide nothing from a member at 0, whose reply, edit and poll end are accepted, while `m.room.encrypted` above the member's level hides them all and replaces the field; in a room an admin at 100 upgraded, whose old room keeps the admin's level above `events_default`, and in one whose server skipped the power change so a member at 0 still reaches it, the composer shows [C14]'s "Room upgraded" row, and neither account has Reply…, Reply in Thread…, Edit, a swipe reply, ⌘R, ⇧⌘R or ⌘E (each beeps and sends nothing), the matching VoiceOver actions, or palette rows other than its own reactions, while Undo Send…, Remove… for the admin, Pin and End Poll… on the admin's open poll stay; a check that reads only the send level fails on the admin); `sendingItemsAbsentOutsideJoinedRooms` (a room the account left, the same room for a former moderator still listed at 50, a room a guest was removed from when guest access changed, a room the account was kicked from (membership `leave` sent by a moderator, with a reason) and one it was banned from (membership `ban`), each held in the list: no palette, Reply…, Reply in Thread…, Edit, Undo Send…, the Delete key, Remove…, Pin, Unpin, End Poll… or Report… and none of their VoiceOver actions, and the Conversation menu's Reply…, Reply in Thread…, Tapback… and Edit Last Message hidden, while Copy, Copy Link, Forward…, Share… and Tapback Details… stay; a check that reads only membership `leave` fails on the ban case); `actionItemsDisabledWhileLevelsAreUnknown` (power levels held back by the fault proxy: the palette, Undo Send…, the Delete key, Remove…, Pin and End Poll… are drawn disabled or do nothing, with no VoiceOver action, and send nothing, Reply… and Edit open the composer; once the levels arrive the next menu offers each item or leaves it out; meanwhile the Conversation menu's Tapback… is shown and disabled; the room's encryption held back as `unknown` with `m.reaction` at 0 and `m.room.encrypted` at 50 for a member at 0: the palette is disabled, and with both at 0 it is offered at once); `menuBarMessageItemsFollowTheirFacts` (the Conversation menu's Reply…, Reply in Thread…, Tapback… and Edit Last Message read from the production `NSMenu` after `menuNeedsUpdate(_:)` and validation: hidden where the shown conversation's facts deny them, as the three checks above list; shown and disabled with no conversation selected, over a preview and an invite, in an empty conversation, for Edit Last Message with no own message, for Reply in Thread… on a rich reply and inside the thread overlay, while the target has no event ID, and for Tapback… alone while the power levels are unknown; never disabled offline; each key of a hidden or disabled item beeps and sends nothing; all four enabled in a joined room whose facts allow them; all four hidden for an admin at 100 in an upgraded room, whose level still reaches the send level); `removeOfferedOnlyAtTheRedactLevel` (one room rendered for a 50-level and a 0-level account: the moderator has Remove… on others' messages, a v12 creator's included, never on own; the member has none; with `events["m.room.redaction"]` at 100 and `redact` at 50 the 50-level account has no Remove… and no Remove action on others' messages; with the event level at 0 and `redact` at 100 it has Undo Send… and no Remove…; also under the `spec-minimum` proxy profile, whose power levels omit `redact` and `events`, so the defaults decide); `undoSendWithheldBelowRedactionEventLevel` (Undo Send…, the Delete key and the VoiceOver action absent or inert when `m.room.redaction` is above the account's level, in an encrypted room too, where the `m.room.encrypted` level does not change it); `guestRedactionFollowsTheAdvertisedVersion` (a guest at moderator level with a confirmed reaction: on a server advertising v1.18 it is offered Undo Send…, taking the reaction back by its palette item and the Remove Heart Reaction action, and Remove…; when the proxy advertises v1.17 at most it has none of them: the reaction is absent from the palette and picker under the header "Guest accounts can't remove reactions on example.org.", choosing it in the Character Viewer sends nothing, and there is no Undo Send…, Remove… or Remove action; in an encrypted room on the v1.18 server, the guest's Remove… with a reason sends `PUT /rooms/{roomId}/send/m.room.redaction/{txnId}` whose plaintext content holds `redacts` and `reason`, no `m.room.encrypted` event and no `/redact` request, and the server accepts it); `removeSendsTheReasonThroughTheProductionComposition` (a scripted moderator's Remove… with a reason sends `PUT /rooms/{roomId}/redact/{eventId}/{txnId}` with that `reason`); `pendingRemovalShowsItsStateAndOffersNoSecondRedaction` (fed by the per-item pending-redaction read, never by an `OutgoingPhase`; offline, Undo Send… on the newest own message gives `bubblePending` and "Unsending…" in its status line after 2 s, never red; on an older own message and, for a moderator's Remove…, on a received message, `bubblePending` alone, the label carrying "unsending" or "being removed", and every row's height unchanged; meanwhile that message's Undo Send… and Remove… are drawn disabled, the Delete key does nothing and their VoiceOver actions are absent; back online one redaction reaches the server); `refusedRemovalShowsTheReasonAndFreesTheConversation` (an `M_FORBIDDEN` from the fault proxy: the next message sends before OK is pressed, the alert gives the reason, the message keeps its bubble and its items); `reportMessageReachesReportEventThroughTheProductionReporter` (Report… on another's message sends `POST /rooms/{roomId}/report/{eventId}` with the reason through the real `ServerReporter`); `reportAbsentOnOwnMessagesForGuestsAndOutsideJoinedRooms`; `forwardListsOnlyDestinationsThatMaySend` (the chooser leaves out a conversation the account left and one whose level for the type on the wire is above the account's: an encrypted destination with `m.room.message` at 100 and `m.room.encrypted` at 0 is listed and the forward is accepted there, one with `m.room.encrypted` at 100 is left out; an account whose every joined conversation denies the type, and a guest joined to one such room, have no Forward… and no Forward action); `copyLinkCarriesViaServers` (the pasteboard string from the menu item in a scripted multi-server room: percent-encoded IDs, `via` in rank order, no ACL-denied server, no IP literal); `pinAndUnpinWriteThePinnedEvents` (Pin sends the state `PUT` with the event appended and the existing order and unknown entries kept; when nio pins another event after the menu opens and before Pin is chosen, both pins are in the room's list afterwards (DC 13.2's fetch, merge and read-back); Unpin removes it; the item reads Unpin for a pinned event; a guest at the level pins too; Pin is offered in an encrypted room whose `m.room.encrypted` level is above the member's when the `m.room.pinned_events` level allows it); `pinAbsentBelowThePinnedEventsLevel` (no item and no request for a member below the level; also under the `spec-minimum` proxy profile, whose power levels omit `events` and `state_default`, so the default of 50 leaves a member at 0 without Pin and offers it at 50); `copyLinkAndPinWaitForTheEventId` (disabled while `queued`, `sending`, `waiting` and `uploading`, absent for `failed` and `blocked`, offered once the event ID arrives); `replyInThreadAbsentOnRelatedEventsAndInsideThreads` (no Reply in Thread…, ⇧⌘R action or VoiceOver action on any message whose content carries `m.relates_to`: an `m.reference`, a thread reply and a rich reply (`threading.md`'s server rule, HTTP 400 `M_UNKNOWN`); offered on a plain message; inside the thread overlay absent on every message, and Reply… there sends an `m.thread` relation to the root with `m.in_reply_to` naming the chosen message and `is_falling_back` false); `threadsEditsAndReactionsNeedNoAdvertisedVersion` (the fault proxy advertising only v1.3 with `unstable_features` stripped: Reply…, Reply in Thread…, Edit and the palette are offered, and the reply, thread reply, edit and reaction are accepted and shown, the thread in the overlay and the reaction as a badge); `pollVotingFollowsMembershipAndTheResponseLevel` (an open disclosed poll with votes, through the production window: in a held conversation the account was banned from, an unencrypted room with `m.poll.response` at 50 for a member at 0, and a room an admin at 100 upgraded, the capsules keep their widths, fills and voters but are not buttons, show no empty `circle`, carry no vote actions, and a click sends nothing, while a click on voter avatars opens Poll Details; at 0 a click sends one `m.poll.response` and a second click takes it back; in an encrypted room `m.poll.response` at 100 changes nothing for a member at 0, whose vote is accepted, while `m.room.encrypted` at 50 denies it; while the power levels are held back the capsules are disabled and send nothing; once the poll has ended no option is a button; a check that reads only membership `leave` fails on the ban case); ES-B20 within budget; renders of [S8.4], [S8.5], [S9], polls (an open one where voting is denied among them), stacks and editing, an image reply and a sticker reply, the palette with and without recents and with a reaction left out below its section header, the picker with its caption, an image quote with its thumbnail, a reply to a stacked photo, a quote from an unverified device, a quote of a blocked sender's message, a pending unsend, the Remove alert |
| W14.7 | Composer: the glass capsule, Add menu, sticker picker, placeholders, draft previews inside the field, notice line, autocomplete look, replacement bars, the overlay composer mode; CR-W14-22 adds media captions, the sticker send path, pack references and the pack encryption footer, `:` emote results and emotes kept in edits, the one-off location, the join conditions and the knock and invite bar actions with Block, the held-conversation bars (left, removed, banned) with Forget Conversation…, or Remove from List… on the removed and banned bars where Forget isn't offered (owner decision 16, answer 18), Go to New Room under its one gate and only on the bar (joined, held after a leave or a removal, or previewed), a guest's sends on servers before v1.2, and send-permission gating over `RoomCapabilities` | `Sources/FabricUI/Composer/`, `Sources/FabricPresentation/Composer/` | W14.3, W12.4 (guest accounts and `AccountCapabilities`); W2.6, W4.2, W12.1 and W12.2 for the repairs CR-W14-22 builds on; and the rows DESIGN 4.4 asks to be planned before it starts for W14.7's headless repairs (the sticker command, `LocationSource`, `RoomUpgradeNavigation` with its `offer(for:)` gate) | opus | `composerIsOneGlassGroupOfThree`; `composerGeometryMatchesReference` (M52); `composerGrowsToEightLinesThenScrolls`; `draftPreviewsGrowTheFieldTo300`; `addMenuHasExactlyFabricItems`; `stickerPickerHasOneTabPerPack`; `placeholderFollowsRoomEncryption`; `composerHasNoRecordButton`; `replacementBarPerSituation` (C14 table, each row reached through [C14]'s "Which row shows" order); `heldRemovedAndBannedBarsOfferForget` (owner decision 16, answer 18, with the conversation open: nio removes the user from a public room, and the bar reads "You were removed from this conversation" with Rejoin and Forget Conversation…, whose alert's Forget sends `POST /forget`; nio bans the user, and the bar reads "You were banned from this conversation" with Forget Conversation… and no Rejoin; the user leaves an invite-only room from this Mac, and the bar reads "You left this conversation" with Forget Conversation…, no Rejoin and never the needs-an-invitation caption; leaving a `knock` room of version 7 gives "You left this conversation" with Ask to Join and Forget Conversation…; behind a fault proxy whose `/capabilities` has `m.forget_forced_upon_leave` with `enabled` true, and in a second run for a guest account, each of the three keeps its line, has no Forget Conversation… and sends no `/forget`, while the removed and banned bars show Remove from List…, whose alert's Cancel changes nothing and whose Remove sends no request, takes the row out of the list and leaves No Conversation Selected, and the "You left" bar shows no list button; with the row's menu open over the same conversation, the bar and the menu offer the same list item in every case; a room the user is banned from, opened from a link as a preview, reads "You're banned from this conversation" with no button); CR-W14-22, each through the production window over tuwunel unless it says otherwise: `textWithOneAttachmentIsSentAsItsCaption` (one image with formatted text gives one `m.image` with `filename`, `body`, `format`, `formatted_body` and `m.mentions`, and in the reply overlay and in a thread the event carries the overlay's `m.relates_to`); `textWithSeveralAttachmentsIsSentSeparately` (the attachments in order, then the text as its own message, each with the overlay's relation; one image whose typed text is exactly its file name is sent the same way, the image and then the text); `captionOfferedWhenServerAdvertisesV110` (the "Add a Caption" placeholder with one attachment); `captionAbsentWhenServerAdvertisesOnlyV19` (fault proxy advertising v1.9: the placeholder stays the conversation's and the text is sent as its own message); `stickerPickerSendsAnMStickerThroughTheProductionWindow` (corpus row 11's Team Stickers pack, which reaches Weekend Climbing only through its `m.image_pack.rooms` reference: a sticker local echo, the server receives `m.sticker` with the image's body or shortcode, `info` and `url`, never an `m.room.message`, and Recents gains it); `stickerRecentsShowOnlyPacksAvailableHere`; `useInAllConversationsWritesImagePackRooms` (in Design Review, Use in All Conversations on corpus row 4's room pack writes `rooms[room][state key]` in `m.image_pack.rooms`, keeping row 11's reference, and the pack appears in Weekend Climbing's picker; choosing it again removes that entry, and the pack leaves Weekend Climbing's picker and stays in Design Review's; in Weekend Climbing the tab of row 11's Team Stickers pack shows Use in All Conversations checked, and the pack header reads "From Design Review · 8 stickers" and carries the pack's attribution as its tooltip, not as a line; every pack tab's menu holds Use in All Conversations, a separator and Manage Packs…, and nothing else; choosing Manage Packs… closes the picker before the sheet titled "Stickers and Emoji" shows, and Done returns focus to the field); `manageSheetRemovesUnavailablePackReference` (a reference to a room the user left reads Unavailable Pack, and Remove writes the account data without it, keeping the other references); `packReferenceItemsAbsentForGuests` (a guest's pack tabs and Recents tab have no menu, and the pack header still shows); `packMediaWarningShowsOnlyInEncryptedRooms` (the sticker picker and the `:` panel, in an encrypted and an unencrypted room; the picker's footer is reached by Tab, and Space and VoiceOver's press action each show its explanation inside the same popover, its value going from collapsed to expanded, with no second popover opened; the `:` panel's line is static text; both lines name the account's server; with the explanation shown the popover is taller than 280 pt and the grid still shows two sticker rows); `emoteAutocompleteListsBothPacksOnSharedShortcode`; `typedShortcodeIsNeverAutoResolved`; `malformedShortcodeIsListedAndChosen` (a shortcode holding a space is listed in the text colour with its space shown and no marker, and can be chosen); `chosenEmoteIsSentAsDataMxEmoticonImg` (the sent `formatted_body` holds `<img data-mx-emoticon src alt title height="32">`); `customEmoteSurvivesEditRoundTrip` (a received message whose `formatted_body` holds an emote is edited through the production edit path, and `m.new_content` keeps the same `img`); `locationSendsMLocationWithGeoUri` (a fixed `LocationSource`: the server event has msgtype `m.location`, the exact `geo_uri` and the body; while a `LocationSource` that has not answered is pending, the plus circle shows the progress indicator, VoiceOver reads it as "Add" with the value "Finding your location", and clicking it opens the Add menu with Location disabled and the other items enabled); `locationDeniedShowsNoticeLine`; `locationTimeoutShowsNoticeLine`; `knockBarSendsKnockWithReasonAndCanRetract` (corpus row 14, Knock Club: writing a request shows Cancel, the field without the plus and emoji circles, and Send Request beside the field; Cancel and Escape return to Ask to Join and send nothing; the server log holds `POST /knock` with the typed reason, then `/leave` on Cancel Request; an invite that answers a knock turns the bar into the invite bar); `askToJoinOfferedOnlyWhereKnockingWorks` (Ask to Join offered in a `knock` room of version 7, and alone in a `knock_restricted` room of version 10 for a user in none of its allowed rooms; Join alone, with no Ask to Join, in that room for a member of the allowed space; absent, with the needs-an-invitation caption, in an invite-only room, behind a fault proxy advertising only v1.0 for both rooms, and behind one advertising only v1.2 for the version 10 room while the version 7 room still offers it; behind a fault proxy whose `/capabilities` lists `m.room_versions` without 10, and behind one whose `/capabilities` has no `m.room_versions` at all (only version "1" available), the version 10 room shows the room-version caption naming the user's server and no button; a `knock` rule in a version 6 room and a `knock_restricted` rule in a version 9 room, each set by nio, show the needs-an-invitation caption and no Ask to Join, for a member of the allowed space too; a `knock` room whose version the fault proxy reports, in its summary and in `m.room_versions`, as the custom string `org.example.v13` shows the needs-an-invitation caption and no Ask to Join, while a `public` room reported the same way offers Join; a guest gets the guest caption); `refusedKnockShowsNotAcceptedAndAskAgain` (the caption and Ask Again; after nio changes the join rule to `invite`, the needs-an-invitation caption replaces Ask Again, and a guest sees the guest caption); `joinOfferedOnlyWhereRestrictedJoinWorks` (a `restricted` room of version 8 offers Join to a member of the allowed space and shows "Only members of Fabric Team can join this conversation" with no Join to a user in none of its allowed rooms; behind a fault proxy advertising only v1.1 it shows the needs-an-invitation caption; a `restricted` rule in a version 7 room shows the needs-an-invitation caption to a member of the allowed space; a version 8 `restricted` room whose `allow` nio sets to `[]` shows the needs-an-invitation caption and no Join, from its summary and, for a user who left it, from its own state; the same room found in the directory while the fault proxy holds back `/summary` offers Join, the allow list being unknown; with the fault proxy removing `allowed_room_ids` from that room's summary, Join is offered, an omitted field being unknown; a world-readable copy whose peeked `m.room.join_rules` has `allow: []` shows the needs-an-invitation caption; the Join of a member succeeds and the other user's bar never sends a join); `guestJoinFollowsGuestAccess` (a guest previewing a public, world-readable room whose guest access is `can_join` sees Join and joins; after nio sets `m.room.guest_access` to `forbidden`, a second guest's preview shows "This conversation doesn't allow guests" with Create Account… and no Join, and the server log holds no join from that guest; the same caption for a public room with no `m.room.guest_access` event; a full account sees Join in both rooms; while the fault proxy holds back the room's state, so guest access is unknown, the guest sees Join; a public room that isn't world-readable, opened from Browse Public Rooms with the chunk's `guest_can_join` false, shows the guest caption and sends no join, and with `guest_can_join` true shows Join; a guest's `/room_summary` request carries no `Authorization` header and no `access_token`, and a `public` room whose summary says `guest_can_join` false shows the guest-access caption, CR-W14-19, as W14.10's `guestPreviewReadsTheSummaryWithoutItsToken` reads the same request); `inviteBarAcceptsAndDeclinesInTheProductionWindow` (Join produces a join and the transcript opens with its field; Decline produces a leave and the row goes); `blockOnInviteIgnoresTheInviterAndDeclines` (the alert's Block button has `hasDestructiveAction` and Cancel is the default; one account-data PUT that adds the inviter and keeps the other entries, then the leave; with the fault proxy rejecting the invite for the user before Fabric's leave and refusing that leave, the row goes and no failure line shows; Cancel sends nothing; a guest's bar has no Block, nor does an invite whose stripped member event the fault proxy sends without a sender); `goToNewRoomJoinsViaTombstoneSender` (corpus row 12, Old Project, whose old room's `events_default` and `invite` are 50 after the upgrade, as `room_upgrades.md` step 6 asks (set by the upgrade, or by nio after it where tuwunel leaves them): a member of level 0 sees "This conversation continues in a new room" with Go to New Room and never a read-only caption, and so does a moderator of level 50 with a trust-policy pause pending; the join request names the tombstone sender's server, the room's tags carry over, and the new room is shown); `goToNewRoomSelectsAJoinedSuccessor` (no join request is made); `goToNewRoomFollowsTheNewRoomsVersion` (corpus row 12 behind a fault proxy whose `/capabilities` lists `m.room_versions` without the successor's version: the bar reads "This conversation continues in a new room example.org can't join" with no button and no join is sent; with the successor's version listed, Go to New Room shows; behind a fault proxy advertising only v1.14, or failing `/summary`, Go to New Room shows; a successor whose summary gives `join_rule` `invite` reads "This conversation continues in a new room you need an invitation to join" with no button and sends no join; a `knock` successor offers Go to New Room, which opens its preview with Ask to Join and sends nothing; for a guest in the old room, a world-readable successor whose `m.room.guest_access` nio sets to `forbidden` gives "The new room doesn't allow guests" with Create Account… and no Go to New Room, and no join from the guest reaches the server, while `can_join` gives Go to New Room, which joins; in every case the bar shows `RoomUpgradeNavigation.offer(for:)`'s answer, and the tombstone line above it carries no button and no VoiceOver action); `goToNewRoomFromALeftRemovedOrPreviewedUpgradedRoom` (corpus row 12: after the user leaves the old room from this Mac, the bar reads "You left this conversation" with Go to New Room, never Rejoin, and Forget Conversation…, and Go to New Room joins the successor via the tombstone sender's server and selects it; after nio removes the user, the bar reads "You were removed from this conversation" with Go to New Room; after nio bans the user, the banned bar has no Go to New Room; with a successor whose summary gives `join_rule` `invite`, the You left bar's join slot is empty, with no Rejoin; a second account previewing the world-readable old room sees "This conversation continues in a new room" with Go to New Room, never Join; in each case the tombstone line has no button, and an upgraded room with no reachable Go to New Room outside a ban turns it red); `composerReadOnlyWhenMessagesDenied` (corpus row 13, `users_default` 0: a member of level 0 sees "Only admins can send messages" and no field at `events_default` 100; at 75, a member and a moderator of level 50 both see "Only admins can send messages" and never the moderators caption; at 50 and at 20, a member sees "Only admins and moderators can send messages"; at 150, a member and an admin of level 100 see "You can't send messages in this conversation"; at 0 with the member's own level set to -10, "You can't send messages in this conversation"); `composerEditableWhenCapabilitiesUnknown`; `composerFollowsPowerChangesBySync` (a promotion and a demotion sent by nio switch field and caption live, and the draft returns); `pollHiddenWhenPollStartDenied`; `stickersHiddenWhenStickerDenied`; `encryptedRoomAddMenuFollowsTheEncryptedLevel` (an `m.poll.start` level of 100 hides Poll in an unencrypted room and not in an encrypted one; in an encrypted room with `events_default` 0, `events: {m.room.encrypted: 100}` gives a member of level 0 "Only admins can send messages" and no field, and `events: {m.room.message: 100}` alone leaves the field and every Add menu item); `guestAddMenuExplainsPhotosAndFiles` (a guest's Add menu keeps Photos… and Files…, which open the "Needs a full account" sheet, and sends a sticker from a room pack; behind a fault proxy whose `/versions` advertises only v1.1, the guest's menu in an unencrypted room has no Stickers and no Poll and keeps Location, which sends an `m.room.message`, and in an encrypted room the field is replaced by "Guest accounts can't send messages in this conversation" with Create Account… and no send reaches the server; a full account behind the same proxy keeps every item and the field); `slashCommandRefusalsShowNoticeAndKeepText` (`/invite`, `/kick`, `/ban` and `/topic` typed without the power, and `/kick` and `/ban` of a target at the user's level or higher, each show their own sentence of [S11]'s table, keep the text and send nothing); `slashModerationSuggestionsFollowPower`; renders of every [C14] row and [S11] state CR-W14-22 adds; kept unchanged: `imeCompositionIsNeverSentOrTransformed` (C103), `returnDuringMarkedTextCommitsAndDoesNotSend`, `composerKeepsTextWhenInboxReportsDiskFull` (C54); ES-B5 and ES-B6 within budget; renders of [S11]; the entries CR-W14-19 hosts here: `slashSuggestionsListUnbanOnlyWhereUnbanIsAllowed` and `serverNoticeInvitationWithKnownTagHasNoDecline` (an invited room whose `m.server_notice` tag is known offers Join and no Decline; with the tag unknown, Decline is offered) |
| W14.8 | Details panel: the inspector column, group, person and space content, member grid and full list, threads and pinned lists, Photos and Documents tabs, Change Name and Photo; and, under CR-W14-21, each gated as DESIGN [S13] states (owner decision 15): the full list's Invited group with pending third-party invitations by display name, role text and the member menu's Remove, Cancel Invitation, Ban and Role from `RoomCapabilities` (banned people are [S18]'s), Add, Invite People…, Room Settings… and Space Settings… by power, Browse Conversations and the two reports by access and version (their Report “Design Review” and Report Alice sheets over `ReportModel`), Report… in the member menu, a guest's state writes from v1.2, the Details of a conversation the account is no longer in by its own membership (`RoomFacts.ownMembership` over [S4]'s held rows under owner decision 16, answer 18: what was received, Forget Conversation… or Remove from List… in place of Leave), pending third-party invitations judged by the accepted-token set, the person page's Message circle, Block and Unblock, the Pinned Messages page (server notices left out in the notices room), Shared Conversations over `MutualRoomsModel` and its production source with server paging, the presence line with status message and last active time from the runtime's ephemeral state (derived in `Sources/FabricPresentation/Members/`), Local Time from `m.tz`, Hide Alerts and Notify for Every Message for any conversation, the encryption pane with the shared-history line and the per-conversation key sharing override, and the Server Administration page over `AdminModerationOperation` and `AccountReads` | `Sources/FabricUI/Details/` (new), `Sources/FabricUI/RoomList/MemberListViewController.swift`, `Sources/FabricPresentation/Members/` | W14.3; the audit repairs it renders: W2.6 (`RoomCapabilities`), W3.4 (active server notices), W4.2 (ignore list and pinned events reads), W5.3 (admin moderation gated by `m.account_moderation`, the profile's `m.tz`), W6.1 (presence keeps `last_active_ago`, its arrival and `status_msg`; the on-demand presence read), W6.2 (`setSharingPolicy`), W7.2 (one room's notification setting), W8.3 (`HistorySharingDisplay`), W9.1 (presence exposed to the window), W12.2 (`MutualRoomsModel`'s production source); DC 9.9's accepted third-party invitation tokens (4.4's request for CR-W14-21) | opus | `detailsContentPerKind`; `detailsGeometryMatchesReference` (M53 to M59); `memberGridComesBeforeTheSwitches`; `memberGridShowsEightThenShowAll`; `detailsTabsAreInfoPhotosDocuments`; `photosTabIsThreeColumnsWithBottomBar`; `hideAlertsMapsToPushRules`; `groupsShowNoCallCircles`; `fiveThousandMembersScrollWithinFrameBudget`; kept unchanged: `partialMemberListIsLabelledPartial`; panel key-view loop and accessibility audit; renders of [S13] per kind and tab; CR-W14-21, each through the production window or composition unless marked unit: `sharedConversationsListsLocalThenServerRooms` (scripted `mutual_rooms` answer); `sharedConversationsPageThroughTheServer` (the recording transport sees the first page without `from`, then Show More sends the `next_batch` as `from`, and Show More goes once `next_batch` is absent); `sharedConversationsKeepTheLocalListWhenTheServerFails` (and Try Again starts from the first page); `sharedConversationsAskNothingBeforeV119` (a server advertising v1.18: no `/mutual_rooms` request; the caption "Showing conversations on this Mac." while one joined conversation's member list is partial, and none once every member list is complete); `sharedConversationsCountMatchesTheList` (a complete server page of three rooms and one room only the store knows: the row reads 4 and the page shows four rows; a two-page answer with `count` 3, page one holding A with a `next_batch` and page two B and C, while the store knows A, B and C: the row reads 3 before the first page, after it and after the second; a two-page answer with `count` 10, page one holding four rooms and page two the six others the store already knows: the row reads 10 after each page; in both the count is never above the final number and never goes down); `sharedConversationsNameServerOnlyRooms` (a room only the server lists shows its summary's name, never its room ID, and opens the conversation); `sharedConversationsAbsentForGuests`; `memberListShowsPendingThirdPartyInviteByDisplayName` (never the address; a revoked invitation, its content emptied, is not listed; scripted invite then join and invite then leave, each seen only through a fresh initial sync whose state holds the join or the leave with the invite, `third_party_invite.signed.token` included, in its `unsigned.prev_content`, list Sam under Joined after the join and nowhere after the leave, with no pending row in either, and after a relaunch and a later display name change replaces that join the row still does not come back; an invitation whose token no received member event names, with the join's `prev_content` left out, stays listed as pending until scrollback delivers the invite; the VoiceOver labels of an invited member and a pending invitation); `memberMenuOffersRemoveAndBanOnlyBelowOwnLevel`; `creatorNeverOfferedRemoveOrBan` (room version 12); `roleLabelsFollowPowerLevels` (Creator for a v12 creator); `changeNameHiddenWhenNameStateDenied`; `addCellNeedsTheInviteLevel`; `spaceInvitePeopleNeedsTheInviteLevel` (a space member below the space's `invite` level has no Invite People…; at it the item is offered); `settingsRowsNeedPowerToChangeSomething` (with the default power levels an ordinary member sees neither Room Settings… nor Space Settings… and a moderator sees both; a member whose power allows only `m.room.topic` sees Room Settings…); `browseConversationsAbsentForGuests`; `reportConversationNeedsV113` (a server advertising v1.12 shows no Report Conversation…; on v1.13 it is offered and sends `POST /rooms/{roomId}/report`; absent for a guest); `reportPersonNeedsV114` (the same with v1.13 and v1.14 and `POST /users/{userId}/report`, on the Person kind, the person page and the member menu, where Report… follows Block and Server Administration follows it above the destructive group); `memberRoleSubmenuFollowsPowerLevelChange` (a moderator is offered Moderator and Member and no Admin; no Role on an equal or higher member or on a room version 12 creator; choosing writes `m.room.power_levels` through the shared-document edit; lowering one's own role asks first); `moderationItemsWaitForPowerLevels` (with the room's state, and so its `m.room.power_levels`, held back after a join, the member menu has no Remove, Ban or Role, and they appear when it arrives); `invitedMemberOffersCancelInvitation` (the alert's wording; confirming sends the kick with the reason; Keep Invitation sends nothing); `removeAndBanAskWithAReason` (the kick and the ban carry the reason; Cancel sends nothing); `blockAsksThenAddsToTheIgnoreList` (Block writes `m.ignored_user_list` with the person added and the other entries kept; Cancel writes nothing); `blockedPersonShowsUnblockAndUnblockRemovesThem` (and a synced change from another device flips the row); `blockIsAbsentForYourselfAndForGuests`; `pinnedListFollowsTheEventOrderAndOmitsUndisplayablePins` (403, 404, redacted and state-event pins left out of list and count; with the event fetches held, the Details row is there without a count from the panel's first frame and gains the count with the first displayable pin, so it never appears late; in a room whose every pin answers 404 it leaves only after the last answer); `noticesRoomPinnedListLeavesOutServerNotices` (the tagged room pins one `m.server_notice` and one `m.text`: only the `m.text` is listed, count 1; with only the notice pinned the row is absent); `pinnedRowJumpsToTheEvent`; `unpinInThePinnedListNeedsThePowerToPin`; `currentlyActiveShowsOnlineWhateverTheLastActiveTime` (unit, fixed clock: online, `currently_active` true, `last_active_ago` 2 hours reads "Online"); `presenceLineFollowsEachState` (unit); `memberRowsUseTheShortPresence` (unit: "Online" for every online state, "Away", "Last active 2h ago", "Offline"); `noPresenceShowsNoLine`; `presenceLineReachesTheWindow` (a scripted `/sync` `m.presence` for Bob changes the Details subtitle and his member row, and `unavailable` then reads "Away" within one sync); `presenceChangeDoesNotRelayoutOtherMemberRows`; `personDetailsShowsStatusMessageAndLastActive`; `openingPersonDetailsFetchesPresenceOnce` (one `GET /presence/{userId}/status` per opening, none for a guest); `localTimeShowsWhenTheProfileSharesATimeZone` (a v1.16 server, a profile with `m.tz`) and `localTimeAbsentBeforeV116` (a server advertising v1.15 whose profile still carries `m.tz`, and a profile without `m.tz`); `localTimeDoesNotDependOnProfileFieldsCapability` (a v1.16 server whose `m.profile_fields` is `enabled: false` still shows the box); `hideAlertsMapsToPushRules`, now starting from a room with no rule: with "Notify me when my name is mentioned" off it sends exactly `PUT /pushrules/global/override/{roomId}` with actions `[]` and an `event_match` condition on `room_id`, with it on the room rule `PUT /pushrules/global/room/{roomId}` with actions `[]`, off deletes the rule, and the switch shows the state after the echo; `notifyForEveryMessageAppearsOnlyInMentionsOnlyRooms` (including a one-to-one conversation, absent under the default one-to-one underrides and present only when scripted rules make its default mentions-only); `notificationSwitchesAbsentForGuests` (Hide Alerts, Notify for Every Message and Send Read Receipts); `hideAlertsKeepsItsRuleWhenTheMentionSettingChanges` (a room hidden through the room rule stays hidden after "Notify me when my name is mentioned" is turned off, its switch reads on and Off deletes that room rule; a room hidden through the override likewise after the setting is turned on; no push rule request is sent when the setting changes); `encryptionRowShowsHistorySharingLine` (renders of shared, world_readable, joined and unencrypted rooms: the line exactly in the first two; VoiceOver label "Encrypted, earlier messages may be shared with new members"); `historySharingLineUpdatesWhenVisibilityChanges` (a synced change updates the open panel); `roomSharingOverrideWritesSetSharingPolicyForRoom` (the items carry [S24]'s three labels; each issues `setSharingPolicy(.room(id), policy)`, Use Default clears it, and the pop-up shows the stored value on reopening); `unencryptedEncryptionRowHasNoDisclosure` (an unencrypted room's row has no chevron and opens no pane, and gains the disclosure when encryption is turned on while the panel is open); `serverAdministrationAppearsOnlyWithTheCapability` (scripted capabilities: `lock` true and `suspend` false shows only Lock Account; the capability absent or false, the `spec-minimum` proxy profile, a server advertising v1.17 whose capabilities still report `lock` and `suspend` true, a user of another server and the account's own user show no box and no menu item); `lockSwitchAsksThenSendsAdminLock` (Lock sends `PUT /_matrix/client/v1/admin/lock/{userId}` with `{"locked": true}` through `edge.adminModeration`; Cancel sends nothing; off sends `{"locked": false}` at once); `suspendSwitchAsksThenSendsAdminSuspend`; `serverAdministrationShowsCurrentStateAndSessions` (the GETs' state, and whois devices and connections, with the empty device key as "Not linked to a device"; at the 300 pt column a full IPv6 address and a long user agent are truncated in the middle, each with its full text as tooltip, and "Last seen" is on its own line); `sharedConversationsRowsKeepTheirPlace` (a second page that confirms a room the store listed leaves every shown row in place and adds server-only rooms after them; reopening the page shows `MutualRoomsModel`'s order); `personPageFromTheMemberListHoldsOnlyPersonRows` (clicking Bob in "Design Review"'s member list pushes his page with a back button holding the header with presence and status, Local Time, Verify, Shared Conversations, Block, Report… and Server Administration where each gate holds, and no notification or receipt switch, Encryption, Pinned Messages, Leave or tab, and exactly one action circle, Message; the user's own page holds the header and Local Time only, with no action circle; ⌘[ returns to the member list); `roomSettingsRowMarksRecommendedUpgrade` (W14.10's rule, CR-W14-19: the mark for a room version `m.room_versions` does not label stable, for a user with power for `m.room.tombstone` only); `groupedBoxRowFormsFollowTheGeometry` (static value rows 47 pt; subtitle rows 52 pt with one subtitle line and 66 pt with two; hairlines inset 16 pt); `serverAdministrationRefusalsNameTheirCause` (scripted: a 403 `M_FORBIDDEN` on both reads for another administrator while the refreshed capabilities still allow lock: "You can't suspend or lock Bob's account. Administrators of example.org can't act on each other's accounts." with no Try Again, never "You're not an administrator"; a 403 after which the refreshed capabilities no longer report `m.account_moderation`: "You're no longer an administrator of example.org." and no box or menu item after going back; a 404 `M_NOT_FOUND`: "Bob doesn't have an active account on example.org." with no Try Again and no Sessions; a 500: "Couldn't load Bob's account." with Try Again; a refused Lock `PUT` returns the switch to off); `heldLeftConversationDetailsOfferForgetNotLeave` (production window over tuwunel: Sam, a moderator at power 50, has "Design Review" open and is removed by nio; his held conversation's Details keeps the header, members without Add, Threads, Pinned Messages without Unpin, Encryption without the key sharing box, the tabs, Report Conversation… on v1.13 and Forget Conversation…, and shows no notification or receipt switch, Edit, Change Name and Photo…, Room Settings…, call circle or Leave, and no Mention, Role, Remove or Ban in the member menu; the same after a ban; Forget opens the forget alert and sends `POST /rooms/{roomId}/forget`; with `m.forget_forced_upon_leave` `enabled` true, and for a guest, Remove from List… takes Forget's place, opens the remove alert and sends nothing, and Leave never shows; removed while another conversation is open, then selecting the held row, gives the same Details, and so does a relaunch; a leave from this Mac shows Leave disabled while it is queued, then Forget Conversation…; a leave nio sends from Sam's other device closes the inspector as the row leaves the list; a rejoin restores every row); `reportSheetsWordTheirTarget` (Report “Design Review” and Report Alice with their sentences, the reason field and no pop-up, Cancel and Report; an empty field sends `{"reason": ""}`; the thank-you line; the `M_NOT_FOUND` lines keep the typed reason; Block Alice… after a person's report only while Alice is not ignored); `guestStateWritesNeedV12` (a guest whose power allows removing, banning, roles, the name and pins on a server advertising v1.1 sees no Accept, Decline, Remove, Cancel Invitation, Ban, Role, Edit, Change Name and Photo…, Room Settings… or Unpin; on v1.2 each is offered as for a member with that power); `personPageMessageCircleOpensTheOneToOne` (with a direct conversation it selects it; without one it enters New Message with Bob in "To:" and sends nothing; absent on the own page and for a guest with no direct conversation; the member menu's Message does the same);  `lockingFromThePersonPanelLocksTheUser` (integration against tuwunel, whose first user is an administrator); `alertButtonsFollowTheHIGOrder` for its alerts; renders of [S13] Pinned Messages, Shared Conversations, the encryption pane, Server Administration, the member list with the Invited group, the member menu with Role, the person header with presence, status message and Local Time, and the person page pushed from a group's member list; the entries CR-W14-19 hosts here: `spaceInfoOffersAddConversationsToAdmins`, `askedToJoinGroupAcceptsAndDeclines` (production window over tuwunel: nio knocks, Accept sends the invite and Decline the leave, each read back by nio) and `askedToJoinButtonsFollowInviteAndKickPower` (a member below `invite` sees no Accept, one below `kick` or at the person's level no Decline, and the group without buttons still lists the request), with a render of the member list's Asked to Join group |
| W14.9 | Settings window: toolbar panes, every pane in Messages' classic form (D13, owner decision 4), Accounts in Mail's layout, devices list, text size, read receipts, invitations; Accounts' three tabs (own name, photo, status, presence and time zone; email and phone with Let people find me; password or the OAuth account page; the account-ending group with the buttons of W14.13's Sign Out of All Devices… and Deactivate Account…; devices with OAuth deep links; the slots W14.11 fills (This Mac, Recovery, Key Backup, Message keys, Get Sign-In Code…, old session data); identity server, its Other… sheet, the unhashed-lookup sheet and the identity server question and terms sheet shared with W14.10), one guest rule for every pane (absent rows under one line), other apps that get notifications, blocked people, the key sharing policy and the restriction alerts, each drawn only where the server allows it (DESIGN 3.24.1 to 3.24.8 and 4.4's hand-offs, owner decision 15, CR-W14-27), over the headless parts the 2026-10-22 audit repairs of W0.4, W2.1, W4.2, W5.3, W6.1, W6.2, W11.4, W12.1 and W12.2 provide | `Sources/FabricUI/Forms/Settings/`, `Sources/FabricUI/Forms/Notifications/`, `Sources/FabricUI/Forms/Storage/`, `Sources/FabricUI/Forms/Sessions/`, `Sources/FabricUI/Forms/Advanced/`, `Sources/FabricPresentation/Settings/` (except `HealthBanner.swift`), `Sources/FabricPresentation/Navigation/Destination.swift` | W14.3 | opus | `settingsWindowUsesToolbarPanes` (tab style, title per pane, zoom disabled, last pane restored, width 600); `everyPaneUsesTheClassicFormStyle`; `textSizeSliderHasSevenSteps`; `sendReadReceiptsAlsoControlsTyping` (D17); `allowInvitationsWritesInvitePermission` (offered on tuwunel and under the spec-minimum profile while `/versions` lists v1.18 or later: unchecking writes `m.invite_permission_config` with `default_action: block`, checking writes it without `default_action`, and DC's shared-document editor keeps the event's other keys; with `/versions` rewritten by the proxy to v1.17 the row is absent, no `m.invite_permission_config` write is sent, and a guest's Privacy & Security line leaves out "choose who may invite you"; red when the row is drawn, or drawn disabled, below v1.18); `settingsPanesHostTheSecuritySlots` (CR-W14-23's check with this placement: renders of Privacy & Security and of a member account's form with stand-in views in the slots, "This Mac:", "Recovery:", "Key Backup:", "Message keys:" then "Send message keys to:" in the encryption group, and with a guest chosen the Message keys stand-in drawn and the other three taking no space, Get Sign-In Code… at the leading edge under the device list and Old session data at the end of Devices; a stand-in that reports nothing takes no space; red when a slot is missing or out of order); `guestSettingsRowsFollowTheCapabilities` (one rule for every pane, owner decision 15: a guest's Accounts form has the three tabs with the rows 3.24.1 gives a guest, every row it marks "full account" is absent and its explanation line is present once; with a guest chosen in Notifications and Privacy & Security, and in General when every signed-in account is a guest, the rows 3.24 lists are absent, never disabled, with the pane's one line where the first would be: in Notifications every push-rule row of PN 1.12 (Notify me when my name is mentioned, keywords, direct chats, group rooms, calls, invites and Everything off on every device) and Other apps, with no `/pushrules` or `/pushers` request sent for the guest, while Notifications on this Mac and the preview privacy choice stay; in Privacy & Security Allow invitations, Blocked People and the This Mac, Recovery and Key Backup slots, while Message keys: and Send message keys to: stay; red when any of them is drawn for the guest; with a guest and a full account signed in, General draws Send read receipts and Link previews; the rows a guest is offered work; Remove Guest Account… is disabled with its help text while W12.4's upgrade attempt runs and enabled once it ends; red when any row is drawn disabled because the account is a guest); `accountFormEditsNameAndPhoto` (production composition over tuwunel: committing Name changes the `displayname` tuwunel returns; a fixture image whose subject sits off-centre, moved and zoomed in the Photo sheet, uploads the square behind the circle and `avatar_url` becomes a downloadable `mxc`; Remove Photo and an emptied Name send `deleteProfileField`; after the removal, and for an account that never had a photo, the photo menu and the VoiceOver actions hold Choose Photo… alone); `photoOverTheUploadLimitShowsTooLarge` (`/media/config` rewritten by the proxy to an `m.upload.size` below the cropped fixture: the too-large line shows and no upload request is sent; the real limit uploads); `profileRowsFollowTheProfileFieldsCapability` (proxy-rewritten `/capabilities`: `enabled: false`, `disallowed: [displayname]` and `allowed: [avatar_url]` each draw the managed field as read-only text with its help text and send no request; with `/versions` rewritten to v1.15, `m.set_displayname: false` does the same, Remove Photo is absent and an emptied Name returns to the current name; offered under the spec-minimum profile); `shareMyTimeZoneSetsAndRemovesTz` (on sets `m.tz` to the Mac's zone and again after a zone change; off deletes it; absent with `/versions` at v1.15 and when `m.profile_fields` disallows `m.tz`); `showWhenOnlineSetsPresence` (unchecked, the next app `/sync` carries `set_presence=offline`, a nio peer reads offline, the choice survives a relaunch; the same for a guest); `statusFieldSendsStatusMessage` (one `setPresence` with `status_msg` after Return, emptying clears it, disabled while Show when I'm online is off); `contactsRowFollowsThreePidChanges` (`m.3pid_changes: false` on a legacy server, under a chosen identity server and under Ask When Needed: the list without + and −, no find-me box and no "People can find you by checked addresses.", the help text "example.org doesn't allow changing these addresses or who can find you by them." under the list, and no add, delete, `/openid/request_token`, identity server `/account/register`, `/validate` or `bind3PID` request; red when a find-me box is drawn; the same on OAuth, with "example.org doesn't allow changing who can find you by these addresses." under the list; absent capability and the spec-minimum profile: + and − and the boxes offered, and a `bind3PID` the proxy refuses with 403 `M_FORBIDDEN` shows its [S21] line under the list without Try Again and returns the box to its earlier state; OAuth with the capability absent, with and without an account page: the list read-only with its boxes, no address help text under it, the Account row's sentence); `emailAndPhoneAddByLinkAndCodeThroughTheWindow` (proxy-scripted `requestToken` answers for an email and for a phone, each with and without `submit_url`: with it both reach the code page and the typed code reaches `submit_url` unchanged; without it the email reaches the link page and the phone the text-message page; Resend Code, Resend Email and Resend Text send the first request's `client_secret` with `send_attempt` 2, then 3, and Cancel then a new Continue sends a new client secret with `send_attempt` 1; the UIA stage follows; the list shows the address); `emailAndPhoneListStates` (renders and assertions: two skeleton rows while `GET /account/3pid` is held by the fault proxy; "No Email or Phone" with + present for an empty answer; offline, the last answer with + and − disabled and the footer line; a failed read, the [S21] line and Try Again, which reads again); `emailAndPhoneRemoveAsksFirst` (also through the Delete key; `delete3pidFromAccount` carries the identity server in use as `id_server`; a proxy-scripted `id_server_unbind_result: no-support` shows "alice@example.org may still be linked on vector.im." for an address whose box was checked or mixed, also under Ask When Needed, where every box is mixed, no `id_server` is sent and the line reads "alice@example.org may still be linked on an identity server."; nothing for an unchecked one or for `success`); `findMeCheckboxesBindThroughTheIdentityServer` (scripted identity server peer behind a FixtureHTTP server: each row of the list has its own box, whose VoiceOver label names its address, and checking one acts on that row whichever row is selected; checking registers through `POST /openid/request_token` and the peer's `/account/register`, opens a session at the peer's `/validate/email/requestToken` with `send_attempt` 1, Resend sends the same client secret with `send_attempt` 2, the typed code reaches the peer's `submitToken` unchanged, and `bind3PID` then carries that `sid`, the same client secret and the access token; a phone does the same through `msisdn`; an untyped email code with an unvalidated session shows its line and binds nothing; Cancel at each step sends no `bind3PID` and returns the box to its earlier state; unchecking sends `unbind3pidFromAccount`; under Ask When Needed every box is drawn mixed, with "People can find you by checked addresses. Fabric hasn't checked vector.im yet." when discovery suggests the peer and "People can find you by checked addresses. Fabric hasn't checked an identity server yet." when it suggests none (red when either sentence is missing), no lookup, `/openid/request_token` or `/account/register` is sent, and clicking a box asks the identity server question first and, after Use vector.im, runs the lookup before any `/validate` request, so an address the peer already binds ends checked with no `/validate` request; red for an unchecked box under Ask When Needed; under a chosen server the boxes and "People can find you by checked addresses." are drawn; both are absent under None and for a guest; opening the pane with no stored access token for the peer, and with the peer answering the lookup `M_TERMS_NOT_SIGNED`, sends no `/openid/request_token` and no `/account/register`, opens no sheet and draws every box mixed with "People can find you by checked addresses. Fabric hasn't checked vector.im yet."; clicking a mixed box whose address the peer already binds ends checked with no `/validate` request); `changePasswordRowFollowsTheCapability` (absent capability and spec-minimum: Change Password…; `enabled: false`: the row's sentence, no button, no request; OAuth: the Account row with Manage Account…, or, without an account page, its sentence ending "or deactivate your account."); `changePasswordSendsLogoutDevicesOnlyWhenChecked` (Continue is enabled once the fields are filled and New and Verify match; a new password that misses a part of the spec's SHOULD names the missing parts under New Password in W14.11's words and sends nothing; Current Password answers tuwunel's `m.login.password` stage with no second prompt and a wrong one shows "The password is incorrect."; `logout_devices` false unless checked; `M_WEAK_PASSWORD` shows its sentence); `departureButtonsFollowTheServer` (production Settings window with a recording departure presenter standing in for W14.13's consents, which build after W14.9: on a legacy tuwunel, Sign Out…, Sign Out of All Devices… and Deactivate Account… are regular push buttons in that order at the leading edge of Account Information's last group, none is on Devices, and each departure button reaches the presenter with its action; on an OAuth server whose metadata has an account page listing `org.matrix.devices_list` and `org.matrix.account_deactivate`, Sign Out of All Devices… is absent and Deactivate Account… is a link with `arrow.up.forward.app` that a recording opener sees open the page with `action=org.matrix.account_deactivate`, Manage Account… carrying the one sentence "Change your password, email and phone on example.org's website.", with no presenter call and no `/logout/all` or `/account/deactivate` request; with the deactivation action not listed Deactivate Account… is not drawn and Manage Account… carries the one sentence "Change your password, email and phone, or deactivate your account, on example.org's website."; without an account page neither is drawn and the Account row's sentence names deactivation; with the facts delayed by the fault proxy both are disabled; the consents, the outcomes and the account whose server starts answering `/auth_metadata` after a legacy sign-in are W14.13's `departureConsentNeverOpensOnAnOAuthServer` and `departureConsentsNameWhatIsLost`); `oauthAccountActionsOpenTheAccountPage` (a recording opener: Manage Account… opens the page with no action; no `/account/password` or `/account/3pid` write is sent; without an account page Manage Account… is absent and the Account row shows its sentence); `oauthDevicesKeepRenameAndReferSignOutToTheAccountPage` (OAuth account with a recording transport and opener: rows render, Rename sends `updateDevice`; with `device_delete` listed, Sign Out… with `arrow.up.forward.app` opens `action=org.matrix.device_delete&device_id=<id>` and VoiceOver reads it "Sign Out on example.org"; with metadata answers that omit it, Show Device… opens `action=org.matrix.device_view&device_id=<id>` when `device_view` is listed, Show Devices… opens `action=org.matrix.devices_list` when only that is listed, and with none of the three listed there is no button and the Manage Account… line shows; the no-account-page variant shows its line and no button; with a 60-character server name the titles are unchanged and fit beside Rename…); `oauthAccountsNeverOfferDeviceDeletion` (with the facts delayed by the fault proxy, Sign Out… is disabled and nothing is sent; with and without an account page no `deleteDevice` or `deleteDevices` request is ever sent; a legacy server keeps Sign Out… with the UIA sheet); `getSignInCodeFollowsTheCapability` (W14.9's slot on Devices with a stand-in view, since W14.11 builds after W14.9: absent under the spec-minimum profile, which drops the capability, with `enabled: false`, for a guest, and on an OAuth server whose `/auth_metadata` answers while the proxy rewrites the capability to `enabled: true`, where no `/login/get_token` request is sent either; drawn with `enabled: true` on a legacy tuwunel; the button, the sheet and its code are W14.11's `signInCodeSheetFollowsTheCapabilityAndSignsInAnotherDeviceOnce`); `oldSessionDataSlotEndsDevices` (a stand-in view that reports content: a separator, "Old session data:" and the view at the end of Devices; one that reports nothing: neither the label nor the separator; the row, Remove… and its alert are W14.11's); `identityServerRowWritesAccountDataOnlyWhenChosen` (Ask When Needed and the suggestion, which sits under its "Suggested by example.org" section header and closes as "vector.im", write nothing until chosen); `identityServerOtherSheetChecksBeforeWriting` (http refused; a peer that answers `GET /_matrix/identity/v2` and 404s `/_matrix/identity/versions` is accepted, and no `/_matrix/identity/versions` request is sent; a non-identity server and a silent one show their lines; while checking, "Checking…" and the spinner are in the sheet and Use is disabled; a good server is registered with before `m.identity_server` is written; a server offering only `none` shows the unhashed sheet first, and its Cancel writes nothing); `unhashedLookupsAskFirst` (a peer whose `/hash_details` offers only `none`: no lookup leaves before Continue in "Send Addresses Without Hashing?"; opening the pane sends none and draws the boxes mixed; Cancel returns the box to its earlier state; Continue is kept per account and server, so a second bind asks nothing; a peer offering `sha256` never shows the sheet); `turningIdentityServerOffWritesNullBaseUrl` (None writes `base_url: null` and the find-me boxes and their line go; returning to a server draws them again; Ask When Needed draws them); `identityServerRowFollowsOtherClients`; `identityServerIsAskedForOnceAtFirstUse` (row at Ask When Needed with a discovery suggestion: checking a find-me box opens the question with Use vector.im, Choose Another… and Don't Use; Use writes `base_url` and the bind continues; Choose Another… shows the address field in the same sheet with the Other… sheet's checks and lines; Don't Use writes `base_url: null` and the boxes go; without a suggestion the question has Choose Another… and Don't Use; asked once per account and again for a second account); `identityTermsSheetListsOnlyMissingPolicies` (scripted identity server answering `M_TERMS_NOT_SIGNED`: only policies missing from `m.accepted_terms` are listed, Agree posts their URLs and appends them, Not Now returns the find-me box to its earlier state; opening the pane never shows the sheet); `otherAppsRowFollowsThePushers` (no pushers: no row; one: "Element on Pixel 8"; two: "Element on Pixel 8 and 1 other", and Details… lists both with their device names; an `email` pusher reads "Email to alice@example.org" in the row and "Email" over the address in the sheet; no row while the first `getPushers` is held by the fault proxy; a failed first read draws the row with its [S21] line and Try Again, which reads again); `removingAPusherAsksThenSendsNullKind` (production composition over a recording transport; the alert's destructive button is Stop Notifications for an `http` pusher and Stop Emails for an `email` one; also through the Delete key; the row goes once the last is removed and the sheet closes); `perAccountPanesFollowTheAccountPopUp` (two accounts with different pushers and ignore lists: Notifications and Privacy & Security start with the Account: pop-up, and Other apps, Blocked People and the stand-ins in W14.11's slots show the chosen account's entries; a removal or unblock changes only that account's data; Notifications draws Receive messages while Fabric is closed, the sound and the System Settings link above its pop-up and they keep their value when the account changes, while Notifications on this Mac and the preview privacy choice show the chosen account's `notify_prefs` and change only that account's; in Privacy & Security every row is under the pop-up; General has no pop-up; one account: no pop-up); `blockedPeopleListsTheIgnoreListAndUnblocks` (over a synced `m.ignored_user_list`: rows match, − sends the account-data write without that user and keeps the rest; skeleton rows while the first read is held); `addingABlockedPersonWritesTheIgnoreList`; `blockedPeopleFollowsOtherDevices`; `sharingPolicyPopUpWritesSetSharingPolicy` (the items in 3.24.6's order and words, W14.8's names; the default is Devices Their Owners Verified; choosing issues the command; the pop-up shows the stored value after reopening); `settingsPopUpsNeverTruncate` (in the 600 pt window, for each fixed item of every Settings pop-up, Send message keys to: and the Identity server's Ask When Needed, None, Other… and its suggestion, the `NSPopUpButton`'s fitting width with that item chosen is at most its column; red for the earlier "Also People Without Verification" at about 242 pt in the 238 pt column; server addresses are data and truncate in the middle with a tooltip); `sendReadReceiptsOffSendsPrivateReceipts` (unchecked, the next read position goes out as `m.read.private` and a nio member sees no `m.read`; checked sends `m.read`; with `/versions` at v1.3 unchecked sends no receipt); `restrictedOperationsEndInTheRestrictionAlert` (fault proxy answering 403 `M_USER_SUSPENDED` and 401 `M_USER_LOCKED` to a password change, a device sign-out and a profile edit: the sheet closes, no spinner remains, the alert names the restriction and offers no sign-in; with a stand-in registered in `RestrictionSupportSlot` answering `offered`, Contact Server Support… is present and its press reaches the stand-in; with nothing registered, or a stand-in answering not offered, the alert has OK alone; the support document itself is W14.13's `contactServerSupportFollowsTheDocument`); `accountsTabLabelsFitTheirColumn` (in the 600 pt window every label of the three tabs fits its 112 pt column, every control in the column ends at or before the tab box's trailing inset, the account-ending group's buttons and Get Sign-In Code… keep their natural width inside the content inset, and no button or field title is cut); renders of [S24] Accounts' three tabs for a legacy account, an OAuth account with and without an account page (with and without each departure action listed) and a guest, the email and phone list in each state with its find-me boxes unchecked, checked and mixed (mixed under Ask When Needed with and without a suggestion, and under a chosen server with no stored token, each with both sentences of the help line), the list with `m.3pid_changes` `enabled: false` on a legacy and an OAuth account (no boxes, the line in their place), every page of the add-address (email and phone, each with and without `submit_url`), the find-me, change-password, photo, identity-server (with Choose Another…'s field), unhashed-lookup and terms sheets, the rename sheet with its help text, Notifications with the Other apps row (an `http` and an `email` pusher, and a failed first read) and its sheet, two accounts with the Account: pop-up (Notifications with its app-wide rows above it), each shared pane with a guest chosen and its one line, Privacy & Security with and without blocked people and with the encryption group's five rows (stand-ins in the four slots) for a member and a guest, and both restriction alerts with and without Contact Server Support…; lint ES4; renders of [S24] every pane; ES-S7's SwiftUI audit recorded when run; the entry CR-W14-19 hosts here: `destinationCarriesTheChatAction` (a person link with `action=chat` parses to the `Destination` case W14.3 routes) |
| W14.10 | Conversation forms: the New Message "To:" capsule and suggestions, New Group or Room, Add (for a guest adding someone on another server, the hint "Invitations from a guest account may not reach people on other servers. A full account can invite them reliably." under that person, which blocks nothing, ES 1.4.7), Room Settings (with its guest-access row over `RoomSettings.guests`, CR-W12-16; a guest turning guest access off is asked first with the "Stop Allowing Guests?" alert, ES 1.4.7), Change Name and Photo sheet contents, public rooms and space browser, report, leave and encryption alerts; the room preview content pane [S15] over `RoomPreviewModel` in W14.3's content-pane slot, with W14.5's room intro and preview rule [C23] and transcript rows dimmed to 60 percent and read-only, and W14.7's [C14] bar with its join conditions; and the additions of DESIGN 3.15 to 3.18, 3.21 and 3.30 (CR-W14-19: preview and peek, directory join rules and networks, space management, join rules by room version, co-creators, email and phone invites with the identity server choice and terms, `action=chat` links, addresses and directory visibility, history footers, permissions and roles, banned people, server ACL, policy server, image packs, room version advice and upgrades, room photo, account limits, refused leaves), each offered only where its server or room fact allows it (owner decision 15); the entries CR-W14-19 assigns to W14.3, W14.7, W14.8 and W14.9 are built and checked there, among them W14.8's Asked to Join group in the member list | `Sources/FabricUI/Forms/Rooms/`, `Sources/FabricUI/Compose/` (new), `Sources/FabricPresentation/Directory/` | W14.3, W14.5 (the room intro and preview rule [C23] the preview pane shows), W14.7 (the [C14] bar and its join conditions), W14.9 (the `chat` destination, and the identity server question, terms and unhashed-lookup sheets it builds in `Sources/FabricUI/Forms/Settings/`, 3.24.4), W12.4, and the W2.1, W2.3, W2.6, W5.3, W7.1, W12.1 and W12.2 repairs whose headless paths its surfaces call (`RoomCapabilities`, the room photo write, addresses, upgrades, image packs, the identity service, third-party networks, previews, user limits, `action=chat`, refused leaves, the policy-server write of owner decision 16, answer 2) | opus | `newMessageReplacesToolbarItemsWithToField`; `toFieldGeometryMatchesReference`; `newMessageCreatesOrReusesTheDirectChat`; `newGroupSheetFieldsAndFooters`; `invitePerPersonResults`; `guestInviteToAnotherServerShowsAHintAndStillInvites` (production window over a guest account: adding a user of another server shows the hint under that person with Invite still enabled, and the invite is sent through the guest's state write; a user of the guest's own server shows no hint; a member adding the same user never sees it); `roomSettingsSectionsAndReadOnlyRows`; `guestTurningGuestAccessOffAsksFirst` (production window over a guest account: switching guest access away from `can_join` shows the alert with its title, message and buttons in the HIG order, Cancel queues nothing and leaves the switch on, Stop Allowing Guests queues the `m.room.guest_access` change; a member's switch changes at once); `directoryStatesUseTheFederationWording`; `alertButtonsFollowTheHIGOrder` for its alerts (the refused leave and decline, Delete the address, Block the server, Stop Using the policy server, Delete the pack, Lower Your Own Role included); `viewWorldReadableRoomPeeksWithoutJoining`; `worldReadablePreviewShowsDimmedLivePeek`; `closingPreviewStopsFollowing`; `previewOfARoomThatIsNotWorldReadableShowsNoPeek` (no peek; the one line under the intro follows the bar: "Join to see messages" where it offers Join, "Ask to join to see messages" where it offers Ask to Join, none where it shows a caption or Request sent, never with a closing period); `previewFromLinkOffersJoinOnly` (a public room whose history is not world-readable, from a matrix.to link); `previewPaneShowsTheC14BarForItsFacts` (production window over tuwunel through the pane: a version 7 `knock` room offers Ask to Join and sends `POST /knock`, a version 10 `knock_restricted` room offers Join alone to a member of its allowed space, a proxy whose `m.room_versions` lacks 10 gives [C14]'s room-version caption; the pane's bar equals [C14]'s row for the same facts; the rows themselves are W14.7's checks); `previewPaneHandsC14ThePeekedVersion`; `guestPreviewReadsTheSummaryWithoutItsToken` (a guest on a v1.15 server: the `/room_summary` request carries no token and [C14]'s row follows its facts, `guest_can_join` false giving the guest-access caption; a 401 `M_MISSING_TOKEN` or 403 falls back to `GET /rooms/{roomId}/state` for a world-readable room, with no session error, ES 1.3.7); public rooms and space browser rows show [C14]'s outcome for the room (the headless `DirectoryJoinAction`): `directoryKnockRoomAsksToJoin` (production sheet over tuwunel with fixture 14, Knock Club: the button reads Ask to Join and sending produces `POST /knock`, never `/join`), `inviteOnlyDirectoryRowShowsNoJoin`, `directoryRowWithoutJoinRuleOffersJoin` (spec-minimum proxy profile), `directoryRowMatchesItsPreviewBar` (each reachable [C14] row: the directory and space browser row's button or caption equals the preview bar's for the same room, account and server; a refused request shows the caption with Ask Again; a guest's captions on directory rows only, since a guest never opens the space browser), `directoryKnockRowFollowsTheSummaryVersion`, `directoryRowWaitsDisabledForItsSummary` (the button drawn disabled while the summary is out, enabled or replaced when it answers or fails), `directoryKnockRowWithUnknownVersionFallsBack`, `directoryAndSpaceBrowserRowsShowTheRoomVersionCaption` (a proxy whose `m.room_versions` lacks 10: the version 10 room's directory and space browser rows show "example.org can't join this conversation", no `/join` or `/knock`), `guestDirectoryRowsReadTheSummaryWithoutItsToken` (token-less summary reads for `knock`, `knock_restricted` and world-readable `restricted` rows only; a `restricted` row that is not world-readable sends no `/room_summary` request and shows [C14]'s outcome for unknown facts at once, never drawn waiting; a chunk's `guest_can_join` false gives the guest-access caption with Create Account… in the row and the preview alike; a refused token-less summary gives [C14]'s outcome for unknown facts), `guestDirectoryHasNoSearchField` (a guest's sheet has no search field and keeps the server pop-up; the list is a `GET /publicRooms` with no `Authorization` header, Load More sends `since`, no `POST /publicRooms` leaves; a full account's sheet has the field), `guestDirectoryRefusedShowsTheGuestSentence` (a guest on `tokenlessReads: .serverDefaults`: "example.org doesn't show its room directory to guests." with Create Account…, the "Have an address?" field still opens a preview, no session error), `directoryRowShowsViewOnlyForWorldReadableRooms` (View beside every outcome of a world-readable row, none otherwise), `joinAllJoinsOnlyRowsThatOfferJoin` (a space with a `public`, a `knock`, an `invite` and a version-not-offered child: `/join` for the `public` child only, no `/knock`; no Join All when no row offers Join; disabled while the hierarchy loads), `restrictedSpaceBrowserRowJoinsOnlyFromAnAllowedRoom`, `knockRestrictedSpaceBrowserRowOffersJoinToMembers`, `spaceBrowserRowsWithoutVersionFallBackBeforeV1_15` (the proxy advertises v1.14 and strips `room_version` and `allowed_room_ids`: [C14]'s outcomes for unknown facts, no room-version caption, no `/room_summary`); `networkPopUpScopesTheDirectory` (Find a Channel… only with a protocol instance chosen, absent for Matrix and All Networks); `networksSectionAbsentWithoutBridges`; `findAChannelUsesProtocolFields` (a failing value shows the help text with no red and Find disabled); `findOnAnotherNetworkReturnsMatrixIds` and `findOnAnotherNetworkAbsentWithoutBridges` (FixtureHTTP appservice); `networksAndFindOnAnotherNetworkAbsentForAGuest`; `addConversationsToSpaceAppearsInTheBrowser`, `removeFromSpaceDropsTheRow` and `newRoomInScopeJoinsTheSpace` (production window over tuwunel); `spaceManagementAbsentWithoutPower`; `joinRulePopUpOffersOnlyTheRoomVersionsRules` (v6, v8 and v10 server defaults, a custom default version, the `m.room_versions` capability removed, and default 10 behind a proxy advertising only v1.2); `spaceNamingJoinRulesAbsentWithoutAJoinedSpace`; `askingJoinRuleShowsTheRequestsFooter`; `newRoomInASpaceDefaultsToPeopleInThatSpace`; `newRoomInASpaceFallsBackWithoutRestricted` (default 6 with a space in scope: Only Invited People, the switch on, the footer; no footer without a space scope); `addToSpaceSwitchAbsentWithoutSpaceChildPower`; `restrictedRoomShowsPeopleInItsSpace`; `roomSettingsKeepKnockRestrictedAndAllowList`; `accessJoinRulesFollowTheAdvertisedVersion`; `upgradeLinkInAccessFollowsTheUpgradeOffer` (the footer only when Upgrade Room… is offered and lists a version with the missing rules); `coCreatorOptionOfferedOnlyForVersion12` (the token menu's Co-creator item offered with default 12, absent with default 11 and under the spec-minimum profile, the footer only once someone is ticked); `emailTokenFindsTheBoundPerson`; `unboundEmailInvitesByEmail` (production composition with a FixtureHTTP identity server); `unboundPhoneNumberOffersNoInvitation` (no invitation row, the explanation in its place, no `/invite` and no `/store-invite`); `phoneNumberTokenFindsTheBoundPerson`; `identityServerIsAskedOnceAndStored`; `identityServerSheetEscapeWritesNothing` (Escape writes no `m.identity_server` and the sheet asks again at the next token); `identityTermsAreAskedOnce` (the default button reads Agree); `noneOnlyLookupWarnsAndWaits` (the shared unhashed-lookup sheet of 3.24.4: no lookup before Continue, for a just-chosen and for a stored server); `lookupNeverRunsWhenIdentityServerIsOff`; `guestEmailAndPhoneTokensExplainAndLookNothingUp` (each token its sentence, no identity server sheet, no `/openid` or identity server request); `addSheetDisablesWhenInvitePowerIsLost`; `chatLinkOpensTheExistingDirectConversation` and `chatLinkWithNoDirectConversationPrefillsNewMessageAndCreatesNothingUntilSend` (production `AppComposition` over tuwunel: no `createRoom` before the send, exactly one after it); `guestChatLinkShowsTheFullAccountSheet`; `roomSettingsRowsReadOnlyWithoutStateLevel`; `roomAddressesSetMainAndAlternatives` and `addressRowsPublishAndRemoveAliases` (production composition over tuwunel, asserting `m.room.canonical_alias` and the directory `PUT` and `DELETE`); `addressPopUpListsOnlyCanonicalAddresses` (the main and alternative addresses only, no `GET /rooms/{roomId}/aliases` while General shows); `localAddressesStartClosedInTheAddressesSheet`; `takenAddressShowsReason` (409 `M_UNKNOWN` from `PUT /directory/room` reads taken, 400 `M_INVALID_PARAM` not valid); `directorySwitchSetsVisibility`; `directorySwitchReadOnlyWithoutAliasPower` (below the `m.room.canonical_alias` level: the read state shown read-only, no `PUT`); `directorySwitchAbsentWhenVisibilityUnreadable`; `addressesSheetAndDirectoryAbsentForAGuest` (the guest's Address pop-up writes on a v1.2 server; no Edit Addresses…, no directory switch, no directory request); `guestStateWritesFollowTheV1_2Gate` (a guest's state rows write on v1.2 and are read-only once `/versions` advertises only v1.1); `historySectionFooterNamesSharedEncryptedHistory` (the footer in the editable and the read-only state); `permissionsPopUpsWritePowerLevels`; `nameAndPhotoPermissionShowsMixedLevels`; `permissionsPopUpCapsAtOwnLevel`; `peerAtEqualLevelReadOnly`; `selfDemotionAsksFirst`; `version12CreatorsShowAsFixedCreator`; `powerLevelViolationBlocksSave`; `bannedPeopleListsReasonsAndUnbans` (production window: unbanning queues `sync.membership` unban and the person can rejoin; the date reads "on Oct 3" in en_US); `unbanAbsentBelowKickOrBanLevel` (kick 75, ban 50, the user at 50: no Unban; kick 50, ban 75, the user at 50: no Unban; a banned person at the user's own level: no Unban on that row; the user at 75 with kick and ban 50 and the person at 0: Unban offered); `blockedServersAddAndRemoveWriteTheACL` (production window over tuwunel); `firstBlockKeepsEveryOtherServerAllowed` (no ACL, Block evil.org: the written content holds `allow ["*"]` and `deny ["evil.org"]`, and nio on another server still sends); `aclWithoutAllowReadsAsNoServers`; `ownServerCannotBeBlocked`; `policyServerSetShowsTheKeyAndWrites` (for a server with a joined user, the written state holds `via` and the whole `public_keys`, with a second key algorithm kept); `policyServerWithoutAJoinedMemberReadsNotInUse` (a received `m.room.policy` whose `via` server has no joined member reads "Not in use"; in the Set… sheet a server with no joined user shows "Someone from policy.example.org needs to join this conversation first." with no Use Server, no well-known request and no `m.room.policy` write, and Use Server appears once a user of it joins); `policyServerControlsAbsentBeforeV1_18` (the proxy advertises v1.17: Set… and Remove absent, an existing `m.room.policy` still shown); `imagePackEditorRejectsInvalidShortcodes` (help text and triangle, Save disabled, no red); `savingAPackWritesImagePackState` (production composition; one usage checked writes it alone, both write no `usage`, the last checked box can't be unchecked); `packEncryptionNoticeOnlyInEncryptedRooms` ("Pack images aren't encrypted, so your server can see them."); `unstableRoomVersionShowsUpgradeAdviceToAdminsOnly`; `roomVersionsCapabilityAbsentShowsNoAdviceAndNoUpgrade`; `upgradeVersionListKeepsEveryOtherVersion` (every offered version but the room's own, older ones included; only the room's own offered gives the explanation); `upgradeSheetCarriesCoCreatorsAndUpgrades` (production window over tuwunel; the field prefilled with every current creator but the user upgrading); `coCreatorsAbsentForVersionsBefore12`; `upgradeCoCreatorsAbsentBeforeV1_16`; `upgradeRoomAbsentWithoutTombstonePowerAndForAGuest`; `changePhotoSheetUploadsAndSetsTheRoomAvatar` (production window: Choose Photo… then Done, and nio reads `m.room.avatar` with the uploaded url); `removePhotoWritesAvatarWithoutUrl` (Remove Photo only while a photo is set); `photoEditHiddenWithoutPower`; `guestChoosePhotoShowsTheFullAccountSheet` (with W14.11); `userLimitErrorsShowLearnMore` (creating a room, joining, inviting, the room photo upload and a pack's uploads, fault-proxy rejections; no Try Again); `refusedLeaveKeepsTheConversationAndExplains` (production window, scripted 403 `M_CANNOT_LEAVE_SERVER_NOTICE_ROOM` on `/leave` and on declining an invitation, and a 403 `M_FORBIDDEN`); kept unchanged: W12.2's `upgradeShowsOneEntryCarriesTagsAndRules`, `aliasJoinNoDuplicateAndJoin504StillJoins`; lint ES4; renders of [S15] preview, peek and a guest's preview, [S16] (knock, waiting, needs-an-invitation, restricted and room-version rows, a refused request with Ask Again, a guest's guest-access row, a world-readable knock row with View, Join All, the network pop-up, Find a Channel with a failing field, Add Conversations, a guest's sheet without the search field and a guest's refused directory), [S17] (join rule pop-up with space tokens and the requests footer, the space-scope fallback, the co-creator token and menu, email suggestion rows, an unbound phone number, a guest's phone token, the identity server sheet, the unhashed-lookup sheet, the terms sheet, Find on Another Network), [S18] (General with the Address pop-up, the Addresses sheet, Access for restricted and knock_restricted rooms and with the upgrade footer, History footers, Permissions with a creator and a Mixed level, Moderation with bans, blocked servers, an ACL without `allow` and a policy server settable, not in use, read-only and the Set… sheet for a server with no joined user, Stickers and Emoji and its editor in an encrypted room and with an invalid shortcode, Advanced with the upgrade advice, the sheet and the absent-capability explanation, the photo sheet), [S21] rows it owns and the account-limit line, and [S30] alerts it adds; the entry CR-W14-24 hosts here: `joinLinkPreviewShowsTheBarItsSheetFollowed` (each no-sheet row of 3.15's link table, opened from a `matrix:…?action=join` link, shows the bar's caption or pending state under the preview) and renders of the Join and Ask to join sheets over a preview, light and dark |
| W14.11 | Sign-in, registration, re-authentication, first run, verification sheets, Verify This Mac, recovery key, own devices; the surface-audit additions of [S14] and [S22] (CR-W14-23): the method page that follows the server (OAuth 2.0 aware servers, Create Account… routes, provider pictures, the email or phone account field, Use a Sign-In Code…), the Create Account page with password requirements, the terms, phone and browser stages, Forgot Password?, the discovery and user-limit states, the Sign-In Code sheet, the key storage line and Key Backup checkbox, the SAS method choice, requests without a shared method (the wording and Ignore, which W14.5's transcript card draws, and the own-device request line, which W14.11 draws in W14.13's sidebar footer; the notification is W14.14's) and the failure sentences; one order of step 2's secondary actions with the Other Sign-In Options pull-down; Create Account…'s legacy route gated by the registration probe and Forgot Password? by the reset probe (their headless halves and the other repairs it reads are scheduled first, 4.4); the Settings rows in W14.9's slots (3.24) | `Sources/FabricUI/Auth/`, `Sources/FabricUI/Forms/Security/`, `Sources/FabricUI/Onboarding/` (new), `Sources/FabricPresentation/Security/`, `Sources/FabricPresentation/Session/` | W14.3, W14.9, W14.13, W12.4, W12.5 | sonnet | `everySignInStateRenders`; `guestSignInPagesFollowTheOptionsAndFirstRunShowsOnlyNotifications` (integration through the production window, tuwunel `guests: .allowed`: the method page offers Continue as Guest… (in Other Sign-In Options, or as the single link when it is the only uncommon way in), the guest page's Name field and Continue create a guest account whose display name tuwunel then returns, and the first run that follows shows only Get Notified; with `/versions` rewritten to advertise only v1.1 the method page has no Continue as Guest… and no `kind=guest` request is sent; on `guests: .refused` the page shows "example.org doesn't allow guests." and the item goes; a page that offers the item whatever the options turns it red); `guestPageExplanationAndEveryUpgradeOutcomeRender` (the guest page, the explanation sheet for each `needsFullAccount` action family, the upgrade sheet's stages, its six outcomes and the failed continuity check, the "Finish creating your account" sheet of an interrupted upgrade with its repeated password prompt, the guest's removal-only session states, and a guest's SAS verification sheet without any cross-signing step); kept unchanged: W12.4's `upgradeOnTuwunelIsNotOfferedAndChangesNothing` and `upgradeKeepsTheUserIdDeviceRoomsAndHistory`; `firstRunStepsAreSkippableAndLeaveFooterLines`; `everyVerificationStepRenders`; for the surface-audit additions (CR-W14-23), each gate checked on both sides: `methodPageHonoursOAuthAwarePreferred` (integration through the production window against tuwunel, the fault proxy rewriting `/login` to `[{type: m.login.sso, oauth_aware_preferred: true}, {type: m.login.password}]`: only "Continue" renders, with no password or account field, Forgot Password? or Other Sign-In Options, and the bottom bar holds Back alone; the proxy records no registration or reset probe; Create Account… sends no `POST /register` and opens a URL carrying `action=register`; under `spec-minimum`, which strips the flag, the same server shows the password page and Create Account… opens the Create Account page; a page that draws a method whatever the options turns it red); `createAccountFollowsTheServersRegistrationRoute` (OAuth metadata listing `create` opens the browser with `prompt=create`; an SSO-only server advertising v1.18 opens `action=register`, and with `/versions` rewritten to v1.17 there is no Create Account…; a legacy password server: on tuwunel with registration open, W11.4's probe `POST /register` with `{}` is answered 401 with flows and Create Account… opens the form, whose stages follow those flows; Back and Continue again with the same server records no second probe; with the fault proxy answering the probe 403 `M_FORBIDDEN` there is no Create Account…; with it answering 503, then 401, Create Account… renders disabled with "Checking with example.org…" under it and becomes enabled after the injected clock passes 5 s; with 429 and `retry_after_ms: 20000` the retry waits 20 s; after three more 503s the line reads "example.org didn't answer. Go back and continue to try again." and the link stays disabled (red if a temporary answer removes the link or enables it); when route 1 or 2 applies or a flow carries `oauth_aware_preferred` the proxy records no probe; the proxy records the probe only after it has answered `GET /login` and `/auth_metadata`, red if the probe comes first; with the registration and reset probes both answered 503, one "Checking with example.org…" line renders, under Create Account…; a page that offers the form without a 401 probe turns it red; step 1 never shows it); `identityProviderButtonsShowTheServersIconOrTheNameAlone` (the icon served through the proxy renders leading the name; under `spec-minimum` and with the thumbnail answering 404 the button shows the name alone; a `brand` without `icon` draws no logo); `methodPageKeepsOneOrderOfSecondaryActions` (render of a legacy password server offering everything, its `/login` listing `m.login.password` and `m.login.sso` with two providers: the account field, the password field with Forgot Password? right-aligned under it, the "or" divider, the two provider buttons, Create Account…, then Other Sign-In Options holding Use a Sign-In Code… and Continue as Guest… in that order, and Back and Continue in the bottom bar; with each option taken away in turn the others keep their order; with only one of the two uncommon ways in, that one renders as a link button in the pull-down's place and no pull-down is drawn; with neither, nothing is drawn there; without `m.login.sso` there is no divider and no provider button, and without `m.login.password` there is no divider and the bottom bar holds Back alone; a server with both APIs (the fault proxy serving `/auth_metadata` beside a `/login` that lists `m.login.password` with no `oauth_aware_preferred`) shows the account and password fields, Forgot Password? once the reset probe, which the proxy records, answers with an email stage, the "or" divider, "Continue with example.org", and Back and Continue in the bottom bar, and Continue signs in through `/login`; Tab with Keyboard Navigation on visits the controls in the order of 3.22 and the pull-down reads "Other Sign-In Options" with the pop-up button role; red for a pull-down holding one item, a divider anywhere but between the password fields and the first browser button, password fields and a browser button with no divider between them, password fields hidden only because `/auth_metadata` answered, a bottom-bar Continue on a page without the password method, or any other button or link on the page); `passwordPageAcceptsEmailAndPhone` (render of the "Matrix ID, Email or Phone Number" field, with and without the region pop-up; through the production window an email address sends `m.id.thirdparty`, a national number `m.id.phone` with the Mac's region as `country` and, after the pop-up is set to France, with `country` "FR", "+44 7700 900123" on a Mac set to the United States `m.id.phone` with `country` "US" and the number as typed, and a Matrix ID `m.id.user`; the pop-up appears only while the text reads as a number; "12345" sends `m.id.phone`, and when refused shows the wrong-password sentence with "If 12345 is your user name, enter @12345:example.org instead.", while "@12345:example.org" sends `m.id.user`; a Matrix ID typed on step 1 gives no account field); `registrationNamesUnmetPasswordRequirements` (renders of the help line and each unmet part; a weak password sends no `/register`; a proxy-scripted `M_WEAK_PASSWORD` shows the server sentence; the guest upgrade's field behaves the same); `termsStageHasACheckboxPerPolicyAndContinueWaitsForAll` (proxy-scripted 401 with two policies: Continue disabled with one box ticked and enabled with both, one `m.login.terms` submission, the link opens the preferred-language URL, and for a user preferring `en-GB` a policy offering `en_US` and `fr` opens `en_US`; an empty `policies` map submits `m.login.terms` once with no page; a flow without the stage shows no terms page); `invalidTermsStopsRegistrationWithItsSentence` (a missing `policies` key, a policy without `version`, a policy with no translation, a policy whose only translation has a `javascript:` URL, a policy with one valid `en` translation and one `fr` translation with a `javascript:` URL, a policy with one valid translation and one without `name`, and a second policy that is invalid beside a valid first: each shows the sentence with Back only and sends no further `/register`, red if any row renders; a policy whose translation carries an extra unknown key still shows its page); `msisdnStagePagesRender` (number page, code page, the page without `submit_url`, wrong code, number in use, number not accepted, offline) and `phoneStageRegistersWithTheTextedCode` (proxy-scripted `[m.login.msisdn]` flow: `requestToken` carries the region's country, the code goes to `submit_url`, the stage is submitted with `threepid_creds`; a flow list without the stage never shows the pages); `uiaBrowserStepOpensThePageAndFinishesOnDone` (production composition: the opener records the `m.oauth` URL on cross-signing reset and the fallback URL for an SSO stage on device sign-out, Done sends `auth` with the session only, a stage still listed returns the first state with "example.org hasn't confirmed yet."; renders of both states and of the first state's sentence for `m.oauth`, SSO re-authentication, `m.login.recaptcha` and an unknown type, each as a sign-in window page, with Back in the bottom bar and no Cancel, and as the UIA sheet, with Cancel); `forgotPasswordFollowsTheResetProbe` (the fault proxy answers W5.3's probe, which the check asserts is a `POST /account/password` sent only after the proxy has answered `GET /login` and `/auth_metadata`, with no `Authorization` header, a body with no `auth` and a string `new_password` that differs between two probes, red for `{}`: flows `[[m.login.email.identity]]` draw Forgot Password? and a page labelled "Email Address" whose number shows "Enter an email address." and sends nothing; `[[m.login.msisdn]]` draws a "Phone Number" page with the region pop-up; both stages draw "Email or Phone Number"; flows holding only `m.login.password`, a 401 with no flows (`M_MISSING_TOKEN`), a 403, and a 400 `M_BAD_JSON` each draw no link, the 400 also logging a fault, and the proxy records no `requestToken` and no further `/account/password`; on such a page a refused password adds "To reset your password, contact example.org's administrator." in Forgot Password?'s place, absent before the refusal and while the probe waits; a 503 then 401 draws the link disabled with "Checking with example.org…", then enabled; red when the link shows without a 401 naming a 3PID stage), `forgotPasswordResetsThroughTheSignInWindow` (tuwunel answers an unauthenticated `POST /account/password` without email auth with `M_MISSING_TOKEN` and no flows, so the fault proxy answers the probe and step 3's first request with a 401 holding flows `[[m.login.email.identity]]` and a session; `requestToken` and the stage submission go through to tuwunel, the harness completes the emailed validation, and tuwunel applies the reset; the new password then signs in on tuwunel and "Sign out of your other devices" sends `logout_devices: true`; Sign In returns to the password page for the Matrix ID step 1 held, with no account field, and, when step 1 held a server address, to the page whose account field holds the reset's email address), `forgotPasswordByPhoneAsksForTheCode` (the region pop-up set to Germany sends `country` "DE" to `/account/password/msisdn/requestToken`) and `forgotPasswordIsAbsentWithoutAPasswordPage` (a server whose `/login` lists no `m.login.password`, OAuth or SSO only, and an `oauth_aware_preferred` server send no reset probe; a server with both APIs whose `/login` lists `m.login.password` without the flag is probed, red if `/auth_metadata` alone stops the probe); `everySignInStateRenders` gains `.wellKnownUnavailable` for each FAIL_PROMPT cause (a status other than 200 or 404, an empty or unreadable body, `m.homeserver` missing or without `base_url`, `m.identity_server` without `base_url`), `.identityServerInvalid`, `.identityServerUnreachable`, the user limit with and without `can_upgrade` and its registration sentence, invalid terms, both probe lines and the single line when both wait, the reset contact line, and every reset page and state (the reset page for each medium set, "Check Your Email" with the address in full and no promise that an account exists, `M_THREEPID_DENIED` for each medium, `M_THREEPID_MEDIUM_NOT_SUPPORTED`, the fallback "doesn't offer password reset" page); `userLimitAtSignInOffersLearnMore` (proxy-scripted `M_USER_LIMIT_EXCEEDED` on `/login`: Learn More opens `info_uri`, the upgrade sentence only with `can_upgrade: true`, no link for a URI that is not `https` or `http`); `signInCodeSheetFollowsTheCapabilityAndSignsInAnotherDeviceOnce` (production window against tuwunel: with `m.get_login_token` enabled, Get Sign-In Code… asks for the password, the code renders, a second window's Use a Sign-In Code… signs in as the same user and the same code is refused the second time; under `spec-minimum`, which strips the capability and `get_login_token`, there is no button and no link; with the capability rewritten to `enabled: false`, and for a guest, no button; for an account whose stored `CredentialAPI` is `.oauth`, with the capability rewritten to `enabled: true`, no button and no `/login/get_token` request, since the endpoint's UIA does not work with the OAuth 2.0 API; with the fault proxy adding `/auth_metadata` to tuwunel (a server with both APIs), an account signed in there with its password keeps the button and its code renders, red if `/auth_metadata` alone hides it; renders of both pages, the sheet, its expired state and its rate-limited state; a proxy-scripted `M_LIMIT_EXCEEDED` with `retry_after_ms: 30000` on Get New Code shows "Try again in 30 seconds." with Get New Code disabled, "Try again in 10 seconds." at 20 s, and no sentence with Get New Code enabled once the injected clock passes 30 s; `retry_after_ms: 300000` shows "Try again in 5 minutes." and an answer without it "Try again in a minute."; the accessibility recorder sees exactly two announcements over a code's life, at 30 s left and at expiry); `keyStorageLineAndRepairFollowTheVerdict` (renders of every EI 1.26 verdict's line and button; through the production window over the IdentityOperations scenario where another client created secret storage without `m.cross_signing.*`, the pane shows "Your recovery key doesn't hold all your keys yet.", Finish Setting Up… with the recovery key writes the secrets and the line becomes "Recovery is set up." (exact strings, periods included); the button's hint is the line and Reset Key Backup… has the link role; red when the pane shows set up while the verdict is not `consistent`; Reset Key Backup… appears for `backupKeyMismatchesBackupVersion` and `backupUntrusted` only and opens the destructive consent with the server's key count, red when it appears for another verdict or in the Key Backup row; `backupDisabledByPreference` renders "Recovery is set up." with no button; a guest shows no line); `keyBackupCheckboxFollowsThePreference` (`enabled` renders checked; a remotely written `disabled` renders unchecked with "Key backup was turned off on another device."; unset renders checked while Fabric backs up to a trusted version, and unchecked with "Message keys aren't backed up." with no version and with an untrusted one, red when an unset preference shows checked while nothing is backed up; a stored `enabled` with no version and with an untrusted one renders checked with "Message keys aren't backed up." and no warning or button in the row, red when the row adds one; a guest shows no row) and `uncheckingKeyBackupAsksThenDisables` (Cancel dispatches nothing, Turn Off dispatches exactly `.disableBackup`, checking dispatches `.enableBackup`); `requestWithoutSupportedMethodOffersOnlyIgnore` (W14.11's half: the wording and the action; the person's transcript card, its Ignore and its deadlines are W14.5's `unsupportedMethodRequestOffersIgnoreSendingMUser` and `verificationRequestCardEndsAtThePromptDeadline`, the footer line is this package's `ownDeviceRequestLineShowsInTheFooterUntilTheRequestEnds` and the notification W14.14's. Renders of the prompt content for another person's request and for an own device's request with methods `["m.unknown.v1"]`: the person's sentence with the name and no gendered pronoun, the own-device sentence with the device's name and "Your other device" for a device without one, and Ignore only, red if Verify… or Accept is offered. Over `OwnVerificationRequestPrompt` with the injected clock and nio as the user's second device: a request offering `m.sas.v1` gives "“Work iPhone” wants to verify." with Verify…, which opens the verification sheet at the accept step; one offering only `m.unknown.v1` gives the short no-method line with the full sentence as its help, and Ignore, which sends one `m.key.verification.cancel` with `code` `m.user` that nio reads back, with nothing sent before it; the prompt goes after 2 minutes for a request just sent and after 1 minute for one whose `timestamp` is 9 minutes old, and at once on nio's cancel and on a third own device's `m.key.verification.ready`, each time with nothing sent; with two open requests the newest is the one offered; red if the prompt outlives its deadline or anything is sent before Ignore); `ownDeviceRequestLineShowsInTheFooterUntilTheRequestEnds` (integration through the production window against tuwunel with the injected clock, nio signed in as the user's second device named "Work iPhone": a to-device request offering `m.sas.v1` puts one tier-2 line in that account's sidebar footer at once, with the `iphone` glyph and no triangle, "“Work iPhone” wants to verify." and Verify…, which opens the verification sheet on that account's main window at the accept step; a request offering only `m.unknown.v1` gives "“Work iPhone” wants to verify, but Fabric doesn't support its methods." with Ignore only and the full sentence as its help tag and VoiceOver help, and Ignore sends one `m.key.verification.cancel` with `code` `m.user` that nio reads back; a device with no display name reads "Your other device"; the line fades out, leaving no past-tense line, 2 minutes after receipt, and at once on nio's cancel and on a third own device's `m.key.verification.ready`; with two lines already in the footer it is listed under More…; red if the request reaches the window only as a notification, if the line outlives the request, or if a sheet opens before Verify…); `bothSasMethodsOfferAChoice` (a comparison with symbols and numbers shows the control and the numbers after switching, sending nothing; a comparison with one method shows no control); `everyVerificationEndExplainsWhy` (each terminal `VerificationResult` cause renders its sentence in both the person form ("Don't trust Alice's identity…") and the own-device form ("Don't trust “Work iPhone”…", and "your other device" for a device without a name), They Don't Match with the word of the selection, symbols or numbers; red when a person flow's sentence names a device or an own-device flow's names an identity; red when a locally detected mismatch reads as a user cancel; the sheet's own Cancel closes it with no failed step); `guestHasNoJumpToDateItem` (shared with W14.5's row, CR-W14-26: a guest on tuwunel, which advertises v1.6 or later, has no Jump to Date… with a conversation selected or with none, ⇧⌘T beeps, no `timestamp_to_event` request leaves and `guest_forbidden` stays zero); kept unchanged: `everySecurityActionReachesTypedTerminalUnderInjectedFailures` (UI part), `dismissingDeviceRevokedSheetDeletesNothing` (C59), `keychainUnavailableShowsWaitingStateWithoutSignIn` (C56); lint L14 and ES4; renders of [S14] sheets and rows, [S22], [S23] |
| W14.12 | Calls and media: FaceTime-style call windows, ring mirror, controls hiding, screen sharing during a call and the window of a call placed by sharing, hold and resume, voice to video upgrade, remote camera-off and screen-share states, the ring and answer of an incoming call placed by sharing (CR-W14-17; needs the call repairs of the audit's repair plan: A100 negotiate rules, A102 hold, A103 upgrade, A104 incoming `sdp_stream_metadata`, A105 the W12.1 `AccountCalls` screen-share entry point and stream labels, A121 sharing during a connected call), Quick Look for single items, stacks and the gallery tabs | `Sources/FabricUI/Calls/`, `Sources/FabricUI/Media/` | W14.3, W12.4, and the audit repairs A100, A102, A103, A104, A105 and A121 that its call surfaces call | sonnet | `callControlsHideAfterThreeSecondsExceptUnderVoiceOver`; `ringMirrorLayout`; `callsOnlyInTwoMemberConversations`; `callBackFollowsThePowerToInvite` (an ended window's Call Back absent while the room refuses the user `m.call.invite` or a third member has joined, back when a power change lowers the level; the type checked is the one on the wire, so in an encrypted room `m.room.encrypted`'s level decides both ways; in both encrypted rooms the menu items and [D26] are shown exactly when Call Back is; shown to a room version 12 creator absent from `users` with `events_default` 100; the menu items and [D26] are otherwise W14.3's `callItemsAreOfferedOnlyWhereACallCanBePlaced`, [C11]'s Call Back W14.5's and the notification's Call Back W14.14's); `ringMirrorAcceptFollowsThePowerToAnswer` (where the room refuses the user `m.call.answer`, read for the type on the wire, `m.room.encrypted` in an encrypted room: the mirror's Decline alone, [D26] without Join, the `video` item disabled or absent, and the `.answer` destination the ring notification's Answer opens sending nothing; where it allows it, each of the three sends one `m.call.answer`; a power change while ringing adds or removes Accept and Join; "Couldn't answer the call" when the server refuses an answer); `quickLookOrderFollowsStackAndTab`; kept unchanged: `callWindowControlsAreLabelledAndActionable`, `galleryShowsExactlyUnredactedFilesAndEvictsRedacted`; CR-W14-17's checks of [S25]: `controlsWaitForTheFactsBeforeTheAnswer`; `screenShareControlSharesThroughNegotiate`; `cancelledPickerDuringCallChangesNothing`; `sharingStateShowsCapsuleAndFilledControl`; `stopSharingRemovesTheScreenStream` (track and capture stop and `video_muted` is sent before the removing `m.call.negotiate`; a failed removal leaves the share stopped with no error); `localShareInVoiceCallOpensTheVideoWindowWithPreview`; `systemMenuBarItemStopsOrChangesTheShare` (stops at once, as the circle does); `refusedScreenCaptureShowsSystemSettingsAlert` (the user-declined error only, during a call and before a call placed by sharing; no screen-recording access preflighted or requested); `failedShareSaysCouldntShareYourScreen` (also while the controls are hidden, and the alert before a call placed by sharing); `callPlacedBySharingSendsOneStreamWithTheMicrophone` (the share circle enabled in the outgoing window); `stopSharingInACallPlacedBySharingMutesTheScreenTrack` (version 0 and version `"1"` peers, no `m.call.negotiate`; no self-view tile with no camera; a stop while ringing is sent again after the answer is selected); `incomingCallPlacedBySharingRingsAsAShare` ("Screen Sharing" with a `phone.fill` Accept, an answer with the microphone and no camera, the remote share window with no self-view tile); `callPlacedBySharingCameraCircleFollowsThePeer`; `holdMenuItemTogglesHoldAndStatusShowsOnHold` (`CallUserAction.setHold` through the production registry; the recording engine sends no audio, camera or screen frame while held, whether the offer is inactive or send only, and each track resumes at its earlier mute state); `holdPausesTheShareAndResumeContinuesIt`; `remoteHoldShowsHeldStateAndDisablesMediaControls` (over the camera-off state the avatar stays with the label below); `remoteScreenShareOfferIsNotReadAsHold`; `bothSidesHoldingShowsThePeersHold`; `failedHoldLeavesTheCallAsItWas` (the tracks send again at once); `failedResumeLeavesTheCallHeldAndSaysCouldntResume`; `cameraControlInVoiceCallUpgradesAndSwitchesLayout`; `refusedCameraAccessDuringUpgradeShowsAlertAndKeepsVoice`; `failedUpgradeKeepsTheAudioWindow`; `remoteVideoUpgradeSwitchesToVideoLayout`; `remoteVideoDowngradeReturnsToTheAudioWindow`; `cameraOffInVideoCallMutesWithoutRenegotiating`; `remoteCameraOffShowsAvatarNotBlackVideo`; `remoteScreenShareFillsWindowWithCameraTile`; `remoteScreenShareEndedRestoresCameraLayout`; `streamsWithoutMetadataUseOnlyTheFirst`; `unlistedOrUnknownPurposeStreamsAreNotDrawn`; `screenShareStreamAudioIsPlayed` (a Fabric call placed by sharing, replayed by the fake peer, is heard, also after `video_muted`); `callStateChangesAreAnnouncedOnce` (the failure texts included; a peer sharing with no camera is announced as sharing only); offered when supported `negotiatedControlsOfferedForEveryVersionButZero` (`"1"`, `1`, the string `"0"`, `"2"`, `"1.1"`, both directions); absent when unsupported `negotiatedControlsAbsentWhenEitherSideIsVersionZero` (a version 0 answer to Fabric's invite and a version 0 invite Fabric answers; never drawn disabled), `screenShareAbsentWhenPeerSendsNoStreamMetadata` (Hold Call and Turn On Camera still drawn), `negotiatedControlsAbsentWithoutPowerToNegotiate` (the user's or the peer's level below `m.call.negotiate`'s in an unencrypted room, below `m.room.encrypted`'s in an encrypted one whatever `m.call.negotiate`'s entry says; drawn for a room version 12 creator absent from `users`); `mutesHoldWhenTheRoomRefusesStreamMetadataChanges`; `callControlsIgnoreAdvertisedVersions` (`spec-minimum` proxy profile and a server advertising only v1.1); all through the production composition with a recording media engine, a fake peer, an injected picker result and injected failures and system sharing events, with no real picker and no permission prompt; W14.3 checks its menu items and the invite of a call placed by sharing (CR-W14-24); renders of [S25] (still image in place of video), including an outgoing call before the answer, a call placed by sharing before the answer, sharing in a video call with the camera tile, a share started from a voice call, held (by this side, by the peer, and over the camera-off state), upgraded, remote camera off, remote screen share, a failure text with the controls hidden, the ring mirror and window of an incoming call placed by sharing and the ring mirror with Decline alone, and [S26] |
| W14.13 | Status and alerts: the three health tiers, footer lines, tier-3 cards, migration line, quit sheet, export logs, destructive consents, store-unavailable state, and (CR-W14-25) the consents, progress and outcomes of Sign Out of All Devices and Deactivate Account (W14.9 draws the buttons, CR-W14-27), with the consent presenter registered in W14.9's `AccountDepartureSlot`, the server-notice and resource-limit cards, the locked account's sidebar and pane views (the shell switches to them) and the suspended card, and the Contact Server Support sheet with its Help menu responder and support fact, the offer and sheet also registered in W14.9's `RestrictionSupportSlot` for 3.24.8's restriction alerts | `Sources/FabricUI/Forms/Banners/`, `Sources/FabricUI/Forms/Support/`, `Sources/FabricPresentation/Settings/HealthBanner.swift`, `Sources/FabricAppRole/Window/MigrationProgress.swift`, `Sources/FabricAppRole/Window/ExportLogsSheet.swift`, `Sources/FabricUI/Forms/Departure/` (new), `Sources/FabricUI/Forms/ServerSupport/` (new) | W14.3, W14.8, W14.9, and the audit repairs of W0.4 (`accountRestricted` parks), W3.4 (active server notices), W6.1 (the resource limit's contact), W11.4 (departure composition, with its progress and user cancel) and W12.1 (restriction reports, the stored lock and their clearing) | sonnet | `everyBannerFactMapsToItsTier` (MAP §20 table; a locked account maps to the window state and draws no card); `atMostOneTierThreeCardPerAccount`; `footerShowsTwoLinesThenMore`; the W11.4 banner tests per `DeliveryProblem`, updated to tiers; kept unchanged: `damagedUiDatabaseKeepsBackgroundDeliveryOffAndDrafts` (R1-IC-15); `alertButtonsFollowTheHIGOrder` for the quit sheet and consents; renders of [S20], [S30], [S31] store state; `departureConsentNeverOpensOnAnOAuthServer` (production Settings window over the fault proxy: an account that signed in through legacy `/login` on a server whose `/auth_metadata` answers with an account page, and an account whose server starts answering `/auth_metadata` after sign-in, read again at the next launch: Sign Out of All Devices… is absent on every tab whatever `account_management_actions_supported` lists, `org.matrix.devices_list` included; Deactivate Account… is a link with `arrow.up.forward.app` on Account Information only, which opens the account page in a recording workspace opener with `action=org.matrix.account_deactivate` when that action is listed, Manage Account… then carrying the one sentence "Change your password, email and phone on example.org's website.", and is absent when it is not, Manage Account… then carrying the one sentence "Change your password, email and phone, or deactivate your account, on example.org's website."; no second help sentence is drawn in either case; no consent sheet opens; the consent presenter, asked through the production composition for either consent for such an account, builds none and logs a fault; and no `/account/deactivate` or `/logout/all` request leaves; the offered side: the same account on a server whose `/auth_metadata` answers 404 gets both native buttons, and each opens its consent through the presenter W14.13 registers in `AccountDepartureSlot`); `eraseCheckboxFollowsTheAdvertisedVersion` (on tuwunel's own `/versions` the deactivate consent has the erase checkbox off and ticking it sends `erase: true`; with `/versions` rewritten to advertise only up to v1.9 there is no checkbox and the request carries no `erase`); `departureConsentsNameWhatIsLost` (production Settings window, each consent opened by pressing W14.9's real button, which reaches the presenter W14.13 registers in `AccountDepartureSlot`: each consent's title, text and keys-at-risk line; Cancel sends nothing and the account stays `active`; a departure started while another account operation heads `.serial(.accountSecurity)` (the fault proxy holding that operation's answer) shows Cancel, and Cancel removes its intent and closes the sheet, and after the earlier operation finishes no `/account/deactivate` or `/logout/all` request leaves, even across a relaunch; while the departure's own request is in flight (the fault proxy holding its answer) no Cancel is drawn; a departure whose run the harness ends while its intent is still queued behind the held operation shows the held sentence with Cancel Request and OK, and Cancel Request removes the intent, closes the sheet and leaves no `/account/deactivate` or `/logout/all` request after the earlier operation finishes or across a relaunch, while OK instead leaves the request to go out once the lane frees; Deactivate is followed by tuwunel's password stage in the same sheet, and the stage's Cancel removes the intent: the departure answers `stayed(.ended(.cancelled))`, the sheet closes with no `mayHaveLeft` sentence, the account stays `active`, no `/account/deactivate` request leaves afterwards, also across a relaunch, and a password change started next runs at once because nothing parked holds `.serial(.accountSecurity)`; a wrong password brings the stage back with its Cancel, which removes the intent the same way; a departure whose run the harness ends at the password stage removes the parked intent and shows "Fabric stopped waiting for your answer, so @you:example.org wasn't deactivated." with OK only, and no `/account/deactivate` request leaves afterwards; every row of the 3.30 outcome table renders its sentence for each action, including the `no-support` unbind line, `stayed(.storeUnreadable)`, `stayed(.notOwned)` and `refused(.consentForAnotherSubject)`; `stayed(.ended(.failed))` has OK and no Try Again; the sheet closes without a sentence only for Sign Out of All Devices' `journalEntered`, the user's Cancel and a never-written intent; after OK on Deactivate's `journalEntered` and on either action's `journalEnteredUnconfirmed`, the account leaves the list as after Sign Out…); `lockedAccountHidesConversationsUntilUnlocked` (the fault proxy answers every client-server request but the two logout requests with `401 M_USER_LOCKED` and `soft_logout: true`, and serves `/.well-known/matrix/support` untouched: the window shows the locked sidebar and pane with no row, no composer and no Sign In Again, and the store and keys are untouched; with a support document listing a contact the pane has Contact Server Support… and the sheet's Message is disabled with "Your account is locked.", and with the document answering 404, or its read failing, the pane has no button; the Filter menu's scopes and filters, their View menu items and Edit > Find's items are disabled, ⌘F does nothing, and the accounts section switches to another account; after a relaunch with the proxy still refusing, the first rendered frame already shows the locked views and no row, preview or composer; when the proxy stops refusing, the next rate-limited `/sync` succeeds and the list returns without a relaunch, and the relaunch after that starts with the list); `suspendedAccountShowsTheCardAndDisablesNothing` (the proxy answers sends with `403 M_USER_SUSPENDED`: the tier-3 card shows with the server's reason, the composer field stays in every conversation and Join in a preview stays enabled; dismissing the card hides it until relaunch; with the proxy refusing only joins, a refused join raises the card too; with a tier-3 health problem active, the suspension is the tier-2 line "Your account is suspended" with Contact Server Support…; when the proxy stops refusing, the parked send's rate-limited retry succeeds and the card fades without a relaunch, while a successful `/sync` alone leaves it up); `activeServerNoticeShowsTierThreeCard` (a seeded notices room tagged `m.server_notice` with a pinned `m.server_notice.usage_limit_reached` notice for `monthly_active_user`: the card reads the monthly-users sentence with the triangle and no close button, Show Notice has no key equivalent and opens the conversation at the event, and Details > Pinned Messages of that room neither lists the notice nor counts it while a pinned ordinary message there is listed; a pinned announcement of another type draws the information symbol and is dismissed until another notice is pinned; a pinned `m.server_notice` in an untagged room draws no card; with a tier-3 health problem active the notice is a tier-2 line); `unpinnedNoticeClearsTheCard`; `adminContactOpensOnlySafeSchemes` (server-notice and resource-limit cards: a `mailto:` and an `https:` contact reach the recording workspace opener; `http:`, `javascript:` and plain text draw no button, and the resource-limit card shows the value as text; under `spec-minimum` a notice of another type without `admin_contact` has only Show Notice); `resourceLimitCardNamesTheLimitAndContact` (the proxy answers a send with `403 M_RESOURCE_LIMIT_EXCEEDED` and an `admin_contact`: `resourceLimited` maps to tier 3, the card's body names no request kind, it quotes the server's `error` and Contact Administrator… opens the contact; the card is dismissible and stays away until the next refusal, and it fades after a later state-changing request succeeds; with the proxy refusing `/sync` instead the card has no close button and fades when the sync engine's retry succeeds; with a pinned `m.server_notice.usage_limit_reached` notice active too, one notice card shows, with the error's contact when the notice has none, no resource-limit card or line is drawn, and unpinning the notice brings the resource-limit card back); `contactServerSupportListsContactsAndPage` (the fault proxy serving a support document with an admin and a security contact and a support page: one section per role, Message opens or starts the direct conversation in the window's account, the email link and Open Support Page reach the recording opener; a guest account shows no Message button; a suspended account's Message stays enabled and the form starts with the suspended line "… You can still send email."; offline after a read, the earlier contacts show under the sheet's offline line); `contactServerSupportFollowsTheDocument` (offered: the Help item shows when the window's account's document answers 200; absent: it is hidden on tuwunel's own 404 and for a document that lists nothing usable; while the read has not finished the item shows and the opened sheet draws skeleton rows after 150 ms; when the read fails the item still shows, the sheet has the [S21] wording "example.org isn't responding." with Try Again, and the suspended card, the locked pane and the restriction alert draw no Contact Server Support…; with two accounts the item follows the window's account when the Filter menu switches it, and the sheet has no account pop-up; with the main window showing account A and Settings showing B, a refused Settings operation of B opens 3.24.8's alert, whose Contact Server Support…, drawn from the offer W14.13 registers in `RestrictionSupportSlot`, opens the registered sheet with B's server's contacts on the Settings window, and Message there starts the conversation from B; with B's document answering 404 the alert has OK alone); renders of both departure consents and every outcome row (the held rows with Cancel Request), the support sheet in each state, the server-notice (both kinds), resource-limit and suspended cards, and the locked sidebar and pane |
| W14.14 | Notifications and Dock: communication notifications behind the Q2 check, actions per the HIG (with the `verificationRequestUnsupported` category, Ignore only, for a verification request offering no method Fabric supports, 3.27, PN 1.7.10, CR-W14-23), Dock badge and menu | `Sources/FabricPlatform/Notifications/`, `Sources/FabricAppRole/Dock/` (new), `Sources/FabricAppRole/AppDelegate.swift` | W14.1, W14.4 (the Mentions list, its empty state and its Messages scope); two audit repairs of FabricNotify that must be scheduled rows before this one (CR-W14-16; the finished W7.2 does not satisfy them): audit item A54 (the `otherUsersDevice` warning in `NotificationText.message`), extended with owner decision 16 answer 5's `notCrossSigned` sentence and withheld preview, and a new audit item for the stored, bounded history of highlight and notify decisions (owner decision 16, answer 17); and the no-method reader and `AlertContent.verificationRequest`'s `supportedMethod` added to audit items A45 and A47 (PN 1.7.10), which the new category is built over; all three are requested in DESIGN.md 4.4 | opus | `communicationNotificationsWorkInTheSignedBundle` (opt-in `platform` suite; its result is recorded as a fact and picks the branch); `communicationIntentCarriesSenderAvatarAndConversation` (recording presenter: at `full` the intent carries the sender's `INPerson` with avatar, `speakableGroupName` in groups and the room ID; at `senderOnly` its `content` holds no preview; at `hidden` no intent is donated for any message and the notification shows no sender name, avatar, conversation name or `conversationIdentifier`); `notificationActionsFollowTheHIGTable` (with the new category's row); `requestWithoutSupportedMethodNotifiesWithIgnoreOnly` (recording presenter: the alert of a request whose `methods` are `["m.unknown.v1"]` posts `verificationRequestUnsupported` with Ignore only and the sentence of [S14], or "Verification request" when previews are hidden; Ignore submits `cancelVerification` with `m.user`, and nothing is cancelled before it; the alert is withdrawn with nothing sent when [S14]'s card goes, 2 minutes after receipt with the injected clock and at once on another own device's `m.key.verification.ready`; a request offering `m.sas.v1` still posts `verificationRequest` with Verify and Ignore; red if Verify is offered for the first); `dockMenuOrdersMentionsShowAllThenNewMessage` (production composition: with no message blocked or failed, the items are exactly the "Mentions" section header, up to five conversations with highlights newest first (six such conversations show five), "Show All Mentions", a separator and New Message, in that order; with a message Not Delivered the menu begins with the "Not Delivered" section header, its conversations and a separator, followed by exactly those items; red when "Show All Mentions" sits below the separator, New Message comes before it, or the "Not Delivered" section sits anywhere but first, lacks its separator or is drawn with no message blocked or failed; a conversation whose only records notify without highlighting is not listed; with two accounts each conversation item has its account's display name as subtitle and "Show All Mentions" is a submenu of both accounts in the Filter menu's order, without a checkmark); `bridgedMessageNotificationShowsTheWarning` (recording presenter: the [S27] content table's `otherUsersDevice` rows at `full`, `senderOnly` and `hidden` on both Q2 branches, with one account and with several; at `hidden` on the Q2 branch no `INSendMessageIntent` is donated and the notification reads "Fabric", no subtitle, "New activity", with no sender name, avatar or conversation name, red if the intent or any of them appears; the body's first line is "Unconfirmed sender, via" and the session owner's name; fails when the line is missing, joined to the title or subtitle, or below the preview, when it exceeds 46 visible characters in the base language (grapheme clusters counted without the FSI and PDI marks), when the account subtitle is dropped, or when the intent's `INPerson` is the session owner; session owners: "Telegram Bridge" shows by name; a bot whose display name equals Alice's, one whose name is Alice's followed by padding, one named "Аlice" with a Cyrillic first letter, one whose name is "Al" and "ice" joined by a zero-width space, one whose name is 60 characters long and one whose name is ambiguous in the room each show the bot's user ID and never "Alice"; a 30-character user ID keeps its server name whole with "…" in the localpart; a pending name shows the user ID); `unverifiedDeviceNotificationWithholdsTheText` (recording presenter: the `notCrossSigned` rows at `full` and `senderOnly` on both Q2 branches, for a text, an emote, a file, a poll and an image message: the sentence, and no preview of any kind (text, emote, file name, poll question, media kind) in the body, the intent's `content` or the presented row); `otherAuthenticityValuesKeepThePreview` (recording presenter: messages marked `unauthenticatedSource`, `deletedDevice`, `identitylessDevice`, `senderIdentityChanged`, `crossSignedUnverifiedUser`, `sharedByInviter` and `verified`, each as a text, a file and a poll message at `full` and `senderOnly` on both Q2 branches, keep PN 1.7.10's body exactly, with no warning line and no sentence; fails when any of them, `identitylessDevice` included, withholds the preview or gains either line); `lateDecryptedMessageTakesItsAuthenticityRow` (on both Q2 branches, placeholders decrypted later as `otherUsersDevice` and as `notCrossSigned` are each updated silently: the first with the warning line above the preview, the second, as a text, a file and a poll message, with the sentence and no preview of any kind in the body, the intent's `content` or the presented row); `notificationKeepsItsAuthenticityRowWhenTrustChanges` (a posted `notCrossSigned` notification whose device its owner cross-signs afterwards gets no update and never gains its content; a posted `otherUsersDevice` one keeps its warning line); `authenticityLinesShowOnEveryServer` (production composition over tuwunel with nio peers: a cross-signed bot device creates the session another user sends with, and a user whose published identity has not signed their second nio device sends from that device; with the default proxy profile, with `FABRIC_PROXY_PROFILE=spec-minimum` and with `/versions` advertising only v1.2 (the oldest a guest account signs in on), for a member and a guest account, the bridged message is posted with "Unconfirmed sender, via" and the bot's name above its text, the other with "Alice sent a message from an unverified device" and no message text in the posted body, the intent's `content` or the `notify_presented` payload; an ordinary message in the same room has no line); `dockShowAllMentionsOpensTheMentionsList` (production composition, reaching W14.4's Mentions route through the Dock: the "Mentions" section header, up to five conversations, then an enabled "Show All Mentions"; with the main window scoped to a space with Unread on, choosing it brings the window forward on the Messages scope with Mentions chosen and Unread, People and Tags off, listing newest first the account's highlight records (a pill mention, an @room and a keyword match), one in a conversation outside that space included, and not a message in a room whose rule notifies for every message; two accounts, the window showing Work and the only highlight in Personal's Book Club: the section lists Book Club with the subtitle Personal, Show All Mentions › Personal switches the window to Personal and lists that mention, and Show All Mentions › Work opens Work's "No Mentions"; red if an entry opens the list on any account but the one it names, or if choosing Book Club leaves the window on Work; with the window closed it opens the window; it is present and enabled with no mentions (the list's empty state), offline, for a guest account and with `FABRIC_PROXY_PROFILE=spec-minimum`; an account's entry is disabled while that account's store cannot be read and enabled once it opens; a locked account: the fault proxy answers every request of one account but logout with `401 M_USER_LOCKED` and `soft_logout: true`, and, with that account alone and again with a second account, no conversation name of the locked account appears in either section, its "Show All Mentions" entry (the item with one account, its submenu item with two) is present and disabled, the other account's conversations and entry stay enabled, and New Message is disabled while the window shows the locked account and enabled when it shows the other; after a relaunch with the stored lock the first menu built already hides those names and disables the entry; when the proxy stops refusing and a rate-limited `/sync` succeeds the conversations return and the entry and New Message are enabled; red if a locked account's conversation name appears or its entry or New Message is enabled while the lock holds; the section is absent with no account signed in); `dockMenuListsConversationsWithUndeliveredMessages` (production composition over tuwunel: the fault proxy answers `PUT /send` with 502 until the give-up in Book Club, then a too-large file is blocked in Garden: the "Not Delivered" section lists Garden then Book Club, newest failure first, each with its account as subtitle when two accounts are signed in; choosing Book Club activates Fabric, switches the window to its account and opens it at its oldest Not Delivered message with the red icon showing; a message still "Sending…", one waiting for the network and a suspended account's "Waiting · Account Suspended" message never list their conversation; six conversations with failures show five; Try Again in Book Club with the proxy healed and Delete Message in Garden each remove that conversation, and the section and its separator go when none is left; the failures of a locked account, and of an account whose store cannot be read, are not listed; red if a waiting message lists its conversation, a failed or blocked one is missing, or an item offers Try Again); the PN suites that use the presenter pass unchanged |
| W14.15 | Integration and final review: the full render matrix, the critic loop, cross-surface fixes, the accessibility and contrast sweep, menu reachability, owner checkpoint 2 | while it runs, any file under `Sources/FabricUI/`, `Sources/FabricAppRole/` and `docs/design/` that a finding names (it is alone in its wave), including the checkpoint 2 entry of `docs/design/approvals.md` | W14.1 to W14.14 | opus | every surface of the matrix passes the rubric with no blocker and no major; every audit of 5.5 clean on the whole matrix; `everyMenuItemIsReachableAndEnabled` (an item hidden by its gating fact is checked hidden instead, such as Contact Server Support… on tuwunel, whose support document answers 404, CR-W14-25; it reaches Conversation > Jump to Date… on tuwunel through the production window, CR-W14-26); `everySurfaceOffersOnlyWhatTheServerAndRoomSupport` (owner decision 15, DESIGN 3.0, CR-W14-15: the reachability pass over every surface, meaning the menu bar, toolbar, context menus, Details, every Settings pane, sheets and forms, runs over the design corpus three times: with the `spec-minimum` proxy profile; with an older advertised version, the fault proxy answering `GET /versions` with v1.1 only and `GET /capabilities` without the entries later versions added; and with a full server. The corpus holds rooms of versions 1, 7, 8, 10 and 12 and a member without power beside an admin. Under the first two runs no menu item, button, row, field or option is shown whose gating fact the server or room does not meet (knocking, restricted joins, co-creators, policy servers, profile fields and the time zone, password change, login tokens, the room versions offered, OAuth-only and legacy-only sign-in paths among them); under the full server each is shown, and enabled outside a temporary state. It fails on an action shown with no gating fact recorded, on a control disabled for a reason that is not temporary, and on received content hidden because of a gating fact); `accessibilityAuditPassesOnEverySurface`; the optional XCUI `swiftUIFormsPassAccessibilityAudit` (ES-S7) run once and its result recorded; ES-B1 to ES-B6, ES-B8, ES-B11, ES-B13, ES-B14 and ES-B20 run once in the bench suite as a smoke check (the gate is W13.2); checkpoint 2 approval recorded in `docs/design/approvals.md` |

W14.6 and W14.5 share the timeline: W14.5 owns the row and layout code and
exposes decoration slots on bubble rows (a top slot for tapback clusters, a
leading slot for connectors and quotes, a replaceable body for edit in place,
a stack item kind); the top and leading slots exist on every row kind that can
be a reply or carry reactions (text, media, sticker, file, audio, location and
poll rows), since any event can be a rich reply (CR-W14-20); W14.6 fills those
slots from `Timeline/Interactions/` without editing W14.5's files. W14.6 also
uses W14.7's composer controller for the overlay and the edit field, so it
starts when both are done.

W14.9 and W14.11 share the Settings panes the same way (CR-W14-23): W14.9
owns the panes and builds the slots of 3.24, and W14.11 fills them from
`Forms/Security/` without editing W14.9's files. W14.11's checks drive those
rows through the production window, so it starts when W14.9 is done.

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
| 11 | Account data: `m.recent_emoji` with five entries; `m.image_pack.rooms` naming Design Review's "Team Stickers" pack (`m.room.image_pack`, state key `team`, eight stickers, beside the room pack of row 4) | nio sets the pack; harness writes the account data through Fabric's account-data writes | palette recents row, sticker picker tabs, a pack used in all conversations |
| 12 | Old Project upgraded (tombstone) | nio `raw_request` to the upgrade endpoint | tombstone line and bar |
| 13 | Announcements: read-only by power levels (`events_default` 100) | nio | "Only admins can send messages" |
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
  applies. The composer accessory does the same to the transcript: with its
  soft edge and `automaticallyAppliesContentInsets = false` (C13) the whole
  transcript renders blank (P2, 4.2), so renders give the composer accessory
  the hard edge too and hide its decoration views the same way.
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
| [S15] invites, previews | W14.4, W14.5, W14.7, W14.3, W14.10 | A, C | intro and invite bar; the preview pane, its peek, and its bar equal to [C14]'s rows (W14.10); W14.3: room-link routing, the 3.15 link table row chosen and no request before the sheet's default button |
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
| [S29] menus | W14.3, W14.15 | none | menu test; gated items offered, absent and disabled per 3.29's table; reachability in W14.15 |
| [S30] alerts | W14.3, W14.10, W14.13 | A, C, R | HIG button order; W14.3: the Join and Ask to join sheets of 3.15 |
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
