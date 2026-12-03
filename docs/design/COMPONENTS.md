# Component catalogue

## Module boundaries

The kit lives in `Sources/FabricComponents`. Its tests run without the app, account runtime, or the screen composition targets. `Sources/FabricUI/Design` holds the existing design tables and components until each family migrates. DESIGN.md remains the reference for measurements and states.

Keep reusable UI used by several families in `FabricComponents`, starting with the person picture and offscreen gallery. Keep shared appearance values and metrics in a small `FabricDesignTokens` target once several targets need them. Move token values and their tests together. Put asset and framework adapters with the implementation that uses them. Resolve text layout, account state, and media access in the caller and pass only the facts or protocols the component needs.

Extract one family at a time from `FabricUI`. Each family owns its local components, screen implementations, and tests. The composition root wires families together through typed inputs, view factories, and action callbacks. For example, it supplies the shell with a row view and a transcript with its attachment view factory. A family can import the shared kit and tokens. Keep family implementation targets out of each other's dependencies. Use a small contract in the shared kit when a factory needs a type shared by two hosts. Keep the contract narrow so an implementation edit stays local. Avoid re-exporting all families from one module.

| Family | Implementation target | Component and local screen tests |
| --- | --- | --- |
| Rows and lists | `FabricRows` | `FabricRowsTests` |
| Controls and marks | `FabricControls` | `FabricControlsTests` |
| Feedback | `FabricFeedback` | `FabricFeedbackTests` |
| Sheets, forms and Settings | `FabricForms` | `FabricFormsTests` |
| Message anatomy and transcript overlays | `FabricMessages` | `FabricMessagesTests` |
| Search and window frame | `FabricSearchShell` | `FabricSearchShellTests` |
| Composer | `FabricComposer` | `FabricComposerTests` |
| Details and thread panel | `FabricDetailsThread` | `FabricDetailsThreadTests` |
| Sign-in and onboarding | `FabricSignIn` | `FabricSignInTests` |
| Calls and media viewer | `FabricCallsViewer` | `FabricCallsViewerTests` |

These are the destination targets. Today shared components and any family components already in the kit use `FabricComponentsTests`. Move each screen's local tests and fixtures when its implementation moves. Fixtures can inject data, appearance, callbacks, and controlled asynchronous results. Keep tests that assemble multiple families, exercise an account session, or require a real window under the composition gate.

An implementation edit should compile one family and link one test bundle in the focused command. For example, `scripts/test-target.sh FabricFeedbackTests --scratch-path .build/b` builds Feedback and its own dependency closure. Add manifest reachability checks as targets move. Compare the old and new discovered test inventories, and confirm the new target catches a deliberate mistake in the production path. A shared API or token change can invalidate its consumers. App and composition builds can also relink when a family changes. The build audit measured 7.48 processor-seconds for FabricUI module emission on a targeted leaf edit, and 10.13 for FabricUITests emission on a test-file edit. Small family test targets address both costs. See the build iteration report in `.build/reviews/speed-1120-build.md`.

## Adding a module or a lint rule: the lists you must update

- Register the module and its dependency boundaries in `Package.swift`. Add its owner, level, dependencies, and permitted frameworks to section 1.1 of `docs/architecture/00-backbone.md`. Add framework permissions to `scripts/lint/rules/L1.pm` when the target imports frameworks beyond the common set.
- Give each new test target a row in `scripts/test-classes.txt`. Component tests with local inputs and offscreen renders use the `unit` class. If the target belongs to a dedicated suite, update that suite and the unit exclusions in `scripts/test.sh`. When changing a manifest row, check its mutations in `Tests/FabricToolingTests/ManifestTests.swift`. Use a stable row prefix to add a dependency so the mutation survives later additions to the dependency list.
- Add a rule in `scripts/lint/rules/L<n>.pm` and document it in section 1.7 of `docs/architecture/00-backbone.md`. Add `bad-*` and `good-*` roots under `Tests/FabricToolingTests/Fixtures/lint/L<n>/`. The fixture runner discovers both by folder name. Set the rule's `bases` to the source folders it can inspect so lint's zero-files guard also works on smaller fixture repositories.
- For a component migration, record the owner files, entry-point pattern, and bypass pattern in `docs/design/component-inventory.json`. The test finds callers in the current source tree, so moving a file or adding a call needs no inventory edit. Remove migrated literals from `scripts/debt/component-style.tsv`.

Keep the single JSON list so existing hand-ins can merge with their inventory edits intact. Run `/usr/bin/python3 scripts/lib/merge-component-inventory.py --install` once in a fresh clone. The driver merges by component name, combines independent owner and caller changes, and reports incompatible edits as Git conflicts. Admission uses the tracked driver for its merges, and the inventory test finds live callers in the merged source.

## AppKit form layout

`AppKitFormLayout` supplies the vertically aligned column and the C67 sheet arrangement. The app passes
its title and optional subtitle, close control, body, refusal, step and ordered actions. The sheet keeps
the 24 pt edges, the 28 pt close, 10 pt between actions and 24 pt from the final content to the footer.
The step stays at the leading edge and the actions go at the trailing edge. A body or refusal change
publishes a new preferred size on the existing controller. The app supplies control policy and styled text.

`AppKitConfirmationLayout` fits the C68 Delete Message confirmation from its measured question, preview and
actions. It shares the C67 close size and distance above the actions, while keeping its 520 pt measure, 12 pt
action gap and capped preview. Drawing, control placement and VoiceOver all read the same preview frames.
The layout also draws the card and question. Its destructive action uses the shared native button face and the
C68 focus halo. The host keeps the modal key cycle and the confirmation callback.

## Conversation browsers and Join All

`SpaceBrowserLayout` keeps the header and action band visible around a scrollable column in the public directory,
room preview and space browser. `SpaceGroupDisclosure`
handles pointer, keyboard and VoiceOver activation and keeps hover and focus on the same plate. `SpaceJoinAllLayout`
fits the pending and confirmation cards and caps the scrollable room list at eight visible rows.

