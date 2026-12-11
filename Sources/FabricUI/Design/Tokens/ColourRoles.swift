internal import QuartzCore

/// Colours shared by all themes.
nonisolated package enum ColourRole: String, CaseIterable, Sendable {
    /// 2.6.6; used by C30; every card: C35, C42, C44, C45, C47, C53, C56, C64, C67, C69
    case cardBackground
    /// 2.6.6; used by C30
    case cardRim
    /// The workspace tile's ring in the rail, Slack's 1 pt rgba(232, 232, 232, 0.13) outside it in dark
    case railAccountEdge
    /// The rail's + at rest, Slack's rgba(227, 206, 235, 0.8); under the pointer it takes `railGlyph`
    case railCreateGlyph
    /// Software update button and completed portion of its progress ring.
    case railUpdate
    /// Empty portion of the update ring against the workspace field.
    case railUpdateTrack
    /// The ring round the chosen space's tile, Slack's ring round its chosen workspace.
    case railSpaceRing
    /// The border round the sidebar and conversation, Slack's rgba(121, 124, 129, 0.3) over the window field in dark
    case containerRim
    /// 2.6.6; used by C30
    case cardHighlight
    /// 2.6.6; used by C30, 2.9.9
    case cardEdge
    /// 2.6.6; used by C35, C37, C38; part 2's `labelColor` on cards (C40, C41, C45, C46, C52, C53, C59, C64, C67, C69); 2.2 `messageBody` and the other body roles
    case bodyText
    /// 2.6.6; used by C35 title, C40 sender names, C54 title, C64 result names; 2.2 `senderName`, `headerTitle`, `introTitle`, `searchTitle`, `searchRowName`
    case nameText
    /// 2.6.6; used by 28 components, C35 to C69; 2.2 times, context lines, receipts, `typingLine`, unselected tabs
    case metaText
    /// 2.6.6; used by C35's header buttons (the bell, Find, the call segments, the facepile count, More), its unselected
    /// tabs, and C54's More and Close: Slack's header ink
    case headerGlyph
    /// 2.6.6; used by C35's topic and C54's room name after "Thread": Slack's secondary grey (channel-header/005,
    /// threads/009 #616061)
    case headerSecondary
    /// 2.6.6; used by C39 the direct conversation intro's sentence (Slack's `owner/02`: the body's colour in light, the
    /// metadata's in dark)
    case introSentenceText
    /// A room intro's sentence and the room's name and glyph in it: Slack's `--dt_color-content-pry`, the foreword
    /// description's colour (the reference Slack, 2026-12-05: #F8F8F8 in dark)
    case roomIntroText
    /// 2.6.6; used by C35, C37, C40, C42 to C45, C47, C50, C51, C53 to C58, C62, C64, C67 to C70
    case hairline
    /// The keyline over a delivered picture's edge: Slack's outline over its image previews
    case pictureEdge
    /// 2.6.6; used by C35, C40, C50, C57, C61, C67
    case rowHover
    /// The held face on a native member row.
    case rowPressed
    /// 2.6.6; used by C46 removal tile, C58 "@room" tile, C63, C64 room tiles and the "On server" chip
    case tileFill
    /// 2.6.6; used by C67 outlined buttons and sheet fields, C69
    case controlEdge
    /// 2.6.6; used by C35: the 1 pt edge of the header's two outlined buttons, the facepile and the call split button,
    /// and the rule between the call button's segments (Slack's: channel-header/011 #E9E9E9, owner/02 #2F3234)
    case headerButtonEdge
    /// 2.6.6; used by C67
    case onPrimary
    /// 2.6.6; used by C38, C41, C42
    case skeleton
    /// 2.6.6; used by C35; 2.2 `notEncryptedBadge`; 3.14.3
    case notEncryptedBadge
    /// 2.6.6; used by The 1 pt edge the "Not encrypted" badge gains under Increase Contrast (2.6.6: "with a 1 pt `hairline` IC edge").
    case notEncryptedBadgeEdge
    /// 2.6.6; used by C64 message cards (new role, 2.6.15)
    case resultCard
    /// 2.6.6; used by C64 message cards (new role, 2.6.15)
    case resultCardEdge
    /// 2.6.6; used by C64
    case selectedCardTint
    /// 2.6.6; used by C54 and 3.13.7, 3.13.8: the field of every header tab (Threads, Pins, Files) the white cards lie on,
    /// Slack's grey (`threads/028`, `states/071`, `channel-header/034`)
    case tabField
    /// 2.6.6; used by C54: behind a Threads card's replies under its New line, Slack's pale blue (`threads/031`)
    case threadsUnreadTint
    /// A month calendar's chosen day's cell.
    case calendarChosenFill
    /// 2.6.6; used by C54 and 3.4.3: the field of the Threads tab and the Threads page under their cards, Slack's Threads
    /// view's (33, 36, 40 in dark, the reference Slack, 2026-12-05), a step lighter than the cards on it; Slack's grey in
    /// light
    case threadsField
    /// 2.6.6; used by C54 and 3.4.3: a Threads card's 1 pt edge, Slack's rgba(121, 124, 129, 0.3) in dark (the reference
    /// Slack, 2026-12-05), the hairline in light
    case threadsCardEdge
    /// A page's tab at rest (the Drafts & sent page's Drafts and Sent), Slack's #B9BABD in dark; the meta text in light
    case pageTabText
    /// A page's selected tab, Slack's #F8F8F8 in dark; the name text in light
    case pageTabSelected
    /// The dim behind the details dialog, Slack's `--dt_color-base-modal`
    case detailsScrim
    /// The details dialog's body under its tabs, Slack's #212428 in dark
    case detailsBody
    /// The details dialog's ring and its cards' edges, Slack's #E8E8E8 at 13 percent
    case detailsEdge
    /// The details dialog's footnote (the room's ID), Slack's #E8E8E8 at 70 percent
    case detailsFootnote
    /// The bar under a page's selected tab, Slack's #E3CEEB in dark; the create tile's aubergine in light
    case pageTabBar
    /// The edges of a Drafts & sent card's rows, Slack's black at 10% in dark; the hairline in light
    case listCardEdge
    /// A Drafts & sent row under the pointer, Slack's #222529 in dark; the suggestion fill in light
    case listCardHover
    /// A Drafts tab card's conversation name and its glyph, Slack's #F8F8F8 in dark; the name text in light
    case draftCardName
    /// A Drafts tab card's words, Slack's #B9BABD in dark; the meta text in light
    case draftCardText
    /// A Drafts tab card's time, Slack's #9A9B9E in dark; the meta text in light
    case draftCardTime
    /// The Drafts & sent page's Select all bar in Edit mode, Slack's in dark; the suggestion fill in light
    case draftsSelectBar
    /// A danger button's fill (the Drafts & sent page's Delete), Slack's in dark; the destructive fill in light
    case dangerButton
    /// A disabled danger button's fill (the Drafts & sent page's Delete), Slack's in dark; the Threads field in light
    case dangerButtonDisabled
    /// A disabled danger button's title, Slack's in dark; the meta text in light
    case dangerButtonDisabledText
    /// A primary button's fill (a dialog's Next, Create), Slack's in dark; the primary green in light
    case primaryButton
    /// A dialog field's help line and a choice's second line, Slack's in dark; the meta text in light
    case dialogHint
    /// A dialog's outlined button edge (Back), Slack's in dark; the control edge in light
    case dialogButtonEdge
    /// A dialog field's resting edge, Slack's in dark; the control edge in light
    case dialogFieldEdge
    /// The ring just outside a modal over the scrim, Slack's in dark; the container rim in light
    case modalRing
    /// A checkbox's box, the native dark one Slack's pages draw; the card background in light
    case checkboxFill
    /// A checkbox's 1 pt edge, the native dark one's; the control edge in light
    case checkboxEdge
    /// A checked checkbox's fill, the native dark one's; the link blue in light
    case checkboxChecked
    /// A checked checkbox's fill under the pointer, the native dark one's; the link blue in light
    case checkboxCheckedHover
    /// A Drafts tab card's 1 pt ring outside its edge, Slack's #E8E8E8 at 13% in dark; the hairline in light
    case draftCardEdge
    /// A card popover's ring outside its fill, Slack's in dark; the hairline in light
    case cardPopoverRing
    /// A checked checkbox's tick, the native dark one's; white in light
    case checkboxMark
    /// A Drafts & sent row's message and time; Slack's #E8E8E8 at 70% over the card is the meta text
    case listCardDetail
    /// The tile a room's Drafts & sent row draws in its avatar's place, Slack's #35373B at 50% in dark; the hairline in
    /// light
    case listCardTile
    /// A Directories row's meta line and the search field's magnifier, Slack's in dark; the meta text in light
    case directoryDetail
    /// The edges of the Directories page's room rows, Slack's in dark; the hairline in light
    case directoryRowEdge
    /// The ring round a Directories person card, Slack's in dark; the hairline in light
    case directoryCardEdge
    /// The square behind a Directories person card's photo, Slack's in dark; the Threads field in light
    case directoryPhotoFill
    /// A Directories person card's active dot, Slack's in dark; the online presence in light
    case directoryPresence
    /// The Directories search field's edge at rest, Slack's in dark; the control edge in light
    case directoryFieldEdge
    /// The rule between the profile pane's sections, Slack's in dark; the hairline in light
    case profileRule
    /// The tile behind a profile contact row's glyph, Slack's in dark; the threads field in light
    case profileContactTile
    /// A profile contact row's label, Slack's in dark; metadata in light
    case profileFieldLabel
    /// The profile card's role banner, Slack's in dark; the threads field in light
    case profileCardBanner
    /// The Directories search field's placeholder, Slack's in dark; the placeholder in light
    case directoryPlaceholder
    /// An Activity row's name and words once read, Slack's secondary content in dark; the body text in light
    case activityRowText
    /// An Activity row's time, context line and dense location, Slack's tertiary content in dark; the meta text in light
    case activityRowMeta
    /// An unread Activity row's name and words, Slack's primary content in dark; the name text in light
    case activityRowUnread
    /// An Activity row and outlined toolbar button under the pointer, Slack's secondary base hover in dark; the row hover
    /// in light
    case activityRowHover
    /// A search result card's fill, Slack's in dark; the result card in light
    case searchCardFill
    /// A search result card under the pointer, Slack's lilac wash in dark; the row hover in light
    case searchCardHover
    /// The edges of the search page's cards, chips and pills, Slack's in dark; the hairline in light
    case searchCardEdge
    /// A file card's edge under a search result, Slack's in dark; the hairline in light
    case searchFileCardEdge
    /// A file card's edge under the pointer, Slack's in dark; the hairline in light
    case searchFileCardEdgeHover
    /// The search page's chips, their glyphs and the popover's names, Slack's primary content in dark; the name text in light
    case searchControlText
    /// The search page's count, a card's conversation and its pills, Slack's tertiary content in dark; the meta text in light
    case searchSecondaryText
    /// The search page's "Sorted by" and the popover's Clear and key hints, Slack's secondary content in dark; the meta
    /// text in light
    case searchQuietText
    /// The selected suggestion of the search popover.
    case searchSuggestionSelected
    /// The fill behind a mention or room name in an Activity row's words, Slack's highlight surface in dark; the other
    /// mention fill in light
    case activityPillFill
    /// The edge of the density toggle's chosen half, Slack's secondary outline in dark; the control edge in light
    case activityToggleEdge
    /// The ring round the hovered Activity row's buttons, Slack's in dark; the hairline in light
    case activityActionRing
    /// The page checkbox's fill, as Slack's draws in dark; the control background in light
    case activityCheckboxFill
    /// The page checkbox's edge, as Slack's draws in dark; the control edge in light
    case activityCheckboxEdge
    /// The Unreads button's fill while on, Slack's highlight base in dark; the selected card tint in light
    case activityQuickFilterFill
    /// The Unreads button's edge, glyph and words while on, Slack's highlight outline in dark; the link in light
    case activityQuickFilterInk
    /// 2.6.6; used by C47
    case localNoticeFill
    /// 2.6.6; used by The 1 pt edge a local notice band gains under Increase Contrast (2.6.6).
    case localNoticeEdge
    /// 2.6.6; used by the 32 pt and 36 pt glyph tiles in choice rows and device rows, 3.14 (`states/014`); new role, 2.6.15. It starts equal to `tileFill` and is its own role so these tiles can change alone
    case glyphTileFill
    /// 2.6.6; used by The 1 pt edge a glyph tile gains under Increase Contrast (2.6.6).
    case glyphTileEdge
    /// 2.6.7; used by focus and keyboard selection, the caret, the Threads dot, poll marks, the selected result's edge, the verified seal: C28, C29, C35, C40, C42, C44, C53, C54, C56, C58, C64, C69
    case accent
    /// 2.6.7; used by C40, C41, C42, C46, C48, C53, C54, C56, C63, C64, C65, C67, C70; 2.2 `linkPreviewTitle`, `replyCount`
    case link
    /// 2.6.7; used by C40 row focus. System controls, the search field included, draw their own ring
    case focusRing
    /// 2.6.7; used by C40: a keyboard-focused message's edge and, at 30%, its halo, as Slack rings its message
    case messageFocusRing
    /// 2.6.7; used by C35
    case tabUnderlineNotKey
    /// 2.6.7; used by C35 `star.fill`
    case favouriteStar
    /// 2.6.7; used by C45; 2.2 `newLabel`
    case newLine
    /// 2.6.7; used by 3.24 the chosen pane's row in Settings: fill, symbol, label, its count pill and dot, the IC inner edge (new roles, 2.6.15)
    case prefsNavSelected
    /// 2.6.7; used by 3.24 the chosen pane's row in Settings: fill, symbol, label, its count pill and dot, the IC inner edge (new roles, 2.6.15)
    case prefsNavSelectedText
    /// The chosen tab's fill in Settings' pane list: Slack's Preferences tab blue.
    case prefsNavChosen
    /// 2.6.7; used by 3.24 the keyboard's 1 pt focus line round Add Account…'s pill in Settings, Slack's focus line
    /// (`channel-management/032`, `042`) (new role, 2.6.15)
    case prefsNavFocusRing
    /// 2.6.7; used by 3.24 the 3 pt halo round the keyboard's focus line on Add Account…, Slack's pale focus halo
    /// (`channel-management/032`, `042`) (new role, 2.6.15)
    case prefsNavFocusHalo
    /// 2.6.7; used by C32 the 1 pt ring outside the sidebar's find field while it has the keyboard: Slack's focus line
    /// for themed fields (`--dt_color-otl-hgl-1`), never the system accent
    case listFindRing
    /// 2.6.7; used by C32 the halo out to 5 pt outside the sidebar's find field while it has the keyboard: Slack's focus
    /// line at 30 percent
    case listFindHalo
    /// 2.6.6; used by C32 the title of the outlined button under the sidebar's empty find ("Search …"): Slack's primary
    /// content (`--dt_color-content-pry`)
    case listButtonText
    /// 2.6.6; used by C32 the 1 pt edge of that button: Slack's secondary outline (`--dt_color-otl-sec`)
    case listButtonEdge
    /// 2.6.6; used by C32 that button's fill while hovered or pressed: Slack's secondary base (`--dt_color-base-sec`),
    /// which in dark is its resting fill
    case listButtonHover
    /// 2.6.6; used by C33 the rule between the links atop the Home list and its sections: Slack's sidebar divider,
    /// `--sk_foreground_low` at 13 percent (232, 232, 232 in dark), white at 13 percent in light, where the pane is the
    /// theme's purple
    case listDivider
    /// 2.6.7; used by 3.14.13 the devices list's verified seal and 3.24 the pane list's unverified-Mac dot: Slack's own
    /// blue, never the system accent (new role, 2.6.15)
    case securityMark
    /// 2.6.7; used by C69, the forms and the searches that wait on the server (C63's people search, C64's server row):
    /// Slack's spinner arc (`search/030`, `031`), never the system's spinner (new role, 2.6.15)
    case spinnerArc
    /// 2.6.7; used by C64 the results card's chosen scope chip, Slack's active search filter (`search/024`, `search/023`)
    case filterChipChosen
    /// 2.6.7; used by C64 the chosen scope chip's words and padlock
    case filterChipChosenText
    /// 2.6.7; used by 3.24 the pane list's hover pill in Settings: Slack's Preferences tab hover, read from its pixels
    case prefsNavHover
    /// A translucent held face above a suggestion, including the keyboard candidate.
    case suggestionPressed
    /// 2.6.7; used by 3.24 the pane list's glyphs in Settings: Slack's Preferences glyph grey (new role, 2.6.15)
    case prefsNavGlyph
    /// 2.6.7; used by 3.24 the pane list's labels in Settings: Slack's Preferences row ink, a neutral near-black in light
    /// and white in dark (`preferences/003`, `004`) where `nameText` is plum-tinted (new role, 2.6.15)
    case prefsNavText
    /// 2.6.7; used by C69 a checked checkbox's fill and a chosen radio's ring and dot: Slack's own choice blue, #0076FF in
    /// light (`preferences/005`, `056`, `channel-management/006`) and its pale blue in dark (`search/055`), as `checkboxOn`
    case prefsChoiceFill
    /// 2.6.7; used by C69 an unchecked checkbox's and an unchosen radio's 1 pt edge
    case prefsChoiceEdge
    /// 2.6.7; used by C69 the inside of an unchecked checkbox and an unchosen radio
    case prefsChoiceWell
    /// 2.6.7; used by C69 and C67: the check of a checked checkbox and the ring's inside around a chosen radio's dot, on
    /// `prefsChoiceFill` and `checkboxOn`: white in light, Slack's dark ink in dark (`search/055`) (new role, 2.6.15)
    case prefsChoiceMark
    /// 2.6.7; used by C69 section descriptions, status lines and help under a choice, Slack's Preferences descriptions (`preferences/003`)
    case prefsDescriptionText
    /// 2.6.7; used by C69 an empty list card's well, Slack's empty-state box (`preferences/057`)
    case prefsEmptyFill
    /// 2.6.7; used by C67 the checked checkbox of the details, the Settings tab and the profile (`channel-header/043`)
    case checkboxOn
    /// 2.6.8; used by C40; C54 `openThreadRootIsTinted`: across the root of the thread open beside the conversation, in
    /// dark Slack's opaque `--dt_color-base-hgl-3`
    case threadRootTint
    /// 2.6.8; used by C40; C54 `openThreadRootIsTinted`: the open thread root's leading bar, clear in dark, where Slack
    /// draws none
    case threadRootBar
    /// 2.6.8; used by C40
    case pinnedTint
    /// 2.6.8; used by C40
    case pinnedGlyph
    /// The "Pinned by …" words over a pinned message, Slack's translucent foreground in dark
    case pinnedLabel
    /// 2.6.9; used by C41; 2.2 `mentionSelf`
    case mentionSelfFill
    /// Selected message text: Slack's selection in dark, the system's in light.
    case textSelection
    /// 2.6.9; used by C41; 2.2 `mentionSelf`
    case mentionSelfText
    /// 2.6.9; used by C41; 2.2 `mentionOther`
    case mentionOtherFill
    /// 2.6.9; used by C41; 2.2 `mentionOther`
    case mentionOtherText
    /// 2.6.9; used by C63, C64; 2.2 `searchMatch`
    case searchMatchFill
    /// 2.6.9; used by C63, C64; 2.2 `searchMatch`
    case searchMatchText
    /// 2.6.9; used by C63 the search field's modifier clauses
    case searchTokenFill
    /// 2.6.9; used by C63 the search field's modifier clauses
    case searchTokenText
    /// 2.6.9; used by C49, C50 Add Reaction pill, C69
    case reactionFill
    /// 2.6.9; used by C49, C50 Add Reaction pill, C69
    case reactionEdge
    /// 2.6.9; used by C49, C50 Add Reaction pill, C69
    case reactionCountOther
    /// 2.6.9; used by C49, C50
    case ownReactionFill
    /// 2.6.9; used by C49, C50
    case ownReactionEdge
    /// 2.6.9; used by C49, C50
    case reactionCountOwn
    /// 2.6.9; used by C49: the edge a reaction pill of others' gains while the pointer is on it (Slack's hover look)
    case reactionHoverEdge
    /// The Add Reaction pill's smiling face at rest
    case addReactionGlyph
    /// The fill inside the Add Reaction pill's face while hovered: Slack's yellow in light, none in dark
    case addReactionFaceHover
    /// The file name line's collapse caret over media
    case fileCaret
    /// "(edited)" after a message's last word
    case editedMarkText
    /// The tile where a deleted message's avatar would be, as Slack's tombstone.
    case tombstoneTile
    /// The trash glyph on a deleted message's tile, as Slack's half-white over that tile (opaque, as glyph marks tint over black).
    case tombstoneGlyph
    /// The date pill's day and caret
    case datePillText
    /// The date pill's faint shadow under it, as Slack's
    case datePillShadow
    /// A message row's fill while the pointer is on it
    case messageRowHover
    /// 2.6.9; used by C41; 2.2 `codeBlock`
    case codeBlockFill
    /// 2.6.9; used by C41; 2.2 `codeBlock`
    case codeBlockEdge
    /// 2.6.9; used by C41; 2.2 `codeBlock`
    case codeText
    /// 2.6.9; used by C41
    case syntaxKeyword
    /// 2.6.9; used by C41
    case syntaxType
    /// 2.6.9; used by C41
    case syntaxNumber
    /// 2.6.9; used by C41
    case syntaxComment
    /// 2.6.9; used by C41; 2.2 `inlineCode`
    case inlineCodeFill
    /// 2.6.9; used by C41; 2.2 `inlineCode`
    case inlineCodeEdge
    /// 2.6.9; used by C41; 2.2 `inlineCode`
    case inlineCodeText
    /// 2.6.9; used by C41, C52, C61
    case quoteBar
    /// The cover over a hidden spoiler
    case spoilerMask
    /// The composer's quote bar: Slack's editor draws it in its primary text colour, brighter than the sent quote's.
    case composerQuoteBar
    /// 2.6.9; used by C44
    case pollShareFill
    /// 2.6.10; used by C38, C55 Send, C60, C61 Save, C67; [D44]. C28 keeps monograms clear of it
    case primaryGreen
    /// 2.6.10; used by C67, C69 a disabled primary button's fill, Slack's disabled Next
    case primaryDisabledFill
    /// 2.6.10; used by C67, C69 a disabled primary button's title on `primaryDisabledFill`; new role
    case primaryDisabledText
    /// 2.6.10; used by 3.22 and 3.23: the sign-in and first-run pages' primary button, Slack's aubergine sign-in button
    case signInPrimary
    /// 2.6.10; used by 3.22 and 3.23: the sign-in and first-run pages' primary while it cannot be pressed, Slack's disabled button (gallery `02-desktop-onboarding/04`)
    case signInPrimaryDisabled
    /// 2.6.10; used by 3.22 and 3.23: the pages' lead and the disabled primary's title, Slack's sign-in lead (`states/002`, `states/004`)
    case signInSecondaryText
    /// 2.6.10; used by 3.22's callout, Slack's yellow note under its email field (gallery `02-desktop-onboarding/01`)
    case signInNoteFill
    /// 2.6.10; used by red titles: C38, C65 destructive menu items
    case destructive
    /// 2.6.10; used by C67 destructive button: Slack's raspberry (`states/046` light, `states/059` dark; new role, 2.6.15)
    case destructiveFill
    /// 2.6.10; used by C40, C48; 2.2 `failureLine`; C28 and C31 audit against it
    case failure
    /// 2.6.10; used by refusals of input only: 3.22's notice slot and field lines, 3.23, and the 3.30 and 3.31 lines that point to 3.22; `inputErrorsOnlyForWhatWasTyped` (new role, 2.6.15)
    case inputError
    /// 2.6.10; used by the edge of a field whose input was refused and its halo at 52 percent: 3.22's field boxes, Slack's field error (`states/030`) (new role, 2.6.15)
    case inputErrorEdge
    /// 2.6.10; used by C28 and C29 presence on avatars in cards (the header's person, message rows, the details pane's member list), 3.13 profile card and pane: Slack's green dot (owner/01's header). List rows take `listPresence`; the own avatar on the rail (3.3) and marks on the pill take `presenceOnTheme`
    case presenceOnline
    /// 2.6.10; used by C29's away ring on avatars in cards: Slack's hollow grey ring (shell/030 #5F5E5F, owner/02's header), so the shape and the hue tell it from `presenceOnline`
    case presenceAway
    /// 2.6.10; used by C56
    case warningGlyph
    /// 2.6.10; used by C37
    case bannerWarningFill
    /// A Preferences warning banner's fill, Slack's quieter amber wash in dark; the banner warning fill in light.
    case prefsBannerWarningFill
    /// 2.6.10; used by C37
    case bannerWarningGlyph
    /// 2.6.10; used by C37
    case bannerInfoFill
    /// 2.6.10; used by C37
    case bannerInfoGlyph
    /// 2.6.10; used by 3.20.2's notifications banner along the window's foot: Slack's pale cyan permission banner
    /// (`states/038`) in light, its deep blue foot banner (`dark-extra/004`) in dark
    case footBanner
    /// 2.6.10; used by the notifications banner's sentence and close glyph
    case footBannerInk
    /// 2.6.10; used by the notifications banner's link: Slack's blue in light, white underlined in dark
    case footBannerLink
    /// 2.6.10; used by C42, C43, C56; 3.25
    case mediaDim
    /// 2.6.10; used by C43, C45, C51, C62, C70; the "Unread mentions" capsule (3.4.8)
    case floatingPillOpaque
    /// 2.6.10; used by C55 composer text, C56, C62; the hover bar's symbols (C51)
    case glassLabel
    /// 2.6.10; used by C55 tools and + symbol, C56
    case glassSecondary
    /// 2.6.10; used by C55; 2.2 `composerText` placeholder
    case placeholder
    /// 2.6.10; used by C55 Send without content, C56
    case disabledGlyph
    /// 2.6.10; used by C56 fill rows, a pressed icon button, and the message box's + circle in light (`composerAddFill`)
    case glassFill
    /// 2.6.10; used by C55: the message box's 1 pt edge while its field doesn't have the keyboard focus (Slack's); opaque,
    /// so the glass's rim never shows through it and all four sides read Slack's resting edge
    case composerEdge
    /// 2.6.10; used by C55: the formatting bar's band and the fill rows' band at the top of the message box (Slack's)
    case composerBand
    /// The New message pane's rules under its title and its To row, Slack's.
    case newMessageRule
    /// A code block's box in the message box, Slack's solid fill there, near the box's own.
    case composerCodeFill
    /// The edge of a code block's box in the message box, Slack's solid border there.
    case composerCodeEdge
    /// The 1 x 20 pt rules between the formatting bar's groups: `composerEdge` in light, Slack's `--dt_color-otl-pry` at
    /// 30% on the box in dark, which Slack keeps at full strength while its glyphs dim.
    case composerRule
    /// The message box's + circle at rest: `glassFill`, and in dark Slack's #E8E8E8 at 6%, which the circle's hover plate
    /// brightens as Slack's does.
    case composerAddFill
    /// The + circle while its menu is open, as Slack's.
    case composerAddOpenFill
    /// A composer attachment's Remove disc, which cuts into the chip's corner: Slack's box colour.
    case attachmentRemoveFill
    /// The shade over a composer picture while its Remove shows, as Slack's.
    case attachmentHoverDim
    /// The ring inside a composer picture's edge, as Slack's.
    case attachmentThumbnailRing
    /// A composer file chip's outline, as Slack's.
    case attachmentChipEdge
    /// A composer file chip's outline while its Remove shows, as Slack's.
    case attachmentChipEdgeHover
    /// 2.6.10; used by C55: the message box's tool glyphs (+, Aa, Emoji, Mention, Commands) and the fill rows' glyphs
    case composerGlyph
    /// 2.6.10; used by C55: the formatting bar's glyphs while the field has the keyboard focus, in dark Slack's icon button
    /// ink
    case composerFormatGlyph
    /// An available format while the editor has no focus. In dark, Slack's #B9BABD dimmed to 30% on the #212428 box
    /// (#4F5155), as Slack dims its bar; under Increase Contrast a brighter grey that keeps 3:1.
    case composerFormatQuietGlyph
    /// 2.6.10; used by C55: Send with nothing to send, in dark Slack's #F8F8F8 at 30% on the box
    case composerGlyphIdle
    /// The icon button's glyph (Slack's `c-icon_button`, #B9BABD in dark): the message box's tools and the header,
    /// pane and dialog icon buttons.
    case iconButtonGlyph
    /// The icon button's glyph while hovered (Slack's `--dt_color-content-pry`, #F8F8F8 in dark).
    case iconButtonGlyphHover
    /// The icon button's plate while hovered (Slack's #E8E8E8 at 6% in dark).
    case iconButtonHover
    /// A conversation header button's plate while held, brighter than its hover as Slack's.
    case headerButtonPressed
    /// A modal header's close plate while hovered, Slack's Preferences close in dark; the icon button's hover in light
    case modalCloseHover
    /// A details row while hovered, the whole row lit as Slack's channel details rows; the row hover in light.
    case detailsRowHover
    /// The Members tab's Add people tile while its row is hovered, lit with the row as Slack's
    case detailsAddPeopleTileHover
    /// The Pins tab's canvas, Slack's in dark; the header tabs' field in light.
    case pinsCanvas
    /// A pinned message's card, darker than the canvas as Slack's in dark; the result card in light.
    case pinsCard
    /// The Pins tab's "Pinned messages" heading, Slack's grey in dark; meta text in light.
    case pinsHeadingText
    /// A pinned message card's edge, Slack's faint border in dark; the result card edge in light.
    case pinsCardEdge
    /// The ring round the chosen Preferences choice tile, Slack's in dark; the link colour in light.
    case choiceTileRing
    /// The chosen filter pill's fill, as Slack's Files tab; the link colour in light.
    case filterPillOnFill
    /// The chosen filter pill's words, dark on the fill as Slack's; white in light.
    case filterPillOnInk
    /// A filter pill's fill at rest, Slack's in dark; the card background in light.
    case filterPillFill
    /// A filter pill's edge at rest, Slack's faint border in dark; the control edge in light.
    case filterPillEdge
    /// A filter pill's words at rest, Slack's near white in dark; body text in light.
    case filterPillInk
    /// The Files tab's search and select edge, Slack's grey border in dark; the control edge in light.
    case filesFieldEdge
    /// The Files tab's search placeholder, Slack's grey in dark; meta text in light.
    case filesFieldPlaceholder
    /// A Slack search field's magnifier and insertion point, as Find people's.
    case findFieldInk
    /// The Files tab's section heading, Slack's grey in dark; meta text in light.
    case filesSectionText
    /// The conversation header's icon buttons' glyph: Slack's icon button glyph in dark, the header's grey in light
    /// and with increased contrast.
    case headerIconGlyph
    /// The thread card header's icon buttons' plate while hovered: Slack's thread pane header buttons
    /// (`c-icon_button--dark`) brighten to white at 18% in dark; light and increased contrast keep the icon button's.
    case threadHeaderIconHover
    /// The room after "Thread" in a thread card that fills the conversation's place: Slack's full-pane thread header.
    case threadStackedRoom
    /// A select's drop-down list, Slack's `c-select_options_list`: its fill, darker than a menu card's.
    case selectListFill
    /// The plate of a button over a hovered picture (download, More): Slack's dark wash over the picture.
    case mediaActionFill
    /// That plate's 1 pt rim.
    case mediaActionEdge
    /// That plate while hovered.
    case mediaActionHover
    /// That button's glyph: white over any picture.
    case mediaActionGlyph
    /// A select's drop-down list's highlighted row: Slack's flat band, duller than a menu card's.
    case selectListHighlight
    /// The count of the "N replies" divider under the root in its thread card: Slack's secondary ink
    /// (`p-threads_flexpane__separator_count`, #B9BABD) in dark; light and increased contrast keep the meta text.
    case threadDividerCount
    /// The divider's rule: Slack's tertiary outline (`p-threads_flexpane__separator_line`, #797C81 at 30%) in dark; light
    /// and increased contrast keep the hairline.
    case threadDividerRule
    /// The replies bar's last reply while it is hovered: Slack's secondary ink (`c-message__reply_bar_description`,
    /// #B9BABD) in dark; light and increased contrast keep the meta text.
    case repliesBarDetail
    /// The people under a Threads card's conversation name ("Just you").
    case threadsHeadPeople
    /// The replies bar's › while it is hovered: Slack's #818385 in dark; light and increased contrast keep the meta text.
    case repliesBarChevron
    /// The hovered replies bar's 1 pt edge: Slack's tertiary outline (`c-message__reply_bar`'s border, #797C81 at 30%)
    /// over the bar's own fill in dark; light and increased contrast keep the hairline.
    case repliesBarEdge
    /// The 1 pt divider down the leading edge of a card that follows another card (the thread card after the
    /// conversation): Slack's tertiary outline (`p-view_contents--secondary`'s `border-left`, #797C81 at 30%) in dark;
    /// light keeps the hairline, which it draws there instead.
    case paneDivider
    /// An icon button drawn in body text in light and with increased contrast, Slack's icon button glyph in dark: the
    /// profile card's Back and Close, the conversation header's star while it is off.
    case bodyIconGlyph
    /// An icon button drawn in secondary text in light and with increased contrast, Slack's icon button glyph in dark: a
    /// dialog's or sheet's close, a Settings list's remove.
    case quietIconGlyph
    /// A message action's glyph on the hover bar (Slack's `c-message_actions__button`, #ABABAD in dark).
    case messageActionGlyph
    /// A message action's plate while hovered (Slack's #E8E8E8 at 4% in dark).
    case messageActionHover
    /// A message action's glyph while hovered or pressed: Slack's primary content (`--dt_color-content-pry`, #D1D2D3 in
    /// dark), measured on the reference Slack (2026-12-05); used by C34's row actions.
    case messageActionGlyphHover
    /// The 1 pt ring outside Slack's floating actions bars (C34's row actions): its low foreground at 13%
    /// (`0 0 0 1px rgba(var(--sk_foreground_low), .13)`).
    case actionsBarRing
    /// 2.6.10; used by C55: the message box's placeholder (Slack's; in dark `--dt_color-content-ter`)
    case composerPlaceholder
    /// 2.6.10; used by C55 and C61: the message box's and the edit box's 1 pt edge while their text has the keyboard focus
    /// (Slack's: light `composer/020`, dark `--dt_color-otl-pry`); opaque, as `composerEdge` is, so all four sides read
    /// one colour
    case composerEdgeFocused
    /// 2.6.10; used by C55: the text typed in the message box, Slack's message text
    case composerText
    /// 2.6.10; used by C55: the 1 pt line of the message box's keyboard focus ring, Slack's own sky blue whatever the system
    /// accent
    case composerFocusRing
    /// 2.6.10; used by C55: the 4 pt halo outside the message box's keyboard focus ring (Slack's)
    case composerFocusHalo
    /// 2.6.10; used by C61: the edit box's fill, Slack's composer white and dark grey (`message-actions/033`, the owner's
    /// `02-dm-composer-dark`)
    case composerEditFill
    /// 2.6.10; used by C61: the edit box's 1 pt edge at rest, opaque so all four sides read one colour (`composer/047`);
    /// `composerEdgeFocused` while the box's text has the focus (`message-actions/033`)
    case composerEditEdge
    /// 2.6.10; used by C61: Slack's yellow across the row being edited (`message-actions/033`)
    case composerEditRow
    /// 2.6.10; used by C61: the 1 pt outline of the edit's Cancel, Slack's small outlined button (`message-actions/033`)
    case composerEditButtonEdge
    /// The inline editor's Cancel: Slack's outlined button sits darker than the box, its words in the primary ink.
    case composerEditCancelFill
    /// Cancel's words.
    case composerEditCancelInk
    /// The emoji picker's hovered or keyboard-chosen cell, Slack's first of six fills taken in turn across the grid.
    case pickerCellGreen
    /// The emoji picker's second cell fill.
    case pickerCellBlue
    /// The emoji picker's third cell fill.
    case pickerCellYellow
    /// The emoji picker's fourth cell fill.
    case pickerCellPink
    /// The emoji picker's fifth cell fill.
    case pickerCellOrange
    /// The emoji picker's sixth cell fill.
    case pickerCellLilac
    /// The emoji picker's ring around its card.
    case pickerRing
    /// The emoji picker's rule across the foot of its tab strip.
    case pickerTabRule
    /// An emoji picker tab's glyph while its section is not shown.
    case pickerTabGlyph
    /// The band behind the emoji picker's pinned section heading.
    case pickerHeadingBand
    /// The emoji picker search field's 1 pt focus ring.
    case pickerSearchFocus
    /// The halo outside the emoji picker search field's focus ring.
    case pickerSearchHalo
    /// The words typed in the emoji picker's search field.
    case pickerSearchText
    /// The emoji picker's Skin Tone title.
    case pickerSkinTone
    /// The rule across the top of the emoji picker's footer.
    case pickerFooterRule
    /// The emoji picker list's scroller track.
    case pickerScrollTrack
    /// The 1 pt edge on the leading side of the emoji picker list's scroller track.
    case pickerScrollTrackEdge
    /// The emoji picker list's scroller knob.
    case pickerScrollKnob
    /// 2.6.10; used by C50: the 1 pt edge of the emoji picker's search field while it lacks the focus (`composer/033`)
    case pickerSearchEdge
    /// The emoji picker's footer band, Slack's grey under the preview.
    case pickerFooter
    /// 2.6.10; used by C58: the autocomplete list's fill, Slack's (`message-actions/060`, `composer/005`)
    case suggestionFill
    /// 2.6.10; used by C58: the keyboard-chosen row of the autocomplete list, full-bleed, Slack's blue (in dark
    /// `--dt_color-base-inv-hgl-1`, as a menu card's highlight)
    case suggestionSelection
    /// The autocomplete list's default row before the arrow keys move: Slack's grey plate, which Return or Tab accepts.
    case suggestionDefault
    /// The Return keycap on that default row.
    case suggestionKeycap
    /// 2.6.10; used by C58: behind the typed part of a row's name, Slack's pale yellow (`--sk_secondary_highlight` at
    /// a tenth in dark)
    case suggestionMatch
    /// The typed part of a row's name: Slack's secondary highlight gold in dark
    case suggestionMatchText
    /// 2.6.10; used by C58: behind the typed part of the chosen row's name, Slack's deeper yellow on its blue
    case suggestionMatchSelected
    /// 2.6.10; used by C58: the typed part of the chosen row's name, Slack's dark blue on `suggestionMatchSelected`
    case suggestionMatchSelectedText
    /// 2.6.10; used by C55: the plain body inside the message box's glass. In dark it is Slack's composer fill
    /// (`--dt_color-ctr-sec`), opaque, so the box reads a step lighter than the pane whatever the glass picks up; none in
    /// light, where the glass over the white card is Slack's white
    case composerBody
    /// 2.6.10; used by C56: Slack's upload toast above the message box (`composer/020`)
    case uploadPill
    /// 2.6.10; used by C56: an attachment chip's tile for a PDF, Slack's red (`composer/009`); C42 file cards
    case fileTilePDF
    /// 2.6.10; used by C56: an attachment chip's tile for any other file, Slack's blue (`composer/020`); C42 file cards
    case fileTileGeneric
    /// A plain-text file's tile, Slack's blue.
    case fileTileText
    /// 2.6.10; used by C42: an audio clip's 40 pt tile, Slack's audio blue (`message-actions/026`, `rich-content/058`)
    case fileTileAudio
    /// 2.6.10; used by C65, C50, C68: Slack's own menu card, emoji picker and modal (`message-actions/015`, `026`, `036`)
    case menuCardFill
    /// 2.6.10; used by C65: the highlighted row of Slack's menu card, full width, white text on it (`message-actions/018`, `026`);
    /// in dark Slack's `--dt_color-base-inv-hgl-1`
    case menuCardHighlight
    /// Used by C65: the words and symbols of a menu card's highlighted row, Slack's `.c-menu_item__button--highlighted` ink in dark
    case menuCardHighlightText
    /// 2.6.10; used by C65: a menu card's titles and symbols, Slack's bright menu ink in dark
    case menuCardText
    /// 2.6.10; used by C65: a menu card's key hints, subtitles, trailing words and dimmed rows
    case menuCardMeta
    /// 2.6.10; used by C65: a menu card's section headings ("Filter conversations by:")
    case menuCardHeading
    /// 2.6.10; used by C65: the prompt and smile in the account menu's status field
    case menuCardPlaceholder
    /// 2.6.10; used by C65: the account menu's status field border under the pointer or keyboard
    case menuCardFieldEdgeLit
    /// Used by C65: a menu card's destructive rows (Leave, Delete message), Slack's rose in dark
    case menuCardDestructive
    /// 2.6.10; used by C65's Create menu: the Message tile, Slack's `--dt_color-plt-aubergine-5` in light and `-20` in dark
    /// (the reference Slack, 2026-12-05), and the tile's glyph while the row is lit
    case createTileMessage
    /// 2.6.10; used by C65's Create menu: the Message tile's glyph, Slack's `--dt_color-plt-aubergine-80` in light and `-90`
    /// in dark, and the tile while the row is lit
    case createTileMessageGlyph
    /// 2.6.10; used by C65's Create menu: the Group or room tile, Slack's Channel tile (`--dt_color-plt-gray-5` in light,
    /// `-20` in dark), and its glyph while the row is lit
    case createTileRoom
    /// 2.6.10; used by C65's Create menu: the Group or room tile's glyph (`--dt_color-plt-gray-80` in light, `-90` in
    /// dark), and the tile while the row is lit
    case createTileRoomGlyph
    /// 2.6.10; used by C65's Create menu: the Space tile, in Slack's third tile's jade (`--dt_color-plt-jade-5` in light,
    /// `-20` in dark), and its glyph while the row is lit
    case createTileSpace
    /// 2.6.10; used by C65's Create menu: the Space tile's glyph (`--dt_color-plt-jade-80` in light, `-90` in dark), and
    /// the tile while the row is lit
    case createTileSpaceGlyph
    /// 2.6.10; used by C65's Create menu: titles, item lines and a plain row's glyph, Slack's `--dt_color-plt-gray-80`,
    /// and the plain row's tile while it is lit
    case createMenuText
    /// 2.6.10; used by C65's Create menu: a plain row's glyph while it is lit, on its `createMenuText` tile (Slack's
    /// `--dt_color-plt-gray-5`)
    case createTilePlainLitGlyph
    /// 2.6.10; used by C65's Create menu: the wash over a lit row, Slack's `--dt_color-ctr-pry-hover`
    case createMenuWash
    /// 2.6.10; used by C50, C68: the dimmed window behind Slack's modal and the red Delete button's fill (`message-actions/036`)
    case modalScrim
    /// 2.6.10; used by C68: Slack's red Delete button in a delete confirmation (`message-actions/036`, `038`)
    case destructiveButton
    /// 2.6.10; used by C49: Slack's dark hover card over a reaction pill and the Add Reaction pill (`message-actions/062`)
    case hoverCardFill
    /// 2.6.10; used by C49: the hover card's edge, in dark only
    case hoverCardEdge
    /// 2.6.10; used by C49: the hover card's names and its tip's words
    case hoverCardText
    /// 2.6.10; used by C49: the rest of the hover card's sentence
    case hoverCardSecondaryText
    /// 2.6.10; used by C49: the white tile the hover card shows the emoji on
    case hoverCardTile
    /// Slack's hover cap behind a conversation header tab
    case headerTabHover
    /// Slack's scroll thumb
    case scrollerThumb
    /// Slack's always-shown scroll track, behind Preferences' pane
    case scrollerTrack
    /// The line down the leading side of that track
    case scrollerTrackEdge
    /// The thumb on that track
    case scrollerTrackThumb
    /// The line between that track and a message box's edge
    case scrollerTrackEnd
    /// The rules under the shortcuts panel's search field, headings and rows
    case shortcutRule
    /// The Directories Rooms tab's banner fill
    case directoryBannerFill
    /// The lines over and under that banner
    case directoryBannerEdge
    /// That banner's paragraph
    case directoryBannerText
    /// The wash over a Directories person card while hovered
    case directoryCardHoverWash
    /// Slack's tooltip subtitle (`tooltip-subtitle`): a control tip's quieter second line
    case hoverCardSubtitle
    /// Slack's tooltip key cap: the black cap each shortcut key sits on
    case hoverCardKey
    /// 2.6.10; used by C71: the media viewer's surround over the whole window, Slack's near-black (`rich-content/066`),
    /// opaque and dark in both appearances
    case viewerBackdrop
    /// 2.6.10; used by C71: the viewer's file name line, its failure line and its progress bar's fill
    case viewerText
    /// 2.6.10; used by C71: the viewer's sender and time, a failure's reason, the loading indicator and the failure symbol
    case viewerSecondaryText
    /// 2.6.10; used by C71: the track of the viewer's loading bar
    case viewerProgressTrack
    /// 2.6.10; used by 3.25 the call window's root, its stage and the margins of a shared screen: Slack's huddle window
    /// aubergine (`huddles/037`), the same in light and dark as Slack's huddle window is
    case callStage
    /// 2.6.10; used by 3.25 the call window's bands: the light end of their gradients (`huddles/013`)
    case callBandLight
    /// 2.6.10; used by 3.25 the call window's bands and the small window's stage: the dark end of the gradients
    case callBandDark
    /// 2.6.10; used by 3.25 call controls that are off, the docked bar's buttons, the ring mirror's Decline: white 20%
    case callControlOff
    /// 2.6.10; used by 3.25 Leave in the call window: Slack's Leave red
    case callLeave
    /// 2.6.10; used by 3.25 Leave on the docked call bar, which follows the main window's mode as Slack's does
    case callDockLeave
    /// 2.6.10; used by 3.25 the tiles' name pills and the status pill on the call window's stage
    case callPill
    /// 2.6.10; used by 3.25 the veil over the tile of a peer the call still rings for (`huddles/037`)
    case callInvitedDim
    /// 2.6.10; used by 3.25.4 the shade over a call control's segment while it is pressed, the filled button's pressed step
    case callControlPressed
    /// 2.6.10; used by 3.25 the ring mirror's Accept label and glyph on its white fill
    case ringAcceptInk
    /// 2.6.10; used by 3.25 call controls that are on: microphone, camera, screen share
    case callControlOn
    /// 2.6.10; used by 3.25 `mic.fill`, `video.fill`, `rectangle.on.rectangle` on the disc
    case callControlOnGlyph
    /// 2.6.10; used by 3.25 [Call tile]
    case callTileEdge
    /// 2.6.10; used by 3.25 the header's in-call button: Slack's huddle green (`huddles/038`, `huddles/032`)
    case callActive
    /// 2.6.10; used by 3.25 the call window's size glyph: Slack's dim lilac grey (`huddles/013`)
    case callSizeGlyph
    /// 2.6.10; used by 3.25 the ring mirror's card: Slack's invitation blue (`huddles/049`)
    case ringCard
    /// 2.6.10; used by 3.25 the ring mirror's Decline on the blue card: Slack's Not Now (`huddles/049`)
    case ringDecline
    /// 2.6.10; used by 3.25 the docked call bar (`huddles/038` light, `huddles/032` dark)
    case callDockBar
    /// 2.6.10; used by 3.25 the header's Join pill while a call rings for the user: Slack's mint (`huddles/039`)
    case callRingPill
    /// 2.6.10; used by 3.25 the Join pill's 1 pt edge and its divider (`huddles/039`)
    case callRingPillEdge
    /// 2.6.10; used by 3.25 the Join pill's headphones, count and chevron: Slack's dark green ink (`huddles/039`)
    case callRingPillInk
    /// 2.6.10; used by 3.25 the transcript's call row while its call is under way: Slack's live huddle mint (`huddles/038`)
    case callRowLive
    /// 2.6.10; used by 3.25 the call row's headphones tile while its call is under way (`huddles/038`)
    case callRowTile
    /// 2.6.10; used by 3.25 the call row's LIVE badge (`huddles/038`)
    case callLiveBadge
    /// 2.6.11: monogram initials, white in all four appearances so a person's tile reads the same everywhere.
    case monogramText

    /// The role's light, dark, light Increase Contrast and dark Increase Contrast values; nil where the table says
    /// "none".
    package var definition: ColourDefinition {
        switch self {
        case .cardBackground: ColourDefinition(.hex(0xFFFFFF), .hex(0x1A1D21), .hex(0xFFFFFF), .hex(0x1A1D21))
        case .cardRim: ColourDefinition(.hex(0x1E0028, alpha: 0.1), .hex(0x3E2C44), nil, nil)
        case .railAccountEdge: ColourDefinition(nil, .hex(0xE8E8E8, alpha: 0.13), nil, nil)
        case .railSpaceRing: ColourDefinition(.role(.menuCardHeading), .hex(0xB9BABD), .role(.menuCardHeading), .hex(0xB9BABD))
        case .railUpdate: ColourDefinition(.hex(0x0A7DFF), .hex(0x0A7DFF), .hex(0x005ECC), .hex(0x005ECC))
        case .railUpdateTrack: ColourDefinition(.white(0.3), .white(0.3), .white(0.65), .white(0.65))
        case .railCreateGlyph: ColourDefinition(.hex(0xE3CEEB, alpha: 0.8), .hex(0xE3CEEB, alpha: 0.8), .hex(0xFFFFFF), .hex(0xFFFFFF))
        case .containerRim: ColourDefinition(.hex(0x1E0028, alpha: 0.1), .hex(0x797C81, alpha: 0.3), nil, nil)
        case .cardHighlight: ColourDefinition(nil, .white(0.05), nil, nil)
        case .cardEdge: ColourDefinition(nil, nil, .hex(0x6E6874), .white(0.42))
        case .bodyText: ColourDefinition(.hex(0x1D1C1D), .hex(0xD1D2D3), .hex(0x000000), .hex(0xE3E4E5))
        case .nameText: ColourDefinition(.hex(0x1D1C1D), .hex(0xF8F9FA), .hex(0x000000), .hex(0xFFFFFF))
        case .metaText: ColourDefinition(.hex(0x616061), .hex(0xABABAD), .hex(0x47424C), .hex(0xC4C5C7))
        case .headerGlyph: ColourDefinition(.hex(0x454545), .hex(0xABABAD), .hex(0x2E2E2E), .hex(0xC4C5C7))
        case .headerSecondary: ColourDefinition(.hex(0x616061), .hex(0xABABAD), .hex(0x454245), .hex(0xC4C5C7))
        case .introSentenceText: ColourDefinition(.hex(0x1D1C1D), .hex(0xABABAD), .hex(0x000000), .hex(0xC4C5C7))
        case .roomIntroText: ColourDefinition(.hex(0x1D1C1D), .hex(0xF8F8F8), .hex(0x000000), .hex(0xFFFFFF))
        case .newMessageRule: ColourDefinition(.hex(0x1D1C1D, alpha: 0.13), .hex(0x393A3E), nil, nil)
        case .composerCodeFill: ColourDefinition(.hex(0x1D1C1D, alpha: 0.04), .hex(0x222529), nil, nil)
        case .composerCodeEdge: ColourDefinition(.hex(0x1D1C1D, alpha: 0.13), .hex(0x35373B), nil, nil)
        case .hairline: ColourDefinition(.hex(0x1D1C1D, alpha: 0.13), .white(0.11), .hex(0x1D1C1D, alpha: 0.3), .white(0.26))
        case .pictureEdge: ColourDefinition(.role(.hairline), .hex(0x797C81, alpha: 0.5), .role(.hairline), .role(.hairline))
        case .rowHover: ColourDefinition(.hex(0x1D1C1D, alpha: 0.03), .white(0.035), .hex(0x1D1C1D, alpha: 0.06), .white(0.06))
        case .tileFill: ColourDefinition(.hex(0x2D1437, alpha: 0.06), .white(0.08), .hex(0x2D1437, alpha: 0.09), .white(0.12))
        case .controlEdge: ColourDefinition(.hex(0x1D1A20, alpha: 0.3), .white(0.28), .hex(0x6E6874), .white(0.55))
        case .headerButtonEdge: ColourDefinition(.hex(0xE9E9E9), .hex(0x2F3234), .hex(0x6E6874), .white(0.55))
        case .onPrimary: ColourDefinition(.hex(0xFFFFFF), .hex(0xFFFFFF), .hex(0xFFFFFF), .hex(0xFFFFFF))
        case .skeleton: ColourDefinition(.hex(0x2D1437, alpha: 0.06), .hex(0xEFE1F5, alpha: 0.08), .hex(0x2D1437, alpha: 0.1), .white(0.1))
        case .notEncryptedBadge: ColourDefinition(.hex(0x2D1437, alpha: 0.07), .white(0.09), .hex(0x2D1437, alpha: 0.07), .white(0.09))
        case .notEncryptedBadgeEdge: ColourDefinition(nil, nil, .role(.hairline), .role(.hairline))
        case .resultCard: ColourDefinition(.hex(0xFFFFFF), .hex(0x2A2D31), .hex(0xFFFFFF), .hex(0x2A2D31))
        case .tabField: ColourDefinition(.hex(0xF8F8F8), .hex(0x1A1D21), .hex(0xF8F8F8), .hex(0x1A1D21))
        case .threadsField: ColourDefinition(.hex(0xF8F8F8), .hex(0x212428), .hex(0xF8F8F8), .hex(0x212428))
        case .threadsCardEdge: ColourDefinition(.role(.hairline), .hex(0x797C81, alpha: 0.3), .hex(0x6E6874), .white(0.42))
        case .detailsScrim: ColourDefinition(.role(.modalScrim), .hex(0x101214, alpha: 0.6), .role(.modalScrim), .hex(0x101214, alpha: 0.6))
        case .detailsBody: ColourDefinition(.role(.threadsField), .hex(0x212428), .role(.threadsField), .hex(0x212428))
        case .detailsEdge: ColourDefinition(.role(.hairline), .hex(0xE8E8E8, alpha: 0.13), .role(.hairline), .hex(0xE8E8E8, alpha: 0.13))
        case .detailsFootnote: ColourDefinition(.role(.metaText), .hex(0xE8E8E8, alpha: 0.7), .role(.metaText), .hex(0xE8E8E8, alpha: 0.7))
        case .pageTabText: ColourDefinition(.role(.metaText), .hex(0xB9BABD), .role(.metaText), .hex(0xB9BABD))
        case .pageTabSelected: ColourDefinition(.role(.nameText), .hex(0xF8F8F8), .role(.nameText), .hex(0xF8F8F8))
        case .pageTabBar: ColourDefinition(.role(.createTileMessageGlyph), .hex(0xE3CEEB), .role(.createTileMessageGlyph), .hex(0xE3CEEB))
        case .listCardEdge: ColourDefinition(.role(.hairline), .black(0.1), .role(.hairline), .black(0.1))
        case .listCardHover: ColourDefinition(.role(.suggestionFill), .hex(0x222529), .role(.suggestionFill), .hex(0x222529))
        case .draftCardName: ColourDefinition(.role(.nameText), .hex(0xF8F8F8), .role(.nameText), .hex(0xF8F8F8))
        case .draftCardText: ColourDefinition(.role(.metaText), .hex(0xB9BABD), .role(.metaText), .hex(0xB9BABD))
        case .draftCardTime: ColourDefinition(.role(.metaText), .hex(0x9A9B9E), .role(.metaText), .hex(0x9A9B9E))
        case .draftsSelectBar: ColourDefinition(.role(.suggestionFill), .hex(0x222529), .role(.suggestionFill), .hex(0x222529))
        case .dangerButton: ColourDefinition(.role(.destructiveFill), .hex(0xD3305D), .role(.destructiveFill), .hex(0xD3305D))
        case .dangerButtonDisabled: ColourDefinition(.role(.threadsField), .hex(0x212428), .role(.threadsField), .hex(0x212428))
        case .dangerButtonDisabledText: ColourDefinition(.role(.metaText), .hex(0xB9BABD), .role(.metaText), .hex(0xB9BABD))
        case .primaryButton: ColourDefinition(.role(.primaryGreen), .hex(0x177E56), nil, nil)
        case .dialogHint: ColourDefinition(.role(.metaText), .hex(0x9A9B9E), nil, nil)
        case .dialogButtonEdge: ColourDefinition(.role(.controlEdge), .hex(0x797C81, alpha: 0.5), nil, nil)
        case .dialogFieldEdge: ColourDefinition(.role(.controlEdge), .hex(0x797C81), nil, nil)
        case .modalRing: ColourDefinition(.role(.containerRim), .hex(0xE8E8E8, alpha: 0.13), nil, nil)
        case .checkboxFill: ColourDefinition(.role(.cardBackground), .hex(0x3B3B3B), .role(.cardBackground), .hex(0x3B3B3B))
        case .checkboxEdge: ColourDefinition(.role(.controlEdge), .hex(0x858585), .role(.controlEdge), .hex(0x858585))
        case .checkboxChecked: ColourDefinition(.role(.link), .hex(0x99C8FF), .role(.link), .hex(0x99C8FF))
        case .checkboxCheckedHover: ColourDefinition(.role(.link), .hex(0xD1E6FF), .role(.link), .hex(0xD1E6FF))
        case .draftCardEdge: ColourDefinition(.role(.hairline), .hex(0xE8E8E8, alpha: 0.13), .role(.hairline), .hex(0xE8E8E8, alpha: 0.13))
        case .cardPopoverRing: ColourDefinition(.role(.hairline), .hex(0xE8E8E8, alpha: 0.13), .role(.hairline), .role(.hairline))
        case .checkboxMark: ColourDefinition(.role(.onPrimary), .hex(0x3B3B3B), .role(.onPrimary), .hex(0x3B3B3B))
        case .listCardDetail: ColourDefinition(.role(.metaText), .role(.metaText), .role(.metaText), .role(.metaText))
        case .listCardTile: ColourDefinition(.role(.hairline), .hex(0x35373B, alpha: 0.5), .role(.hairline), .hex(0x35373B, alpha: 0.5))
        case .directoryDetail: ColourDefinition(.role(.metaText), .hex(0xB9BABD), .role(.metaText), .role(.metaText))
        case .directoryRowEdge: ColourDefinition(.role(.hairline), .hex(0xD1D2D3, alpha: 0.1), .role(.hairline), .role(.hairline))
        case .directoryCardEdge: ColourDefinition(.role(.hairline), .hex(0xE8E8E8, alpha: 0.13), .role(.hairline), .role(.hairline))
        case .directoryPhotoFill: ColourDefinition(.role(.threadsField), .hex(0x212428), .role(.threadsField), .role(.threadsField))
        case .directoryPresence: ColourDefinition(.role(.presenceOnline), .hex(0x3DAA7C), .role(.presenceOnline), .role(.presenceOnline))
        case .directoryFieldEdge: ColourDefinition(.role(.controlEdge), .hex(0x797C81, alpha: 0.3), .role(.controlEdge), .role(.controlEdge))
        case .profileRule: ColourDefinition(.role(.hairline), .hex(0x35373B), .role(.hairline), .role(.hairline))
        case .profileContactTile: ColourDefinition(.role(.threadsField), .hex(0x212428), .role(.threadsField), .role(.threadsField))
        case .profileFieldLabel: ColourDefinition(.role(.metaText), .hex(0xB9BABD), .role(.metaText), .role(.metaText))
        case .profileCardBanner: ColourDefinition(.role(.threadsField), .hex(0x212428), .role(.threadsField), .role(.threadsField))
        case .directoryPlaceholder: ColourDefinition(.role(.placeholder), .hex(0x9A9B9E), .role(.placeholder), .role(.placeholder))
        case .activityRowText: ColourDefinition(.role(.bodyText), .hex(0xB9BABD), .role(.bodyText), .hex(0xB9BABD))
        case .activityRowMeta: ColourDefinition(.role(.metaText), .hex(0x9A9B9E), .role(.metaText), .hex(0x9A9B9E))
        case .activityRowUnread: ColourDefinition(.role(.nameText), .hex(0xF8F8F8), .role(.nameText), .hex(0xF8F8F8))
        case .activityRowHover: ColourDefinition(.role(.rowHover), .hex(0xF8F8F8, alpha: 0.08), .role(.rowHover), .hex(0xF8F8F8, alpha: 0.08))
        case .searchCardFill: ColourDefinition(.role(.resultCard), .hex(0x212428), .role(.resultCard), .hex(0x212428))
        case .searchCardHover: ColourDefinition(.role(.rowHover), .hex(0xEFE1F5, alpha: 0.08), .role(.rowHover), .hex(0xEFE1F5, alpha: 0.08))
        case .searchCardEdge: ColourDefinition(.role(.hairline), .hex(0x797C81, alpha: 0.3), .role(.hairline), .hex(0x797C81, alpha: 0.3))
        case .searchFileCardEdge: ColourDefinition(.role(.hairline), .hex(0xD1D2D3, alpha: 0.1), .role(.hairline), .hex(0xD1D2D3, alpha: 0.1))
        case .searchFileCardEdgeHover: ColourDefinition(.role(.hairline), .hex(0x797C81, alpha: 0.5), .role(.hairline), .hex(0x797C81, alpha: 0.5))
        case .searchControlText: ColourDefinition(.role(.nameText), .hex(0xF8F8F8), .role(.nameText), .hex(0xF8F8F8))
        case .searchSecondaryText: ColourDefinition(.role(.metaText), .hex(0x9A9B9E), .role(.metaText), .hex(0x9A9B9E))
        case .searchQuietText: ColourDefinition(.role(.metaText), .hex(0xB9BABD), .role(.metaText), .hex(0xB9BABD))
        case .searchSuggestionSelected: ColourDefinition(.role(.prefsNavSelected), .hex(0x1264A3), .role(.prefsNavSelected), .hex(0x1264A3))
        // Dark is Slack's fill refit so AppKit's display-space blending lands on the colour Chromium's sRGB blending shows.
        case .activityPillFill: ColourDefinition(.role(.mentionOtherFill), .hex(0x004D6D, alpha: 0.4), .role(.mentionOtherFill), .hex(0x036696, alpha: 0.25))
        case .activityToggleEdge: ColourDefinition(.role(.controlEdge), .hex(0x797C81, alpha: 0.5), .role(.controlEdge), .hex(0x797C81, alpha: 0.5))
        case .activityActionRing: ColourDefinition(.role(.hairline), .hex(0xE8E8E8, alpha: 0.13), .role(.hairline), .hex(0xE8E8E8, alpha: 0.13))
        case .activityCheckboxFill: ColourDefinition(.role(.cardBackground), .hex(0x3B3B3B), .role(.cardBackground), .hex(0x3B3B3B))
        case .activityCheckboxEdge: ColourDefinition(.role(.controlEdge), .hex(0x858585), .role(.controlEdge), .hex(0x858585))
        case .activityQuickFilterFill: ColourDefinition(.role(.selectedCardTint), .hex(0x001A2D), .role(.selectedCardTint), .hex(0x001A2D))
        case .activityQuickFilterInk: ColourDefinition(.role(.link), .hex(0x2BA5CE), .role(.link), .hex(0x2BA5CE))
        case .calendarChosenFill: ColourDefinition(.hex(0xEDF5FA), .hex(0x1D9BD1, alpha: 0.2), .role(.threadsUnreadTint), .role(.threadsUnreadTint))
        case .threadsUnreadTint: ColourDefinition(.hex(0xEDF5FA), .hex(0x1D9BD1, alpha: 0.12), .hex(0xDCEBF6), .hex(0x1D9BD1, alpha: 0.18))
        case .resultCardEdge: ColourDefinition(.role(.hairline), .white(0.14), .hex(0x6E6874), .white(0.42))
        case .selectedCardTint: ColourDefinition(.accent(alpha: 0.07), .accent(alpha: 0.09), .accent(alpha: 0.12), .accent(alpha: 0.14))
        case .localNoticeFill: ColourDefinition(.hex(0x1D1A20, alpha: 0.04), .white(0.05), .hex(0x1D1A20, alpha: 0.04), .white(0.05))
        case .localNoticeEdge: ColourDefinition(nil, nil, .role(.hairline), .role(.hairline))
        case .glyphTileFill: ColourDefinition(.hex(0x2D1437, alpha: 0.06), .white(0.08), .hex(0x2D1437, alpha: 0.09), .white(0.12))
        case .glyphTileEdge: ColourDefinition(nil, nil, .role(.hairline), .role(.hairline))
        case .accent: ColourDefinition(.system(.controlAccent), .system(.controlAccent), .system(.controlAccent), .system(.controlAccent))
        case .link: ColourDefinition(.hex(0x1264A3), .hex(0x2BA5CE), .hex(0x0B4F84), .hex(0x5CC0E6))
        case .focusRing: ColourDefinition(.role(.accent), .role(.accent), .role(.accent), .role(.accent))
        case .messageFocusRing: ColourDefinition(.role(.accent), .hex(0x1D9BD1), .role(.accent), .role(.accent))
        case .tabUnderlineNotKey: ColourDefinition(.hex(0x8F8796), .hex(0x8A8B8E), .hex(0x6E6874), .hex(0xA9AAAD))
        case .favouriteStar: ColourDefinition(.hex(0x9A6A00), .hex(0xF2C94C), .hex(0x7A5400), .hex(0xFFD866))
        case .newLine: ColourDefinition(.hex(0xD3175A), .hex(0xEC5A4E), .hex(0xB01048), .hex(0xFF7A6E))
        case .prefsNavSelected: ColourDefinition(.hex(0x1264A3), .hex(0x004E76), .hex(0x0B4F84), .hex(0x0A5F8C))
        case .prefsNavSelectedText: ColourDefinition(.hex(0xFFFFFF), .hex(0xF8F8F8), .hex(0xFFFFFF), .hex(0xFFFFFF))
        case .prefsNavChosen: ColourDefinition(.role(.prefsNavSelected), .hex(0x0A77A7), .role(.prefsNavSelected), .role(.prefsNavSelected))
        case .prefsNavFocusRing: ColourDefinition(.hex(0x2E629E), .hex(0x2A9BC2), .hex(0x0B4F84), .hex(0x5CC0E6))
        case .prefsNavFocusHalo: ColourDefinition(.hex(0xC2E0EF), .hex(0x1F4655), .hex(0xC2E0EF), .hex(0x1F4655))
        case .listFindRing: ColourDefinition(.hex(0x1264A3), .hex(0x2BA5CE), .hex(0x0B4F84), .hex(0x5CC0E6))
        case .listFindHalo:
            ColourDefinition(.hex(0x1264A3, alpha: 0.3), .hex(0x2BA5CE, alpha: 0.3), .hex(0x0B4F84, alpha: 0.45), .hex(0x5CC0E6, alpha: 0.45))
        case .listButtonText: ColourDefinition(.hex(0x1D1C1D), .hex(0xF8F8F8), .hex(0x000000), .hex(0xFFFFFF))
        case .listButtonEdge: ColourDefinition(.hex(0x5E5D60, alpha: 0.45), .hex(0x797C81, alpha: 0.5), .hex(0x6E6874), .white(0.55))
        case .listButtonHover: ColourDefinition(.hex(0xF8F8F8), .hex(0x1A1D21), .hex(0xF8F8F8), .hex(0x1A1D21))
        case .listDivider: ColourDefinition(.white(0.13), .hex(0xE8E8E8, alpha: 0.13), .white(0.3), .white(0.36))
        case .securityMark: ColourDefinition(.hex(0x1264A3), .hex(0x1D9BD1), .hex(0x0B4F84), .hex(0x5CC0E6))
        case .spinnerArc: ColourDefinition(.hex(0x1D9BD1), .hex(0x1D9BD1), .hex(0x1264A3), .hex(0x5CC0E6))
        case .filterChipChosen: ColourDefinition(.hex(0x1264A3), .hex(0x499FCD), .hex(0x0B4F84), .hex(0x5CC0E6))
        case .filterChipChosenText: ColourDefinition(.hex(0xFFFFFF), .hex(0x0B0100), .hex(0xFFFFFF), .hex(0x0B0100))
        case .prefsNavHover: ColourDefinition(.hex(0xF4F4F4), .hex(0x2B2E31), .hex(0xEBEBEB), .hex(0x33373B))
        case .suggestionPressed, .rowPressed: ColourDefinition(.black(0.10), .white(0.10), .black(0.16), .white(0.16))
        case .prefsNavGlyph: ColourDefinition(.hex(0x575757), .hex(0xB9BABD), .hex(0x404040), .hex(0xCCCFD3))
        case .prefsNavText: ColourDefinition(.hex(0x0F0F0F), .hex(0xF8F8F8), .hex(0x000000), .hex(0xFFFFFF))
        case .prefsChoiceFill: ColourDefinition(.hex(0x0076FF), .hex(0xA0C2F6), .hex(0x005FCC), .hex(0xB5D1FA))
        case .prefsChoiceEdge: ColourDefinition(.hex(0x767676), .hex(0x848589), .hex(0x4F4F4F), .hex(0xA9AAAE))
        case .prefsChoiceWell: ColourDefinition(.hex(0xFFFFFF), .hex(0x3B3B3D), .hex(0xFFFFFF), .hex(0x3B3B3D))
        case .prefsChoiceMark: ColourDefinition(.hex(0xFFFFFF), .hex(0x0F1626), .hex(0xFFFFFF), .hex(0x000000))
        case .prefsDescriptionText: ColourDefinition(.hex(0x393839), .hex(0xB9BABD), .hex(0x1D1A20), .hex(0xE3E4E5))
        case .prefsEmptyFill: ColourDefinition(.hex(0xEAEAEA), .hex(0x2C2F33), .hex(0xE0E0E0), .hex(0x34373B))
        case .checkboxOn: ColourDefinition(.hex(0x0076FF), .hex(0xA0C2F6), .hex(0x005FCC), .hex(0xB5D1FA))
        case .threadRootTint: ColourDefinition(.hex(0xF2C744, alpha: 0.2), .hex(0x2F1E00), .hex(0xF2C744, alpha: 0.3), .hex(0xF2C744, alpha: 0.12))
        case .threadRootBar: ColourDefinition(.hex(0x1264A3, alpha: 0.55), .white(0), .hex(0x1264A3), .hex(0x1D9BD1))
        case .pinnedTint: ColourDefinition(.hex(0xFCFAEF), .hex(0xF2C744, alpha: 0.1), .hex(0xFAF3DA), .hex(0xE28F20, alpha: 0.12))
        case .pinnedGlyph: ColourDefinition(.hex(0x946510), .hex(0xE8912D), .hex(0x7A5300), .hex(0xF0B04C))
        case .pinnedLabel: ColourDefinition(.role(.metaText), .hex(0xE8E8E8, alpha: 0.7), .role(.metaText), .hex(0xE8E8E8, alpha: 0.7))
        // A mention of you is Slack's yellow highlight with dark ink, the same in the transcript and in Mentions (A149: in
        // light it was blue on a fill so pale it read as a mention of anyone else).
        case .mentionSelfFill: ColourDefinition(.hex(0xFBE7A6), .hex(0xA07300, alpha: 0.18), .hex(0xF5D46B), .hex(0xF2B634, alpha: 0.28))
        case .textSelection: ColourDefinition(.system(.selectedTextBackground), .hex(0x3E5473), .system(.selectedTextBackground), .hex(0x3E5473))
        case .mentionSelfText: ColourDefinition(.hex(0x5A4300), .hex(0xDEA700), .hex(0x3D2D00), .hex(0xFFE6A6))
        case .mentionOtherFill: ColourDefinition(.hex(0xE8F5FA), .hex(0x14303E), .hex(0xD2E5F6), .hex(0x1D9BD1, alpha: 0.2))
        case .mentionOtherText: ColourDefinition(.hex(0x0F5C99), .hex(0x39AACA), .hex(0x0A4778), .hex(0x9AD6F2))
        case .searchMatchFill: ColourDefinition(.hex(0xFBE3A0), .hex(0xA07300, alpha: 0.18), .hex(0xF5D46B), .hex(0xA07300, alpha: 0.18))
        case .searchMatchText: ColourDefinition(.hex(0x3B2A00), .hex(0xDEA700), .hex(0x3B2A00), .hex(0xDEA700))
        case .searchTokenFill: ColourDefinition(.hex(0xEBF7FC), .hex(0x0B364B), .hex(0xEBF7FC), .hex(0x082C3E))
        case .searchTokenText: ColourDefinition(.hex(0x2E639E), .hex(0x59A8C5), .hex(0x1F4E80), .hex(0x8CCDEB))
        case .reactionFill: ColourDefinition(.hex(0x1D1C1D, alpha: 0.05), .hex(0xF8F8F8, alpha: 0.06), .hex(0x1D1C1D, alpha: 0.05), .white(0.07))
        case .reactionEdge: ColourDefinition(nil, nil, .hex(0x8E8794), .white(0.42))
        case .reactionCountOther: ColourDefinition(.hex(0x4E4753), .hex(0xF8F8F8), .hex(0x3A343F), .hex(0xE3E4E5))
        case .ownReactionFill: ColourDefinition(.hex(0xE3F0FB), .hex(0x0A77A7), .hex(0xE3F0FB), .hex(0x0B5C83))
        case .ownReactionEdge: ColourDefinition(.hex(0x1D6FB3), .hex(0x0A77A7), .hex(0x0B4F84), .hex(0x5CC0E6))
        case .reactionCountOwn: ColourDefinition(.hex(0x135C98), .hex(0xF8F8F8), .hex(0x0B4F84), .hex(0xFFFFFF))
        case .reactionHoverEdge: ColourDefinition(.hex(0x1D1C1D, alpha: 0.3), .hex(0x797C81), .hex(0x3A343F), .white(0.7))
        case .addReactionGlyph: ColourDefinition(.role(.bodyText), .hex(0x9A9B9E), .role(.bodyText), .role(.bodyText))
        case .addReactionFaceHover: ColourDefinition(.role(.warningGlyph), .hex(0x000000, alpha: 0), .role(.warningGlyph), .hex(0x000000, alpha: 0))
        case .fileCaret: ColourDefinition(.role(.metaText), .hex(0xB9BABD), .role(.metaText), .role(.metaText))
        case .editedMarkText: ColourDefinition(.role(.metaText), .hex(0x818385), .role(.metaText), .role(.metaText))
        case .tombstoneTile: ColourDefinition(.role(.tileFill), .hex(0xE8E8E8, alpha: 0.13), .role(.tileFill), .role(.tileFill))
        case .tombstoneGlyph: ColourDefinition(.role(.metaText), .hex(0x8F9092), .role(.metaText), .role(.metaText))
        case .datePillText: ColourDefinition(.role(.bodyText), .hex(0xF8F8F8), .role(.bodyText), .role(.bodyText))
        case .datePillShadow: ColourDefinition(.hex(0x1E0028, alpha: 0.10), .black(0.047), .hex(0x1E0028, alpha: 0.10), .black(0.047))
        case .messageRowHover: ColourDefinition(.role(.rowHover), .hex(0xF8F8F8, alpha: 0.03), .role(.rowHover), .role(.rowHover))
        case .codeBlockFill: ColourDefinition(.hex(0x1D1C1D, alpha: 0.04), .hex(0xE8E8E8, alpha: 0.04), .hex(0x1D1C1D, alpha: 0.04), .white(0.04))
        case .codeBlockEdge: ColourDefinition(.hex(0x1D1C1D, alpha: 0.13), .hex(0xE8E8E8, alpha: 0.13), .hex(0x8E8794), .white(0.42))
        case .codeText: ColourDefinition(.hex(0x2A2330), .hex(0xD1D2D3), .hex(0x1D1A20), .hex(0xF0F1F2))
        case .syntaxKeyword: ColourDefinition(.hex(0x9B2393), .hex(0xFD8F3F), .hex(0x7A1C74), .hex(0xFFAE70))
        case .syntaxType: ColourDefinition(.hex(0x3900A0), .hex(0xDABAFF), .hex(0x3900A0), .hex(0xE5CCFF))
        case .syntaxNumber: ColourDefinition(.hex(0x1C00CF), .hex(0xD9C97C), .hex(0x1C00CF), .hex(0xE6D894))
        case .syntaxComment: ColourDefinition(.hex(0x5D6C79), .hex(0x8C98A4), .hex(0x46525C), .hex(0xAAB4BE))
        case .inlineCodeFill: ColourDefinition(.hex(0x1D1C1D, alpha: 0.04), .hex(0xE8E8E8, alpha: 0.04), .hex(0x1D1C1D, alpha: 0.04), .white(0.04))
        case .inlineCodeEdge: ColourDefinition(.hex(0x1D1C1D, alpha: 0.13), .hex(0xE8E8E8, alpha: 0.13), .hex(0x8E8794), .white(0.42))
        case .inlineCodeText: ColourDefinition(.hex(0xC01343), .hex(0xE8912D), .hex(0x8E0E3B), .hex(0xFFB878))
        case .quoteBar: ColourDefinition(.hex(0xD9D3DC), .hex(0xB9BABD), .hex(0x8E8794), .white(0.5))
        case .spoilerMask: ColourDefinition(.hex(0xD9D3DC), .white(0.22), .hex(0x8E8794), .white(0.5))
        case .composerQuoteBar: ColourDefinition(.hex(0xDDDDDD), .hex(0xD1D2D3), .hex(0x8E8794), .hex(0xE8E8E8))
        case .pollShareFill: ColourDefinition(.hex(0x1264A3, alpha: 0.12), .hex(0x1D9BD1, alpha: 0.18), .hex(0x1264A3, alpha: 0.16), .hex(0x1D9BD1, alpha: 0.22))
        case .primaryGreen: ColourDefinition(.hex(0x007A5A), .hex(0x007A5A), .hex(0x006249), .hex(0x006249))
        case .primaryDisabledFill: ColourDefinition(.hex(0xD1DFE8), .hex(0x212428), .hex(0xC2D3E0), .hex(0x24485A))
        case .primaryDisabledText: ColourDefinition(.hex(0x4F4D4B), .hex(0xB9BABD), .hex(0x2E2C2B), .hex(0xE3E4E5))
        case .signInPrimary: ColourDefinition(.hex(0x4A154B), .hex(0x611F69), .hex(0x3F0E40), .hex(0x4A154B))
        case .signInPrimaryDisabled: ColourDefinition(.hex(0xDDDDDD), .white(0.16), .hex(0xC8C8C8), .white(0.2))
        case .signInSecondaryText: ColourDefinition(.hex(0x454245), .hex(0xD1D2D3), .hex(0x2C2A2C), .hex(0xE3E4E5))
        case .signInNoteFill: ColourDefinition(.hex(0xFAEBBE), .hex(0xF2B634, alpha: 0.12), .hex(0xF7E1A1), .hex(0xF2B634, alpha: 0.16))
        case .destructive: ColourDefinition(.hex(0xBE1E2B), .hex(0xFF6961), .hex(0xA3121F), .hex(0xFF8A80))
        case .destructiveFill: ColourDefinition(.hex(0xCE365C), .hex(0xD3305D), .hex(0x9E1240), .hex(0xA8134A))
        case .failure: ColourDefinition(.hex(0xBE1E2B), .hex(0xFF6961), .hex(0xA3121F), .hex(0xFF8A80))
        case .inputError: ColourDefinition(.hex(0xB02B46), .hex(0xF07A93), .hex(0x8E1F38), .hex(0xFF9EB3))
        case .inputErrorEdge: ColourDefinition(.hex(0xCE365C), .hex(0xE0607E), .hex(0xA8203F), .hex(0xF07A96))
        case .presenceOnline: ColourDefinition(.hex(0x189E6C), .hex(0x3DBB83), .hex(0x075A36), .hex(0x5FD39F))
        case .presenceAway: ColourDefinition(.hex(0x5F5E5F), .hex(0xABABAD), .hex(0x454245), .hex(0xC4C5C7))
        case .warningGlyph: ColourDefinition(.hex(0x8A6200), .hex(0xF2C15A), .hex(0x6B4C00), .hex(0xFFD27A))
        case .bannerWarningFill: ColourDefinition(.hex(0xFDF3D6), .hex(0xF2B634, alpha: 0.14), .hex(0xFBEBC0), .hex(0xF2B634, alpha: 0.18))
        case .prefsBannerWarningFill: ColourDefinition(.role(.bannerWarningFill), .hex(0xF2B634, alpha: 0.1), .role(.bannerWarningFill), .hex(0xF2B634, alpha: 0.18))
        case .bannerWarningGlyph: ColourDefinition(.hex(0x8A6200), .hex(0xF2C15A), .hex(0x6B4C00), .hex(0xFFD27A))
        case .bannerInfoFill: ColourDefinition(.hex(0xE8F2FC), .hex(0x1D9BD1, alpha: 0.14), .hex(0xDCEBFA), .hex(0x1D9BD1, alpha: 0.18))
        case .bannerInfoGlyph: ColourDefinition(.hex(0x0F5C99), .hex(0x4CB4DE), .hex(0x0A4778), .hex(0x9AD6F2))
        case .footBanner: ColourDefinition(.hex(0xE4F8FF), .hex(0x014D77), .hex(0xD2F1FF), .hex(0x003D60))
        case .footBannerInk: ColourDefinition(.hex(0x1D1C1D), .hex(0xFFFFFF), .hex(0x000000), .hex(0xFFFFFF))
        case .footBannerLink: ColourDefinition(.hex(0x1264A3), .hex(0xFFFFFF), .hex(0x0B4F84), .hex(0xFFFFFF))
        case .mediaDim: ColourDefinition(.black(0.35), .black(0.35), .black(0.5), .black(0.5))
        case .floatingPillOpaque: ColourDefinition(.hex(0xF4F2F6), .hex(0x2A2D31), .hex(0xF4F2F6), .hex(0x2A2D31))
        case .glassLabel: ColourDefinition(.system(.label), .system(.label), .system(.label), .system(.label))
        case .glassSecondary: ColourDefinition(.system(.secondaryLabel), .system(.secondaryLabel), .system(.secondaryLabel), .system(.secondaryLabel))
        case .placeholder: ColourDefinition(.system(.secondaryLabel), .system(.secondaryLabel), .system(.secondaryLabel), .system(.secondaryLabel))
        case .disabledGlyph: ColourDefinition(.system(.tertiaryLabel), .system(.tertiaryLabel), .system(.tertiaryLabel), .system(.tertiaryLabel))
        case .glassFill: ColourDefinition(.system(.quaternarySystemFill), .system(.quaternarySystemFill), .system(.tertiarySystemFill), .system(.tertiarySystemFill))
        case .composerEdge: ColourDefinition(.hex(0xE2E2E2), .hex(0x565759), .hex(0x1D1C1D, alpha: 0.4), .hex(0xE8E8E8, alpha: 0.45))
        case .composerBand: ColourDefinition(.hex(0x1D1C1D, alpha: 0.03), .white(0), .hex(0x1D1C1D, alpha: 0.06), .white(0))
        case .composerRule: ColourDefinition(.role(.composerEdge), .hex(0x3C3F43), .role(.composerEdge), .role(.composerEdge))
        case .composerAddFill: ColourDefinition(.role(.glassFill), .hex(0xE8E8E8, alpha: 0.06), .role(.glassFill), .role(.glassFill))
        case .composerAddOpenFill: ColourDefinition(.role(.glassFill), .hex(0xE8E8E8, alpha: 0.25), .role(.glassFill), .role(.glassFill))
        case .attachmentRemoveFill: ColourDefinition(.role(.threadsField), .hex(0x212428), .role(.threadsField), .role(.threadsField))
        case .attachmentHoverDim: ColourDefinition(.role(.mediaDim), .black(0.3), .role(.mediaDim), .role(.mediaDim))
        case .attachmentThumbnailRing: ColourDefinition(.role(.hairline), .hex(0x7C7C7C, alpha: 0.29), .role(.hairline), .role(.hairline))
        case .attachmentChipEdge: ColourDefinition(.role(.hairline), .hex(0x797C81, alpha: 0.3), .role(.hairline), .role(.hairline))
        case .attachmentChipEdgeHover: ColourDefinition(.role(.hairline), .hex(0x797C81, alpha: 0.5), .role(.hairline), .role(.hairline))
        case .composerGlyph: ColourDefinition(.hex(0x454447), .hex(0xABABAD), .hex(0x2C2B2D), .hex(0xD1D2D3))
        case .composerFormatGlyph: ColourDefinition(.hex(0x5E5E5E), .hex(0xB9BABD), .hex(0x3F3F3F), .hex(0xC4C5C7))
        case .composerFormatQuietGlyph: ColourDefinition(.hex(0x858487), .hex(0x45474A), .hex(0x68676A), .hex(0xA6A7AA))
        case .composerGlyphIdle: ColourDefinition(.hex(0xC3C2C3), .hex(0x45474A), .hex(0x8A898B), .hex(0x8A8B8E))
        case .iconButtonGlyph: ColourDefinition(.hex(0x454447), .hex(0xB9BABD), .hex(0x2C2B2D), .hex(0xD1D2D3))
        case .iconButtonGlyphHover: ColourDefinition(.role(.iconButtonGlyph), .hex(0xF8F8F8), .role(.iconButtonGlyph), .hex(0xF8F8F8))
        case .iconButtonHover: ColourDefinition(.hex(0x1D1C1D, alpha: 0.03), .hex(0xE8E8E8, alpha: 0.06), .hex(0x1D1C1D, alpha: 0.06), .white(0.06))
        case .headerButtonPressed: ColourDefinition(.hex(0x1D1C1D, alpha: 0.13), .hex(0xE8E8E8, alpha: 0.22), .hex(0x1D1C1D, alpha: 0.18), .white(0.26))
        case .modalCloseHover: ColourDefinition(.role(.iconButtonHover), .hex(0x333438), .role(.iconButtonHover), .hex(0x333438))
        case .pinsCanvas: ColourDefinition(.role(.tabField), .hex(0x212428), .role(.tabField), .hex(0x212428))
        case .pinsHeadingText: ColourDefinition(.role(.metaText), .hex(0xB9BABD), .role(.metaText), .hex(0xB9BABD))
        case .pinsCard: ColourDefinition(.role(.resultCard), .hex(0x1A1D21), .role(.resultCard), .hex(0x1A1D21))
        case .pinsCardEdge: ColourDefinition(.role(.resultCardEdge), .hex(0xD1D2D3, alpha: 0.1), .role(.resultCardEdge), .role(.resultCardEdge))
        case .detailsRowHover: ColourDefinition(.role(.rowHover), .hex(0xF8F8F8, alpha: 0.06), .role(.rowHover), .hex(0xF8F8F8, alpha: 0.06))
        case .detailsAddPeopleTileHover: ColourDefinition(.role(.mentionOtherFill), .hex(0x1E3948), .role(.mentionOtherFill), .role(.mentionOtherFill))
        case .choiceTileRing: ColourDefinition(.role(.link), .hex(0x0A77A7), .role(.link), .role(.link))
        case .filterPillOnFill: ColourDefinition(.role(.link), .hex(0x2BA5CE), .role(.link), .role(.link))
        case .filterPillOnInk: ColourDefinition(.hex(0xFFFFFF), .hex(0x1A1D21), .hex(0xFFFFFF), .hex(0x000000))
        case .filterPillFill: ColourDefinition(.role(.cardBackground), .hex(0x212428), .role(.cardBackground), .hex(0x212428))
        case .filterPillEdge: ColourDefinition(.role(.controlEdge), .hex(0xD1D2D3, alpha: 0.3), .role(.controlEdge), .hex(0xD1D2D3, alpha: 0.6))
        case .filterPillInk: ColourDefinition(.role(.bodyText), .hex(0xF8F8F8), .role(.bodyText), .hex(0xF8F8F8))
        case .filesFieldEdge: ColourDefinition(.role(.controlEdge), .hex(0x797C81, alpha: 0.3), .role(.controlEdge), .hex(0x797C81, alpha: 0.6))
        case .filesFieldPlaceholder: ColourDefinition(.role(.metaText), .hex(0x9A9B9E), .role(.metaText), .hex(0xB9BABD))
        case .findFieldInk: ColourDefinition(.hex(0x1D1C1D), .hex(0xF9F9FB), .hex(0x000000), .hex(0xFFFFFF))
        case .scrollerTrack: ColourDefinition(.hex(0xFAFAFA), .hex(0x2C2C2C), .hex(0xFFFFFF), .hex(0x000000))
        case .scrollerTrackEdge: ColourDefinition(.hex(0xE8E8E8), .hex(0x3D3D3D), .hex(0x8A8A8A), .hex(0x8A8A8A))
        case .scrollerTrackThumb: ColourDefinition(.hex(0xC1C1C1), .hex(0x6B6B6B), .hex(0x5E5E5E), .hex(0xBDBDBD))
        case .scrollerTrackEnd: ColourDefinition(.hex(0xDADADA), .hex(0x515151), .hex(0x8A8A8A), .hex(0x8A8A8A))
        case .shortcutRule: ColourDefinition(.role(.hairline), .hex(0x35373B), .role(.hairline), .role(.hairline))
        case .directoryBannerFill: ColourDefinition(.role(.selectedCardTint), .hex(0x001A2D), .role(.selectedCardTint), .hex(0x001A2D))
        case .directoryBannerEdge: ColourDefinition(.role(.hairline), .hex(0x253846), .role(.hairline), .hex(0x253846))
        case .directoryBannerText: ColourDefinition(.role(.metaText), .hex(0xA3ABB0), .role(.metaText), .hex(0xC4C5C7))
        case .directoryCardHoverWash: ColourDefinition(.hex(0x1D1C1D, alpha: 0.03), .hex(0xF8F8F8, alpha: 0.06), .hex(0x1D1C1D, alpha: 0.06), .hex(0xF8F8F8, alpha: 0.06))
        case .filesSectionText: ColourDefinition(.role(.metaText), .hex(0xB9BABD), .role(.metaText), .hex(0xD1D2D3))
        case .headerIconGlyph: ColourDefinition(.role(.headerGlyph), .role(.iconButtonGlyph), .role(.headerGlyph), .role(.headerGlyph))
        case .threadHeaderIconHover: ColourDefinition(.role(.iconButtonHover), .white(0.18), .role(.iconButtonHover), .role(.iconButtonHover))
        case .selectListFill: ColourDefinition(.role(.menuCardFill), .hex(0x1C1D21), .role(.menuCardFill), .role(.menuCardFill))
        case .mediaActionFill: ColourDefinition(.hex(0x101214, alpha: 0.6), .hex(0x101214, alpha: 0.6), .hex(0x101214, alpha: 0.85), .hex(0x101214, alpha: 0.85))
        case .mediaActionEdge: ColourDefinition(.hex(0x797C81, alpha: 0.3), .hex(0x797C81, alpha: 0.3), .white(0.42), .white(0.42))
        case .mediaActionHover: ColourDefinition(.white(0.12), .white(0.12), .white(0.2), .white(0.2))
        case .mediaActionGlyph: ColourDefinition(.white(1), .white(1), .white(1), .white(1))
        case .selectListHighlight: ColourDefinition(.role(.menuCardHighlight), .hex(0x3574A0), .role(.menuCardHighlight), .role(.menuCardHighlight))
        case .threadStackedRoom: ColourDefinition(.role(.headerSecondary), .hex(0xBFC0C4), .role(.headerSecondary), .role(.headerSecondary))
        case .threadDividerCount: ColourDefinition(.role(.metaText), .hex(0xB9BABD), .role(.metaText), .role(.metaText))
        case .threadDividerRule: ColourDefinition(.role(.hairline), .hex(0x797C81, alpha: 0.3), .role(.hairline), .role(.hairline))
        case .repliesBarDetail: ColourDefinition(.role(.metaText), .hex(0xB9BABD), .role(.metaText), .role(.metaText))
        case .threadsHeadPeople: ColourDefinition(.role(.metaText), .hex(0xB9BABD), .role(.metaText), .role(.metaText))
        case .repliesBarChevron: ColourDefinition(.role(.metaText), .hex(0x818385), .role(.metaText), .role(.metaText))
        case .repliesBarEdge: ColourDefinition(.role(.hairline), .hex(0x797C81, alpha: 0.3), .role(.hairline), .role(.hairline))
        case .paneDivider: ColourDefinition(.role(.hairline), .hex(0x797C81, alpha: 0.3), .role(.hairline), .role(.hairline))
        case .bodyIconGlyph: ColourDefinition(.role(.bodyText), .role(.iconButtonGlyph), .role(.bodyText), .role(.bodyText))
        case .quietIconGlyph: ColourDefinition(.role(.metaText), .role(.iconButtonGlyph), .role(.metaText), .role(.metaText))
        case .messageActionGlyph: ColourDefinition(.system(.label), .hex(0xABABAD), .system(.label), .system(.label))
        case .messageActionHover: ColourDefinition(.hex(0x1D1C1D, alpha: 0.03), .hex(0xE8E8E8, alpha: 0.04), .hex(0x1D1C1D, alpha: 0.06), .white(0.06))
        case .messageActionGlyphHover: ColourDefinition(.system(.label), .hex(0xD1D2D3), .system(.label), .system(.label))
        case .actionsBarRing: ColourDefinition(.hex(0x1D1C1D, alpha: 0.13), .hex(0xE8E8E8, alpha: 0.13), .hex(0x1D1C1D, alpha: 0.3), .white(0.26))
        case .composerPlaceholder: ColourDefinition(.hex(0x616061), .hex(0x9A9B9E), .hex(0x454447), .hex(0xABABAD))
        case .composerEdgeFocused: ColourDefinition(.hex(0xB6B6B7), .hex(0x797C81), .hex(0x1D1C1D, alpha: 0.6), .hex(0xE8E8E8, alpha: 0.6))
        case .composerText: ColourDefinition(.hex(0x1D1C1D), .hex(0xD1D2D3), .hex(0x000000), .hex(0xE3E4E5))
        case .composerFocusRing: ColourDefinition(.hex(0x46CFE7), .hex(0x46CFE7), .hex(0x1D9BD1), .hex(0x6FDDF0))
        case .composerFocusHalo:
            ColourDefinition(.hex(0x46CFE7, alpha: 0.33), .hex(0x46CFE7, alpha: 0.33), .hex(0x1D9BD1, alpha: 0.45), .hex(0x6FDDF0, alpha: 0.45))
        case .composerEditFill: ColourDefinition(.hex(0xFFFFFF), .hex(0x222529), .hex(0xFFFFFF), .hex(0x222529))
        case .composerEditEdge: ColourDefinition(.hex(0xDDDDDD), .hex(0x4A4C50), .hex(0xA5A4A5), .hex(0x7B7D7F))
        case .composerEditRow: ColourDefinition(.hex(0xF2C744, alpha: 0.2), .hex(0xF2C744, alpha: 0.2), .hex(0xF2C744, alpha: 0.3), .hex(0xF2C744, alpha: 0.3))
        case .composerEditButtonEdge: ColourDefinition(.hex(0x1D1C1D, alpha: 0.24), .hex(0x797C81, alpha: 0.5), .hex(0x1D1C1D, alpha: 0.5), .hex(0xE8E8E8, alpha: 0.55))
        case .composerEditCancelFill: ColourDefinition(.hex(0xFFFFFF), .hex(0x1C1D21), .hex(0xFFFFFF), .hex(0x1C1D21))
        case .composerEditCancelInk: ColourDefinition(.hex(0x1D1C1D), .hex(0xF8F8F8), .hex(0x000000), .hex(0xFFFFFF))
        case .pickerCellGreen: ColourDefinition(.hex(0x9BDF58, alpha: 0.7), .hex(0x9BDF58, alpha: 0.7), .hex(0x9BDF58, alpha: 0.7), .hex(0x9BDF58, alpha: 0.7))
        case .pickerCellBlue: ColourDefinition(.hex(0x95D3FE, alpha: 0.7), .hex(0x95D3FE, alpha: 0.7), .hex(0x95D3FE, alpha: 0.7), .hex(0x95D3FE, alpha: 0.7))
        case .pickerCellYellow: ColourDefinition(.hex(0xF7E922, alpha: 0.7), .hex(0xF7E922, alpha: 0.7), .hex(0xF7E922, alpha: 0.7), .hex(0xF7E922, alpha: 0.7))
        case .pickerCellPink: ColourDefinition(.hex(0xEEA6FC, alpha: 0.7), .hex(0xEEA6FC, alpha: 0.7), .hex(0xEEA6FC, alpha: 0.7), .hex(0xEEA6FC, alpha: 0.7))
        case .pickerCellOrange: ColourDefinition(.hex(0xFFD58F, alpha: 0.7), .hex(0xFFD58F, alpha: 0.7), .hex(0xFFD58F, alpha: 0.7), .hex(0xFFD58F, alpha: 0.7))
        case .pickerCellLilac: ColourDefinition(.hex(0xD3D1FF, alpha: 0.7), .hex(0xD3D1FF, alpha: 0.7), .hex(0xD3D1FF, alpha: 0.7), .hex(0xD3D1FF, alpha: 0.7))
        case .pickerRing: ColourDefinition(.role(.hairline), .hex(0xE8E8E8, alpha: 0.13), .role(.hairline), .role(.hairline))
        case .pickerTabRule: ColourDefinition(.role(.hairline), .hex(0x797C81, alpha: 0.3), .role(.hairline), .role(.hairline))
        case .pickerTabGlyph: ColourDefinition(.role(.iconButtonGlyph), .hex(0x818385), .role(.iconButtonGlyph), .role(.iconButtonGlyph))
        case .pickerHeadingBand: ColourDefinition(.hex(0xFFFFFF, alpha: 0.95), .hex(0x1A1D21, alpha: 0.95), .hex(0xFFFFFF, alpha: 0.95), .hex(0x1A1D21, alpha: 0.95))
        case .pickerSearchFocus: ColourDefinition(.role(.composerFocusRing), .hex(0x2BA5CE), .role(.composerFocusRing), .role(.composerFocusRing))
        case .pickerSearchHalo: ColourDefinition(.role(.composerFocusHalo), .hex(0x2BA5CE, alpha: 0.3), .role(.composerFocusHalo), .role(.composerFocusHalo))
        case .pickerSearchText: ColourDefinition(.role(.composerText), .hex(0xF8F8F8), .role(.composerText), .role(.composerText))
        case .pickerSkinTone: ColourDefinition(.role(.metaText), .hex(0xB9BABD), .role(.metaText), .role(.metaText))
        case .pickerFooterRule: ColourDefinition(.role(.hairline), .hex(0x000000, alpha: 0.15), .role(.hairline), .role(.hairline))
        case .pickerScrollTrack: ColourDefinition(.role(.threadsField), .hex(0x2D2D2D), .role(.threadsField), .role(.threadsField))
        case .pickerScrollTrackEdge: ColourDefinition(.role(.hairline), .hex(0x3D3D3D), .role(.hairline), .role(.hairline))
        case .pickerScrollKnob: ColourDefinition(.role(.controlEdge), .hex(0x6B6B6B), .role(.controlEdge), .role(.controlEdge))
        case .pickerSearchEdge: ColourDefinition(.hex(0x7C7A7F), .hex(0x75777A), .hex(0x5E5D60), .hex(0x9A9C9E))
        case .pickerFooter: ColourDefinition(.hex(0xF8F8F8), .hex(0x212428), .hex(0xF8F8F8), .hex(0x212428))
        case .suggestionFill: ColourDefinition(.hex(0xF8F8F8), .hex(0x222529), .hex(0xF8F8F8), .hex(0x222529))
        case .suggestionSelection: ColourDefinition(.hex(0x1264A3), .hex(0x0A77A7), .hex(0x0B4F84), .hex(0x0B4F84))
        case .suggestionDefault: ColourDefinition(.hex(0x1D1C1D, alpha: 0.06), .hex(0xF8F8F8, alpha: 0.06), .hex(0x1D1C1D, alpha: 0.12), .hex(0xF8F8F8, alpha: 0.12))
        case .suggestionKeycap: ColourDefinition(.hex(0xF8F8F8), .hex(0x212428), .hex(0xE8E8E8), .hex(0x2C2D30))
        case .suggestionMatch: ColourDefinition(.hex(0xF4E5BA), .hex(0xA07300, alpha: 0.18), .hex(0xF0D98F), .hex(0xF2C744, alpha: 0.2))
        case .suggestionMatchText: ColourDefinition(.hex(0x1D1C1D), .hex(0xDEA700), .hex(0x000000), .hex(0xF2C744))
        case .suggestionMatchSelected: ColourDefinition(.hex(0xECC75D), .hex(0xECC75D), .hex(0xECC75D), .hex(0xECC75D))
        case .suggestionMatchSelectedText: ColourDefinition(.hex(0x1E4D87), .hex(0x1E4D87), .hex(0x0B3A70), .hex(0x0B3A70))
        case .composerBody: ColourDefinition(.white(0), .hex(0x1D2024), .white(0), .hex(0x1A1D21, alpha: 0.6))
        case .uploadPill: ColourDefinition(.hex(0x2E639E), .hex(0x2E639E), .hex(0x1E4D80), .hex(0x1E4D80))
        case .fileTilePDF: ColourDefinition(.hex(0xE01E5A), .hex(0xE01E5A), .hex(0xB8134A), .hex(0xB8134A))
        case .fileTileGeneric: ColourDefinition(.hex(0x4A99CC), .hex(0x4A99CC), .hex(0x2B76A8), .hex(0x2B76A8))
        case .fileTileText: ColourDefinition(.role(.fileTileGeneric), .hex(0x1D9BD1), .role(.fileTileGeneric), .role(.fileTileGeneric))
        case .fileTileAudio: ColourDefinition(.hex(0x1264A3), .hex(0x1D9BD1), .hex(0x0B4F84), .hex(0x0B4F84))
        case .menuCardFill: ColourDefinition(.hex(0xFFFFFF), .hex(0x212327), .hex(0xFFFFFF), .hex(0x212327))
        case .menuCardHighlight: ColourDefinition(.hex(0x1264A3), .hex(0x0A77A7), .hex(0x0B4F84), .hex(0x0B4F84))
        case .menuCardText: ColourDefinition(.role(.bodyText), .hex(0xF8F8F8), .role(.bodyText), .hex(0xF8F8F8))
        case .menuCardHighlightText: ColourDefinition(.role(.onPrimary), .hex(0xF8F8F8), .role(.onPrimary), .hex(0xF8F8F8))
        case .menuCardMeta: ColourDefinition(.role(.metaText), .hex(0x9A9B9E), .role(.metaText), .role(.metaText))
        case .menuCardHeading: ColourDefinition(.role(.metaText), .hex(0xB9BABD), .role(.metaText), .role(.metaText))
        case .menuCardFieldEdgeLit: ColourDefinition(.role(.menuCardMeta), .hex(0xE8E8E8, alpha: 0.5), .role(.menuCardMeta), .role(.menuCardMeta))
        case .menuCardDestructive: ColourDefinition(.role(.destructive), .hex(0xDE678A), .role(.destructive), .role(.destructive))
        case .menuCardPlaceholder: ColourDefinition(.role(.menuCardMeta), .hex(0xE8E8E8, alpha: 0.7), .role(.menuCardMeta), .role(.menuCardMeta))
        case .createTileMessage: ColourDefinition(.hex(0xF6E4FF), .hex(0x5F2565), .hex(0xF6E4FF), .hex(0x5F2565))
        case .createTileMessageGlyph: ColourDefinition(.hex(0x611F69), .hex(0xE3CEEB), .hex(0x4A154B), .hex(0xEFE1F5))
        case .createTileRoom: ColourDefinition(.hex(0xEAEAEA), .hex(0x323538), .hex(0xEAEAEA), .hex(0x323538))
        case .createTileRoomGlyph: ColourDefinition(.hex(0x333133), .hex(0xE0E0E0), .hex(0x1D1C1D), .hex(0xF8F8F8))
        case .createTileSpace: ColourDefinition(.hex(0xC3F6E0), .hex(0x00553D), .hex(0xC3F6E0), .hex(0x00553D))
        case .createTileSpaceGlyph: ColourDefinition(.hex(0x0E674D), .hex(0xB0E4CE), .hex(0x0B4F3B), .hex(0xD8F5E9))
        case .createMenuText: ColourDefinition(.hex(0x333133), .hex(0xD1D2D3), .hex(0x1D1C1D), .hex(0xE3E4E5))
        case .createTilePlainLitGlyph: ColourDefinition(.hex(0xEAEAEA), .hex(0x1A1D21), .hex(0xFFFFFF), .hex(0x121416))
        case .createMenuWash: ColourDefinition(.hex(0x454447, alpha: 0.059), .hex(0xF8F8F8, alpha: 0.078), .hex(0x454447, alpha: 0.12), .hex(0xF8F8F8, alpha: 0.14))
        case .modalScrim: ColourDefinition(.hex(0x000000, alpha: 0.5), .hex(0x101214, alpha: 0.6), .hex(0x000000, alpha: 0.6), .hex(0x000000, alpha: 0.7))
        case .destructiveButton: ColourDefinition(.hex(0xE01E5A), .hex(0xE01E5A), .hex(0xB5123F), .hex(0xB5123F))
        case .hoverCardFill: ColourDefinition(.hex(0x1D1C1D), .hex(0x212428), .hex(0x000000), .hex(0x1A1D21))
        case .hoverCardEdge: ColourDefinition(nil, .hex(0x797C81), nil, .white(0.42))
        case .hoverCardText: ColourDefinition(.hex(0xFFFFFF), .hex(0xF8F8F8), .hex(0xFFFFFF), .hex(0xFFFFFF))
        case .hoverCardSecondaryText: ColourDefinition(.hex(0xD1D2D3), .hex(0xD1D2D3), .hex(0xE3E4E5), .hex(0xE3E4E5))
        case .hoverCardTile: ColourDefinition(.hex(0xFFFFFF), .hex(0xFFFFFF), .hex(0xFFFFFF), .hex(0xFFFFFF))
        case .headerTabHover: ColourDefinition(.role(.rowHover), .hex(0xF8F8F8, alpha: 0.08), .role(.rowHover), .hex(0xF8F8F8, alpha: 0.08))
        case .scrollerThumb: ColourDefinition(.role(.metaText), .hex(0xD1D2D3, alpha: 0.52), .role(.metaText), .hex(0xD1D2D3, alpha: 0.52))
        case .hoverCardSubtitle: ColourDefinition(.role(.hoverCardSecondaryText), .hex(0xB9BABD), .role(.hoverCardSecondaryText), .role(.hoverCardSecondaryText))
        case .hoverCardKey: ColourDefinition(.hex(0x000000), .hex(0x000000), .hex(0x000000), .hex(0x000000))
        case .viewerBackdrop: ColourDefinition(.hex(0x1D1C1D), .hex(0x1D1C1D), .hex(0x1D1C1D), .hex(0x1D1C1D))
        case .viewerText: ColourDefinition(.hex(0xFFFFFF), .hex(0xFFFFFF), .hex(0xFFFFFF), .hex(0xFFFFFF))
        case .viewerSecondaryText: ColourDefinition(.white(0.7), .white(0.7), .white(0.85), .white(0.85))
        case .viewerProgressTrack: ColourDefinition(.white(0.2), .white(0.2), .white(0.3), .white(0.3))
        case .callStage: ColourDefinition(.hex(0x4A154B), .hex(0x4A154B), .hex(0x4A154B), .hex(0x4A154B))
        case .callBandLight: ColourDefinition(.hex(0x4A124B), .hex(0x4A124B), .hex(0x4A124B), .hex(0x4A124B))
        case .callBandDark: ColourDefinition(.hex(0x3A053B), .hex(0x3A053B), .hex(0x3A053B), .hex(0x3A053B))
        case .callControlOff: ColourDefinition(.white(0.24), .white(0.24), .white(0.3), .white(0.3))
        case .callLeave: ColourDefinition(.hex(0xE01E5A), .hex(0xE01E5A), .hex(0xC0144B), .hex(0xC0144B))
        case .callDockLeave: ColourDefinition(.hex(0xE01E5A), .hex(0xB4143F), .hex(0xC0144B), .hex(0x9E0F36))
        case .callPill: ColourDefinition(.black(0.75), .black(0.75), .black(0.85), .black(0.85))
        case .callInvitedDim: ColourDefinition(.black(0.5), .black(0.5), .black(0.6), .black(0.6))
        case .callControlPressed: ColourDefinition(.black(0.24), .black(0.24), .black(0.24), .black(0.24))
        case .ringAcceptInk: ColourDefinition(.hex(0x1264A3), .hex(0x1264A3), .hex(0x0B4F84), .hex(0x0B4F84))
        case .callControlOn: ColourDefinition(.hex(0xF8EBFC), .hex(0xF8EBFC), .hex(0xFFFFFF), .hex(0xFFFFFF))
        case .callControlOnGlyph: ColourDefinition(.hex(0x1A1D21), .hex(0x1A1D21), .hex(0x000000), .hex(0x000000))
        case .callTileEdge: ColourDefinition(.white(0.18), .white(0.18), .white(0.5), .white(0.5))
        case .monogramText: ColourDefinition(.hex(0xFFFFFF), .hex(0xFFFFFF), .hex(0xFFFFFF), .hex(0xFFFFFF))
        case .callActive: ColourDefinition(.hex(0x1EA171), .hex(0x249A68), .hex(0x137A54), .hex(0x1C7F55))
        case .callSizeGlyph: ColourDefinition(.hex(0xCCBCD0), .hex(0xCCBCD0), .hex(0xE6DDE8), .hex(0xE6DDE8))
        case .ringCard: ColourDefinition(.hex(0x1264A3), .hex(0x1264A3), .hex(0x0B4F84), .hex(0x0B4F84))
        case .ringDecline: ColourDefinition(.white(0.13), .white(0.13), .white(0.2), .white(0.2))
        case .callDockBar: ColourDefinition(.hex(0x512052), .hex(0x211225), .hex(0x3F0E40), .hex(0x19091B))
        case .callRingPill: ColourDefinition(.hex(0xC4F6DF), .hex(0x1B3D30), .hex(0xB0EED2), .hex(0x14382A))
        case .callRingPillEdge: ColourDefinition(.hex(0x9ED5C3), .hex(0x2E7D5E), .hex(0x3E9C7A), .hex(0x4FA585))
        case .callRingPillInk: ColourDefinition(.hex(0x002F1D), .hex(0xC4F6DF), .hex(0x00261A), .hex(0xE4FDF3))
        case .callRowLive: ColourDefinition(.hex(0xE4FDF3), .hex(0x06241B), .hex(0xD6FBEA), .hex(0x08301F))
        case .callRowTile: ColourDefinition(.hex(0x198D63), .hex(0x3DA97E), .hex(0x127050), .hex(0x2E9C6E))
        case .callLiveBadge: ColourDefinition(.hex(0x0F513D), .hex(0x1C7F55), .hex(0x0A3D2E), .hex(0x137A54))
        }
    }
}
