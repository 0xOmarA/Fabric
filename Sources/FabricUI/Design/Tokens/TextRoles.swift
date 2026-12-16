internal import FabricTextLayout
internal import Foundation

/// Named typography roles for UI text.
nonisolated package enum TextRole: String, CaseIterable, Sendable {
    case senderName
    case messageBody
    case messageEmote
    case messageNotice
    case messageTime
    case gutterTime
    case editedMark
    case replyContext
    case replyQuote
    case decryptionPlaceholder
    case mentionOther
    case inlineCode
    case systemEvent
    case pinnedLabel
    case fileName
    case fileCardTitle
    case linkPreviewSite
    case linkPreviewTitle
    case linkPreviewDescription
    case pollQuestion
    case pollHint
    case pollOption
    case pollCount
    case replyCount
    case lastReply
    case viewThread
    case threadDivider
    case reactionEmoji
    case reactionCountLabel
    case ownReactionCountLabel
    case receiptLine
    case failureLine
    case datePill
    case newLabel
    case composerText
    case composerFillQuote
    case composerReplyQuote
    case typingLine
    case returnHint
    case introTitle
    case introPersonTitle
    case introButton
    case roomIntroTitle
    case roomIntroSentence
    case roomIntroName
    case headerTitle
    case headerTopic
    case threadTitle
    case headerTab
    case headerTabCount
    case jumpPill
    case listScopeName
    case peekTitle
    case listScopeTopic
    case listSwitchLabel
    case listFind
    case listFindNothing
    case listHint
    case listRow
    case listRowUnread
    case listRowSelected
    case listRowSuffix
    case listMoreRow
    case listSection
    case listCount
    case listCountTile
    case mentionsRowContext
    case mentionsRowName
    case mentionsRowMessage
    case listEmptyTitle
    case listEmptyBody
    case listEmptyLine
    case healthLine
    case railLabel
    case railBadge
    case accountTileInitial
    case popoverTitle
    case popoverGroup
    case popoverRow
    case popoverDetail
    case popoverSentence
    case pickerSection
    case pickerFooterName
    case pickerFooterShortcode
    case sheetTitle
    case sheetBody
    case sheetCardLabel
    case bannerTitle
    case prefsBannerText
    case bannerBody
    case bannerQuote
    case emptyTitle
    case emptyBody
    case pinsHeading
    case pinsEmptyTitle
    case pinsEmptyBody
    case fullPageHeadline
    case fullPageBody
    case prefsPaneTitle
    case prefsSectionTitle
    case prefsLeadTitle
    case prefsDescription
    case prefsBody
    case prefsHelp
    case prefsCaption
    case prefsLabel
    case prefsTileLabel
    case prefsNavRow
    case prefsNavAccount
    case prefsNavAccountDetail
    case setupTitle
    case setupBody
    case verificationInstruction
    case sasEmojiName
    case sasNumber
    case recoveryKey
    case viewSource

    package var style: TextStyle {
        switch self {
        case .senderName: TextStyle(15, .black, scaling: .transcript, lineHeight: 22.5)
        case .messageBody, .messageNotice, .composerText: TextStyle(15, .regular, scaling: .transcript, lineHeight: 22.5)
        case .messageEmote: TextStyle(15, .regular, slant: .italic, scaling: .transcript, lineHeight: 22.5)
        case .messageTime, .gutterTime, .reactionCountLabel: TextStyle(12, .regular, design: .monospacedDigits, scaling: .transcript)
        case .editedMark, .pinnedLabel, .lastReply, .threadDivider, .failureLine, .composerFillQuote:
            TextStyle(13, .regular, scaling: .transcript)
        case .replyContext: TextStyle(12.5, .regular, scaling: .transcript)
        case .replyQuote, .systemEvent, .fileName, .linkPreviewDescription: TextStyle(13, .regular, scaling: .transcript, lineHeight: 18)
        case .decryptionPlaceholder: TextStyle(15, .regular, slant: .italic, scaling: .transcript)
        case .mentionOther: TextStyle(15, .medium, scaling: .transcript)
        case .inlineCode: TextStyle(12, .regular, design: .monospaced, scaling: .transcript)
        case .fileCardTitle, .pollQuestion: TextStyle(15, .bold, scaling: .transcript)
        case .linkPreviewSite: TextStyle(12, .bold, scaling: .transcript)
        case .linkPreviewTitle: TextStyle(15, .bold, scaling: .transcript, lineHeight: 20.5)
        case .pollHint, .viewThread, .typingLine: TextStyle(12, .regular, scaling: .transcript)
        case .pollOption: TextStyle(15, .regular, scaling: .transcript)
        case .pollCount: TextStyle(12, .semibold, design: .monospacedDigits, scaling: .transcript)
        case .replyCount, .datePill: TextStyle(13, .bold, scaling: .transcript)
        case .reactionEmoji: TextStyle(13.5, .regular, scaling: .transcript)
        case .ownReactionCountLabel: TextStyle(12, .bold, design: .monospacedDigits, scaling: .transcript)
        case .receiptLine: TextStyle(12, .regular, scaling: .transcript, lineHeight: 18)
        case .newLabel: TextStyle(11.5, .bold, scaling: .transcript)
        case .composerReplyQuote: TextStyle(14, .regular, scaling: .transcript)
        case .returnHint: TextStyle(10.5, .regular, scaling: .transcript)
        case .introTitle: TextStyle(21, .black, lineHeight: 28)
        case .introPersonTitle, .pinsEmptyTitle: TextStyle(18, .bold)
        case .introButton, .peekTitle, .listEmptyTitle: TextStyle(15, .bold)
        case .roomIntroTitle: TextStyle(28, .black, lineHeight: 35)
        case .roomIntroSentence: TextStyle(17.6, .regular, lineHeight: 26.4)
        case .roomIntroName: TextStyle(17.6, .bold)
        case .headerTitle, .listScopeName: TextStyle(18, .black)
        case .headerTopic, .listFind, .listEmptyLine, .popoverRow, .sheetBody: TextStyle(13, .regular)
        case .threadTitle: TextStyle(15, .black)
        case .headerTab, .pickerSection, .sheetCardLabel, .bannerTitle: TextStyle(13, .bold)
        case .headerTabCount: TextStyle(13, .medium)
        case .jumpPill: TextStyle(13, .semibold)
        case .listScopeTopic, .healthLine: TextStyle(12.5, .regular)
        case .listSwitchLabel: TextStyle(12, .bold)
        case .listFindNothing: TextStyle(15, .regular)
        case .listHint: TextStyle(13, .regular, scaling: .list(small: 12, large: 15), lineHeight: 19.5)
        case .listRow, .listRowSelected, .listMoreRow: TextStyle(15, .regular, scaling: .list(small: 14, large: 17))
        case .listRowUnread: TextStyle(15, .black, scaling: .list(small: 14, large: 17))
        case .listRowSuffix: TextStyle(13, .regular, scaling: .list(small: 12, large: 15))
        case .listSection, .mentionsRowName: TextStyle(15, .bold, scaling: .list(small: 14, large: 17))
        case .listCount: TextStyle(11.5, .bold, design: .monospacedDigits, scaling: .list(small: 10.5, large: 13))
        case .listCountTile: TextStyle(11, .semibold, design: .monospacedDigits, scaling: .list(small: 10, large: 12.5))
        case .mentionsRowContext: TextStyle(12, .regular, scaling: .list(small: 11, large: 13.5))
        case .mentionsRowMessage: TextStyle(13, .regular, scaling: .list(small: 12, large: 15), lineHeight: 18)
        case .listEmptyBody, .bannerQuote: TextStyle(12.5, .regular, lineHeight: 17)
        case .railLabel: TextStyle(11, .bold)
        case .railBadge: TextStyle(10, .bold, design: .monospacedDigits)
        case .accountTileInitial: TextStyle(20, .heavy)
        case .popoverTitle: TextStyle(13.5, .semibold)
        case .popoverGroup: TextStyle(12.5, .semibold)
        case .popoverDetail, .sasEmojiName: TextStyle(12, .regular)
        case .popoverSentence, .bannerBody, .emptyBody, .prefsCaption: TextStyle(13, .regular, lineHeight: 18)
        case .pickerFooterName: TextStyle(14.4, .bold)
        case .pickerFooterShortcode: TextStyle(12.8, .regular)
        case .sheetTitle, .fullPageHeadline: TextStyle(22, .bold)
        case .prefsBannerText, .pinsEmptyBody, .fullPageBody, .prefsDescription, .prefsBody, .prefsHelp:
            TextStyle(15, .regular, lineHeight: 22)
        case .emptyTitle: TextStyle(17, .bold)
        case .pinsHeading: TextStyle(13, .bold, lineHeight: 18)
        case .prefsPaneTitle: TextStyle(22, .black, lineHeight: 28)
        case .prefsSectionTitle, .prefsLabel: TextStyle(15, .bold, lineHeight: 22)
        case .prefsLeadTitle: TextStyle(18, .bold, lineHeight: 24)
        case .prefsTileLabel: TextStyle(13, .bold, lineHeight: 19.5)
        case .prefsNavRow, .prefsNavAccount: TextStyle(15, .regular, lineHeight: 19.5)
        case .prefsNavAccountDetail: TextStyle(12, .regular, lineHeight: 16)
        case .setupTitle: TextStyle(48, .black, lineHeight: 52)
        case .setupBody: TextStyle(18, .regular, lineHeight: 26)
        case .verificationInstruction: TextStyle(14, .regular, lineHeight: 20)
        case .sasNumber: TextStyle(28, .semibold, design: .monospacedDigits)
        case .recoveryKey: TextStyle(15, .regular, design: .monospaced)
        case .viewSource: TextStyle(12, .regular, design: .monospaced)
        }
    }
}
