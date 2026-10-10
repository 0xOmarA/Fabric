package import FabricCore
package import FabricRichText

/// What the composer will send (ES 1.8.6).
nonisolated package enum ComposerMode: Sendable, Equatable {
    /// A new message in the main timeline.
    case new
    /// A reply, optionally inside a thread.
    case reply(to: EventId, ThreadSelection)
    /// An edit of an own message, loaded from its content; `mentions` are those its shown revision already makes,
    /// so the edit's outer `m.mentions` lists only the users it adds (spec "Edits of events with mentions").
    case edit(EventId, mentions: DocumentMentions)
    /// A new message in a thread.
    case thread(root: EventId)
}

/// What a draft asks for once its slash command is read (ES 1.8.6 rule 10): commands are recognised only at the
/// message start, and an unknown one is never sent as text without the user saying so.
nonisolated package enum ComposerIntent: Sendable, Equatable {
    /// Send a message of `msgtype` with this content.
    case message(TextMsgtype, RichDocument)
    /// A command the menus and room actions carry out (membership, state, join).
    case action(SlashAction)
    /// `/name` is not a command Fabric knows: ask whether to send the text as it is.
    case unknownCommand(String)
}

/// A slash command that is not a message.
nonisolated package enum SlashAction: Sendable, Equatable {
    /// `/myroomnick name`: the member's display name in this room.
    case roomNick(UserText)
    /// `/topic text`: the room's topic.
    case topic(UserText)
    /// `/invite @user`.
    case invite(UserId)
    /// `/join #room` or `/join !room`.
    case join(String)
    /// `/leave`.
    case leave
    /// `/ban @user reason`.
    case ban(UserId, reason: UserText)
    /// `/kick @user reason`.
    case kick(UserId, reason: UserText)
    /// A command whose argument is missing or not a valid identifier; the composer keeps the text.
    case invalidArgument(String)
}

/// Reads a draft's slash command (ES 1.8.6 rule 10).
///
/// A command is the first word of the draft's visible text when it starts with one `/`; `//text` sends `/text`
/// literally. `/me`, `/shrug`, `/plain` and `/spoiler` become messages; the room actions are handed to the window;
/// anything else is an unknown command.
nonisolated package enum SlashCommandParser {
    /// The shrug `/shrug` prepends.
    package static let shrug = "¯\\_(ツ)_/¯"

    /// What `draft` asks for.
    package static func intent(of draft: RichDocument) -> ComposerIntent {
        let visible = VisibleText.of(draft)
        guard visible.hasPrefix("/") else {
            return .message(.text, draft)
        }
        guard !visible.hasPrefix("//") else {
            return .message(.text, plain(String(visible.dropFirst())))
        }
        let name = String(visible.dropFirst().prefix { !$0.isWhitespace })
        let argument = String(visible.dropFirst(name.count + 1).drop { $0.isWhitespace })
        switch name {
        case "me": return .message(.emote, plain(argument))
        case "shrug": return .message(.text, plain(argument.isEmpty ? shrug : shrug + " " + argument))
        case "plain": return .message(.text, plain(argument))
        case "spoiler": return .message(.text, RichDocument(blocks: [.paragraph([.spoiler(.unstated, [.text(UserText(argument))])])]))
        case "myroomnick": return .action(argument.isEmpty ? .invalidArgument(name) : .roomNick(UserText(argument)))
        case "topic": return .action(.topic(UserText(argument)))
        case "invite": return .action(user(argument).map(SlashAction.invite) ?? .invalidArgument(name))
        case "join": return .action(argument.isEmpty ? .invalidArgument(name) : .join(argument))
        case "leave": return .action(.leave)
        case "ban", "kick": return .action(moderation(name, argument))
        default: return .unknownCommand(name)
        }
    }

    /// A one-paragraph document of `text`, read literally (no Markdown shortcuts apply).
    private static func plain(_ text: String) -> RichDocument {
        RichDocument(blocks: [.paragraph([.text(UserText(text))])])
    }

    /// The user an argument names, when it is a valid user ID.
    private static func user(_ argument: String) -> UserId? {
        try? UserId(String(argument.prefix { !$0.isWhitespace }))
    }

    /// A ban or kick of the user the argument starts with, the rest being the reason.
    private static func moderation(_ name: String, _ argument: String) -> SlashAction {
        guard let target = user(argument) else {
            return .invalidArgument(name)
        }
        let reason = UserText(String(argument.drop { !$0.isWhitespace }.drop { $0.isWhitespace }))
        return name == "ban" ? .ban(target, reason: reason) : .kick(target, reason: reason)
    }
}
