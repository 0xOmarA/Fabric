internal import QuartzCore

/// Named typography roles for UI text.
nonisolated package enum TextRole: String, CaseIterable, Sendable {
    /// senderName: 15 black, one line, line height 22.5, Slack's 1.5 ([C40]; [SM29]; the reference Slack, 2026-12-05).
    case senderName
    /// messageBody: 15 regular, line height 22.5, Slack's 1.5 ([C41]; [SM30]; the reference Slack, 2026-12-05).
    case messageBody
    /// messageEmojiOnly: 28 regular, line height 34; one to three emoji or emotes and nothing else ([C41]; rich-content/024).
    case messageEmojiOnly
    /// messageEmote (m.emote): 15 regular italic, line height 22.5; the sender's display name is its first word ([C41]).
    case messageEmote
    /// messageNotice (m.notice): 15 regular, line height 22.5 ([C41]).
    case messageNotice
    /// messageTime: 12 regular, monospaced digits, one line ([C40]; [SM31]).
    case messageTime
    /// gutterTime: 12 regular, monospaced digits, one line ([C40]; Slack's gutter time, `messages/013`).
    case gutterTime
    /// editedMark ("(edited)"): 13 regular, one line ([C61]).
    case editedMark
    /// replyContext ("replied to Ava Chen"): 12.5 regular, one line; the original sender's name 12.5 semibold ([C52]).
    case replyContext
    /// replyQuote: 13 regular, one line, line height 18 ([C52]).
    case replyQuote
    /// decryptionPlaceholder ("Waiting for this message…", "Unable to decrypt"): 15 regular italic, one line ([C40]; 3.14).
    case decryptionPlaceholder
    /// mentionOther: 15 medium ([C41]).
    case mentionOther
    /// mentionSelf: 15 semibold ([C41]).
    case mentionSelf
    /// searchMatch: 15 regular as Slack draws it; the matched words keep their run's size ([C64]).
    case searchMatch
    /// inlineCode: 12 regular monospaced, Slack's inline code.
    case inlineCode
    /// codeBlock: 12.5 regular monospaced, line height 18 ([C41]).
    case codeBlock
    /// systemEvent: 13 regular, two lines, line height 18; names inside it 13 semibold ([C46]).
    case systemEvent
    /// pinnedLabel ("Pinned by …"): 13 regular, one line, Slack's pinned label.
    case pinnedLabel
    /// localNoticeLabel ("Only visible to you"): 12 regular, one line ([C47]).
    case localNoticeLabel
    /// localNoticeTitle: 15 bold, two lines ([C47]).
    case localNoticeTitle
    /// localNoticeDetail: 13 regular, line height 18 ([C47]).
    case localNoticeDetail
    /// fileName (over media): 13 regular, one line, line height 18 ([C42]; Slack's file label, `rich-content/035`).
    case fileName
    /// fileCardTitle: 15 bold, one line ([C42]).
    case fileCardTitle
    /// fileCardDetail ("Kind · size"): 12.5 regular, one line ([C42]).
    case fileCardDetail
    /// linkPreviewSite: 12 bold, one line ([C42]).
    case linkPreviewSite
    /// linkPreviewTitle: 15 bold, two lines, line height 20.5 ([C42]).
    case linkPreviewTitle
    /// linkPreviewDescription: 13 regular, three lines, line height 18 ([C42]).
    case linkPreviewDescription
    /// pollQuestion: 15 bold ([C44]).
    case pollQuestion
    /// pollHint ("Choose one", "7 votes"): 12 regular, one line ([C44]).
    case pollHint
    /// pollOption: 15 regular, two lines ([C44]).
    case pollOption
    /// pollCount: 12 semibold, monospaced digits ([C44]).
    case pollCount
    /// replyCount ("4 replies"): 13 bold, one line ([C53]; [SM40]).
    case replyCount
    /// lastReply ("Last reply today at 9:12 AM"): 13 regular, one line ([C53]; [SM40]).
    case lastReply
    /// viewThread ("View thread"): 12 regular, one line ([C53]).
    case viewThread
    /// threadDivider ("4 replies" in the right card): 13 regular, Slack's caption size, one line ([C54]).
    case threadDivider
    /// reactionEmoji: 15 regular ([C49]).
    case reactionEmoji
    /// reactionCountLabel: 12 regular, monospaced digits ([C49]).
    case reactionCountLabel
    /// ownReactionCountLabel: the count of a pill holding the account's reaction, bold.
    case ownReactionCountLabel
    /// receiptLine (the typing line's words): 12 regular, one line, line height 18 ([C59]).
    case receiptLine
    /// failureLine ("Not delivered · Limit reached", the line under a failed message): 13 regular, two lines ([C48]).
    case failureLine
    /// datePill: 13 bold, one line ([C45]; [SM41]).
    case datePill
    /// newLabel ("New"): 11.5 bold, one line ([C45]; [SM42]).
    case newLabel
    /// composerText: 15 regular, line height 22.5, as Slack's message input sets it ([C55]; the reference Slack, 2026-12-05).
    case composerText
    /// composerFillRow ("Replying to Ava Chen", notices, "Uploading …"): 12.5 regular, one line; names 12.5 semibold ([C56]).
    case composerFillRow
    /// composerFillQuote: 13 regular, one line ([C56]).
    case composerFillQuote
    /// composerReplyQuote: 14 regular, one line, `bodyText`: the quoted message under "Replying to" in the reply row, in the
    /// message ink, never the empty box's placeholder grey, larger than the quieter `metaText` line above it and readable on
    /// the glass at 4.5:1 or more ([C56], ledger A19).
    case composerReplyQuote
    /// typingLine: 12 regular, one line; names 12 semibold ([C59]; [SM48]).
    case typingLine
    /// returnHint ("Shift + Return to add a new line"): 10.5 regular, one line; the key names 10.5 bold ([C55]).
    case returnHint
    /// barText (join and replacement bars): 13 regular, two lines ([C60]).
    case barText
    /// introTitle: 21 black, two lines, line height 28 ([Dir 7]; [SM57]; Slack's DM intro, `owner/02`).
    case introTitle
    /// introBody: 13 regular, three lines, line height 19 ([Dir 7]).
    case introBody
    /// introEncryption ("Messages here are …"): 13 regular, one line (3.14).
    case introEncryption
    /// introPersonTitle (a direct conversation intro's name): 18 bold, one line ([C39]; [SM67]; Slack's DM intro, `owner/02`).
    case introPersonTitle
    /// introButton (the direct conversation intro's View Profile): 15 bold, one line ([C39]; [SM67]).
    case introButton
    /// roomIntroTitle (a room intro's name, after its hash or padlock): 28 black, one line, line height 35, as Slack's
    /// channel foreword title (`.p-message_pane__foreword__title`, the reference Slack 2026-12-05).
    case roomIntroTitle
    /// roomIntroSentence (a room intro's "This is the very beginning of the … room."): 17.6 regular, line height 26.4,
    /// as Slack's foreword description (1.1rem on 1.5).
    case roomIntroSentence
    /// roomIntroName (the room's name in that sentence): 17.6 bold, one line, as Slack's channel mention there.
    case roomIntroName
    /// headerTitle (conversation and right-card titles): 18 black, one line ([C35]; [SM22]).
    case headerTitle
    /// headerTopic: 13 regular, one line ([C35]; [SM23]).
    case headerTopic
    /// headerSubtitle (a Threads tab card's people line): 13 regular, one line ([C54]).
    case headerSubtitle
    /// threadTitle (the thread card's "Thread"): 15 black, one line, as Slack's thread pane header ([C54]).
    case threadTitle
    /// headerTab: 13 bold, one line ([C35]; [SM24]).
    case headerTab
    /// headerTabCount: 13 medium, one line ([C35]).
    case headerTabCount
    /// facepileCount: 13 semibold, monospaced digits ([C35]).
    case facepileCount
    /// notEncryptedBadge: 11.5 semibold, one line ([C35]).
    case notEncryptedBadge
    /// jumpPill: 13 semibold, one line ([C62]).
    case jumpPill
    /// listScopeName: 18 black, one line ([C32]; [SM17]).
    case listScopeName
    /// peekTitle: 15 bold, one line (Slack's rail peek card header).
    case peekTitle
    /// listScopeTopic: 12.5 regular, one line ([C32]).
    case listScopeTopic
    /// listSwitchLabel ("Unreads"): 12 bold, one line ([C32]; Slack's label, sidebar/011).
    case listSwitchLabel
    /// listFind ("Find a conversation…"): 13 regular, one line ([C32]; Slack's sidebar find field).
    case listFind
    /// listFindNothing ("No conversations to show…"): 15 regular, one line ([C32]; Slack's empty sidebar find).
    case listFindNothing
    /// listHint ("Drag and drop important stuff here"): 13 regular, two lines, line height 19.5 (12 small, 15 large)
    /// ([C33]; Slack's empty Starred).
    case listHint
    /// listRow: 15 regular, one line (14 small, 17 large) ([C34]; [SM15]).
    case listRow
    /// listRowUnread: 15 black, one line (14 small, 17 large) ([C34]).
    case listRowUnread
    /// listRowSelected: 15 regular, one line, a read row on the selected pill (14 small, 17 large) ([C34]).
    case listRowSelected
    /// listRowSuffix ("left", "removed", "banned", "Leaving…", "request sent"): 13 regular, one line ([C34]).
    case listRowSuffix
    /// listMoreRow ("4 more conversations to join"): 15 regular, one line (14 small, 17 large) ([C34]).
    case listMoreRow
    /// listSection: 15 bold, one line (14 small, 17 large) ([C33]; [SM16]).
    case listSection
    /// listCount: 11.5 bold, monospaced digits (10.5 small, 13 large) ([C29], [C34]).
    case listCount
    /// listCountTile: 11 semibold, monospaced digits ([C28]).
    case listCountTile
    /// standardRowName: 15 regular, one line; bold when unread, semibold when selected ([C34]).
    case standardRowName
    /// standardRowPreview: 15 regular, two lines, line height 20 ([C34]).
    case standardRowPreview
    /// standardRowTime: 12 regular, monospaced digits, one line ([C34]).
    case standardRowTime
    /// mentionsRowContext: 12 regular, one line ([C34]).
    case mentionsRowContext
    /// mentionsRowName: 15 bold, one line (14 small, 17 large) ([C34]).
    case mentionsRowName
    /// mentionsRowMessage: 13 regular, two lines, line height 18 ([C34]).
    case mentionsRowMessage
    /// listEmptyTitle: 15 bold, one line ([C38]).
    case listEmptyTitle
    /// listEmptyBody: 12.5 regular, line height 17 ([C38]).
    case listEmptyBody
    /// listEmptyLine ("No Unread Conversations"): 13 regular, one line ([C38]).
    case listEmptyLine
    /// healthLine: 12.5 regular, one line ([C36]).
    case healthLine
    /// unreadMentionsCapsule: 12.5 semibold, one line (3.4.8).
    case unreadMentionsCapsule
    /// railLabel: 11 semibold, one line ([C31]; [SM9]).
    case railLabel
    /// railBadge: bold, monospaced digits, Slack's circle badge.
    case railBadge
    /// accountTileInitial: 20 heavy ([C31]).
    case accountTileInitial
    /// spaceTileInitial: 20 heavy ([C31]).
    case spaceTileInitial
    /// searchField: 13.5 regular, one line; the typed query 13.5 medium (3.3.2, [C63]).
    case searchField
    /// inCallDuration: 12 semibold, monospaced digits (3.3.2).
    case inCallDuration
    /// searchTitle ('Results for "glass"'): 16.5 bold, one line ([C64]).
    case searchTitle
    /// searchGroup ("Messages", "Conversations"): 13 bold, one line ([Dir 10]).
    case searchGroup
    /// searchCoverage: 12.5 regular, two lines ([C64]).
    case searchCoverage
    /// searchRowName: 15 semibold, one line ([C64]).
    case searchRowName
    /// searchRowDetail: 12.5 regular, one line ([C64]).
    case searchRowDetail
    /// searchCardContext: 12 regular, one line ([C64]).
    case searchCardContext
    /// searchCardName: 15 bold, one line ([C64]).
    case searchCardName
    /// searchCardTime: 12 regular, monospaced digits, one line ([C64]).
    case searchCardTime
    /// searchCardSnippet: 15 regular, four lines, line height 22 ([C64]).
    case searchCardSnippet
    /// onServerChip: 11 semibold, one line ([C64]).
    case onServerChip
    /// serverSearchButton: 13 semibold, one line ([C64]).
    case serverSearchButton
    /// searchFootnote: 11.5 regular, two lines ([C64]).
    case searchFootnote
    /// searchSuggestionHeader ("Recent Conversations"): 12.5 semibold, one line ([C63]).
    case searchSuggestionHeader
    /// searchSuggestionName: 15 regular, one line ([C63]).
    case searchSuggestionName
    /// searchSuggestionDetail: 12.5 regular, one line ([C63]).
    case searchSuggestionDetail
    /// popoverTitle: 13.5 semibold, one line ([C66]).
    case popoverTitle
    /// popoverGroup: 12.5 semibold, one line ([C66]).
    case popoverGroup
    /// popoverRow (readers, reactions): 13 regular, one line ([C66]).
    case popoverRow
    /// popoverDetail: 12 regular, one line ([C66]).
    case popoverDetail
    /// popoverSentence ("Why?"): 13 regular, line height 18 ([C66]).
    case popoverSentence
    /// pickerSection ("Smileys & People"): bold, one line.
    case pickerSection
    /// pickerFooterName: bold, one line.
    case pickerFooterName
    /// pickerFooterShortcode: regular, one line.
    case pickerFooterShortcode
    /// profileCardName: 17 bold, two lines ([S13]; [SM60]).
    case profileCardName
    /// profilePaneName: 22 bold, two lines ([S13]; [SM61]).
    case profilePaneName
    /// profileDetail (user ID, presence, local time): 12.5 regular, one line ([S13]).
    case profileDetail
    /// accountMenuName: 15 semibold, one line ([S19]).
    case accountMenuName
    /// accountMenuID: 12 regular, one line ([S19]).
    case accountMenuID
    /// memberName: 15 bold, one line ([S13]; channel-header/041).
    case memberName
    /// memberDetail: 12 regular, one line ([S13]).
    case memberDetail
    /// sheetTitle: 22 bold, two lines ([C67]; [SM54]).
    case sheetTitle
    /// sheetBody: 13 regular ([C67]).
    case sheetBody
    /// sheetTab: 13 semibold, one line ([C67]).
    case sheetTab
    /// sheetCardLabel: 13 bold, one line ([C67]).
    case sheetCardLabel
    /// sheetCardValue: 13 regular ([C67]).
    case sheetCardValue
    /// bannerTitle: 13 bold, two lines ([C37]).
    case bannerTitle
    /// prefsBannerText: 15 regular, line height 22, a Preferences banner's words, as Slack's.
    case prefsBannerText
    /// bannerBody: 13 regular, three lines, line height 18 ([C37]).
    case bannerBody
    /// bannerQuote ("example.org says: …"): 12.5 regular, two lines, line height 17 ([C37]).
    case bannerQuote
    /// emptyTitle ("No Conversation Selected", the Threads tab's empty line): 17 bold, one line, two in the emoji state ([C38]).
    case emptyTitle
    /// emptyBody: 13 regular, two lines, line height 18 ([C38]).
    case emptyBody
    /// pinsHeading: the Pins tab's "Pinned messages" heading.
    case pinsHeading
    /// pinsEmptyTitle: Slack's empty Pins headline, bold in body ink.
    case pinsEmptyTitle
    /// pinsEmptyBody: Slack's empty Pins help line in body ink.
    case pinsEmptyBody
    /// fullPageHeadline (locked account, store that cannot open): 22 bold, two lines ([C38]).
    case fullPageHeadline
    /// fullPageBody: 15 regular, three lines, line height 22 ([C38]).
    case fullPageBody
    /// prefsPaneTitle (a Settings pane's name in its header): 22 Black, one line, line height 28, as Slack's Preferences
    /// title (`preferences/003`; [C69]; 3.24 pane layout).
    case prefsPaneTitle
    /// prefsSectionTitle: 15 bold, one line, line height 22, Slack's legend ([C69]; 3.24 pane layout).
    case prefsSectionTitle
    /// prefsLeadTitle: 18 bold, the first section title of a Settings pane, Slack's opening heading ("Messaging defaults").
    case prefsLeadTitle
    /// prefsDescription (section descriptions, status lines, empty list cards): 15 regular, line height 22, Slack's
    /// Preferences descriptions (`preferences/003`; [C69]; 3.24 pane layout).
    case prefsDescription
    /// prefsBody (checkbox and radio titles, read-only values): 15 regular, line height 22 ([C69]; 3.24 pane layout).
    case prefsBody
    /// prefsHelp (help under a control): 15 regular, line height 22, as Slack sets every help line of its Preferences
    /// (`preferences/056`; [C69]; 3.24 pane layout).
    case prefsHelp
    /// prefsCaption ("Here's an example:" over an example card, a Settings row's weather line): 13 regular, line height
    /// 18, Slack's "Here's an example:" (`preferences/045`; [C69]; 3.21.1; 3.24 pane layout).
    case prefsCaption
    /// prefsLabel (the label line over a pop-up, field or value, a radio group's label): 15 bold, one line, line height 22, as Slack's "What to notify you about" ([C69]; 3.24 pane layout).
    case prefsLabel
    /// prefsTileLabel: 13 bold, one line, Slack's colour mode button and theme card names.
    case prefsTileLabel
    /// prefsNavRow (pane rows and "Add Account…" in the pane list): 15 regular, one line, line height 19.5; semibold when selected (3.24 pane list).
    case prefsNavRow
    /// prefsNavAccount (an account row's display name): 15 regular, one line, line height 19.5 (3.24 pane list).
    case prefsNavAccount
    /// prefsNavAccountDetail (an account row's user ID, or "Guest"): 12 regular, one line, line height 16 (3.24 pane list).
    case prefsNavAccountDetail
    /// setupTitle (sign-in, first run): 48 black, two lines, Slack's sign-in headline ([S22], `states/002`).
    case setupTitle
    /// setupBody: 18 regular, centred, Slack's sign-in lead ([S22], `states/002`).
    case setupBody
    /// Verification instructions: 14 regular on 20 pt lines (DESIGN 3.14.9).
    case verificationInstruction
    /// sasEmoji: 40 regular ([Dir 11.4]).
    case sasEmoji
    /// sasEmojiName: 12 regular, two lines (DESIGN 3.14.9).
    case sasEmojiName
    /// sasNumber: 28 semibold, rounded ([Dir 11.4]).
    case sasNumber
    /// recoveryKey: 15 regular monospaced (revision 2).
    case recoveryKey
    /// viewSource: 12 regular monospaced ([Dir 7]).
    case viewSource
    /// callName: 13 semibold, one line (revision 2 [S25]).
    case callName
    /// callDuration: 12 semibold, monospaced digits (revision 2 [S25]).
    case callDuration

    /// The role's size, weight, design, scaling, lines, line height and kern.
    package var style: TextStyle {
        switch self {
        case .senderName: TextStyle(15, .black, scaling: .transcript, lines: .atMost(1), lineHeight: .exact(22.5))
        case .messageBody: TextStyle(15, .regular, scaling: .transcript, lineHeight: .exact(22.5))
        case .messageEmojiOnly:
            TextStyle(28, .regular, scaling: .transcript, lineHeight: .exact(34))
        case .messageEmote: TextStyle(15, .regular, slant: .italic, scaling: .transcript, lineHeight: .exact(22.5))
        case .messageNotice: TextStyle(15, .regular, scaling: .transcript, lineHeight: .exact(22.5))
        case .messageTime: TextStyle(12, .regular, design: .monospacedDigits, scaling: .transcript, lines: .atMost(1))
        case .gutterTime: TextStyle(12, .regular, design: .monospacedDigits, scaling: .transcript, lines: .atMost(1))
        case .editedMark: TextStyle(13, .regular, scaling: .transcript, lines: .atMost(1))
        case .replyContext: TextStyle(12.5, .regular, scaling: .transcript, lines: .atMost(1))
        case .replyQuote: TextStyle(13, .regular, scaling: .transcript, lines: .atMost(1), lineHeight: .exact(18))
        case .decryptionPlaceholder: TextStyle(15, .regular, slant: .italic, scaling: .transcript, lines: .atMost(1))
        case .mentionOther: TextStyle(15, .medium, scaling: .transcript)
        case .mentionSelf: TextStyle(15, .semibold, scaling: .transcript)
        case .searchMatch: TextStyle(15, .regular, scaling: .transcript)
        case .inlineCode: TextStyle(12, .regular, design: .monospaced, scaling: .transcript)
        case .codeBlock: TextStyle(12.5, .regular, design: .monospaced, scaling: .transcript, lineHeight: .exact(18))
        case .systemEvent: TextStyle(13, .regular, scaling: .transcript, lines: .atMost(2), lineHeight: .exact(18))
        case .pinnedLabel: TextStyle(13, .regular, scaling: .transcript, lines: .atMost(1))
        case .localNoticeLabel: TextStyle(12, .regular, scaling: .transcript, lines: .atMost(1))
        case .localNoticeTitle: TextStyle(15, .bold, scaling: .transcript, lines: .atMost(2))
        case .localNoticeDetail: TextStyle(13, .regular, scaling: .transcript, lineHeight: .exact(18))
        case .fileName: TextStyle(13, .regular, scaling: .transcript, lines: .atMost(1), lineHeight: .exact(18))
        case .fileCardTitle: TextStyle(15, .bold, scaling: .transcript, lines: .atMost(1))
        case .fileCardDetail: TextStyle(12.5, .regular, scaling: .transcript, lines: .atMost(1))
        case .linkPreviewSite: TextStyle(12, .bold, scaling: .transcript, lines: .atMost(1))
        case .linkPreviewTitle: TextStyle(15, .bold, scaling: .transcript, lines: .atMost(2), lineHeight: .exact(20.5))
        case .linkPreviewDescription: TextStyle(13, .regular, scaling: .transcript, lines: .atMost(3), lineHeight: .exact(18))
        case .pollQuestion: TextStyle(15, .bold, scaling: .transcript)
        case .pollHint: TextStyle(12, .regular, scaling: .transcript, lines: .atMost(1))
        case .pollOption: TextStyle(15, .regular, scaling: .transcript, lines: .atMost(2))
        case .pollCount: TextStyle(12, .semibold, design: .monospacedDigits, scaling: .transcript)
        case .replyCount: TextStyle(13, .bold, scaling: .transcript, lines: .atMost(1))
        case .lastReply: TextStyle(13, .regular, scaling: .transcript, lines: .atMost(1))
        case .viewThread: TextStyle(12, .regular, scaling: .transcript, lines: .atMost(1))
        case .threadDivider: TextStyle(13, .regular, scaling: .transcript, lines: .atMost(1))
        case .reactionEmoji: TextStyle(13.5, .regular, scaling: .transcript)
        case .reactionCountLabel: TextStyle(12, .regular, design: .monospacedDigits, scaling: .transcript)
        case .ownReactionCountLabel: TextStyle(12, .bold, design: .monospacedDigits, scaling: .transcript)
        case .receiptLine: TextStyle(12, .regular, scaling: .transcript, lines: .atMost(1), lineHeight: .exact(18))
        case .failureLine: TextStyle(13, .regular, scaling: .transcript, lines: .atMost(2))
        case .datePill: TextStyle(13, .bold, scaling: .transcript, lines: .atMost(1))
        case .newLabel: TextStyle(11.5, .bold, scaling: .transcript, lines: .atMost(1))
        case .composerText: TextStyle(15, .regular, scaling: .transcript, lineHeight: .exact(22.5))
        case .composerFillRow: TextStyle(12.5, .regular, scaling: .transcript, lines: .atMost(1))
        case .composerFillQuote: TextStyle(13, .regular, scaling: .transcript, lines: .atMost(1))
        case .composerReplyQuote: TextStyle(14, .regular, scaling: .transcript, lines: .atMost(1))
        case .typingLine: TextStyle(12, .regular, scaling: .transcript, lines: .atMost(1))
        case .returnHint: TextStyle(10.5, .regular, scaling: .transcript, lines: .atMost(1))
        case .barText: TextStyle(13, .regular, scaling: .transcript, lines: .atMost(2))
        case .introTitle: TextStyle(21, .black, lines: .atMost(2), lineHeight: .exact(28))
        case .introBody: TextStyle(13, .regular, lines: .atMost(3), lineHeight: .exact(19))
        case .introEncryption: TextStyle(13, .regular, lines: .atMost(1))
        case .introPersonTitle: TextStyle(18, .bold, lines: .atMost(1))
        case .introButton: TextStyle(15, .bold, lines: .atMost(1))
        case .roomIntroTitle: TextStyle(28, .black, lines: .atMost(1), lineHeight: .exact(35))
        case .roomIntroSentence: TextStyle(17.6, .regular, lineHeight: .exact(26.4))
        case .roomIntroName: TextStyle(17.6, .bold, lines: .atMost(1))
        case .headerTitle: TextStyle(18, .black, lines: .atMost(1))
        case .headerTopic: TextStyle(13, .regular, lines: .atMost(1))
        case .headerSubtitle: TextStyle(13, .regular, lines: .atMost(1))
        case .threadTitle: TextStyle(15, .black, lines: .atMost(1))
        case .headerTab: TextStyle(13, .bold, lines: .atMost(1))
        case .headerTabCount: TextStyle(13, .medium, lines: .atMost(1))
        case .facepileCount: TextStyle(13, .semibold, design: .monospacedDigits)
        case .notEncryptedBadge: TextStyle(11.5, .semibold, lines: .atMost(1))
        case .jumpPill: TextStyle(13, .semibold, lines: .atMost(1))
        case .listScopeName: TextStyle(18, .black, lines: .atMost(1))
        case .peekTitle: TextStyle(15, .bold, lines: .atMost(1))
        case .listScopeTopic: TextStyle(12.5, .regular, lines: .atMost(1))
        case .listSwitchLabel: TextStyle(12, .bold, lines: .atMost(1))
        case .listFind: TextStyle(13, .regular, lines: .atMost(1))
        case .listFindNothing: TextStyle(15, .regular, lines: .atMost(1))
        case .listHint: TextStyle(13, .regular, scaling: .list(small: 12, large: 15), lines: .atMost(2), lineHeight: .exact(19.5))
        case .listRow: TextStyle(15, .regular, scaling: .list(small: 14, large: 17), lines: .atMost(1))
        case .listRowUnread: TextStyle(15, .black, scaling: .list(small: 14, large: 17), lines: .atMost(1))
        case .listRowSelected: TextStyle(15, .regular, scaling: .list(small: 14, large: 17), lines: .atMost(1))
        case .listRowSuffix: TextStyle(13, .regular, scaling: .list(small: 12, large: 15), lines: .atMost(1))
        case .listMoreRow: TextStyle(15, .regular, scaling: .list(small: 14, large: 17), lines: .atMost(1))
        case .listSection: TextStyle(15, .bold, scaling: .list(small: 14, large: 17), lines: .atMost(1))
        case .listCount: TextStyle(11.5, .bold, design: .monospacedDigits, scaling: .list(small: 10.5, large: 13))
        case .listCountTile: TextStyle(11, .semibold, design: .monospacedDigits, scaling: .list(small: 10, large: 12.5))
        case .standardRowName: TextStyle(15, .regular, scaling: .list(small: 14, large: 17), lines: .atMost(1))
        case .standardRowPreview: TextStyle(15, .regular, scaling: .list(small: 14, large: 17), lines: .atMost(2), lineHeight: .exact(20))
        case .standardRowTime: TextStyle(12, .regular, design: .monospacedDigits, scaling: .list(small: 11, large: 13.5), lines: .atMost(1))
        case .mentionsRowContext: TextStyle(12, .regular, scaling: .list(small: 11, large: 13.5), lines: .atMost(1))
        case .mentionsRowName: TextStyle(15, .bold, scaling: .list(small: 14, large: 17), lines: .atMost(1))
        case .mentionsRowMessage: TextStyle(13, .regular, scaling: .list(small: 12, large: 15), lines: .atMost(2), lineHeight: .exact(18))
        case .listEmptyTitle: TextStyle(15, .bold, lines: .atMost(1))
        case .listEmptyBody: TextStyle(12.5, .regular, lineHeight: .exact(17))
        case .listEmptyLine: TextStyle(13, .regular, lines: .atMost(1))
        case .healthLine: TextStyle(12.5, .regular, lines: .atMost(1))
        case .unreadMentionsCapsule: TextStyle(12.5, .semibold, lines: .atMost(1))
        case .railLabel: TextStyle(11, .bold, lines: .atMost(1))
        case .railBadge: TextStyle(10, .bold, design: .monospacedDigits)
        case .accountTileInitial: TextStyle(20, .heavy)
        case .spaceTileInitial: TextStyle(20, .heavy)
        case .searchField: TextStyle(13.5, .regular, lines: .atMost(1))
        case .inCallDuration: TextStyle(12, .semibold, design: .monospacedDigits)
        case .searchTitle: TextStyle(16.5, .bold, lines: .atMost(1))
        case .searchGroup: TextStyle(13, .bold, lines: .atMost(1))
        case .searchCoverage: TextStyle(12.5, .regular, lines: .atMost(2))
        case .searchRowName: TextStyle(15, .semibold, lines: .atMost(1))
        case .searchRowDetail: TextStyle(12.5, .regular, lines: .atMost(1))
        case .searchCardContext: TextStyle(12, .regular, lines: .atMost(1))
        case .searchCardName: TextStyle(15, .bold, lines: .atMost(1))
        case .searchCardTime: TextStyle(12, .regular, design: .monospacedDigits, lines: .atMost(1))
        case .searchCardSnippet: TextStyle(15, .regular, lineHeight: .exact(22))
        case .onServerChip: TextStyle(11, .semibold, lines: .atMost(1))
        case .serverSearchButton: TextStyle(13, .semibold, lines: .atMost(1))
        case .searchFootnote: TextStyle(11.5, .regular, lines: .atMost(2))
        case .searchSuggestionHeader: TextStyle(12.5, .semibold, lines: .atMost(1))
        case .searchSuggestionName: TextStyle(15, .regular, lines: .atMost(1))
        case .searchSuggestionDetail: TextStyle(12.5, .regular, lines: .atMost(1))
        case .popoverTitle: TextStyle(13.5, .semibold, lines: .atMost(1))
        case .popoverGroup: TextStyle(12.5, .semibold, lines: .atMost(1))
        case .popoverRow: TextStyle(13, .regular, lines: .atMost(1))
        case .popoverDetail: TextStyle(12, .regular, lines: .atMost(1))
        case .popoverSentence: TextStyle(13, .regular, lineHeight: .exact(18))
        case .pickerSection: TextStyle(13, .bold, lines: .atMost(1))
        case .pickerFooterName: TextStyle(14.4, .bold, lines: .atMost(1))
        case .pickerFooterShortcode: TextStyle(12.8, .regular, lines: .atMost(1))
        case .profileCardName: TextStyle(17, .bold, lines: .atMost(2))
        case .profilePaneName: TextStyle(22, .bold, lines: .atMost(2))
        case .profileDetail: TextStyle(12.5, .regular, lines: .atMost(1))
        case .accountMenuName: TextStyle(15, .semibold, lines: .atMost(1))
        case .accountMenuID: TextStyle(12, .regular, lines: .atMost(1))
        case .memberName: TextStyle(15, .bold, lines: .atMost(1))
        case .memberDetail: TextStyle(12, .regular, lines: .atMost(1))
        case .sheetTitle: TextStyle(22, .bold, lines: .atMost(2))
        case .sheetBody: TextStyle(13, .regular)
        case .sheetTab: TextStyle(13, .semibold, lines: .atMost(1))
        case .sheetCardLabel: TextStyle(13, .bold, lines: .atMost(1))
        case .sheetCardValue: TextStyle(13, .regular)
        case .bannerTitle: TextStyle(13, .bold, lines: .atMost(2))
        case .prefsBannerText: TextStyle(15, .regular, lines: .atMost(3), lineHeight: .exact(22))
        case .bannerBody: TextStyle(13, .regular, lines: .atMost(3), lineHeight: .exact(18))
        case .bannerQuote: TextStyle(12.5, .regular, lines: .atMost(2), lineHeight: .exact(17))
        case .emptyTitle: TextStyle(17, .bold, lines: .atMost(1))
        case .emptyBody: TextStyle(13, .regular, lines: .atMost(2), lineHeight: .exact(18))
        case .pinsHeading: TextStyle(13, .bold, lines: .atMost(1), lineHeight: .exact(18))
        case .pinsEmptyTitle: TextStyle(18, .bold, lines: .atMost(1))
        case .pinsEmptyBody: TextStyle(15, .regular, lines: .atMost(2), lineHeight: .exact(22))
        case .fullPageHeadline: TextStyle(22, .bold, lines: .atMost(2))
        case .fullPageBody: TextStyle(15, .regular, lines: .atMost(3), lineHeight: .exact(22))
        case .prefsPaneTitle: TextStyle(22, .black, lines: .atMost(1), lineHeight: .exact(28))
        case .prefsSectionTitle: TextStyle(15, .bold, lines: .atMost(1), lineHeight: .exact(22))
        case .prefsLeadTitle: TextStyle(18, .bold, lines: .atMost(1), lineHeight: .exact(24))
        case .prefsDescription: TextStyle(15, .regular, lineHeight: .exact(22))
        case .prefsBody: TextStyle(15, .regular, lineHeight: .exact(22))
        case .prefsHelp: TextStyle(15, .regular, lineHeight: .exact(22))
        case .prefsCaption: TextStyle(13, .regular, lineHeight: .exact(18))
        case .prefsLabel: TextStyle(15, .bold, lines: .atMost(1), lineHeight: .exact(22))
        case .prefsTileLabel: TextStyle(13, .bold, lines: .atMost(1), lineHeight: .exact(19.5))
        case .prefsNavRow: TextStyle(15, .regular, lines: .atMost(1), lineHeight: .exact(19.5))
        case .prefsNavAccount: TextStyle(15, .regular, lines: .atMost(1), lineHeight: .exact(19.5))
        case .prefsNavAccountDetail: TextStyle(12, .regular, lines: .atMost(1), lineHeight: .exact(16))
        case .setupTitle: TextStyle(48, .black, lines: .atMost(2), lineHeight: .exact(52))
        case .setupBody: TextStyle(18, .regular, lineHeight: .exact(26))
        case .verificationInstruction: TextStyle(14, .regular, lineHeight: .exact(20))
        case .sasEmoji: TextStyle(40, .regular)
        case .sasEmojiName: TextStyle(12, .regular, lines: .atMost(2))
        case .sasNumber: TextStyle(28, .semibold, design: .rounded)
        case .recoveryKey: TextStyle(15, .regular, design: .monospaced)
        case .viewSource: TextStyle(12, .regular, design: .monospaced)
        case .callName: TextStyle(13, .semibold, lines: .atMost(1))
        case .callDuration: TextStyle(12, .semibold, design: .monospacedDigits)
        }
    }

    /// The colour the table's colour column gives the role first.
    package var colour: TextColour {
        switch self {
        case .senderName: .role(.fixed(.nameText))
        case .messageBody: .role(.fixed(.bodyText))
        case .messageEmojiOnly: .inherent
        case .messageEmote: .role(.fixed(.bodyText))
        case .messageNotice: .role(.fixed(.metaText))
        case .messageTime: .role(.fixed(.metaText))
        case .gutterTime: .role(.fixed(.metaText))
        case .editedMark: .role(.fixed(.editedMarkText))
        case .replyContext: .role(.fixed(.metaText))
        case .replyQuote: .role(.fixed(.metaText))
        case .decryptionPlaceholder: .role(.fixed(.metaText))
        case .mentionOther: .role(.fixed(.mentionOtherText))
        case .mentionSelf: .role(.fixed(.mentionSelfText))
        case .searchMatch: .role(.fixed(.searchMatchText))
        case .inlineCode: .role(.fixed(.inlineCodeText))
        case .codeBlock: .role(.fixed(.codeText))
        case .systemEvent: .role(.fixed(.metaText))
        case .pinnedLabel: .role(.fixed(.metaText))
        case .localNoticeLabel: .role(.fixed(.metaText))
        case .localNoticeTitle: .role(.fixed(.bodyText))
        case .localNoticeDetail: .role(.fixed(.metaText))
        case .fileName: .role(.fixed(.metaText))
        case .fileCardTitle: .role(.fixed(.bodyText))
        case .fileCardDetail: .role(.fixed(.metaText))
        case .linkPreviewSite: .role(.fixed(.metaText))
        case .linkPreviewTitle: .role(.fixed(.link))
        case .linkPreviewDescription: .role(.fixed(.bodyText))
        case .pollQuestion: .role(.fixed(.bodyText))
        case .pollHint: .role(.fixed(.metaText))
        case .pollOption: .role(.fixed(.bodyText))
        case .pollCount: .role(.fixed(.metaText))
        case .replyCount: .role(.fixed(.link))
        case .lastReply: .role(.fixed(.metaText))
        case .viewThread: .role(.fixed(.metaText))
        case .threadDivider: .role(.fixed(.threadDividerCount))
        case .reactionEmoji: .inherent
        case .reactionCountLabel: .role(.fixed(.reactionCountOther))
        case .ownReactionCountLabel: .role(.fixed(.reactionCountOwn))
        case .receiptLine: .role(.fixed(.metaText))
        case .failureLine: .role(.fixed(.failure))
        case .datePill: .role(.fixed(.datePillText))
        case .newLabel: .role(.fixed(.newLine))
        case .composerText: .role(.fixed(.glassLabel))
        case .composerFillRow: .role(.fixed(.glassLabel))
        case .composerFillQuote: .role(.fixed(.glassSecondary))
        case .composerReplyQuote: .role(.fixed(.bodyText))
        case .typingLine: .role(.fixed(.metaText))
        case .returnHint: .role(.fixed(.composerGlyph))
        case .barText: .role(.fixed(.metaText))
        case .introTitle: .role(.fixed(.nameText))
        case .introBody: .role(.fixed(.metaText))
        case .introEncryption: .role(.fixed(.metaText))
        case .introPersonTitle: .role(.fixed(.bodyText))
        case .introButton: .role(.fixed(.nameText))
        case .roomIntroTitle: .role(.fixed(.bodyText))
        case .roomIntroSentence, .roomIntroName: .role(.fixed(.roomIntroText))
        case .headerTitle: .role(.fixed(.nameText))
        case .headerTopic: .role(.fixed(.headerSecondary))
        case .headerSubtitle: .role(.fixed(.headerSecondary))
        case .threadTitle: .role(.fixed(.bodyText))
        case .headerTab: .role(.fixed(.headerGlyph))
        case .headerTabCount: .role(.fixed(.metaText))
        case .facepileCount: .glass
        case .notEncryptedBadge: .role(.fixed(.metaText))
        case .jumpPill: .glass
        case .listScopeName, .peekTitle: .role(.theme(.listTextUnread))
        case .listScopeTopic: .role(.theme(.listMeta))
        case .listSwitchLabel: .role(.theme(.listText))
        case .listFind: .role(.theme(.listTextUnread))
        case .listFindNothing: .role(.theme(.listText))
        case .listHint: .role(.theme(.listText))
        case .listRow: .role(.theme(.listText))
        case .listRowUnread: .role(.theme(.listTextUnread))
        case .listRowSelected: .role(.theme(.listSelectedText))
        case .listRowSuffix: .role(.theme(.listMeta))
        case .listMoreRow: .role(.theme(.listMeta))
        case .listSection: .role(.theme(.listMeta))
        case .listCount: .role(.theme(.listCountText))
        case .listCountTile: .role(.theme(.listText))
        case .standardRowName: .role(.theme(.listText))
        case .standardRowPreview: .role(.theme(.listText))
        case .standardRowTime: .role(.theme(.listMeta))
        case .mentionsRowContext: .role(.theme(.listMeta))
        case .mentionsRowName: .role(.theme(.listTextUnread))
        case .mentionsRowMessage: .role(.theme(.listText))
        case .listEmptyTitle: .role(.theme(.listTextUnread))
        case .listEmptyBody: .role(.theme(.listMeta))
        case .listEmptyLine: .role(.theme(.listMeta))
        case .healthLine: .role(.theme(.listText))
        case .unreadMentionsCapsule: .glass
        case .railLabel: .role(.theme(.railLabel))
        case .railBadge: .role(.theme(.railBadgeText))
        case .accountTileInitial: .role(.theme(.accountTileText))
        case .spaceTileInitial: .role(.fixed(.monogramText))
        case .searchField: .glass
        case .inCallDuration: .system
        case .searchTitle: .role(.fixed(.nameText))
        case .searchGroup: .role(.fixed(.bodyText))
        case .searchCoverage: .role(.fixed(.metaText))
        case .searchRowName: .role(.fixed(.nameText))
        case .searchRowDetail: .role(.fixed(.metaText))
        case .searchCardContext: .role(.fixed(.metaText))
        case .searchCardName: .role(.fixed(.bodyText))
        case .searchCardTime: .role(.fixed(.metaText))
        case .searchCardSnippet: .role(.fixed(.bodyText))
        case .onServerChip: .role(.fixed(.metaText))
        case .serverSearchButton: .role(.fixed(.bodyText))
        case .searchFootnote: .role(.fixed(.metaText))
        case .searchSuggestionHeader: .role(.fixed(.metaText))
        case .searchSuggestionName: .role(.fixed(.bodyText))
        case .searchSuggestionDetail: .role(.fixed(.metaText))
        case .popoverTitle: .role(.fixed(.bodyText))
        case .popoverGroup: .role(.fixed(.bodyText))
        case .popoverRow: .role(.fixed(.bodyText))
        case .popoverDetail: .role(.fixed(.metaText))
        case .popoverSentence: .role(.fixed(.bodyText))
        case .pickerSection: .role(.fixed(.bodyText))
        case .pickerFooterName: .role(.fixed(.bodyText))
        case .pickerFooterShortcode: .role(.fixed(.metaText))
        case .profileCardName: .role(.fixed(.bodyText))
        case .profilePaneName: .role(.fixed(.bodyText))
        case .profileDetail: .role(.fixed(.metaText))
        case .accountMenuName: .role(.fixed(.bodyText))
        case .accountMenuID: .role(.fixed(.metaText))
        case .memberName: .role(.fixed(.bodyText))
        case .memberDetail: .role(.fixed(.metaText))
        case .sheetTitle: .role(.fixed(.bodyText))
        case .sheetBody: .role(.fixed(.metaText))
        case .sheetTab: .role(.fixed(.metaText))
        case .sheetCardLabel: .role(.fixed(.bodyText))
        case .sheetCardValue: .role(.fixed(.metaText))
        case .bannerTitle: .role(.fixed(.bodyText))
        case .prefsBannerText: .role(.fixed(.listButtonText))
        case .bannerBody: .role(.fixed(.bodyText))
        case .bannerQuote: .role(.fixed(.metaText))
        case .emptyTitle: .role(.fixed(.metaText))
        case .emptyBody: .role(.fixed(.metaText))
        case .pinsEmptyTitle, .pinsEmptyBody: .role(.fixed(.bodyText))
        case .pinsHeading: .role(.fixed(.pinsHeadingText))
        case .fullPageHeadline: .role(.fixed(.bodyText))
        case .fullPageBody: .role(.fixed(.metaText))
        case .prefsPaneTitle: .role(.fixed(.bodyText))
        case .prefsSectionTitle, .prefsLeadTitle: .role(.fixed(.bodyText))
        case .prefsDescription: .role(.fixed(.metaText))
        case .prefsBody: .role(.fixed(.bodyText))
        case .prefsHelp, .prefsCaption: .role(.fixed(.metaText))
        case .prefsLabel, .prefsTileLabel: .role(.fixed(.bodyText))
        case .prefsNavRow: .role(.fixed(.prefsNavText))
        case .prefsNavAccount: .role(.fixed(.prefsNavText))
        case .prefsNavAccountDetail: .role(.fixed(.metaText))
        case .setupTitle: .role(.fixed(.bodyText))
        case .setupBody: .role(.fixed(.signInSecondaryText))
        case .sasEmoji: .inherent
        case .verificationInstruction, .sasEmojiName: .role(.fixed(.metaText))
        case .sasNumber: .role(.fixed(.bodyText))
        case .recoveryKey: .role(.fixed(.bodyText))
        case .viewSource: .role(.fixed(.bodyText))
        case .callName: .glass
        case .callDuration: .glass
        }
    }
}