## Message action preview

`MessageTargetPreviewView` takes the visible sender, time and excerpt, a decorative account-bound portrait,
and the app's typography and colour roles. Report Message and Delete use its border, measured portrait and
66 pt excerpt cap at their own widths. The view names the complete excerpt once for VoiceOver. Report Room
and Report Person keep the same C67 shell and name their respective target and receiving server.

## Room administration cards

`AppKitSettingsCardSection` aligns the heading, current card and optional footer. The card keeps its place in the
tab while an independent fact arrives. A cold read shows progress after 150 ms. An unavailable section uses the
same card with one retry, a confirmed empty section has a passive note, and an unsupported section takes no space.
The app supplies account permissions, reads and button actions. Room administration submits `RoomSettingsSection`
values to the tab. Each row carries its own command and feedback carries its own remedy. The tab mounts each
section at the document width and retains existing sections when another read completes.

## Using the kit

Pass typed identity, display facts, a measured variant, and the actions the current room and server support. The component owns how it measures, paints, receives input, exposes accessibility, and updates when its data changes. A screen owns navigation, layout among components, visibility demand for virtualized collections, and operations on the server. Give the component the available space. Use the component's measured result for placement, clipping, and hit testing.

AppKit callers attach the kit view directly and update it with new inputs as cells are reused. SwiftUI callers embed the same view through its representable with the same sizing rule. Give a component the name of the thing a person sees or uses. Give its role variants semantic names and cite their DESIGN.md C/SM measurements. Avoid caller overrides for appearance or internal spacing. Keep platform-owned fields and menus on their native editing and navigation paths.

Declare every reachable state, including the precedence of combined states. A passive picture has no hover, pressed, selected, focused, or disabled state. Its enclosing action may have those states. An interactive control owns the click target, keyboard activation, focus treatment, accessibility label, role and actions. A host registers a key stop when needed. An absent action takes no hit area or key stop.

### Renderer migration acceptance

A migration covers the component and every production host that measures, embeds or interacts with it.
Record the feature path, renderer, overflow behavior, integrated commit and dummy-server evidence.
Identify native system-owned regions separately. Fabric owns the layout around them.

| Property | In code | In the running application |
| --- | --- | --- |
| Space and measurement | The renderer reserves each edge and gap once using the design relationship. It measures a child at the width left after insets, artwork and actions. The reported size includes those insets. Each enclosing host honors the result. | On native captures, compare short and wrapped content and record the clearance to each adjacent border, divider and control in points. Check each edge independently. Wrapping can increase the height while preserving that clearance. |
| Constrained space | Each surface defines how required information and actions remain reachable when its preferred size exceeds the available space. Editing stays in the native editor. | Exercise both sides of each layout change, the smallest supported window, large text, long localized strings and right-to-left content where applicable. Inspect the window around the component as well as the component itself. For an editor, type across a wrap and delete back through it while recording the caret and viewport. |
| Actions and identity | Passive content shares its parent's primary action. Independent controls own their actions. Selection, focus and scroll anchors follow stable item IDs or text positions as data changes. | Activate the label, background and each independent control. Capture what opened or changed. Insert, reorder and remove items around a focused item, then check which item retains focus and where focus returns when it disappears. |
| Enforcement | The supported feature interface accepts content, identity and intent. It exposes no way to undersize or clip the rendered result, replace its hit target, or insert a divider through content. A build check rejects a representative bypass in both feature and host code. | Review images from the revision that enforces the boundary in an isolated Fabric Tests window. Include the state, actual window size, backing scale, appearance and text setting. Preserve input traces for behavior a still cannot establish. |

Close a migration when its production callers, code guard and reviewed images are linked and its discrepancies are resolved.
The app-wide migration is complete when every Fabric-owned path has that record, including loading, empty, failure and editing states where present, and a new feature must use the same boundary.

For example, in Blocked People, use two addresses with the same local part and different servers.
At minimum width, inspect the four vertical clearances: the top border to the first address, that
address to the divider, the divider to the second address, and that address to the bottom border.
Record each measurement against the list-entry inset. A single total between the two addresses
could hide a missing inset on one side. Both server names and both Unblock actions must be visible.
Remove one identity and confirm that the surviving address keeps its own action.

At sign-off, reconcile the inventory against the reachable production routes on the integrated
revision. Each entry needs its code owner, parent chain, accepted and rejected example, and
reviewed native capture from the isolated app connected to a dummy server. Record backing scale,
viewport, appearance and text setting with each capture. Allow one physical pixel of rounding
when comparing a measured edge with its specified position. For actions or editing, record the
observed recipient, focus or caret across the transition. A usable host override, a missing state
or an unexplained visual discrepancy keeps the entry open. Completion requires zero open entries.

For a row, subtract the actual accessory widths, gaps and side insets before measuring text.
Its fitted height must accommodate the top inset, the tallest child at that width and the bottom inset.
The minimum target height still applies to short content. A divider contributes its thickness once between fitted rows.
Check the containing viewport at the same time. It must fit that result or expose the component's declared overflow.

Keep the full window with each detail crop. Record the design spacing before measuring the picture.
Use native line or control bounds for layout and inspect the painted text and edges in the PNG.
Allow one backing pixel for rounding at a straight painted edge. For a bug with a baseline, keep a matched
before and after at the same window size, backing scale, content and text size. Record action outcomes or a
sequence of frames when a static image cannot show what happened.

## Grouped Settings controls

`FormGroupList` fits the Privacy & Security groups at the Settings measure. Groups start 20 pt after the
previous group, with a 10 pt final inset. `LabeledFormGroup` places each available control 4 pt after the
title or previous control. The account supplies its live security status, actions and capability gates.

## Settings sections and labeled rows

`FormSection` takes a heading, an optional description, and the available rows. A section with no rows takes no
space. The whole row stack starts 12 pt after the heading or description, even when it has several children.
The description starts 4 pt after the heading. `FormSectionBreak` takes the hairline colour between sections
and reserves 24 pt on each side. Within a section it reserves a 24 pt gap.

