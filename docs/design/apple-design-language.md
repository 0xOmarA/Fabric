# Apple design language for Fabric (macOS 27)

Status: design direction, research stage. Nothing here changes app code on
`develop`.

Revision 3 note (2026-10-28). The owner replaced the Messages look with a
modern Slack (owner decision 19). DESIGN.md revision 3 takes Slack's structure:
the rail, the sectioned list, the channel header and tabs, message rows, the
hover bar, threads in a side card, the composer. It keeps Apple's Liquid Glass
as the finish. This document's sections about Messages' own look (bubbles,
the title chip, the sidebar rows, Messages' colours and metrics) no longer
apply, and DESIGN.md wins wherever the two differ. Its guidance on glass,
materials, vibrancy, the system controls, accessibility settings and the
public API that draws each of them still holds. DESIGN.md 2.9 applies it to
the new frame, with `.build/redesign/glass/design.md` and `api.md` as the
newer references.

This document describes what gives Messages on macOS 27 its look and feel, and
the system design language around it, precisely enough to rebuild it with
public AppKit and SwiftUI API. Messages comes first. The conventions of System
Settings, FaceTime, Photos, Quick Look and Apple's account flows follow, for
the surfaces Messages has no answer for.

It pairs with `docs/design/surface-map.md`. The surface map fixes structure,
placement, wording and the Matrix tuning of every surface. This document fixes
the visual language: materials, colours, shapes, metrics, type, symbols,
motion and accessibility behaviour, each with the API that produces it. Where
the two disagree on a visual point, this document has the newer evidence, and
section 1 lists the one correction that matters most.

## 0. Sources and how much to trust each number

Every claim carries a tag.

| Tag | Source | Trust |
|-----|--------|-------|
| [SDK] | MacOSX27.0.sdk headers and the AppKit, SwiftUI and SwiftUICore `.swiftinterface` files. Every API in this document was also typechecked with `xcrun swiftc -typecheck -target arm64-apple-macos27.0` against probe files kept in the worktree's `.build/lang/verify`, which is not committed. | High. Behaviour described in a header comment is quoted as such. Visual behaviour still needs a prototype. |
| [guide] | The text of Apple's *Messages User Guide for macOS 27* and *FaceTime User Guide for macOS 27*, support.apple.com/guide/messages and /facetime, read 2026-10-08. | High. Apple's own description of the shipping app. |
| [Art] | Artwork in Apple's *Messages User Guide for macOS 27* and *FaceTime User Guide for macOS 27* (support.apple.com, read 2026-10-08), measured with ImageMagick. Point sizes come from calibration: in the close-up images, bubble text and menu text have the same cap height, and the menu font is 13 pt on this Mac (`NSFont.menuFont(ofSize: 0)`), which gives 1.64 px per point. The full-window image is drawn at half that, 0.82 px per point. | Good to about 1 pt above 20 pt and half a point below. Colours are exact samples of Apple's art, which is a light-mode render. |
| [Bundle] | Public resources of `/System/Applications/Messages.app` and ChatKit (`/System/iOSSupport/System/Library/PrivateFrameworks/ChatKit.framework/Resources`): asset names, the slicing insets and named colour values that `assetutil --info` prints, and English strings in the `.loctable` files. Read only. Nothing was copied into the repository, and Fabric ships none of it. | High for what exists. Names and values show intent, not always the Mac rendering. |
| [HIG] | Human Interface Guidelines pages fetched as DocC JSON on 2026-10-08, including the June and September 2026 revisions. | High. |
| [Web] | apple.com/os/macos and the MacStories macOS 27 overview. | Good for what changed in 27. |
| [Probe] | Values printed on this Mac (macOS 27.0.1) by small `NSFont`, `NSColor` and control-metric probes that never order a window on screen. | High for this Mac. |
| [Recall] | Memory of Messages on macOS 15 and 26. | A hypothesis to check. |

The owner's screenshot folder, `.build/design-refs/owner/`, was empty when
this was written. It now holds 80 dark-mode captures of Messages on macOS
27.0.1 (no light captures will come). They override every [Art] and [Recall]
value here; section 0.1 lists the corrections, and `docs/design/DESIGN.md`
section 2.12 holds the measurements with their coordinates.

Study copies of the Apple artwork used here are in the worktree's
`.build/refs/apple/` (guide images, FaceTime images, apple.com images) and the
HIG text in `.build/lang/hig/txt/`. Neither is committed.

Messages on the Mac is a Mac Catalyst app that runs in the Mac idiom
(`UIUserInterfaceIdiomMac` is true in its Info.plist) [Bundle]. Its transcript
code and assets come from ChatKit, the iOS framework, but are laid out at Mac
metrics. That is why the Mac numbers below are smaller than the iOS asset
sizes ChatKit carries.

### 0.1 Corrections from the owner's screenshots

The owner's 80 dark-mode captures of Messages on macOS 27.0.1
(`.build/design-refs/owner/dark/` in the main checkout, never committed) were
measured on 2026-10-08 for `docs/design/DESIGN.md` revision 2, whose section
2.12 lists every value with its file, pixel coordinates and sRGB sample. Where
this document disagrees with the captures, the captures win. Captures are cited
by number ("09" is `09-opened-conversation.png`); their personal content is
never described. No light-mode captures will come, so light values come only
from system definitions.

| Section | Was | The captures show |
|---------|-----|-------------------|
| 2.1 | Sidebar about 310 pt; Filter circle about 34 pt; search 34 pt | 320 pt; a 36 pt Filter circle whose trailing edge is level with the search field's; a 35.5 pt search capsule inset 8 pt (09) |
| 2.1 | Rows about 78 pt; text column about 73 pt | 86 pt rows, selection inset 10 pt from each side, 40 pt avatar at 28 pt, text column at 74 pt, time 22 pt from the edge (08, 09) |
| 2.1 | Pinned avatars about 71 pt, pitch about 100 pt | 72 pt avatars with a soft shadow on a 104 pt pitch; a partial row is centred; names 11 pt in secondary grey; a group pin is a composite of two member avatars, not a monogram (09, 42, 50b) |
| 2.2 | Title chip avatar 40 to 50 pt over a 24 to 27 pt capsule, inside a tall toolbar row | a 40 pt avatar over a 29 pt capsule, spanning 7.5 to 73 pt from the window top, while the toolbar's 36 pt circles are centred at 26 pt in a row of about 52 pt: the chip overhangs the row by about 21 pt (09); groups show a small composite above "N People" (50a) |
| 2.3 | Unread dot in the leading gutter | 10 pt, centred 19 pt from the sidebar edge and level with the row's centre; white on a selected row (08) |
| 2.3 | Muted conversations | `bell.slash` sits at the end of the first preview line, under the time (09) |
| 2.3 | Filter menu: Manage Filtering, Unknown Senders and lists on ⌃⌘1 to ⌃⌘5 | Messages, Spam and Recently Deleted as scopes with icons, then a "Filter By" header with Unread, then Manage Filtering; no key equivalents shown; the toolbar circle looks the same when a filter is on and the pinned grid hides (41a, 41b) |
| 2.4, 2.5 | Details overlays the transcript | a 300 pt edge-to-edge column that narrows the transcript; the chip re-centres and the call button moves left (33, 34a, 50b) |
| 2.4 | Details content | close circle and Edit capsule; a 60 pt avatar (a composite for groups) and a 22 pt bold name; 36 pt action circles 16 pt apart; text tabs with a selected pill and no track; boxes of 47 pt rows 16 pt apart; in groups a member grid of 70 pt avatars with Add (a `plus` on a grey circle) before the switch boxes; Photos as a three-column grid with a bottom glass bar (33, 34a, 34b, 50b) |
| 4.2 | One-line bubble about 30 pt, insets 12 and 7 | 32 pt, insets 12 and 8, corner radius 16 continuous (09, 10a, 13); body text 13 pt is confirmed by width matching against CoreText (09) |
| 4.1 | Tail beside the bubble | the tail curls under the bubble inside its sender-side corner, tip about 7 pt in from the edge and 5.5 pt below the bottom (09) |
| 4.2 | Maximum width about 60 percent | a 720 pt received bubble in a 1,408 pt transcript did not wrap (10b), so there is no smaller cap; 60 percent stays consistent |
| 4.3 | Dark received bubble about #3A3A3C (guess) | #3B3B3D sampled (09, 29b); #3A3A3C stands |
| 4.3 | Sent gradient from #409CFF to systemBlue across the window | the shift is subtle: about #3E9AFF near the top to #1F95FF near the composer, which ChatKit's two stops reproduce if the window spans only 60 percent of the gradient (09, 10a) |
| 4.4 | Sender names about 10 to 11 pt | 10 pt regular, 12 pt inside the bubble's leading edge; avatar 28 pt at 20 pt, bubble at 55 pt (50a) |
| 4.5 | Separators "**Wed** 9:41 AM" with a bold day | the whole line is 10 pt semibold: "Today 8:42 AM", "Saturday 1:38 AM", "Fri, Aug 28 at 11:30 AM"; every system event has its own time line above it (09, 10a, 50a) |
| 4.6 | Status line 11 pt | "Delivered" is 10 pt semibold, aligned 16 pt inside the bubble's trailing edge; an edited newest message reads "Delivered • Edited" with Edited in accent; history toggles to "Hide Edits" (09, 19a, 19b) |
| 4.7 | Tapback badges 24 pt with flat grey glyphs; one-row palette | 28 pt badges centred 8 pt above the bubble top near the corner away from the sender; colourful, dimensional glyphs (pink heart, yellow thumbs up, orange thumbs down, blue HA HA, red !!, purple ?); own badge blue with a white glyph; the context menu starts with two palette rows (the six classics, then recent emoji and an add-emoji item), then Tapback Details…, Reply…; the picker dims the window, shows a capsule of 36 pt circles scrolling into recents, a separate emoji circle and an attribution panel near the top centre (12, 13, 14, 50c) |
| 4.8 | Replies show a strip; thread overlay column with a Done capsule | Reply opens an overlay over the dimmed, blurred transcript showing the original, with the composer placeholder "Reply"; the expanded thread uses the full transcript width with its own date line and no Done button; a connector hook drops from the original's tail (09, 16, 17, 19b) |
| 4.9, 4.10 | Link cards and files tinted like the sender's bubble | file cards are grey even when sent (89 pt, 59 pt thumbnail); a link preview is its own card with an image-derived light footer and dark text; received audio shows as a file card with a save circle; consecutive photos form a fanned stack or a pile with "N Photos" that opens an in-transcript grid (10a, 26a, 27b, 27d, 27e, 29b, 30b, 50a) |
| 4.12 | System events 11 pt | 10 pt regular, each with its own 10 pt semibold time line (10a, 20) |
| 4.14 | Edit and unsend | editing happens in place: the bubble becomes a glass field with an `xmark` circle before it and an accent checkmark circle after it, the rest dimmed (18); unsend leaves a centred "You unsent a message" (20) |
| 5 | Plus and emoji about 32 pt | 30 pt circles and a 32 pt field, 11 pt margins, 10 pt gaps (09); with attachments the field grows into a rounded rectangle with 176 × 124 pt previews (25, 27a); polls are composed in an options box inside the composer (49a) |
| 6 | Row preview, time and separator sizes | row name 13 bold, preview 12, time 12 (with U+202F before AM), pinned names 11, separators and status 10 semibold, details title 22 bold, tabs 11 (width matching, 09, 33) |
| 8 | Monograms: grey gradient | a violet-grey gradient, about #6B6779 to #433B60 in dark (09, 50a); groups use member composites |
| 10.2 | Menu images hidden | Messages shows images on the first group of its message menu and on Share… (12) and on the Filter menu's items (41a) |
| 12.1 | Settings as System Settings grouped forms | Messages 27 keeps the classic form: right-aligned labels with colons, checkboxes, pop-ups, a seven-step text size slider (45a); DESIGN.md D13 makes the choice a checkpoint 1 decision |
| 13 | Empty states as `ContentUnavailableView` | the sidebar's search uses the symbol style ("No Results", 40); the transcript pane uses a text-only title in 26 pt bold secondary with small buttons (44) |

Answers to section 14: (1) received #3B3B3D, transcript #1E1E1E, sidebar about
#262628 to #27262F as rendered; (2) yes, subtly, see 4.3 above; (3) 32 pt,
13 pt, insets 12 and 8; (4) 86 pt rows, 40 pt avatar, 10 pt dot at 19 pt; (5)
40 pt avatar over a 29 pt capsule, overhanging the toolbar row; (6) a capsule
of circles above the bubble with the window dimmed, and the Control-click menu
carries its own palette rows; (7) in place, as a glass field; (8) not captured;
(9) a 300 pt column, tabs Info, Backgrounds, Photos, Links (groups), Documents;
(10) not captured.

Messages features in the captures that Fabric does not have (voice message
recording, effects, backgrounds, Send Later, Apple stickers, Genmoji, Image
Playground, Spam, Recently Deleted, Unknown Senders, Find My location, Contact
Key Verification, translation) stay described here as Messages' behaviour
only. DESIGN.md section 1.4 excludes them from Fabric.

## 1. What macOS 27 changes, and the correction for the surface map

macOS 27 "Golden Gate" keeps Liquid Glass and tunes it. The changes that touch
Fabric:

1. **Sidebars run edge to edge.** Apple: "sidebars now extend edge to edge"
   [Web]. MacStories: they "extend to the edges of their windows, removing the
   gap where underlying content could show through" [Web]. macOS 26 drew the
   sidebar as a floating inset glass slab. In 27 it is a full-height pane
   flush with the window's top, bottom and leading edges. Apple's Messages art
   shows exactly that: a light grey sidebar, about #EDEDED in light mode,
   touching the window frame [Art]. The surface map's "floating glass sidebar"
   wording describes macOS 26 and should read "edge-to-edge sidebar".
   `NSSplitViewItem(sidebarWithViewController:)` produces the 27 look by
   itself [SDK].
2. **Glass is user-tunable.** "A new slider lets you easily customize how
   Liquid Glass looks", from ultraclear to fully tinted [Web]. The HIG adds
   that the regular and clear variants change "if people choose a preferred
   look for Liquid Glass in their device's settings" [HIG materials]. System
   glass and `NSGlassEffectView` follow the slider. Fabric must not stack its
   own blur or tint layers to "fix" glass, and must test both ends.
3. **Uniform toolbars, tighter window corners, a more distinct active
   window** [Web]. The system draws all three.
4. **Sidebar icons take colour again.** "By default, sidebar icons use your
   app's accent color" [HIG sidebars, June 2026].
5. **Menu item images are hidden by default.** The `NSMenuItem.image` header
   says: "in macOS 27 and later, AppKit determines the visibility of menu item
   images, and will typically hide images. Use the `preferredImageVisibility`
   property with the `.visible` constant to specify that an image should
   always be visible" [SDK]. The HIG now says to use menu icons "sparingly and
   with purpose" and to give "icons for all menu items in a group, or none of
   them" [HIG menus, June 2026].

New API in macOS 27 that this document uses [SDK]:

| API | Use in Fabric |
|-----|---------------|
| `NSGlassEffectView.effectIsInteractive` | Glass that responds to clicks: composer field, glass buttons built from views. |
| `NSView.cornerConfiguration` (override the getter), `NSViewCornerConfiguration`, `NSViewCornerRadius.containerConcentric(_:)`, `viewDidChangeEffectiveCornerRadii()` | Corners concentric with the window or a glass container: media cards, the details panel's grouped boxes. |
| `NSSegmentedControl.role = .tabs`, `NSToolbarItemGroup.role = .tabs` | The details panel's tab switcher. |
| `NSMenuItem.preferredImageVisibility` | Keeping the few menu icons Fabric wants. |
| SwiftUI `textInputBorderShape(.capsule)`, `TextFieldStyle.bordered`, `PickerStyle.tabs`, `GeometryProxy.concentricCornerRadii`, `swipeActions(edge:allowsFullSwipe:content:onPresentationChanged:)` on any view with `swipeActionsContainer()`, `ToolbarContent.contentMarginsRemoved(_:)` | The same jobs when a surface is written in SwiftUI. |

System colours on this Mac changed with Liquid Glass and are worth knowing
exactly [Probe]: `systemBlue` is #0088FF light and #0091FF dark,
`systemGreen` #34C759 and #30D158, `systemRed` #FF383C and #FF4245,
`controlAccentColor` with the default accent is #007AFF, `labelColor` is
black or white at 85 percent, `secondaryLabelColor` black at 50 or white at
55 percent, `separatorColor` 10 percent, `textBackgroundColor` #FFFFFF and
#1E1E1E.

## 2. The Messages window

### 2.1 Anatomy

```
┌───────────────────────────────┬───────────────────────────────────────────────────┐
│ ● ● ●                    (≡)  │ (✎)                 ( ◯ )                    (▭◁) │
│ (🔍 Search                  ) │                ( Hiker Neighbors › )              │
│                               │ ┄┄┄┄┄┄┄┄┄ soft scroll edge under the controls ┄┄┄ │
│   (◯)      (◯)      (◯)       │      Orkun                                        │
│  Ashley   Olivia    Will      │ (◯) ( I can't wait to hear about your trip! )     │
│   (◯)      (◯)    ┌─(◯)─┐     │                          ( Yay for being home! )  │
│  Dawn     Rico    │Hiker│     │                       ( Guess who I ran into! )   │
│                   └─────┘     │                        ┌───────────────────┐      │
│ ● (◯) Fleur Lasseur  9:41 AM  │                        │      photo        │      │
│       Thanks again for taking │                        └──────────────────◢┘      │
│       the kids this weekend!  │                                         Delivered │
│       ─────────────────────── │                                                   │
│   (◯) Christine Huang 9:18 AM │ (+) ( iMessage                      ┃┃┃ )   (☺)   │
└───────────────────────────────┴───────────────────────────────────────────────────┘
  edge-to-edge sidebar            transcript, content layer, glass controls above it
```

The window has no visible title. The transcript runs to the top and bottom of
the window, under floating glass controls. The sidebar runs full height
[Art].

Measured layout of the full-window guide image, which shows a window about
990 x 745 pt [Art]:

| Element | Value |
|---------|-------|
| Sidebar width | about 310 pt [Art]; 320 pt in the owner's captures (0.1) |
| Titlebar row | traffic lights and the Filter button share one row, centred about 26 pt from the top |
| Filter button | glass circle about 34 pt [Art]; 36 pt, its trailing edge level with the search field's, in the owner's captures (0.1) |
| Search field | capsule about 34 pt tall [Art] (35.5 measured), 8 pt inset from both sidebar edges |
| Pinned grid | 3 columns, avatars about 71 pt, column pitch about 100 pt, row pitch about 110 pt, name centred under the avatar at about 11 pt |
| Selected pin | accent-filled rounded rectangle behind avatar and name, about 89 x 110 pt, small corner radius, about 5 pt in the art, white name |
| Conversation row | pitch about 78 pt [Art]; 86 pt in the owner's captures (0.1), with a two-line preview, avatar 40 pt, avatar's leading edge 28 pt from the sidebar edge, text column 74 pt in |
| Row separator | 1 px hairline from the text column to about 20 pt short of the trailing edge, so it never runs under the avatar |
| Row time | trailing-aligned about 20 pt from the sidebar's trailing edge, on the name's baseline |
| Transcript side margins | about 20 pt, including the tail |
| Floating transcript buttons | glass circles about 35 to 37 pt |
| Title chip | avatar 40 pt above a 29 pt glass capsule holding the name and a faint `chevron.right`, spanning 7.5 to 73 pt from the window top (owner's captures, 0.1) |

These numbers are larger than AppKit's defaults for the same jobs. A source
list's default row is 32 pt and its large size 40 pt [Probe]. Messages' rows
are custom, about twice that, because they carry an avatar and a two-line
preview. Fabric's current 52 pt row with a 40 pt avatar is close in spirit,
but Messages is roomier. The owner's captures settle it at 86 pt (0.1).

### 2.2 Window chrome

What Messages does [Art]: hidden title, transparent unified toolbar, content
under the toolbar, no titlebar separator, controls floating as glass.

| Rule | API [SDK] |
|------|-----------|
| Content runs under the titlebar | `window.styleMask.insert(.fullSizeContentView)` |
| No visible title, but keep one for the Window menu and VoiceOver | `window.title = conversationName`, `window.titleVisibility = .hidden` |
| Unified toolbar, no separator line | `window.toolbarStyle = .unified`, `window.titlebarSeparatorStyle = .none`, and `titlebarSeparatorStyle = .none` on each `NSSplitViewItem` |
| Toolbar sections follow the sidebar divider | `NSToolbarItem.Identifier.sidebarTrackingSeparator` in the toolbar's item list |
| Toolbar items render as glass automatically | plain `NSToolbarItem` with an SF Symbol `image`, `isBordered = true`; do not draw backgrounds behind them. The HIG: "Prefer system-provided symbols without borders" and "Reduce the use of toolbar backgrounds and tinted controls" [HIG toolbars] |
| Title chip centred over the transcript | `NSToolbar.centeredItemIdentifiers = [titleItemID]` with a custom item view: an avatar `NSImageView` above an `NSButton` with `bezelStyle = .glass`, `borderShape = .capsule` |
| Content scrolls under the top controls with a soft fade | automatic for a scroll view under a toolbar on macOS 26 and later [HIG scroll views]; Apple's thread art shows text blurring under the title chip [Art] |
| No customisation | `toolbar.allowsUserCustomization = false`, `displayMode = .iconOnly` |
| Key actions keep their place when narrow | `NSToolbarItem.visibilityPriority = .high` for Compose and Details |

The toolbar has three items over the transcript in Messages: Compose at the
leading edge of the transcript section (`square.and.pencil`), the title chip in
the centre, FaceTime at the trailing edge (`video`) [Art]. The Filter button
sits over the sidebar (`line.3.horizontal.decrease`) [Art, guide]. The surface
map adds Details (`info.circle`) next to the call button; that is a Matrix
addition, since Messages opens details from the title chip.

The probe measured a unified toolbar window's titlebar plus toolbar at 66 pt
and the compact style at 40 pt on this Mac [Probe]. Messages' title chip, with
its avatar above the capsule, is taller than a normal toolbar item and
overhangs the content. A prototype must confirm whether a custom toolbar item
view can do that or whether the avatar needs a titlebar accessory
(`NSTitlebarAccessoryViewController`, whose `preferredScrollEdgeEffectStyle`
is new in 26.1).

### 2.3 Sidebar

**Material.** The system sidebar, full height and edge to edge in 27. Fabric
draws no background: `NSScrollView.drawsBackground = false`, table
`backgroundColor = .clear` [SDK]. The HIG notes that Liquid Glass "appears more
opaque in larger elements like sidebars to preserve legibility" [HIG color].

**Search field.** A capsule across the sidebar under the titlebar row [Art],
"at the top of the sidebar" [guide]. Results replace the list, grouped by type:
conversations, collaborations, links, photos, locations and documents.
Matching terms are bold [guide].
API: an `NSSearchField` (`borderShape = .capsule`, `controlSize = .large`)
inside an `NSSplitViewItemAccessoryViewController` added with
`sidebarItem.addTopAlignedAccessoryViewController(_:)`, so the list scrolls
under it with the system edge effect; `preferredScrollEdgeEffectStyle =
.automatic` [SDK].

**Pinned grid.** Large circular avatars, three per row, names under them,
"in a section at the top of the Messages sidebar" [guide, Art]. Up to nine
pins: "You can pin up to 9 conversations" [Bundle]. ⌘1 to ⌘9 open
them [guide]. Selection is an accent-filled tile, #0088FF in the art [Art].
[Recall] for activity on pins: an unread pin shows a blue dot at the avatar's
leading top, the newest incoming message floats above the avatar in a small
bubble, typing shows the three-dot bubble there, and a group pin shows the
recent speakers' small avatars around its edge.
API: an `NSCollectionView` with a flow layout as the list's first section, or
a custom header view. Selection colour `NSColor.selectedContentBackgroundColor`
when the window is key and `unemphasizedSelectedContentBackgroundColor`
otherwise [SDK]. Drag to the top pins and drag out unpins [guide], which is
`NSDraggingDestination` on the grid.

**Conversation rows.** Avatar, bold name, trailing time on the name's line,
two-line preview in secondary colour, hairline separators from the text column
[Art]. Unread is "a dot" [guide]: [Recall] a blue dot in the leading gutter,
vertically centred on the avatar, which is why the avatar sits about 28 pt in
[Art]. [Recall] times read as the time today, "Yesterday", a weekday within a
week, then a short date.
API: view-based `NSTableView` with `style = .sourceList`, `rowSizeStyle =
.custom`, a fixed `rowHeight` and `selectionHighlightStyle = .regular` [SDK].
Custom rows do not follow the system's sidebar size setting. Put labels on
`labelColor` and `secondaryLabelColor`; an `NSTableCellView` then switches them
to white automatically when its `backgroundStyle` becomes `.emphasized` on a
selected row in a key window.

**Row extras.** Hide Alerts shows [Recall] `bell.slash` in tertiary colour
beside the time. A failed last message shows red "Not Delivered" [Bundle
string] with `exclamationmark.circle.fill`. Typing replaces the preview with
the typing bubble [Recall].

**Swipe actions.** "Swipe right with two fingers on the conversation in the
sidebar, then click the Mark as Unread button"; swipe left for Hide Alerts
[guide]. API: `tableView(_:rowActionsForRow:edge:)` returning
`NSTableViewRowAction`s with `message.badge.filled.fill` and `bell.slash.fill`
images [SDK]. Colours [Recall]: blue for unread, indigo for Hide Alerts, red
for delete.

**Narrow sidebar.** Dragged narrow, the sidebar becomes a single column of
avatars about 40 pt with truncated names under them, such as "Hiker Nei...",
and no previews [Art, the formatting image]. API: watch the sidebar's width in
`viewDidLayout` and switch row layout at a threshold; `NSSplitViewItem`
`minimumThickness` keeps it from going narrower than the avatar column.

**Filter.** The Filter button opens a menu: Manage Filtering, Unknown Senders,
and the lists that ⌃⌘1 to ⌃⌘5 select: all, known senders, unknown senders,
unread and recently deleted [guide]. API: `NSMenuToolbarItem` with
`showsIndicator = false` in the sidebar section of the toolbar [SDK]. Section
5 of the surface map puts Matrix spaces in this menu.

### 2.4 Details panel

Apple's art of a group's details [Art]:

```
╭───────────────────────────────╮
│ (✕)                    (Edit) │  glass circle, glass capsule
│              (◯)              │  large avatar
│          Rico Family          │  title, bold
│      (📞)   (📹)   (✉︎)       │  grey filled circles
│        ( Info ) Backgrounds   │  tab switcher, selected tab is a glass capsule
│ ╭───────────────────────────╮ │
│ │ Share My Location         │ │  grouped box, accent text
│ ╰───────────────────────────╯ │
│   (◯)      (◯)      (◯)       │  members, 3 per row, name under each
│  Ashley    Dawn    Olivia     │
│   (◯)      (+)                │
│   Will     Add                │
╰───────────────────────────────╯
```

The panel background samples #EBEDEE over white, the grouped box #DDDDDE, the
action circles #DBDCDD [Art]. It opens from "the contact or group icon at the
top of the conversation" [guide] or ⌥⌘I [guide]. Messages' redesigned details
have tabs Info, Photos, Links, Documents, Locations, Wallet and Backgrounds;
Photos filters All, Photos, Videos, Screenshots; Links toggles Grid and List
[Bundle, RedesignedDetails strings]. Members can be removed with Control-click
or a two-finger left swipe; "Leave this Conversation" sits below the member
list; "Hide Alerts" is a checkbox [guide].

API [SDK]:

- `NSSplitViewItem(inspectorWithViewController:)`. Set
  `automaticallyAdjustsSafeAreaInsets = true` on the transcript's item. The
  header says that with it "other items such as sidebars or inspectors may
  appear overlaid on top of this item's viewController", which gives the
  floating glass panel over the transcript instead of a squeezed column.
- Toggle with `NSToolbarItem.Identifier.toggleInspector` and a View menu item
  on ⌥⌘I.
- Close and Edit: `NSButton` with `bezelStyle = .glass`, `borderShape =
  .circle` for close (`xmark`) and `.capsule` for Edit.
- Tabs: `NSSegmentedControl` with `role = .tabs` (27), `borderShape =
  .capsule`; in SwiftUI `Picker` with `.pickerStyle(.tabs)` (27).
- Grouped boxes: a view filled with `NSColor.quaternarySystemFill`, corners
  from `cornerConfiguration` returning
  `.uniformCorners(radius: .containerConcentric(10))` so they stay concentric
  with the panel (27).
- Member grid: `NSCollectionView`. Avatars as in section 8.

### 2.5 Narrow and wide windows

- Narrow: the sidebar first shrinks to its avatar column, then collapses when
  the window gets too small. `canCollapseFromWindowResize` is true by default
  for sidebars [SDK]. The owner's captures show the details panel as a
  300 pt column that narrows the transcript, not an overlay (0.1).
- Wide: bubbles stop growing. The longest sent bubble in Apple's art is about
  415 pt in a transcript about 695 pt wide, roughly 60 percent [Art]. Extra
  width becomes margin on the side opposite the bubble.
- Full screen: same structure; the floating controls stay.

## 3. Liquid Glass in Messages

### 3.1 Where glass is, and where it is not

| Glass | Not glass |
|-------|-----------|
| Toolbar buttons: Filter, Compose, FaceTime [Art] | Bubbles. "Don't use Liquid Glass in the content layer" [HIG materials] |
| Title chip capsule [Art] | Transcript background: white in light mode [Art], `textBackgroundColor` |
| Sidebar search field [Art] | Avatars, pinned tiles, conversation rows |
| Composer: plus button, field, emoji button [Art] | Link preview cards, photos, file bubbles |
| Tapback picker [Recall] | Date separators, status lines, system events |
| Details panel and its close and Edit buttons [Art] | Conversation backgrounds, which belong to the content layer |
| Menus, popovers, sheets and alerts, all drawn by the system | |

The sidebar is a large system material surface, not a Fabric-drawn glass
view.

### 3.2 Layering

Three layers, back to front:

1. **Content.** The transcript, with its background and bubbles, and the
   sidebar's list contents.
2. **Structural material.** The edge-to-edge sidebar. In the transcript, a
   conversation background can extend under the sidebar with
   `NSBackgroundExtensionView` [SDK], as the HIG suggests for content behind
   sidebars [HIG sidebars].
3. **Floating controls.** Glass toolbar items at the top, the composer at the
   bottom, the details panel at the trailing edge. Content scrolls beneath
   them, and a scroll edge effect keeps them legible.

Neighbouring glass shapes that belong together share one container so they
render in one pass and can merge when they move. The composer's plus, field
and emoji button are one group. API: `NSGlassEffectContainerView` with
`spacing` about 8 [SDK]. The header: it "merges descendants together if the
views are sufficiently similar and within the proximity specified in
spacing". Toolbar grouping is the system's job.

### 3.3 Appearance, accessibility and the 27 slider

| Condition | System glass | What Fabric must do |
|-----------|--------------|---------------------|
| Light and dark | adapts to the content behind it; "symbols and text on these elements follow a monochromatic color scheme" [HIG color] | Symbols on glass use `labelColor` or the default template tint. No coloured symbols on glass except status. |
| Glass slider, ultraclear to tinted (27) | follows the setting [Web, HIG] | Nothing extra. Test both ends with long transcripts and media behind the composer. |
| Reduce Transparency | system glass and materials become opaque | Any blur Fabric draws itself, such as the thread overlay's blurred transcript, becomes solid `windowBackgroundColor`. Read `NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency` and observe `NSWorkspace.accessibilityDisplayOptionsDidChangeNotification` [SDK]. |
| Increase Contrast | glass gains defined edges; dynamic colours resolve their high-contrast variants | Bubble colours switch to the high-contrast pairs in section 4.3. Use `NSColor(name:dynamicProvider:)` and resolve with `appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])` [SDK]. |
| Clear glass over media | highly translucent | Only over photos and video, such as call controls. Add a 35 percent black dimming layer when the content behind is bright [HIG materials]. |

### 3.4 Glass API reference [SDK]

AppKit:

- `NSGlassEffectView`: `contentView`, `cornerRadius` (default 8 [Probe]),
  `tintColor`, `style` (`.regular`, `.clear`), `effectIsInteractive` (27).
  The header warns that only `contentView` is guaranteed to sit inside the
  glass; do not add other subviews.
- `NSGlassEffectContainerView`: `contentView`, `spacing`.
- `NSButton`: `bezelStyle = .glass`, `borderShape` (`.automatic`, `.capsule`,
  `.roundedRectangle`, `.circle`), `tintProminence` (`.automatic`, `.none`,
  `.primary`, `.secondary`), `controlSize` up to `.extraLarge`. Measured
  heights: regular 24, large 28, extra large 36 [Probe].
- `NSTextField.borderShape`, `NSSegmentedControl.borderShape`.
- `NSToolbarItem.style = .prominent` with `backgroundTintColor` for one primary
  action per toolbar, on the trailing side [HIG toolbars].
- `NSBackgroundExtensionView`: `contentView`, `automaticallyPlacesContentView`.
- `NSScrollEdgeEffectStyle` (`.automatic`, `.soft`, `.hard` in Swift) on
  `NSSplitViewItemAccessoryViewController.preferredScrollEdgeEffectStyle` and
  `NSTitlebarAccessoryViewController.preferredScrollEdgeEffectStyle` (26.1).
  AppKit has no scroll-view-level setter; the edge effect comes from the
  accessory or bar above the scroll view.

SwiftUI: `glassEffect(_:in:)`, `Glass.regular`, `.clear`, `.identity`,
`.tint(_:)`, `.interactive(_:)`, `GlassEffectContainer(spacing:)`,
`glassEffectID(_:in:)`, `glassEffectUnion(id:namespace:)`,
`glassEffectTransition(_:)`, `buttonStyle(.glass)` and `.glassProminent`,
`scrollEdgeEffectStyle(_:for:)`, `scrollEdgeEffectHidden(_:for:)`,
`backgroundExtensionEffect()`, `safeAreaBar(edge:alignment:spacing:content:)`,
`ToolbarSpacer`, `sharedBackgroundVisibility(_:)`.

## 4. The transcript

### 4.1 Bubble shape

- One line: a full capsule, corner radius half the height [Art, Bundle].
- Several lines: a rounded rectangle whose radius stays about 15 pt on the
  Mac, the same as a one-line bubble's half height [Art]. ChatKit's iOS-scale
  mask uses 18 pt [Bundle]. A two-line bubble is about 46 pt tall [Art].
- Continuous corners, not circular arcs.
- The tail is a small hook at the bottom corner on the sender's side:
  bottom-trailing for sent, bottom-leading for received. It adds about 6 pt
  of width on that side. ChatKit's mask is 55 x 35 pt at iOS scale with cap
  insets 17, 24, 17, 30 for top, left, bottom and right, which puts the tail in
  the 6 pt difference between the left and right insets [Bundle].
- Only the last bubble of a consecutive group has a tail. ChatKit ships
  `tailless` variants of every mask for that [Bundle], and the art shows two
  stacked received bubbles where only the lower one has a tail [Art].
- A `stroked` variant, outline only, exists for every shape [Bundle]. The
  thread art uses it for the quoted original of a reply: a thin outline in the
  sender's colour with smaller blue text inside [Art].
- Photos take the bubble shape, tail included, with no padding [Art].

API: draw Fabric's own path. A `CAShapeLayer` mask built from an
`NSBezierPath` with continuous corners (`CALayer.cornerCurve = .continuous`
for tailless bubbles) and a drawn tail. Fabric must not use Apple's mask
images.

### 4.2 Bubble metrics

All at Messages' default text size [Art, calibrated at 1.64 px per point]:

| Measure | Value |
|---------|-------|
| Body text | 13 pt regular, the same size as menu text |
| One-line bubble height | about 30 pt [Art]; 32 pt in the owner's captures (0.1); each extra line adds about 16 pt |
| Horizontal text inset | about 12 pt |
| Vertical text inset | about 7 pt [Art]; 8 pt in the owner's captures |
| Gap between bubbles in one group | about 3 pt |
| Gap between groups | larger, about 8 to 12 pt [Recall] |
| Maximum bubble width | about 60 percent of the transcript width |
| Received avatar | 28 pt circle, bottom-aligned with the last bubble of the group, about 7 pt from the bubble |
| Sender name | about 10 to 11 pt, secondary colour, above the first bubble, aligned with the bubble's text |

Everything scales with the transcript text size, which the user changes with
⌘+ and ⌘−, "Make the text bigger" and "Make the text smaller" [guide]. macOS
has no Dynamic Type [HIG typography], so this per-app control is how Messages
meets the HIG's ask to let people "enlarge text by at least 200 percent" [HIG
accessibility]. Fabric does the same: a transcript scale factor, 0.85x to
2.5x, applied to every size in this section. (DESIGN.md D36 replaces this
with Messages' seven slider steps, 10 to 26 pt body, after the owner's
capture 45a.)

### 4.3 Bubble colours

**Sent bubbles change colour with their position in the window.** In Apple's
art, sent bubbles near the top of the transcript sample #53C2FA and #50BFFC,
and a sent bubble near the composer samples #1E99FD [Art]. ChatKit defines two
stops for the blue bubble [Bundle]:

| Stop | Light | Dark | High contrast light | High contrast dark |
|------|-------|------|---------------------|--------------------|
| `CKBlueBalloonColor0`, top of the view | #5AC8FA | #409CFF | #0071EB | #0069DB |
| `CKBlueBalloonColor1`, bottom of the view | #0088FF | #0091FF | #0040DD | #0040DD |

The bottom stop equals `systemBlue` exactly in light and dark [Probe]. Within
one bubble the colour barely changes [Art], so the gradient spans the visible
transcript, not each bubble. Text on sent bubbles is white.

Implementation: each sent bubble's fill is a `CAGradientLayer`, or a solid
colour, computed from the bubble's vertical centre within the clip view's
visible rect, interpolating between the two stops. Recompute on
`NSView.boundsDidChangeNotification` from the `NSClipView` (set
`postsBoundsChangedNotifications = true`), coalesced to the display link from
`NSView.displayLink(target:selector:)` [SDK]. Under Increase Contrast use the
high-contrast pair. Fabric defines its own two colours with these values;
they are colour values, not Apple assets. If the gradient proves costly, flat
`systemBlue` is the fallback, and it matches the bottom of the window exactly.

**Received bubbles** sample #E9E9EB in light mode [Art]; ChatKit's light grey
is #E5E5EA [Bundle]. No public art shows dark mode; the owner's captures
sample #3B3B3D, so #3A3A3C stands (0.1). Light mode uses ChatKit's #E5E5EA,
the system definition. Text is `labelColor`.

**The alternate colour.** Messages uses green for messages that did not go
over iMessage: SMS and RCS [Recall]. ChatKit's green stops are #53E678 to
#34C759 light, #30DB5B to #34C759 dark, and #00882D to #006923 under high
contrast [Bundle]. In Messages, green means "not end-to-end encrypted, another
network". For Fabric it is the native way to mark sent messages in a room that
is not end-to-end encrypted, or sent into a bridged network. That is a product
decision for the synthesis stage; the surface map's section 14 currently marks
an unencrypted room only in the composer and transcript notices.

**Other colours from ChatKit** [Bundle], for reference:

| Name | Value | Used for |
|------|-------|----------|
| `CKReplyBlueBalloonColor` | systemBlue at 40 percent, 42 in dark | quoted reply fills |
| `CKReplyLineColor` | black 8 percent, white 16 percent in dark | thread connector lines |
| `CKReplyGrayTextColor` | black or white at 44 percent | quoted reply text |
| `CKStatusFailureTextColor` | #FF383C, which is `systemRed` | "Not Delivered" |
| `message-highlight-color` | #FCD77B | the flash on a message reached from search |
| `CKMessageAcknowledgmentRedColor` | #FA5E96 | the heart tapback |
| `EntryFieldSendLaterBalloonColor` | #ECF5FF light, #0E1F3A dark | the composer in Send Later mode |
| `CKBusinessGrayBalloonColor0` and `1` | #8F9AA6 to #848E99 | business chats |

Bubble colours do not follow the user's accent colour. Selection, links and
reply counts do, as section 10 describes.

### 4.4 Grouping, sender names and avatars

- Consecutive messages from one sender form a group: tight 3 pt spacing, a
  tail only on the last bubble [Art].
- In group conversations the sender's name sits above the first bubble and
  the avatar beside the last one [Art]. In one-to-one conversations neither
  appears [Recall].
- A date separator, a system event, a tapback row or a thread line breaks a
  group. The thread art shows an avatar beside every received bubble where
  connector lines interrupt the run [Art].
- Names are never coloured per person. Messages uses secondary grey for every
  name [Art]. Fabric keeps that in large rooms; per-sender colour is an
  Element habit, not an Apple one.

### 4.5 Date and time separators

- Centred over the transcript, in secondary colour, about 10 to 11 pt. The day
  word is semibold and the time regular: "**Today** 12:39 AM", "**Yesterday**
  10:12 AM" [Art].
- One appears at the first message of each day and after a lull. Apple does
  not document the lull. User reports range from 15 minutes to over half an
  hour. Fabric should use 15 minutes as a named constant and tune it against
  real conversations.
- View > Show Times reveals every message's time; the menu item toggles to
  Hide Times [Bundle strings]. Where the times sit is not in public art.
- API: `Date.FormatStyle` or `DateFormatter` with
  `doesRelativeDateFormatting = true` for Today and Yesterday;
  `Calendar.isDateInToday(_:)` and a seven-day window for weekday names.

### 4.6 Status under messages

- Only the newest outgoing message carries a status line, trailing-aligned
  under the bubble, about 10 to 11 pt, secondary colour: "Read" in the art
  samples #808080 on white, which is `secondaryLabelColor` [Art].
- Strings: "Delivered", "Delivered Quietly", "Read", "Read 9:41 AM", "Not
  Delivered", "Sent as Text Message", "Waiting to send…", "Edited", "Kept"
  [Bundle].
- Interactive status text is blue: "5 Replies" samples #0088FF [Art], and
  "Edited" opens the edit history [guide]. Fabric uses `controlAccentColor`
  for these so they follow the user's accent; with the default accent that is
  #007AFF, a hair from Messages' #0088FF.
- Failure: a red `exclamationmark.circle.fill` outside the bubble on its
  leading side and red "Not Delivered" text [Recall, Bundle colour].

### 4.7 Tapbacks

- The six classic reactions are heart, thumbs up, thumbs down, "Ha ha",
  double exclamation and question mark [Bundle accessibility strings], plus
  any emoji, "Add Emoji as Tapback", and stickers [Bundle].
- A reaction is a small round badge with a thought-bubble tail of two tiny
  circles pointing at the message. ChatKit's Mac-specific badge image is
  29 x 29 pt [Bundle]. It is one of the few ChatKit images with a Mac
  variant, next to the stacked-reaction images.
- Placement [Art]: the badge overlaps the bubble's top corner on the side
  away from the sender's edge. Received messages carry it at the top
  trailing corner, sent messages at the top leading corner.
- Your own reaction is a badge filled with the sent blue; other people's
  reactions sit on the received grey [Art]. Several reactions overlap in a
  short stack [Art]. Reaction glyphs are coloured; the heart is pink, #FA5E96
  [Bundle].
- Adding one: Control-click opens the menu with the tapback choices, or ⌘T
  then 1 to 6 reacts to the last or selected message [guide]. [Recall] the
  picker is a glass capsule floating above the bubble with the six reactions
  and an emoji button, the chosen one highlighted in blue.
- "Tapback Details…" lists who reacted [Bundle].
- Fabric draws its own glyphs. Five map to SF Symbols: `heart.fill`,
  `hand.thumbsup.fill`, `hand.thumbsdown.fill`, `exclamationmark.2`,
  `questionmark`. Apple's "Ha ha" is a localized drawn wordmark in ChatKit
  [Bundle] and must not be reused; Fabric sets "HA HA" in two lines of SF Pro
  Rounded black from its own localized strings. Matrix reactions are arbitrary
  keys; the six classic keys (❤️ 👍 👎 😂 ‼️ ❓) render in this style and
  everything else renders as the emoji itself.
- API for the badge pop: a `CASpringAnimation` on scale from about 0.6 with a
  small overshoot, or `NSImageView.addSymbolEffect(.bounce)` on the glyph
  [SDK]. Under Reduce Motion, fade instead.

### 4.8 Inline replies and the thread view

From the guide and its art:

- Reply with Control-click > Reply, a two-finger swipe right on the message,
  or ⌘R for the last or selected message [guide].
- In the main transcript, a reply shows its original as a small outlined
  bubble with smaller text, and curved connector lines on the leading side
  join the replies to it. "N Replies" in blue sits under the original [Art].
- Opening a thread blurs the conversation and shows the thread's messages
  over it. "To return to the main conversation, click the blurred background"
  [guide]. ChatKit's overlay tint is white at 60 percent in light and black at
  40 percent in dark [Bundle]. The composer's placeholder becomes "Reply"
  [Bundle].
- API: an overlay view above the transcript holding an `NSVisualEffectView`
  with `blendingMode = .withinWindow` and a tint layer with those alphas, then
  the thread's own scroll view. Under Reduce Transparency, replace the blur
  with opaque `windowBackgroundColor`. Escape closes it.

This is the visual language for Matrix threads, as the surface map decides in
its section 9.

### 4.9 Links and rich previews

- [Recall] A message that is only a link becomes a card in the bubble's shape,
  tail included: the preview image across the top, then the title in semibold
  body size and the site name in secondary colour on a grey footer.
- Links inside text are underlined, white on blue bubbles and blue on grey.
- API: `LPLinkView` from LinkPresentation, available since macOS 10.15 [SDK],
  fed with an `LPLinkMetadata` that Fabric builds from the homeserver's URL
  preview, so the client never fetches the page itself. Text links:
  `NSTextView.isAutomaticLinkDetectionEnabled` or attributed `.link` runs.

### 4.10 Photos, video, files and audio

- Photos fill the bubble shape with no padding, tail included, large, aspect
  preserved; stickers can sit on top of bubbles and photos [Art].
- Several photos sent together form a stack or grid [Recall].
- Files: a bubble with the file's icon, name and size [Recall]. API:
  `NSWorkspace.shared.icon(for:)` for the type icon, `QLThumbnailGenerator`
  for a thumbnail.
- Audio: a waveform with play and duration, plus "Keep" for audio messages
  that would expire [guide]. Speed control "Play at %@×" [Bundle].
- Video: a poster frame with a play glyph and duration.
- Viewing goes to Quick Look, section 12.4.

### 4.11 Typing indicator

- [Recall] A received-grey bubble with three dots that pulse in turn, with
  thought-bubble circles at its tail corner, placed where the next incoming
  message will appear. In groups the typer's avatar sits beside it.
- VoiceOver: "%@ is typing", "%@ are typing" [Bundle].
- API: three `CALayer` dots with staggered opacity and scale keyframes on a
  cycle of about 1.2 s. Under Reduce Motion the dots hold still at mid
  opacity.

### 4.12 System events

- Centred single lines in secondary colour, with names emphasised. ChatKit's
  strings mark names with `#`: "#You# unsent a message", "#%@# changed the
  group photo.", "#%@# removed the background." [Bundle]. The marked name is
  set semibold.
- Group changes can also appear as a two-line banner: "%@ updated this
  conversation" over "New Group Name and Photo" [Bundle].
- Matrix membership churn is collapsed into these lines; the surface map
  decides the grouping.

### 4.13 Mentions, formatting and effects

- Typing a contact's name dims it; clicking it turns it into a mention.
  Typing @ then a name does the same [guide]. In the bubble a mention is bold
  [Art].
- Formatting: bold, italic, underline and strikethrough, from the Format menu
  or by Control-clicking selected text [guide]. In the art the context menu
  opens with a row of B, I, U, S buttons above a Text Effects submenu [Art].
  API: an `NSMenu` with `presentationStyle = .palette` and `selectionMode =
  .selectAny` as the submenu of an item at the top of the context menu
  (macOS 14) [SDK]; symbols `bold`, `italic`, `underline`, `strikethrough`.
- Text effects, namely Big, Small, Shake, Nod, Explode, Ripple, Bloom and
  Jitter, and the bubble and full-screen effects are iMessage features
  [guide]. Matrix has no equivalent; Fabric leaves them out.

### 4.14 Editing and unsending

- Edit with Control-click > Edit or ⌘E, then Return; the message is marked
  "Edited", and clicking "Edited" shows earlier versions [guide]. Strings
  "Cancel Edit" and "Confirm Edit" exist [Bundle]. [Recall] the bubble becomes
  editable in place with a blue confirm button and a cancel button.
- Unsend is "Undo Send" within two minutes and leaves "You unsent a message"
  in both transcripts [guide, Bundle].
- Matrix: edits have no time limit, and redaction is the unsend. Fabric keeps
  Messages' visuals for both.

## 5. The composer

From the guide's art and text [Art, guide]:

```
 (+)  ( Of course! They're always a delight          ) (☺)     one line
       ╭─────────────────────────────────────────────╮
       │ You *know* it is!                           │
 (+)   │ I'm so glad we've made it this far!         │ (☺)     grown, + stays at the bottom
       ╰─────────────────────────────────────────────╯
```

| Part | Look | API [SDK] |
|------|------|-----------|
| Plus button | glass circle, about 32 pt [Art]; 30 pt in the owner's captures, `plus` | `NSButton`, `bezelStyle = .glass`, `borderShape = .circle`; Messages calls it the Add button or Apps button, VoiceOver "Plus" [guide, Bundle] |
| Field | glass capsule, about 32 pt tall for one line; translucent, so the transcript shows through it [Art] | `NSTextView` in an `NSScrollView` inside an `NSGlassEffectView` with `effectIsInteractive = true`; `cornerRadius = min(height / 2, 16)` updated as it grows |
| Placeholder | the service: "iMessage", "Text Message • SMS", "Text Message • RCS" [Art, Bundle] | Fabric's choice is open; one option is "Message", another names the room's encryption state |
| Record Audio | `waveform` inside the field's trailing end while the field is empty [Art] | Messages only: Fabric does not record voice messages (DESIGN.md section 1.4) |
| Emoji | separate glass circle at the far trailing end, `face.smiling` [Art] | same as the plus button; opens the Character Viewer (`NSApp.orderFrontCharacterPalette(_:)`) |
| Send | no button. Return sends; Option-Return or Shift-Return inserts a line break [guide] | key handling in the text view's `doCommand(by:)` |
| Growth | grows upward line by line; the plus and emoji buttons stay aligned to the bottom; the capsule becomes a rounded rectangle [Art] | auto-sized text view up to about 8 lines, then it scrolls [Recall] |
| Grouping | the three pieces are one glass group | `NSGlassEffectContainerView`, `spacing` about 8 |
| Placement | floats over the bottom of the transcript; content scrolls beneath it [Art] | `NSSplitViewItemAccessoryViewController` added with `addBottomAlignedAccessoryViewController(_:)` on the transcript's split item, `preferredScrollEdgeEffectStyle = .soft` |

The plus menu lists Photos, Camera, Stickers, Audio, Location, Send Later,
Polls, Genmoji, Check In, Apple Cash and Store [Bundle], plus Message Effects
[guide]. Fabric's menu keeps the ones Matrix supports: Photos, Files, Location,
Polls, Audio.

States:

- **Reply.** The thread overlay is open and the placeholder reads "Reply"
  [Bundle].
- **Send Later.** Placeholder "Send Later", field tinted pale blue, dashed
  border [Bundle colours]. Matrix has no scheduled send; listed for
  completeness.
- **Recording.** A live waveform and a red stop button (`stop.fill` on a red
  circle) [Art button icons].
- **Unavailable.** When sending is not possible, the field is replaced by a
  notice; the surface map defines the wording.

SwiftUI equivalent: `safeAreaBar(edge: .bottom)` holding a
`GlassEffectContainer`, a `TextField(_:text:axis: .vertical)` with
`.lineLimit(1...8)` and `.glassEffect(.regular.interactive(), in:
.rect(cornerRadius: 16))`, and glass circle buttons with
`.buttonStyle(.glass)` and `.buttonBorderShape(.circle)`. On 27,
`.textInputBorderShape(.capsule)` gives a capsule for a bordered field.

## 6. Typography

SF Pro is the system font; macOS has no Dynamic Type; the default text size is
13 pt and the minimum 10 pt [HIG typography]. The macOS text styles are Large
Title 26, Title 1 22, Title 2 17, Title 3 15, Headline 13 bold, Body 13,
Callout 12, Subheadline 11, Footnote 10, Caption 1 10, Caption 2 10 medium
[HIG typography], and `NSFont.preferredFont(forTextStyle:)` returns those
sizes on this Mac [Probe].

| Element | Size and weight | Colour | API |
|---------|-----------------|--------|-----|
| Bubble text | 13 pt regular, times the transcript scale | white on blue, `labelColor` on grey | `NSFont.systemFont(ofSize: 13 * scale)` |
| Emoji-only message, 1 to 3 emoji | about three times body size, no bubble [Recall] | | same, larger size |
| Sender name | 10 to 11 pt regular [Art] | `secondaryLabelColor` | `systemFont(ofSize: 11)` |
| Date separator | 10 to 11 pt, day word semibold, time regular [Art] | `secondaryLabelColor` | two runs in one attributed string |
| Status line | 10 to 11 pt regular [Art] | secondary; accent when interactive | |
| Conversation name in the list | 13 pt bold [Art] | `labelColor` | `systemFont(ofSize: 13, weight: .bold)` |
| Preview | 12 to 13 pt regular, 2 lines [Art] | `secondaryLabelColor` | `lineBreakMode = .byTruncatingTail`, `maximumNumberOfLines = 2` |
| Row time | 12 pt regular [Art] | `secondaryLabelColor` | `monospacedDigitSystemFont(ofSize: 12, weight: .regular)` keeps times from jittering |
| Pinned name | about 11 pt regular, centred, one line [Art] | `labelColor`, white when selected | |
| Title chip name | 13 pt bold [Art] | `labelColor` | `systemFont(ofSize: 13, weight: .bold)` |
| Details panel name | Title 2 or larger, bold [Art] | `labelColor` | |
| Monogram initials | about 40 percent of the avatar diameter, semibold, rounded design [Recall] | white | `NSFontDescriptor.withDesign(.rounded)` |

Rules from the HIG [HIG typography]: prefer Regular, Medium, Semibold and
Bold; avoid Light and thinner weights at small sizes; keep the hierarchy when
text grows. When the transcript scale grows, the sidebar does not. The
sidebar follows the system's sidebar size only if it uses standard row sizes,
which Messages' custom rows do not.

## 7. Spacing, radii and sizes

| Thing | Value | Source |
|-------|-------|--------|
| Standard spacing between controls | 8 pt | [Probe] system sibling spacing |
| Minimum hit target | 28 x 28 pt, never under 20 x 20 | [HIG accessibility] |
| Padding around bezelled controls | about 12 pt | [HIG accessibility] |
| Toolbar and floating buttons | 35 to 37 pt glass circles, the extra-large glass control (36 pt) | [Art], [Probe] |
| Search field | about 34 pt capsule | [Art] |
| Composer controls | about 32 pt [Art]; circles 30, field 32 in the owner's captures | [Art] |
| Bubble | about 30 pt one line [Art]; 32 pt with 12 and 8 pt insets and a 16 pt radius in the owner's captures | [Art] |
| Group spacing | 3 pt within a group | [Art] |
| Avatars | 71 pinned, 40 list, 28 transcript, 40 to 50 title chip, 29 pt tapback badge box [Art]; owner's captures: 72 pinned, 40 list, 28 transcript, 40 chip, 28 pt badge | [Art], [Bundle] |
| Conversation row | about 78 pt [Art]; 86 pt in the owner's captures | [Art] |
| Sidebar width | about 310 pt default [Art], 320 pt in the owner's captures; system minimum for a sidebar item is 144 pt | [Art], [Probe] |
| Inspector default width | 270 pt for an `NSSplitViewItem` inspector | [Probe] |
| Split divider | thin, 1 pt | [HIG split views], `NSSplitView.DividerStyle.thin` |
| Grouped box corner | concentric with its container, about 10 pt | [Art], `NSViewCornerRadius.containerConcentric(_:)` |
| Window corner | system, fixed radius in 27 | [Web] |
| Default animation | 0.25 s for `NSAnimationContext` | [Probe] |

## 8. Avatars and monograms

- Every avatar is a circle: people, groups and the title chip [Art].
- A person without a photo gets the Contacts-style monogram [Recall]: a soft
  grey gradient circle, lighter at the top, with up to two white initials.
  With no name, a person silhouette (`person.fill`) on the same grey.
- A group can choose "a colorful monogram, a standard photo, or a personalized
  Memoji" [guide]. Fabric's rooms without an avatar get a colourful monogram:
  a gradient circle in a colour picked deterministically from the room ID out
  of a small palette of system hues: blue, purple, pink, orange, green, teal,
  indigo and brown. The circle is lighter at the top and holds white initials
  or a single emoji.
- [Recall] A group without a photo can also show a cluster of its members'
  avatars inside the circle.
- Badges on avatars sit at the bottom trailing edge on a ring of the
  background colour: the surface map's verification seal
  (`checkmark.seal.fill`) and space badge use this.
- API: an `NSImageView` in a layer-backed view with `cornerRadius =
  diameter / 2` and `masksToBounds = true`; `CAGradientLayer` for monograms;
  initials in an `NSTextField` with a rounded-design font. Contacts' avatar view
  is private on macOS, so Fabric draws its own.

## 9. SF Symbols

Every name below exists on this Mac; a checker built on
`NSImage(systemSymbolName:accessibilityDescription:)` found none missing
[Probe]. The HIG's standard names were used where they exist [HIG icons].

| Job | Symbol |
|-----|--------|
| Compose | `square.and.pencil` |
| Filter | `line.3.horizontal.decrease` |
| Search | `magnifyingglass` |
| Show or hide sidebar | `sidebar.left` |
| FaceTime video, audio | `video`, `phone` |
| Details | `info.circle` |
| Composer add, emoji, record | `plus`, `face.smiling`, `waveform` |
| Stop recording | `stop.fill` |
| Jump to first unread | `chevron.up` on a grey circle (the Go Up button) [guide] |
| Mark as unread | `message.badge.filled.fill` |
| Hide Alerts | `bell.slash`, `bell.slash.fill` |
| Pin, unpin | `pin`, `pin.slash` |
| Reply, forward | `arrowshape.turn.up.left`, `arrowshape.turn.up.right` |
| Undo send | `arrow.uturn.backward` |
| Edit | `pencil` |
| Copy | `document.on.document` (the HIG's current name) |
| Delete | `trash` |
| Share | `square.and.arrow.up` |
| Close | `xmark` |
| Not delivered | `exclamationmark.circle.fill` in `systemRed` |
| Warning, degraded | `exclamationmark.triangle.fill` |
| Verified | `checkmark.seal.fill` |
| Encryption, unencrypted | `lock.fill`, `lock.open` |
| Mention | `at` |
| Tapbacks | `heart.fill`, `hand.thumbsup.fill`, `hand.thumbsdown.fill`, `exclamationmark.2`, `questionmark` |
| Polls | `chart.bar.xaxis` |
| Location | `location.fill` |
| Attachment | `paperclip` |
| More | `ellipsis` |

Rendering rules:

- On glass and in toolbars: monochrome template images, no borders; the
  system supplies the circle [HIG toolbars].
- In lists: hierarchical rendering, `NSImage.SymbolConfiguration(hierarchicalColor:)`.
- Status: palette or multicolour, such as a white exclamation on red,
  `SymbolConfiguration(paletteColors:)` or `.preferringMulticolor()`.
- Match the adjacent text's weight and size with
  `NSImage.SymbolConfiguration(pointSize:weight:scale:)`.
- Symbol motion: `NSImageView.addSymbolEffect(.bounce)` and
  `setSymbolImage(_:contentTransition: .replace)`, for example waveform to
  stop when recording starts [SDK].
- Menus: no images by default in 27. Keep icons only where a whole group can
  have them, and set `preferredImageVisibility = .visible` there [SDK, HIG].
  The formatting art shows icons on only three items of a long menu: Search
  With Google, Share and AutoFill [Art].

## 10. Interaction

### 10.1 Pointer, selection and focus

- Sidebar selection: accent-filled rounded selection, white text when the
  window is key, grey when it is not. `NSTableRowView.isEmphasized` and the
  selected-content colours do this [SDK]. The HIG: inactive windows look
  subdued and custom elements must follow suit [HIG windows].
- Messages can be selected in the transcript. Delete removes the selected
  message, Space opens the selected image in Quick Look, ⌘R and ⌘T act on the
  selected message [guide]. [Recall] a selected bubble darkens. Fabric
  darkens the fill by about 15 percent and shows the system focus ring for
  keyboard focus (`focusRingType`, `drawFocusRingMask()`).
- Hover: [Recall] no hover highlight on rows or bubbles. Toolbar glass gives
  its own hover feedback. Links show the pointing-hand cursor.
- Gestures: two-finger swipe right on a message replies [guide]; two-finger
  swipes on rows reveal actions [guide]. Every gesture has a menu and keyboard
  equivalent, as the HIG requires [HIG accessibility].

### 10.2 Context menus

Control-click on a message opens the reactions and a standard menu [guide]:
Reply, Tapback, Copy, Forward, and for your own messages Edit and Undo Send,
then Delete [guide, Bundle strings]. On selected text the menu leads with the
formatting palette [Art]. Menus are system menus, glass with large rounded
corners and an inset rounded selection [Art]. Item labels use title case, no
articles, and an ellipsis when more input follows [HIG menus].

### 10.3 Keyboard

Messages' shortcuts [guide], which Fabric matches where Matrix has the same
action:

| Keys | Action |
|------|--------|
| ⌘N | New message |
| ⌘F | Search all conversations |
| ⌘1 to ⌘9 | Go to a pinned conversation |
| ⌥⌘1 | First unpinned conversation |
| ⌃⌘1 to ⌃⌘5 | All, known senders, unknown senders, unread, recently deleted |
| ⌃Tab, ⌃⇧Tab | Next, previous conversation |
| Return | Send |
| ⌥Return, ⇧Return | New line |
| ⌘E | Edit a sent message |
| ⌘R | Reply to the last incoming or selected message |
| ⌘T, then 1 to 6 | Tapback on the last or selected message |
| ⌥⌘I | Conversation info |
| ⌥⌘M | Hide or show alerts |
| ⇧⌘U | Mark as unread or read |
| ⌘+, ⌘− | Bigger, smaller text |
| Space | Quick Look the selected image |
| Delete | Delete the selected message |
| ⌃⌘Space | Emoji and Symbols |
| ⌘0 | Open the main window |
| ⌘, | Settings |

Full Keyboard Access must reach every control; do not override system
shortcuts [HIG accessibility].

### 10.4 Motion

[Recall] for the shapes; the API is verified [SDK].

| Moment | Motion | API |
|--------|--------|-----|
| Send | the new bubble rises from the composer into place while the field clears; the transcript scrolls to keep it in view | `NSAnimationContext.animate(.smooth) { ... }` (the SwiftUI bridge, macOS 15) or `runAnimationGroup` with `allowsImplicitAnimation = true` |
| Receive | the bubble fades and scales in from about 0.9 | `CASpringAnimation` |
| Tapback | the badge pops in with a small overshoot; the picker morphs out of the bubble | spring; `glassEffectTransition(.matchedGeometry)` in SwiftUI |
| Typing | three dots pulse in turn | keyframe animation |
| Thread open | the transcript blurs and the thread rises | crossfade plus blur |
| Status change | "Delivered" to "Read" crossfades | `contentTransition` or a fade |

Under Reduce Motion (`accessibilityDisplayShouldReduceMotion`): replace moves
and scales with fades, tighten springs, never animate into or out of blur, and
keep typing dots still [HIG accessibility].

## 11. Accessibility

- **VoiceOver.** Each bubble is one element whose label reads sender, time
  and text, for example "Alice, 9:41 AM, See you there", followed by
  reactions: "%@ reacted with %@" [Bundle]. Actions on a message are custom
  actions (`NSAccessibilityCustomAction`): Reply, Tapback, Copy, Edit, Delete.
  A custom rotor (`NSAccessibilityCustomRotor`) steps through messages,
  unread messages, mentions and links; ChatKit has "Scroll to first unread
  message" [Bundle]. New incoming messages are announced with
  `NSAccessibility.post(element:notification: .announcementRequested,
  userInfo:)` at medium priority, never for your own sends. Typing is
  announced as "%@ is typing" only when the conversation has focus. All of
  these APIs typechecked [SDK]. The HIG asks for titles, headings, grouping
  and change notifications [HIG VoiceOver].
- **Increase Contrast.** Bubble colours switch to their high-contrast pairs,
  separators and the reply lines get darker (ChatKit's high-contrast reply
  line is 38 percent black) [Bundle], and glass draws edges by itself.
- **Reduce Transparency.** System glass turns opaque by itself; Fabric's own
  blurs become solid.
- **Reduce Motion.** Section 10.4.
- **Differentiate Without Color.** Status never relies on colour alone:
  failure has the exclamation glyph, unread has a dot shape, a mention has
  the `at` glyph [HIG accessibility].
- **Larger text.** The transcript scale of section 4.2 goes to at least 200
  percent; layouts stack secondary items below text when space runs out
  [HIG typography].
- **Contrast.** Text up to 17 pt needs 4.5:1. White on #5AC8FA, the light top
  stop, is low; Messages' own colours carry that compromise. Fabric keeps the
  gradient but must use the high-contrast stops when Increase Contrast is on.

## 12. Other Apple surfaces Fabric needs

### 12.1 Settings window

- Messages' own Settings is a classic Mac settings window: a toolbar of panes,
  General, iMessage and Shared with You, and inside General a form of
  right-aligned labels ending in colons with pop-up menus and checkboxes:
  "Keep messages:", "Message received sound:", "Notify me when my name is
  mentioned", "Screen unknown senders", "Conversation backgrounds" [Bundle,
  MessagesAppKitBridge nibs and strings].
- HIG for a settings window: noncustomizable toolbar that always shows the
  active pane; the title follows the pane; minimise and zoom dimmed; reopen
  on the last pane; no settings button in the main toolbar; ⌘, opens it
  [HIG settings].
- System Settings style inside a pane, which the owner asked for: grouped
  rounded sections, labels leading and controls trailing, switches for
  on-off options, section headers and secondary footers.
- API: SwiftUI `Settings { TabView { Tab(_:systemImage:) { ... } } }` for the
  window, and `Form { Section { ... } header: { ... } footer: { ... } }` with
  `.formStyle(.grouped)`, `Toggle` with `.toggleStyle(.switch)`, `Picker`
  with `.pickerStyle(.menu)` and `LabeledContent` inside each pane. AppKit has
  no grouped-form control, so AppKit code hosts these panes in an
  `NSHostingController` with `sizingOptions = [.preferredContentSize]` so the
  window fits each pane [SDK].
- The surface map's decision 9 matches this.

### 12.2 Calls, after FaceTime

Apple's FaceTime art for macOS 27 [Art]:

- Full-bleed remote video with no visible window chrome.
- Top leading: a small glass capsule with the caller's avatar and name.
- Bottom leading: the self view as a rounded rectangle with a video effects
  button and a flip button on it.
- Bottom trailing: a row of circles. Camera and microphone are white circles
  with coloured glyphs while on (green `video.fill`, orange `mic.fill`), "more"
  is a glass circle with `ellipsis`, and end is a red circle with a white
  `xmark`.
- FaceTime's home is an edge-to-edge sidebar of recent calls as tiles, a
  Filter menu with Calls, Missed, Video, Voicemail, Spam and Manage Filtering,
  and a green prominent "New Call" capsule at the bottom [Art].
- API: controls over video use clear glass with a dimming layer as needed
  (`NSGlassEffectView.style = .clear`) [SDK, HIG materials]; buttons are
  `NSButton` glass circles; the end button uses `tintProminence = .primary`
  with a red `bezelColor`, or a custom red circle. [Recall] FaceTime hides
  its controls after a few seconds without pointer movement; Fabric does too,
  except under VoiceOver or Full Keyboard Access. For in-room calls the call
  can also show as a banner over the transcript with Join; the surface map
  owns that.

### 12.3 Media library, after Photos

- The details panel's Photos tab is a square-thumbnail grid with hairline
  gaps and filter tabs All, Photos, Videos, Screenshots [Bundle], like Photos'
  grid.
- A dedicated media window, if Fabric needs one, follows Photos: content
  edge to edge, glass toolbar buttons (`info.circle`, `heart`,
  `square.and.arrow.up`), content-coloured scroll edge.
- API: `NSCollectionView` with a grid layout; thumbnails from Fabric's
  decrypted cache; `NSSharingServicePicker` for share.

### 12.4 Quick Look

Messages opens media in Quick Look: Space shows the selected image [guide],
and "Quick Look" is a context menu item [Bundle].

- API: `QLPreviewPanel.shared()`, with the transcript as the panel's
  controller (`acceptsPreviewPanelControl(_:)`,
  `beginPreviewPanelControl(_:)`) and data source
  (`numberOfPreviewItems(in:)`). The zoom from the thumbnail comes from
  `previewPanel(_:sourceFrameOnScreenFor:)` and
  `previewPanel(_:transitionImageFor:contentRect:)`. Arrow keys move through
  the conversation's media with `previewPanel(_:handle:)` [SDK].
- Quick Look needs file URLs. For encrypted media that means a decrypted file
  in Fabric's own container, removed when the panel closes. The architecture
  documents must settle where that file lives.

### 12.5 Sign-in and setup, after Apple's account flows

- One task per page, centred: a large symbol or the app icon, a Large Title,
  one or two sentences of secondary text, then the fields. Continue, the
  default action, sits at the bottom trailing corner and Back at the bottom
  leading corner. This is the shape of Setup Assistant and of the Apple
  Account sign-in sheet in System Settings [Recall].
- Name the method on the button, such as "Continue with Single Sign-On",
  never a bare "Sign In" when there is a choice [HIG managing accounts].
  Prefer passkeys when the server offers them [HIG managing accounts].
- Explain why an account is needed on the sign-in view; postpone optional
  setup; ask for permissions when first needed [HIG managing accounts,
  onboarding].
- API: an `NSWindow` or sheet hosting SwiftUI;
  `Text(...).font(.largeTitle.bold())`, `TextField` with
  `.controlSize(.large)`, a `.buttonStyle(.glassProminent)` Continue with
  `.keyboardShortcut(.defaultAction)`; `ContentUnavailableView` for empty
  states [SDK].

## 13. Matrix needs, in Apple's visual language

The surface map decides structure. These are the visual consequences.

| Matrix need | Visual answer |
|-------------|---------------|
| Spaces | No rail. Spaces live in the Filter menu, as surface map section 5 decides. A room's space shows as a small avatar badge at the bottom trailing edge of its avatar, using the avatar badge rule in section 8. |
| Large and public rooms | Sender names above every group and avatars beside them, all in Messages' grey; no per-sender colours. Membership churn collapses into one system line. |
| Threads | The inline-reply visuals of section 4.8: outlined quoted original, connector lines, "N Replies" in accent, blurred overlay. |
| Encryption and verification | Silent when normal. Exceptions use system-event lines with `lock.open` or `exclamationmark.triangle.fill` and the green alternate bubble if the synthesis adopts it (section 4.3). Verified people carry `checkmark.seal.fill`. Device verification sheets follow section 12.5. |
| Multiple accounts | One window per account. The account's avatar can sit in the title chip's menu; no extra chrome in the default window. |
| Federation and server errors | Inline, secondary, with `exclamationmark.triangle.fill`; red only for a definitive failure, exactly as "Not Delivered" in section 4.6. |
| Read receipts in groups | Text in the status line only, as Messages: "Read by Alice and 3 others" under your newest message, as in surface map section 10. No avatar rows in the transcript. |

## 14. What the owner's screenshots must settle first

1. The dark-mode received bubble colour, and the dark sidebar and transcript
   backgrounds.
2. Whether sent bubbles still shift from cyan to blue with position on
   macOS 27. The guide art says they do.
3. Bubble height, text size and insets at the default text size, against
   section 4.2.
4. Conversation row height, avatar size and the unread dot's size and
   position, against section 2.1.
5. The title chip: avatar size, whether it shrinks on scroll, and how it sits
   in the toolbar.
6. The tapback picker's shape on the Mac, and whether Control-click shows it
   together with the menu.
7. Edit in place: what the bubble looks like while editing.
8. Activity on pinned avatars: unread dot, message bubble, typing.
9. The details panel: overlay or column, its width, and the full tab list.
10. Where "Show Times" puts each message's time.

## Appendix: API verification

Every API this document names was checked in two ways: found in the
MacOSX27.0.sdk headers or `.swiftinterface` files, and typechecked in a probe
with `xcrun swiftc -typecheck -target arm64-apple-macos27.0`. The probes cover:

- Window and split view: `NSWindow.toolbarStyle`, `titleVisibility`,
  `titlebarAppearsTransparent`, `titlebarSeparatorStyle`; `NSSplitViewItem`
  sidebar, content and inspector constructors, `allowsFullHeightLayout`,
  `canCollapseFromWindowResize`, `automaticallyAdjustsSafeAreaInsets`,
  `addTopAlignedAccessoryViewController(_:)`,
  `addBottomAlignedAccessoryViewController(_:)`;
  `NSSplitViewItemAccessoryViewController.preferredScrollEdgeEffectStyle`,
  `automaticallyAppliesContentInsets`.
- Toolbar: `NSToolbar.centeredItemIdentifiers`, the sidebar and inspector
  tracking separators, `toggleSidebar`, `toggleInspector`;
  `NSToolbarItem.style`, `backgroundTintColor`, `badge = .count(_:)`,
  `visibilityPriority`; `NSToolbarItemGroup.role`; `NSMenuToolbarItem`;
  `NSSearchToolbarItem`.
- Glass: `NSGlassEffectView` with `effectIsInteractive`,
  `NSGlassEffectContainerView`, `NSBackgroundExtensionView`; `NSButton`
  `.glass` bezel, `borderShape`, `tintProminence`, `.extraLarge`;
  `NSTextField.borderShape`; `NSSegmentedControl.role` and `borderShape`;
  `NSView.prefersCompactControlSizeMetrics`.
- Corners: overriding `NSView.cornerConfiguration` with
  `.uniformCorners(radius: .containerConcentric(8))`, and
  `viewDidChangeEffectiveCornerRadii()`.
- Lists: `NSOutlineView` and `NSTableView` `style`, `rowSizeStyle`,
  `selectionHighlightStyle`, `NSTableRowView.isEmphasized`,
  `NSTableViewRowAction`.
- Text and fonts: `NSTextView` link detection, spell checking,
  `writingToolsBehavior`, `textContainerInset`;
  `NSFont.preferredFont(forTextStyle:)`, `systemFont(ofSize:weight:)`,
  `monospacedDigitSystemFont(ofSize:weight:)`,
  `NSFontDescriptor.withDesign(.rounded)`.
- Colour and accessibility: `NSColor(name:dynamicProvider:)`,
  `NSAppearance.bestMatch(from:)` with the high-contrast appearance names,
  every semantic colour named here, the four `NSWorkspace` accessibility
  display flags and their change notification,
  `NSAccessibilityCustomAction`, `NSAccessibilityCustomRotor`,
  `NSAccessibility.post(element:notification:userInfo:)`.
- Symbols and menus: `NSImage.SymbolConfiguration` hierarchical, palette and
  multicolour; `NSImageView.addSymbolEffect(_:)`,
  `setSymbolImage(_:contentTransition:)`;
  `NSMenuItem.preferredImageVisibility`; `NSMenu.presentationStyle = .palette`,
  `selectionMode`.
- Media: `QLPreviewPanel.shared()` and the delegate methods in section 12.4;
  `QLThumbnailGenerator`; `LPLinkView`; `NSWorkspace.icon(for:)`;
  `NSSharingServicePicker`; `NSView.displayLink(target:selector:)`;
  `NSClipView.postsBoundsChangedNotifications`.
- Motion: `NSAnimationContext.runAnimationGroup(_:)` and
  `NSAnimationContext.animate(_:changes:completion:)`.
- SwiftUI: `glassEffect`, `Glass` variants, `GlassEffectContainer`,
  `glassEffectID`, `glassEffectTransition`, `.glass` and `.glassProminent`
  button styles, `buttonBorderShape(.circle)`, `TextField(axis: .vertical)`,
  `TextFieldStyle.bordered`, `textInputBorderShape(.capsule)`,
  `scrollEdgeEffectStyle`, `backgroundExtensionEffect`, `safeAreaBar`,
  `NavigationSplitView`, `searchable(placement: .sidebar)`, `inspector`,
  `inspectorColumnWidth`, `PickerStyle.tabs`, `ToolbarSpacer`,
  `sharedBackgroundVisibility`, `toolbarBackgroundVisibility`,
  `ConcentricRectangle`, `containerShape`, `swipeActions` with
  `onPresentationChanged`, `swipeActionsContainer`, `Settings`, `TabView`
  with `Tab`, `Form` with `.formStyle(.grouped)`, `LabeledContent`,
  `ContentUnavailableView`, `NSHostingController.sizingOptions`, and the
  environment values `accessibilityReduceTransparency`,
  `accessibilityReduceMotion`, `colorSchemeContrast`,
  `accessibilityDifferentiateWithoutColor`.

Two Swift spellings differ from the Objective-C headers:
`NSScrollEdgeEffectStyle.softStyle` and `.automaticStyle` are `.soft` and
`.automatic` in Swift, and `NSColor.quinaryLabel` is deprecated in favour of
`quinaryLabelColor`.
