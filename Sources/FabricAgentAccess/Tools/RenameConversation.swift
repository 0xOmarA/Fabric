internal import FabricAccount
internal import FabricCore
internal import FabricMCP
internal import FabricRuntime
internal import FabricStore
internal import FabricSync
internal import FabricWork

/// `rename_conversation` (agent access 5.11, 15.14): sets a conversation's name with the command Room Settings > Name
/// sends (`RoomSettingsStates.nameCommand`, `sync.setState`). The name already set is `alreadyDone` with no request, so
/// a repeated call changes nothing (an idempotent `replaces`); an invited room is refused by its membership gate and a
/// room where the user lacks the power for `m.room.name` by its send-state gate, both before anything is planned.
/// Power lost between the check and the send ends `failed` with the kind's `not_permitted`. The rename waits for the
/// user's Allow in the `rename_conversation` step (`RenameStep`), which shows the new name, unless the grant turned off
/// "Ask before renaming conversations"; nothing reaches the server before Allow.
enum RenameConversation: CommandTool {
    /// The conversation and its new name.
    struct Input: ToolInput {
        /// The account; optional with one granted account.
        let account: AccountRef?
        /// The conversation to rename.
        let conversation: ConversationRef
        /// The new name.
        let name: NameText

        /// The shape.
        static let shape = ObjectShape(
            Input.init(account:conversation:name:), .account(\.account), .conversation(\.conversation),
            Field("name", \.name, doc: "The new name, 1 to 255 characters.", rule: .length(1...255)))
    }

    /// The conversation and the name event the server accepted.
    struct Outcome: ToolOutput, Hashable {
        /// The conversation.
        let conversation: RoomId
        /// The `m.room.name` event; absent when the name already held.
        let eventId: EventId?
        /// A link to the name event, the window's Copy Link's; absent with it.
        let link: PermalinkText?

        /// The shape.
        static let shape = ObjectShape(
            Outcome.init(conversation:eventId:link:), Field("conversation", \.conversation, doc: "The conversation."),
            Field("event_id", \.eventId, doc: "The name event the server accepted; absent when the name was already set."),
            Field("link", \.link, doc: "A matrix.to link to the name event, as Fabric's Copy Link writes it; absent with event_id."))
    }

    /// The wire name.
    static let name: ToolName = "rename_conversation"
    /// The title.
    static let title: StaticString = "Rename Conversation"
    /// What the model reads.
    static let description: ToolDescription =
        "Rename a conversation. You need permission in that conversation; get_conversation lists rename_conversation in available_actions when you have it. Returns an operation: state succeeded means the server accepted the new name."
    /// Read and Send.
    static let scope = ScopeRule<Input>.readAndSend
    /// A room setting.
    static let actionClass = ActionClass.roomSettings
    /// The name is replaced.
    static let effect = ToolEffect.command(.replaces)
    /// The new name.
    static let othersSee: Set<VisibleEffect> = [.renamesConversation]
    /// Renaming.
    static let asksAbout: Set<AskKind> = [.renaming]
    /// The account may change room settings, has joined, and holds the power for `m.room.name`. The type is a fixed
    /// valid literal; were it refused, no room would ever hold the gate, so the tool fails closed rather than trapping.
    static var gate: ToolGate<Input> {
        guard let type = try? EventType("m.room.name") else {
            return .room(.membership([]), at: \.conversation)
        }
        return .all([
            .account(.action(.changeRoomSettings)), .room(.membership([.joined]), at: \.conversation), .room(.sendState(type), at: \.conversation),
        ])
    }

    /// `alreadyDone` when the stored name already is the new one; otherwise the state event Room Settings submits.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<Outcome> {
        let account = try context.reads.account()
        let room = try await account.visibleRoom(input.conversation, in: [.joined])
        let settings = try await account.room(RoomSettingsStates.self, in: room)
        do throws(StoreFailure) {
            if try await settings.nameIs(input.name.userText) {
                return .alreadyDone(Outcome(conversation: room.id, eventId: nil, link: nil))
            }
        } catch {
            throw ToolError(store: error)
        }
        let command: SetStateCommand
        do throws(CommandSubmitFailure) {
            command = try settings.nameCommand(input.name.userText)
        } catch {
            throw ToolError(submitting: error)
        }
        let rename = try context.drafts.prepare(command, in: room)
        guard account.grant.asks.asks(.renaming) else {
            return .submit(rename)
        }
        return .afterFabricStep(try RenameStep.step(room: room.id), rename)
    }

    /// The `sync.setState` kind's success names the room and the state event the server accepted.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> Outcome {
        let applied = try operation.result(as: SetStateCommand.self)
        return Outcome(
            conversation: applied.room, eventId: applied.event, link: try await MessageLink.of(applied.event, in: applied.room, account: context.reads))
    }
}
