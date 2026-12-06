internal import AppKit
internal import FabricStrings

/// Shortcut commands dispatched by the focused composer.
nonisolated package enum ComposerShortcuts {
    /// Slack's Create Snippet chord, which owns no Fabric action.
    package static let unsupportedSnippetKey = MenuKeyEquivalent("\r", [.command, .shift])

    /// Commands for composing, including the Format menu.
    package static let commands: [ShortcutCommand] = ComposerFormat.allCases.filter(\.hasKey).map(command) + [
        upload, selectUp, selectDown, newLine, send, sendWithCommand, editLast, applyMarkdown,
        cancelEdit, cancelReply, indent, outdent, previousSuggestion, nextSuggestion, acceptSuggestion, dismissSuggestions,
    ] + ComposerControlCommand.allCases.map(\.shortcut) + pickerCommands + sheetCommands + [WindowShortcuts.pasteAsMarkdown]

    /// Parameterized category and tone commands share implementation with picker buttons.
    package static let pickerCommands: [ShortcutCommand] = ComposerPickerCommand.allCases.map(\.shortcut) + EmojiSection.allCases.map(\.shortcut) + EmojiSkinTone.allCases.map(\.shortcut)

    /// Composer commands available only while their sheet is open.
    package static let sheetCommands: [ShortcutCommand] = [applyLink, sendUnknownCommand, sendLongPaste, cancelPrompt, removeManagedPack, finishManagePacks]

    /// Apply the link sheet's address.
    package static let applyLink = sheetCommand("applyLink", .composerLinkApply)
    /// Confirm sending the unrecognized command as literal text.
    package static let sendUnknownCommand = sheetCommand("sendUnknownCommand", .composerSendAsText)
    /// Confirm sending a long paste as a file.
    package static let sendLongPaste = sheetCommand("sendLongPaste", .composerSendAsFile)
    /// Cancel the displayed composer prompt.
    package static let cancelPrompt = sheetCommand("cancelPrompt", .composerCancel)
    /// Remove the focused Manage Packs reference.
    package static let removeManagedPack = sheetCommand("removeManagedPack", .composerShortcutRemoveStickerPack)
    /// Close the Manage Packs sheet.
    package static let finishManagePacks = sheetCommand("finishManagePacks", .composerShortcutCloseStickerPacks)

    /// A sheet-specific command, independent of the text editor.
    private static func sheetCommand(_ id: String, _ title: L10nKey) -> ShortcutCommand {
        ShortcutCommand("composer.\(id)", title: title, keys: [], scope: .sheet, menu: .format)
    }

    /// Choose files for the active conversation.
    package static let upload = ShortcutCommand(
        "composer.upload", title: .composerAddFiles, keys: [MenuKeyEquivalent("o", [.command])],
        scope: .window, slackRows: [8], menu: .file)

    /// The message box's native upward selection.
    package static let selectUp = editingCommand("selectUp", .composerSelectUp, MenuKeyEquivalent(MenuKeyEquivalent.upArrow, [.shift]), row: 63)

    /// The message box's native downward selection.
    package static let selectDown = editingCommand("selectDown", .composerSelectDown, MenuKeyEquivalent(MenuKeyEquivalent.downArrow, [.shift]), row: 64)

    /// Insert a newline or follow the alternate Return preference.
    package static let newLine = ShortcutCommand(
        "composer.newLine", title: .composerInsertNewLine, keys: [MenuKeyEquivalent("\r", [.shift]), MenuKeyEquivalent("\r", [.option])],
        scope: .composer, slackRows: [65], menu: .format)

    /// Send through the composer's Return preference.
    package static let send = editingCommand("send", .composerSend, MenuKeyEquivalent("\r", []), row: 102)

    /// Send even when Return is set to insert a newline.
    package static let sendWithCommand = editingCommand("sendWithCommand", .composerSendWithCommand, MenuKeyEquivalent("\r", [.command]), row: 103)

    /// Edit the most recent own message from an empty composer.
    package static let editLast = ShortcutCommand(
        "composer.editLast", title: .key(.menuEditLastMessage),
        keys: [MenuKeyEquivalent(MenuKeyEquivalent.upArrow, []), MenuKeyEquivalent("e", [.command])],
        scope: .composer, slackRows: [101], action: .fabric(.editLastMessage, tag: 0), trace: .feature("Edits and edit history"))

    /// Interpret Markdown in the draft.
    package static let applyMarkdown = editingCommand("applyMarkdown", .composerApplyMarkdown, MenuKeyEquivalent("f", [.command, .shift]), row: 76)

    /// Close the inline edit.
    package static let cancelEdit = editingCommand("cancelEdit", .composerEditCancel)

    /// Close the active reply.
    package static let cancelReply = editingCommand("cancelReply", .composerCancelReply)

    /// Nest the active list item.
    package static let indent = editingCommand("indent", .composerIndentList)

    /// Move the active list item up one level.
    package static let outdent = editingCommand("outdent", .composerOutdentList)

    /// Move autocomplete selection up.
    package static let previousSuggestion = editingCommand("previousSuggestion", .composerPreviousSuggestion)

    /// Move autocomplete selection down.
    package static let nextSuggestion = editingCommand("nextSuggestion", .composerNextSuggestion)

    /// Insert the current autocomplete suggestion.
    package static let acceptSuggestion = editingCommand("acceptSuggestion", .composerAcceptSuggestion)

    /// Dismiss the autocomplete panel.
    package static let dismissSuggestions = editingCommand("dismissSuggestions", .composerDismissSuggestions)

    /// Actions owned by the focused text view. Formatting uses its normal Format menu selectors.
    package static let editingCommands: [ShortcutCommand] = [
        selectUp, selectDown, newLine, send, sendWithCommand, editLast, applyMarkdown, cancelEdit, cancelReply, indent, outdent,
        previousSuggestion, nextSuggestion, acceptSuggestion, dismissSuggestions,
    ]

    /// A text command with a menu entry when a modifier key is assigned.
    private static func editingCommand(_ id: String, _ title: L10nKey, _ key: MenuKeyEquivalent? = nil, row: Int? = nil) -> ShortcutCommand {
        ShortcutCommand(
            "composer.\(id)", title: title, keys: key.map { [$0] } ?? [], scope: .composer,
            slackRows: row.map { [$0] } ?? [], menu: .format)
    }

    /// The first assigned key as a human-readable hint, or empty when cleared.
    @MainActor
    package static func keyName(for command: ShortcutCommand) -> String {
        guard let key = ShortcutBindings.shared.keys(for: command).first else { return "" }
        if key.key == "\r" {
            if key.modifiers.isEmpty { return L10n.composerKeyReturn() }
            if key.modifiers == .shift { return L10n.composerKeyShiftReturn() }
            return String(key.description.dropLast()) + L10n.composerKeyReturn()
        }
        return key.display
    }

    /// The command for a format control.
    package static func command(for format: ComposerFormat) -> ShortcutCommand {
        switch format {
        case .bold:
            formatCommand("bold", .menuBold, .toggleComposerBold, MenuKeyEquivalent("b", [.command]), slackRow: 66)
        case .italic:
            formatCommand("italic", .menuItalic, .toggleComposerItalic, MenuKeyEquivalent("i", [.command]), slackRow: 67)
        case .underline:
            formatCommand("underline", .menuUnderline, .toggleComposerUnderline, MenuKeyEquivalent("u", [.command]), slackRow: 68)
        case .strikethrough:
            formatCommand("strikethrough", .menuStrikethrough, .toggleComposerStrikethrough, MenuKeyEquivalent("x", [.command, .shift]), slackRow: 69)
        case .link:
            formatCommand("link", .menuAddLink, .insertComposerLink, MenuKeyEquivalent("u", [.command, .shift]), slackRow: 70)
        case .inlineCode:
            formatCommand("inlineCode", .menuInlineCode, .toggleComposerInlineCode, MenuKeyEquivalent("c", [.command, .shift]), slackRow: 72)
        case .quote:
            formatCommand("quote", .menuQuote, .toggleComposerQuote, MenuKeyEquivalent("9", [.command, .shift]), slackRow: 71)
        case .bulletedList:
            formatCommand("bulletedList", .menuBulletedList, .toggleComposerBulletedList, MenuKeyEquivalent("8", [.command, .shift]), slackRow: 74)
        case .numberedList:
            formatCommand("numberedList", .menuNumberedList, .toggleComposerNumberedList, MenuKeyEquivalent("7", [.command, .shift]), slackRow: 75)
        case .codeBlock:
            formatCommand("codeBlock", .menuCodeBlock, .toggleComposerCodeBlock, MenuKeyEquivalent("c", [.command, .option, .shift]), slackRow: 73)
        case .divider:
            ShortcutCommand(
                "composer.divider", title: .key(.composerFormatDivider), keys: [], scope: .composer,
                action: .responderChain("insertComposerDivider:", tag: 0), trace: .feature("Text, emote, notice messages"))
        }
    }

    /// A formatting action sent to the composer in the responder chain.
    private static func formatCommand(
        _ id: String, _ title: L10nKey, _ action: FabricMenuAction, _ key: MenuKeyEquivalent, slackRow: Int
    ) -> ShortcutCommand {
        ShortcutCommand(
            "composer.\(id)", title: .key(title), keys: [key], scope: .composer, slackRows: [slackRow],
            action: .fabric(action, tag: 0), trace: .feature("Text, emote, notice messages"))
    }
}

