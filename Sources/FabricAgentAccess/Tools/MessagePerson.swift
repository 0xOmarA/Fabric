internal import FabricAccount
internal import FabricCore
internal import FabricJSON
internal import FabricMCP
internal import FabricRichText
internal import FabricSearch
internal import FabricStore
internal import FabricSync
internal import FabricWork

/// `message_person` (agent access 15.8): messages one person in the direct chat DC 9.5's reuse order picks
/// (`DirectChatChoices`): a joined direct chat with exactly that person gets the message as the composer would send it;
/// a pending direct invitation shared with them alone is accepted (the user asked to message them), the operation's
/// outcome `accepted_invite` with no event, since the message after the join is not yet a dependent send of the join
/// (the client sends it into the joined chat with `send_message` or a second call); otherwise the
/// person's profile is looked up (`M_NOT_FOUND` is `person_not_found` before anything is created; an unreachable server
/// does not block) and `OpenDMCommand` version 2 creates the chat with the message as its first message, a dependent
/// send queued in the transaction that records the room, so it is sent once even when the process stops before the
/// room exists, and never when the creation fails. Creating charges `newConversation` (12.1).
///
/// Refusals before anything is planned: the user's own ID is `invalid_argument`, a person the user ignores
/// `person_blocked`, and a chat the grant hides, or one that would be created encrypted while the grant excludes
/// encrypted conversations, `encrypted_conversations_excluded` (4.10). Without `markdown` an existing chat is
/// `alreadyDone`, naming it.
enum MessagePerson: CommandTool {
    /// The person and the message.
    struct Input: ToolInput {
        /// The account; optional with one granted account.
        let account: AccountRef?
        /// The person.
        let person: UserId
        /// The message as Markdown; absent to only open the chat.
        let markdown: MessageText?

        /// The shape.
        static let shape = ObjectShape(
            Input.init(account:person:markdown:), .account(\.account), Field("person", \.person, doc: "The person's Matrix ID."),
            Field("markdown", \.markdown, doc: "The message, as Markdown, 1 to 32,000 characters; omit it to only open the chat.", rule: .length(1...32_000)))
    }

    /// The chat and the message.
    struct Outcome: ToolOutput, Hashable {
        /// The chat.
        let conversation: RoomId?
        /// Whether the chat existed, was created or was a pending invitation accepted.
        let chat: DirectChatOrigin
        /// The message's event, when one was sent.
        let eventId: EventId?

        /// The shape.
        static let shape = ObjectShape(
            Outcome.init(conversation:chat:eventId:), Field("conversation", \.conversation, doc: "The direct chat with the person."),
            Field("chat", \.chat, doc: "existing, created, or accepted_invite."),
            Field("event_id", \.eventId, doc: "The event the message became; absent when no message was sent."))
    }

    /// The wire name.
    static let name: ToolName = "message_person"
    /// The title.
    static let title: StaticString = "Message Person"
    /// What the model reads.
    static let description: ToolDescription =
        "Send a message to one person, reusing your direct chat with them or starting one if there is none. Use this for people you have never messaged. markdown is optional: without it the chat is only opened. Returns the conversation and an operation."
    /// Read and Send.
    static let scope = ScopeRule<Input>.readAndSend
    /// A message.
    static let actionClass = ActionClass.converse
    /// Accepting the person's pending invitation is a membership change.
    static let alsoActsIn: Set<ActionClass> = [.membership]
    /// It adds a message, and maybe a chat.
    static let effect = ToolEffect.command(.adds)
    /// The account may start direct chats and send text. A gate's condition must name an input field (5.6), and every
    /// account offered `startDirectChat` is offered `sendText` (ES 1.4.7), so the text action is always asked.
    static let gate = ToolGate<Input>.all([.account(.action(.startDirectChat)), .account(.action(.sendText))])

