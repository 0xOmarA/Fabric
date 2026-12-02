# Fabric surface map

Status: design direction. Nothing here changes app code on `develop`. This document lists every surface Fabric
shows to a user, gives each one its counterpart in Slack, and sets out the Matrix tuning. The binding visual
specification is `docs/design/DESIGN.md` revision 3; this map fixes structure, wording patterns and behaviour, and
DESIGN.md cites it as MAP §n. Section 0 explains what changed on 2026-10-28.

The screenshots of the UI before wave 14 (`.build/screens/*.png`, git-ignored) show a plain two-column window: an
untitled sidebar of 52 pt rows with letter avatars and numeric counts, a flat timeline with bold sender names and
right-aligned times, a borderless composer line, a System Settings-style sidebar Settings window and a bare sign-in
form. Every surface below starts from that state.

Each surface section (3 to 32) contains:

- **Fabric today**: what the code and the ES document (`docs/architecture/40-edge-and-surface.md`) define, with
  the owning files.
- **Slack counterpart**: the Slack patterns DESIGN.md builds the surface from, with their references.
- **Design (revision 2)**: the behaviour and wording revision 2 set, read as section 0.1 says.
- **Matrix tuning**: what Matrix needs beyond the pattern.
- **Changes to ES/code**: where the design departs from what ES or the code prescribes. These are inputs for the
  implementation plan and do not change ES by themselves.

## 0. The Slack mapping (revision 3)

### 0.1 How to read this map

Revision 3 of DESIGN.md (2026-10-28) replaced the Messages look with a modern Slack (owner decision 19). This map
replaced its Messages mapping the same day: where revision 2 gave each surface its counterpart in Messages for macOS
27, it now gives Slack's. Section 0 is the Slack mapping as a whole, copied from the designer's map
(`.build/redesign/map/slack-map.md` and `.json`, git-ignored, cited in DESIGN.md as SMAP §n: SMAP §1 is 0.2 here, §2
is 0.3, §5 is 0.4, §6 is 0.5 and §7 is 0.6). Sections 3 to 32 keep revision 2's numbers, so DESIGN.md's [S n] and
MAP §n citations still land on the same surface. Each keeps what it says about Fabric: **Fabric today**, the
**Matrix tuning**, the **Changes to ES/code**, the additions of the change records, and the tables and wording that
DESIGN.md cites as binding (MAP §20 to §23 and §29 to §32 among them). Each gains a **Slack counterpart** block in
place of the Apple counterpart.

Rules:

- Slack guides look, feel, layout, density and interaction only. Every feature comes from the Matrix specification
  and Fabric's documents (owner decision 2). Nothing Slack-only is drawn (0.4). Fabric features without a Slack
  pattern get a Slack-style treatment (0.5).
- Public AppKit and SwiftUI API only; SF Symbols and SF Pro; no Slack assets, fonts or sounds.
- Owner decision 15 holds everywhere: unsupported actions are not drawn; disabled only for temporary states.
- Fictional data only in mockups and renders: Ava Chen, Ben Ortiz, #design-review, example.org.
- References look like `messages/008`: an area folder and an image number under `.build/design-refs/slack/`
  (git-ignored). Never copy an image into a tracked file, and never describe the real people in one.
- This is a map, not the spec. Look, metrics, colours and placement are DESIGN.md's; where this map and DESIGN.md
  differ, DESIGN.md wins. The map's sizes and colours below are its first readings, made before the approved
  direction and the corrected palette.
- The **Design** blocks of sections 3 to 32 are revision 2's. Their facts, strings and tables stand where DESIGN.md
  cites them; what they say about Messages' look and placement (bubbles, the title chip, the Filter menu as the
  home of spaces, the inspector column, the sidebar search, the reply overlay) is replaced by DESIGN.md revision 3
  and the Slack counterpart above them. Revision 2's sketches and its "Corrections from the owner's screenshots"
  are in git history (`git show b9393481:docs/design/surface-map.md`).

Counts: 123 surfaces, 913 states, 37 exclusions, 37 inventions, 19 open questions.

### 0.2 The shell

Slack's four-part window (top bar, tab rail, sidebar, content card, optional right side panel) built from macOS 27 parts: the theme colour is a content-layer backdrop under a transparent toolbar, the rail and the sidebar are one edge-to-edge sidebar column on the system material with a translucent theme wash, the conversation is an opaque card inset in the frame, and only floating controls are Liquid Glass (glass/design.md sections 2 to 5).

#### Toolbar (Slack's top bar)

- **Slack.** 38 to 40 pt full-width top bar: traffic lights, back/forward, history clock, centred search, help. Refs: `shell/003`, `shell/063`, `search/019`, `visual-language/012`, `glass/031`, `glass/053`.
- **Fabric.** Transparent unified toolbar over the theme backdrop. Leading: Show Sidebar toggle (shell/063 puts it right of the traffic lights), Back and Forward in one glass group. Centre: the search capsule (Fabric's sidebar search moves here), 'Search example.org' naming the account when several are signed in. Trailing: the in-call item (the toolbar's one prominent item, green) only while a call runs. No history clock and no help button: Fabric has neither feature; Help lives in the menu bar.
- **Glass.** System toolbar glass; plain monochrome symbols; one prominent item at most (glass/011).

#### Tab rail

**Activity redesign.** The shipped Fabric rail below is the migration baseline. The [new Activity interface](activity/interface.md) replaces its Mentions tile with the Activity bell. Mentions appears inside the feed.

