# Fabric design spec

Status: binding for the implementation phase (wave 14, section 4). Nothing in
this document changes app code on `develop` by itself. The packages of section
4 implement it, and section 5 checks it.

This spec turns the two research notes into decisions:

- `docs/design/apple-design-language.md` (the language doc, cited as LANG §n)
  fixes what Messages on macOS 27 looks like and which API produces it.
- `docs/design/surface-map.md` (cited as MAP §n) lists every surface Fabric
  shows and how Matrix fits into the Messages model.

Where this spec and a research note disagree, this spec wins. Where the
owner's screenshots in `.build/design-refs/owner/` disagree with a value
marked [P] here, the screenshots win and the value is updated by the package
that owns its token (W14.1 for tokens). The owner's folder was empty when this
spec was written, so every [P] value comes from Apple's guide art or from
recall and is provisional. Values without [P] are decisions.

Tags used below:

| Tag | Meaning |
|-----|---------|
| [P] | Provisional: measured from Apple's guide art (LANG §0, [Art]) or recalled. Replace with the owner's screenshot value when it arrives. Tests assert the token, so changing the token is a one-line change. |
| [D n] | Refers to decision n in section 1.4. |
| [C n] | Refers to shared component n in section 2.11. |
| [S n] | Refers to surface spec n in section 3. The numbers match MAP's section numbers. |
| [CP1], [CP2] | The decision is confirmed or overturned at owner checkpoint 1 (direction, on prototypes) or 2 (final screenshots), section 5.7. |

Every AppKit and SwiftUI API named in this spec exists in MacOSX27.0.sdk.
Each was either typechecked by the language doc's probes (LANG appendix) or by
this spec's probe (`.build/design/probe/spec_check.swift` in the worktree, not
committed), compiled with `xcrun swiftc -typecheck -target
arm64-apple-macos27.0`. Every SF Symbol named was checked with
`NSImage(systemSymbolName:accessibilityDescription:)` on this Mac (macOS
27.0.1). Appendix A lists what the probe covers.

## 1. Principles

### 1.1 Fabric is Messages for Matrix

Fabric is the Messages app of macOS 27, built from public AppKit and SwiftUI
API, with Matrix in place of iMessage. Someone who uses Messages should find
every shared thing in the same place, with the same look, the same words and
the same keys. Matrix shows up only where Messages has no answer, and there it
uses Messages' visual language.

The principles are written so a test or the critic rubric (section 5.6) can
decide each one.

1. **Same window.** With one account and no spaces, the main window holds
   exactly what the Messages window holds, in the same places: an
   edge-to-edge sidebar with the Filter button, a search field, a grid of
   pinned avatars and conversation rows; a transcript that runs under
   floating glass controls (Compose at its leading edge, the title chip in
   the centre, Call at its trailing edge); a glass composer at the bottom.
   Checked by the toolbar and split-view assertions of [S3] and rubric item
   G1.
2. **Glass is for controls, never content.** Liquid Glass appears only on the
   controls listed in section 2.9. Bubbles, rows, cards, avatars and
   separators are never glass. Checked by `GlassAudit` (section 5.5).
3. **System components first.** Every control is a system control (toolbar
   items, split view items, `NSSearchField`, glass `NSButton`, `NSMenu`,
   `NSPopover`, `NSAlert`, SwiftUI `Form`). Fabric draws its own view only
   where section 2.11 names a component for it. Checked by `CustomViewAudit`.
4. **Silent when normal.** End-to-end encryption, sync, federation and
   delivery show nothing while they work. Only exceptions are drawn: an
   unencrypted conversation, a verified person, a changed identity, a message
   that did not go, a server that does not answer. Checked by rubric item G6
   on the healthy-room renders.
5. **Red is a promise.** Red (`systemRed`) means "this will not happen unless
   you act": a message that was not delivered, or a destructive button. It is
   never used for waiting, offline, federation trouble or warnings. Checked
   by `ColourAudit`.
6. **One mark per meaning.** Unread is a dot, a mention is "@", a muted
   conversation's unread is a hollow dot. The sidebar never shows a number.
   Unread counts appear only on the Dock badge, in the Filter menu's Unknown
   Senders item and in accessibility labels.
7. **Messages' words.** Where Messages has a string for the same thing,
   Fabric uses it: Delivered, Read, Not Delivered, Hide Alerts, Mark as
   Unread, Pin, Unknown Senders, Leave this Conversation, Edited, Reply. The
   visible noun is "conversation" [D14]. Checked by the string table test in
   W14.1.
8. **No hidden actions.** Every gesture, hover and click has a menu item, a
   key and a VoiceOver action (ES C102).
9. **Accessible by construction.** Under Increase Contrast every text and
   glyph pair meets WCAG AA; Reduce Transparency turns Fabric's own blurs
   opaque; Reduce Motion turns movement into fades; the transcript scales to
   250 percent; VoiceOver reads one element per message.
10. **No slower.** The design adds no main-thread work beyond the ES 1.10
    budgets. ES-B2 to ES-B6, ES-B8, ES-B11, ES-B13 and ES-B14 hold after
    every W14 package.

### 1.2 What stays identical to Messages

Window structure and chrome; the edge-to-edge sidebar; the search field at
the top of the sidebar; the pinned grid of up to nine large avatars; the
conversation row (avatar, bold name, time, two-line preview, unread dot);
swipe actions; the Filter button and its lists on ⌃⌘number; the title chip
that opens Details; the Compose and Call buttons; bubbles (shape, tail,
grouping, colours, sizes, maximum width); sender names above runs and avatars
beside their last bubble; date separators with a semibold day; the status line
under the newest own message; tapbacks; inline replies with a quoted outline
bubble and connector lines; the blurred thread overlay; the typing bubble; the
composer (plus button, capsule field, emoji button, Return sends, no send
button); the details panel (close and Edit buttons, large avatar and name,
round action buttons, tabs, grouped boxes, a member grid with Add); Messages'
keyboard shortcuts where Matrix has the action; context menus; Quick Look for
media; communication notifications.

### 1.3 What is tuned for Matrix, and why

| Matrix need | Tuning | Why it cannot be identical |
|-------------|--------|----------------------------|
| Spaces | Listed in the Filter menu; subspaces become collapsible list sections; a room's space is a small badge on its avatar in the All scope [S5] | Messages has no groups of conversations. The Filter menu is Messages' own place for "which conversations am I looking at". |
| Large and public rooms | Sender names above every run, never coloured; membership churn hidden or collapsed; mentions-only notifications by default; an "Unread Messages" caption and Go Up and "@" jump buttons [S8.2] | Messages groups are small. A 5,000-member room needs a way back to unread and to mentions. |
| Threads | `m.thread` opens in Messages' blurred reply overlay; rich replies show Messages' quoted outline bubble [S9] | Matrix has two reply kinds; Messages has one look that covers both. |
| Read receipts in groups | "Read by Alice, Bob and 12 others" under the newest own message, with a popover [S10] | Messages shows no receipts in groups; Matrix users rely on them. |
| Encryption | Green sent bubbles in rooms without end-to-end encryption [D3]; "Unencrypted Message" placeholder; identity-change cards; verification seals [S14] | Messages is always encrypted to other iMessage users. Its green bubble already means "not end-to-end encrypted", so Fabric reuses that meaning. |
| Device verification | Sheets in the Apple account-approval style [S14] | Messages' Contact Key Verification is an opt-in setting; Matrix cross-signing needs verification flows the user meets directly. |
| Unknown senders | Invites from strangers go to Unknown Senders with images and links hidden [S15] | Messages macOS 27 does exactly this for texts; Matrix invite spam needs the same filter. |
| Multiple accounts | An accounts section at the top of the Filter menu; one account per window [S19] | Messages has one account. |
| Federation and server errors | Inline, secondary text, never red unless a send failed [S21] | Messages has one service; Matrix has many servers. |
| Public room directory | A search sheet in the App Store list style [S16] | Messages has none. |
| Notices from bots, edits without a time limit, redaction | Messages' visuals for edit and unsend, a muted bubble for `m.notice` [S8.3] | Matrix semantics differ only in rules, not in look. |

Anything else that differs from Messages is a defect for the rubric.

### 1.4 Decisions

These settle the open questions of both research notes. Items marked [CP1]
are shown to the owner at checkpoint 1 with a prototype of each option where
one exists; the spec is implemented as written unless the owner overturns
them.

| # | Decision | Rationale | Confirm |
|---|----------|-----------|---------|
| D1 | The sidebar is the macOS 27 edge-to-edge sidebar, not the floating glass slab MAP §3 sketches. | macOS 27 changed it (LANG §1); `NSSplitViewItem(sidebarWithViewController:)` draws it. | |
| D2 | Sent bubbles take Messages' position gradient: light cyan near the top of the visible transcript, `systemBlue` near the composer (section 2.7). Flat bottom-stop blue is the fallback only if prototype check P5 or ES-B4 fails with the gradient. | Apple's macOS 27 art shows it and ChatKit defines the two stops (LANG §4.3). | [CP1] |
| D3 | Own messages in a room without end-to-end encryption use Messages' green bubble pair. Other people's bubbles stay grey. | Green already means "not end-to-end encrypted" to every Messages user. It marks the exception without a lock icon (principle 4). | [CP1] |
| D4 | Composer placeholder: "Message" in encrypted conversations, "Unencrypted Message" in others, "Reply" in a thread overlay. | Messages names the channel in the placeholder; Fabric names the one fact that differs. | [CP1] |
| D5 | Conversation rows are 78 pt with a 40 pt avatar and a two-line preview [P]. View > Use Compact Rows switches to 52 pt rows with a 32 pt avatar and one preview line. | Messages' measured row (LANG §2.1). Compact keeps ES's density setting for people with hundreds of rooms. | [CP1] |
| D6 | The title chip is a 36 pt avatar above a 26 pt glass capsule holding the name and `chevron.right` [P], centred over the transcript as a toolbar item. If the prototype shows a toolbar item cannot hold it, the fallback is one 28 pt capsule with a 20 pt avatar at its leading end. | Measured from the guide art: the chip spans about 9 to 68 pt below the window top, about the height of the 66 pt unified toolbar row the language doc's probe measured (LANG §2.2), so it may overhang by a few points. | prototype check P1 |
| D7 | Details is a trailing inspector that overlays the transcript. It opens from the title chip, ⌥⌘I and View > Show Details. There is no Details toolbar button. | Messages opens details from the chip (LANG §2.4). Inspector, not popover, because member lists can hold thousands. | [CP1] |
| D8 | Spaces live in the Filter menu (MAP §5 option D). No rail. | MAP §5. | [CP1] |
| D9 | Unread is a dot, a mention is "@", unread in a conversation with Hide Alerts on is a hollow dot. | MAP §4. | |
| D10 | `m.thread` opens Messages' overlay; `m.in_reply_to` shows the quoted outline bubble in the main transcript. ⌘R makes a rich reply; ⇧⌘R a thread reply; Reply on a thread root opens its thread. | MAP §9. | |
| D11 | Receipts show only as the status line under the newest own message. | MAP §10. | |
| D12 | Failed sends use Messages' Not Delivered pattern; red only for definitive failure. | MAP §12. | |
| D13 | Settings is a toolbar-pane window (Messages, Mail and the HIG settings page) whose panes are System Settings grouped forms. | MAP §24, LANG §12.1. | [CP1] |
| D14 | The visible noun is "conversation". "Room" stays only in Public Rooms, room addresses and Room Settings. | Messages' vocabulary (MAP Q1). | [CP1] |
| D15 | Search lives in the sidebar field. The ⌘K quick switcher becomes the field's Conversations suggestions on ⌘F. ⌘K becomes Format > Add Link. | Messages' ⌘F; Mail, Notes and Pages use ⌘K for links (MAP Q3). | [CP1] |
| D16 | ⌘E is Conversation > Edit Last Message, as in Messages. Use Selection for Find keeps its menu item without a key. | Messages' meaning wins inside a messaging app (MAP Q4). | [CP1] |
| D17 | One switch, "Send read receipts", also controls typing notifications. Its footer says so. | One privacy control, Messages' wording (MAP Q5). | [CP1] |
| D18 | A date separator appears at the first message of a day and before a message that follows a lull of 15 minutes or more. The lull is the named constant `TranscriptRules.lullInterval`, injectable for tests. | LANG §4.5. | [CP2] |
| D19 | A message's exact time is in its tooltip and accessibility label. View > Show Times puts every message's time beside its bubble, on the side away from the sender, in caption type. | Messages has a Show Times item (LANG §4.5); placement is [P]. | [CP2] |
| D20 | No hover bar. Reactions and replies come from Control-click (whose menu leads with a tapback palette), ⌘T, ⌘R, two-finger swipe and VoiceOver actions. The ES hover bar is removed. | Messages has no hover actions. C102 is met by the other paths. | [CP1] |
| D21 | Tapbacks: the six classic Matrix keys (❤️ 👍 👎 😂 ‼️ ❓) render as Fabric-drawn Messages-style glyph badges; any other key renders as its emoji or image. A stack shows up to three badges plus a total count when more people reacted [C9]. | Messages' look for small chats; counts for big rooms. | [CP2] |
| D22 | Display names are never coloured per person. Two people with the same name are told apart by the server part of the user ID in secondary text. | Messages uses one grey for every name; colour cannot carry identity for colour-blind users. | |
| D23 | People without a photo get a grey Contacts-style monogram; rooms without a photo get a colourful monogram picked from the room ID [C1]. | Messages and Contacts. | |
| D24 | In standard contrast, bubble colours match Messages exactly even where white text on cyan or green is below 4.5:1. Under Increase Contrast every bubble pair meets 4.5:1 (section 2.6). | The owner's basis is Messages; the system's own answer for people who need more contrast is Increase Contrast, which Fabric honours fully. | [CP1] |
| D25 | Compose sits at the leading edge of the transcript's toolbar section, as in Apple's art, not over the sidebar. | LANG §2.2 and the guide's main window image. | |
| D26 | Call is a menu toolbar item (`video`) with Video Call and Voice Call. While a call is live in the conversation it becomes a green prominent "Join" item. | FaceTime's own Join; one control. | |
| D27 | Health problems use three tiers: sidebar footer line, footer line with a button, card above the transcript (MAP §20). | Apple apps keep background state out of the content. | |
| D28 | Link previews are Fabric-drawn cards with Messages' rich-link anatomy, not `LPLinkView`. | ES needs every row height measured off the main thread; `LPLinkView` sizes itself on the main thread. | |
| D29 | The details panel is AppKit, not SwiftUI. | ES 1.8.1 puts surfaces that must be audited in process in AppKit; SwiftUI's accessibility tree is empty in process (ES E8). Settings, sign-in and other forms stay SwiftUI. | |
| D30 | Received avatars and sender names appear only in group conversations, never in one-to-one conversations. | Messages (LANG §4.4). | |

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
| `FabricSymbol` | The symbol table of section 2.8: role to SF Symbol name, configuration and rendering mode. |
| `FabricMotion` | Durations and springs of section 2.10 and their Reduce Motion substitutes. |
| `DisplayOptions` | The four accessibility display flags. Production reads `NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency`, `...IncreaseContrast`, `...ReduceMotion` and `...DifferentiateWithoutColor` and observes `NSWorkspace.accessibilityDisplayOptionsDidChangeNotification`. Tests and the render harness inject values. Only Fabric's own drawing reads it; system controls follow the real setting. |
| `TranscriptScale` | The transcript text scale: 0.85, 1.0, 1.15, 1.3, 1.5, 1.75, 2.0, 2.5. ⌘+ and ⌘− step it; Settings > General > Text size sets it. Default 1.0. It scales the transcript, the composer and the thread overlay only; the sidebar, toolbar and panels keep their sizes, as in Messages (LANG §6). |
| Components | `AvatarView`, `MonogramRenderer`, `UnreadMarkView`, `BubbleShape`, `BubbleLayer`, `TapbackClusterView`, `GlassCircleButton`, `GlassCapsuleField`, `GroupedBoxView`, `ContentCardView`, `StatusFooterView`, `SkeletonView`, and the SwiftUI `FabricEmptyState` wrapper over `ContentUnavailableView`. |

SwiftUI forms use the system's own styles (`.formStyle(.grouped)`), so they
need only the colour roles, which SwiftUI reads through `Color(nsColor:)`.

### 2.2 Typography

SF Pro throughout; no other family. macOS has no Dynamic Type, so sizes are
fixed except where they multiply by `TranscriptScale` (column "× s"). The text
styles on this Mac are Large Title 26, Title 1 22, Title 2 17, Title 3 15,
Headline 13 bold, Body 13, Callout 12, Subheadline 11, Footnote 10, Caption 1
10, Caption 2 10 medium (LANG §6), and `NSFont.preferredFont(forTextStyle:)`
returns them.

| Role | Size and weight | × s | Colour role | API |
|------|-----------------|-----|-------------|-----|
| `bubbleBody` | 13 regular | yes | `bubbleTextSent` or `bubbleTextReceived` | `NSFont.systemFont(ofSize: 13 * s)` |
| `bubbleEmojiOnly` | 39 regular (three times body), one to three emoji, no bubble | yes | | same, larger |
| `bubbleCode` | 12 regular monospaced | yes | bubble text | `NSFont.monospacedSystemFont(ofSize: 12 * s, weight: .regular)` |
| `quoteText` (quoted original of a reply) | 12 regular, two lines | yes | `replyQuoteTextOwn` or `replyQuoteTextOther` | `systemFont(ofSize: 12 * s)` |
| `senderName` | 11 regular | yes | `secondaryLabel` | `systemFont(ofSize: 11 * s)` |
| `separatorDay` / `separatorTime` | 11 semibold / 11 regular, one line | yes | `secondaryLabel` | two runs in one attributed string |
| `statusLine` | 11 regular | yes | `statusText`, `statusInteractive` or `failure` | `systemFont(ofSize: 11 * s)` |
| `systemEvent` | 11 regular, names semibold, two lines at most | yes | `secondaryLabel` | |
| `replyCount` ("5 Replies") | 11 semibold | yes | `statusInteractive` | |
| `tapbackCount` | 11 semibold, monospaced digits | yes | `bubbleTextReceived` | `monospacedDigitSystemFont(ofSize: 11 * s, weight: .semibold)` |
| `composerText` | 13 regular | yes | `labelColor`; placeholder `placeholderTextColor` | ES's `ComposerTypography` gets its size from here |
| `rowName` | 13 bold, one line | no | `labelColor` | `preferredFont(forTextStyle: .headline)` |
| `rowPreview` | 12 regular, two lines (one in compact rows) | no | `secondaryLabel` | `preferredFont(forTextStyle: .callout)`, `maximumNumberOfLines = 2`, `lineBreakMode = .byTruncatingTail` |
| `rowTime` | 12 regular, monospaced digits | no | `secondaryLabel` | `monospacedDigitSystemFont(ofSize: 12, weight: .regular)` |
| `pinnedName` | 11 regular, one line, centred | no | `labelColor`, white when selected | `systemFont(ofSize: 11)` |
| `sidebarSection` | 11 semibold | no | `secondaryLabel` | system group-row style |
| `footerLine` | 11 regular, two lines at most | no | `secondaryLabel` | |
| `titleChipName` | 13 bold | no | `labelColor` | `preferredFont(forTextStyle: .headline)` |
| `detailsTitle` | 22 bold | no | `labelColor` | `systemFont(ofSize: 22, weight: .bold)` |
| `detailsSubtitle` | 12 regular | no | `secondaryLabel` | callout |
| `boxRow` | 13 regular | no | `labelColor`; actions `controlAccentColor`; destructive `failure` | body |
| `introName` (room intro) | 17 semibold | no | `labelColor` | title 2 |
| `introBody` | 12 regular, centred, three lines | no | `secondaryLabel` | callout |
| `cardTitle` / `cardBody` | 13 semibold / 12 regular | no | `labelColor` / `secondaryLabel` | |
| `setupTitle` | 26 bold | no | `labelColor` | `.font(.largeTitle.bold())` |
| `setupBody` | 13 regular, centred | no | `secondaryLabel` | `.font(.body)` |
| `monogram` | 40 percent of the avatar diameter, semibold, rounded design | no | white | `NSFontDescriptor.withDesign(.rounded)` |
| `sasEmojiName` | 11 regular | no | `secondaryLabel` | |
| `recoveryKey` | 15 regular monospaced | no | `labelColor` | `monospacedSystemFont(ofSize: 15, weight: .regular)` |