`LabeledFormRow` also fits editable fields in Settings and sheets. It places the control 6 pt below its label,
an inline confirmation 6 pt below the control, then validation and help at 4 pt from the previous visible slot.
Settings keeps a 10 pt bottom inset. A sheet gets its distance to the next row from the sheet body. The caller
supplies the native control and manages draft state and enabled actions. The sheet adapter gives a secure field
the same spoken name as its visible label and preserves its content type and input limit.

`LabeledFormRow` takes a measured select or read-only value style, the optional visible label, the control or
value, and optional help. A select's label sits 6 pt above the control and its help 4 pt below. Settings' identity
server and the other section-named selects omit the row label. A read-only value sits 2 pt below its label
and remains selectable. Both row roles keep the 10 pt bottom inset. The app supplies control behavior,
accessibility names and text colours.

The Settings account header reserves the width of a complete account ID or the shortened `@…:server`
form before fitting the display name. The name and ID stay in one 40 pt row, and VoiceOver reads the complete ID.

`FormSectionBody` keeps the measured gaps between a form's related fields, status or help. Recovery confirmation
keeps its entry and actions together, and the shown recovery key uses monospaced text.

Settings Storage repeats the main window's active C37 storage warning above **On this Mac**. Both
placements render the same `HealthCard` and `BannerCardView` and route its action through `BannerActions`.
Settings uses the silent notice placement and clears it when the main window's storage warning clears.

## Settings list cards

`PrefsListSection` takes ordered items with their subject and available commands. The renderer derives
each item's identity from its subject, measures its content and places any separate removal control.
The raw `SettingsListCard` factory is reserved for the renderer. When a room name and notification
menu cannot fit side by side, the menu moves below the full name. An empty list fits the empty well.
An available add action follows the card. Devices use `DeviceListFrame` and `SecurityDeviceLabel`
for the device tile, name, last-seen line and verification seal.
Device selection, keyboard navigation and server capability checks stay with the live Devices pane.

## Person picture

| Contract | Implementation |
| --- | --- |
| Identity and source | `PersonPicture` binds a typed `UserId` and an optional address and room to a source from the displayed account. It can ask that source for a room-local address. The repository adapters own transport, decoding, account cache, and crop versus full-profile thumbnail policy. |
| States | Unknown identity uses the neutral tile where the placement supplies one. A known person gets the C28 vector fallback keyed by user ID. Loading and failure retain a kept image for the same address when available. Delivery keeps the identity and replaces the visible pixels. Rebinding, detaching a view, or closing a native menu ends the old demand. |
| Sizes | `PersonPictureSize.avatar` reads the C28 radius table and accepts a point size from the placement's measured token. `PersonPictureSize.profile` fits the available width with the SM61 cap, margin, and radius. The view reports the same geometry to both host frameworks. |
| Accessibility | `PersonPictureAccessibility.decorative` delegates naming to adjacent text or an enclosing control. `.labelled` supplies the image role and name for a standalone portrait. Activation and keyboard stay with the enclosing row, menu, or edit button. |
| AppKit and SwiftUI | AppKit embeds `PersonPictureView` or an `AvatarView` when the placement also supports room tiles or marks. SwiftUI uses `PersonPictureHost`. Menus that need an image use `PersonPictureState.menuImage`. |
| Virtualized callers | Transcript, thread, Mentions, search badges, headers and details can retain one observation per visible address and pixel size. They project the prepared pixels into the same picture tile. Identity, binding, generation checks and cancellation use the kit. |
| Callers | The inventory test looks for at least one construction or binding call outside the owner files using the entry-point pattern in `component-inventory.json`. `GeneratedPictureInventoryTests` also checks room/person face selection and direct uses of the fallback renderer. |

Room monograms and person photos share `AvatarFace`. The app's `AvatarView` supplies the account's picture source and resolves the presence or badge for the current surface. `PortraitPileView` owns the spacing and cut-outs for member stacks and header facepiles. `AvatarCountTile` draws the compact sidebar count with its measured type and palette. The account profile photo button owns editor actions, capability and progress chrome around the same picture.

## SwiftUI sheet

`SheetShell` takes a title, a measured size, the current body, and actions in reading order. The app adapter supplies the
dialog title style, close control, and card surface. Verification names its subject and supplies the actions permitted by the current phase.
The dialog preserves the 24 pt edge inset, 20 pt header-to-body gap, 24 pt body-to-footer gap, and 12 pt action
spacing. Resend and progress sit at the leading edge. Cancel precedes the primary action at the trailing edge.
Verification uses 16 pt between the title, subject and sentence, 20 pt from the sentence to step content, and trailing actions. The title keeps Cancel reachable while the sheet waits.

| Width | Use |
| --- | --- |
| 420 pt | Contact, photo, discovery, and identity forms |
| 560 pt | Verification |
| 460 pt | Room report |
| 480 pt | Export Logs with a native window title and trailing Close |
| 520 pt | Password, account departure, privacy and recovery, theme, device rename, agent approval, and conversation activity |
| 720 pt | Agent activity with a bounded table |

The shell takes the natural height of its current content. Validation, waiting and result states can grow or shrink
the same sheet. A caller with scrolling content supplies the bounded viewport. AppKit-hosted SwiftUI sheets publish
their current preferred size through a single host. The shell names the sheet window for accessibility.

## Settings window

`FormTitleBar` arranges the heading and the existing close control for both a fitted SwiftUI sheet and the
Settings window. Settings keeps its 76 pt title and 1 pt separator, and its close target stays centred 38 pt
from the trailing edge. Sheet titles keep their own padding and fit their content.

`SettingsWindowLayout` pins that title above the Settings navigation and pane. `SettingsPaneLayout` keeps the
account header and authorization notice above the scroll view and gives notices and sections the same 496 pt
measure. The app supplies the selected pane, enabled actions and account identity. A change of pane or account
restarts the scroll view and its local form state.

