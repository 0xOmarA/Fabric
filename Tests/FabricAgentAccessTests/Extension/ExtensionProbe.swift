import FabricAPI
import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricMCPRelay
import FabricRuntime
import FabricStore
import FabricSync
import FabricWork

/// A test-only room read model (agent access 6.0, AA-T21): conformed to `AgentRoomReadable` here and nowhere else, so
/// no later real registration collides with it.
struct ExtensionProbeRoomRead: AgentRoomReadable {
    /// The room it reads.
    let room: VisibleRoom

    /// The model of `room`.
    init(scope: AccountReadScope, room: VisibleRoom) {
        self.room = room
    }
}

/// A test-only command payload with its whole registration (AA-T21): its class, its status, its own success type, a
/// failure reason and a preview, declared beside the tool that uses it and nowhere else.
struct ExtensionProbeCommand: RegisteredCommandPayload {
    /// `test.extensionProbe`.
    static let kind = CommandKindID("test.extensionProbe")
    /// One encoding.
    static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The room the probe names.
    let room: RoomId

    /// A probe of `room`.
    init(room: RoomId) {
        self.room = room
    }

    /// Decodes `{"room"}`.
    init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
    }

    /// Encodes `{"room"}`.
    func jsonValue() -> JSONValue {
        ["room": room.jsonValue()]
    }

    /// The extension's own success: the room.
    struct Success: KindSuccess {
        /// The room.
        let room: RoomId

        /// Decodes `{"room"}`.
        init(json: JSONView) throws(JSONDecodingError) {
            room = try json.decode(RoomId.self, at: "room")
        }

        /// A success of `room`.
        init(room: RoomId) {
            self.room = room
        }

        /// Encodes `{"room"}`.
        func jsonValue() -> JSONValue {
            ["room": room.jsonValue()]
        }
    }

    /// `roomSettings`.
    var actionClass: PayloadActionClass {
        .is(.roomSettings)
    }

    /// The conversation it changes.
    var preview: CommandPreview {
        CommandPreview(rows: [PreviewRow(label: "Conversation", value: .conversation(room))], stepLine: .none)
    }

    /// Any context.
    static let submission = SubmissionRule.anyContext
    /// The agent submits it.
    static let consent = ConsentRule.agentSubmits
    /// Its own refusal.
    static let failureReasons = [KindFailureReason(code: "extension_refused", retry: .final, sentence: "The extension refused this.")]
    /// No waits.
    static let waits: [RegisteredWait] = []
    /// Never cancelled after import.
    static let cancelRule = CancelRule.beforeImportOnly

    /// Follows the intent.
    static func reading(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KindReading<Success> {
        .followIntent
    }

    /// Succeeded with its room once the intent is gone.
    static func reading(afterIntentOf command: CommandID, payload: ExtensionProbeCommand, after: AfterIntent, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> FinishedReading<Success>
    {
        .succeeded(Success(room: payload.room))
    }

    /// The shared reason.
    static func failure(of reason: TerminalReason, payload: ExtensionProbeCommand, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> FailureMeaning
    {
        .shared
    }

    /// No preview from an intent.
    static func preview(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewLookup {
        .unavailable
    }
}

/// A tool over the extension's payload, written as a later tool is: one definition in its own file.
enum ExtensionProbeTool: CommandTool {
    /// Arguments.
    struct Input: ToolInput {
        /// The account.
        let account: AccountRef?
        /// The conversation.
        let conversation: ConversationRef
        /// The shape.
        static let shape = ObjectShape(Input.init(account:conversation:), .account(\.account), .conversation(\.conversation))
    }

    /// The room the operation changed.
    struct Outcome: ToolOutput {
        /// The room.
        let room: RoomId
        /// The shape.
        static let shape = ObjectShape(Outcome.init(room:), Field("room", \.room, doc: "The room."))
    }

    static let name: ToolName = "extension_probe"
    static let title: StaticString = "Extension Probe"
    static let description: ToolDescription = "Changes a conversation through a test-only kind, for AA-T21."
    static let scope = ScopeRule<Input>.readAndSend
    static let actionClass = ActionClass.roomSettings
    static let effect = ToolEffect.command(.replaces)
    static let gate: ToolGate<Input> = .room(.membership([.joined]), at: \.conversation)

    /// Plans the extension's command in the gated room.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<Outcome> {
        let room = try context.reads.gatedRoom(\Input.conversation).room
        return .submit(try context.drafts.prepare(ExtensionProbeCommand(room: room), in: nil))
    }

    /// The room, from the extension's own success.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> Outcome {
        Outcome(room: try operation.result(as: ExtensionProbeCommand.self).room)
    }
}