Rules: Regular, Semibold and Bold only (no Light or thinner). Bold marks
names and the day word; semibold marks emphasis inside secondary text. Never
italic except for emotes, "Message deleted" and decryption placeholders.

### 2.3 Spacing

General spacing uses a 4 pt grid, with 2 and 6 for tight spots. The
transcript keeps Messages' measured values (3, 7 and 14) where they fall off
that grid. Tokens marked × s scale with `TranscriptScale`.

| Token | Value | × s | Use |
|-------|-------|-----|-----|
| `space2`, `space4`, `space6`, `space8`, `space12`, `space16`, `space20`, `space24`, `space32` | as named | no | general |
| `transcriptMargin` | 14 | no | from the transcript edge to the tail zone, each side |
| `tailZone` | 6 | yes | reserved on the sender side of every bubble; the last bubble's tail fills it |
| `bubbleInsetH` / `bubbleInsetV` | 12 / 7 | yes | text inside a bubble |
| `avatarToBubble` | 7 | no | from the 28 pt transcript avatar to the tail zone |
| `groupInnerGap` | 3 | yes | between bubbles of one run |
| `groupGap` | 10 | yes | between runs [P: LANG says 8 to 12] |
| `nameToBubble` | 2 | yes | sender name baseline block to the first bubble |
| `separatorAbove` / `separatorBelow` | 12 / 6 | yes | around a date separator |
| `statusAbove` | 2 | yes | bubble bottom to status line |
| `tapbackHeadroom` | 16 | yes | extra space above a bubble that has reactions, so the badges (18 pt above the bubble top) never cover the bubble above, even after a 3 pt run gap |
| `composerMargin` | 12 | no | composer to the transcript's sides and bottom |
| `composerGap` | 8 | no | between plus, field and emoji; also the glass container's `spacing` |
| `sidebarInset` | 10 | no | search field and pinned grid to the sidebar edges [P] |
| `rowAvatarLeading` | 28 | no | sidebar edge to the row avatar; the unread gutter is inside it |
| `rowAvatarToText` | 6 | no | avatar to the name column [P] |
| `rowTrailing` | 20 | no | time and separator end to the sidebar's trailing edge |
| `panelInset` | 16 | no | details panel content to its edges |
| `formWidth` | 600 | no | settings pane content width |

Bubble edges, worked out at s = 1:

- One-to-one received: body starts at 14 + 6 = 20 pt from the leading edge.
- Group received: 14 margin + 28 avatar + 7 gap + 6 tail zone = 55 pt.
- Sent: body ends 20 pt before the trailing edge.
- Maximum bubble width (body, without tail zone): `min(0.6 × transcriptWidth, 440 × s)`. At the guide's 695 pt transcript that gives 417 pt, against Messages' measured 415 pt (LANG §2.5). Extra width on wide windows becomes margin on the side opposite the sender.
- Media bubbles: width `min(maxBubbleWidth, 320 × s)`, height from the media's reserved aspect (ES 1.5.5) clamped to 120 to 360 × s.

### 2.4 Corner radii

| Token | Value | Use |
|-------|-------|-----|
| `bubbleRadius` | `min(15 × s, height / 2)`, continuous corners | text and media bubbles; one-line bubbles become capsules |
| `glassFieldRadius` | `min(height / 2, 16)` | the composer field as it grows |
| `cardRadius` | 12, continuous | content cards [C20] |
| `boxRadius` | `.containerConcentric(12)` via `NSView.cornerConfiguration` | grouped boxes in the details panel |
| `pinSelectionRadius` | 6 [P] | the selected pinned tile |
| `thumbRadius` | 8 | attachment chips and media thumbnails in panels |
| `selfViewRadius` | 12 | the call window's self view |
| `codeRadius` | 6 | code blocks and inline code backgrounds |
| Window, menus, popovers, sheets, alerts, toolbar glass | system | never set by Fabric |

### 2.5 Sizes and row heights

| Token | Value | Notes |
|-------|-------|-------|
| `windowDefault` / `windowMinimum` | 1100 × 720 / 760 × 480 | frame autosaved (ES 1.8.10) |
| `sidebarWidth` | 310 default [P], 220 to 420 in the normal layout, 96 in the narrow layout | below 220 the sidebar snaps to 96 [S4] |
| `contentMinimum` | 400 | the transcript's minimum width |
| `inspectorWidth` | 300 default [P], 280 to 380 | |
| `toolbarButton` | system (about 36) | toolbar items take the system's glass circle; Fabric sets only the image |
| `composerControl` | 32 | plus and emoji circles, one-line field height [P] |
| `composerMaxLines` | 8 | then the field scrolls |
| `rowHeight` | 78 standard, 52 compact [D5] | fixed, so `heightOfRow` stays a constant (ES 1.8.4) |
| `rowAvatar` | 40 standard, 32 compact | |
| `narrowRowHeight` | 86 | 40 pt avatar over a one-line truncated name |
| `pinnedColumns` | 3 | |
| `pinnedAvatar` | `min(71, cellWidth − 26)` where `cellWidth = (sidebarWidth − 2 × 8) / 3` [P] | 71 at the default width |
| `pinnedCellHeight` | `pinnedAvatar + 39` | 110 at the default width |
| `pinnedMax` | 9 | Messages' limit; further favourites list as rows with `pin.fill` |
| `transcriptAvatar` | 28 | group conversations only [D30] |
| `titleChipAvatar` / `titleChipHeight` | 36 / 26 [P] | [D6] |
| `detailsAvatar` | 64 | |
| `detailsActionCircle` | 36 | |
| `memberGridAvatar` | 56 [P] | LANG measured about 70 in art; 56 keeps nine members in one screen of a 300 pt panel |
| `memberRow` | 44 | full member list |
| `introAvatar` | 64 | room intro [C23] |
| `tapbackBadge` | 24 circle in a 29 × 29 box with the tail | |
| `unreadDot` | 10 | |
| `avatarBadge` | 40 percent of the avatar, minimum 12, 2 pt ring | |
| `floatingButton` | 32 | Go Up, "@" jump |
| `callControl` | 44 | |
| `callSelfView` | 200 × 125 | |

### 2.6 Colour roles

System colours are named by their AppKit names. Fabric's own colours carry
four values: light, dark, high-contrast light (HC light) and high-contrast dark
(HC dark). "Black 8%" means black at 8 percent alpha.

| Role | Light | Dark | HC light | HC dark | Notes |
|------|-------|------|----------|---------|-------|
| `transcriptBackground` | `textBackgroundColor` | same | same | same | #FFFFFF and #1E1E1E on this Mac |
| `bubbleSentTop` | #5AC8FA | #409CFF | #0071EB | #0069DB | ChatKit `CKBlueBalloonColor0` values, defined as Fabric's own colours |
| `bubbleSentBottom` | #0088FF | #0091FF | #0040DD | #0040DD | equals `systemBlue` in light and dark |
| `bubblePlainTop` | #53E678 | #30DB5B | #00882D | #007D29 | green, rooms without E2EE [D3] |
| `bubblePlainBottom` | #34C759 | #34C759 | #006923 | #006923 | equals `systemGreen` in light |
| `bubbleReceived` | #E9E9EB | #3A3A3C [P] | #D8D8DC | #48484A | light from the art; dark from recall, first item for the owner's screenshots |
| `bubbleReceivedEdge` | clear | clear | black 38% | white 46% | 1 pt stroke, Increase Contrast only |
| `bubbleTextSent` | white | white | white | white | |
| `bubbleTextReceived` | `labelColor` | same | same | same | |
| `bubbleLinkSent` | white, underlined | same | same | same | |
| `bubbleLinkReceived` | `linkColor`, underlined | same | same | same | |
| `bubbleSelected` | black 15% overlay | white 15% | black 25% | white 25% | selected message |
| `bubblePending` | the bubble at 60% opacity | same | 80% | 80% | only after 2 s of waiting [S12] |
| `codeBackgroundReceived` | `quaternarySystemFill` | same | `tertiarySystemFill` | same | |
| `codeBackgroundSent` | white 18% | white 18% | white 25% | white 25% | |
| `replyQuoteStrokeOwn` / `replyQuoteTextOwn` | #0088FF / #0088FF at 80% | #0091FF / same | #0040DD / #1E6EF4 | #0040DD / #5CB8FF | ChatKit reply blue values |
| `replyQuoteStrokeOther` / `replyQuoteTextOther` | black 20% / black 44% | white 22% / white 44% | black 50% / black 74% | white 52% / white 74% | |
| `replyLine` | black 8% | white 16% | black 38% | white 46% | thread connectors |
| `statusText` | `secondaryLabelColor` | same | same | same | |
| `statusInteractive` | `controlAccentColor` | same | same | same | "5 Replies", "Edited", "Read by…" |
| `failure` | `systemRed` | same | same | same | principle 5 |
| `unread` | `controlAccentColor` | same | same | same | dot, "@", hollow dot |
| `separator` | `separatorColor` | same | same | same | |
| `pinSelection` | `selectedContentBackgroundColor`; `unemphasizedSelectedContentBackgroundColor` when the window is not key | same | same | same | |
| `tapbackOwn` | the room's own-bubble fill (sent or plain) at the badge's position | same | same | same | glyph white |
| `tapbackOther` | `bubbleReceived` | same | same | same | |
| `tapbackHeart` | #FA5E96 | #FA5E96 | #D30F5E | #FF7AAE | heart glyph on grey badges |
| `tapbackGlyph` | `secondaryLabelColor` [P] | same | `labelColor` | `labelColor` | the other classic glyphs on grey |
| `cardFill` | `quaternarySystemFill` | same | `tertiarySystemFill` | same | content cards |
| `boxFill` | `quaternarySystemFill` | same | `tertiarySystemFill` | same | details panel boxes and action circles |
| `overlayTint` | white 60% | black 40% | white 80% | black 60% | thread overlay over the blur |
| `overlayOpaque` | `windowBackgroundColor` | same | same | same | thread overlay under Reduce Transparency |
| `searchFlash` | #FCD77B at 60% | #FCD77B at 45% | same | same | a message reached from search or a link, 1 s |
| `skeleton` | `quaternarySystemFill` | same | `tertiarySystemFill` | same | |
| `mediaDim` | black 35% | black 35% | black 50% | black 50% | under clear glass over bright video (HIG materials) |
| `callEnd` | `systemRed` | same | same | same | the End button |

Avatar palette (rooms without a photo): `systemBlue`, `systemPurple`,
`systemPink`, `systemOrange`, `systemGreen`, `systemTeal`, `systemIndigo`,
`systemBrown`. The circle is a vertical gradient from the hue blended 30
percent with white (`blended(withFraction: 0.3, of: .white)`) at the top to
the hue at the bottom. People without a photo use `systemGray` the same way
[D23].

Contrast rules, checked by W14.1's `textPairsMeetContrast` for every pair of a
text role and the background role it sits on, in all four appearances:

- Text under 18 pt regular or 14 pt bold needs 4.5:1; larger text, glyphs that
  carry meaning (unread dot, "@", status symbols, toolbar symbols) and focus
  rings need 3:1.
- In standard contrast the sent and plain bubble pairs are exempt [D24]:
  white on `bubbleSentTop` light is about 1.9:1, on `bubbleSentBottom` about
  3.5:1, on `bubblePlainBottom` about 2.2:1. The test asserts the exemption
  list is exactly these four roles.
- In HC light and HC dark there is no exemption: white on #0071EB is 4.6:1,
  on #0040DD 7.5:1, on #0069DB 5.2:1, on #00882D and #006923 above 4.5:1.

### 2.7 The sent-bubble gradient

`BubblePalette.fill(at t: CGFloat, kind: .sent | .plain, appearance:)` returns
the colour at position t, where t = 0 is the top of the transcript's visible
rect and t = 1 its bottom. It interpolates the top and bottom stops of the
current appearance component-wise in sRGB, which is how `CAGradientLayer`
interpolates.

For each visible sent bubble with frame F in the document view:

```
top    = clipView.documentVisibleRect.minY            (flipped document coordinates)
height = clipView.documentVisibleRect.height
tTop    = clamp((F.minY - top) / height, 0, 1)
tBottom = clamp((F.maxY - top) / height, 0, 1)
bubble.gradient.colors = [fill(tTop), fill(tBottom)]
```

So a tall photo or a long message shows the slight change across its own
height, as Messages does, and a one-line bubble is nearly flat.

- The fill layer is a `CAGradientLayer` masked by the bubble's `CAShapeLayer`.
  Its colours change inside `CATransaction.setDisableActions(true)`, so
  scrolling never animates them.
- The clip view posts `NSView.boundsDidChangeNotification`
  (`postsBoundsChangedNotifications = true`). The transcript marks the
  gradient dirty and asks ES's `FrameScheduler` for one frame; the recolour
  runs once per frame for the visible rows only, and never while nothing
  scrolls (ES-B11).
- The tapback badge of an own reaction uses `fill(at:)` of its own centre.
- Under Increase Contrast the HC stops apply. Reduce Transparency changes
  nothing here.
- The fallback of D2 replaces `fill(at:)` with the bottom stop; nothing else
  changes.

### 2.8 Symbols

Every symbol is an SF Symbol from the system; Fabric ships no icon images
besides its app icon. The table extends LANG §9 with the Matrix additions.

| Job | Symbol | Where |
|-----|--------|-------|
| Compose | `square.and.pencil` | toolbar |
| Filter | `line.3.horizontal.decrease` | toolbar over the sidebar |
| Search | `magnifyingglass` | search field, details action |
| Show sidebar | `sidebar.left` | toolbar while the sidebar is collapsed |
| Call, video call | `phone.fill`, `video`, `video.fill` | toolbar, details actions |
| Details chevron | `chevron.right` | title chip |
| Composer add, emoji, record | `plus`, `face.smiling`, `waveform` | composer |
| Go Up, jump to latest | `chevron.up`, `arrow.down` | floating buttons |
| Mention jump, mention mark | `at` | floating button, sidebar gutter |
| Mark as Unread, Hide Alerts | `message.badge.filled.fill`, `bell.slash.fill`; `bell.slash` beside a muted row | swipe actions, rows |
| Pin | `pin`, `pin.slash`, `pin.fill` | menus, rows beyond nine pins |
| Reply, forward, undo send, edit | `arrowshape.turn.up.left`, `arrowshape.turn.up.right`, `arrow.uturn.backward`, `pencil` | context menus |
| Copy, delete, share | `document.on.document`, `trash`, `square.and.arrow.up` | menus |
| Close | `xmark` | details panel, sheets |
| Not delivered | `exclamationmark.circle.fill`, palette white on `systemRed` | transcript, rows |
| Warning, degraded | `exclamationmark.triangle.fill`, multicolour | footer, cards |
| Verified | `checkmark.seal.fill` in `controlAccentColor` | names, member rows |
| Unencrypted, encrypted | `lock.open`, `lock.fill` | details, room intro |
| Waiting for keys, undecryptable | `lock.circle.dotted`, `lock.slash` | decryption bubbles |
| Authenticity warning | `exclamationmark.shield` | beside a bubble |
| Tapbacks | `heart.fill`, `hand.thumbsup.fill`, `hand.thumbsdown.fill`, `exclamationmark.2`, `questionmark`; "HA HA" is two lines of SF Pro Rounded heavy text | badges |
| Polls, location, attachment, more | `chart.bar.xaxis`, `location.fill`, `paperclip`, `ellipsis` | composer menu, bubbles |
| Empty conversation | `bubble.left.and.bubble.right` | empty state |
| Store unavailable | `externaldrive.badge.exclamationmark` | empty state |
| Offline | `wifi.slash` | footer |
| Devices | `laptopcomputer`, `desktopcomputer`, `iphone` | device list |
| Settings panes | `gearshape`, `at`, `bell.badge`, `lock.shield`, `photo.on.rectangle`, `video`, `internaldrive`, `ellipsis.circle` | settings toolbar |
| Call controls | `mic.fill`, `mic.slash.fill`, `video.fill`, `video.slash.fill`, `rectangle.on.rectangle`, `ellipsis`, `xmark`, `phone.down.fill` | call window |
| Invite people | `person.crop.circle.badge.plus` | details member grid "Add" |
| QR | `qrcode`, `qrcode.viewfinder` | device grant, verification |
| Recovery key | `key.fill` | security sheets |
| Retry | `arrow.clockwise` | inline errors |

Rendering rules (LANG §9): template monochrome on glass and in toolbars; no
borders on toolbar symbols (the system draws the circle); hierarchical in
lists (`NSImage.SymbolConfiguration(hierarchicalColor:)`); palette or
multicolour for status; symbol size and weight match the adjacent text with
`SymbolConfiguration(pointSize:weight:scale:)`. Menus on macOS 27 hide item
images by default (`NSMenuItem.preferredImageVisibility`); Fabric sets
`.visible` only for whole groups that need images: the accounts and spaces
sections of the Filter menu (their avatars) and the tapback palette.

### 2.9 Glass and materials

Three layers, back to front (LANG §3.2): content (transcript, list contents),
structural material (the system sidebar), floating controls (glass).

| Element | Glass | API |
|---------|-------|-----|
| Toolbar items: Filter, Compose, Call, Show Sidebar | system | plain `NSToolbarItem` with an SF Symbol `image`, `isBordered = true`; `NSMenuToolbarItem` for Filter and Call; Fabric draws no background |
| Join (live call) | system, tinted | `NSToolbarItem.style = .prominent`, `backgroundTintColor = .systemGreen` |
| Title chip capsule | glass | `NSButton`, `bezelStyle = .glass`, `borderShape = .capsule` inside a custom toolbar item view [C16] |
| Sidebar search field | system | `NSSearchField`, `borderShape = .capsule`, in a top-aligned split-item accessory |
| Search filter chips | glass | `NSButton` push-on-push-off, `bezelStyle = .glass`, `borderShape = .capsule`, `controlSize = .small` |
| Composer: plus, field, emoji | glass, one group | `NSGlassEffectContainerView` (`spacing = 8`) holding three `NSGlassEffectView`s with `effectIsInteractive = true` [C13] |
| Floating jump buttons | glass | `NSGlassEffectView` circle or capsule with a borderless `NSButton` inside [C15] |
| Tapback picker (⌘T) | glass | `NSGlassEffectView` capsule in a borderless non-activating child `NSPanel` [C9] |
| Details panel close and Edit | glass | `NSButton` `.glass`, `.circle` and `.capsule` |
| Details tabs | system | `NSSegmentedControl`, `role = .tabs`, `borderShape = .capsule` |
| Call controls, title capsule over video | clear glass | `NSGlassEffectView.style = .clear`, with `mediaDim` behind when the video is bright |
| Invite and preview action bar | glass | the composer's container, holding buttons instead of a field [C14] |
| Menus, popovers, sheets, alerts, the sidebar, the inspector | system | Fabric sets nothing |

