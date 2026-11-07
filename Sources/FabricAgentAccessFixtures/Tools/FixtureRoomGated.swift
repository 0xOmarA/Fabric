internal import FabricAgentAccess
internal import FabricCore
internal import FabricJSON
internal import FabricMCP
internal import FabricRuntime
internal import FabricStore
internal import FabricSync
internal import FabricWork

/// `fixture_room_gated {conversation, gate}` (agent access 7, 7.9): one choice gate per `RoomGate` case as built,
/// `membership` (`.membership([.invited])`), `send_event` (`.sendEvent(m.room.message)`), `send_state`
/// (`.sendState(app.fabric.fixture)`) and one per `PowerAction` (`.power(.invite)` and so on), so each room gate's
/// evaluation, refusal with its fact and listing run before a real tool declares it. Only `send_state` writes: it sets
/// the fixture state event behind a Fabric-side step (a state type other than a name, topic or picture acts in
/// `moderation`, 4.2), which the `.stateEvent` probe observes; every other case answers `alreadyDone` with the gate
/// that held and submits nothing, so the `membership([.invited])` case works in a room the account is only invited to.
enum FixtureRoomGated: CommandTool {
    /// The conversation and the gate case.
    struct Input: ToolInput {
        /// The account; optional with one granted account.
        let account: AccountRef?
        /// The conversation the gate is checked in.
        let conversation: ConversationRef
        /// The gate case.
        let gate: FixtureRoomGate

        /// The shape.
        static let shape = ObjectShape(
            Input.init(account:conversation:gate:), .account(\.account), .conversation(\.conversation),
            Field("gate", \.gate, doc: "The conversation fact the call is gated on."))
    }

    /// The gate that held, and for `send_state` the state event set.
    struct Outcome: ToolOutput, Hashable {
        /// The gate case.
        let gate: FixtureRoomGate
        /// The fixture state event, for `send_state`.
        let event: EventId?

        /// The shape.
        static let shape = ObjectShape(
            Outcome.init(gate:event:), Field("gate", \.gate, doc: "The fact that held."),
            Field("event_id", \.event, doc: "The state event set, for send_state."))
    }

    /// The wire name.
    static let name: ToolName = "fixture_room_gated"
    /// The title.
    static let title: StaticString = "Fixture Room Gated"
    /// What the model reads.
    static let description: ToolDescription =
        "Test fixture: answers which conversation fact allowed the call, and for send_state sets a fixture setting once the user allows it in Fabric."
    /// Read and Send.
    static let scope = ScopeRule<Input>.readAndSend
    /// The fixture state type acts in moderation.
    static let actionClass = ActionClass.moderation
    /// The fixture state's content is replaced, as a rename replaces a conversation's name (5.7): destructive and
    /// idempotent, rate class `roomSettings`.
    static let effect = ToolEffect.command(.replaces)
    /// One room gate per case. The two event types are fixed valid literals; were either refused, no case would be
    /// offered (a membership in no state never holds), so the fixture fails closed rather than trapping.
    static var gate: ToolGate<Input> {
        guard let message = try? FixtureRoomGate.messageType(), let state = try? FixtureRoomGate.stateType() else {
            return .room(.membership([]), at: \.conversation)
        }
        return .choice(
            ChoiceGate(
                \.gate,
                [
                    .membership: .room(.membership([.invited]), at: \.conversation), .sendEvent: .room(.sendEvent(message), at: \.conversation),
                    .sendState: .all([.room(.membership([.joined]), at: \.conversation), .room(.sendState(state), at: \.conversation)]),
                    .powerInvite: .room(.power(.invite), at: \.conversation), .powerKick: .room(.power(.kick), at: \.conversation),
                    .powerBan: .room(.power(.ban), at: \.conversation), .powerRedact: .room(.power(.redact), at: \.conversation),
                ]))
    }

    /// `send_state`: `alreadyDone` when the room's fixture state already holds the fixture's content, as its declared
    /// idempotent `replaces` effect promises (AA-G4), else the step, then the fixture state event; every other case:
    /// `alreadyDone` with the gate.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<Outcome> {
        guard case .sendState = input.gate else {
            return .alreadyDone(Outcome(gate: input.gate, event: nil))
        }
        let account = try context.reads.account()
        let room = try await account.visibleRoom(input.conversation, in: [.joined])
        let content = JSONObject(members: [JSONObject.Member(key: "marker", value: "fixture")])
        let type: EventType
        do {
            type = try FixtureRoomGate.stateType()
        } catch {
            throw .internalFault(FaultReference.logged("app.fabric.fixture is not an event type"))
        }
        let facts = try await account.room(RoomFactsRepository.self, in: room)
        let held: Knowledge<JSONValue>
        do throws(StoreFailure) {
            held = try await facts.stateContent(of: type, at: StateKey(""))
        } catch {
            throw ToolError(store: error)
        }
        if case .known(.object(let current)) = held, current == content {
            return .alreadyDone(Outcome(gate: .sendState, event: nil))
        }
        let command = SetStateCommand(room: room.id, eventType: type, stateKey: StateKey(""), content: content)
        return .afterFabricStep(try Self.step(room: room.id), try context.drafts.prepare(command, in: room))
    }

    /// The state event the kind's registered success holds.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> Outcome {
        let success = try operation.result(as: SetStateCommand.self)
        return Outcome(gate: .sendState, event: success.event)
    }

    /// The step before the fixture state is set.
    private static func step(room: RoomId) throws(ToolError) -> FabricStep {
        do {
            return try FabricStep(
                kind: try StepKindName("fixture_room_gated"), template: try StepTemplate("{client} wants to change a setting of a conversation for {account}."),
                slots: [.client, .account], rows: [StepRow(label: .conversation, value: .room(room))], preparedCommand: .shown, confirm: .allow,
                confirmStyle: .standard)
        } catch {
            throw .internalFault(FaultReference.logged("fixture_room_gated's fixed step did not build"))
        }
    }
}

/// The gate cases of `fixture_room_gated` (agent access 7.9): one per `RoomGate` case as built, `power` once per
/// `PowerAction`.
enum FixtureRoomGate: String, SchemaEnum, Hashable {
    /// `.membership([.invited])`.
    case membership
    /// `.sendEvent(m.room.message)`.
    case sendEvent = "send_event"
    /// `.sendState(app.fabric.fixture)`.
    case sendState = "send_state"
    /// `.power(.invite)`.
    case powerInvite = "power_invite"
    /// `.power(.kick)`.
    case powerKick = "power_kick"
    /// `.power(.ban)`.
    case powerBan = "power_ban"
    /// `.power(.redact)`.
    case powerRedact = "power_redact"

    /// The fixture's state type.
    static func stateType() throws(IdentifierError) -> EventType {
        try EventType("app.fabric.fixture")
    }

    /// The message type `send_event` is gated on.
    static func messageType() throws(IdentifierError) -> EventType {
        try EventType("m.room.message")
    }
}