The verification body keeps the subject above the instructions and active phase. `VerificationComparisonCard` fits
seven 64 pt emoji tiles with their names or a field of decimal groups. A segmented control appears when both methods
were agreed. The 232 pt QR card stays white across appearances and the 320 × 240 pt camera starts its injected scan
only while the preview is mounted. `NativeFormAction` hosts the same native button and first-click policy in SwiftUI.

The account departure warning uses the inset card placement of `FormFeedbackLine`. `FormActionMenu` preserves
the native contact actions and the dialog's button role. `FormActivityTable` keeps fixed columns and a readable
heading above its bounded scrolling rows. A reset note spans the columns and each activity is announced as one row.
`FormActivityViewport` reserves the table's full height while the first page is read, so the attached sheet keeps
its title, App filter and footer when the rows arrive.
`FormFileChoice` is a form's file button: it hugs a short name and cuts a long one in the middle inside the body,
with the full name in its tooltip and for VoiceOver.

`NativeFormControl` mounts a measured AppKit control in SwiftUI, including the profile photo editor and the
approval sheet's `CachedFormIconImageView`. `SettingsInlineIdentity` keeps the blocked person's picture, name,
and optional ID together. `MessageExampleRow` aligns the sample sender and time above its wrapped message.

## Family catalogue and ownership

These are the contracts for subsequent landings. A row or shell owns its arrangement of child components, and the owner of the caller file makes the integration edit. Each landing moves the whole migrated contract, its current and legacy callers, and the applicable views and tests. Delete each displaced implementation with its last caller.

| Owner | Contracts and starting points | First complete change |
| --- | --- | --- |
| Rows and lists | Navigation row, DM preview row, activity row, passive people row, choice/result row, and virtualized list spacing. Start with `RoomList/RoomListRowView.swift` and `Window/MentionsListViewController.swift`. Preserve current density and scroller gutters. | Home, DM and Mentions on their measured geometry. |
| Controls and marks | Icon and text button, link, choice/switch, select, field, command model, tab/segment strip, count, unread and status marks. Start with `Design/Components/Buttons.swift`, `Marks.swift`, `FieldView.swift`, `PreferencesControls.swift`, `PreferencesControlRows.swift`. Controls owns these files even where Forms consumes them. | Prepare the measured choice mark in Preferences and Details. Notification marks require the Forms call and painter deletion in `SettingsPaneList.swift` in the same landing. |
| Feedback | Account reminder and status, feedback line, empty/failed/blocked content, skeleton, spinner and progress. Start with `Design/Components/ContentStates.swift`, `Notices.swift`, `SlackSpinner.swift`, `Forms/Banners/`, and `Window/Health/`. Keep copy, fitting and action availability consistent within each measured placement. | Account reminder. Keep account priority and persistence with WindowHealth. |
| Sheets, forms and Settings | Sheet and popover host, fitted body, footer, section, form row, Settings navigation and menu presenters. Start with `Forms/Rooms/FormKit.swift`, `Forms/FormHosting.swift`, `Design/Components/PreferencesRows.swift`, `Sheets.swift`, `CardPopover.swift`, `MenuCard.swift`. Forms owns edits in `FormKit.swift`. | AppKit content fitting, including in-place changes to Prompt and Add People. |
| Message anatomy and transcript overlays | Message text, header, inline reply context and summary, reaction, date pill, unread line and bar, viewport menu and jump controls, message picture and file tiles, and link preview. Start with `Timeline/` and the window adapters for inline media. Use one measured layout for the row and preserve viewport anchors through changes. | Inline and sticky date pill. |
| Search and window frame | Search field and suggestion panel, result navigation and cards, toolbar band, rail and shell card. Start with `Search/`, `Shell/`, `Window/InterfaceParts.swift` and search routing. Keep results, selection, capability checks and editor state on the shipped path when deleting earlier generations. | Move every suggestion caller onto the ordered panel. |
| Composer | Editor and sending states, attachments pending send, mention and other suggestions, and compose controls. Start with `Composer/` and `Compose/`. | Use a shared surface and gallery states for the shipped composer. |
| Details and thread panel | Room and profile details, member list composition, and thread panel content. Start with `Details/`, `Threads/` and `Window/Inspector/`. | Use shared rows and controls throughout the panes. |
| Sign-in and onboarding | Sign-in, first-run flow and their status and refusal surfaces. Start with `Auth/` and `Onboarding/`. | Use shared form, action and feedback parts in the shipped flow. |
| Calls and media viewer | Call controls and windows, the full media viewer, and app menus. Start with `Calls/`, `Media/` and `Menus/`. | Use shared controls and gallery states in the call and viewer chrome. |

Shared manifest, inventory, and gallery infrastructure belong to the foundation. Rows owns the Mentions list, Search and Frame owns its frame and route, and Feedback owns its footer contract. Messages owns the inline reply summary and message picture tile. Search and Frame edits the search card that consumes message previews and owns the thread panel divider. Details and Thread owns the panel content and member list composition and uses the shared person row. Forms owns Settings row files and uses the row and mark APIs.

## Conversation details

`ConversationDetailsHeader` arranges the title, identity, optional encryption badge, actions and
sections. Its 61 pt title row grows by 28 pt when actions are available and by 44 pt when the section
tabs are present. A pushed page gives the leading slot to Back and omits the action row and tabs.
The sheet supplies localized text, gated actions and the current selection.

`DetailsSection` fits the rows at the available width. Conversation and profile cards share the
same 9 pt radius, 1 pt rules and optional caption. The rows keep their own measurement and hit testing.

`ProfileIdentityLines` uses a 4 pt gap between visible identity fields on the profile panel and the
pushed person page. It centres the 8 pt presence mark and 12 pt clock in the same column.

## Profile panes and actions

`ProfilePopover` fits the 72 pt picture, selectable name and user ID into the 340 pt card.
Optional status and time lines take a 26 pt pitch. The footer fits one or two available actions.

`PillAction` fits a title, icon and optional menu chevron in one native button. The details
header and profile popover use the 28 pt compact face. The full profile uses the 30 pt face.
A split segment shares its edge with the neighboring menu control. Press takes precedence
over hover. The action's reach comes from what the caller can do.