Never glass: bubbles, rows, the pinned grid, cards, status lines, separators,
avatars, the room intro, empty states, footer lines, forms.

Rules:

- Neighbouring glass that belongs together shares one
  `NSGlassEffectContainerView`. Only the `contentView` of an
  `NSGlassEffectView` holds subviews (the header's warning).
- No `NSVisualEffectView` behind or inside glass, no custom shadows on glass,
  no tint on glass except the Join item and the call End button.
- The only Fabric-drawn blur is the thread overlay's: an
  `NSVisualEffectView` with `blendingMode = .withinWindow`, `material =
  .contentBackground`, `state = .active`, under an `overlayTint` layer. Under
  Reduce Transparency it is replaced by `overlayOpaque`.
- The 27 glass slider needs nothing from Fabric; W14.14 checks both ends at
  checkpoint 2 on the real screen.

### 2.10 Motion

| Token | Value | Use |
|-------|-------|-----|
| `quick` | 0.15 s ease in ease out | crossfades, status text changes |
| `standard` | 0.25 s ease in ease out | panels, overlays, row inserts (the `NSAnimationContext` default) |
| `bubbleSpring` | `CASpringAnimation` mass 1, stiffness 300, damping 25 | send (rise from the composer) and receive (scale from 0.9 and fade) |
| `tapbackSpring` | mass 1, stiffness 400, damping 18, from scale 0.6 | badge pop |
| `typingCycle` | 1.2 s; three dots at phase 0, 0.2, 0.4 s; opacity 0.35 to 1, scale 0.85 to 1 | typing bubble |
| `overlayRise` | 12 pt rise plus fade, `standard` | thread overlay content |
| `controlsHide` | 3 s pointer idle, then fade `standard` | call controls |

Reduce Motion (`DisplayOptions.reduceMotion`): every move, scale and spring
becomes an opacity fade of `quick`; the typing dots hold still at 60 percent
opacity; blur appears without animation; send keeps the scroll to the new
bubble but without the rise. Fabric never animates a layer outside the
visible bounds (ES-B11). A test records `animationKeys()` of the affected
layers and asserts only `opacity` keys under Reduce Motion (section 5.5).

### 2.11 Shared components

Each component lists its anatomy, metrics, states, API and the checks that
prove it. "Owner" is the package that builds it; others reuse it unchanged.

#### C1 Avatar and monogram (owner W14.1)

- A circle at one of the sizes 16, 20, 28, 32, 36, 40, 56, 64 or the pinned
  size. `AvatarView` is a layer-backed `NSView` with `cornerRadius =
  diameter / 2`, `masksToBounds = true` and an image layer.
- Images come from ES's `MediaRepository`: the 32 or 96 crop up to 40 pt; for
  48 pt and above the 320 × 240 scaled thumbnail, centre-cropped to a square
  (an ES 1.2.6 locator request, CR-W14-9). Offline, the cached image or the
  monogram; never an empty circle.
- Monogram initials: up to two letters, the first letter of each of the first
  two words of the display name, skipping leading punctuation and "@"; for a
  bare user ID, the first letter of the localpart; uppercased with the user's
  locale. A name that starts with an emoji shows that emoji alone. No name at
  all: `person.fill` for a person, `person.2.fill` for a room, white, 45
  percent of the diameter.
- Colour: people `systemGray` gradient; rooms one of the eight palette hues,
  index = FNV-1a 64 of the room ID's UTF-8 bytes modulo 8, so a room keeps its
  colour on every Mac.
- Badge: a smaller circle at the bottom trailing edge, 40 percent of the
  diameter (at least 12), on a 2 pt ring of the background it sits on (the
  caller passes the background role). Used for a room's space, a server
  notice's `checkmark.seal.fill`, and account avatars in the Filter menu.
- Accessibility: decorative (no element) unless it is a button.
- Checks: `monogramInitialsFollowTheRules` (a table of 30 names including
  emoji, RTL, CJK and user IDs), `roomMonogramColourIsStableAcrossRuns`,
  `largeAvatarsRequestTheScaledThumbnail`, gallery render of every size in
  four appearances.

#### C2 Pinned-avatar grid (owner W14.4)

- The first section of the sidebar list: an `NSCollectionView` with an
  `NSCollectionViewFlowLayout`, three columns, `pinnedAvatar` circles with
  the name centred under each in `pinnedName` type.
- Selection: a `pinSelectionRadius` rounded tile filling the cell inset by
  4.5 pt each side, in `pinSelection`; the name turns white.
- Activity [P]: unread dot (or "@") at the avatar's top leading edge on a 2 pt
  ring; while someone types, a small typing bubble [C12] sits above the
  avatar's top trailing edge.
- Up to nine. Drag to the grid pins (adds `m.favourite` with the drop
  position as `order`), drag out unpins, drag inside reorders. ⌘1 to ⌘9 open
  them in grid order.
- In a space scope the grid shows that space's favourites only.
- Checks: geometry at sidebar widths 220, 310 and 420; drag pin and unpin
  through `NSDraggingDestination` in process; the grid is one accessibility
  list whose items read "Pinned, Alice, unread".

#### C3 Unread marks (owner W14.1)

- Dot: a 10 pt filled circle in `unread`. Mention: the `at` symbol at 12 pt
  semibold in `unread`. Muted unread: a 10 pt circle stroked 1.5 pt in
  `unread`.
- In a row it is centred in the 28 pt leading gutter, vertically centred on
  the avatar. On a selected row it takes the row's emphasised text colour
  (white).
- Differentiate Without Color needs nothing more: the three marks differ in
  shape.
- Checks: rendering of the three marks in four appearances; contrast 3:1
  against the sidebar fallback colour and the selection colour.

#### C4 Conversation row (owner W14.4)

```
 ┌──────────────────────────────────────────────────────────────┐
 │ ●  (avatar 40)  Weekend Climbing  🔕            9:12 AM      │   name 13 bold, time 12
 │                 Sam: bring the extra rope for the second     │   preview 12, two lines
 │                 pitch                                        │
 │                 ──────────────────────────────────────────── │   hairline from the text column
 └──────────────────────────────────────────────────────────────┘
   gutter 28        text column at 74                 20 to the edge
```

- Fixed height (`rowHeight`). Name line: name (one line, tail truncation),
  then `bell.slash` at 11 pt in `tertiaryLabelColor` when Hide Alerts is on,
  then the time trailing on the name's baseline. Preview: two lines; group
  previews start with the sender's first name and a colon.
- Time text: the time today; "Yesterday"; the weekday name within the last
  six days; then a short numeric date. Formatted in FabricPresentation by
  `RelativeTimeStyle.listTime` (W14.1).
- Separator: a hairline in `separator` from the text column to `rowTrailing`,
  hidden on the selected row and the row above it.
- Variants of the preview line: typing (a small typing bubble [C12] in place
  of the text), failed (`exclamationmark.circle.fill` and "Not Delivered" in
  `failure`), queued after 2 s ("Sending…" in secondary), invite ("Sam
  invited you"), degraded (the last good preview, plus
  `exclamationmark.triangle.fill` after the time with a tooltip, ES C88).
- Space badge: in scope All, a room that belongs to exactly one top-level
  space shows that space's avatar as a [C1] badge.
- Pinned beyond nine: `pin.fill` at 10 pt after the name.
- Selection: the source list's own selection; labels on `labelColor` and
  `secondaryLabelColor` turn white through `NSTableCellView.backgroundStyle`.
- Compact variant [D5]: 52 pt, 32 pt avatar, one preview line, same gutter.
- Narrow variant: 96 pt sidebar, the avatar centred over a one-line name in
  11 pt, the unread mark at the avatar's top leading edge.
- Accessibility: one element per row, label "Weekend Climbing, unread, 1
  mention, Sam: bring the extra rope for the second pitch, 9:12 AM"; counts
  from DC appear here only ("3 unread, 1 mention").
- Checks: geometry of all three variants; text truncation never clips the
  time; label format; render of every preview variant.

#### C5 Bubble (owner W14.1, used by W14.5)

- Shape: `BubbleShape.path(body:side:tail:scale:)` builds an `NSBezierPath`
  (then `cgPath`) for a rounded rectangle with continuous corners of
  `bubbleRadius`, plus, when `tail == true`, a hook on the bottom corner of
  the sender's side that fills the `tailZone`: received bubbles at the bottom
  leading corner, sent at the bottom trailing corner, mirrored under a
  right-to-left layout. The tail rises at most 10 × s from the bottom and its
  tip is the only cusp. The control points are frozen in code from the
  prototype (W14.1) and tested against stored points.
- Run position: `single`, `first`, `middle`, `last`. Only `single` and `last`
  have a tail. Radius and insets do not change with the position.
- Size: text measured off the main thread at `maxBubbleWidth − 2 ×
  bubbleInsetH` by ES's `TimelineTextLayout`; the bubble is the text size plus
  insets. A one-line bubble is 16 + 2 × 7 = 30 pt at s = 1 [P]. Minimum width
  is the height (a short "k" is a circle).
- Fill: sent gradient (section 2.7), plain gradient [D3], or `bubbleReceived`.
  Increase Contrast adds the `bubbleReceivedEdge` stroke to received bubbles.
- Layers: `BubbleLayer` (a `CALayer` subclass) with a `CAGradientLayer` fill
  masked by a `CAShapeLayer`; the text view sits above. Path cached by (size,
  side, tail, scale).
- Selection: `bubbleSelected` overlay; keyboard focus draws the system focus
  ring around the bubble path (`focusRingType`, `drawFocusRingMask()`).
- Variants: `stroked` (outline only, 1 pt, used for quotes and "Message
  deleted"), `media` (the image clipped to the shape, no insets, tail
  included), `bare` (no bubble: emoji-only and stickers).
- Checks: `oneLineBubbleIsThirtyPointsAtDefaultScale`, `onlyTheLastBubbleOfARunHasATail`,
  `bubbleWidthNeverExceedsTheMaximum`, `rightToLeftMirrorsSides`,
  `tailPathMatchesFrozenPoints`, render gallery of every variant, side, scale
  1.0 and 2.0, four appearances.

#### C6 Content inside bubbles (owner W14.5)

- Text: ES's `MessageTextView` draws the prepared text. Mentions are bold in
  the bubble's text colour; a mention of you is bold too and adds nothing else
  (principle 4); `@room` the same.
- Links: underlined, `bubbleLinkSent` or `bubbleLinkReceived`, pointing-hand
  cursor.
- Inline code: `bubbleCode` on a `codeRadius` background (`codeBackground*`).
  Code blocks: the same, full bubble width, wrapping; blocks longer than 15
  lines show the first 15 and a "Show More" link in `statusInteractive`.
- Quotes: a 2 pt bar in the text colour at 40 percent, 8 pt indent.
- Lists: hanging indent of 16 pt; headings bold at 1.15 times body.
- Spoilers: a rounded fill in the text colour until clicked (ES).
- Emotes: italic "Alice waves" in the sender's bubble.
- Notices (`m.notice`): received bubble with the text in `secondaryLabel`.
- Emoji-only (one to three emoji, nothing else): `bare`, `bubbleEmojiOnly`.
- Images and video: `media` bubble; video adds a 44 pt circle of black 40
  percent with `play.fill` in white and a duration capsule at the bottom
  trailing corner. Upload progress: a 3 pt determinate bar inside the bottom
  of the media, `NSProgressIndicator` `.bar`.
- Stickers: `bare`, up to 160 pt.
- Files: a bubble with the file type's icon (`NSWorkspace.shared.icon(for:)`,
  32 pt), the name in 13 semibold with middle truncation and the size in 11
  secondary.
- Audio: a bubble with a 24 pt play button, a waveform of 2 pt bars with 2 pt
  gaps, the duration in 11 pt.
- Location: a bubble with `location.fill`, the description, and "Open in
  Maps". No map snapshot, so no request leaves for a third party.
- Polls: a bubble with the question in 13 semibold, one row per option with a
  check circle, a share bar and a count; "Vote" closes on click.
- Link previews (unencrypted rooms only, ES 1.5.8) [D28]: a card in the
  bubble's shape and tail under the message: the image across the top
  (aspect 1.91:1, at most 180 pt high), a footer in the bubble's fill darkened
  by 4 percent with the title in 13 semibold (two lines) and the site name in
  11 secondary.
- Checks: render of each kind in the corpus; heights measured off the main
  thread (ES-B8 holds).

#### C7 Date separator (owner W14.1 formatting, W14.5 placement)

- Centred, one line, `separatorDay` plus `separatorTime`: "**Today** 12:39
  AM", "**Yesterday** 10:12 AM", "**Tuesday** 9:41 AM", "**Wed, Aug 14**
  9:41 AM", "**Aug 14, 2025** 9:41 AM".
- Placed before the first message of each local calendar day and before any
  message that follows a lull of `TranscriptRules.lullInterval` (15 minutes)
  [D18]. It breaks a run.
- Formatting by `RelativeTimeStyle.separator` in FabricPresentation with
  `Date.FormatStyle` and the autoupdating locale (ES 1.8.13), refreshed on
  `NSCalendarDayChanged`.
- Not an accessibility element of its own; the following message's label
  carries its time. A rotor "Days" steps through separators.
- Checks: `separatorLabelsFollowTheRules` under en_US, de_DE, ja_JP and
  ar_EG with a fixed clock and time zone; `lullInsertsASeparator`.

#### C8 Status line (owner W14.5)

- Under the newest own message only, trailing-aligned with the bubble body,
  `statusLine` type, `statusAbove` gap. The line is reserved on the newest own
  message whatever it says, so changes never re-lay out rows (ES PERF-15).
- Texts: "Sending…" (after 2 s), the waiting reasons of [S12], "Delivered",
  "Read 9:41 AM" (one-to-one), "Read by Alice, Bob and 12 others" (groups,
  `statusInteractive`, opens the readers popover [C22]), "Not Delivered" or
  "Not Sent · reason" in `failure`, "Edited" in `statusInteractive` when the
  newest own message was edited.
- Failure also places `exclamationmark.circle.fill` (palette white on red,
  17 pt) outside the bubble on its leading side, vertically centred; it is a
  button that opens the fix menu.
- Changes crossfade with `quick`.
- Checks: `receiptChangesDoNotRelayoutRows` (ES PERF-15 kept); render of each
  text; the failure button is reachable by keyboard and VoiceOver.

#### C9 Tapback cluster and picker (owner W14.5)

```
              ╭──╮╭──╮╭──╮ ╭────╮
              │‼ ││❤ ││👍│ │ 12 │      up to three badges, then the total
              ╰──╯╰──╯╰──╯ ╰────╯
       ╭──────────────────────────────╮
       │ I put them on everything     │
       ╰──────────────────────────────╯
```

- Badge: a 24 pt circle in the 29 × 29 `tapbackBadge` box with a
  thought-bubble tail of two small circles (5 pt and 2.5 pt) pointing at the
  bubble. Own reaction: fill `tapbackOwn`, glyph white. Others: fill
  `tapbackOther`, glyph `tapbackHeart` for the heart and `tapbackGlyph` for
  the other classic glyphs; any other key draws its emoji (Apple Color Emoji
  through the text system) or its image-pack image at 15 pt.
- Placement: overlapping the bubble's top corner on the side away from the
  sender's edge (received: top trailing; sent: top leading), its centre 4 pt
  inside the corner horizontally and 6 pt above the bubble top, so the badge
  overlaps the bubble by 6 pt [P]. A bubble with reactions reserves
  `tapbackHeadroom`.
- Stack: at most three distinct reactions, each overlapping the previous by
  10 pt, own reaction frontmost, then by count, then by most recent. When the
  number of people who reacted is larger than the badges shown, a count
  capsule (20 pt high, `tapbackCount` type, fill `tapbackOther`) follows the
  stack.
- Click on the cluster: the Tapback Details popover [C22] listing each
  reaction with the people who chose it.
- Adding: the context menu's first item is a palette (`NSMenu.presentationStyle
  = .palette`) with the six classic reactions and "Add Emoji…"; ⌘T opens the
  picker: a glass capsule above the bubble with the six reactions and an emoji
  button, the user's current reaction highlighted in `controlAccentColor`,
  keys 1 to 6 choose, Escape closes; "Add Emoji…" opens the Character Viewer
  (`NSApp.orderFrontCharacterPalette(_:)`).
- Motion: `tapbackSpring` pop; Reduce Motion fades.
- VoiceOver: part of the message's label ("Alice reacted with heart; 3 people
  reacted with thumbs up"); the cluster is an action of the message, not a
  separate stop.
- Checks: placement on both sides and in RTL; ordering; count capsule
  appears at the right threshold; picker keys; menu palette contents.

#### C10 Reply preview, connectors and reply count (owner W14.5)

- Rich reply (`m.in_reply_to`): above the reply bubble, the quoted original
  as a `stroked` bubble without a tail, on the original sender's side, text in
  `quoteText` (two lines), colours `replyQuote*Own` or `replyQuote*Other`.
  A 1.5 pt `replyLine` connector runs from the quote's sender-side edge down
  to the reply's run, curving with a 10 pt radius. Clicking the quote scrolls
  to the original and flashes it with `searchFlash`.
- Thread root (`m.thread`): under the root's bubble, "5 Replies" in
  `replyCount` aligned to the bubble body, then " · Bob, Priya" in
  `statusText`, then a 6 pt unread dot when the thread has unread replies.
  It is a button that opens the overlay [S9].
- A quoted original that is not loaded shows "Original message not loaded"
  in italic until it is fetched; a redacted one shows "Message deleted".
- Checks: render of own and other quotes, a reply to a redacted message, a
  thread root with and without unread.

#### C11 System event line (owner W14.5)

- Centred, `systemEvent` type, at most two lines: "**Alice** named the
  conversation "Climbing"", "**Bob** left the conversation".
- A collapsed run is one line, "3 people joined · 1 left", with
  `chevron.down` that discloses the members inline.
- Call events: "Video call · 12 min", "Missed call from **Alice**" with a
  "Call Back" link in `statusInteractive`.
- Not glass, not a bubble. Breaks a run.

#### C12 Typing bubble (owner W14.5)

- A received bubble 44 × 30 pt (times s) holding three dots of 7 pt (times
  s) spaced 5 pt (times s) in
  `secondaryLabelColor`, with the two-circle thought tail at its tail corner,
  placed at the end of the transcript in ES's fixed typing row. In groups the
  first typer's 28 pt avatar sits beside it, with up to two more as 16 pt
  avatars overlapping it.
- Small variant for rows and pins: 30 × 18 pt.
- Motion: `typingCycle`; still under Reduce Motion.
- VoiceOver: "Alice is typing", "Alice and Bob are typing" (Messages'
  strings), announced only while the conversation has focus.

#### C13 Composer capsule (owner W14.6)

```
 (+)  ╭──────────────────────────────────────────╮  (☺)
      │ Message                              ┃┃┃ │
      ╰──────────────────────────────────────────╯