- **Slack.** 70 pt rail: workspace tile, Home/DMs/Activity tabs (20 pt glyph over 11 pt label, selected on a 36 pt translucent tile), + Create, own avatar. Refs: `shell/009`, `shell/011`, `shell/013`, `shell/016`, `sidebar/002`, `sidebar/003`, `visual-language/043`.
- **Fabric.** Top: the account tile (Slack's workspace tile, see accounts in the concept map). Tabs: Home (the conversation list), DMs (Fabric's People filter as Slack's DMs tab) and Mentions (Fabric's Mentions list in Slack's Activity slot, 'at' glyph). Below a hairline: the account's top-level spaces as 36 pt rounded-square tiles with unread dots and mention counts, scrolling when they overflow (Slack's workspace switcher column folded into the rail). Bottom: '+' Create (36 pt circle) and the own avatar with its presence dot opening the profile menu.
- **Glass.** Part of the sidebar column (layer 2): tiles use fills and vibrancy, never glass (glass/design.md section 4).

#### Sidebar

- **Slack.** 240 to 260 pt resizable list: header (workspace name ⌄, filter, compose), sections with 28 pt rows, selected inset pill. Refs: `sidebar/005`, `sidebar/041`, `sidebar/042`, `sidebar/046`, `sidebar/052`, `sidebar/037`.
- **Fabric.** Home tab: header with the scope name (Home, or the space's name) and a chevron opening the space menu, a filter button (Unread, Tags) and a compose button (New Message). Sections: Invitations, Favourites, one section per user tag, Rooms, Direct Messages, Low Priority (collapsed), and in a space scope one section per subspace. The health footer sits at the bottom of the column. Resizable 96 to 420 pt with Slack's accent line on the edge.
- **Glass.** System sidebar material with the theme wash; rows, headers and selection are fills (glass/design.md 9).

#### Content card

- **Slack.** White (light) or #1A1D21 (dark) card with a rounded top-leading corner inset in the chrome; header title row + tab bar + hairline, message list, composer. Refs: `shell/003`, `shell/020`, `channel-header/001`, `channel-header/002`, `messages/004`, `messages/001`.
- **Fabric.** Opaque card in the system text background colour. Header: Slack's title row and tab bar. Message list in Slack's clean layout. Composer: one Liquid Glass shape. Typing line and the Return hint under the composer.
- **Glass.** Layer 1 (opaque). The header is a split-item accessory with the hard edge (tab row); the composer gets the soft or automatic edge.

#### Right side panel

- **Slack.** 270 to 500 pt resizable panel for a thread or a profile, header 48 pt with title, context and close. Refs: `threads/001`, `threads/002`, `threads/009`, `people/027`, `shell/020`.
- **Fabric.** One slot that holds a thread (Fabric's thread view) or a person's profile (Fabric's person Info and person page). Parallel work, so nothing dims. On a narrow window opening it collapses the sidebar, as Fabric's Details does today (shell/041).
- **Glass.** Content layer, same background as the conversation; its header matches the channel header's height.

#### Modal layer

- **Slack.** Centred modals over a 60 percent scrim: 22 pt bold title, close ×, grey body with white cards, bordered Cancel + green primary or red destructive. Refs: `channel-management/021`, `states/046`, `states/047`, `states/050`, `channel-management/035`.
- **Fabric.** Window-modal sheets and NSAlert sheets: the system draws the glass and the dim; Fabric draws Slack's content anatomy inside (title, body, preview card, cards with Edit links, button order). Stacked sheets follow Slack's second-scrim stacking (states/050).
- **Glass.** Layer 4, system glass; contents are forms (content layer).

#### Slack entry points that hold existing Fabric actions

These Slack menus and lists have no surface of their own in Fabric's inventory. Each holds only actions Fabric already has, listed here so nothing new slips in.

- **Account tile menu (rail top).** Slack: Workspace menu from the rail's workspace tile (`shell/018`, `shell/022`, `preferences/062`, `sidebar/025`). Holds: One 56 pt row per signed-in account (avatar, display name, grey user ID, checkmark, unread dot), Add Account… (Settings > Accounts +), Settings… . Replaces the Filter menu's accounts section.
- **Profile menu (rail bottom avatar).** Slack: Profile menu rising from the rail avatar (`shell/026`, `shell/028`, `shell/029`, `shell/030`, `preferences/001`, `sidebar/040`). Holds: Identity header (avatar, name, user ID, presence line), Status… (the status message from Settings > Accounts), 'Show when I'm online' with a checkmark (own presence), View Profile, Settings… (Cmd-,), Sign Out… (the Settings sign-out flow). No pause, away timer, status emoji or downloads.
- **Create menu (rail '+').** Slack: Create popover with 44 pt rows, 32 pt round tinted glyphs, bold title and grey subtitle (`shell/035`, `shell/036`, `sidebar/013`, `visual-language/036`). Holds: New Message (Cmd-N), New Group or Room… (Shift-Cmd-N), Create Space…, Browse Public Rooms… (Cmd-J). No canvas, list, workflow or huddle rows.
- **Sidebar header filter menu.** Slack: Home filter menu with checkmarked groups (`sidebar/027`, `sidebar/028`). Holds: Unread (Fabric's Unread filter, combinable), Tags › (only with user tags; shows only that tag's section). The button fills with the accent while a filter is on.
- **DMs tab list.** Slack: DMs tab: list column with header, Unreads switch, filter and compose; 36 pt avatar rows with previews (`people/001`, `people/002`, `people/003`, `sidebar/009`, `sidebar/011`, `sidebar/032`). Holds: Fabric's People filter (direct conversations) as standard-density rows; header 'Direct Messages', an Unreads switch (Fabric's Unread filter combined), compose (New Message). No internal or external filter.
- **Header bell menu.** Slack: Bell button menu with two-line notification levels (`channel-header/021`, `channel-header/022`, `activity/052`, `activity/054`). Holds: Only the levels Fabric offers for the room: Every message (Notify for Every Message in mentions-only rooms), Mentions and keywords (the account default), Hide alerts. Absent for guests. No temporary mute or advanced dialog.
- **Header kebab menu.** Slack: Channel kebab menu (details, notifications, star, copy, search, leave in red) (`channel-header/020`, `channel-header/017`, `sidebar/050`). Holds: Conversation Details…, Add to Favourites, Mark as Unread / Read, Move to Low Priority, Tags ›, Copy Link to Conversation, Search in Conversation, Jump to Date…, Leave Conversation… (red) or Forget / Remove from List… for held rooms. Each item gated as in Fabric's Conversation menu.
- **Profile card (popover).** Slack: Hover/click profile card with Message and Huddle buttons (`people/023`, `people/022`, `people/024`). Holds: Fabric's person data: photo, name, seal, user ID, presence line, status message, local time; Message and Call (where a call can be placed); View Profile opens the side panel.

### 0.3 How Matrix lands in Slack's model

#### 0.3.1 Accounts on several homeservers

Slack: Workspaces: the rail's workspace tile and its menu; optional switcher column; Cmd-number shortcuts.

An account is a Slack workspace: its own sign-in, its own everything, and the window shows one at a time. The rail's top tile is the current account, drawn like Slack's initials tile: a 36 pt rounded square (radius 9) with the server's first letter. Clicking it opens Slack's workspace menu: one 56 pt row per account (avatar, display name, user ID in grey where Slack shows the domain, checkmark on the current one, unread dot when it has unread), then Add Account… and Settings > Accounts. An unread dot on the tile marks unread on another account (Fabric's 'unread elsewhere'). Switching swaps rail, sidebar and content, as Slack does.

Refs: `shell/018`, `shell/022`, `sidebar/025`, `preferences/062`, `preferences/063`, `states/013`.

#### 0.3.2 Spaces, nested (top-level spaces, subspaces, space children)

Slack: Workspace switcher tiles for the top level; sidebar sections for the levels below; Browse channels for unjoined children.

Top-level spaces are tiles in the rail below the tabs (36 pt rounded squares, unread dot or count, hover name tooltip), the way Slack's switcher column lists workspaces. Choosing one scopes the Home list, like switching workspace. The sidebar header then reads the space's name with a chevron (Slack's workspace-name menu) and its topic as one grey line. Subspaces become collapsible sidebar sections (two levels; deeper ones flattened). Unjoined children show as Slack's dimmed '+ Add channels' row worded 'N more conversations to join', which opens the space browser. Home (no space) is the first rail tab.

Refs: `shell/020`, `shell/021`, `preferences/064`, `sidebar/033`, `shell/023`, `sidebar/046`, `sidebar/024`.

#### 0.3.3 Rooms: public, private (invite, knock, restricted), encrypted

Slack: Channels: # for public, padlock for private; channel header; channel details.

A room is a channel. Glyph by join rule: '#' when anyone can join (public, and restricted rooms for members of their space), a padlock when people must be invited or ask (invite, knock, knock_restricted). Encryption keeps its own vocabulary so the two never mix: Fabric draws encryption with shields, never padlocks (open question 1). Encryption stays silent when normal; an unencrypted room carries a small 'Not encrypted' badge in the header's badge slot (channel-header/012) and a line in the history intro.

Refs: `sidebar/005`, `sidebar/039`, `channel-header/001`, `channel-header/009`, `channel-management/021`.

#### 0.3.4 Federation: rooms hosted on other servers, people from other servers, bridged networks

Slack: Shared and external channels: double-diamond glyph, External connections section, org badges, the pale-yellow 'N external people' strip.

Federation is normal in Matrix, so rooms on other servers get no glyph and no section; marking them would be noise and is not a Fabric feature. Slack's external cues are reused only where Fabric already names a server: the server part of a user ID shown for duplicate names becomes Slack's grey suffix (sidebar/039 'guest' suffix style); the directory's server pop-up and network choice use Slack's outlined filter chips; bridged senders keep Fabric's red authenticity shield, drawn in the badge slot where Slack puts an org badge. Federation trouble stays inline secondary text, never Slack's yellow strip.

Refs: `sidebar/022`, `channel-management/049`, `channel-management/050`, `channel-management/054`, `channel-header/051`.

#### 0.3.5 Direct messages (m.direct) and group conversations of several people

Slack: DMs: rows with 20 pt avatars and presence; DMs tab with previews; group DMs with stacked avatars and comma-joined names.

One-to-one DMs are Slack DMs: avatar with presence dot in the row and header, the 72 pt intro block 'This conversation is just between Ava Chen and you', the call button in the header. A conversation of three or more people without a name is a group DM: Slack's square member-count glyph in compact rows, a two-avatar stack in standard rows and the header, and Fabric's 'Ava, Ben and 3 others' name. The DMs tab is Fabric's People filter drawn as Slack's DMs tab list.

Refs: `people/001`, `people/002`, `people/015`, `people/005`, `sidebar/077`, `channel-header/008`, `people/008`.

#### 0.3.6 Threads (m.thread)

Slack: Thread side panel; reply bar under the parent; Threads view.

Slack's model fits directly: the root shows Slack's reply bar (up to three 20 pt replier avatars, 'N replies' in bold link blue, 'Last reply today at 4:34 PM'); Reply in Thread opens the right side panel with the root, a 'N replies' divider and the replies, and a thread composer ('Reply…'). The open root is tinted pale yellow in the channel. Per-room thread lists become the header's Threads tab. Slack's 'Also send to #channel' checkbox and follow/unfollow toggles are not Fabric features and are not drawn.

Refs: `threads/001`, `threads/002`, `threads/009`, `threads/017`, `threads/021`, `threads/028`, `threads/043`.

#### 0.3.7 Inline rich replies (m.in_reply_to)

Slack: None. Nearest patterns: the 'replied to a thread:' context line, the shared-message card and the composer's attached banner.

Invention. A reply carries a 13 pt secondary context line above its body, '↩ Replying to Ava Chen', followed by a one-line quote with Slack's 4 pt grey quote bar (#DDDDDD) holding the original's first line, or a 40 pt thumbnail for media. When the original is the message right above, only the context line shows (Fabric's 'connector only'). Clicking the quote scrolls to the original and flashes it pale yellow (Slack's jump highlight). In the composer, 'Replying to Ava Chen ×' is a fill row inside the composer's glass, in Slack's attached-banner slot. Reply and Reply in Thread are separate buttons in the hover bar.

Refs: `threads/016`, `rich-content/036`, `rich-content/037`, `composer/036`, `rich-content/013`.

#### 0.3.8 Reactions (m.reaction)

Slack: Reaction pills under the message, add-reaction pill, who-reacted tooltip, one-click recent reactions in the hover bar, emoji picker popover.

Fabric's reaction clusters become Slack's pills: 24 pt capsules, 16 pt emoji and 12 to 13 pt semibold count, 4 pt gaps, wrapping. Own reaction: light #E7F8FE fill with a 1 pt link-blue outline; dark a solid blue fill with a white count (outline kept for Differentiate Without Color). The hover bar's three one-click slots are the three most recent emoji from m.recent_emoji. Tapback Details becomes Slack's who-reacted tooltip on hover and, on click, a popover listing everyone by emoji. Pills stay content-layer fills, never glass.

Refs: `message-actions/061`, `message-actions/062`, `message-actions/066`, `message-actions/002`, `message-actions/053`, `message-actions/056`.

#### 0.3.9 Edits (m.replace) and redactions

Slack: Inline edit (pale yellow row, mini composer, Cancel and green Save); '(edited)' grey label; tombstone 'This message was deleted.'.

Editing happens in place exactly as in Slack, with the field drawn in the composer's glass recipe. '(edited)' follows the last word in 12 pt grey; clicking it expands earlier versions as indented grey rows with 'Hide edits' (invention: Slack has no edit history). Fabric keeps a line for every redaction, so every removal uses Slack's tombstone: a 36 pt grey tile with a trash glyph in the avatar column and 15 pt secondary text ('You unsent a message', 'Ben Ortiz removed a message: "spam"'). Thread replies under a removed root stay.

Refs: `message-actions/033`, `message-actions/035`, `messages/049`, `messages/020`, `messages/065`, `message-actions/039`.

#### 0.3.10 Read receipts (m.read, private receipts, threaded receipts)

Slack: None. Nearest quiet patterns: the reply bar's small facepile and grey time, the '(edited)' label.

Invention, kept quiet. Only under the newest own message: a 12 pt secondary line aligned to the text column, 'Delivered', 'Read 9:41 AM' in a DM, or in a group a stack of up to three 16 pt rounded-square reader avatars and 'Read by Ava, Ben and 12 others', styled like Slack's reply bar but grey, never link blue. Clicking opens a readers popover (avatar, name, time). Nothing per message, nothing in the sidebar.

Refs: `threads/021`, `threads/017`, `message-actions/035`.

#### 0.3.11 Typing notifications (m.typing)

Slack: One italic 13 pt line under the composer's bottom-leading edge with animated dots; height reserved.

Fabric's typing row moves out of the transcript to Slack's line under the composer: 'Ava Chen is typing…', 'Ava Chen and Ben Ortiz are typing…', 'Several people are typing…'. Standard-density sidebar rows say 'typing…' in the preview; compact rows show a small three-dot glyph before the badge. Dots are still under Reduce Motion.

Refs: `composer/043`, `composer/045`, `composer/054`, `composer/055`.

#### 0.3.12 Encryption states (encrypted, unencrypted, waiting for keys, undecryptable, unverified device, bridged sender)

Slack: None. Slack idioms used: the header badge slot, the tombstone row, the ephemeral 'Only visible to you' band, tooltips.

Invention in Slack's idiom. Encrypted: silent (a line in the history intro only). Unencrypted: 'Not encrypted' badge after the room name and the composer placeholder 'Message #room (not encrypted)'. Waiting for keys and undecryptable messages keep the sender's name and avatar and replace the body with a tombstone-style secondary line ('Waiting for this message…', 'Unable to decrypt · This Mac isn't verified', with a 'Why?' link opening the fix popover). Unverified-device messages collapse to a secondary line with 'Show message'. Authenticity shields sit after the timestamp in the name row, where Slack puts its APP badge.

Refs: `channel-header/012`, `messages/065`, `messages/026`, `states/028`, `states/029`.

#### 0.3.13 Verification (people and own devices), identity changes, recovery

Slack: None. Slack idioms used: ephemeral band with outlined buttons, profile-card badge slot, confirmation modal, QR dialog, onboarding modal.

Invention. Requests and identity changes are local notices in Slack's 'Only visible to you' band (#F6F6F6 band, system tile with a shield glyph, 13 pt grey 'Only visible to you', bold sentence, small outlined buttons 'Ignore' / 'Verify Ava…'); once answered they become a one-line system row. The verified seal (checkmark.seal.fill, accent) sits in Slack's badge slot after names in the header, profile card, profile panel and member rows, never in message rows. The verification sheet uses Slack's modal anatomy with the seven emoji in 64 pt white tiles (the who-reacted tooltip's tile).

Refs: `messages/027`, `states/029`, `people/023`, `states/015`, `states/061`, `message-actions/036`.

#### 0.3.14 Invites

Slack: Directories > Invitations cards; the not-member join banner that replaces the composer; channel intro.

Pending invites form an 'Invitations' section at the top of the Home list (bold name, grey 'Sam Taylor invited you'). Selecting one opens the room intro and, for world-readable rooms, the dimmed peek; the composer is replaced by Slack's grey join card with Decline, Block Sam… (both outlined) and a green Join.

Refs: `people/066`, `channel-management/047`, `channel-management/048`, `messages/036`, `states/066`.

#### 0.3.15 Knocking (Ask to Join, requests, Asked to Join group)

Slack: None for private channels. Nearest: 'Awaiting admin approval' invitation card and the join card.

Invention on Slack's join card: 'Ask to Join' opens a request field inside the card ('Add a message (optional)') with Cancel and a green Send Request; pending shows 'Request sent' with a grey clock and Cancel Request; a declined request reads its caption with Ask Again. Moderators see an 'Asked to Join' group at the top of the Members tab: Slack member rows with the reason in grey and small outlined Decline and green Accept buttons.

Refs: `channel-management/051`, `channel-management/047`, `channel-management/025`.

#### 0.3.16 Room directory, room previews, joining by address, third-party networks

Slack: Channel browser page (search, outlined filter chips, rows with '✓ Joined', Join on hover); channel preview with join banner.

Browse Public Rooms becomes Slack's full content-pane browser: title, full-width search, outlined chips for the server ('on example.org ⌄') and network ('All networks ⌄'), one bordered list of 72 pt rows (avatar, bold name, '1,204 members · topic', green '✓ Joined'), View and Join shown on hover and on keyboard focus. Opening a room previews it Slack-style: readable history (dimmed when peeking), header and join card in place of the composer.

Refs: `channel-management/040`, `channel-management/041`, `channel-management/042`, `channel-management/045`, `channel-management/047`, `search/053`.

#### 0.3.17 Calls (1:1 voice and video, screen share, hold; no group calls)

Slack: Huddles: header split button, green active state, separate huddle window and mini window, toolbar of round controls, red Leave, ringing invite card, live and ended rows in the timeline.

Only one-to-one calls exist, so the huddle split button appears only in a DM where a call can be placed: the phone glyph starts a voice call, the chevron offers Video Call, Voice Call and Share My Screen…. In a call it turns Slack green with a white glyph. Fabric's video call window takes the huddle window's layout (stage, bottom toolbar of 44 pt controls, red End trailing) with clear glass controls over the video; the audio window takes the mini window's shape. Ringing uses the invite card's content in Fabric's glass ring panel. Timeline: Slack's mint 'live' row while a call is up, the grey ended row after.

Refs: `huddles/001`, `huddles/003`, `huddles/013`, `huddles/028`, `huddles/031`, `huddles/038`, `huddles/039`, `huddles/049`, `huddles/055`, `channel-header/015`.

#### 0.3.18 Presence and status message

Slack: Filled green dot for active, hollow ring for away, presence line in profile card and menu; custom status after the name.

Online: filled green dot cut out of the avatar's bottom-trailing corner with a 2 pt ring. Idle or away: hollow ring. Offline or unknown: no dot. The profile card and panel carry Fabric's presence line ('Online, last active 12 minutes ago'). The status message is plain text (Matrix has no status emoji): it follows the name in the DM header in grey and gets its own row in the profile card. Slack's emoji statuses, durations and suggestions are not drawn.

Refs: `people/039`, `people/041`, `people/042`, `people/022`, `people/023`, `shell/029`, `shell/030`.

#### 0.3.19 Favourites (m.favourite with order), Low Priority (m.lowpriority), user tags (u.*)

Slack: Starred section and star button; collapsed sections; custom sidebar sections with drag to move.

Favourites are Slack's Starred section (star glyph header), kept in m.favourite order; the header's star button toggles it; the first nine keep Fabric's Go to Pinned 1-9 keys. Each user tag is a custom section in the tags' order; dragging a row between sections moves its tag as Slack's drag moves a channel; the Tags › submenu keeps multi-tag rooms possible (such a room shows in each of its sections). Low Priority is the last section, collapsed by default, still showing unread rows like Slack's collapsed sections. New Tag… is Slack's create-section dialog without the emoji button.

Refs: `sidebar/021`, `channel-header/023`, `sidebar/046`, `sidebar/053`, `sidebar/054`, `sidebar/055`, `sidebar/015`, `sidebar/051`.

#### 0.3.20 Notification levels (push rules: room override, mentions and keywords, Hide Alerts)

Slack: Header bell button and its menu (All new posts / Just mentions / Mute and hide); muted rows dimmed with bell-slash.

The header's bell button shows the room's level (bell, or bell.slash when alerts are hidden) and opens Slack's two-line menu holding only the levels Fabric offers for that room: 'Every message' (Fabric's Notify for Every Message, in mentions-only rooms), 'Mentions and keywords' (the account default) and 'Hide alerts'. Hidden-alert rows are dimmed with a 12 pt bell.slash; unread in them shows a hollow dot.

Refs: `channel-header/021`, `channel-header/022`, `activity/052`, `activity/053`, `sidebar/041`, `channel-header/010`.

#### 0.3.21 Unread, notification and highlight counts; mentions

Slack: Bold unread rows; count pills; red New divider; blue new-messages pills; yellow own-mention highlight; Activity view.

Unread rooms are bold full-contrast with a small dot (Differentiate Without Color). The count pill shows the notification count, with an '@' inside when it holds a mention of you. Fabric's read marker is Slack's red 'New' divider; the floating capsules are Slack's '↓ 3 new messages' and '↑' pills; messages that mention you get Slack's pale yellow row highlight and your pill is yellow. Fabric's Mentions list is the rail's Mentions tab with Slack Activity rows.

Refs: `sidebar/005`, `sidebar/041`, `messages/008`, `messages/009`, `messages/023`, `messages/024`, `activity/001`, `activity/010`.

#### 0.3.22 Pinned events (m.room.pinned_events)

Slack: Pinned row tint with 'Pinned by' label; Pins tab in the header.

Pinned messages get Slack's row tint (#FCFAEF light, #312C27 dark) and an amber pin with a 12 pt 'Pinned by Ava Chen' line. The Pinned Messages page is the header's Pins tab.

Refs: `messages/014`, `messages/015`, `messages/016`, `channel-header/036`, `message-actions/041`.

#### 0.3.23 Room upgrades (tombstone, predecessor)

Slack: Archived channel: archive-box glyph, '(archived)' title, footer band replacing the composer.

An upgraded room reads like an archived channel: archive-box glyph, read-only history, and Slack's grey footer band 'This conversation continues in a new room. Go to New Room'. The predecessor link is a system row at the top of history with 'Go to Earlier Room'.

Refs: `messages/032`, `composer/019`, `channel-header/047`, `channel-management/029`.

#### 0.3.24 Held conversations (left on this Mac, removed, banned) and forgetting

Slack: After-leave join banner; dimmed sidebar rows.

Held rows stay in place dimmed with a grey suffix ('left', 'removed', 'banned') and the reason in the tooltip and standard-density preview. The open transcript ends with the removal row and Slack's join card holds Rejoin, Ask to Join, Go to New Room and Forget Conversation… as Fabric allows.

Refs: `channel-management/048`, `sidebar/072`.

#### 0.3.25 Server notices room

Slack: Slackbot DM: system app tile, notices in the DM.

The server notices room is drawn like Slack's Slackbot DM: a system tile (the server's monogram with a seal badge), kept at the top of Direct Messages while unread, notices in secondary text, leave refused.

Refs: `people/009`, `messages/029`, `states/028`.

#### 0.3.26 Guest accounts

Slack: Guest suffix on rows; join-workspace name step; read-only bars.

A guest account shows Slack's grey 'guest' suffix after its own name in the profile menu and the account menu. Absent actions follow owner decision 15; fixed controls open the 'Needs a full account' sheet; the composer replacement card holds Create Account….

Refs: `sidebar/039`, `states/011`, `composer/028`.

#### 0.3.27 Polls (m.poll.*), stickers, image packs, location, spoilers, maths

Slack: No native pattern (Slack polls are apps); custom emoji and jumbomoji for packs; link-unfurl cards for location.

Inventions listed in the inventions section, each built from Slack's card, pill and emoji parts.

Refs: `rich-content/059`, `rich-content/019`, `rich-content/024`, `rich-content/027`, `rich-content/032`.

#### 0.3.28 Power levels and roles

Slack: 'Channel Manager' grey pill on member rows; Make Channel Manager / Remove from channel in the member kebab.

Fabric's role text (Creator, Admin, Moderator, Bot, 'Custom (75)') is Slack's grey right-aligned pill on member rows. The member kebab holds Fabric's member menu with Role › in Slack's menu style.

Refs: `channel-management/025`, `channel-management/026`, `channel-management/027`.

### 0.4 Slack things Fabric does not have (exclusions)

Seen in the references, not drawn. Their layout slots may carry Fabric's own content where this map says so.

- Workflows, Workflow Builder, Tools tab, workflow badges and steps. Refs: `shell/034`.
- Apps and bots as products: App Home, APP badge on app messages, 'Agents & apps' sections and tabs, '+ Add apps' rows, Integrations tab, Connect to apps menu, app shortcuts. Refs: `sidebar/010`, `sidebar/021`, `channel-management/023`, `rich-content/017`.
- Canvases: canvas tabs, channel canvas, 'Add canvas', canvas file cards. Refs: `channel-header/006`, `channel-header/066`, `channel-management/013`.
- Lists.
- Clips and voice or video recording in the composer (mic and camera buttons, record countdown, recorded clip chips); Fabric plays received audio but does not record (DESIGN 1.4). Refs: `composer/057`, `composer/058`, `composer/059`, `rich-content/058`.
- Slack Connect administration: external organisation invitations and approvals, org badges as an org concept, External connections section, 'N external people are from <Org>' strip. Refs: `channel-management/049`, `channel-management/051`, `sidebar/022`.
- Slack AI: Recap, channel and thread summaries, AI search answers, Today tab, assistant panel, AI notes. Refs: `shell/062`, `shell/063`, `search/026`.
- Reminders, Later, To-dos, Save for later and the saved-message tint and banner (Fabric has no saved or bookmarked messages). Refs: `activity/037`, `activity/043`, `message-actions/044`, `messages/017`.
- Scheduled send and the send button's chevron menu. Refs: `composer/011`, `composer/012`.
- Polls as apps (Fabric's polls are native MSC3381 polls, drawn as an invention). Refs: `rich-content/059`.
- Huddle notes, transcripts, captions, huddle themes, effects, GIF reactions, stickers on tiles, raise hand, hold music, huddle thread, huddle links, huddle invites of other people, the Huddles page and directory. Refs: `huddles/014`, `huddles/016`, `huddles/023`, `huddles/009`.
- Group calls of any size (Fabric's calls are one-to-one; no MatrixRTC group calls). Refs: `huddles/015`, `huddles/017`.
- History clock, help '?' button and 'More' tab in the top bar and rail. Refs: `shell/005`, `shell/031`.
- Global Files tab, Directories (people directory pages), Today tab, Later tab. Refs: `shell/006`, `shell/033`.
- Unreads view (grouped unread messages page) and 'Mark all read' triage; Fabric's Unread filter narrows the list instead. Refs: `activity/035`, `activity/036`.
- Cross-room Threads view and Threads top item, follow and unfollow thread toggles, 'Follow every thread' channel setting. Refs: `threads/028`, `threads/025`, `threads/026`, `threads/042`.
- 'Also send to #channel' thread broadcast and 'replied to a thread:' rows. Refs: `threads/016`, `composer/017`.
- Drafts & sent view (Fabric keeps drafts per room and thread but lists none). Refs: `composer/025`.
- Activity view's tabs, filters, saved custom views, Dense/Detailed toggle, bulk selection, Clear and snooze, reaction notifications. Refs: `activity/002`, `activity/006`, `activity/008`, `activity/012`.
- Search modifiers and filter chips (from:, in:, has:, during:), Filter By modal, sort menu, recent searches list, People results tab. Refs: `search/008`, `search/010`, `search/039`, `search/016`.
- Channel templates, naming prefixes, channel description field, archive and unarchive, delete channel, channel IDs as a Slack concept. Refs: `channel-management/003`, `channel-management/008`, `channel-management/035`, `channel-management/036`.
- Bookmarks bar, folder tabs, custom tabs and the '+' add-tab menu. Refs: `channel-header/024`, `channel-header/025`, `channel-header/053`.
- Message-level Mark unread (Fabric's Mark as Unread is per conversation, m.marked_unread). Refs: `message-actions/048`.
- Single-key message shortcuts (E, P, L, U, A) and the keyboard shortcuts panel; Fabric keeps its menu-bar key equivalents. Refs: `message-actions/073`.
- Customising one-click reactions, skin-tone preference, GIFs tab, 'Add Emoji' upload in the picker, jumbomoji and plain-text emoji preferences. Refs: `message-actions/003`, `rich-content/022`, `rich-content/025`.
- Custom status with emoji, durations, suggestions and schedules; 'Notify anyway' override; 'View as' profile preview; profile fields such as title, pronouns, pronunciation, About me, org chart. Refs: `people/048`, `people/049`, `people/028`, `people/036`.
- Pause notifications with durations and schedules, working hours, VIPs, focus mode. Refs: `people/057`, `people/060`, `preferences/016`, `shell/048`.
- 'Mentioned person is not in this channel' prompt with Add Them. Refs: `people/071`.
- Undo toasts and success toasts ('Created …', 'Removed … Undo', 'Link copied'); Fabric shows outcomes in place and never uses toasts for errors. Refs: `sidebar/045`, `sidebar/059`, `states/040`.
- Section sort and show settings (A-Z, recency, priority; unreads only per section) and section emoji. Refs: `sidebar/029`, `sidebar/030`, `sidebar/043`.
- Conversation pop-out windows and split view. Refs: `shell/049`, `shell/050`.
- Simplified layout mode. Refs: `shell/044`, `visual-language/021`.
- Theme picker, custom theme editor, font menu, Navigation, Home, Language & region, Mark as read and Slack AI preference panes (theme picker is open question 4). Refs: `preferences/030`, `preferences/034`, `preferences/029`, `preferences/019`, `preferences/046`.
- App update prompts and blocking out-of-date panes. Refs: `states/041`, `states/042`.
- Workspace sign-in by email magic link, 'Find your workspace', Create a new workspace. Refs: `states/002`, `states/014`.
- Upgrade Plan, PRO badges, history-limit banner, upsells. Refs: `messages/039`.
- Slack's illustrations, logo, wordmark, Lato and its display face, Slack icon font and sounds.

### 0.5 Fabric things Slack has no pattern for (inventions)

Each is built from Slack parts (cards, pills, bands, banners, modal anatomy) so it reads as Slack.

- **Inline rich replies.** Context line '↩ Replying to Ava Chen' above the body plus a one-line quote with Slack's 4 pt grey quote bar; composer 'Replying to…' fill row inside the composer glass; click to jump and flash. Nearest refs: `threads/016`, `rich-content/036`, `composer/036`.
- **Read receipts and the readers popover.** Grey 12 pt line under the newest own message only: 'Delivered', 'Read 9:41 AM', or three 16 pt avatars and 'Read by …'; popover lists readers. Styled like the reply bar but never link blue. Nearest refs: `threads/021`.
- **Sending states and Not Delivered.** Pending rows at 60 percent opacity after 2 s with a grey 'Sending…' line; a red exclamation in the avatar gutter and 'Not delivered · reason' in red 13 pt with Try Again and a ⋯ fix menu; waits never red. Nearest refs: `states/039`, `states/027`.
- **Encryption indicators: Not encrypted badge, waiting for keys, undecryptable with Why?, unverified-device collapse, authenticity shields, shared-history notice.** Header badge slot, tombstone-style secondary bodies, shields in the name row's badge slot, one intro line for encryption and shared history. Nearest refs: `channel-header/012`, `messages/065`.
- **Verification of people and devices, verification sheet with emoji, numbers and QR, verified seal.** Requests as 'Only visible to you' bands; sheet in Slack's modal anatomy; emoji in 64 pt tiles; QR in Slack's QR dialog frame; seal in the badge slot. Nearest refs: `states/015`, `message-actions/062`, `states/046`.
- **Identity change card.** Local notice band with a warning shield tile, bold 'Ava Chen's identity changed', body, outlined Not Now and Verify Ava…. Nearest refs: `messages/026`, `states/029`.
- **Own-device verification request, This Mac unverified and other health footer lines.** Lines in the sidebar's bottom slot where Slack docks its huddle card and permission banner: 13 pt glyph, one line, one small button. Nearest refs: `states/038`, `huddles/049`.
- **Recovery key, key backup, key export and import, key sharing policy, Review Devices, Verify This Mac.** Settings cards with a status line and one repair button; first-run steps in Slack's onboarding modal frame; the key as monospaced groups of four in a bordered card. Nearest refs: `preferences/056`, `states/061`.
- **Knocking: Ask to Join, Request sent, Ask Again, Asked to Join group.** Request field inside the join card; member rows with Decline and Accept buttons at the top of the Members tab. Nearest refs: `channel-management/047`, `channel-management/051`.
- **Server choice in the room directory, third-party networks, Find a Channel, Find on Another Network.** Outlined filter chips for server and network on the browser page; protocol field sheets in Slack's form-field style. Nearest refs: `channel-management/043`, `search/036`.
- **Space hierarchy browser with Join All, Add Conversations to Space, Remove from Space.** Browser page grouped by subspace sections with a footer Join All; Slack's create-section step 2 multi-select list for adding rooms. Nearest refs: `channel-management/040`, `sidebar/049`.
- **Native polls.** Bordered card (1 pt, radius 8, 12 pt padding): bold question, full-width option rows with a radio circle and an accent fill bar at 15 percent behind the label sized by share, count trailing, voter facepile, footer '12 votes' and End Poll link for the creator; undisclosed polls show no bars until ended. Nearest refs: `rich-content/037`, `threads/021`.
- **Spoilers.** Text covered by an opaque rounded fill in the secondary label colour, inline-code geometry, 'Spoiler' tooltip; click reveals. Nearest refs: `rich-content/002`.
- **Maths (LaTeX).** Inline maths typeset on the baseline; display maths in Slack's code-block box without monospace; source in the tooltip. Nearest refs: `rich-content/008`.
- **Location card.** Link-unfurl card: bold place title, coordinates in grey, map snapshot thumbnail trailing, Open in Maps button. Nearest refs: `rich-content/027`.
- **Stickers, sticker picker, Manage Packs, image pack editor, pack-not-encrypted footers.** Stickers unframed up to 160 pt like jumbomoji; picker in the emoji picker's frame with pack tabs; packs editor as a Settings-tab table. Nearest refs: `rich-content/024`, `message-actions/056`, `rich-content/019`.
- **Edit history.** Clicking '(edited)' expands earlier versions as indented grey rows with their times and 'Hide edits'. Nearest refs: `message-actions/035`.
- **Room upgrades and the Upgrade Room sheet.** Archived-channel look for the old room; upgrade confirmation in the 'Change to a private channel?' template. Nearest refs: `composer/019`, `channel-management/033`.
- **Held conversations with Forget and Remove from List.** Dimmed rows with a grey suffix; join card with Rejoin and Forget. Nearest refs: `channel-management/048`.
- **Server ACL, policy server, permissions and roles editor, image packs, addresses.** Cards in the details sheet's Settings tab: bold label, grey value, blue Edit link; read-only rows drop the link and add 'Only admins can change this.' Nearest refs: `channel-management/022`, `channel-management/031`.
- **Federation weather lines (server not responding, ACL refusals).** 13 pt secondary text with an outline warning triangle beside the control, Try Again; red only for failed sends. Nearest refs: `states/026`.
- **Account status cards: session ended, disk full, store damaged, server notices, resource limits, suspension.** Slack's banner family across the top of the content card under the header: tinted fill by kind, 20 pt glyph, one sentence, inline action. Nearest refs: `states/033`, `states/034`, `states/036`.
- **Locked account views and the store-cannot-open window.** Slack's full-page failure state: centred SF Symbol in place of an illustration, 22 pt headline, one sentence, one primary button. Nearest refs: `states/021`, `states/022`.
- **Guest accounts: Create Account bars, Needs a full account sheet, guest removal.** Composer replacement card with Create Account…; single-message alert template. Nearest refs: `composer/028`, `states/058`.
- **Identity server choice, unhashed lookup warning and terms.** Slack's confirmation modal with checkbox rows and policy links. Nearest refs: `states/046`.
- **Agents pane, approval, step and activity sheets.** A Preferences pane in Slack's layout (no Slack app directory); approval and step sheets in the confirmation template with a labelled-rows card and 'Requested by' block; activity as a bordered table. Nearest refs: `preferences/056`, `states/046`.
- **Server Administration (suspend, lock, sessions) and reports.** Profile panel section with switch rows and session cards; report sheets in the confirmation template with a reason field. Nearest refs: `preferences/071`, `states/020`.
- **View Source.** Snippet frame: monospaced JSON with line numbers and a header holding the event type and Copy. Nearest refs: `rich-content/009`.
- **Gap rows (Loading messages…, Offline, Try again; no load button: the app fills gaps itself).** Slack's grey 'Load new messages' pill centred on a hairline, small spinner while loading. Nearest refs: `states/024`, `messages/064`.
- **Jump to the next mention ('@' button).** Glass capsule '@ 2' beside the new-messages pill, Slack's 'Unread mentions' capsule moved into the transcript. Nearest refs: `messages/008`, `sidebar/041`.
- **Typing in sidebar rows.** Standard rows say 'typing…' in the preview; compact rows show a three-dot glyph before the badge. Nearest refs: `sidebar/005`.
- **Unencrypted-room marking of own messages.** No bubble colour exists any more; the header badge, intro line and composer placeholder carry it (open question 2). Nearest refs: `composer/042`.
- **Call hold and resume, voice-to-video upgrade, remote screen share framing.** Huddle-window controls; hold dims and blurs the stage with 'Ava Chen put the call on hold' in the name pill. Nearest refs: `huddles/053`, `huddles/028`.
- **Shared Conversations (mutual rooms).** A section of compact rows in the profile panel with Show More. Nearest refs: `people/027`.
- **Sign-in by code and device authorization grant QR.** Slack's QR dialog frame and code field; six-cell code entry only where the length is known. Nearest refs: `states/015`, `states/005`.
- **Dock badge and Dock menu, Quit sheet, Export Logs.** System surfaces; Dock badge carries the summed count like Slack's red tray badge. Nearest refs: `activity/075`.
- **Contact Server Support sheet.** Details-sheet cards per contact (Administrator, Security) with Message and email actions. Nearest refs: `channel-management/021`.

### 0.6 The map's open questions

Each was settled on 2026-10-28, by the owner or by the product owner; DESIGN.md 1.7 records the decision.

1. Padlock or shield: Slack's padlock means 'private channel'. This map gives the padlock to invite and knock rooms and moves every encryption indicator to shields ('Not encrypted' badge, authenticity shields, the Encryption row). DESIGN currently draws Not Encrypted with lock.open. Confirm, or keep locks for encryption and draw private rooms with another glyph. Settled: DESIGN.md D40, owner decision 25.
2. Unencrypted own messages: owner decision 9's green bubbles have no Slack equivalent (no bubbles). Is the header badge plus the composer placeholder ('Message #release (not encrypted)') enough, or should own rows in unencrypted rooms carry a small marker? Settled: DESIGN.md D3, owner decision 24.
3. Accounts versus spaces in the rail: this map puts the account in the rail's top tile (Slack's workspace tile, a server-initial monogram) and top-level spaces as tiles under the tabs (Slack's switcher column folded into the rail). Alternatives: spaces in a separate switcher column, or spaces in a sidebar-header scope menu (Enterprise Grid's 'All workspaces', shell/023). Two accounts on one server share a monogram; should the tile add the user's avatar? Settled: DESIGN.md D39 and D8, owner decision 20.
4. Themes: Slack's soul includes its theme picker (four roles, window gradient, darker sidebars). Fabric has no theme feature; this map ships one aubergine-family theme in light and dark. Add a theme choice as a feature, or keep one theme? Settled: DESIGN.md D41, owner decision 22.
5. Room avatars in compact rows: Slack shows '#' and padlock glyphs, Matrix rooms have avatars. This map uses glyphs in compact rows and avatars in standard rows, intros, the browser and the details sheet. Should compact rows show a 20 pt room avatar when one is set? Settled: DESIGN.md D23.
6. Primary colour: Slack's safe primary buttons and Send are green (#007A5A); macOS default buttons follow the accent. This map uses green for Send, Join, Accept, Save and Create (bezel tint) and the accent for links, selection and focus. Confirm green, or let the accent drive primaries. Settled: DESIGN.md D44.
7. Sidebar sections: splitting Fabric's single recency list into Rooms and Direct Messages sections, and showing a room in every tag section it carries. Confirm both, and the section names ('Rooms' versus 'Channels', 'Favourites' versus 'Starred'). Settled: DESIGN.md D45.
8. Default row density: Slack's 28 pt rows without previews as the default (compact), previews kept in standard density and always in the DMs tab. Confirm the default and that compact drops the preview line. Settled: DESIGN.md D5.
9. Message times: Slack always shows the time in the name row and shows continuation times on hover; Fabric hides times by default with View > Show Times. This map shows name-row times always and makes Show Times reveal continuation times. Confirm the changed default. Settled: DESIGN.md D19.
10. Room details: a centred details sheet (Slack's channel details with About, Members, Settings tabs, Room Settings merged into Settings) versus glass/design.md's inspector column. This map follows Slack for rooms and uses the right side panel for people. Settled: DESIGN.md D7.
11. Search results: Slack's content-pane results page with master-detail (results column plus conversation) replaces Fabric's sidebar results. Confirm, including the narrow-window fallback (results replace the content, Back returns). Settled: DESIGN.md D52.
12. Send button: Slack and glass/design.md have a tinted Send; Fabric's composer had none (Return sends). This map adds a Send button with no chevron. Settled: DESIGN.md D47.
13. Slack's floating 'Unread mentions' capsule at the bottom of the sidebar and the draft pencil on rows with a saved draft: both present existing Fabric state in Slack's idiom; adopt them? Settled: DESIGN.md D48.
14. Profile menu: should Fabric's account-wide 'Everything off' push rule appear in the profile menu where Slack puts Pause notifications (no durations), with Slack's graphite focus-mode chrome while it is on? Settled: DESIGN.md D49.
15. Message grouping window: Slack groups a sender's messages over a few minutes; Fabric groups within 60 s. Keep 60 s? Settled: DESIGN.md D46.
16. Narrow windows: does the inset content card survive below about 900 pt, or go edge to edge (glass/design.md 15)? Settled: DESIGN.md D38 and DESIGN.md 2.9.12.
17. Dark mode references are thin in every area (most current Slack captures are light). The dark palette here is sampled from few images and must be designed and checked against macOS 27 dark materials, not copied. Settled: DESIGN.md D42 and principle 14.
18. The More Spaces sheet: with spaces as scrolling rail tiles the sheet is no longer needed for overflow. This map keeps it as 'Go to Space…' (View menu and the rail's context menu) for keyboard search; retire it instead? Settled: DESIGN.md D50.
19. Date-pill presets (Yesterday, Last Week, Last Month, The Very Beginning) are quick entries into Fabric's existing Jump to Date (timestamp_to_event). Adopt them, or keep only Jump to Latest and Jump to a Specific Date…? Settled: DESIGN.md D51.

## 1. Inventory

| # | Surface | Kind | Fabric source today | Slack counterpart |
|---|---------|------|---------------------|-------------------|
| 3 | Main window shell, toolbar | window | `FabricAppRole/Window/MainWindowController.swift` | Slack's 2023+ window: top bar, tab rail, sidebar, inset content card, optional right side panel |
| 4 | Conversation list | sidebar | `FabricUI/RoomList/RoomListViewController.swift`, `RoomListRowView.swift` | Slack's Home sidebar: header with name, filter and compose; sections (Starred, custom, Channels, Direct messages) with 28 pt rows; section menus; drag between sections |
| 5 | Spaces and list filters | sidebar control | `FabricUI/RoomList/SpacesRail*.swift`, `RoomListFilter` | Slack workspace scope: header with the workspace name and chevron, sections, collapsed sections, '+ Add channels' row |
| 6 | Search, quick switcher, search results | sidebar field, panel, list | `FabricUI/Focus/QuickSwitcher.swift`, `RoomList/SearchResultsViewController.swift` | Slack's top-bar search field focused: floating panel under the field with recent items |
| 7 | Conversation header, name, topic | toolbar | ES 1.8.2 toolbar row | Replaced by the header title row: glyph or avatar, bold name, chevron opening details (glass/design.md 13: the chip goes) |
| 8 | Transcript | content | `FabricUI/Timeline/*` | Slack's message list: clean rows in runs, sticky date pill, red New divider, blue new-messages pills, intro at the top, hover rows |
| 9 | Replies and threads | content, overlay | `ComposerMode.reply/.thread`, `ThreadListModel` | Invention on Slack's 'replied to a thread:' context line and quote bar; reply bar for thread roots |
| 10 | Read receipts and typing | content | ES 1.8.5 receipts, typing row | Invention, quiet: a grey line styled like Slack's reply bar and '(edited)' label |
| 11 | Composer | content | `FabricUI/Composer/*` | Slack composer: rounded box, optional formatting row, action row (+, Aa, emoji, @, /), Send, attachment chips inside, autocomplete popovers, attached banners on top |
| 12 | Sending states, Not Delivered | content | `OutgoingEchoItem`, `OutgoingPhase`, `ComposerNotice` | Invention in Slack's idiom: pending rows, upload pill, red failure line with a fix menu |
| 13 | Details panel (inspector) | inspector | ES 1.8.2 inspector, `MemberListViewController`, gallery | Slack's channel details modal (About, Members, Settings) for rooms and spaces; Slack's profile card and profile pane for people |
| 14 | Encryption, verification, devices | inline, sheet | `Forms/Security/*`, `SecurityModel`, EI 1.23-1.24 | Slack's header badge slot and name-suffix badges |
| 15 | Invites, previews, unknown senders | list, content | `RoomPreviewModel`, invite category | Invitations section row; Slack channel intro; join card replacing the composer |
| 16 | Room directory, space browser, join | sheet, content | `Forms/Rooms/DirectoryView.swift`, `SpaceExplorerView.swift` | Slack channel browser page (Directories > Channels): title, Create button, search, outlined filter chips, sort, bordered list with Join on hover |
| 17 | New message, create room, invite people | sheet | `CreateRoomView.swift`, `InviteView.swift` | Slack 'New message' pane with the 'To:' token field and suggestions |
| 18 | Room settings | sheet | `RoomSettingsView.swift` | Slack rename-channel modal stacked over details; profile photo edit with remove-photo confirmation |
| 19 | Multiple accounts | window, menu | `AppComposition` (one account per window) | Slack workspace tile and workspace menu |
| 20 | Health and status | banner, footer | `Forms/Banners/*`, `MigrationBannerView` | Slack's sidebar-bottom slot and banner family (permission banner, stale pill wording) |
| 21 | Federation and server errors | inline, alert | `RoomAdminFailure`, `ConnectionNotice` | Slack's in-place error lines and 'trouble connecting' banner wording, without red |
| 22 | Sign-in, registration, re-authentication | window, sheet | `FabricUI/Auth/*` | Slack sign-in page, workspace-URL entry with a fixed suffix |
| 23 | First-run setup | window | none yet (pieces in Auth, Security, Notifications) | Slack onboarding steps and split-hero onboarding modal |
| 24 | Settings window | window | `Forms/Settings/SettingsRootView.swift` and panes | Invention on Slack's code snippet frame (filename header, line numbers, copy) |
| 25 | Calls | window, panel | `FabricUI/Calls/*` | Slack huddle window (2026): title bar, full-bleed stage, name pills, bottom toolbar of 44 pt controls, red Leave trailing |
| 26 | Media viewing, gallery | Quick Look, window | `FabricUI/Media/*` | Slack's multi-attachment row: '2 attachments ▾ | Download all' header and equal square tiles |
| 27 | System notifications | Notification Center | PN 1.7-1.9 presenter and categories | Slack uses system banners (macOS Notifications settings), no custom banner window |
| 28 | Dock tile, badge, Dock menu | Dock | ES 1.8.10, PN 1.11.2 | Slack's tray badge (red count for mentions); Dock menu has no Slack pattern |
| 29 | Menus and keyboard | menu bar | `FabricUI/Menus/*` | Slack's keyboard model where it does not collide (Cmd-[ and Cmd-] back and forward; F6 cycles regions); no Slack menu bar captured |
| 30 | Alerts, sheets, confirmations | sheet | `QuitSheetView`, `ComposerAlerts`, `ReportView`, `ExportLogsSheet`, consent dialogs | Slack's link dialog (not captured) built from its modal template; failed-command local notice |
| 31 | Empty, loading and error states | content | `AppCopy`, freshness lines | Slack empty states (bottom-anchored channel intro, list-level empty states top-aligned, two-line tab empty states), skeletons, full-page failure |
| 32 | Accessibility shape | all | `FabricUI/Accessibility/*` | Slack's focus rings (2 to 3 pt inset outline on rows, blue halo on controls), F6 region cycling, accessibility themes inform only |

## 2. Decisions that shape several surfaces

Revision 2's ten decisions followed Messages. Revision 3's, each with the DESIGN.md decision that holds it:

1. **Slack's frame.** A field of colour holds the rail, the list pane and opaque cards: the conversation card and a
   right card for a thread or a person. Glass only on controls ([D1], [D38]).
2. **Spaces are rail tiles.** Top-level spaces are tiles under the rail's tabs; choosing one scopes the list.
   Subspaces become sections inside the list (section 5; [D8], owner decision 20).
3. **Search is the toolbar's centred field.** Its suggestions do the quick switcher's job, and its results open as a
   results card beside the conversation (section 6; [D15], [D52]).
4. **Encryption shows only its exceptions.** An encrypted conversation shows no mark. An unencrypted one shows the
   "Not encrypted" badge, a line at the top of history and "(not encrypted)" in the placeholder. A padlock means a
   room people must be invited to or ask to join; encryption uses shields (section 14; [D3], [D40]).
5. **Unread is Bold with a count.** Unread rows are Bold; a count pill shows the highlight or notification count
   (section 4; [D9]).
6. **Threads open in the thread card** beside the conversation; a rich reply adds a "Replying to" row to the
   composer (section 9; [D10]).
7. **Receipts sit only under your newest message** as a status line (section 10; [D11]).
8. **Failures are red only when definitive**: "Not delivered" with its fixes; a queued message is never red
   (section 12; [D12]).
9. **Settings is Slack's Preferences layout** in a macOS 27 Settings window: account rows, Add Account… and eight
   panes (section 24; [D13]).
10. **The vocabulary is "conversation".** "Room" stays in Public Rooms, room addresses, Room Settings and the list's
    Rooms section; Fabric never says Channel, Workspace, Starred or Huddle ([D14]).

## 3. Main window, toolbar and strip

**Fabric today.** `NSWindow` with a title, 1,100 x 720, minimum 760 x 480, and
an `NSSplitViewController` of sidebar and content. There is no toolbar yet. ES
1.8.2 draws a toolbar holding avatar, name, topic, call, threads, search and
inspector buttons, and a third inspector column.

**Slack counterpart.** DESIGN.md 3.3 holds the look and placement; the Slack patterns behind it:

- Main window shell (restyled): Slack's 2023+ window: top bar, tab rail, sidebar, inset content card, optional right side panel. Refs: `shell/003`, `shell/020`, `shell/040`, `shell/041`, `shell/043`, `visual-language/012`. Matrix: Window title stays the conversation name; with several accounts the user ID is appended (Slack shows the workspace name).
- Main toolbar (replaced): Slack's top bar: back/forward, centred search capsule; the header's huddle split button carries the call items. Refs: `shell/003`, `shell/063`, `search/019`, `search/001`, `huddles/001`, `huddles/003`.

**Design (revision 2).**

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

**Matrix tuning.** None for the shell itself. Accounts, spaces and health have
their own sections (19, 5 and 20).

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

**Slack counterpart.** DESIGN.md 3.4 holds the look and placement; the Slack patterns behind it:

- Conversation list (sidebar) (restyled): Slack's Home sidebar: header with name, filter and compose; sections (Starred, custom, Channels, Direct messages) with 28 pt rows; section menus; drag between sections. Refs: `sidebar/005`, `sidebar/041`, `sidebar/042`, `sidebar/046`, `sidebar/050`, `sidebar/053`. Matrix: Favourites keep m.favourite order; tag sections keep the tags' order; other sections follow Fabric's room list order (recency).
- Conversation row (restyled): Slack sidebar row (28 pt glyph or avatar, name, count pill) for compact; Slack DMs-tab row (36 pt avatar, name, time, preview) for standard. Refs: `sidebar/005`, `sidebar/041`, `sidebar/042`, `sidebar/052`, `sidebar/039`, `people/001`.
- Pinned grid (merged): Slack's Starred section and the header star button. Refs: `sidebar/021`, `sidebar/036`, `channel-header/023`, `sidebar/053`, `sidebar/055`. Matrix: m.favourite with order; first nine reachable with Go to Pinned 1-9.
- Tags submenu and New Tag sheet (restyled): Slack's create-section dialog and the 'Move to…' section submenu. Refs: `sidebar/048`, `sidebar/015`, `sidebar/051`, `sidebar/073`. Matrix: u.* user tags; a tag becomes a sidebar section.

**Design (revision 2).**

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

## 5. Spaces and the Filter menu

**Fabric today.** A spaces rail (`SpacesRailViewController`,
`SpacesRailDefinition`, top-level spaces, up to 200), `RoomListFilter.space`,
and ES's View and Go menus with "Spaces 1 to 9" on ⌘1 to ⌘9.

**Slack counterpart.** DESIGN.md 3.5 holds the look and placement; the Slack patterns behind it:

- Space scope list (subspace sections) (restyled): Slack workspace scope: header with the workspace name and chevron, sections, collapsed sections, '+ Add channels' row. Refs: `sidebar/033`, `sidebar/046`, `sidebar/024`, `sidebar/010`, `shell/023`.
- Filter menu (scopes, filters, accounts) (replaced): Split three ways: Slack's workspace menu (accounts), rail tiles (scopes), sidebar filter menu (filters). Refs: `sidebar/025`, `shell/018`, `preferences/062`, `sidebar/027`, `sidebar/028`, `shell/020`.
- More Spaces sheet (kept): Slack's channel-browser search typeahead in a small sheet. Refs: `channel-management/041`.
- Mentions list (restyled): Slack's Activity list (2023 tab: list in the sidebar column, conversation in the content) with detailed rows. Refs: `activity/029`, `activity/030`, `activity/010`, `activity/011`, `activity/001`, `activity/014`. Matrix: Fabric's local highlight records (mentions, @room, keywords) across all accounts, newest first.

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

**Changes to ES/code.** Revision 3 keeps the spaces rail, as the rail's space
tiles (DESIGN.md [D8]); the live query `SpacesRailDefinition` feeds them.
Revision 2's move of spaces into the Filter menu is withdrawn. ⌘1 to ⌘9 go to
the first nine favourites; Home is ⌃⌘1 and the first five spaces ⌃⌘2 to ⌃⌘6
(DESIGN.md 3.29.1).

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

**Slack counterpart.** DESIGN.md 3.6 holds the look and placement; the Slack patterns behind it:

- Sidebar search: suggestions (moved): Slack's top-bar search field focused: floating panel under the field with recent items. Refs: `search/004`, `search/005`, `search/006`, `search/016`, `search/013`.
- Sidebar search: results (moved): Slack's search: typing suggestions dropdown, then the results page with tabs and cards, master-detail on selection. Refs: `search/006`, `search/007`, `search/018`, `search/020`, `search/021`, `search/027`. Matrix: Encrypted rooms are searched on this Mac; server search covers unencrypted history.

**Design (revision 2).**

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

## 7. Conversation header and tabs

**Fabric today.** ES 1.8.2: a toolbar row with room avatar, name and topic.
There is none in code yet. Room names come from `RoomTitle`, topics from room
state.

**Slack counterpart.** DESIGN.md 3.7 holds the look and placement; the Slack patterns behind it:

- Title chip (retired): Replaced by the header title row: glyph or avatar, bold name, chevron opening details (glass/design.md 13: the chip goes). Refs: `channel-header/001`, `channel-header/008`, `channel-management/020`, `channel-header/062`.
- Conversation header and room intro (restyled): Slack's channel header title row plus the top-of-history intro ('This is the very beginning of #x', DM intro block). Refs: `channel-header/001`, `channel-header/004`, `channel-header/005`, `channel-header/012`, `messages/032`, `messages/036`.

**Design (revision 2).**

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

**Slack counterpart.** DESIGN.md 3.8 holds the look and placement; the Slack patterns behind it:

- Transcript (conversation timeline) (restyled): Slack's message list: clean rows in runs, sticky date pill, red New divider, blue new-messages pills, intro at the top, hover rows. Refs: `messages/004`, `messages/001`, `messages/008`, `messages/009`, `messages/013`, `messages/059`.
- Message bubble and content kinds (restyled): Slack message anatomy and rich content: formatting, mentions, code, quotes, lists, custom emoji, jumbomoji, image and file attachments, link unfurl cards. Refs: `messages/066`, `rich-content/002`, `rich-content/004`, `rich-content/006`, `rich-content/019`, `rich-content/024`. Matrix: Mention pills: others light blue on #E9F6FC; you pale yellow #FBF5DE; rooms on #F0F7FC.
- Floating transcript buttons (restyled): Slack's floating '↓ N new messages' and '↑ N new messages' pills; the sidebar's 'Unread mentions' capsule. Refs: `messages/008`, `messages/009`, `messages/054`, `messages/055`, `sidebar/041`.
- System event lines (restyled): Slack system rows: glyph in the avatar column with 13 pt grey text and time; grouped joins; tombstones; archived intro rows. Refs: `messages/029`, `messages/031`, `messages/032`, `messages/033`, `messages/034`, `messages/053`.
- Decryption and authenticity states of a message (restyled): Invention in Slack's idiom: tombstone-style secondary bodies, links to popovers, badges in the name row. Refs: `messages/065`, `messages/020`, `message-actions/039`, `rich-content/021`, `channel-header/012`.
- Edit in place and edit history (restyled): Slack inline edit: row tinted pale yellow, mini composer, Cancel and green Save; '(edited)' label. Refs: `message-actions/033`, `messages/049`, `composer/047`, `message-actions/035`, `messages/050`.
- Reactions: tapback cluster, palette, picker and attribution (restyled): Slack reaction pills, add-reaction pill, who-reacted tooltip, one-click reactions in the hover bar, emoji picker popover. Refs: `message-actions/061`, `message-actions/062`, `message-actions/063`, `message-actions/064`, `message-actions/066`, `message-actions/002`. Matrix: Tapback Details becomes a reactions popover listing people by emoji.
- Message context menu and actions (restyled): Slack hover action bar and the more-actions menu (sections, red destructive item, items removed when unusable). Refs: `message-actions/001`, `message-actions/002`, `message-actions/006`, `message-actions/015`, `message-actions/016`, `message-actions/017`.
- Poll, poll editor and Poll Details (restyled): Invention: Slack's bordered card with full-width option rows, a reply-bar facepile and Slack's confirmation dialog. Refs: `rich-content/037`, `rich-content/059`, `threads/021`, `states/046`.
- Focused message and link-open failures (restyled): Slack's jump highlight (pale yellow flash) and its single-message alert dialog. Refs: `activity/030`, `message-actions/021`, `states/058`.
- Jump to Date sheet (restyled): Slack's date pill Jump-to menu (Most recent, Last week, Last month, The very beginning, specific date). Refs: `messages/043`, `messages/059`.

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

**Slack counterpart.** DESIGN.md 3.9 holds the look and placement; the Slack patterns behind it:

- Reply connector and quote (restyled): Invention on Slack's 'replied to a thread:' context line and quote bar; reply bar for thread roots. Refs: `threads/016`, `rich-content/013`, `rich-content/002`, `threads/017`, `threads/019`.
- Reply and thread overlay (replaced): Slack's thread side panel for threads; the composer's attached banner for rich replies. Refs: `threads/001`, `threads/002`, `threads/006`, `threads/009`, `threads/010`, `threads/013`. Matrix: Thread status line uses thread receipts.
- Threads list (moved): Slack's header tab (content in the conversation pane) with Threads-view row anatomy. Refs: `channel-header/034`, `channel-header/007`, `threads/028`, `threads/031`, `activity/039`.

Matrix has two kinds of reply. A rich reply (`m.in_reply_to`) lives in the
main timeline and quotes its target. A thread (`m.thread`) lives in its own
timeline. Messages has one concept that looks like both: replies appear in the
main transcript, and opening one focuses the chain. Fabric maps them like this:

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

**Slack counterpart.** DESIGN.md 3.10 holds the look and placement; the Slack patterns behind it:

- Status line and readers popover (receipts) (restyled): Invention, quiet: a grey line styled like Slack's reply bar and '(edited)' label. Refs: `threads/021`, `threads/017`, `message-actions/062`.
- Typing indicator (moved): Slack's typing line under the composer. Refs: `composer/043`, `composer/045`, `composer/054`, `composer/055`.

**Design (revision 2).**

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

**Slack counterpart.** DESIGN.md 3.11 holds the look and placement; the Slack patterns behind it:

- Composer (restyled): Slack composer: rounded box, optional formatting row, action row (+, Aa, emoji, @, /), Send, attachment chips inside, autocomplete popovers, attached banners on top. Refs: `composer/001`, `composer/004`, `composer/010`, `composer/016`, `composer/009`, `composer/020`.
- Composer replacement bars (restyled): Slack's composer replacements: the not-member join card, the after-leave card, the archived footer band and the no-permission bar. Refs: `channel-management/047`, `channel-management/048`, `composer/019`, `composer/028`, `messages/031`, `channel-management/051`. Matrix: Every bar maps one membership or permission fact; the request field is an invention (Slack has no knock).
- Composer Add menu (restyled): Slack's '+' attach menu (rich rows with tinted glyph tiles). Refs: `composer/026`, `composer/037`, `visual-language/036`.
- Sticker picker (restyled): Slack's emoji picker frame: tab strip, search, sections, grid, preview footer. Refs: `message-actions/052`, `message-actions/056`, `message-actions/057`, `rich-content/025`.
- Manage Packs sheet (restyled): Slack's Preferences list rows with Remove (Privacy & visibility blocked list style). Refs: `preferences/057`.
- Autocomplete panel (restyled): Slack's @, : and / autocomplete popovers. Refs: `composer/005`, `composer/006`, `composer/021`, `composer/022`, `composer/030`, `composer/032`.

**Design (revision 2).**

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

**Slack counterpart.** DESIGN.md 3.12 holds the look and placement; the Slack patterns behind it:

- Sending states and Not Delivered (restyled): Invention in Slack's idiom: pending rows, upload pill, red failure line with a fix menu. Refs: `states/039`, `rich-content/064`, `states/027`, `message-actions/015`.
- Review Devices sheet (trust policy and identity gate) (restyled): Slack's confirmation modal with a bordered preview card. Refs: `states/046`, `message-actions/036`, `preferences/071`.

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

## 13. Details

**Fabric today.** ES 1.8.2's inspector for thread, members, room info and
search results; `MemberListViewController` ("Loading all members" while
partial); the room settings,
invite and report sheets. ⌥⌘I is Room Info.

**Slack counterpart.** DESIGN.md 3.13 holds the look and placement; the Slack patterns behind it:

- Details panel shell (replaced): Slack's channel details modal (About, Members, Settings) for rooms and spaces; Slack's profile card and profile pane for people. Refs: `channel-management/021`, `channel-management/022`, `channel-management/025`, `channel-management/030`, `channel-header/039`, `channel-header/062`. Matrix: Inspector retired (open question 10).
- Details: group conversation Info tab (replaced): Slack channel details About tab (cards with Edit links, Leave card), pills row, Members tab, Settings tab; header tabs for Threads and Pins. Refs: `channel-management/021`, `channel-management/030`, `channel-header/038`, `channel-header/039`, `channel-management/022`, `channel-header/021`.
- Details: person (one-to-one) Info tab (replaced): Slack profile pane (right side panel) and profile card. Refs: `people/027`, `people/023`, `people/024`, `people/031`, `people/039`, `people/041`.
- Details: space Info tab (replaced): Slack's workspace-name menu from the sidebar header, plus the details sheet for the space. Refs: `sidebar/038`, `sidebar/078`, `preferences/063`, `channel-management/021`.
- Person page (pushed) (replaced): Slack profile card with Message and Huddle buttons; profile pane. Refs: `people/023`, `people/022`, `people/027`, `people/029`.
- Full member list (moved): Slack details Members tab: search, filter select, Add people row, member rows with presence and role pill, hover kebab. Refs: `channel-management/025`, `channel-management/026`, `channel-header/041`, `channel-header/042`, `channel-management/024`.
- Member context menu and moderation alerts (restyled): Slack's member-row kebab menu and remove-member confirmation. Refs: `channel-management/026`, `channel-management/027`, `states/055`, `states/046`.
- Details: Photos and Documents tabs (moved): Slack's Files header tab and file results list. Refs: `channel-header/034`, `search/049`, `rich-content/041`, `rich-content/050`.
- Pinned Messages page (moved): Slack's Pins header tab with pinned message cards. Refs: `channel-header/035`, `channel-header/036`, `channel-header/037`, `messages/016`, `message-actions/042`.
- Shared Conversations page (moved): Invention: a compact-row section in Slack's profile pane. Refs: `people/027`, `people/034`.
- Encryption pane (per conversation) (moved): Invention: a pushed page of Slack-style cards inside the details sheet. Refs: `channel-management/022`, `preferences/059`.
- Server Administration page (moved): Invention: profile-panel section with switch rows and session cards (Slack's account sessions page look). Refs: `preferences/071`, `people/029`, `channel-management/022`.
- Report Conversation and Report person sheets (restyled): Slack's confirmation dialog template with a text field. Refs: `states/046`, `states/031`, `states/052`.
- Block and Unblock person (restyled): Slack's hide-person pattern and confirmation dialog. Refs: `preferences/057`, `preferences/058`, `states/046`.

**Design (revision 2).**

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
inspector (sections 6 and 9). The gallery became the conversation header's
Files tab (DESIGN.md 3.26.4); there is no gallery window.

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

**Slack counterpart.** DESIGN.md 3.14 holds the look and placement; the Slack patterns behind it:

- Encryption indicators (header, verified seal) (restyled): Slack's header badge slot and name-suffix badges. Refs: `channel-header/012`, `channel-header/013`, `people/026`, `channel-management/025`.
- Identity change card (restyled): Slack's 'Only visible to you' ephemeral band with outlined buttons. Refs: `messages/026`, `messages/027`, `states/028`, `states/029`.
- Verification request card (in conversation) (restyled): Slack ephemeral band while open; Slack system row once answered. Refs: `messages/026`, `states/029`, `messages/029`.
- Own-device verification request footer line (restyled): Slack's sidebar-bottom slot (huddle card, permission banner). Refs: `states/038`, `huddles/049`, `sidebar/018`.
- Verification sheet (restyled): Slack modal anatomy; emoji tiles from the who-reacted tooltip; QR dialog frame. Refs: `states/046`, `message-actions/062`, `states/015`, `visual-language/026`.
- Verify This Mac sheet (restyled): Slack's add-workspace dialog choice rows and onboarding modal. Refs: `states/014`, `states/061`, `states/062`.
- Recovery key setup and display (restyled): Slack's code-entry and confirmation dialogs. Refs: `states/005`, `states/046`, `states/032`.
- Sign-In Code sheet (restyled): Slack's sign-in-on-mobile QR code dialog. Refs: `states/015`.
- Settings: Accounts pane, Devices tab (restyled): Slack account web sessions list and 'sign out all other sessions' confirmation. Refs: `preferences/071`, `preferences/069`, `preferences/070`, `states/017`.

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

The card is at the transcript position where the change was seen, so later
messages read in context. When the room's trust policy blocks sending (C69),
the composer shows "Sending is paused until you verify Alice or choose Send
Anyway", and failed bubbles carry the "Not Sent · Alice has a new device"
caption of section 12.

### 14.3 Verification sheet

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
  untrusted, mismatched or unheld backup, and beside Update Recovery… when the
  backup key is under an older recovery key: it asks for the recovery key
  first (or goes on without it), then runs through the destructive consent;
  a reset that would lose keys only the old backup holds offers Reset
  Anyway…, whose consent names their count.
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

**Slack counterpart.** DESIGN.md 3.15 holds the look and placement; the Slack patterns behind it:

- Invite (selected invite row) (restyled): Invitations section row; Slack channel intro; join card replacing the composer. Refs: `people/066`, `messages/036`, `states/066`, `channel-management/047`, `states/068`.
- Room preview pane (restyled): Slack channel preview: readable history, header with facepile, join card in place of the composer, sidebar row highlighted temporarily. Refs: `channel-management/047`, `channel-management/048`, `messages/031`, `states/077`.
- Join and Ask to Join link sheets (restyled): Slack confirmation dialog. Refs: `states/046`, `states/052`, `channel-management/046`.

**Design (revision 2).**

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
- Join New Room, on the bar where the user is not in the successor, joins
  it via the tombstone sender's server and selects it, its tooltip and
  VoiceOver help saying the people there will see the join; Go to New Room,
  where the user is in it, selects it and sends nothing. "Joining…" keeps its
  Cancel link while the join queue retries. It has one gate, `offer(for:)`. On a v1.15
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

**Slack counterpart.** DESIGN.md 3.16 holds the look and placement; the Slack patterns behind it:

- Browse Public Rooms sheet (room directory) (moved): Slack channel browser page (Directories > Channels): title, Create button, search, outlined filter chips, sort, bordered list with Join on hover. Refs: `channel-management/040`, `channel-management/041`, `channel-management/042`, `channel-management/043`, `channel-management/045`, `channel-management/046`.
- Find a Channel sheet (restyled): Slack form modal with field help. Refs: `states/032`, `states/030`.
- Space browser (restyled): Slack channel browser rows grouped like sidebar sections. Refs: `channel-management/040`, `channel-management/045`, `sidebar/046`.
- Add Conversations to Space sheet (restyled): Slack create-section step 2 multi-select list ('Add conversations') and the invite token field. Refs: `sidebar/049`, `channel-management/016`.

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

**Slack counterpart.** DESIGN.md 3.17 holds the look and placement; the Slack patterns behind it:

- New Message (To: capsule) (restyled): Slack 'New message' pane with the 'To:' token field and suggestions. Refs: `people/069`, `composer/049`, `people/043`, `channel-management/015`, `channel-management/016`, `people/065`.
- New Group or Room / Create Space sheet (restyled): Slack create-channel modal: step 1 name, step 2 visibility radios with grey sub-lines, then 'Add people'. Refs: `channel-management/005`, `channel-management/006`, `channel-management/007`, `channel-management/009`, `channel-management/012`, `channel-management/010`.
- Add (invite people) sheet (restyled): Slack 'Add people to #channel' modal. Refs: `channel-management/015`, `channel-management/016`, `channel-management/017`, `channel-management/018`.
- Identity server, unhashed lookup and terms sheets (restyled): Slack confirmation modal with checkbox gate. Refs: `states/046`, `states/049`.
- Find on Another Network sheet (restyled): Slack form modal. Refs: `states/032`.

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

**Slack counterpart.** DESIGN.md 3.18 holds the look and placement; the Slack patterns behind it:

- Change Name and Photo sheet (restyled): Slack rename-channel modal stacked over details; profile photo edit with remove-photo confirmation. Refs: `channel-management/032`, `people/037`, `states/056`.
- Room Settings sheet (merged): Slack channel details Settings tab: cards with bold labels, grey values and blue Edit links; destructive rows last in red. Refs: `channel-management/022`, `channel-management/028`, `channel-management/031`, `channel-header/043`, `channel-header/044`, `channel-management/033`.
- Addresses sheet (restyled): Slack small edit modal stacked over details. Refs: `channel-management/032`, `states/030`.
- Policy server Set sheet (restyled): Slack form modal. Refs: `states/046`.
- Image pack editor (restyled): Invention on Slack's settings cards and form fields (Slack's emoji upload is web-only). Refs: `channel-management/022`, `states/032`, `rich-content/019`.
- Upgrade Room sheet (restyled): Slack 'Change to a private channel?' confirmation. Refs: `channel-management/033`, `channel-management/034`, `states/059`.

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

**Slack counterpart.** DESIGN.md 3.19 holds the look and placement; the Slack patterns behind it:

- Account switcher (multiple accounts) (replaced): Slack workspace tile and workspace menu. Refs: `shell/018`, `shell/022`, `sidebar/025`, `preferences/062`, `preferences/063`, `states/013`.

**Design (revision 2).**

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

**Slack counterpart.** DESIGN.md 3.20 holds the look and placement; the Slack patterns behind it:

- Sidebar status footer (health tiers 1 and 2) (restyled): Slack's sidebar-bottom slot and banner family (permission banner, stale pill wording). Refs: `states/038`, `states/037`, `states/024`, `activity/073`, `states/026`.
- Account status cards (health tier 3) (restyled): Slack banner family: full-width, radius 8, tinted fill by kind, 20 pt glyph, one 15 pt sentence, inline action. Refs: `states/033`, `states/034`, `states/036`, `states/026`, `states/037`.
- Locked account views (restyled): Slack full-page failure state (centred art, headline, sentence, one primary). Refs: `states/021`, `states/022`, `states/023`.

Three tiers:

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

**Slack counterpart.** DESIGN.md 3.21 holds the look and placement; the Slack patterns behind it:

- Inline federation and server error lines (restyled): Slack's in-place error lines and 'trouble connecting' banner wording, without red. Refs: `states/026`, `states/032`, `states/035`.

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
registration. The re-authentication and stage sheets (`SetupReauthenticationController`,
`SetupStageController`, drawn as the sign-in window's pages), the retired-session
sheet and `SystemWebAuthenticator` (ASWebAuthenticationSession).

**Slack counterpart.** DESIGN.md 3.22 holds the look and placement; the Slack patterns behind it:

- Sign-in window: server step (restyled): Slack sign-in page, workspace-URL entry with a fixed suffix. Refs: `states/001`, `states/003`, `states/004`, `preferences/072`.
- Sign-in window: method page (restyled): Slack sign-in page: provider buttons, 'OR' divider, email field, primary. Refs: `states/001`, `states/002`, `preferences/072`, `states/015`.
- Create Account page and registration stages (restyled): Slack sign-in pages and six-cell code entry. Refs: `states/005`, `states/006`, `states/011`, `states/031`, `states/032`.
- Forgot Password flow (restyled): Slack sign-in pages. Refs: `states/001`, `states/005`, `states/019`.
- Sign-In Code entry page (restyled): Slack code-entry page. Refs: `states/005`.
- Guest sign-in page (restyled): Slack join-workspace name step. Refs: `states/011`, `states/012`.
- Re-authentication and UIA sheets (restyled): Slack account-security confirmation with password field. Refs: `states/017`, `preferences/069`.
- Guest account sheets (restyled): Slack modal and single-message alert. Refs: `states/058`, `states/046`, `states/012`.
- Retired session sheet (restyled): Slack account-security outcome pages. Refs: `states/018`, `preferences/070`.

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

**Slack counterpart.** DESIGN.md 3.23 holds the look and placement; the Slack patterns behind it:

- First run pages (restyled): Slack onboarding steps and split-hero onboarding modal. Refs: `states/012`, `states/061`, `states/062`.

Sequence in the sign-in window, after the account exists:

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

**Slack counterpart.** DESIGN.md 3.24 holds the look and placement; the Slack patterns behind it:

- View Source panel (restyled): Invention on Slack's code snippet frame (filename header, line numbers, copy). Refs: `rich-content/009`, `rich-content/004`.
- Settings window shell (restyled): Slack Preferences: two columns (category list and scrolling sections), live changes, NEW pills on nav items. Refs: `preferences/003`, `preferences/004`, `preferences/026`, `preferences/027`, `preferences/040`, `preferences/059`.
- Settings: General pane (restyled): Slack Messages & media (live 'Here's an example:' preview), Accessibility (zoom), Advanced input options (Enter to send). Refs: `preferences/040`, `preferences/041`, `preferences/043`, `preferences/059`, `visual-language/018`, `preferences/045`.
- Settings: Accounts pane, Account Information tab (restyled): Slack profile edit dialog and own-profile menu for identity; Slack account web pages (expandable rows, red destructive) for account security. Refs: `people/037`, `people/029`, `preferences/068`, `preferences/069`, `states/017`, `states/019`.
- Settings: Accounts pane, Server Settings tab (restyled): Slack Preferences popup rows and form modal. Refs: `preferences/046`, `states/032`.
- Settings: Notifications pane (restyled): Slack Preferences > Notifications: 'Notify me about' radio group, keywords field, sound and preview options, OS permission banner. Refs: `preferences/003`, `preferences/004`, `preferences/006`, `preferences/010`, `activity/058`, `activity/060`.
- Settings: Privacy & Security pane (restyled): Slack Privacy & visibility (blocked list in a grey well) plus Fabric's encryption groups as status cards (invention). Refs: `preferences/056`, `preferences/057`, `states/036`, `states/033`.
- Settings: Agents pane (restyled): Invention in Slack's Preferences layout (rows of approved apps like a connected-accounts list); no Slack app directory. Refs: `preferences/056`, `preferences/059`, `states/036`.
- Agent approval, step and activity sheets (restyled): Slack confirmation template with a labelled-rows card; a bordered table for activity. Refs: `states/046`, `states/057`, `states/049`.
- Settings: Media, Calls, Storage and Advanced panes (restyled): Slack Audio & video (device pickers, troubleshooting), inline media options, Advanced. Refs: `preferences/052`, `preferences/053`, `preferences/055`, `preferences/045`, `preferences/059`.
- Account restriction alerts (Settings) (restyled): Slack single-OK alert ('limit reached'). Refs: `states/058`.

**Recommendation.** A toolbar-pane window like Messages and Mail, not
System Settings' sidebar. System Settings is the system's settings app. Apple
apps, Messages included, use toolbar panes for their own settings. "Follow
System Settings" is honoured inside each pane: grouped forms
(`Form { … }.formStyle(.grouped)`, SDK) with System Settings' row style.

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

**Slack counterpart.** DESIGN.md 3.25 holds the look and placement; the Slack patterns behind it:

- Video call window (restyled): Slack huddle window (2026): title bar, full-bleed stage, name pills, bottom toolbar of 44 pt controls, red Leave trailing. Refs: `huddles/013`, `huddles/020`, `huddles/028`, `huddles/029`, `huddles/053`, `huddles/018`.
- Audio call window (restyled): Slack huddle mini window: small always-on-top window, compact stage, one-row toolbar with Leave. Refs: `huddles/031`, `huddles/032`, `huddles/037`, `huddles/026`.
- Incoming call ring mirror (restyled): Slack incoming huddle invitation card (avatar, 'Ava Chen is inviting you…', Not Now and Join). Refs: `huddles/049`, `huddles/050`, `huddles/064`.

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
CR-W11-2), `AVMediaViewer`, the header's Files tab (`FilesTabViewController`:
switch and filter, grid and rows, Load More), safe file names, save panel, drag-out with
file promises, Copy Image.

**Slack counterpart.** DESIGN.md 3.26 holds the look and placement; the Slack patterns behind it:

- Photo stack and photo grid (restyled): Slack's multi-attachment row: '2 attachments ▾ | Download all' header and equal square tiles. Refs: `rich-content/046`, `rich-content/041`, `rich-content/061`.
- Quick Look media viewer (kept): Slack's file viewer modal informs only the media frame; macOS Quick Look stays. Refs: `rich-content/061`, `rich-content/043`.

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

**Slack counterpart.** DESIGN.md 3.27 holds the look and placement; the Slack patterns behind it:

- System notifications (kept): Slack uses system banners (macOS Notifications settings), no custom banner window. Refs: `activity/076`, `activity/074`, `activity/075`.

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

**Slack counterpart.** DESIGN.md 3.28 holds the look and placement; the Slack patterns behind it:

- Dock tile and Dock menu (kept): Slack's tray badge (red count for mentions); Dock menu has no Slack pattern. Refs: `activity/074`, `activity/075`.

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

**Slack counterpart.** DESIGN.md 3.29 holds the look and placement; the Slack patterns behind it:

- Menu bar (kept): Slack's keyboard model where it does not collide (Cmd-[ and Cmd-] back and forward; F6 cycles regions); no Slack menu bar captured. Refs: `message-actions/073`, `shell/057`.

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

**Slack counterpart.** DESIGN.md 3.30 holds the look and placement; the Slack patterns behind it:

- Composer prompts and Add Link sheet (restyled): Slack's link dialog (not captured) built from its modal template; failed-command local notice. Refs: `states/046`, `states/028`, `states/032`.
- Alerts and confirmations (catalogue) (restyled): Slack confirmation dialogs: question title, short body, quoted preview card, Cancel and red or green primary, checkbox gate for irreversible actions. Refs: `states/046`, `states/047`, `states/048`, `states/049`, `states/050`, `states/052`.
- Quit sheet (kept): No Slack pattern; Slack's connection-failure page lists fixes as numbered rows. Refs: `states/022`.
- Export Logs save panel (kept): No Slack pattern (system save panel).
- Report Message sheet (restyled): Slack confirmation dialog with the quoted message card. Refs: `states/046`, `message-actions/036`.
- Account departure consents and progress (restyled): Slack account security pages: sign out all sessions confirm and success, deactivate confirm with warning. Refs: `states/017`, `states/018`, `states/020`, `preferences/069`, `preferences/070`.
- Contact Server Support sheet (restyled): Slack details-sheet cards (label, value, action). Refs: `channel-management/021`, `channel-management/030`.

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

**Slack counterpart.** DESIGN.md 3.31 holds the look and placement; the Slack patterns behind it:

- Empty, loading and error states (catalogue) (restyled): Slack empty states (bottom-anchored channel intro, list-level empty states top-aligned, two-line tab empty states), skeletons, full-page failure. Refs: `states/063`, `states/066`, `states/069`, `states/070`, `states/071`, `states/072`.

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

**Slack counterpart.** DESIGN.md 3.32 holds the look and placement; the Slack patterns behind it:

- Accessibility shape (kept): Slack's focus rings (2 to 3 pt inset outline on rows, blue halo on controls), F6 region cycling, accessibility themes inform only. Refs: `visual-language/029`, `shell/057`, `message-actions/072`, `visual-language/019`, `preferences/049`.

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

Revision 2's check of the APIs and symbols this map named. DESIGN.md Appendix A holds the check of every API revision 3 uses.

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

Revision 2's questions, with their answers:

- **Q1 Vocabulary.** "Conversation" everywhere, "room" kept where Matrix users need it: settled, DESIGN.md [D14].
- **Q2 Communication notifications.** Do communication notifications work in Fabric's signed build without an
  embedded provisioning profile? Still open: W14.14's platform check answers it (DESIGN.md Appendix B item 7).
- **Q3 ⌘K.** The quick switcher lives in ⌘F's suggestions and ⌘K is Add Link: settled, DESIGN.md [D15].
- **Q4 ⌘E.** Edit Last Message in a conversation: settled, DESIGN.md [D16].
- **Q5 Typing notifications.** One "Send read receipts" checkbox controls both: settled, DESIGN.md [D17].
- **Q6 Details as inspector or popover.** Neither: a centred details sheet, a profile panel in the right card and a
  profile card popover, DESIGN.md [D7].
- **Q7 Timestamps.** Every name row shows its time, continuation rows on hover: settled, DESIGN.md [D19].
