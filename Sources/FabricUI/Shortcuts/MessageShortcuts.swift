internal import FabricStrings

/// Commands of the focused message, the transcript, and the open conversation.
nonisolated package enum MessageShortcuts {
    /// Copy follows AppKit's ordinary Copy when the focused responder is a text view.
    package static let copy = rowCommand(.copy, keys: [MenuKeyEquivalent("c", [.command])], slackRows: [125])
    /// Copy the selected message's permalink.
    package static let copyLink = rowCommand(.copyLink, keys: [MenuKeyEquivalent("l", [])], slackRows: [126])
    /// Edit the selected own message.
    package static let edit = rowCommand(.edit, keys: [MenuKeyEquivalent("e", [])], slackRows: [54])
    /// Ask before removing the selected own message.
    package static let delete = rowCommand(.delete, keys: [MenuKeyEquivalent("\u{7f}", []), MenuKeyEquivalent("\u{8}", [])], slackRows: [55])
    /// Open the selected message's thread.
    package static let thread = rowCommand(.replyInThread, keys: [MenuKeyEquivalent("t", []), MenuKeyEquivalent("\u{f703}", [])], slackRows: [56])
    /// Forward the selected message.
    package static let forward = rowCommand(.forward, keys: [MenuKeyEquivalent("f", [])], slackRows: [57])
    /// Pin or unpin the selected message according to the room's current pin list.
    package static let pin = rowCommand(.pin, title: .shortcutMessageTogglePin, keys: [MenuKeyEquivalent("p", [])], slackRows: [58])
    /// React to the selected message. macOS owns Command-Shift-backtick for backwards window cycling.
    package static let react = rowCommand(
        .react, keys: [MenuKeyEquivalent("r", [])] + ["#", "\\", "_", "¡", "à", "、"].map { MenuKeyEquivalent($0, [.command, .shift]) },
        slackRows: [11, 62])

    /// Row actions with their keys, including actions whose default assignment is empty.
    package static let rowCommands: [TimelineRowAction: ShortcutCommand] = Dictionary(
        uniqueKeysWithValues: TimelineRowAction.allCases.filter { $0 != .unpin }.map { action in
            /// The command registered for this row action.
            let command: ShortcutCommand
            switch action {
            case .copy: command = copy
            case .copyLink: command = copyLink
            case .edit: command = edit
            case .delete: command = delete
            case .replyInThread: command = thread
            case .forward: command = forward
            case .pin: command = pin
            case .react: command = react
            default: command = rowCommand(action)
            }
            return (action, command)
        })

    /// The registered command for a menu item, including its current pin direction.
    package static func command(for action: TimelineRowAction) -> ShortcutCommand? {
        rowCommands[action == .unpin ? .pin : action]
    }

    /// Mark every unread conversation on the selected account read, after confirmation.
    package static let markAllRead = ShortcutCommand(
        "message.markAllRead", title: .sidebarMarkAllAsRead, keys: [MenuKeyEquivalent("\u{1b}", [.shift])],
        scope: .window, slackRows: [40], menu: .conversation)

    /// Whether to mark the shown conversation read while the transcript owns Escape.
    package static let markRead = ShortcutCommand(
        "message.markRead", title: .menuMarkAsRead, keys: [MenuKeyEquivalent("\u{1b}", [])], scope: .windowOutsideComposer,
        slackRows: [39], menu: .conversation)

    /// Mark the shown conversation unread.
    package static let markUnread = ShortcutCommand("message.markUnread", title: .menuMarkAsUnread, keys: [], scope: .window, menu: .conversation)

    /// Jump to the room's first unread event.
    package static let jumpToFirstUnread = ShortcutCommand(
        "window.jumpToFirstUnread", title: .key(.menuJumpToFirstUnread), keys: [MenuKeyEquivalent("j", [.command])],
        slackRows: [22], action: .fabric(.jumpToFirstUnread, tag: 0), trace: .feature("Read marker"))

    /// Edit the empty composer's last own message, with the existing menu equivalent as an alternate.
    package static let editLast = ShortcutCommand(
        "message.editLast", title: .key(.menuEditLastMessage), keys: [MenuKeyEquivalent(MenuKeyEquivalent.upArrow, []), MenuKeyEquivalent("e", [.command])],
        scope: .composer, action: .fabric(.editLastMessage, tag: 0), trace: .feature("Edits and edit history"))

    /// Go back to the main conversation from the focused thread transcript.
    package static let closeThread = ShortcutCommand(
        "message.closeThread", title: .threadCardClose, keys: [MenuKeyEquivalent("\u{f702}", [])], scope: .thread, menu: .conversation)

    /// The commands published by this scope.
    package static let commands = TimelineRowAction.allCases.compactMap { rowCommands[$0] }
        + [markRead, markAllRead, markUnread, jumpToFirstUnread, editLast, closeThread] + MessageListCommand.allCases.map(\.shortcut)

    /// Builds a command that goes through the row action's availability and existing handler.
    private static func rowCommand(
        _ action: TimelineRowAction, title: L10nKey? = nil, keys: [MenuKeyEquivalent] = [], slackRows: [Int] = []
    ) -> ShortcutCommand {
        ShortcutCommand(
            "message.\(action)", title: title ?? action.titleKey, keys: keys, scope: .message, slackRows: slackRows, menu: .conversation)
    }
}

