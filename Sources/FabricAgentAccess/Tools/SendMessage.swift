internal import FabricAccount
internal import FabricCore
internal import FabricJSON
internal import FabricMCP
internal import FabricRichText
internal import FabricStore
internal import FabricSync
internal import FabricWork

/// `send_message` (agent access 15.6): sends Markdown into a joined conversation as the composer would. The text becomes
/// a document through `AgentMarkdown` (the "Paste as Formatted Markdown" subset, with the full Matrix ID of a current
/// member as that member's pill, so `m.mentions` names exactly them and `@room` stays text), and the send command
/// through the composer's own `ComposerContent` with the reply, thread or thread-reply relation `reply_to` and
/// `thread_root` ask for, on the room's lane; the owner's encryption encrypts it in an encrypted room, and the app,
/// when open, shows it as an ordinary pending bubble. The operation succeeds once the outgoing row is `sent` and can be
/// withdrawn with `cancel_operation` while queued (`sync.cancelOutgoing`).
///
/// Refusals before anything is planned: a reply or thread target outside this conversation is `event_not_found`, a
/// replaced room `not_permitted_in_conversation` with the fact `room:replaced`, and a document that shows nothing once
/// the Markdown is read `invalid_argument` naming `markdown`.
enum SendMessage: CommandTool {
    /// The conversation, the text and where it goes.
    struct Input: ToolInput {
        /// The account; optional with one granted account.
        let account: AccountRef?
        /// The conversation.
        let conversation: ConversationRef
        /// The message as Markdown.
        let markdown: MessageText
        /// The message this one replies to.
        let replyTo: EventId?
        /// The thread this message is posted in.
        let threadRoot: EventId?
        /// How the message is sent.
        let style: MessageStyle

        /// The shape.
        static let shape = ObjectShape(
            Input.init(account:conversation:markdown:replyTo:threadRoot:style:), .account(\.account), .conversation(\.conversation),
            Field("markdown", \.markdown, doc: "The message, as Markdown, 1 to 32,000 characters.", rule: .length(1...32_000)),
            Field("reply_to", \.replyTo, doc: "The ID of a message in this conversation to reply to."),
            Field("thread_root", \.threadRoot, doc: "The ID of a thread's root message in this conversation, to post in that thread."),
            Field("style", \.style, doc: "text (the default), notice for automated messages, or emote.", default: MessageStyle.text))
    }

    /// The conversation and the sent event.
    struct Outcome: ToolOutput, Hashable {
        /// The conversation.
        let conversation: RoomId
        /// The event the message became.
        let eventId: EventId
        /// A link to the message, the window's Copy Link's.
        let link: PermalinkText?

        /// The shape.
        static let shape = ObjectShape(
            Outcome.init(conversation:eventId:link:), Field("conversation", \.conversation, doc: "The conversation."),
            Field("event_id", \.eventId, doc: "The event the server accepted."), Field("link", \.link, doc: "A matrix.to link to the message, as Fabric's Copy Link writes it; get_message reads it back. Absent when the message's or the conversation's ID is not well formed."))
    }

    /// The wire name.
    static let name: ToolName = "send_message"
    /// The title.
    static let title: StaticString = "Send Message"
    /// What the model reads.
    static let description: ToolDescription =
        "Send a message to a conversation as the user. Text is Markdown; mention a member by writing their full Matrix ID. Set reply_to to reply to a message, thread_root to post in a thread, style to notice for automated messages. Fabric encrypts it in encrypted conversations. Returns an operation: state succeeded means the server accepted the message. Pass the same client_request_id when retrying, so it is never sent twice."
    /// Read and Send.
    static let scope = ScopeRule<Input>.readAndSend
    /// A message.
    static let actionClass = ActionClass.converse
    /// It adds an event.
    static let effect = ToolEffect.command(.adds)
    /// The message.
    static let othersSee: Set<VisibleEffect> = [.sendsMessage]
    /// The account may send text, has joined, and may send `m.room.message`. Replying and posting in a thread are
    /// offered exactly where text is (ES 1.4.7 gives `reply` and `replyInThread` the rules of `sendText`), and a gate's
    /// condition must name an input field (5.6), so the text action stands for all three. The type is a fixed valid
    /// literal; were it refused, no room would hold the gate, so the tool fails closed rather than trapping.
    static var gate: ToolGate<Input> {
        guard let message = try? ComposerContent.messageType() else {
            return .room(.membership([]), at: \.conversation)
        }
        return .all([
            .account(.action(.sendText)), .room(.membership([.joined]), at: \.conversation), .room(.sendEvent(message), at: \.conversation),
        ])
    }

