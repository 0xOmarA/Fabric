import FabricAPI
import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricRuntime
import FabricStore
import FabricWork

/// Which payload a step probe prepares behind its step.
enum StepPayload: String, SchemaEnum, Hashable {
    /// A probe acting in `converse`, a class with no step of its own.
    case converse
    /// A probe acting in `moderation`, a class that needs a step.
    case moderation
}

enum StepProbe: CommandTool {
    /// Arguments.
    struct Input: ToolInput {
        let account: AccountRef?
        /// The payload behind the step.
        let payload: StepPayload
        /// A label, which changes the argument digest.
        let label: NameText
        static let shape = ObjectShape(
            Input.init(account:payload:label:), .account(\.account), Field("payload", \.payload, doc: "The payload behind the step."),
            Field("label", \.label, doc: "A label.", rule: .length(1...16)))
    }

    typealias Outcome = ProbeOutcome

    static let name: ToolName = "step_probe"
    static let title: StaticString = "Step Probe"
    static let description: ToolDescription = "Asks a Fabric-side step before a probe, for the framework tests."
    static let actionClass = ActionClass.converse
    static let alsoActsIn: Set<ActionClass> = [.moderation]
    static let effect = ToolEffect.command(.adds)

    /// The step the probe asks: client and number slots, a person row, the prepared command hidden.
    static func step() throws(ToolError) -> FabricStep {
        do {
            return try FabricStep(
                kind: try StepKindName("probe_step"), template: try StepTemplate("{client} wants to send a probe ({count} words)."),
                slots: [.client, .count(3)], rows: [StepRow(label: .person, value: .user(AccessWorld.bob))], preparedCommand: .hidden, confirm: .send,
                confirmStyle: .standard)
        } catch {
            throw .internalFault(FaultReference(random: 1))
        }
    }

    /// Records the body and plans the step over the payload.
    static func plan(_ input: Input, _ context: QueryContext) async throws(ToolError) -> CommandPlan<ProbeOutcome> {
        StepTrace.current?.record("body")
        switch input.payload {
        case .converse: return .afterFabricStep(try step(), try PreparedCommand(ProbeCommand(.acts(.converse)), in: nil))
        case .moderation: return .afterFabricStep(try step(), try PreparedCommand(ProbeCommand(.acts(.moderation)), in: nil))
        }
    }

    /// The kind that succeeded.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> ProbeOutcome {
        ProbeOutcome(kind: OperationCode("test_probe"), label: nil)
    }
}

/// A command tool that plans as `message_person` does with "Ask before messaging someone new" on (agent access 15.8,
/// B39's unit twin): a `converse` probe behind a first-contact step while the person is someone new, and the same
/// probe with no step once a chat with them exists. A test says which with `chatExists` around its call; the arguments
/// are the same either way, so a retry under one `client_request_id` plans whichever the world now asks.
enum FirstContactProbe: CommandTool {
    /// Arguments.
    struct Input: ToolInput {
        let account: AccountRef?
        /// A label, which changes the argument digest.
        let label: NameText
        static let shape = ObjectShape(Input.init(account:label:), .account(\.account), Field("label", \.label, doc: "A label.", rule: .length(1...16)))
    }

    typealias Outcome = ProbeOutcome

    /// Whether a chat with the person exists now, set by the test around its call.
    @TaskLocal static var chatExists = false

    static let name: ToolName = "first_contact_probe"
    static let title: StaticString = "First Contact Probe"
    static let description: ToolDescription = "Sends a probe, first asking when the person is someone new, for the framework tests."
    static let actionClass = ActionClass.converse
    static let effect = ToolEffect.command(.adds)

    /// The probe, behind the step unless the chat exists.
    static func plan(_ input: Input, _ context: QueryContext) async throws(ToolError) -> CommandPlan<ProbeOutcome> {
        let prepared = try PreparedCommand(ProbeCommand(.acts(.converse)), in: nil)
        guard chatExists else {
            return .afterFabricStep(try StepProbe.step(), prepared)
        }
        return .submit(prepared)
    }

    /// The kind that succeeded.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> ProbeOutcome {
        ProbeOutcome(kind: OperationCode("test_probe"), label: nil)
    }
}
