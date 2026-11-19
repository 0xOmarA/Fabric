internal import FabricAccount
internal import FabricCore
internal import FabricJSON
internal import FabricMCP
internal import FabricRuntime
internal import FabricRichText
internal import FabricSearch
internal import FabricStore
internal import FabricSync
internal import FabricWork

/// `message_person` (agent access 15.8): messages one person in the direct chat DC 9.5's reuse order picks
/// (`DirectChatChoices`): a joined direct chat with exactly that person gets the message as the composer would send it;
/// a pending direct invitation shared with them alone is accepted (the user asked to message them) with the message as
/// the join's first message (`MembershipCommand` version 2), a dependent send queued once the server accepted the join,
/// so it is sent once and never when the join fails, and, under a grant that leaves encrypted conversations out,
/// confined to an unencrypted room (`SendConfinement`): a room that turns out encrypted once joined gets nothing, and
/// the operation ends `first_message_withheld`; otherwise `OpenDMCommand` version 3 creates the chat with the message as
/// its first message, a dependent send queued in the transaction that records the room, so it is sent once even when
/// the process stops before the room exists, and never when the creation fails. The person's profile is read only by the
/// creation itself, after the person's Allow (`checks_person`; the review of programs and links, 2026-11-17, row 7):
/// `M_NOT_FOUND` ends the operation `person_not_found` before anything is created, and an unreachable server does not
/// block. The plan reads only the store.
/// Creating charges `newConversation` (12.1). The operation ends once the message has its event.
///
/// The chat is created, and the person invited, only together with the first message, as the user's own New Message
/// does it: without `markdown` nothing is created, joined or accepted and nobody is invited. A joined chat is then
/// `alreadyDone`, naming it; with no joined chat the call is `invalid_argument` (`/markdown` missing): a text is needed.
///
/// Steps (4.2, 4.7): creating a chat waits for the user's Allow in the `first_contact` step, which shows the first
/// message, unless the grant turned off both "Ask before messaging someone new" and "Ask before creating conversations";
/// accepting the person's invitation waits in the `joining` step unless it turned off both "Ask before messaging someone
/// new" and "Ask before answering invitations". A message into a joined chat never asks. Nothing reaches the server
/// before Allow.
///
/// Refusals before anything is planned: the user's own ID is `invalid_argument`, a person the user ignores
/// `person_blocked`, and a chat the grant hides, or one that would be created encrypted while the grant excludes
/// encrypted conversations, `encrypted_conversations_excluded` (4.10). Every outcome names the chat through the grant's resolver (`MembershipAnswer`, so a chat
/// the user left after the operation is still named): a chat that turned out hidden (an invitation whose stripped state
/// showed no encryption, joined into an encrypted room) is answered without its ID or the message's event,
/// `hidden_by_grant: true`, and the message the call carried into it was withheld (`first_message_withheld`).
enum MessagePerson: CommandTool {
    /// The person and the message.
    struct Input: ToolInput {
        /// The account; optional with one granted account.
        let account: AccountRef?
        /// The person.
        let person: UserId
        /// The message as Markdown; absent only to learn the existing chat.
        let markdown: MessageText?

        /// The shape.
        static let shape = ObjectShape(
            Input.init(account:person:markdown:), .account(\.account), Field("person", \.person, doc: "The person's Matrix ID."),
            Field("markdown", \.markdown, doc: "The message, as Markdown, 1 to 32,000 characters. Required unless you only want the existing chat: without it nothing is created and nobody is invited.", rule: .length(1...32_000)))
    }

    /// The chat and the message.
    struct Outcome: ToolOutput, Hashable {
        /// The chat; absent when the grant hides it.
        let conversation: RoomId?
        /// Whether the chat existed, was created or was a pending invitation accepted.
        let chat: DirectChatOrigin
        /// The message's event, when one was sent into a chat the grant shows.
        let eventId: EventId?
        /// A link to the message, the window's Copy Link's; absent with `eventId`.
        let link: PermalinkText?
        /// True when the chat is one the grant hides; absent otherwise.
        let hiddenByGrant: Bool?

        /// The shape.
        static let shape = ObjectShape(
            Outcome.init(conversation:chat:eventId:link:hiddenByGrant:),
            Field("conversation", \.conversation, doc: "The direct chat with the person; absent when this app may not see it."),
            Field("chat", \.chat, doc: "existing, created, or accepted_invite."),
            Field("event_id", \.eventId, doc: "The event the message became; absent when no message was sent or this app may not see the chat."),
            Field("link", \.link, doc: "A matrix.to link to the message, as Fabric's Copy Link writes it; absent with event_id."),
            Field("hidden_by_grant", \.hiddenByGrant, doc: "True when the chat is encrypted and this app may not see encrypted conversations."))

        /// The outcome for `room`, through the grant's resolver: its ID and the event when the grant shows it, neither
        /// when it hides it.
        static func of(_ room: RoomId, chat: DirectChatOrigin, event: EventId?, reads: AccountReads) async throws(ToolError) -> Outcome {
            guard let conversation = try await MembershipAnswer.joined(room, reads: reads).conversation else {
                return Outcome(conversation: nil, chat: chat, eventId: nil, link: nil, hiddenByGrant: true)
            }
            var link: PermalinkText?
            if let event {
                link = try await MessageLink.of(event, in: conversation, account: reads)
            }
            return Outcome(conversation: conversation, chat: chat, eventId: event, link: link, hiddenByGrant: nil)
        }
    }

