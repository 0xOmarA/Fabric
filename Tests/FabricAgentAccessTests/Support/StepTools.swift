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
    /// A probe acting in `security` whose kind the app submits with a consent.
    case consented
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
    static let scope = ScopeRule<Input>.readAndSend
    static let actionClass = ActionClass.converse
    static let alsoActsIn: Set<ActionClass> = [.moderation, .security]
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
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<ProbeOutcome> {
        StepTrace.current?.record("body")
        switch input.payload {
        case .converse: return .afterFabricStep(try step(), try context.drafts.prepare(ProbeCommand(.acts(.converse)), in: nil))
        case .moderation: return .afterFabricStep(try step(), try context.drafts.prepare(ProbeCommand(.acts(.moderation)), in: nil))
        case .consented: return .afterFabricStep(try step(), try context.drafts.prepare(ConsentedProbe(label: "consented"), in: nil))
        }
    }

    /// The kind that succeeded.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> ProbeOutcome {
        ProbeOutcome(kind: OperationCode("test_probe"), label: nil)
    }
}

/// A test-only `security` payload registered `needsConsent`, so an allowed step of it is the app's to submit.
struct ConsentedProbe: RegisteredCommandPayload {
    /// `test.consented`.
    static let kind = CommandKindID("test.consented")

    let label: String

    /// A probe labelled `label`.
    init(label: String) {
        self.label = label
    }

    /// Decodes `{"label"}`.
    init(json: JSONView) throws(JSONDecodingError) {
        label = try json.decode(String.self, at: "label")
    }

    /// Encodes `{"label"}`.
    func jsonValue() -> JSONValue {
        ["label": .string(label)]
    }

    /// `security`.
    var actionClass: PayloadActionClass { .is(.security) }
    /// One row.
    var preview: CommandPreview {
        CommandPreview(rows: [PreviewRow(label: "Change", value: .fabric("Consented probe"))], stepLine: .none)
    }

    /// Any context.
    static let submission = SubmissionRule.anyContext
    /// The app submits it.
    static let consent = ConsentRule.needsConsent
    /// None.
    static let failureReasons: [KindFailureReason] = []
    /// No waits.
    static let waits: [RegisteredWait] = []
    /// Never cancelled after import.
    static let cancelRule = CancelRule.beforeImportOnly

    typealias Success = ProbeSuccess

    /// Follows the intent.
    static func reading(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KindReading<ProbeSuccess> {
        .followIntent
    }

    /// Unknown once the intent is gone.
    static func reading(afterIntentOf command: CommandID, payload: ConsentedProbe, after: AfterIntent, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> FinishedReading<ProbeSuccess>
    {
        .unknown
    }

    /// The shared reason.
    static func failure(of reason: TerminalReason, payload: ConsentedProbe, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> FailureMeaning {
        .shared
    }

    /// No preview from an intent.
    static func preview(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewLookup {
        .unavailable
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
    static let scope = ScopeRule<Input>.readAndSend
    static let actionClass = ActionClass.converse
    static let effect = ToolEffect.command(.adds)

    /// The probe, behind the step unless the chat exists.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<ProbeOutcome> {
        let prepared = try context.drafts.prepare(ProbeCommand(.acts(.converse)), in: nil)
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