The Threads tab, Members tab and Shared Conversations use the kit's static skeleton and the
inline weather line. The caller determines whether the read can be repeated before offering
Try Again.

`ProfilePaneHeading` fits the title and available Back action into a 44 pt row. Its 28 pt Close
target sits in native glass. A profile opened from a conversation adds a 34 pt context row and
rule. The room name links to its composer when reachable and remains readable otherwise.

`DetailsCardDocument` gives About and pushed cards one scroll layout with a 16 pt first
inset and gap and 24 pt below the final item. `DetailsPaneSurface` resolves the card fill
for the sheet and profile and adds the sheet's body tint under the active title only.

`DetailsSectionTab` shows a native section tab with an optional count, request dot or
upgrade mark. The sheet supplies the labels and current selection. `InlineCopyConfirmation`
fits the copy confirmation beside its link in the sheet. It has no pointer or keyboard target.

`DetailsRowFace` measures the same native controls it places in each details row. The kit owns
the row's height, label lines and optional control slots. The room or account supplies row data,
edit policy and commands. `FragmentLinkControl` follows the measured fragments of a wrapped
topic link and leaves the surrounding words selectable.

`DetailsDisclosureMark` fits a 15 pt navigation symbol beside the Shared Conversations
disclosure. The row keeps its trailing count and accessible action when the count updates.

`ProfileDocument` shares the photo, identity, actions and section placement between the pane and
the pushed person page. The leading-aligned portrait takes up to 240 pt, with the panel's
20 pt inset common to the photo, identity and actions. Its 12 pt clock and the presence mark share
a column with an 8 pt gap before the text. The first bordered card sits 20 pt below the actions and each later
card starts 12 pt after the previous one. `ProfileSplitAction` uses a 24 pt menu slot in the 30 pt profile call
face. A direct Join or Show Call fills both slots. `MemberLookupField` uses the native search
editor and cancel action inside the measured 36 pt field.

`DetailsGlyphs` owns the custom template artwork shared by the sheet, its settings and profiles.

The shared room row uses the 28 pt `CompactListRowVariant` and a 20 pt tile. An unresolved summary
takes the same slot with the static skeleton. `DetailsSection` keeps existing room controls mounted
as later pages arrive. `InlineNoticeView` gives the Members tab a 13 pt no-results line with one
clear action and is also the layout for C69's weather line.

`DetailsScrollView` fits the profile, person page and card pages to their native clip widths.
`DetailsSelectableLabel` permits pointer selection and keeps read-only text out of the key loop.
`DetailsListLabel` aligns group headings and the 12.5 pt member coverage notice in the same column.
`DetailsMembersSurface` keeps Find members and its inline state above the table on one clear field.
`DetailsMemberActionRow` aligns the invitation tile with the member portraits.
`MemberPressTable` holds the Members row and its More slot until release. The shared row plate
shows its pressed fill while held. Moving the pointer out cancels the press.
`DetailsMemberRowFace` fits the same portrait, name, secondary text and optional role for
members, join requests and pending invitations. Its 26 pt More slot stays in layout at rest.
`MemberRequestActions` keeps the available decisions 8 pt apart and passes their native actions
through unchanged. `DetailsInlinePresence` draws the online dot and away ring in the inline
name shared with the profile card.
`ProfileIdentityName` fits the verified seal and presence mark into the name's text.
`DetailsValueText` gives public and private room names their measured inline prefix.

## Thread panel header

`ThreadCardsTable` paints the Threads tab’s cards and their unread bands. `ThreadCardRowFace`
fits the heading, More link and reply slot to the message columns. `ThreadReplyRestButton`
uses the composer’s hairline and placeholder when a card has no mounted editor.

`ThreadPanelHeader` aligns the title and room link on one baseline. The room and private-room
lock collapse together before they crowd the 28 pt native menu and close targets. The header
takes its side insets from the adjoining conversation's header.

`ThreadPanelState` fits the static transcript placeholder and inline read failure below that
heading at the transcript's margins. The first 150 ms are clear. The header keeps Close
available and waits for the root before offering the root link or its menu.

`TranscriptLoadStateView` is what a conversation's transcript says while it has no row: "Loading messages…"
beside the kit's arc after the clear 150 ms, or the shared inline notice with Try Again when the read or fetch
failed. It sits in the middle of the transcript at C38's card measure, and only Retry takes clicks.

`ThreadReplyPlacement` fits the measured transcript and editor. When the root announces
existing replies, the editor and its drop target wait for the first prepared screen. After
the shared 150 ms delay, the loading surface can fill the spare space beneath the root. The
editor first appears with the measured 10 pt gap.

## Settings choice rows

`ChoiceRowLayout` places the native choice mark on the first text line and aligns help under the label. The
Preferences adapter supplies the mark's 13 pt side and title gap, the label's activation, and the current value.
Settings rows place single-line choices on a 26 pt pitch. Inline choices let their containing stack set the gap.
A dependent placement indents 24 pt and disables the mark and title together while its parent is off.
The native mark retains the keyboard stop and spoken state.

## Devices and encryption settings

`DeviceListFrame` and `SecurityDeviceLabel` share the device card, selected rows, skeletons and refusal measure
between Settings and the verification review. The `SettingsRowPlate` gives both the same 4 pt inset and 8 pt radius.
`DeviceRequestLayout` fits the health line's name and action in available space while retaining the full spoken message.
The encryption card uses `FormSectionBody` for its measured headings and groups.

## Sign-in and onboarding page layout

`SetupPageLayoutView` lays out the rows supplied by the sign-in and first-run hosts. The centred page has a
400 pt form column, a title that can extend to 600 pt, and a header centred 38 pt from the top. A first-run step
has a 660 pt column starting 77 pt from the leading edge where it fits. Both keep 20 pt side clearance when
space is tight. Row gaps follow DESIGN 3.22.2 and 3.23. An overflowing column moves intact into a transparent
overlay scroller. The host supplies the rows and owns editing, focus, and actions.