```

- One `NSGlassEffectContainerView` (`spacing = composerGap`) in a
  bottom-aligned `NSSplitViewItemAccessoryViewController` of the content item,
  `preferredScrollEdgeEffectStyle = .soft`, `automaticallyAppliesContentInsets
  = true`, so the transcript scrolls beneath it.
- Plus: a 32 pt `NSGlassEffectView` circle (`cornerRadius = 16`,
  `effectIsInteractive = true`) holding a borderless `NSButton` with `plus`;
  opens the Add menu: Photos…, File…, Location, Poll…, Voice Message (when
  supported).
- Field: an `NSGlassEffectView` (`effectIsInteractive = true`) holding ES's
  `ComposerTextView` in a borderless `NSScrollView`; height 32 for one line,
  growing by one line height per line up to `composerMaxLines`, then
  scrolling; `cornerRadius = glassFieldRadius`; text insets 12 horizontal and
  7 vertical. Inside the field's trailing end, while it is empty, a
  `waveform` button for voice messages (hidden until voice messages ship).
- Emoji: a 32 pt glass circle with `face.smiling`, opening the Character
  Viewer.
- The plus and emoji circles stay aligned to the field's bottom as it grows.
- Placeholder [D4] in `placeholderTextColor`.
- Context strip (reply and edit), inside the field above the text:
  `arrowshape.turn.up.left` or `pencil` at 11 pt, "Replying to Alice" or
  "Editing" in 11 semibold secondary, the quoted text in one line of 11
  regular, and an 18 pt `xmark` circle button; a hairline separates it from
  the text. Escape cancels (ES rule 2).
- Attachment chips, inside the field above the text: 56 pt thumbnails with
  `thumbRadius` and a remove button each.
- Notice line (ES `ComposerNotice`): 11 pt secondary text with a multicolour
  `exclamationmark.triangle.fill`, directly above the capsule, never a banner.
- No send button; Return sends.
- Checks: container structure; heights for 1, 4, 8 and 12 lines; the IME
  rules of ES 1.8.6 unchanged (C103); renders of every mode.

#### C14 Composer replacement bar (owner W14.6)

When sending is not possible, the field is replaced, keeping the container:

| Situation | Bar |
|-----------|-----|
| No permission to post | centred caption "Only admins can send messages" in `footerLine` type |
| Invite | glass buttons Decline, Block Sam…, and Join as a prominent glass button (`NSButton.tintProminence = .primary`) |
| Preview of a room not joined | Join (or "Ask to Join" for knock rooms; then "Request sent") |
| Room upgraded | caption "This conversation continues in a new room" and Go to New Room |
| You left | caption "You left this conversation" and Rejoin when the join rule allows |
| Sending paused by trust policy (C69) | caption "Sending is paused until you verify Alice or choose Send Anyway" over the field, field kept |

#### C15 Glass control buttons (owner W14.1)

- `GlassCircleButton`: an `NSGlassEffectView` circle (`cornerRadius =
  size / 2`, interactive) holding a borderless `NSButton` with a template
  symbol in `labelColor`; sizes 18, 32. Used where a system `.glass`
  `NSButton` cannot take the size (composer, floating buttons). Elsewhere use
  `NSButton` with `bezelStyle = .glass` (control sizes 24, 28, 36).
- Floating buttons in the transcript: Go Up (`chevron.up`) when unread
  messages are above the visible rect, and "@" (`at`) when an unseen mention
  of you is above, stacked at the top trailing corner 12 pt under the scroll
  edge; "12 New Messages" with `arrow.down`, a glass capsule centred 8 pt
  above the composer, when the view is not at the live edge (replaces ES's
  "new messages" pill). ⌘↓ jumps to the latest.
- Checks: frames, labels, each is in the key-view loop.

#### C16 Title chip (owner W14.3)

- A custom toolbar item view, `centeredItemIdentifiers = [titleChip]`: a 36
  pt avatar [C1] above a 26 pt glass capsule (`NSButton`, `.glass`,
  `.capsule`) holding the name in `titleChipName` and `chevron.right` at 10
  pt; the avatar overlaps the capsule by 4 pt. Prototype check P1 decides
  between this and the fallback of [D6].
- A verified person's name ends with `checkmark.seal.fill` at 11 pt in
  `controlAccentColor`. When threads in the conversation have unread replies,
  a 6 pt `unread` dot sits before the chevron.
- Click or ⌥⌘I toggles Details. The item's label is the conversation name;
  the window's title is set to it too, for the Window menu and VoiceOver
  (`titleVisibility = .hidden`).

#### C17 Details panel shell (owner W14.7)

- Content of an `NSSplitViewItem(inspectorWithViewController:)` in AppKit
  [D29]: a scroll view holding a vertical stack with `panelInset` margins.
- Top bar: `xmark` glass circle (leading) closes; "Edit" glass capsule
  (trailing) opens Change Name and Photo when the user may.
- Header: `detailsAvatar`, name in `detailsTitle` (centred, two lines), the
  verification seal for a verified person, then the topic in
  `detailsSubtitle` (two lines and "more"), the address or user ID in 11 pt
  secondary with a copy button.
- Action circles: `detailsActionCircle` circles in `boxFill` with 15 pt
  medium symbols in `labelColor`, no visible labels (Messages), accessibility
  labels Call, Video and Search.
- Tabs: `NSSegmentedControl`, `role = .tabs`, `borderShape = .capsule`:
  Info, Photos, Links, Documents.
- Grouped box (`GroupedBoxView`): `boxFill`, `boxRadius`, rows of 36 pt with
  12 pt insets and inset hairlines; rows are switches (`NSSwitch`),
  disclosure rows (`chevron.right` trailing) or action rows (accent text;
  destructive rows in `failure`).
- Member grid: three columns, `memberGridAvatar`, the name under each in 11
  pt; the last cell is "Add" (`person.crop.circle.badge.plus` on `boxFill`).
- Checks: render per kind (group, person, space) and per tab; key-view loop;
  labels.

#### C18 Grouped forms (owner W14.1 for the wrappers, each forms package for content)

- SwiftUI `Form { Section { ... } header: { ... } footer: { ... } }` with
  `.formStyle(.grouped)`, hosted in `NSHostingController` with `sizingOptions
  = [.preferredContentSize]` (ES 1.8.1).
- Rows: `LabeledContent` for read-only values (selectable text), `Toggle`
  with `.toggleStyle(.switch)` for on and off, `Picker` with
  `.pickerStyle(.menu)` for choices, a `Button` row for actions; destructive
  actions are the last row of their section with `role: .destructive`.
- Section footers carry the explanations, in secondary text; no inline help
  paragraphs between rows.
- Labels in sentence case without colons (System Settings style), unlike
  Messages' old right-aligned "Keep messages:" form.
- Every control has a text label or `.accessibilityLabel` (lint ES4).

#### C19 Status footer line (owner W14.12)

- A bottom-aligned accessory of the sidebar split item
  (`addBottomAlignedAccessoryViewController`, `preferredScrollEdgeEffectStyle
  = .soft`) so the list scrolls under it.
- A line: a 13 pt glyph (small spinning `NSProgressIndicator` while waiting,
  `wifi.slash` offline, multicolour `exclamationmark.triangle.fill` for tier
  2), text in `footerLine`, optionally a small push button (`controlSize =
  .small`) or a 4 pt determinate bar for migrations.
- At most two lines visible; more lines collapse into "More…" which opens a
  popover listing them all.
- Appears 3 s after a condition starts (offline) or at once (tier 2);
  disappears with a `quick` fade.

#### C20 Content card (owner W14.1)

- A content-layer card: `cardFill`, `cardRadius`, at most 520 pt wide,
  centred, 20 pt from the transcript sides, padding 12 vertical and 16
  horizontal; a 17 pt symbol leading, `cardTitle`, `cardBody`, then buttons
  trailing (regular push buttons; the primary one is the trailing one).
- Uses: tier-3 health card (in a top-aligned accessory of the content item,
  above the scrolling transcript), identity-change notice (in the transcript at
  the point of change), verification request, room upgraded, server notice.
- Increase Contrast adds a 1 pt `separator` border.

#### C21 Empty state and skeletons (owner W14.1)

- Empty state: `ContentUnavailableView(title, systemImage:, description:)`
  hosted in AppKit, with at most two buttons under it. One per pane, centred.
- Skeletons: rows of a grey avatar circle and two bars (60 and 40 percent
  wide, 8 pt high, 4 pt radius) in `skeleton`; bubbles as grey capsules of
  three widths. They appear only if loading takes longer than 150 ms and never
  shimmer.

#### C22 Popover list (owner W14.5)

- `NSPopover`, `behavior = .transient`, 300 pt wide, up to 400 pt high, a
  title line in 13 semibold, then rows of 36 pt: 28 pt avatar, name, trailing
  detail (time, reaction) in secondary. Used for readers, Tapback Details,
  edit history and the "Why can't I read this?" explanation.

#### C23 Room intro (owner W14.5)

```
                       (avatar 64)
                     Design Review
       Weekly crit for the design team. Bring WIP.
          #design-review:example.org · 24 people
           🔒 Messages are end-to-end encrypted.
```

- The transcript's `boundary` item at the top of history: avatar, name in
  `introName`, topic in `introBody` (three lines, links active), address and
  member count in 11 secondary, then the encryption sentence with `lock.fill`
  (or `lock.open` and "Messages in this conversation are not end-to-end
  encrypted.").
- Invites add "Sam Taylor invited you" in 13 semibold; a knock adds "Ask to
  join to see messages".

## 3. Surfaces

Section numbers match MAP's: [S4] here is MAP §4. MAP gives the reasoning,
the Matrix mapping and the ES changes; this section gives what to build and
what to check.

### 3.0 Rules every surface follows

These hold everywhere and are not repeated below. A surface section lists
only what is specific to it.

| Aspect | Rule |
|--------|------|
| Light and dark | Colours come only from the roles of section 2.6, resolved at draw time; no colour is cached across an appearance change (`viewDidChangeEffectiveAppearance` re-resolves layer colours). The first window gets its appearance and background before content appears (ES 1.8.10). |
| Increase Contrast | Fabric's colours switch to their HC values by themselves; received bubbles, cards and grouped boxes gain their 1 pt edges; system controls and glass draw their own edges. |
| Reduce Transparency | System glass and materials turn opaque by themselves. Fabric's only blur (the thread overlay) becomes `overlayOpaque`. |
| Reduce Motion | Section 2.10. |
| Differentiate Without Color | Every state has a shape or a word besides its colour: dots differ in shape, failures carry a glyph and text, verified carries a seal, green bubbles are matched by the "Unencrypted Message" placeholder and the room intro sentence. |
| Inactive window | Selections turn to `unemphasizedSelectedContentBackgroundColor`; glass dims by itself; nothing else changes. |
| Keyboard | Every control is in the key-view loop and works with Full Keyboard Access; arrows move in lists; Return opens; Space opens Quick Look on media; Escape closes the innermost transient surface (ES 1.8.7). No keyDown handler takes a key a menu owns (ES 1.8.8). |
| VoiceOver | One element per row or message; every control labelled; decorative avatars hidden; states in labels, never only visual; announcements capped (ES 1.8.9). |
| Text scale | Only the transcript, composer and thread overlay follow `TranscriptScale`. At 2.5 the layout stacks rather than clips: status lines wrap, tapback clusters move above, media shrink to the width. |
| Right to left | Layouts use leading and trailing. Sent bubbles sit on the trailing side, which is the left in right-to-left languages, as in Messages. Symbols with direction (`chevron.right`, `arrowshape.turn.up.left`) use the system's mirrored variants. |
| Loading | Nothing for 150 ms, then skeletons [C21]; never a spinner in the middle of content; never a blocking progress screen (ES 1.4.3). |
| Offline | The normal UI with cached content plus the footer line [C19]; controls that need the network stay enabled and queue (ES), except where noted. |
| Errors | Inline, at the place of the failure, in Apple's alert wording (HIG alerts): what happened, then what the user can do. Never a toast. Red only per principle 5. |

States named in the task and where they are specified:

| State | Specified in |
|-------|--------------|
| Loading | 3.0 and each surface |
| Empty | [S31] and each surface |
| Error | [S20], [S21], each surface |
| Offline | [S20], [S8], [S16] |
| Encrypted, unencrypted | [S14], [C23], [D3], [D4] |
| Unverified, verified, identity changed | [S14] |
| Not delivered | [S12], [C8] |

### 3.3 Main window and toolbar

Layout:

```
┌──────────────────────────────────┬───────────────────────────────────────────────────────┐
│ ● ● ●                       (≡)  │ (✎)                  (◉)                        (▭)  │
│ ( 🔍 Search                    ) │               ( Design Review › )                     │
│                                  │ ┄┄┄┄┄┄┄┄┄┄┄┄┄┄ soft scroll edge ┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄ │
│   (◉)     (◉)     (◉)            │       Priya                                           │
│  Alice   Family  Design          │ (◉) ( That one takes 4 seconds for me )               │
│                                  │                      ( Love the new layout. )         │
│ ● (◉) Weekend Climbing  9:12 AM  │                                          Delivered    │
│       Sam: bring the extra rope  │                                                       │
│ ──────────────────────────────── │                                                       │
│   (◉) Book Club 🔕    Yesterday  │ (+) ( Message                           ┃┃┃ )  (☺)    │
│ ◌ Offline · Fabric will reconnect│                                                       │
└──────────────────────────────────┴───────────────────────────────────────────────────────┘
```

Components and API:

- `NSWindow` with `.fullSizeContentView`, `titleVisibility = .hidden`,
  `toolbarStyle = .unified`, `titlebarSeparatorStyle = .none`, title set to
  the conversation name (or "Fabric" with none selected; with several
  accounts, the account's user ID is appended for the Window menu [S19]).
- `NSSplitViewController` subclass with three items:
  `NSSplitViewItem(sidebarWithViewController:)` (edge to edge [D1],
  `minimumThickness = 96`, `maximumThickness = 420`,
  `canCollapseFromWindowResize = true`), the content item
  (`automaticallyAdjustsSafeAreaInsets = true`, minimum 400 pt) and
  `NSSplitViewItem(inspectorWithViewController:)` collapsed by default; every
  item `titlebarSeparatorStyle = .none`; divider `.thin`. The subclass
  overrides `splitView(_:constrainSplitPosition:ofSubviewAt:)` to snap the
  sidebar to 96 pt when dragged below 220 pt [S4].
- Toolbar (`allowsUserCustomization = false`, `displayMode = .iconOnly`),
  items in order: Filter (`NSMenuToolbarItem`, `showsIndicator = false`),
  `sidebarTrackingSeparator`, Compose, flexible space, title chip [C16]
  (`centeredItemIdentifiers`), flexible space, Call [D26],
  `inspectorTrackingSeparator`. `toggleSidebar` is inserted at index 0 only
  while the sidebar is collapsed. Compose and Call have `visibilityPriority =
  .high`.
- The content pane exposes three slots that wave-C packages fill without
  editing the shell: `ContentPaneSlots.statusCard` (top-aligned accessory,
  [C20]), `.composer` (bottom-aligned accessory, [C13] or [C14]) and
  `.overlay` (a view above the transcript and below the toolbar, for the
  thread overlay [S9] and the New Message pane [S17]).

States:

| State | Window shows |
|-------|--------------|
| No account | the sign-in window instead [S22] |
| First sync | sidebar skeleton rows and "Loading conversations…" in the footer; transcript empty state "No Conversation Selected" |
| No conversation selected | [S31] empty state in the transcript; toolbar shows only Filter, Compose and, while collapsed, Show Sidebar; no title chip, no Call |
| Store cannot open | [S31] full-window empty state; toolbar hidden (`window.toolbar?.isVisible = false`) |
| Offline | normal window plus the footer line |
| Narrow window (760 × 480) | sidebar keeps 310 until the transcript reaches 400, then shrinks; the inspector overlays the transcript |
| Wide window (1680 × 1050) | bubbles stop at their maximum width; extra width is margin |

Keyboard: ⌃⌘S toggles the sidebar (View > Show Sidebar), ⌥⌘I Details, ⌘0
brings the main window forward. VoiceOver: toolbar items labelled "Filter:
All Conversations", "New Message", the conversation name with "Show details"
as hint, "Call". Motion: the inspector slides with the system's own
animation; the sidebar snap uses `standard`.

Checks: `mainWindowChromeMatchesMessages` (style mask, title visibility,
toolbar style, separator, item identifiers in order, centred item);
`splitItemsAreSidebarContentInspector`; `sidebarSnapsToNarrowBelow220`;
renders at the three window sizes in light and dark.

### 3.4 Conversation list

Layout: search field accessory [S6], then the pinned grid [C2], then rows
[C4], then the Low Priority section (group row, collapsed by default, state
kept in `ui.sqlite`), then the footer accessory [C19].

- View-based `NSTableView`, `style = .sourceList`, `rowSizeStyle = .custom`,
  fixed `rowHeight`, `selectionHighlightStyle = .regular`, background clear
  (`drawsBackground = false` on the scroll view). The pinned grid is the
  first row, a full-width cell holding the collection view, so the table
  scrolls it with the list.
- ES's frozen reorders under keyboard and VoiceOver focus stay exactly as
  specified (ES 1.8.4, R1-P16, R2-PERFORMANCE-14).
- Context menu, Messages order then Matrix: Pin or Unpin, Mark as Unread or
  Mark as Read, Hide Alerts or Show Alerts; separator; Open in New Window,
  Copy Link to Conversation; separator; Leave Conversation….
- Swipe actions (`tableView(_:rowActionsForRow:edge:)`): leading edge Mark as
  Unread (`message.badge.filled.fill`, `systemBlue`); trailing edge Hide
  Alerts (`bell.slash.fill`, `systemIndigo`) and Leave (destructive style).
- Server notices are ordinary rows named after the server, with a
  `checkmark.seal.fill` badge on the avatar, pinned while unread.
- Large public rooms arrive with Hide Alerts on when they have more than
  `RoomListRules.quietMemberThreshold` members (500, tunable), so their
  unread state is the hollow dot.

States:

| State | Shows |
|-------|-------|
| Loading (first sync) | eight skeleton rows; rows fill in as each segment commits (ES R2-PERFORMANCE-09) |
| Empty account | [S31] "No Conversations" with a New Message button, in the list area |
| Empty filter | "No Unread Conversations", "No Unknown Senders", "No Conversations in Climbing Club" in `secondaryLabel`, centred |
| Offline | rows unchanged; footer line |
| Degraded room | last good summary plus the triangle (ES C88) |
| Not delivered | the failed preview variant [C4], in every filter |
| Unencrypted, unverified | nothing in the list (principle 4) |

Keyboard: ↑ ↓ move, Return opens and keeps focus in the list (ES 1.8.7),
type-select by name, ⌘1 to ⌘9 pins, ⌥⌘1 first unpinned, ⌃Tab and ⌃⇧Tab next
and previous conversation, ⇧⌘U Mark as Read or Unread, ⌥⌘M Hide Alerts.
VoiceOver: [C4] labels; the pinned grid is a list named "Pinned"; swipe
actions are custom actions. Motion: inserts and moves animate with
`standard` (fade under Reduce Motion), and never while frozen.

Checks: row geometry for all variants; label format; menu and swipe
equivalence (every swipe action exists in the context menu and as a key);
reorder freeze tests of ES pass unchanged; skeleton render; empty-filter
render.

### 3.5 Filter menu and spaces

```
 [ ≡ ]  ← glass circle; with a scope: [ ≡ Matrix Dev ]; dot when a mention waits elsewhere

 ┌─────────────────────────────────────────┐
 │ (◉) Omar Abdulla                     ✓  │  accounts, only with two or more
 │     @omar:example.org                   │  (NSMenuItem.subtitle)
 │ (◉) Omar (Work)                         │
 │─────────────────────────────────────────│
 │ All Conversations                 ⌃⌘1   │
 │ People                            ⌃⌘2   │
 │ Unknown Senders              (2)  ⌃⌘3   │  NSMenuItemBadge(count:)
 │ Unread                            ⌃⌘4   │
 │─────────────────────────────────────────│
 │ Spaces                                  │  NSMenuItem.sectionHeader(title:)
 │ (◉) Matrix Dev                ✓   ⌃⌘5   │  space avatars, preferredImageVisibility = .visible
 │ (◉) Climbing Club •               ⌃⌘6   │  unread dot composited on the avatar image
 │ More Spaces                          ›  │  past nine
 │─────────────────────────────────────────│
 │ Browse Public Rooms…                    │
 │ Manage Filtering…                       │  opens Settings > General
 └─────────────────────────────────────────┘
