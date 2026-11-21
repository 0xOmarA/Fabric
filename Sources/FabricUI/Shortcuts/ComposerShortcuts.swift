package import AppKit
internal import FabricStrings

/// Shortcut commands dispatched by the focused composer.
nonisolated package enum ComposerShortcuts {
    /// Commands for composing, including the Format menu.
    package static let commands = ComposerFormat.allCases.map(command) + [
        upload, selectUp, selectDown, newLine, send, sendWithCommand, editLast, applyMarkdown,
        cancelEdit, cancelReply, indent, outdent, previousSuggestion, nextSuggestion, acceptSuggestion, dismissSuggestions,
    ] + ComposerControlCommand.allCases.map(\.shortcut)

    /// Choose files for the active conversation.
    package static let upload = ShortcutCommand(
        "composer.upload", title: .composerAddFiles, keys: [MenuKeyEquivalent("o", [.command])],
        scope: .window, slackRows: [8], menu: .file)

    /// The message box's native upward selection.
    package static let selectUp = editingCommand("selectUp", .composerSelectUp, MenuKeyEquivalent(MenuKeyEquivalent.upArrow, [.shift]), row: 63)

    /// The message box's native downward selection.
    package static let selectDown = editingCommand("selectDown", .composerSelectDown, MenuKeyEquivalent(MenuKeyEquivalent.downArrow, [.shift]), row: 64)

    /// Insert a newline or follow the alternate Return preference.
    package static let newLine = editingCommand("newLine", .composerInsertNewLine, MenuKeyEquivalent("\r", [.shift]), row: 65)

    /// Send through the composer's Return preference.
    package static let send = editingCommand("send", .composerSend, MenuKeyEquivalent("\r", []), row: 102)

    /// Send even when Return is set to insert a newline.
    package static let sendWithCommand = editingCommand("sendWithCommand", .composerSendWithCommand, MenuKeyEquivalent("\r", [.command]), row: 103)

    /// Edit the most recent own message from an empty composer.
    package static let editLast = editingCommand("editLast", .menuEditLastMessage, MenuKeyEquivalent(MenuKeyEquivalent.upArrow, []), row: 101)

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
    package static let editingCommands = [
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
            return key.description.dropLast() + L10n.composerKeyReturn()
        }
        return key.description.uppercased()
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
    /// The primary default, used by static audits of the shipped configuration.
    nonisolated package var keyEquivalent: MenuKeyEquivalent {
        ComposerShortcuts.command(for: self).defaultKeys.first ?? MenuKeyEquivalent("", [])
    }

    /// The focused composer's command matching the current assignment.
    @MainActor
    package init?(keyEvent: NSEvent) {
        guard let format = Self.allCases.first(where: { format in
            ShortcutBindings.shared.keys(for: ComposerShortcuts.command(for: format)).contains { $0.matches(keyEvent) }
        }) else { return nil }
        self = format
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
        }
    }
}