    /// The wire name.
    static let name: ToolName = "message_person"
    /// The title.
    static let title: StaticString = "Message Person"
    /// What the model reads.
    static let description: ToolDescription =
        "Send a message to one person. If the user has a direct chat with them, the message goes there. If not, Fabric creates a direct chat with the message as its first message, which invites the person; if the person invited the user to a direct chat, Fabric accepts that invitation and sends the message there. Without markdown nothing is created, accepted or sent and nobody is invited: you get the existing chat, or an error saying a text is needed. Returns the conversation and an operation."
    /// Read and Send.
    static let scope = ScopeRule<Input>.readAndSend
    /// A message.
    static let actionClass = ActionClass.converse
    /// Accepting the person's pending invitation is a membership change.
    static let alsoActsIn: Set<ActionClass> = [.membership]
    /// It adds a message, and maybe a chat.
    static let effect = ToolEffect.command(.adds)
    /// A message; a new chat that invites the person; or the person's invitation accepted.
    static let othersSee: Set<VisibleEffect> = [.sendsMessage, .createsConversation, .invitesPerson, .acceptsInvitation]
    /// Messaging someone new, creating the chat, accepting their invitation.
    static let asksAbout: Set<AskKind> = [.newPeople, .creating, .invitations]
    /// The account may start direct chats and send text. A gate's condition must name an input field (5.6), and every
    /// account offered `startDirectChat` is offered `sendText` (ES 1.4.7), so the text action is always asked.
    static let gate = ToolGate<Input>.all([.account(.action(.startDirectChat)), .account(.action(.sendText))])

    /// The send into the chat DC 9.5 picks, the acceptance of the person's invitation with the message, or the chat's
    /// creation with its first message, each of the last two after its step when the grant asks for it.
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
                return .alreadyDone(Outcome(conversation: visible.id, chat: .existing, eventId: nil, link: nil, hiddenByGrant: nil))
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
            guard let markdown = input.markdown else {
                throw Self.textNeeded
            }
            let first = try firstMessage(markdown, person: input.person, own: account.user, confinement: Self.confinement(under: account.grant.rooms))
            let join = try context.drafts.prepare(
                MembershipCommand(room: visible.id, action: .join(via: []), firstMessage: first, answersInvitation: true), in: visible)
            guard account.grant.asks.asks(.newPeople, .invitations, .joining) else {
                return .submit(join)
            }
            return .afterFabricStep(try JoiningStep.step(room: visible.id, invitedBy: try await JoiningStep.inviter(of: visible.id, account: account)), join)
        case .hidden:
            throw .encryptedConversationsExcluded
        case .none:
            guard let markdown = input.markdown else {
                throw Self.textNeeded
            }
            // Fabric creates every direct chat encrypted (C86), so a grant without encrypted conversations could never
            // see the chat it would create.
            guard case .everyRoom = account.grant.rooms else {
                throw .encryptedConversationsExcluded
            }
            let creation = try context.drafts.prepare(
                OpenDMCommand(
                    user: input.person, firstMessage: try firstMessage(markdown, person: input.person, own: account.user, confinement: .anyRoom),
                    checksPerson: true), in: nil)
            guard account.grant.asks.asks(.newPeople, .creating) else {
                return .submit(creation, charges: [.newConversation])
            }
            return .afterFabricStep(try FirstContactStep.step(person: input.person), creation, charges: [.newConversation])
        }
    }

    /// The chat from the operation's kind, through the grant's resolver: a send into an existing chat, an accepted
    /// invitation with its message, or a created chat with its first message.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> Outcome {
        switch operation.success.kind {
        case SendRoomEventCommand.kind:
            let sent = try operation.result(as: SendRoomEventCommand.self)
            return try await Outcome.of(sent.room, chat: .existing, event: sent.event, reads: context.reads)
        case MembershipCommand.kind:
            let joined = try operation.result(as: MembershipCommand.self)
            return try await Outcome.of(joined.room, chat: .acceptedInvite, event: joined.event, reads: context.reads)
        default:
            let created = try operation.result(as: OpenDMCommand.self)
            return try await Outcome.of(created.room, chat: .created, event: created.event, reads: context.reads)
        }
    }

    /// A call with no `markdown` and no joined chat: a text is needed, since a chat is created or accepted only with its
    /// first message, so nothing is created and nobody is invited.
    static let textNeeded = ToolError.invalidArgument(.missing(JSONPointer.root.appending(.member("markdown"))))

    /// `markdown` as a chat's first message (an `m.room.message` content built before the room is the user's), confined
    /// as given.
    private static func firstMessage(_ markdown: MessageText, person: UserId, own: UserId, confinement: SendConfinement) throws(ToolError) -> FirstMessage {
        FirstMessage(
            content: ComposerContent.messageContent(of: try document(of: markdown, person: person), msgtype: .text, own: own, names: NoMentionNames()),
            confinement: confinement)
    }

    /// The rooms an accepted invitation's message may go into: any under a grant that shows every conversation, only an
    /// unencrypted one under a grant that leaves encrypted conversations out. The resolver shows an invitation whose
    /// stripped state says nothing of encryption, and the room's own state is known only once it is joined, so the send
    /// itself withholds the message from a room that turns out encrypted (4.10: no write reaches a hidden room).
    private static func confinement(under rooms: GrantRoomFilter) -> SendConfinement {
        switch rooms {
        case .everyRoom: .anyRoom
        case .unencryptedOnly: .unencryptedRooms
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