The step layout can reserve the measured row for a pending operation. The empty row is silent and has no children.
A short notice can appear or clear without moving the field or actions, and a longer refusal can take the space it needs.

The device grant keeps the manual code and address next to its QR plate. At 480 pt tall it fits the plate to the
remaining space. If the page still needs scrolling, the visible scroller leads to the rest of the content and the
status and Cancel stay in the footer.

`SetupWindowChrome` supplies the native launch window. `SetupPageHost` fits the same page in an embedded
container or in a sheet. On a short registration page, Continue and Back stay visible while the fields scroll.
`SetupPageTransition` crossfades sign-in and registration pages and moves them 8 pt in the navigation direction
with standard motion. Reduce Motion uses the quick crossfade.

## Setup labels, server tiles and QR codes

`SetupFormLabel` measures attributed text for the setup column and keeps its wrapping, focus and line limits.
`ServerTileView` paints the same monogram in the page header and in a method button. A method uses the 16 pt
tile, 4 pt radius and 8 pt text gap from DESIGN 3.22.2 and 3.22.5. Verification and the device grant use one
exact-byte QR encoder. It supplies a four-module quiet zone and distinct 180 pt verification and 224 pt
device-grant placements. The latter fits a narrower form and includes a spoken code description.

## Setup fields and region menu

`SetupFieldBoxView` and `SetupSelectBoxView` share the 46 pt editor face, 4 pt exterior halo and 12 pt text inset.
The face uses 12 pt corners in sign-in and 8 pt in first run. Focus and refusal use their own edge and halo colours.
The field's suffix stays on the same line and gives up space at half the available width. Native fields keep editing
and input limits. The region menu keeps the system picker and aligns its title and chevron with the editor face.

## Setup quiet actions

`SetupQuietActionPlate` uses one rounded outline for the hover, press and focus surfaces. On a setup page its 10 pt
horizontal and 4 pt vertical extension are included in the native hit target.

## Setup actions

`SetupButtonFace` draws the 44 pt primary and provider actions with the measured hover, press and disabled treatments.
The primary retains its fill and renders a progress arc during its own request. Setup checkboxes share the kit's
13 pt choice mark.

## Reference text

`ReferenceTextView` provides the original document as selectable, read-only native text. The View Source window
uses `ReferenceWindow` for its 560 × 480 pt initial measure and resizable native chrome. The event and its account
stay in the host. The gallery captures light and dark at 320 × 292 pt.

`ReferenceSourceStatusView` uses the shared progress line and inline notice for the initial read, a missing event,
and a read failure with its native Retry. The host retries only the account's local read and keeps the same window.

`AboutIdentityView` fits a 64 pt icon, the name, the version and optional copyright at 284 pt. The host supplies
the bundle values, font and inks. About uses the fixed native `ReferenceWindow` without a title bar separator.

## Recovery key card

`RecoveryKeyCardView` displays the already formatted key in first run and Settings. It draws four groups per line
in 16 pt monospaced type at 16 pt insets, with a 1 pt edge inside its 12 pt corners. The host continues to supply
the display roles and own the key lifecycle and actions.

## Setup decorative rows

`SetupDecorativeRows` measures and assembles the page header, divided alternatives and action row. Header symbols
are decorative. The divider preserves the clear space on both sides of its label. Step actions stay in reading order
as the component moves controls onto successive lines at narrower widths.

## Setup notices, inline rows and type

`SetupNoticeLayout` assembles the status sentence and its optional progress arc, the field refusal and weather line,
and the field-attached callout. It aligns the warning symbol with the first line of copy and keeps callout links in
reading order when they wrap. The app supplies the sentence, current ink, contrast and native link actions.

`SetupInlineRows` lays out helper text and its links, the registration lead-in and its action, and a checkbox with
its policy link. `SetupTextLayout` fits the title to two lines and aligns inline glyphs with the body. The page owns
which controls and strings each step needs.

## Media viewer

`MediaViewerPane` owns C71's picture viewport, glass controls, progress and failure layout. Its host supplies the sender
picture, resolved design roles, the localized item and the available commands. It keeps the fitted image and preview
on the same zoom policy, shows a spinner until a preview arrives, and centers the complete failure explanation with
Retry only when useful. The narrow failure gallery uses a white preview in all four appearance modes. The host binds
account media, supplies native video playback and connects the commands to the window. Video keeps the preview and
spinner until its player opens the file. The progress sweep retains its phase when the viewer is resized and stays
clipped to its track. Opening places an opaque matte under the viewer and reveals the viewer alone, so one picture and
one header show at every frame. `MediaViewerPlayButton` is the 24 pt Play and Stop circle over an animated picture
with autoplay off: one native button whose symbol and name change for one run, with denser rest, hover and held fills.

## Incoming call card

`RingInvitationCard` arranges the caller picture, two-line invitation and authorized response buttons in the 244 × 124 pt
card from §3.25.3. When long identities compete for space, it measures the localized sentence at its actual width and
shortens the display names before drawing. VoiceOver gets both the full caller name and the called account when it is
shown. A room without permission to answer gets a single response in the trailing position. The panel enters with a
12 pt rise and fades out on dismissal. Reduce Motion uses opacity alone.

## Call device menus

`CallMenuStatusRow` supplies legible, noninteractive facts about the microphone and speaker defaults and camera availability.
The native menu retains its choice actions and puts its top below the painted call stage.

## Call keypad

`CallKeypadView` places the twelve native telephone keys on an opaque popover field. Each key keeps its 52 pt hit area
and the same resting appearance. The call supplies the available tone actions and the spoken labels for the two symbols.

## File cards

Photo and video tiles and the document row share opening, context menus and VoiceOver actions. Document rows
reserve their action measure at rest and while the bar is visible, keeping the filename and metadata in place.
A filename can use two lines when it exceeds the available measure. The host supplies each file's thumbnail,
actions and opening command.

## Files action bar