/// The current formatting shortcuts used by the menu and composer.
extension ComposerFormat {
    /// Whether the format has a key and a place among the shortcuts; Slack's Divider has neither.
    nonisolated package var hasKey: Bool {
        self != .divider
    }

    /// The primary default, used by static audits of the shipped configuration.
    nonisolated package var keyEquivalent: MenuKeyEquivalent {
        ComposerShortcuts.command(for: self).defaultKeys.first ?? MenuKeyEquivalent("", [])
    }


}

/// Composer toolbar and context controls addressable by an assigned key.
nonisolated package enum ComposerControlCommand: String, CaseIterable, Sendable {
    /// Show or hide the formatting toolbar.
    case toggleFormatting
    /// Show hidden formatting actions.
    case moreFormatting
    /// Show hidden composer tools.
    case moreTools
    /// Open the emoji picker.
    case emoji
    /// Insert a mention trigger.
    case mention
    /// Open command suggestions.
    case slashCommands
    /// Open the attachment menu.
    case add
    /// Choose photos or videos.
    case photos
    /// Open the sticker picker.
    case stickers
    /// Review a location to send.
    case location
    /// Start writing a poll.
    case poll
    /// Remove the focused attachment chip.
    case removeAttachment
    /// Open the device review.
    case reviewDevices
    /// Show people from the trust notice.
    case showPeople
    /// Dismiss the trust notice.
    case dismissTrust
    /// Leave the poll editor.
    case cancelPoll
    /// Open the poll's Options menu.
    case pollOptions
    /// Show votes while the poll is open.
    case pollDisclosed
    /// Show votes after the poll closes.
    case pollUndisclosed
    /// Toggle multiple poll answers.
    case pollMultipleAnswers
    /// Remove the focused poll choice.
    case removePollChoice
    /// Send the ready poll.
    case sendPoll

    /// This control's assignable command.
    package var shortcut: ShortcutCommand {
        ShortcutCommand("composer.\(rawValue)", title: title, keys: [], scope: .composer, menu: .format)
    }

    /// The same localized name as the control.
    private var title: L10nKey {
        switch self {
        case .toggleFormatting: .composerFormatting
        case .moreFormatting: .composerMoreFormatting
        case .moreTools: .composerMoreTools
        case .emoji: .composerEmoji
        case .mention: .composerMention
        case .slashCommands: .composerCommands
        case .add: .composerAdd
        case .photos: .composerAddPhotos
        case .stickers: .composerAddStickers
        case .location: .composerAddLocation
        case .poll: .composerAddPoll
        case .removeAttachment: .composerRemoveAttachment
        case .reviewDevices: .timelineFixReviewDevices
        case .showPeople: .composerTrustShowPeople
        case .dismissTrust: .composerTrustClose
        case .cancelPoll: .pollEditorCancel
        case .pollOptions: .pollEditorOptions
        case .pollDisclosed: .pollEditorDisclosed
        case .pollUndisclosed: .pollEditorUndisclosed
        case .pollMultipleAnswers: .pollEditorMultipleAnswers
        case .removePollChoice: .pollEditorRemoveChoice
        case .sendPoll: .composerShortcutSendPoll
        }
    }
}