```

- The fixed lists keep Messages' numbers where they match (All ⌃⌘1, Unknown
  Senders ⌃⌘3, Unread ⌃⌘4); People takes ⌃⌘2 (Messages' Known Senders slot);
  the first five spaces take ⌃⌘5 to ⌃⌘9.
- With a scope other than All, the toolbar item shows the scope name after
  the glyph (`NSMenuToolbarItem` title), and the sidebar shows a scope header
  row: 28 pt space avatar, name in 13 bold, an `info.circle` button opening the
  space's Details [S13].
- Subspaces are group rows with disclosure; deeper levels flatten into the
  nearest shown ancestor (HIG sidebars: two levels). A section ends with "4
  more conversations to join" in 11 pt `statusInteractive`, opening the space
  browser [S16].
- The Filter item gets `badge = .indicator` when a mention of you waits in a
  conversation outside the current scope or account.

States: loading (spaces section shows "Loading Spaces…" disabled until the
space hierarchy query returns); empty (no Spaces section at all); 200 spaces
(nine in the menu, the rest in More Spaces, which opens a sheet with a
searchable list). Keyboard: ⌃⌘1 to ⌃⌘9 from anywhere; the menu opens with
Space on the focused item. VoiceOver: "Filter, All Conversations, menu
button"; space items read "Climbing Club, unread".

Checks: `filterMenuListsFixedListsThenSpaces`; shortcuts unique;
`twoHundredSpacesKeepTheMenuShort`; the mention indicator appears for an
out-of-scope mention.

### 3.6 Search

- `NSSearchField` (`borderShape = .capsule`, `controlSize = .large`) in a
  top-aligned `NSSplitViewItemAccessoryViewController` of the sidebar,
  `preferredScrollEdgeEffectStyle = .automatic`, inset `sidebarInset`.
  Placeholder "Search", or "Search omar@work.example" with several accounts.
- ⌘F focuses it from anywhere; the field becomes first responder inside the
  shortcut handler (ES guarantee, DESKTOP-05).
- While it has text, glass filter chips appear under it: "This Conversation"
  (first, only with a conversation open), Messages, Photos, Links, Documents.
- Results replace the list in place, grouped with group rows: Conversations
  (name matches from DC's local index, per keystroke within one frame; this is
  the old quick switcher), Messages (full text, newest first, matches bold),
  Photos (a row of square thumbnails), Links, Documents. Return opens the
  first conversation; ↑ ↓ move from the field into results.
- A query that parses as `#room:server` or `@user:server` offers "Open
  #room:server" or "Message @user:server" as the first row.
- One coverage note at the end of the results, `footerLine` type:
  "Encrypted conversations are searched on this Mac only." and "3
  conversations still indexing…".
- Opening a message result opens the transcript at the event and flashes the
  bubble with `searchFlash` for 1 s; the matched words are bold.