    /// The send into the chat DC 9.5 picks, the acceptance of the person's invitation, or the chat's creation with its
    /// first message.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<Outcome> {
        let account = try context.reads.account()
        guard input.person != account.user else {
            throw .invalidArgument(.invalid(JSONPointer.root.appending(.member("person")), .pattern))
        }
        let ignored = try await account.read(IgnoredPeople.self)
        let choices = try await account.read(DirectChatChoices.self)
        let blocked: Bool
        let choice: DirectChatChoice
        do throws(StoreFailure) {
            blocked = try await ignored.ignores(input.person)
            choice = try await choices.choice(with: input.person)
        } catch {
            throw ToolError(store: error)
        }
        guard !blocked else {
            throw .personBlocked
        }
        switch choice {
        case .joined(let room):
            let visible = try await account.visibleRoom(.room(room), in: [.joined])
            guard let markdown = input.markdown else {
                return .alreadyDone(Outcome(conversation: visible.id, chat: .existing, eventId: nil))
            }
            let message = try document(of: markdown, person: input.person)
            let send: SendRoomEventCommand
            do throws(CommandSubmitFailure) {
                send = try ComposerContent.command(
                    room: visible.id, own: account.user, document: message, msgtype: .text, mode: .placed(.main), fallback: .root, names: NoMentionNames())
            } catch {
                throw ToolError(submitting: error)
            }
            return .submit(try context.drafts.prepare(send, in: visible))
        case .invited(let room):
            let visible = try await account.visibleRoom(.room(room), in: [.invited])
            return .submit(try context.drafts.prepare(MembershipCommand(room: visible.id, action: .join(via: [])), in: visible))
        case .hidden:
            throw .encryptedConversationsExcluded
        case .none:
            // Fabric creates every direct chat encrypted (C86), so a grant without encrypted conversations could never
            // see the chat it would create.
            guard case .everyRoom = account.grant.rooms else {
                throw .encryptedConversationsExcluded
            }
            if case .notFound = try await account.profile(of: input.person) {
                throw .personNotFound
            }
            let first = try input.markdown.map { markdown throws(ToolError) in
                FirstMessage(
                    content: ComposerContent.messageContent(
                        of: try document(of: markdown, person: input.person), msgtype: .text, own: account.user, names: NoMentionNames()))
            }
            return .submit(try context.drafts.prepare(OpenDMCommand(user: input.person, firstMessage: first), in: nil), charges: [.newConversation])
        }
    }

    /// The chat from the operation's kind: a send into an existing chat, an accepted invitation, or a created chat.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> Outcome {
        switch operation.success.kind {
        case SendRoomEventCommand.kind:
            let sent = try operation.result(as: SendRoomEventCommand.self)
            return Outcome(conversation: sent.room, chat: .existing, eventId: sent.event)
        case MembershipCommand.kind:
            let joined = try operation.result(as: MembershipCommand.self)
            return Outcome(conversation: joined.room, chat: .acceptedInvite, eventId: nil)
        default:
            let created = try operation.result(as: OpenDMCommand.self)
            return Outcome(conversation: created.room, chat: .created, eventId: created.event)
        }
    }

    /// The document of `markdown` with the person's ID as their pill; one that shows nothing is `invalid_argument`.
    private static func document(of markdown: MessageText, person: UserId) throws(ToolError) -> RichDocument {
        let document = AgentMarkdown.document(markdown: markdown.userText, members: [person])
        guard !AgentMarkdown.isEmpty(document) else {
            throw .invalidArgument(.invalid(JSONPointer.root.appending(.member("markdown")), .length))
        }
        return document
    }
}

/// Where a `message_person` chat came from (agent access 15.8).
enum DirectChatOrigin: String, SchemaEnum, Hashable {
    /// A joined direct chat with the person.
    case existing
    /// A chat Fabric created.
    case created
    /// The person's pending invitation, accepted.
    case acceptedInvite = "accepted_invite"
}