The Files action bar arranges the current file's native controls on a shared glass surface. Its measured outline
and inset interaction treatment stay the same across hover and press. The file host supplies available actions and
their keyboard and accessibility behavior.

`OriginalFileActionState` applies the same pending reason to the Save button and native menu items. The menu subtitle,
button tooltip and accessibility help follow the same original download.

## Files tab layout

`FilesTabSurface` fits the gallery, waiting placeholders and content states under the same 44 pt navigation row.
Document placeholders share the loaded rows' 64 pt pitch. `FilesCollectionView` takes a column change in
one frame, with no transition, and keeps the leading visible tile anchored through it; the current filter supplies
the count and empty-state wording.

## Native media preview

Quick Look series and standalone playback share an AppKit window component. The media host passes in Apple's player
or Quick Look renderer, the filename, and its keyboard route. The document pane keeps its 720 × 540 pt starting size,
shows the waiting indicator after the loading grace, and displays the system's unavailable preview after a failed
read. The opener owns temporary plaintext, selection checks and retry eligibility.

## Gallery, lint and inventory

- Render the shipped component for every applicable state and role size in light, dark, light increased contrast, and dark increased contrast. Inject clocks, asynchronous data, and appearance. Use `ComponentGallery.bitmap` for offscreen cases and the existing design suite for assembled scenes.
- Give each test the name of the mistake it catches. Assert measured geometry or representative pixels independently of the renderer, and assert state transitions, actions and AX where applicable. The picture tests exercise a retained photo during loading and failure, measured role bounds, accessibility reuse, and a late callback after an account change.
- L51 checks direct dimensions, spacing, radii, font sizes and colour expressions in Swift UI, text-layout and app-role source. Migrate existing values out of the counted record in `scripts/debt/component-style.tsv` when their owning component moves. Add metrics and colours to the named design tokens.
- L52 checks catalogue-defined ways to draw a component or bind its private data outside the owning files. The inventory requires one entry per component, existing owner files, and at least one call outside those files. For a new component, add its entry point and bypass patterns. Review neighbouring drawing code for changes a source pattern cannot infer.
- Run the matching suite under the limiter through `scripts/test-target.sh FabricComponentsTests --scratch-path .build/b`. Before submitting a migration, run the affected callers, gallery, and lint. The admission queue runs the full UI and design composition suites on the merged tree. Keep first-click, generated-picture and render-matrix checks current.

## Composer field and context

`FlippedContainerView` gives the composer, its native pickers and the shell the same top-down coordinate system.

`ComposerFieldChrome` wraps the native editor and its accessory views in one Liquid Glass container. The 8 pt plate
takes a 1 pt inside outline. Pointer editing changes the outline role. Keyboard focus also draws a 4 pt outside halo.
The placeholder passes clicks through and hides for text, marked text, a paragraph block or a replacement bar. Inline
edit shares the inside outline. The host owns the editor and its text system. `ComposerSendAction` keeps the 32 × 28 pt
native target and takes its ready state from the editor.

`ComposerReplyContent` fits a loaded 28 pt thumbnail and its media-kind label inside the 48 pt reply band. The room and
thread hosts project pixels from their existing timeline tile. `ComposerPollChoiceList` clips the choices to the space
left below the fixed menu and Cancel. Choices retain their 32 pt height and 6 pt gap while the viewport scrolls.
The question and Send stay below it. A full-height choice centres its native line with an 8 pt inset.
`AttachmentRemoveControl` preserves the full 20 pt native hit target when the pointer moves into either 6 pt overhang.

`ComposerIconAction` paints the group of native tools and selected format buttons, including the underline on Format.
`ComposerActionStrip` arranges their measured frames and rules in either direction. It fits the available commands and
puts the rest in the native overflow menus. The 32 pt poll choice uses a 1 pt C69 outline while the native field editor
has focus. The Add action can show the shared progress arc while its originating composer reads a location.

`ComposerNoticeBand` fits warnings and trust text beside their glyph and optional actions. Wrapped warnings keep
their first line aligned with the glyph and expose the complete explanation when it is truncated. A failed draft read
uses this same band and its local Try Again action.
`ComposerUploadProgress` holds the percentage and finishing state in one measured column. The shared
`RoomStatusStrip` sizes the caption and native actions when the room replaces the composer.

`ComposerAttachmentChip` draws the attachment face, media, filename, duration and warning state.
`ComposerAttachmentBand` wraps the native targets in a two-row viewport and leaves room for the Remove overhang.
`ConversationDropSurface` supplies the target highlight and the optional group-drop confirmation.

`ComposerCompletionPlate` and `ComposerEmojiCell` keep pointer hover separate from keyboard selection.
Mention, emoji and recipient rows show their held face until release. Releasing outside preserves the query or draft.
`ComposerPackImageView` presents emoji, sticker and pack art. `ComposerPackTabs` reveals the selected pack inside
its scrolling rail. `ComposerStickerPlacement` keeps the sticker grid and disclosure inside the invoking pane.
After keyboard scrolling, the sticker footer names the Return target until the pointer moves.

`NewMessageHeader` places the title, To label, recipient entry and notice. `NewMessageOverlayView` routes hits to
the heading and entry while letting the conversation receive its own clicks. `PeopleTokenLayout` wraps the recipient
tokens and leaves a full native input line after them.

`ComposerDocumentMark` draws quote bars, code blocks, inline code and list marks using TextKit's existing frames.
`ComposerMentionGlyph` supplies the mention attachment's image and baseline without touching selection or coding.

`RecipientTokenView` and `RecipientSuggestionsSurface` provide the recipient chip and attached list across New Message
and the room forms. A finished empty lookup explains how to enter a full address. New Message shows its
recovery hint when an unmatched recipient is committed and clears it when the last unmatched chip is removed.
The list uses `CompactListRowView` for people. The same row's completion variant measures command,
mention and emoji results, and `ComposerCompletionFooter` wraps the encryption explanation beneath them.