States: no results ("No Results for "ali"" plus the coverage note); offline
(local results only, the note adds "Server results appear when you're back
online."); indexing (the note's second line); error (a row "Search isn't
available right now." with Try Again). VoiceOver: results are a list with
group headings; the result count is announced after typing stops for 1 s.
Escape clears the field and restores the list.

Checks: `twentyFastKeysAfterCommandFAllReachSidebarSearch` (replaces ES's
quick-switcher test); filter under one frame for 5,000 rooms (SEARCH-06/07);
render of each state.

### 3.7 Title chip and room intro

The chip is [C16]; the room intro is [C23]. DMs show the person's display
name, a verified person's seal, no topic. Rooms without a name use DC's
member-based name ("Alice, Bob and 3 others"). Two members with the same
display name show the server part of the user ID in secondary text in the
member list and in sender names [D22].

States: no avatar (monogram); name changes crossfade; while a conversation
is being joined the composer bar reads "Joining…" [C14]. Checks: chip
geometry or the fallback per P1; render with long names (the chip's name is
one line, truncated at the tail at 260 pt).

### 3.8 Transcript

#### 3.8.1 Layout and runs

- Content layer on `transcriptBackground`, under the toolbar's soft edge and
  above the composer accessory. ES's `NSTableView` stays, with one row per
  item; bubble rows become [C5] layouts measured off the main thread.
- Runs: consecutive messages from one sender. A run breaks on a sender
  change, a date separator, a system event, a rich reply (the quote starts a
  new run) or a thread root. In groups the sender name sits above the first
  bubble of a run and the avatar beside the last [D30].
- Read marker: when the conversation opens with unread messages above the
  live edge, a caption "Unread Messages" in `separatorDay` type and
  `unread` colour sits before the first unread message, once.
- Gap rows: a centred link "Load Earlier Messages" in `statusInteractive`
  with a small spinner while loading, "Offline" in secondary while gated.
- "N New Messages" capsule and Go Up and "@" buttons [C15].

#### 3.8.2 Large group and public rooms

- Same bubbles at every size. Names appear once per run, never coloured.
- Joins, leaves, name and avatar changes are hidden in rooms above
  `TranscriptRules.churnMemberThreshold` (50) and collapsed into one [C11]
  line per run below it. Details > "Show Joins and Leaves" overrides.
- Mentions of you are bold [C6]; the "@" floating button finds them.

#### 3.8.3 Edits, redactions and decryption states

| Item | Look |
|------|------|
| Edited | "Edited" in `statusInteractive` under the bubble (all messages, not only the newest own one); click opens the edit history popover [C22] |
| Edit not decrypted | "Edited · Waiting for the edit" in secondary until it decrypts |
| Redacted by someone else | a `stroked` bubble with "Message deleted" in italic secondary, keeping its place in the run |
| Unsent by you | the [C11] line "You unsent a message" (Messages' string) |
| Awaiting decryption | received bubble, `lock.circle.dotted` at 12 pt and "Waiting for this message…" in italic secondary; height reserved so nothing jumps when it decrypts |
| Undecryptable | the same bubble with `lock.slash` and the short reason from EI's `UndecryptableReason`; click opens the "Why?" popover with the full sentence and the one fix (Restore from Recovery Key…, Verify This Mac…) |
| Unsupported | received bubble, "This message can't be shown in Fabric." in secondary; View Source in the context menu (developer setting) |
| Authenticity warning | `exclamationmark.shield` at 12 pt in secondary (red only for `otherUsersDevice`) outside the bubble on the side away from the sender; click opens a popover with one sentence and the fix [S14] |

#### 3.8.4 Reactions

[C9]. ⌘T and the context-menu palette add; the popover lists who reacted.

#### 3.8.5 Actions on a message

- Context menu: tapback palette, then Reply, Reply in Thread, Copy, Edit
  (own), Undo Send (own; the redaction, after the confirmation "Unsend this
  message for everyone?"; also the Delete key on a selected own message),
  separator, Copy Link, Forward…, Pin, separator, Report…, Remove… (moderators,
  on other people's messages), View Source (developer setting). Matrix has no
  delete-on-this-Mac-only, so there is no separate Delete item. Labels in
  title case (HIG menus).
- Two-finger swipe right on a bubble starts a reply.
- Selection: click selects a message (`bubbleSelected`); Space opens selected
  media in Quick Look.
- Keyboard: ⌘R reply to the selected or last incoming message, ⇧⌘R reply in
  thread, ⌘T tapback, ⌘E edit last own message [D16], Up in an empty
  composer edits too (ES), ⌘↓ latest, ⇧PageUp first unread.

States of the whole transcript:

| State | Shows |
|-------|-------|
| Loading a cold room | nothing for 150 ms, then skeleton bubbles; never a spinner |
| Empty conversation | the room intro alone, and the composer |
| Offline | cached history; gap rows say "Offline"; sends queue [S12] |
| Encrypted | nothing beyond the room intro sentence |
| Unencrypted | green own bubbles [D3], intro sentence, placeholder [D4] |
| Unverified sender | nothing (Apple shows nothing for unverified contacts) |
| Identity changed | the [C20] card at the point of change [S14] |
| Not delivered | [S12] |
| Increase Contrast | HC bubble stops and edges, HC reply lines |
| Text at 2.0 and 2.5 | everything in section 2.3 marked × s scales; the maximum bubble width cap scales; avatars stay 28 |

VoiceOver: one element per message, role group, label in ES order: sender
("You" for own), time, body, "edited", reactions summary, thread summary,
state ("Not Delivered", "Read by 3 people"); links are child elements;
custom actions Reply, Tapback, Reply in Thread, Edit and Undo Send (own),
Remove (moderators), Copy, Copy Link, View Source; rotors Messages, Unread Messages, Mentions, Links, Days.
New incoming messages announced per ES 1.8.9 (at most once per 5 s).

Motion: send (`bubbleSpring` rise from the composer while the field clears),
receive (`bubbleSpring` scale from 0.9 and fade), status crossfade (`quick`),
reaction pop (`tapbackSpring`), and nothing at all for history loading
(anchored updates, ES C93).

Checks: bubble geometry in the corpus renders (sidecar frames against
section 2.3); `sentBubbleFillFollowsScrollPosition`; ES-B2, ES-B3, ES-B4,
ES-B6, ES-B8, ES-B11, ES-B13, ES-B14 within budget; anchored updates (C93)
and focus survival (R1-P16) tests unchanged; accessibility audit with the
new labels; Reduce Motion animation-key test.

### 3.9 Replies and threads

- Rich replies: [C10] in the main transcript.
- Thread overlay: inside `ContentPaneSlots.overlay`. Back to front: the
  transcript; the `.withinWindow` blur with `overlayTint` (or
  `overlayOpaque`); the thread's own transcript view (ES's thread
  `TimelineModel`), starting with the root message, then the replies, all as
  [C5] bubbles; the composer accessory switches to the thread's
  `ComposerController` (placeholder "Reply", `FocusOwner.threadComposer`).
- Opening: click "N Replies", ⇧⌘R on the root, a thread notification, or a
  row in Details > Threads. Closing: Escape, a click on the blurred area
  outside the thread's column, or the root's "Done" capsule at the top.
- The thread column is as wide as the transcript minus 40 pt and is centred.
- Details > Threads lists the room's threads, most recently active first,
  each row: the root's sender avatar, the first line of the root, "5 replies ·
  2 hours ago", and an unread dot.

States: loading (skeleton bubbles in the overlay); empty thread (root only);
offline (cached replies, the composer queues); root redacted ("Message
deleted" as the root). Keyboard: Escape closes; ⌘R inside the overlay replies
inside the thread. VoiceOver: the overlay is a modal group ("Thread, 5
replies"); focus moves to the thread composer; closing returns focus to the
root's "Replies" button. Motion: blur appears with the tint fading in
(`standard`), the thread column rises 12 pt (`overlayRise`); Reduce Motion
fades only.

Checks: open and close paths; focus return; Reduce Transparency render;
`threadNotificationOpensTheOverlay`.

### 3.10 Receipts and typing

Receipts: [C8] status line under the newest own message only [D11]; the
readers popover [C22] lists each reader with avatar and time, then "Delivered
to the conversation, not yet read by 9 others". Other people's receipts are
not drawn; the newest message's accessibility label carries "read by 3
people". Typing: [C12]. Sending receipts and typing follow Settings > General
> "Send read receipts" and the per-conversation override in Details [D17].

Checks: `receiptChangesDoNotRelayoutRows`; popover content; typing announce
limit.

### 3.11 Composer

[C13] and [C14]. Autocomplete for `@`, `#`, `:` and `/` keeps ES's popup
rules (never key, at most 50 results) and takes the look of a system menu:
an `NSPanel` whose content is an `NSVisualEffectView` with `material =
.menu` and a 10 pt corner radius [P], rows of 28 pt with a 20 pt avatar, the
name and the ID in secondary, the selection in `controlAccentColor` with
white text.

States:

| State | Shows |
|-------|-------|
| Normal, encrypted | placeholder "Message" |
| Unencrypted | placeholder "Unencrypted Message" |
| Reply, edit | context strip [C13] |
| Thread overlay | placeholder "Reply" |
| Attachments | chips above the text |
| Submission failed before leaving (disk full) | notice line above the capsule, text restored (ES rule 9) |
| No permission, invite, preview, upgraded, left, paused by trust policy | [C14] |
| Offline | normal; messages queue |

Keyboard: Return sends, ⌥Return and ⇧Return insert a line break, Escape
cancels reply or edit, Up in an empty field edits the last own message,
⌘B ⌘I ⌘U ⇧⌘X format, ⌘K Add Link [D15], ⌃⌘Space emoji. VoiceOver: the field
is labelled with the placeholder text ("Message, text field"); plus is "Add",
emoji is "Emoji". Motion: growth animates height with `quick`; reply strip
slides down with `standard` (fade under Reduce Motion).

Checks: ES 1.8.6 rule tests unchanged; ES-B5, ES-B6; heights per line count;
render of every state.

### 3.12 Sending states and Not Delivered

| `OutgoingPhase` | Bubble | Status line | Other |
|-----------------|--------|-------------|-------|
| `queued`, `sending` | normal for 2 s, then `bubblePending` | after 2 s "Sending…" | |
| `waiting(Prerequisite)` | `bubblePending` after 2 s | "Waiting for network", "Joining…", "Waiting for encryption keys", "Waiting for the keychain" | never red |
| `uploading(done, total)` | normal | "Sending…" | 3 pt progress bar inside the media |
| `sent` | normal | "Delivered" (accepted by your server) | |
| `blocked(.contentTooLarge / .fileTooLarge)` | normal | "Not Sent · Too Large" in `failure` | red icon; menu: Send as File (text), Delete Message, Copy |
| `blocked(.trustPolicy)` | normal | "Not Sent · Alice has a new device" | red icon; menu: Review Devices…, Send Anyway, Delete Message; composer bar [C14] |
| `failed(.rejected(code))` | normal | "Not Delivered" | red icon; menu header is the sentence from the RoomAdminCopy-style table; Try Again, Delete Message, Copy |
| `failed(.encryptionUnsupported)` | normal | "Not Sent · Encryption not supported" | no Try Again |
| `failed(.notJoined / .targetGone)` | normal | "Not Sent · You left this conversation" | |
| `failed(.attachmentUnreadable / .localFault)` | normal | "Not Delivered" | Try Again, Delete Message |

The menu behind the red icon is an `NSMenu` whose first item is the full
reason, disabled. A failure the user is not looking at shows in the row
preview [C4], in the `responseNotSent` notification (PN) and in the Dock menu.
Federation failures never produce Not Delivered (MAP §12).

Checks: render of every row of this table from the corpus (fault proxy for
rejections, trust policy for blocked, a too-large file); red appears only on
blocked and failed (`ColourAudit`).

### 3.13 Details panel

[C17]. Content per kind:

| Kind | Info tab, top to bottom |
|------|-------------------------|
| Group | box: Hide Alerts (switch), Send Read Receipts (switch, override); box: Encryption (`lock.fill` "Encrypted" or `lock.open` "Not Encrypted", disclosure to the encryption pane), Threads (count, unread dot, disclosure), Pinned Messages (count, disclosure); member grid (up to eight most recent speakers and admins, then Add) and "Show All 24 People" disclosure when more; box: Change Name and Photo… (if allowed), Room Settings… (admins and moderators), Report Conversation…, Leave this Conversation (red) |
| Person (DM) | header with the user ID and seal; box: Hide Alerts, Send Read Receipts; box: Verify Alice… (or "Verified" with the seal), Shared Conversations (W12.2 mutual rooms, disclosure); box: Block Alice…, Report…, Leave this Conversation |
| Space | header with address and member count; box: Browse Conversations (disclosure to [S16]), Invite People…; box: Space Settings… (admins), Leave Space… |

- Show All opens the full member list inside the panel with a back button:
  joined then invited, rows of `memberRow` (28 pt avatar, name, verification
  seal, role as trailing text: Admin, Moderator, Bot), ES's AppKit member
  table for thousands of rows, "Loading all members…" under the count while
  partial (STARTUP-09). Member context menu: Message, Verify…, Mention, Copy
  User ID, and for moderators Remove From Conversation… and Ban….
- Photos, Links, Documents tabs: a four-column square grid (Photos) with
  hairline gaps, link rows with favicon-free cards, document rows with type
  icons; "See All" opens the gallery window [S26].
- Hide Alerts maps to push rules as MAP §13 says; in rooms whose default is
  mentions-only a second switch "Notify for every message" appears under it.

States: loading (header from the summary at once, boxes skeleton); partial
members; offline (actions that need the server show disabled with the
footer line explaining); error (a box row "Couldn't load members." with Try
Again); a person whose server does not answer (a secondary line "Their
server isn't responding" under the user ID; Verify disabled with the reason).
Keyboard: Tab through the panel; Escape closes it; ⌥⌘I toggles. VoiceOver:
the panel is a group named "Details"; the grid is a list. Motion: the system
inspector animation; tab switch crossfades.

Checks: renders per kind and tab; 5,000-member list scroll within ES-B4's
frame budget; partial label test; accessibility audit.

### 3.14 Encryption, verification and devices

The rule table of MAP §14.1 is binding. Visuals:

- Verified person: `checkmark.seal.fill` in `controlAccentColor` after the
  name in the chip, Details and member list; never in bubbles.
- Identity change: a [C20] card in the transcript at the point of change,
  `exclamationmark.triangle.fill` multicolour, title "Alice's identity
  changed", body "This can happen if she reset her account or signed in on a
  new device. Verify her again to be sure.", buttons Not Now and Verify
  Alice…. Own identity changes are a tier-3 card [S20].
- Verification sheet (window-modal, 480 pt wide, SwiftUI): avatar 64, title
  "Verify Alice" in 17 semibold, one sentence in body secondary, then the
  step's content; buttons at the bottom, the cancelling action leading and
  the default trailing (`.keyboardShortcut(.defaultAction)`, prominent
  glass). Steps: waiting ("Waiting for Alice to accept…" and a small spinner,
  Cancel); choose ("Compare Emoji", "Scan QR Code", "Show QR Code" as large
  rows); emoji (seven emoji at 40 pt in one row with their names under in
  `sasEmojiName`, They Don't Match and They Match); QR (a 200 pt code from
  `CIFilter.qrCodeGenerator()`, or the camera view); done (`checkmark.seal.fill`
  at 48 pt, "Alice is verified", Done); failed (the typed reason, Try Again).
- An incoming request appears as a [C20] card in the DM ("Alice wants to
  verify. Verify…") and as a notification; never as an unsolicited sheet.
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

Checks: render of every `VerificationStep`; `everySecurityActionReachesTypedTerminalUnderInjectedFailures`
(UI part) unchanged; card render.

### 3.15 Invites, previews and Unknown Senders

- Invites from people you share a joined conversation with: rows in All with
  a dot and "Sam invited you".
- From anyone else: the Unknown Senders list (Filter menu, count badge). In
  that list avatars, room avatars and topics with links are hidden behind a
  monogram and "Show Details" until the user joins or chooses Show Details.
- Selecting an invite: the room intro [C23] with "Sam Taylor invited you";
  for a world-readable room, the peeked history dimmed to 60 percent and
  read-only; the composer replaced by the invite bar [C14].
- Previews from links or the directory: the same with Join only. Knock rooms:
  "Ask to Join" with an optional message field; pending "Request sent".

States: loading preview (intro skeleton); preview failed (the [S21] wording
with Try Again); invite withdrawn ("This invitation was withdrawn." caption,
Remove). Checks: renders of known and unknown invites, with media hidden.

### 3.16 Public rooms and space browser

- Sheet 560 × 600 (SwiftUI): title "Browse Public Rooms"; a search field and
  a server popup ("on example.org", recent servers, Other…); a list of rows:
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

### 3.17 New message, new group or room, invite people

- ⌘N: the transcript pane shows, through `ContentPaneSlots.overlay`, a "To:"
  `NSTokenField` (`tokenStyle = .rounded`) under the toolbar with people
  suggestions in a menu-style panel (20 pt avatar, name, ID), an empty
  transcript, and the normal composer. Sending creates the DM (or reuses one)
  or an encrypted private group. A "New Message" row sits at the top of the
  sidebar list while composing.
- ⇧⌘N "New Group or Room…": a sheet with a grouped form: Name, Topic; "Who
  can join" (Only Invited People, Anyone in [Space], Anyone); "End-to-end
  encryption" switch with the footer "Can't be turned off later."; People
  (token field). "Create Space…" from the Compose button's menu uses the same
  sheet in space mode.
- Add Member… (Details): a sheet with the token field and per-person result
  rows after Invite (Invited `checkmark`, Already a member, failed with
  reason).

States: user directory slow (suggestions show known people first, directory
results append); invalid ID (the token turns grey with a tooltip "No one with
this ID"); create failed (the reason under the form with Try Again).

### 3.18 Room settings

- Change Name and Photo… (Details > Edit): a small sheet with the 96 pt
  avatar and an Edit button over it (Choose Photo…, Use Monogram, Remove), the
  name field, Cancel and Done.
- Room Settings… (admins and moderators): a sheet 600 pt wide with a grouped
  form in sections General, Access, History, Encryption, Permissions,
  Moderation, Advanced, as MAP §18 lists; long forms scroll; no tabs.
  Enabling encryption is a confirmation alert [S30]; Upgrade Room… explains
  first.

States: no permission (rows read-only with the footer "Only admins can change
this."); save failed (the sentence from `RoomAdminCopy` under the section with
Try Again); server ACL (read-only list).

### 3.19 Multiple accounts

- One account per window. With two or more accounts, the Filter menu starts
  with an accounts section (avatar via `preferredImageVisibility = .visible`,
  display name, user ID as `NSMenuItem.subtitle`, checkmark on the current
  one); the Filter toolbar item carries the account avatar as a 14 pt badge
  composited on its image; the search placeholder names the account; the
  window title adds the user ID.
- File > New Window opens a second window whose account is chosen in its own
  Filter menu.
- Unread elsewhere: a dot on the account's menu row and `badge = .indicator`
  on the Filter item.
- Settings > Accounts follows Mail: a list with + and − on the left, details
  on the right [S24].

### 3.20 Health and status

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

MAP §21's table is binding, including the wording. Visuals: inline text in
12 pt `secondaryLabel` with `exclamationmark.triangle.fill` multicolour at
12 pt, next to the control that failed, with Try Again as a small push button
where a retry makes sense; red only for a send that definitively failed;
"Joining…" with a Cancel link while the join queue retries.

Checks: render of each row of MAP §21 from the corpus (a second tuwunel
instance stopped for "isn't responding"; an ACL for "can't join").

### 3.22 Sign-in, registration, re-authentication

- A window 520 × 600, no toolbar, `titlebarAppearsTransparent = true`, title
  hidden. One step per page in a centred column 320 pt wide: the app icon at
  96 pt (`NSApp.applicationIconImage`), `setupTitle` ("Sign in to Matrix"),
  one or two sentences of `setupBody`, then the fields at `.controlSize(.large)`
  with `.textContentType(.username)` and `.password`. The bottom bar holds
  Back (leading, `.buttonStyle(.glass)`, `.keyboardShortcut(.cancelAction)`)
  and Continue (trailing, `.buttonStyle(.glassProminent)`,
  `.keyboardShortcut(.defaultAction)`), as Setup Assistant places them.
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
- UIA prompts and the retired-device sheet as MAP §22.

States: discovery failed ("Couldn't find a Matrix server at example.org."
under the field); wrong password (the field shakes only without Reduce Motion,
and "The password is incorrect." under it); offline ("You're offline. Connect
to the internet to sign in."); server unsupported. VoiceOver: each page's
title is the window title; errors are announced. Checks: render of every
`SignInState`; OAuth flow unchanged (ES-S1 in W13.2).

### 3.23 First run

In the sign-in window after the account exists, one page each, every page
skippable with "Not Now" or "Skip for Now" (leading) and the primary action
(trailing): Verify This Mac (only with other devices); Keep Your Messages Safe
(recovery key, only without recovery); Get Notified (explains, then the system
permission prompt and the Login Items step, each explained first); Done. A
skipped step becomes a tier-2 footer line or a Settings badge. The main window
opens behind with skeleton rows (never a blocking progress screen). Checks:
render of each page; skipping each leaves the right footer line.

### 3.24 Settings window

- `NSTabViewController` with `tabStyle = .toolbar`, one `NSTabViewItem` per
  pane with its symbol (section 2.8), each hosting a SwiftUI grouped form
  [C18] in `NSHostingController` with `sizingOptions = [.preferredContentSize]`
  so the window resizes per pane. Title follows the pane; the zoom button is
  disabled; the window restores the last pane; ⌘, opens it; no settings button
  in the main window (HIG settings).
- Panes and contents: MAP §24's table (General, Accounts, Notifications,
  Privacy & Security, Media, Calls, Storage, Advanced). General holds Text
  size (a slider over the `TranscriptScale` steps with small and large "A"),
  Send read receipts [D17], Return key behaviour, Show Joins and Leaves
  default, link previews in unencrypted conversations, Screen invitations from
  unknown senders. `SettingsPane.appearance` becomes `.general`.
- Accounts: a Mail-style list (avatar, name, ID) with + and − under it on
  the left (200 pt), the selected account's grouped form on the right.

States: loading values (rows disabled for at most one frame, then filled);
background delivery needs approval (a row with "Allow in Login Items…" and the
tier-2 glyph); permission denied (a row with "Open System Settings…").
VoiceOver: panes are toolbar buttons with their names. Checks: tab style,
title, restoration, minimum sizes; lint ES4; renders of every pane; optional
XCUI audit (ES-S7).

### 3.25 Calls

- Video call window: `NSWindow` with `.fullSizeContentView`, transparent
  titlebar, remote video filling it (`RTCMTLNSVideoView`, aspect fill); a
  clear-glass capsule at the top leading corner with a 20 pt avatar and the
  name; the self view at the bottom leading corner (`callSelfView`,
  `selfViewRadius`); at the bottom trailing corner a row of 44 pt circles in
  one `NSGlassEffectContainerView`: microphone and camera (white circles with
  `mic.fill` in `systemOrange` and `video.fill` in `systemGreen` while on;
  clear glass with `mic.slash.fill` and `video.slash.fill` while off), screen
  share (`rectangle.on.rectangle`), more (`ellipsis`, the device menu), End
  (`xmark` on `callEnd`).
- Controls and the name capsule hide after 3 s without pointer movement, and
  stay while VoiceOver or Full Keyboard Access runs or a menu is open.
- Audio call: a window 360 × 420 with the 96 pt avatar, name in 22 bold,
  status ("Calling…", "Connecting…", "12:04") in 13 secondary, and the same
  control row centred.
- In-app ring mirror: a glass panel at the top trailing edge of the screen,
  360 × 72, avatar 40, "Alice Chen" and "Video Call" in two lines, Decline (red
  circle `phone.down.fill`) and Accept (green circle `video.fill` or
  `phone.fill`).
- Ended: the window keeps the end reason and Call Back until closed.
- Transcript call events: [C11].

Checks: `callWindowControlsAreLabelledAndActionable` unchanged; controls
auto-hide rules; render with a still image in place of the video view
(Metal views do not draw into `cacheDisplay`).

### 3.26 Media and gallery

- Click or Space on media opens ES's Quick Look window (CR-W11-2) with Quick
  Look's own toolbar (title = file name, share, full screen); arrow keys move
  through the conversation's media.
- Gallery window ("See All" in Details): Photos' grid style, square
  thumbnails with 2 pt gaps and day headers (`setupBody` weight semibold),
  the tabs Photos, Links, Documents in the toolbar as `NSToolbarItemGroup`
  with `role = .tabs`, "Search Older Messages" at the end.
- Files open in their default app through the decrypted temporary copy (ES
  1.5.9) with Save… and drag-out.

Checks: `galleryShowsExactlyUnredactedFilesAndEvictsRedacted` unchanged;
renders.

### 3.27 Notifications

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

Menu bar, in the HIG order (app, File, Edit, Format, View, app menus, Window,
Help):

| Menu | Items and keys |
|------|----------------|
| Fabric | About Fabric, Settings… ⌘,, Services, Hide Fabric ⌘H, Hide Others ⌥⌘H, Show All, Quit Fabric ⌘Q |
| File | New Message ⌘N, New Group or Room… ⇧⌘N, Browse Public Rooms… ⌘J, New Window, Close Window ⌘W, Print… ⌘P |
| Edit | Undo, Redo, Cut, Copy, Paste, Paste and Match Style ⌥⇧⌘V, Paste as Formatted Markdown, Delete, Select All, Find (Search ⌘F, Find Next ⌘G, Find Previous ⇧⌘G, Use Selection for Find without a key [D16]), Spelling and Grammar, Substitutions, Speech, Emoji & Symbols ⌃⌘Space |
| Format | Bold ⌘B, Italic ⌘I, Underline ⌘U, Strikethrough ⇧⌘X, Add Link… ⌘K, Inline Code ⌥⌘K, Quote, Bulleted List, Numbered List, Code Block |
| View | Show Sidebar ⌃⌘S, Show Details ⌥⌘I, All Conversations ⌃⌘1, People ⌃⌘2, Unknown Senders ⌃⌘3, Unread ⌃⌘4, spaces ⌃⌘5 to ⌃⌘9, Use Compact Rows, Show Times, Show Joins and Leaves, Bigger ⌘+, Smaller ⌘−, Actual Size, Enter Full Screen ⌃⌘F |
| Conversation | Reply ⌘R, Reply in Thread ⇧⌘R, Tapback ⌘T, Edit Last Message ⌘E, Mark as Read or Unread ⇧⌘U, Hide Alerts ⌥⌘M, Pin, Start Video Call, Start Voice Call, Next Conversation ⌃Tab, Previous Conversation ⌃⇧Tab, Next Unread ⌥⇧↓, Previous Unread ⌥⇧↑, Go to Pinned 1 to 9 ⌘1 to ⌘9, First Unpinned ⌥⌘1, Jump to Latest ⌘↓, Jump to First Unread ⇧PageUp, Back ⌘[, Forward ⌘], Verify Alice…, Leave Conversation… |
| Window | Minimize ⌘M, Zoom, Fabric ⌘0, Call Window, Bring All to Front |
| Help | Fabric Help, Export Logs…, Report a Problem… |

The Go and Room menus of ES go; their items move as listed. ⌥⌘R and ⇧⌘M and
⇧⌘T are freed. Menu item images stay automatic (hidden on macOS 27) except
the groups of section 2.8.

Checks: the ES menu test, updated by CR-W14-6: unique key equivalents, none
reserved, the standard text-system equivalents bound to their standard
actions except ⌘F (Search) and ⌘E (Edit Last Message), every item reachable
in the responder chain.

### 3.30 Alerts, sheets and confirmations

- `NSAlert` as a sheet on its window; title states the situation; the
  informative text only when needed; the default button trailing, Cancel to
  its leading side; destructive buttons named by their action with
  `hasDestructiveAction = true`; "Don't ask again" as
  `showsSuppressionButton`.
- Wording per MAP §30: Leave "Climbing Club"?; quit sheet "Fabric can't notify
  you while it's closed" with one row per reason and its fix button; Report
  Message (reason popup, text, Cancel, Report, then a thank-you sentence);
  Export Logs as a save panel with an accessory sentence; destructive
  consents name the consequence and only their button constructs the consent
  (ES DestructiveConsent).

Checks: `alertButtonsFollowTheHIGOrder` over every alert the code builds;
renders.

### 3.31 Empty, loading and error states

MAP §31's table is binding, using [C21]: No Conversation Selected
(`bubble.left.and.bubble.right`); No Conversations (New Message and Browse
Public Rooms buttons); empty filters; loading skeletons; store cannot open
(`externaldrive.badge.exclamationmark`, BannerCopy's sentence, its actions);
no search results; members partial.

### 3.32 Accessibility shape

ES 1.8.9 stands. The additions of MAP §32 are binding: labels start with the
sender ("You" for own), then time, text, edit, reactions and state; status,
reactions and "N Replies" are actions of the message, not separate stops;
unread marks and seals are in labels; Reduce Transparency and Increase
Contrast as section 3.0.

## 4. Implementation phase

### 4.1 Place in the plan

The order is:

```
W13.1 engine and agent hardening (revised, 4.6)
   │
   ▼
prototype checks P1 to P8 and owner checkpoint 1 (4.2, 5.7)
   │
   ▼
W14 wave A: W14.1 design system ─┬─ W14.2 verification harness
   │                              │
   ▼                              ▼
W14 wave B: W14.3 window shell, toolbar, menus, focus
   │
   ▼
W14 wave C: W14.4 to W14.13, in parallel (ten packages)
   │
   ▼
W14 wave D: W14.14 integration, critic loop, owner checkpoint 2
   │
   ▼
W13.2 UI-dependent final gates (new, 4.6)
```

W13.2 depends on W14.14, so it runs after wave 14 although its number is
lower. The plan runner executes packages as a dependency graph, and wave
numbers name packages rather than order them. PLAN's "Dependencies" rule
gets one sentence: "W13.2 depends on wave 14; it keeps its number because it
holds the final gates that W13 started." Wave 14 adds no engine work: its
packages may change FabricPresentation view models and FabricUI, FabricAppRole
and FabricPlatform presentation code, and request the few data-side changes of
4.5 as change records.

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
- A [P] token changes only in W14.1 (or W14.14 later), never in a surface
  package.

| ID | Title and goal | Owns | Depends on | Tier | Acceptance checks |
|----|----------------|------|-----------|------|-------------------|
| W14.1 | Design system: the tokens of sections 2.2 to 2.10, `DisplayOptions`, `TranscriptScale`, `BubblePalette`, components C1, C3, C5, C15, C18 (wrappers), C20 and C21, the relative-time styles of C4 and C7, and a component gallery renderer that draws every component in every state | `Sources/FabricUI/Design/` (new), `Sources/FabricUI/Forms/FormHosting.swift`, `Sources/FabricPresentation/Formatting/` | W13.1; checkpoint 1 | opus | `designTokensMatchTheSpecTables`; `colourRolesResolveInFourAppearances`; `textPairsMeetContrast` (exemptions exactly D24's four roles); `sentFillInterpolatesBetweenStops`; `oneLineBubbleIsThirtyPointsAtDefaultScale`; `onlyTheLastBubbleOfARunHasATail`; `bubbleWidthNeverExceedsTheMaximum`; `rightToLeftMirrorsSides`; `tailPathMatchesFrozenPoints`; `monogramInitialsFollowTheRules`; `roomMonogramColourIsStableAcrossRuns`; `relativeTimesFollowMessagesRules` (en_US, de_DE, ja_JP, ar_EG, fixed clock and zone); `displayOptionsReachFabricDrawing`; `componentGalleryRendersEveryStateInFourAppearances` (rubric part C); ES-B8 `layout.measure` with bubble insets within budget; the requested lint rule (no literal colour, font size or symbol name for a role of section 2 outside `Design/`) passes on the whole tree |
| W14.2 | Verification harness: `DesignScene` (the production `AppComposition` over a real transport to tuwunel), the design corpus, the render matrix runner with sidecars and sRGB output, the audits of 5.5, the critic packet builder | `Tests/FabricDesignTests/` (new target), `Sources/FabricTestHarness/Design/` (new), `Tests/Peers/design/` (new), `scripts/design-renders.sh` (new) | W13.1 | opus | `designCorpusSeedsEveryListedState` (each row of 5.2 found in Fabric's store after sync); `rendersAreSRGBAndWindowsNeverShow`; `renderOfTodaysWindowIsNotBlank`; `contrastSamplerFlagsTheDarkModeTextBug` (today's dark-mode render, where message text is near-black on near-black, must fail the sampler); `glassAuditFlagsGlassInContent`; `customViewAuditFlagsUnlistedViews`; `sidecarRecordsFramesColoursAndLabels`; `motionRecorderSeesOnlyOpacityUnderReduceMotion` (fixture view); `renderRunStopsEveryProcessItStarted` |
| W14.3 | Window shell: window chrome, split items, toolbar and title chip (P1's outcome), content-pane slots, narrow sidebar snap, menu bar of [S29], focus owners of CR-W14-5 | `Sources/FabricAppRole/Window/` (except the two files W14.12 takes in wave C), `Sources/FabricUI/Shell/` (new), `Sources/FabricUI/Menus/`, `Sources/FabricUI/Focus/` | W14.1, W14.2 | opus | `mainWindowChromeMatchesMessages`; `splitItemsAreSidebarContentInspector`; `sidebarSnapsToNarrowBelow220`; `titleChipFitsAndOpensDetails`; `contentPaneSlotsHostComposerCardAndOverlay`; `mainMenuFollowsTheSpecTable` (the updated ES menu test, CR-W14-6); `commandFFocusesSidebarSearchInsideTheShortcut`; `threadComposerFocusIsRestoredOnClose`; `windowTitleIsTheConversationName`; ES-B1 `app.coldLaunch`, `firstFrameMakesZeroRequestsAndZeroDecryptCalls` (C83, C74) and ES-B2 within budget; renders of [S3] at three sizes, light and dark |
| W14.4 | Sidebar: conversation rows, pinned grid, Filter menu and spaces, sidebar search and its suggestions, Unknown Senders, Low Priority, narrow and compact rows, the accounts section | `Sources/FabricUI/RoomList/` (except `MemberListViewController.swift`), `Sources/FabricUI/Focus/QuickSwitcher.swift` (removed), `Sources/FabricPresentation/RoomList/`, `Sources/FabricPresentation/Search/` | W14.3 | opus | `conversationRowGeometryMatchesTheSpec` (three variants); `rowLabelsCarryCountsAndState`; `everySwipeActionHasAMenuItemAndAKey`; `pinnedGridHoldsNineInTagOrder`; `dragToGridPinsAndDragOutUnpins`; `filterMenuListsFixedListsThenSpaces`; `twoHundredSpacesKeepTheMenuShort`; `outOfScopeMentionMarksTheFilterItem`; `unknownSendersHoldsInvitesFromStrangersWithMediaHidden`; `twentyFastKeysAfterCommandFAllReachSidebarSearch`; kept unchanged: `focusedRowSurvivesReorderAndWindowShift` (C102, R1-P16), `mouseSelectedRoomKeepsListUnfrozenAndReorders` (R2-PERFORMANCE-14), `roomListRendersEachCommittedSkeletonSegment` (R2-PERFORMANCE-09), filter under one frame for 5,000 rooms (SEARCH-06/07); ES-B11 within budget; renders of [S4], [S5], [S6], [S15] list rows, [S19] menu |
| W14.5 | Transcript: bubbles and runs, content kinds (C6), separators, status lines and receipts, typing, tapbacks and picker, replies and the thread overlay, sending states, decryption and authenticity states, identity cards, system events, room intro, read marker, floating buttons, popovers | `Sources/FabricUI/Timeline/`, `Sources/FabricUI/Accessibility/`, `Sources/FabricUI/Threads/` (new), `Sources/FabricPresentation/Timeline/`, `Sources/FabricPresentation/Threads/`, `Sources/FabricPresentation/Layout/` | W14.3 | opus | `bubbleRowsMatchTheSpecGeometry`; `runsBreakWhereTheSpecSays`; `lullInsertsASeparator`; `sentBubbleFillFollowsScrollPosition`; `plainBubblesInRoomsWithoutEncryption`; `receiptChangesDoNotRelayoutRows` (PERF-15); `everyOutgoingPhaseRendersItsRow` ([S12] table); `tapbackClusterPlacementAndOrder`; `tapbackPickerKeysOneToSix`; `richReplyQuoteScrollsToOriginal`; `threadOverlayOpensClosesAndReturnsFocus`; `reduceTransparencyMakesTheOverlayOpaque`; `reduceMotionLeavesOnlyOpacityAnimations`; `identityChangeCardSitsAtThePointOfChange`; kept unchanged: `accessibilityAuditFindsLabelsAndActionsOnEveryRow`, `messageFloodStaysWithinAnnouncementLimit`, `focusedRowSurvivesReorderAndWindowShift` (C102, R1-P16), `catchUpOf500MessagesShowsLatestWithGapThenFillsInOrder` (C53), `fuzzCorpusOf10000EventsRendersEveryRow` (C97), `idleUserIsNotFocusedThroughRealPublisher` (C5); ES-B2, ES-B3, ES-B4, ES-B6, ES-B8, ES-B11, ES-B13, ES-B14 and the new ES-B20 within budget; renders of [S7] intro, [S8] to [S10], [S12], [S14] transcript parts, [S15] intro |
| W14.6 | Composer: the glass capsule, Add menu, placeholders, context strip, attachment chips, notice line, autocomplete look, replacement bars | `Sources/FabricUI/Composer/`, `Sources/FabricPresentation/Composer/` | W14.3 | opus | `composerIsOneGlassGroupOfThree`; `composerGrowsToEightLinesThenScrolls`; `placeholderFollowsRoomEncryption`; `contextStripShowsAndEscapeCancels`; `replacementBarPerSituation` (C14 table); kept unchanged: `imeCompositionIsNeverSentOrTransformed` (C103), `returnDuringMarkedTextCommitsAndDoesNotSend`, `composerKeepsTextWhenInboxReportsDiskFull` (C54); ES-B5 and ES-B6 within budget; renders of [S11] |
| W14.7 | Details panel: the inspector shell, group, person and space content, member grid and full list, threads and pinned lists, media tabs, Change Name and Photo | `Sources/FabricUI/Details/` (new), `Sources/FabricUI/RoomList/MemberListViewController.swift`, `Sources/FabricPresentation/Members/` | W14.3 | opus | `detailsPanelOverlaysTheTranscript` (or resizes, per P3); `detailsContentPerKind`; `memberGridShowsEightThenShowAll`; `hideAlertsMapsToPushRules`; `fiveThousandMembersScrollWithinFrameBudget`; kept unchanged: `partialMemberListIsLabelledPartial`; panel key-view loop and accessibility audit; renders of [S13] per kind and tab |
| W14.8 | Settings window: toolbar panes, every pane as a grouped form, Accounts in Mail's layout, devices list, text size, read receipts | `Sources/FabricUI/Forms/Settings/`, `Sources/FabricUI/Forms/Notifications/`, `Sources/FabricUI/Forms/Storage/`, `Sources/FabricUI/Forms/Sessions/`, `Sources/FabricUI/Forms/Advanced/`, `Sources/FabricPresentation/Settings/` (except `HealthBanner.swift`), `Sources/FabricPresentation/Navigation/Destination.swift` | W14.3 | sonnet | `settingsWindowUsesToolbarPanes` (tab style, title per pane, zoom disabled, last pane restored); `everyPaneIsAGroupedForm`; `textSizeSliderStepsTheTranscriptScale`; `sendReadReceiptsAlsoControlsTyping` (D17); lint ES4; renders of [S24] every pane; ES-S7's SwiftUI audit recorded when run |
| W14.9 | Conversation forms: New Message pane with the To field, New Group or Room, Add Member, Room Settings, Change Name and Photo sheet contents, public rooms and space browser, report, leave and encryption alerts | `Sources/FabricUI/Forms/Rooms/`, `Sources/FabricUI/Compose/` (new), `Sources/FabricPresentation/Directory/` | W14.3 | sonnet | `newMessageCreatesOrReusesTheDirectChat`; `newGroupSheetFieldsAndFooters`; `invitePerPersonResults`; `roomSettingsSectionsAndReadOnlyRows`; `directoryStatesUseTheFederationWording`; `alertButtonsFollowTheHIGOrder` for its alerts; kept unchanged: W12.2's `upgradeShowsOneEntryCarriesTagsAndRules`, `aliasJoinNoDuplicateAndJoin504StillJoins`; lint ES4; renders of [S16], [S17], [S18], [S21] rows it owns |
| W14.10 | Sign-in, registration, re-authentication, first run, verification sheets, Verify This Mac, recovery key, own devices | `Sources/FabricUI/Auth/`, `Sources/FabricUI/Forms/Security/`, `Sources/FabricUI/Onboarding/` (new), `Sources/FabricPresentation/Security/`, `Sources/FabricPresentation/Session/` | W14.3 | sonnet | `everySignInStateRenders`; `firstRunStepsAreSkippableAndLeaveFooterLines`; `everyVerificationStepRenders`; kept unchanged: `everySecurityActionReachesTypedTerminalUnderInjectedFailures` (UI part), `dismissingDeviceRevokedSheetDeletesNothing` (C59), `keychainUnavailableShowsWaitingStateWithoutSignIn` (C56); lint L14 and ES4; renders of [S14] sheets, [S22], [S23] |
| W14.11 | Calls and media: FaceTime-style call windows, ring mirror, controls hiding, Quick Look window, gallery window | `Sources/FabricUI/Calls/`, `Sources/FabricUI/Media/` | W14.3 | sonnet | `callControlsHideAfterThreeSecondsExceptUnderVoiceOver`; `ringMirrorLayout`; `galleryWindowUsesTabsToolbarGroup`; kept unchanged: `callWindowControlsAreLabelledAndActionable`, `galleryShowsExactlyUnredactedFilesAndEvictsRedacted`; renders of [S25] (still image in place of video) and [S26] |
| W14.12 | Status and alerts: the three health tiers, footer lines, tier-3 cards, migration line, quit sheet, export logs, destructive consents, store-unavailable state | `Sources/FabricUI/Forms/Banners/`, `Sources/FabricUI/Forms/Support/`, `Sources/FabricPresentation/Settings/HealthBanner.swift`, `Sources/FabricAppRole/Window/MigrationProgress.swift`, `Sources/FabricAppRole/Window/ExportLogsSheet.swift` | W14.3 | sonnet | `everyBannerFactMapsToItsTier` (MAP §20 table); `atMostOneTierThreeCardPerAccount`; `footerShowsTwoLinesThenMore`; the W11.4 banner tests per `DeliveryProblem`, updated to tiers; kept unchanged: `damagedUiDatabaseKeepsBackgroundDeliveryOffAndDrafts` (R1-IC-15); `alertButtonsFollowTheHIGOrder` for the quit sheet and consents; renders of [S20], [S30], [S31] store state |
| W14.13 | Notifications and Dock: communication notifications behind the Q2 check, actions per the HIG, Dock badge and menu | `Sources/FabricPlatform/Notifications/`, `Sources/FabricAppRole/Dock/` (new), `Sources/FabricAppRole/AppDelegate.swift` | W14.3 | opus | `communicationNotificationsWorkInTheSignedBundle` (opt-in `platform` suite; its result is recorded as a fact and picks the branch); `communicationIntentCarriesSenderAvatarAndConversation` (recording presenter); `notificationActionsFollowTheHIGTable`; `dockMenuListsMentionsThenNewMessage`; the PN suites that use the presenter pass unchanged |
| W14.14 | Integration and final review: the full render matrix, the critic loop, cross-surface fixes, the accessibility and contrast sweep, owner checkpoint 2 | while it runs, any file under `Sources/FabricUI/`, `Sources/FabricAppRole/` and `docs/design/` that a finding names (it is alone in its wave), including the checkpoint 2 entry of `docs/design/approvals.md` | W14.1 to W14.13 | opus | every surface of the matrix passes the rubric with no blocker and no major; every audit of 5.5 clean on the whole matrix; `accessibilityAuditPassesOnEverySurface`; the optional XCUI `swiftUIFormsPassAccessibilityAudit` (ES-S7) run once and its result recorded; ES-B1 to ES-B6, ES-B8, ES-B11, ES-B13, ES-B14 and ES-B20 run once in the bench suite as a smoke check (the gate is W13.2); checkpoint 2 approval recorded in `docs/design/approvals.md` |

Ten packages run in wave C, the standing limit for concurrent agents.

## 5. Verification

### 5.1 What is checked, and by whom

Every surface is checked without the owner's hands. The checks run in
process: no window is ever shown on screen, no screen is captured, and
nothing asks for a permission (no Screen Recording, no XCUITest except the
optional ES-S7, no Instruments, no notification or keychain prompts). The
owner looks twice, at the two checkpoints of 5.7.

| Layer | Checks | Runs in |
|-------|--------|---------|
| Tokens and components | exact values, geometry, contrast of every role pair | `unit` (W14.1) |
| Surfaces with real data | renders of the matrix in 5.3, with sidecars | `design` suite (W14.2's harness, every W14 package's renders) |
| Structure | the audits of 5.5 over every render's view tree | `design` |
| Behaviour | keyboard, focus, VoiceOver labels and actions, motion keys | `ui` and `design` |
| Performance | the ES benches each package names | `bench`, gated again in W13.2 |
| Look | the vision critic's rubric (5.6) against Messages references | per package, then W14.14 over the whole matrix |
| Taste and glass on a real screen | owner checkpoints 1 and 2 | 5.7 |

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

The harness injects two production constants: `TranscriptRules.lullInterval`
becomes 2 s (the corpus pauses 3 s where it wants a separator), and
`RoomListRules.quietMemberThreshold` becomes 50 (so the 60-member public room
arrives with Hide Alerts on). For labels such as "Yesterday" and weekday
names, renders of the same data are repeated with the presentation clock
advanced by one and by three days.

| # | Content | Made by | Shows |
|---|---------|---------|-------|
| 1 | Accounts: Omar Abdulla (`@me`), Alice Chen, Bob Martinez, Priya Nair, Sam Taylor, Mallory Quinn, Release Bot, 60 members `m01` to `m60`, and a second Fabric account "Omar (Work)" | harness registration (raw UIA) | names, monograms, two accounts |
| 2 | DM with Alice: encrypted, verified (SAS between Fabric and Alice's nio device), 20 messages in runs, a photo, own last message read by Alice | nio and Fabric's composer | verified seal, Read 9:41 AM, gradient over a full transcript |
| 3 | DM with Bob: encrypted, unverified; Bob typing; own last message rejected by the fault proxy (403) | nio, fault proxy | typing bubble, Not Delivered, red icon menu |
| 4 | Design Review: encrypted group of 5, runs, a rich reply, a thread of 5 replies with 1 unread, reactions (own heart, three thumbs up, ‼️, 🎉, a message with 12 reactions of 5 kinds), an edit, a redaction, a photo, a PDF, a voice message, a poll, a location, a code block, a mention of you, an `@room`, an emoji-only message, a lull | nio `send_event` with the relation types, uploads through `raw_request` | most of [S8] to [S10] |
| 5 | Weekend Climbing: unencrypted group of 4 with a link preview (`previews: .localFixtures`) | nio | green own bubbles, "Unencrypted Message", link card |
| 6 | Fabric Community: unencrypted public room of 60 with joins and leaves and bot notices | nio, harness | large-room rules, collapsed churn, notices, hollow dot |
| 7 | Space "Fabric Team" with subspace "Design", three joined rooms and one not joined; twelve further small spaces | nio | Filter menu spaces, sections, "1 more conversation to join" |
| 8 | Invites: Sam to "Book Club" (known), Mallory to "Free Crypto" with an avatar and a topic link (stranger) | nio | invite rows, Unknown Senders with media hidden, invite bar |
| 9 | Release Planning tagged low priority; six conversations tagged favourite | Fabric's own actions | Low Priority section, pinned grid |
| 10 | Old Project upgraded (tombstone) | nio `raw_request` to the upgrade endpoint | upgrade card and bar |
| 11 | Announcements: read-only by power levels | nio | "Only admins can send messages" |
| 12 | Knock Club: knock join rule, in the directory | nio | Ask to Join, Request sent |
| 13 | An undecryptable message in Design Review from a second Priya device that never shares its key | nio | `lock.slash` bubble and its Why popover |
| 14 | DM with Priya: verified, then Priya resets her identity; a send that the trust policy blocks | EI harness helpers, Fabric's composer | identity card, "Not Sent · Priya has a new device", paused composer bar |
| 15 | A send delayed 5 s; an upload throttled; a period with the network cut | fault proxy | Sending…, pending bubble, progress bar, "Offline · Fabric will reconnect", gap row "Offline" |
| 16 | Federation faults: a join of `#remote:remote.test` answered 502; a join refused by an ACL; a directory of `remote.test` answered 502 | fault proxy (the harness runs tuwunel without federation, so this is a weaker oracle: real client, real server, injected answers) | the [S21] wording |
| 17 | Health: a soft logout (401 `M_UNKNOWN_TOKEN` with `soft_logout`), notifications not authorized (presenter double), disk full (BB storage fault) | fault proxy, doubles | tiers 1 to 3 |
| 18 | Large account: `seeded(.largeAccount)` (3,000 rooms), W13.1's template | harness | list at scale, skeleton segments |
| 19 | Sign-in variants: password, OAuth (`oauth: .native`), SSO, registration with a token | `InstanceVariant` | every `SignInState` |

`designCorpusSeedsEveryListedState` fails if any row is missing from Fabric's
store after sync, so a render can never pass on absent data.

### 5.3 The render matrix

| Set | Surfaces and states | Appearances | Sizes | Other |
|-----|---------------------|-------------|-------|-------|
| A, every state | every row of every state table in section 3, and every component state in the W14.1 gallery | light, dark | 1100 × 720 | s = 1.0 |
| B, window sizes | main window with no selection, Design Review, Weekend Climbing, the thread overlay open, Details open, the sidebar narrow | light, dark | 760 × 480, 1100 × 720, 1680 × 1050 | |
| C, Increase Contrast | every render of set A | HC light, HC dark (`NSAppearance(named: .accessibilityHighContrastAqua)` and `.accessibilityHighContrastDarkAqua`, plus `DisplayOptions.increaseContrast`) | 1100 × 720 | |
| D, Reduce Transparency | main window, thread overlay, Details, composer, sidebar footer | light, dark | 1100 × 720 | `DisplayOptions.reduceTransparency` |
| E, text size | the transcript states of set A | light | 1100 × 720 | s = 2.0 and 2.5 |
| F, row styles | sidebar standard, compact, narrow | light, dark | 1100 × 720 | |
| G, locales (W13.2) | main window, Settings, sign-in | light | 1100 × 720 | `ar` (right to left), `de_DE` |
| H, scale | the large account's list at the top, the middle, and while segments commit | light | 1100 × 720 | |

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
   The conversion matters: the probe showed the raw bitmap is in the
   display's colour space and is written without a profile, so `systemBlue`
   reads as (62, 143, 247) instead of (0, 136, 255).
6. It writes a sidecar JSON next to the PNG: window size, appearance, display
   options, scale, and for every view its class, frame in window
   coordinates, visibility, alpha, whether it is glass (and its style), its
   resolved layer colours in sRGB, its text runs (string, font, size,
   weight, colour), its accessibility role, label and actions, and its next
   key view; for bubbles also the run position, tail flag and fill stops.
7. Windows stay off screen for the whole run (`isVisible` stays false, as in
   `AppScene`), and the suite stops tuwunel, the proxy and the peers at the
   end.

Known limits, from the probe of 2026-10-08 (`.build/design/probe` in the
worktree):

- Glass and materials draw as opaque fallbacks offscreen: an
  `NSGlassEffectView` becomes a near-white or near-black shape with a
  hairline (about #FBFBFB and #1C1C1C), a glass `NSButton` draws only its
  symbol, and the sidebar material is flat grey (about #F0F0F0 and #282828). Renders therefore prove
  structure, geometry, content colour and text. Glass is proved by the view
  tree (`GlassAudit`, sidecar) and judged by eye only at checkpoint 2, on the
  owner's screen.
- A forced high-contrast appearance switches Fabric's own colours but not the
  system's (`systemBlue` and `labelColor` resolved unchanged in the probe).
  Set C therefore checks Fabric's colour pairs; the system controls' own
  high-contrast drawing is the system's job.
- Metal views draw nothing into `cacheDisplay`, so call renders put a still
  image view where `RTCMTLNSVideoView` goes.
- SwiftUI forms render correctly (today's `settings.png` and `sign-in.png`
  came from this method), but their accessibility tree is empty in process
  (ES E8). They are audited by lint ES4 and, optionally, by ES-S7.
- Optional, not required for any Done: renders with the system's real Reduce
  Transparency and Increase Contrast, by letting `FabricTestDriver` switch
  them in System Settings > Accessibility > Display, journaled and restored
  like its other settings. That needs a new driver command (a change record
  on W0.7's driver) and runs only in the opt-in `platform` suite.

### 5.5 Automated checks

| Check | Asserts | Over |
|-------|---------|------|
| Token tests | every value of sections 2.2 to 2.10 | W14.1 unit tests |
| Geometry | from sidecars: one-line bubble 30 ± 0.5 pt at s = 1; radius; gaps of 3 and 10 × s; bubble edges at 20 and 55 pt; the maximum-width rule; row heights 78, 52 and 86; avatar sizes; pinned grid metrics; toolbar item order and the centred chip; composer heights per line count; inspector width; card width | every render |
| `GlassAudit` | every glass view or glass bezel sits inside an allowed host (toolbar, composer container, floating button host, details top bar, tapback picker, call controls, invite bar); none descends from the transcript's document view, a table row, a card or the room intro | every render |
| `CustomViewAudit` | every `NSView` subclass in the tree is AppKit's, SwiftUI's, or listed in section 2.1 or in a package's registered list with a reason | every render |
| `ColourAudit` | every resolved colour maps to a role of section 2.6 within ΔE 1 for that appearance, or belongs to an image; `systemRed` appears only on `failure` and destructive buttons | every render |
| `SymbolAudit` | every symbol image is in section 2.8's table and exists on this Mac | every render |
| `ContrastSampler` | for each text run: its sidecar colour against the background sampled from the render around the run (median of the run frame's border pixels); 4.5:1 for small text, 3:1 for large text and meaningful glyphs; only D24's exemptions | sets A and C |
| Role pair contrast | exact ratios for every text and background role pair in four appearances | W14.1 unit tests |
| `AccessibilityAudit` | ES's audit, extended: every interactive element has a role and a label; row and message labels match [C4] and [S8]; custom actions and rotors present; no hover-only action; announcements capped | every AppKit surface |
| `KeyViewLoopAudit` | following `nextValidKeyView` from the initial first responder reaches every enabled control of the surface and returns | every surface |
| Menu test | the updated ES menu test (CR-W14-6) | `unit` |
| `MotionRecorder` | with `DisplayOptions.reduceMotion` on, the layers that animate during send, receive, tapback, overlay open and typing gain only `opacity` animation keys, and typing gains none; with it off, the expected keys appear | `design` |
| Lint | no literal colour, font size or symbol name for a role of section 2 outside `Design/`; ES4 labels | `lint` |
| Benches | the ES rows each package names | `bench` |

### 5.6 The critic rubric

A vision-capable critic agent applies this rubric to each surface, per
package and then over the whole matrix in W14.14.

Inputs for one surface: the PNGs of all its states in the matrix, their
sidecars, its section of this spec and the component sections it uses, and
the references: the owner's screenshots in `.build/design-refs/owner/` (ground
truth when present), Apple's guide art kept in the worktree's
`.build/refs/apple/` (the main window, pinned grid, thread, group details,
composer and context-menu images, and FaceTime's call and history images),
and the prototypes the owner approved at checkpoint 1.

Output, structured: for every item below, pass, fail or not applicable; for a
fail, its severity, the file and the region in points, what is wrong, and the
token or component that fixes it.

Severity:

- **Blocker.** Structure or placement differs from Messages or from this spec
  (a missing or extra element, wrong side, wrong order); a component other
  than the specified one; glass in the content layer; red misused; text
  clipped, overlapping or illegible; a state missing or showing wrong or
  placeholder data; layout broken at one of the matrix sizes; a difference
  between light and dark other than colour.
- **Major.** A metric off its token by more than 2 pt or 15 percent,
  whichever is larger; a wrong type role (size or weight); a wrong colour
  role; a symbol that is not SF Symbols or not the one in section 2.8;
  wording that differs from Messages or from this spec; edges or baselines
  misaligned by more than 1 pt where the spec aligns them; the same thing
  treated two ways on two surfaces.
- **Minor.** Polish the critic would change that this spec does not decide.

A surface passes with no blocker and no major. Minors go to W14.14's list.

The critic never judges glass translucency from a render (5.4); it judges
that glass is present where section 2.9 says, with the right shape.

Global items, for every surface:

| Item | Question |
|------|----------|
| G1 | Next to Apple's main window art, are the same regions in the same places: sidebar (Filter top trailing, search, pins, rows), transcript (Compose leading, chip centred, Call trailing), composer at the bottom? |
| G2 | Is the sidebar edge to edge, with no inset slab and no gap at the window edges? |
| G3 | Is there no visible window title, and a title chip only with a conversation open? |
| G4 | Is glass present exactly on the elements of section 2.9 and absent elsewhere? |
| G5 | Are bubbles, rows and cards flat colours without shadows or borders (except Increase Contrast edges)? |
| G6 | In healthy states, are there no lock icons (except the room intro), no banners and no warning glyphs? |
| G7 | Is red used only for Not Delivered and destructive buttons? |
| G8 | Does every text use a role of section 2.2, with no Light weights and no all-caps (except "HA HA")? |
| G9 | Do margins and gaps match section 2.3 within tolerance? |
| G10 | Do names, previews and times share baselines and columns, and do bubble edges align per side? |
| G11 | Are symbols SF Symbols, template on glass, matching the weight of the text beside them? |
| G12 | Do light and dark have the same layout, with no dark-on-dark or light-on-light text? |
| G13 | In Increase Contrast renders, are the edges present and every text pair clearly legible? |
| G14 | Are the words Messages' where Messages has them, title case on buttons and menus, sentence case in descriptions, "conversation" per D14, names instead of Matrix IDs where a name exists? |
| G15 | Is every state of the surface's table rendered, and is each distinct? |
| G16 | Is there no more chrome than Messages has, apart from the tunings of section 1.3? |

Surface items:

| Surface | Items |
|---------|-------|
| [S3] | Toolbar items exactly Filter, Compose, chip, Call (Show Sidebar only when collapsed); chip avatar above capsule, or the D6 fallback; transcript visibly continues under the toolbar area; composer floats with the transcript visible behind its row; at 760 × 480 nothing overlaps and the inspector overlays. |
| [S4] | Row height and avatar size per D5; unread dot in the gutter, centred on the avatar; time on the name's baseline; two preview lines; hairline starts at the text column; selected row is the system's rounded accent selection with white text; pinned grid three columns with names under; Low Priority closed. |
| [S5], [S6] | The Filter button is a glass circle at the sidebar's top trailing corner; scope name shown only when scoped; search field capsule across the sidebar; results grouped with headings; coverage note once at the end. |
| [S8] | Sent bubbles trailing, received leading; one-line bubbles are capsules; tails only on run ends; sender name above the first bubble, avatar beside the last (groups only); 3 pt gaps inside runs, larger between; separators centred with a bold day; status line only under the newest own message; sent bubbles lighter near the top than near the composer (or flat, if D2's fallback was taken); green own bubbles only in Weekend Climbing; no per-person name colours. |
| [S9] | Rich reply: outlined quote on the original sender's side, connector line, smaller text; thread root "N Replies" in accent; overlay blurs the transcript (or is opaque under Reduce Transparency) with the thread column centred and the composer reading "Reply". |
| [S10], [S12] | Typing bubble at the end with three dots; Read and Delivered texts; Not Delivered in red with the icon outside the bubble on the leading side; waiting states never red. |
| [S9] tapbacks ([C9]) | Badges overlap the top corner away from the sender; own reaction blue, others grey; at most three badges then a count; heart pink on grey. |
| [S11] | Plus circle, capsule field, emoji circle, all the same height on one line; placeholder per D4; the field grows upward with the circles staying at the bottom; context strip inside the field. |
| [S13] | Close top leading, Edit top trailing; large avatar and bold name centred; three round action buttons; tabs as a capsule segmented control; grouped boxes with concentric corners; member grid three across with Add. |
| [S14] | Identity card in the transcript, not a banner; verification sheet one column with the default button trailing; emoji large with names under. |
| [S20] | Tier 1 and 2 in the sidebar footer, tier 3 as one card above the transcript; nothing red. |
| [S22], [S23] | One task per page; large title; Back bottom leading, Continue bottom trailing and prominent; app icon at the top. |
| [S24] | Toolbar panes with symbols and labels; the title is the pane's name; grouped forms with switches trailing and footers in secondary text. |
| [S25] | Remote video full bleed; name capsule top leading; self view bottom leading; control circles bottom trailing with red End. |
| [S26] | Quick Look's own window; the gallery as a square grid with day headers. |
| Others | Each bullet of the surface's section in 3 is one item. |
| Component gallery | Each component's metrics and states from section 2.11 as items; the bubble path is smooth with a single cusp at the tail tip; the monogram initials are optically centred. |

Process: a package runs its renders and the critic; it fixes and re-renders
until its surfaces pass, at most five rounds, then it stops and reports the
open findings to the orchestrator instead of looping.

### 5.7 Owner checkpoints

**Checkpoint 1: direction, before W14.1.** After the prototype phase, the
owner receives, in one message:

- the prototype renders: main window light and dark, the details panel,
  Settings on the Notifications pane, sign-in;
- variant renders for D2 (gradient and flat), D3 (green and blue own bubbles
  in an unencrypted room), D5 (78 and 52 pt rows) and D6 (chip and fallback),
  where the prototype phase produced them;
- the [CP1] decisions of section 1.4, each with its default;
- one paste-ready prompt, in the approval format the owner asked for, that
  their computer-use agent can follow, asking for "approve" or a change per
  item, and asking for the Messages screenshots listed below.

The answers go into section 1.4 (the Confirm column) and into
`docs/design/approvals.md`, which the checkpoint step creates. Screenshots the owner provides go into
`.build/design-refs/owner/` and replace [P] values in W14.1.

Screenshots requested from the owner, of their own Messages on macOS 27 (only
conversations they are happy to share, or a test conversation; Fabric's
tooling never captures the screen):

1. The main window with a group conversation, light and dark.
2. A long one-to-one transcript scrolled so sent bubbles sit near the top and
   near the composer (gradient check, D2).
3. A group's details panel, and the Photos tab.
4. A message with tapbacks from several people, and the ⌘T picker open.
5. A thread opened from "N Replies".
6. The Control-click menu on a message.
7. The composer with three lines of text, and while editing a sent message.
8. The sidebar dragged narrow.
9. View > Show Times turned on.
10. Messages Settings > General.

**Checkpoint 2: final screenshots, end of W14.14.** After the rubric passes
over the whole matrix, the owner receives contact sheets per surface (light
and dark), the Increase Contrast and window-size sets, the rubric summary,
and the signed `build/Fabric.app` to run against the corpus server or their
own account. They approve or list changes, and drop their own screenshots of
Fabric's main window in light and dark, at both ends of the Liquid Glass
slider, into `.build/design-refs/owner/fabric/`. The critic compares those
with the references for glass fidelity, the one thing renders cannot show.
Changes become one W14.14 round; approval is recorded in
`docs/design/approvals.md`, and W13.2 starts after it.

### 5.8 Verification map

| Surface | Package | Renders (sets) | Specific checks beyond the audits |
|---------|---------|----------------|-----------------------------------|
| [S3] window, toolbar | W14.3 | A, B, C, D | chrome and toolbar assertions, sidebar snap, ES-B1, ES-B2 |
| [S4] list | W14.4 | A, C, F, H | row geometry, labels, swipe and menu parity, ES freeze tests |
| [S5] Filter, spaces | W14.4 | A, C | menu contents and keys, mention indicator |
| [S6] search | W14.4 | A, C | first responder in the shortcut, one-frame filter |
| [S7] chip, intro | W14.3, W14.5 | A, B, C | chip fit (P1) |
| [S8] transcript | W14.5 | A, B, C, E | bubble geometry, gradient by scroll, ES-B2 to B4, B6, B8, B11, B13, B14 |
| [S9] threads | W14.5 | A, B, C, D | open, close, focus return, ES-B20 |
| [S10] receipts, typing | W14.5 | A, C | PERF-15, announcements |
| [S11] composer | W14.6 | A, C, D, E | IME rules, heights, ES-B5, ES-B6 |
| [S12] sending states | W14.5 | A, C | the phase table |
| [S13] details | W14.7 | A, B, C, D | content per kind, member scale |
| [S14] encryption | W14.5, W14.10 | A, C | identity card, every verification step |
| [S15] invites | W14.4, W14.5, W14.6 | A, C | media hidden for strangers |
| [S16] directory | W14.9 | A, C | federation wording |
| [S17], [S18] forms | W14.9 | A, C | lint ES4, alert order |
| [S19] accounts | W14.4 | A | menu section, title |
| [S20] health | W14.12 | A, C, D | tier mapping |
| [S21] federation | W14.9, W14.5 | A | wording table |
| [S22], [S23] sign-in, first run | W14.10 | A, C, G | every state, skip paths |
| [S24] settings | W14.8 | A, C, G | toolbar panes, restoration |
| [S25] calls | W14.11 | A, C | controls hiding |
| [S26] media | W14.11 | A, C | gallery tests |
| [S27] notifications | W14.13 | none (system UI) | content and action tables, the Q2 platform check |
| [S28] Dock | W14.13 | none | Dock menu test |
| [S29] menus | W14.3 | none | menu test |
| [S30] alerts | W14.9, W14.12 | A, C | HIG button order |
| [S31] empty states | each owner | A, C | present for every empty case |
| [S32] accessibility | W14.5, W14.14 | all | `AccessibilityAudit`, key-view loop |

## Appendix A. API verification

The language doc's probes (LANG appendix) cover the window, split view,
toolbar, glass, corner, list, text, colour, accessibility, symbol, menu,
media, motion and SwiftUI APIs it names. This spec's probes,
`.build/design/probe/spec_check.swift` and `spec_check2.swift`, typecheck
with `xcrun swiftc -typecheck -target arm64-apple-macos27.0` against
MacOSX27.0.sdk (exit status 0), and cover the APIs this spec adds:

- Split view and window: overriding
  `splitView(_:constrainSplitPosition:ofSubviewAt:)` in an
  `NSSplitViewController` subclass; `NSSplitViewItem.preferredThicknessFraction`
  and `holdingPriority`; `NSWindow.setFrameAutosaveName`, `minSize`,
  `subtitle`, `titlebarAppearsTransparent`, `standardWindowButton(_:)`,
  `toolbar?.isVisible`; `NSToolbar.insertItem(withItemIdentifier:at:)` and
  `removeItem(at:)`; `NSToolbarItem.view` and `badge = .indicator`;
  `NSMenuToolbarItem.menu`; `NSToolbarItem.style = .prominent` with
  `backgroundTintColor`; `NSToolbarItemGroup.role = .tabs`;
  `NSTitlebarAccessoryViewController.preferredScrollEdgeEffectStyle`;
  `NSVisualEffectView` `blendingMode = .withinWindow`, `material =
  .contentBackground` and `.menu`, `state`.
- Controls: `NSTabViewController.tabStyle = .toolbar`,
  `NSTabViewItem(viewController:)` with `image`;
  `NSHostingController.sizingOptions = [.preferredContentSize]`; `NSPopover`
  `behavior = .transient`; `NSTokenField.tokenStyle = .rounded`;
  `NSProgressIndicator` `.bar` and `.spinning`; `NSSwitch`; `NSAlert` with
  `showsSuppressionButton` and `NSButton.hasDestructiveAction`;
  `NSMenuItemBadge(count:)`, `NSMenuItem.badge`, `subtitle`,
  `keyEquivalentModifierMask`; `NSButton.setButtonType(.pushOnPushOff)` with
  `bezelStyle = .glass`, `borderShape = .capsule`; `NSCollectionViewFlowLayout`;
  `NSTableViewRowAction` with `image` and `backgroundColor`;
  `NSTableView.style = .sourceList`, `rowSizeStyle = .custom`;
  `NSTableCellView.backgroundStyle`; `NSScrollView.drawsBackground`;
  `NSApplication.orderFrontCharacterPalette(_:)`; `NSSharingServicePicker`;
  `NSCursor.pointingHand`; `NSWorkspace.icon(for:)`;
  `NSApplicationDelegate.applicationDockMenu(_:)`;
  `NSView.viewDidChangeEffectiveAppearance()`; `NSView.toolTip`,
  `focusRingType`; `NSAccessibility.post(element:notification: .layoutChanged)`;
  `NSAppearance(named:)` with `.accessibilityHighContrastAqua` and
  `.accessibilityHighContrastDarkAqua`; `NSApp.userInterfaceLayoutDirection`;
  `NSDockTile.badgeLabel`.
- Drawing: `CAShapeLayer` with `NSBezierPath.cgPath`; `CAGradientLayer` with
  a mask; `CALayer.cornerCurve = .continuous`; `CASpringAnimation` (mass,
  stiffness, damping, `settlingDuration`); `CAKeyframeAnimation`;
  `CATransaction.setDisableActions(_:)`;
  `NSClipView.postsBoundsChangedNotifications` and
  `NSView.boundsDidChangeNotification`; `NSView.displayLink(target:selector:)`;
  `NSTextField.maximumNumberOfLines`, `lineBreakMode`; every
  `NSFont.preferredFont(forTextStyle:)` style; `monospacedSystemFont`;
  `NSColor.systemIndigo`, `.systemTeal`, `.systemMint`, `.systemCyan`,
  `.systemBrown`, `.systemPink`, `.systemPurple`, `.systemOrange`,
  `.systemGray`, `blended(withFraction:of:)`, `placeholderTextColor`,
  `linkColor`; `NSBitmapImageRep.converting(to:renderingIntent:)` and
  `retagging(with:)`; `NSNotification.Name.NSCalendarDayChanged`.
- Media and system: `QLPreviewPanel.shared()`, `QLThumbnailGenerator`,
  `AVPlayerView.controlsStyle`, `CIFilter.qrCodeGenerator()`,
  `LPLinkView`, `ASWebAuthenticationSession`; `INPerson`, `INImage`,
  `INSendMessageIntent` with `speakableGroupName` and
  `conversationIdentifier`, `INInteraction.donate`,
  `UNMutableNotificationContent.updating(from:)`.
- SwiftUI: `Form` with `Section` header and footer and
  `.formStyle(.grouped)`; `Toggle` `.toggleStyle(.switch)`; `Picker`
  `.pickerStyle(.menu)`; `LabeledContent`; `.textSelection(.enabled)`;
  `.buttonStyle(.glassProminent)` and `.glass`; `.controlSize(.large)`;
  `.keyboardShortcut(.defaultAction)` and `.cancelAction`;
  `.font(.largeTitle.bold())`; `TextField` and `SecureField` with
  `.textContentType(.username)` and `.password`; `ProgressView`;
  `ContentUnavailableView(_:systemImage:description:)`; `.monospacedDigit()`;
  `.symbolRenderingMode(.hierarchical)`;
  `.contentTransition(.symbolEffect(.replace))`; `.accessibilityLabel`;
  `ConcentricRectangle` and `.containerShape(.rect(cornerRadius:))`.

Two probe lines needed adjusting, both mistakes in the probe and not missing
API: `#selector(NSView.display)` is ambiguous in Swift (it was replaced by an
unambiguous selector), and `containerShape(_:)` takes a
`RoundedRectangularShape`, which `ConcentricRectangle` is not (the spec uses
`ConcentricRectangle` only as a shape to fill).

All 73 SF Symbol names this spec uses exist on this Mac (each checked with
`NSImage(systemSymbolName:accessibilityDescription:)`).

## Appendix B. Questions for the owner

1. Approve or change each [CP1] decision of section 1.4: D2 gradient, D3
   green bubbles in rooms without encryption, D4 placeholders, D5 row height,
   D7 Details as an inspector without a toolbar button, D8 spaces in the
   Filter menu, D13 Settings as toolbar panes, D14 "conversation", D15 ⌘K for
   links and the switcher in ⌘F, D16 ⌘E for Edit Last Message, D17 one switch
   for receipts and typing, D20 no hover bar, D24 Messages' bubble contrast in
   standard contrast.
2. Provide the screenshots of 5.7, above all the dark-mode received bubble
   colour (#3A3A3C is a guess) and the gradient check.
3. Approve the plan change of 4.6 (W13.1 split, new W13.2 after wave 14), so
   the rows can be written into `docs/PLAN.md` on `develop`.
4. Question Q2 of the surface map stays open until W14.13's platform check:
   do communication notifications work in Fabric's signed bundle without an
   embedded provisioning profile?
