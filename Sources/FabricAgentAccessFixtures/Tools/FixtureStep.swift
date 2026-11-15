internal import FabricAgentAccess
internal import FabricCore
internal import FabricJSON
internal import FabricMCP
internal import FabricRuntime
internal import FabricStore
internal import FabricSync
internal import FabricWork

/// `fixture_step {conversation, person, preview}` (agent access 7, 7.4): a command tool whose plan is a Fabric-side
/// step before a fixture message into the conversation, built from the fixture template "{client} wants to send a
/// message for {account} ({count} words)." with the labelled rows Person and Conversation and, with `preview`, the
/// prepared command shown. The app host's `answerAgentStep` line resolves it through the writer the step sheet uses;
/// an allowed step sends the message (`sync.sendRoomEvent`, a production kind), a withdrawn one sends nothing. The
/// person row names the user the call gives, since a fixture knows no world (as built: AA 7.4 named bob).
enum FixtureStep: CommandTool {
    /// The conversation, the person the step names and whether the sheet shows the prepared command.
    struct Input: ToolInput {
        /// The account; optional with one granted account.
        let account: AccountRef?
        /// The conversation the message goes to.
        let conversation: ConversationRef
        /// The person the step's Person row names.
        let person: UserId
        /// Whether the step sheet shows the prepared command.
        let preview: Bool

        /// The shape.
        static let shape = ObjectShape(
            Input.init(account:conversation:person:preview:), .account(\.account), .conversation(\.conversation),
            Field("person", \.person, doc: "The person the step names."),
            Field("preview", \.preview, doc: "Whether the step shows the message it sends.", default: false))
    }

    /// The sent message.
    struct Outcome: ToolOutput, Hashable {
        /// The conversation.
        let conversation: RoomId
        /// The message's event.
        let event: EventId

        /// The shape.
        static let shape = ObjectShape(
            Outcome.init(conversation:event:), Field("conversation", \.conversation, doc: "The conversation."),
            Field("event_id", \.event, doc: "The message's event."))
    }

    /// The wire name.
    static let name: ToolName = "fixture_step"
    /// The title.
    static let title: StaticString = "Fixture Step"
    /// What the model reads.
    static let description: ToolDescription =
        "Test fixture: asks the user in Fabric before sending a fixed message to a conversation, and sends it once allowed."
    /// Read and Send.
    static let scope = ScopeRule<Input>.readAndSend
    /// It sends a message.
    static let actionClass = ActionClass.converse
    /// A message is added.
    static let effect = ToolEffect.command(.adds)
    /// It sends a message.
    static let othersSee: Set<VisibleEffect> = [.sendsMessage]
    /// Only in a conversation the account has joined.
    static let gate = ToolGate<Input>.room(.membership([.joined]), at: \.conversation)
    /// The words of the fixture message, which the step's count slot names.
    static let words: Int64 = 3

    /// The step, then the fixture message into the gated conversation.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<Outcome> {
        let room = try await context.reads.account().visibleRoom(input.conversation, in: [.joined])
        let send = try Self.message(in: room.id)
        return .afterFabricStep(try Self.step(person: input.person, room: room.id, preview: input.preview), try context.drafts.prepare(send, in: room))
    }

    /// The sent message, from the send kind's registered success.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> Outcome {
        let success = try operation.result(as: SendRoomEventCommand.self)
        return Outcome(conversation: success.room, event: success.event)
    }

    /// The fixture step over `person` and `room`; its fixed parts are valid, so a fault building it is an internal one.
    private static func step(person: UserId, room: RoomId, preview: Bool) throws(ToolError) -> FabricStep {
        do {
            return try FabricStep(
                kind: try StepKindName("fixture_step"), template: try StepTemplate("{client} wants to send a message for {account} ({count} words)."),
                slots: [.client, .account, .count(words)], rows: [StepRow(label: .person, value: .user(person)), StepRow(label: .conversation, value: .room(room))],
                preparedCommand: preview ? .shown : .hidden, confirm: .send, confirmStyle: .standard)
        } catch {
            throw .internalFault(FaultReference.logged("fixture_step's fixed step did not build"))
        }
    }

    /// The fixture's text message into `room`.
    private static func message(in room: RoomId) throws(ToolError) -> SendRoomEventCommand {
        let type: EventType
        do {
            type = try EventType("m.room.message")
        } catch {
            throw .internalFault(FaultReference.logged("m.room.message is not an event type"))
        }
        let content = JSONObject(members: [
            JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: "Fixture step message"),
        ])
        return SendRoomEventCommand(room: room, transaction: .generate(), eventType: type, content: content)
    }
}