`ComposerPickerCard`, `ComposerPickerText`, `ComposerStickerFrames` and `ComposerEmojiFrames` supply the measured
picker parts. `ComposerPickerPopover` puts the emoji chooser in the native popover, and `ComposerPackManagement`
places saved or unavailable packs beside their Remove actions in a bounded list. The 420 pt Manage Packs modal uses
the shared C67 title, close control and primary Done action.

`ComposerNativeEditor` installs the TextKit 2 storage and native controls for both editor placements.
`ComposerNativeEditorView` paints the document marks behind the native text and caret. Each host supplies its typing
font, spelling policy, and measured document marks.
`ComposerAccessoryText` fits the placeholder and Return hint, `ComposerInlineNotice` places edit failures beneath
the draft, and `ComposerPollHeader` keeps the choices' options and Cancel above the scrolling fields.

A view that draws its own visual surface belongs in the kit even when it has one caller. Give it typed inputs, the states it needs, and a gallery case. A screen can remain in its family module when it assembles catalogue components.

Pin each critic finding in the gallery and include its ID in the signed commit title.

`TimelineJumpStatusView` centres the current linked-message status and keeps the transcript reachable around it.
Only a visible retry takes clicks. `HistoryGapWeather` reserves separate space for the history failure reason and Retry.
`MessageOverlayTarget` gives transcript files and linked timestamps their native hit area. `PassThroughView.tooltip`
carries the inline image and link help while leaving the message text reachable.
`MessageBodyInk` paints the measured transcript line, formula, inline image, selection and marks. `MessageMediaTile`
lays out the loading, failed, picture and video states without taking over requests or playback. `MessagePicturePlayButton`
draws the native play action for a still animation.
`UnreadGroupHeaderView` heads one conversation's group in the Unreads view: a native caret that opens or collapses it,
the conversation's mark, name and unread count, and a native Mark as read that stays whole at the trailing edge.
`VoiceWaveformLayout` spreads a voice message's sent waveform over its file card as rounded bars, each the loudest
level of its stretch, with flat bars when none was sent; the card puts the clip's length after them.

## Transcript placement

A message component measures its part at the text column width supplied by the
transcript. One row measurement supplies the native table's height and the
geometry for the row's text, decorations, and action targets. Intrinsic-size
parts such as reactions, sender warnings, and previews take part in the same
width pass.

The viewport controller places and clips rows and overlays and restores the
reading anchor after layout. Component updates supply their new measurements.
The viewport keeps the same visible row and offset while reading, or the live
end while following. A cold opening can choose the first unread row once unread
state is known and before the reader scrolls or types. A receipt that moves the
New line leaves a reader at the live end.

## How far the kit reaches

On 21 November 2026, at develop `671f188567`, the census found 556 view and controller types in `FabricUI` and `FabricAppRole`. It includes SwiftUI views and representables, AppKit views and controllers including window controllers, and the gallery views declared in those targets. Family ownership follows the declaring file, using explicit rules for the ten families. The unowned row keeps every declaration outside those rules visible.

| Family | Catalogued component | Tokens only | By itself | Outside the catalogue |
| --- | ---: | ---: | ---: | ---: |
| forms | 59 | 59 | 57 | 116 |
| search-and-frame | 8 | 27 | 31 | 58 |
| message | 5 | 20 | 31 | 51 |
| composer | 1 | 32 | 13 | 45 |
| calls-and-viewer | 0 | 17 | 27 | 44 |
| details-and-thread | 1 | 17 | 24 | 41 |
| controls | 13 | 9 | 17 | 26 |
| rows | 0 | 13 | 13 | 26 |
| sign-in | 0 | 10 | 16 | 26 |
| feedback | 8 | 8 | 6 | 14 |
| unowned | 0 | 7 | 7 | 14 |
| **Total** | 95 | 219 | 242 | 461 |

A type counts as catalogued when its code, extensions or inherited implementation use a registered entry point and the scan finds no local drawing or visual literal in the app modules. An owner declaration counts when its type is a registered entry point. Mixed views still count as remaining work. They go under tokens only when the scan finds shared tokens and no local style literal, or under by itself otherwise. The by-itself column also includes types whose only rendering evidence is native defaults. The ranking uses the two columns outside the catalogue.

```sh
/usr/bin/python3 scripts/component-coverage.py
/usr/bin/python3 scripts/component-coverage.py --summary
```

The full output gives the qualified name, family, category, matched evidence and source location for each declaration. It retains catalogue evidence on mixed rows so the next migration can preserve the parts already shared. The scan is lexical and follows local inheritance, type aliases and extensions. Inspect indirect composition and run the relevant gallery cases before calling a mixed surface complete. Update the module and native base lists when adding a UI module or a new framework view type.

The design gallery seats its captions and samples with `GallerySheetLayoutView`. Cell backdrops, colour swatches and type specimens use `AppKitFormSurface` with circular corners, and the text size gallery displays the same example as Settings.

`RowAccessibilityTarget` exposes the current row's role, name, value and actions. Its host owns input and passes the row's accessibility focus and disclosure state to the target.

### Views with no family assignment

- `FabricAppRole.HelpWindowController` · by itself · `Sources/FabricAppRole/Window/HelpWindow.swift:12`
- `FabricAppRole.SourceWindowController` · tokens only · `Sources/FabricAppRole/Window/SourceWindow.swift:15`
- `FabricAppRole.StatusLineController` · by itself · `Sources/FabricAppRole/Window/MainWindowController+Commands.swift:890`

## Detached and docked calls

The call stage takes the current participants, camera or share surfaces, waiting, held and ended state, and the
available actions. Its separate title and control bands, participant and share tiles, captions and split controls
own the drawing. The native window frame keeps the dark appearance and honors Increase Contrast. The docked bar
uses the supplied title, Show Call Window and Leave actions. The account continues to own capabilities and the
call's media and window placement.

The mini audio stage keeps its 78 pt portraits above 24 pt identity lines in the 14 pt name role. The compact
control row reserves the camera's measure while the call reads its capabilities, so the surrounding controls
keep their positions as the camera becomes available.