    /// The composer's send of the document, placed as asked.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<Outcome> {
        let account = try context.reads.account()
        let room = try await account.visibleRoom(input.conversation, in: [.joined])
        let facts = try await account.room(RoomFactsRepository.self, in: room)
        try await refuseReplaced(facts)
        for target in [input.replyTo, input.threadRoot].compactMap({ $0 }) {
            guard try await account.visibleRoom(ofEvent: target) == room else {
                throw .eventNotFound
            }
        }
        let document = AgentMarkdown.document(markdown: input.markdown.userText, members: try await present(facts, writtenIn: input.markdown))
        guard !AgentMarkdown.isEmpty(document) else {
            throw .invalidArgument(.invalid(JSONPointer.root.appending(.member("markdown")), .length))
        }
        let send: SendRoomEventCommand
        do throws(CommandSubmitFailure) {
            send = try ComposerContent.command(
                room: room.id, own: account.user, document: document, msgtype: input.style.msgtype, mode: .placed(placement(of: input)), fallback: .root,
                names: NoMentionNames())
        } catch {
            throw ToolError(submitting: error)
        }
        return .submit(try context.drafts.prepare(send, in: room))
    }

    /// The `sync.sendRoomEvent` kind's success names the room and the event.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> Outcome {
        let sent = try operation.result(as: SendRoomEventCommand.self)
        return Outcome(conversation: sent.room, eventId: sent.event, link: try await MessageLink.of(sent.event, in: sent.room, account: context.reads))
    }

    /// Where the message goes: the main timeline, a thread, a reply, or a reply inside a thread.
    private static func placement(of input: Input) -> MessagePlacement {
        switch (input.replyTo, input.threadRoot) {
        case (nil, nil): .main
        case (nil, let root?): .thread(root: root)
        case (let target?, nil): .reply(to: target, .main)
        case (let target?, let root?): .reply(to: target, .thread(root: root))
        }
    }

    /// Refuses a room a tombstone replaced (`room:replaced`): a message there would reach no one who moved on.
    private static func refuseReplaced(_ facts: RoomFactsRepository) async throws(ToolError) {
        guard let type = try? EventType("m.room.tombstone") else {
            return
        }
        let tombstone: Knowledge<JSONValue>
        do throws(StoreFailure) {
            tombstone = try await facts.stateContent(of: type, at: StateKey(""))
        } catch {
            throw ToolError(store: error)
        }
        if case .known(.object(let content)) = tombstone, case .string? = content["replacement_room"] {
            throw .notPermittedInConversation(GateFact(text: "room:replaced"))
        }
    }

    /// The joined and invited members among the full IDs `markdown` writes, which become pills: only those IDs are
    /// looked up, so a message's cost follows its text, never the room's member count.
    private static func present(_ facts: RoomFactsRepository, writtenIn markdown: MessageText) async throws(ToolError) -> Set<UserId> {
        do throws(StoreFailure) {
            return try await facts.presentMembers(among: AgentMarkdown.candidates(in: markdown.userText))
        } catch {
            throw ToolError(store: error)
        }
    }
}

/// How `send_message` sends its text (agent access 15.6).
enum MessageStyle: String, SchemaEnum, Hashable {
    /// `m.text`.
    case text
    /// `m.notice`, for automated messages.
    case notice
    /// `m.emote`.
    case emote

    /// The composer's msgtype.
    var msgtype: TextMsgtype {
        switch self {
        case .text: .text
        case .notice: .notice
        case .emote: .emote
        }
    }
}