/// Commands whose destination is a composer picker.
nonisolated package enum ComposerPickerCommand: String, CaseIterable, Sendable {
    /// Focus emoji search.
    case searchEmoji
    /// Move emoji selection up.
    case emojiUp
    /// Move emoji selection down.
    case emojiDown
    /// Move emoji selection left.
    case emojiLeft
    /// Move emoji selection right.
    case emojiRight
    /// Insert the highlighted emoji.
    case chooseEmoji
    /// Show emoji skin tones.
    case emojiTones
    /// Close the emoji picker.
    case closeEmoji
    /// Focus sticker search.
    case searchStickers
    /// Open recent stickers.
    case recentStickers
    /// Open the next sticker pack.
    case nextStickerPack
    /// Open the previous sticker pack.
    case previousStickerPack
    /// Move sticker selection up.
    case stickerUp
    /// Move sticker selection down.
    case stickerDown
    /// Move sticker selection left.
    case stickerLeft
    /// Move sticker selection right.
    case stickerRight
    /// Send the highlighted sticker.
    case chooseSticker
    /// Toggle the current pack's use in all conversations.
    case useStickerPackEverywhere
    /// Manage the available sticker packs.
    case manageStickerPacks
    /// Toggle the sticker encryption details.
    case stickerEncryptionDetails
    /// Close the sticker picker.
    case closeStickers

    /// The registered action with a stable identifier and no default keys.
    package var shortcut: ShortcutCommand {
        ShortcutCommand("composer.\(rawValue)", title: title, keys: [], scope: .composer, menu: .format)
    }

    /// The visible action name.
    private var title: L10nKey {
        switch self {
        case .searchEmoji: .emojiPickerSearch
        case .emojiUp: .composerShortcutEmojiUp
        case .emojiDown: .composerShortcutEmojiDown
        case .emojiLeft: .composerShortcutEmojiLeft
        case .emojiRight: .composerShortcutEmojiRight
        case .chooseEmoji: .composerShortcutChooseEmoji
        case .emojiTones: .emojiPickerSkinTone
        case .closeEmoji: .composerShortcutCloseEmoji
        case .searchStickers: .stickerPickerSearch
        case .recentStickers: .stickerPickerRecents
        case .nextStickerPack: .composerShortcutNextStickerPack
        case .previousStickerPack: .composerShortcutPreviousStickerPack
        case .stickerUp: .composerShortcutStickerUp
        case .stickerDown: .composerShortcutStickerDown
        case .stickerLeft: .composerShortcutStickerLeft
        case .stickerRight: .composerShortcutStickerRight
        case .chooseSticker: .composerShortcutChooseSticker
        case .useStickerPackEverywhere: .stickerPickerUseEverywhere
        case .manageStickerPacks: .stickerPickerManagePacks
        case .stickerEncryptionDetails: .stickerPickerUnencryptedHelp
        case .closeStickers: .composerShortcutCloseStickers
        }
    }
}