/// Keyboard and button actions owned by the focused transcript or the message it selects.
nonisolated package enum MessageListCommand: String, CaseIterable, Sendable {
    /// Focus the preceding message.
    case previous
    /// Focus the following message.
    case next
    /// Focus a message about one screen earlier.
    case pageUp
    /// Focus a message about one screen later.
    case pageDown
    /// Focus the oldest loaded message.
    case oldest
    /// Focus the newest loaded message.
    case newest
    /// Focus the first message under the previous day divider.
    case previousDay
    /// Focus the first message under the next day divider.
    case nextDay
    /// Scroll through the message list.
    case scroll
    /// Open the focused message's context menu.
    case more
    /// Toggle the first quick reaction the hover bar offers.
    case firstReaction
    /// Toggle the second quick reaction the hover bar offers.
    case secondReaction
    /// Toggle the third quick reaction the hover bar offers.
    case thirdReaction
    /// Jump to the message being replied to.
    case original
    /// Reveal the focused message's spoilers.
    case revealSpoiler
    /// Play the focused picture once.
    case play
    /// Go to the separately drawn newest timeline window.
    case jumpLatest
    /// Go to the unread line.
    case jumpUnread
    /// Jump to the nearest unread mention above the viewport.
    case jumpMention
    /// Retry loading the message being opened.
    case retryJump
    /// Move the transcript window earlier.
    case olderWindow
    /// Move the transcript window later.
    case newerWindow

    /// Open the sender's profile.
    case profile
    /// Open the message's link when it offers one link.
    case openLink
    /// Copy the address when the message offers one link.
    case copyAddress
    /// Open a message's only preview.
    case openPreview
    /// Hide a message's only preview.
    case hidePreview
    /// Open the picture when the message offers one preview with a picture.
    case previewPicture
    /// Load or retry the media shown on a message's tile.
    case retryMedia
    /// Focus the controls of the message's poll.
    case focusPoll
    /// Open the message's See By list.
    case seenBy

    /// The default navigation keys that can enter a transcript before a message has been selected.
    static let entryCommands: [Self] = [.previous, .next, .pageUp, .pageDown, .oldest, .newest, .previousDay, .nextDay, .scroll]

    /// The localized command and its default keys.
    var shortcut: ShortcutCommand {
        let title: L10nKey
        let keys: [MenuKeyEquivalent]
        switch self {
        case .previous: (title, keys) = (.shortcutMessagePrevious, [MenuKeyEquivalent(MenuKeyEquivalent.upArrow, [])])
        case .next: (title, keys) = (.shortcutMessageNext, [MenuKeyEquivalent(MenuKeyEquivalent.downArrow, [])])
        case .pageUp: (title, keys) = (.shortcutMessagePageUp, [MenuKeyEquivalent(MenuKeyEquivalent.pageUp, [])])
        case .pageDown: (title, keys) = (.shortcutMessagePageDown, [MenuKeyEquivalent("\u{f72d}", [])])
        case .oldest: (title, keys) = (.shortcutMessageOldest, [MenuKeyEquivalent("\u{f729}", [])])
        case .newest: (title, keys) = (.shortcutMessageNewest, [MenuKeyEquivalent("\u{f72b}", [])])
        case .previousDay: (title, keys) = (.shortcutMessagePreviousDay, [MenuKeyEquivalent(MenuKeyEquivalent.pageUp, [.shift])])
        case .nextDay: (title, keys) = (.shortcutMessageNextDay, [MenuKeyEquivalent("\u{f72d}", [.shift])])
        case .scroll: (title, keys) = (.shortcutMessageScroll, [MenuKeyEquivalent(" ", [])])
        case .more: (title, keys) = (.shortcutMessageMore, [])
        case .firstReaction: (title, keys) = (.shortcutMessageFirstReaction, [])
        case .secondReaction: (title, keys) = (.shortcutMessageSecondReaction, [])
        case .thirdReaction: (title, keys) = (.shortcutMessageThirdReaction, [])
        case .original: (title, keys) = (.actionsShowOriginal, [])
        case .revealSpoiler: (title, keys) = (.a11yRevealSpoiler, [])
        case .play: (title, keys) = (.mediaTilePlay, [])
        case .jumpLatest: (title, keys) = (.menuJumpToLatest, [])
        case .jumpUnread: (title, keys) = (.shortcutMessageJumpUnread, [])
        case .jumpMention: (title, keys) = (.shortcutMessageJumpMention, [])
        case .retryJump: (title, keys) = (.timelineJumpTryAgain, [])
        case .olderWindow: (title, keys) = (.timelineShowOlderMessages, [])
        case .newerWindow: (title, keys) = (.timelineShowNewerMessages, [])
        case .profile: (title, keys) = (.actionsShowProfile, [])
        case .openLink: (title, keys) = (.actionOpenLink, [])
        case .copyAddress: (title, keys) = (.actionCopyLinkAddress, [])
        case .openPreview: (title, keys) = (.shortcutMessageOpenPreview, [])
        case .hidePreview: (title, keys) = (.linkPreviewHide, [])
        case .previewPicture: (title, keys) = (.actionOpenPicture, [])
        case .retryMedia: (title, keys) = (.shortcutMessageRetryMedia, [])
        case .focusPoll: (title, keys) = (.shortcutMessageFocusPoll, [])
        case .seenBy: (title, keys) = (.actionsMenuSeenByReading, [])
        }
        return ShortcutCommand("message.list.\(rawValue)", title: title, keys: keys, scope: .message, menu: .conversation)
    }
}
