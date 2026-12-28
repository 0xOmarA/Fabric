package import FabricCore
package import FabricRichText
package import FabricSync

/// What the composer will send (ES 1.8.6).
nonisolated package enum ComposerMode: Sendable, Equatable {
    /// A new message in the main timeline.
    case new
    /// A reply, optionally inside a thread.
    case reply(to: EventId, ThreadSelection)
    /// An edit of an own message, loaded from its content; `mentions` are those its shown revision already makes,
    /// so the edit's outer `m.mentions` lists only the users it adds (spec "Edits of events with mentions").
    /// A pending target can be corrected once its original command has been recorded.
    case edit(SendTarget, mentions: DocumentMentions)

    package static func edit(_ event: EventId?, mentions: DocumentMentions) -> Self {
        .edit(event.map(SendTarget.event) ?? .none, mentions: mentions)
    }

    package var awaitsRecording: Bool {
        if case .edit(.none, _) = self { return true }
        return false
    }
    /// A new message in a thread.
    case thread(root: EventId)

    /// Where a message sent in this mode goes and what it answers; an edit replaces a message instead and has none.
    package var placement: MessagePlacement? {
        switch self {
        case .new: .main
        case .thread(let root): .thread(root: root)
        case .reply(let target, let thread): .reply(to: target, thread)
        case .edit: nil
        }
    }
}

/// A received action or notice keeps its message type when a word is edited. A leading slash already
/// present in a message is literal content, including a command the sender originally escaped.
nonisolated package struct ComposerEditOriginal: Sendable, Equatable {
    /// The type of the effective Matrix message.
    package let kind: TextMsgtype
    /// Its original plain body, which may contain editable Markdown.
    package let body: UserText?
    /// A literal slash word already present before the edit.
    private let slashWord: String?

    /// Captures the shown revision once when the editor opens.
    package init(kind: TextMsgtype, body: UserText?, document: RichDocument) {
        self.kind = kind
        self.body = body
        slashWord = Self.leadingCommand(in: document)
    }

    /// An explicit, newly typed command still uses the composer's ordinary command handling.
    func keepsMessageKind(for draft: RichDocument) -> Bool {
        guard let command = Self.leadingCommand(in: draft) else { return true }
        return command == slashWord
    }

    /// The visible first word when it starts with a slash.
    private static func leadingCommand(in document: RichDocument) -> String? {
        SlashCommandParser.commandWord(in: document)
    }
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
    case join(JoinTarget)
    /// `/leave`.
    case leave
    /// `/ban @user reason`.
    case ban(UserId, reason: UserText)
    /// `/kick @user reason`.
    case kick(UserId, reason: UserText)
    /// `/unban @user reason`: the banned member may join again.
    case unban(UserId, reason: UserText)
    /// A command whose argument is missing or not a valid identifier; the composer keeps the text.
    case invalidArgument(String)
}

/// What `/join` names (ES 1.8.6 rule 10): the composer reads the target, so only a valid one reaches the window.
nonisolated package enum JoinTarget: Sendable, Equatable {
    /// A room address, which the server resolves before the join.
    case alias(RoomAlias)
    /// A room ID, joined directly.
    case room(RoomId)
}