extension EmojiSection {
    /// The assignable keyboard command for this category tab.
    nonisolated package var shortcut: ShortcutCommand {
        let title: L10nKey
        switch self {
        case .smileysAndPeople: title = .emojiSectionSmileysPeople
        case .nature: title = .emojiSectionNature
        case .foodAndDrink: title = .emojiSectionFoodDrink
        case .travelAndPlaces: title = .emojiSectionTravelPlaces
        case .activity: title = .emojiSectionActivity
        case .objects: title = .emojiSectionObjects
        case .symbols: title = .emojiSectionSymbols
        case .flags: title = .emojiSectionFlags
        }
        return ShortcutCommand("composer.emojiCategory.\(self)", title: title, keys: [], scope: .composer, menu: .format)
    }
}

extension EmojiSkinTone {
    /// The assignable keyboard command for this skin tone.
    nonisolated package var shortcut: ShortcutCommand {
        let title: L10nKey
        switch self {
        case .none: title = .emojiToneDefault
        case .light: title = .emojiToneLight
        case .mediumLight: title = .emojiToneMediumLight
        case .medium: title = .emojiToneMedium
        case .mediumDark: title = .emojiToneMediumDark
        case .dark: title = .emojiToneDark
        }
        return ShortcutCommand("composer.emojiTone.\(self)", title: title, keys: [], scope: .composer, menu: .format)
    }
}


extension MenuKeyEquivalent {
    /// Typing, cursor movement and editing chords the composer leaves with AppKit.
    var isNativeTextEditingKey: Bool {
        guard key.unicodeScalars.count == 1, let scalar = key.unicodeScalars.first else { return false }
        let printable = scalar.value < UInt32(NSUpArrowFunctionKey) && !CharacterSet.controlCharacters.contains(scalar)
        if printable && (modifiers == .shift || modifiers == .option || modifiers == [.shift, .option]) { return true }
        switch scalar.value {
        case UInt32(NSBackspaceCharacter), UInt32(NSDeleteCharacter):
            return [.option, .command, .control, [.control, .option]].contains(modifiers)
        case UInt32(NSDeleteFunctionKey), 0x1B: return modifiers == .option
        case UInt32(NSUpArrowFunctionKey)...UInt32(NSRightArrowFunctionKey): return !modifiers.isEmpty
        case UInt32(NSHomeFunctionKey), UInt32(NSEndFunctionKey): return modifiers == .shift
        case UInt32(NSPageUpFunctionKey), UInt32(NSPageDownFunctionKey): return modifiers == .shift || modifiers == .option
        case 0x0D, 0x0A, UInt32(NSEnterCharacter): return [.shift, .option, .control].contains(modifiers)
        case UInt32(NSTabCharacter), UInt32(NSBackTabCharacter):
            return [.shift, .option, .control, [.control, .shift]].contains(modifiers)
        default: break
        }
        if modifiers == .control && ["a", "b", "d", "e", "f", "h", "k", "l", "n", "o", "p", "t", "u", "v", "y", "'", "/"].contains(key) { return true }
        if modifiers == [.control, .shift] && ["a", "b", "e", "f", "n", "p", "v", "'", "\""].contains(key) { return true }
        if modifiers == [.control, .option] || modifiers == [.control, .option, .shift] { return key == "b" || key == "f" }
        if modifiers == .command && [".", "a", "c", "v", "x", "z"].contains(key) { return true }
        return (key == "z" && modifiers == [.command, .shift]) || (key == "v" && modifiers == [.command, .option, .shift])
    }
}