/// Reads a draft's slash command (ES 1.8.6 rule 10).
///
/// A command starts a plain paragraph. A slash in a quote, code sample or link is literal. `//text` sends `/text`
/// literally. `/me`, `/shrug`, `/plain` and `/spoiler` become messages; the room actions are handed to the window;
/// anything else is an unknown command.
nonisolated package enum SlashCommandParser {
    /// The shrug `/shrug` prepends.
    package static let shrug = "¯\\_(ツ)_/¯"

    /// Inspect the authored text before flattening the document. Formatting
    /// a command as an example must never make it an instruction to the room.
    fileprivate static func commandWord(in draft: RichDocument) -> String? {
        guard case .paragraph(let line) = draft.blocks.first, case .text(let first) = line.first else { return nil }
        let text = first.revealForDisplay()
        guard text.hasPrefix("/") else { return nil }
        let word = text.prefix { !$0.isWhitespace }
        // A command name cannot continue into a formatted span.
        if word.endIndex == text.endIndex, line.count > 1, line[1] != .lineBreak, !text.hasPrefix("//") { return nil }
        return String(word)
    }

    /// What `draft` asks for.
    package static func intent(of draft: RichDocument) -> ComposerIntent {
        guard let word = commandWord(in: draft) else { return .message(.text, draft) }
        if word.hasPrefix("//") { return .message(.text, replacing("/", in: draft)) }
        let name = String(word.dropFirst())
        if name == "me" { return .message(.emote, replacing(word, in: draft)) }
        if name == "shrug" { return .message(.text, replacing(word, in: draft, with: shrug)) }
        let argument = String(VisibleText.of(draft).dropFirst(word.count).drop { $0.isWhitespace })
        switch name {
        case "plain": return .message(.text, plain(argument))
        case "spoiler": return .message(.text, RichDocument(blocks: [.paragraph([.spoiler(.unstated, [.text(UserText(argument))])])]))
        case "myroomnick": return .action(argument.isEmpty ? .invalidArgument(name) : .roomNick(UserText(argument)))
        case "topic": return .action(.topic(UserText(argument)))
        case "invite": return .action(user(argument).map(SlashAction.invite) ?? .invalidArgument(name))
        case "join": return .action(joinTarget(argument).map(SlashAction.join) ?? .invalidArgument(name))
        case "leave": return .action(.leave)
        case "ban", "kick", "unban": return .action(moderation(name, argument))
        default: return .unknownCommand(name)
        }
    }

    /// Remove just the command and its separator, keeping real mention targets,
    /// styles, links and later paragraphs in the message.
    private static func replacing(_ command: String, in draft: RichDocument, with prefix: String = "") -> RichDocument {
        guard case .paragraph(let line) = draft.blocks.first, case .text(let first) = line.first else { return draft }
        var tail = line.dropFirst()
        let rest = first.revealForDisplay().dropFirst(command.count).drop { $0.isWhitespace }
        if rest.isEmpty { tail = tail.drop { $0 == .lineBreak } }
        let space = !prefix.isEmpty && (!rest.isEmpty || !tail.isEmpty) ? " " : ""
        let start = prefix + space + rest
        let lead: [RichInline] = start.isEmpty ? [] : [.text(UserText(start))]
        let blocks = draft.blocks.dropFirst()
        if lead.isEmpty && tail.isEmpty && !blocks.isEmpty { return RichDocument(blocks: Array(blocks)) }
        return RichDocument(blocks: [.paragraph(lead + tail)] + blocks)
    }

    /// Whether `visible`, a draft's visible text, is a `/kick`, `/ban` or `/unban` with a reason typed after the person
    /// it names: the reason goes into the membership event, which is never encrypted (DC 9.4), so the strip under the
    /// composer says so in an encrypted conversation (DESIGN 3.11.11).
    package static func carriesModerationReason(_ visible: String) -> Bool {
        guard visible.hasPrefix("/"), !visible.hasPrefix("//") else {
            return false
        }
        let name = visible.dropFirst().prefix { !$0.isWhitespace }
        guard ["ban", "kick", "unban"].contains(String(name)) else {
            return false
        }
        let argument = visible.dropFirst(name.count + 1).drop { $0.isWhitespace }
        return !argument.drop { !$0.isWhitespace }.drop { $0.isWhitespace }.isEmpty
    }

    /// A one-paragraph document of `text`, read literally (no Markdown shortcuts apply).
    private static func plain(_ text: String) -> RichDocument {
        RichDocument(blocks: [.paragraph([.text(UserText(text))])])
    }

    /// The user an argument names, when it is a valid user ID.
    private static func user(_ argument: String) -> UserId? {
        try? UserId(String(argument.prefix { !$0.isWhitespace }))
    }

    /// The room the argument's first word names, when it is a valid room address or room ID: anything else is an
    /// invalid argument the composer keeps, so a mistyped target is corrected in place rather than typed again.
    private static func joinTarget(_ argument: String) -> JoinTarget? {
        let word = String(argument.prefix { !$0.isWhitespace })
        do throws(IdentifierError) {
            switch word.first {
            case "#": return .alias(try RoomAlias(word))
            case "!": return .room(try RoomId(word))
            default: return nil
            }
        } catch {
            return nil
        }
    }

    /// A ban, kick or unban of the user the argument starts with, the rest being the reason.
    private static func moderation(_ name: String, _ argument: String) -> SlashAction {
        guard let target = user(argument) else {
            return .invalidArgument(name)
        }
        let reason = UserText(String(argument.drop { !$0.isWhitespace }.drop { $0.isWhitespace }))
        switch name {
        case "ban": return .ban(target, reason: reason)
        case "unban": return .unban(target, reason: reason)
        default: return .kick(target, reason: reason)
        }
    }
}
