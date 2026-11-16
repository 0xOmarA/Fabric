import FabricAPI
import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricMCPRelay
import FabricRuntime
import FabricStore
import FabricWork

/// A command tool whose body asks one confirmation before it submits a `converse` probe, so the tests drive the
/// confirmation's routes, tokens and replays (agent access 4.7, `fixture_confirm`'s unit twin).
enum ConfirmProbe: CommandTool {
    /// Arguments.
    struct Input: ToolInput {
        /// The account.
        let account: AccountRef?
        /// A label, which changes the argument digest.
        let label: NameText
        /// The shape.
        static let shape = ObjectShape(Input.init(account:label:), .account(\.account), Field("label", \.label, doc: "A label.", rule: .length(1...16)))
    }

    typealias Outcome = ProbeOutcome

    /// The prompt it asks.
    static let prompt = ConfirmationPrompt(key: "go", text: "Send the probe?")

    static let name: ToolName = "confirm_probe"
    static let title: StaticString = "Confirm Probe"
    static let description: ToolDescription = "Asks a confirmation, then submits a probe, for the framework tests."
    static let scope = ScopeRule<Input>.readAndSend
    static let actionClass = ActionClass.converse
    static let effect = ToolEffect.command(.adds)

    /// Records the body, asks the prompt, and submits once it is confirmed.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<ProbeOutcome> {
        StepTrace.current?.record("body")
        try context.interaction.confirm(prompt)
        return .submit(try context.drafts.prepare(ProbeCommand(.acts(.converse)), in: nil))
    }

    /// The kind that succeeded.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> ProbeOutcome {
        ProbeOutcome(kind: OperationCode("test_probe"), label: nil)
    }
}

/// The confirm probe under another name with the same arguments, so a test presents one tool's confirmation token or
/// `requestState` to another tool (AA-T6's tool binding).
enum ConfirmProbeTwin: CommandTool {
    typealias Input = ConfirmProbe.Input
    typealias Outcome = ProbeOutcome

    static let name: ToolName = "confirm_probe_twin"
    static let title: StaticString = "Confirm Probe Twin"
    static let description: ToolDescription = "Asks the confirm probe's confirmation under another name, for the framework tests."
    static let scope = ScopeRule<Input>.readAndSend
    static let actionClass = ActionClass.converse
    static let effect = ToolEffect.command(.adds)

    /// The confirm probe's plan.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<ProbeOutcome> {
        try await ConfirmProbe.plan(input, context)
    }

    /// The confirm probe's outcome.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> ProbeOutcome {
        try await ConfirmProbe.outcome(of: operation, context)
    }
}

/// Which payload a step probe prepares behind its step.
enum StepPayload: String, SchemaEnum, Hashable {
    /// A probe acting in `converse`, a class with no step of its own.
    case converse
    /// A probe acting in `moderation`, a class that needs a step.
    case moderation
    /// A probe acting in `security` whose kind the app submits with a consent.
    case consented
}

/// A command tool whose plan is a Fabric-side step over a probe payload, with its prepared command hidden as the body
/// writes it (agent access 4.7, `fixture_step`'s unit twin).
enum StepProbe: CommandTool {
    /// Arguments.
    struct Input: ToolInput {
        /// The account.
        let account: AccountRef?
        /// The payload behind the step.
        let payload: StepPayload
        /// A label, which changes the argument digest.
        let label: NameText
        /// The shape.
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

/// The step probe under another name with the same arguments, so a test presents one tool's step `requestState` to
/// another tool (AA-T6's tool binding).
enum StepProbeTwin: CommandTool {
    typealias Input = StepProbe.Input
    typealias Outcome = ProbeOutcome

    static let name: ToolName = "step_probe_twin"
    static let title: StaticString = "Step Probe Twin"
    static let description: ToolDescription = "Asks the step probe's Fabric-side step under another name, for the framework tests."
    static let scope = ScopeRule<Input>.readAndSend
    static let actionClass = ActionClass.converse
    static let alsoActsIn: Set<ActionClass> = [.moderation, .security]
    static let effect = ToolEffect.command(.adds)

    /// The step probe's plan.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<ProbeOutcome> {
        try await StepProbe.plan(input, context)
    }

    /// The step probe's outcome.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> ProbeOutcome {
        try await StepProbe.outcome(of: operation, context)
    }
}

/// A test-only `security` payload registered `needsConsent`, so an allowed step of it is the app's to submit.
struct ConsentedProbe: RegisteredCommandPayload {
    /// `test.consented`.
    static let kind = CommandKindID("test.consented")
    /// One encoding.
    static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// A label.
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

    /// The probe's success.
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

/// A `converse` command tool that takes one file and plans a probe once step 11 staged it, taking the file only when
/// `take` is true (agent access 7.7, `fixture_upload`'s unit twin).
enum UploadProbe: CommandTool {
    /// Arguments.
    struct Input: ToolInput {
        /// The account.
        let account: AccountRef?
        /// The file.
        let file: FileInput
        /// Whether the plan takes the staged file.
        let take: Bool
        /// The shape.
        static let shape = ObjectShape(
            Input.init(account:file:take:), .account(\.account), Field("file", \.file, doc: "The file."),
            Field("take", \.take, doc: "Whether the plan takes the file."))
    }

    typealias Outcome = ProbeOutcome

    static let name: ToolName = "upload_probe"
    static let title: StaticString = "Upload Probe"
    static let description: ToolDescription = "Takes a file in, then submits a probe, for the framework tests."
    static let scope = ScopeRule<Input>.readAndSend
    static let actionClass = ActionClass.converse
    static let effect = ToolEffect.command(.adds)

    /// Records the body, takes the file when asked, and submits a probe.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<ProbeOutcome> {
        StepTrace.current?.record("body")
        if input.take {
            _ = context.files.take("file")
        }
        return .submit(try context.drafts.prepare(ProbeCommand(.acts(.converse)), in: nil))
    }

    /// The kind that succeeded.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> ProbeOutcome {
        ProbeOutcome(kind: OperationCode("test_probe"), label: nil)
    }
}

/// A `membership` command tool that declares a file: the catalog refuses it, because membership takes no files.
enum MembershipUpload: CommandTool {
    /// Arguments.
    struct Input: ToolInput {
        /// The account.
        let account: AccountRef?
        /// The file.
        let file: FileInput
        /// The shape.
        static let shape = ObjectShape(Input.init(account:file:), .account(\.account), Field("file", \.file, doc: "The file."))
    }

    typealias Outcome = ProbeOutcome

    static let name: ToolName = "membership_upload"
    static let title: StaticString = "Membership Upload"
    static let description: ToolDescription = "Declares a file in a class without files, for the catalog tests."
    static let scope = ScopeRule<Input>.readAndSend
    static let actionClass = ActionClass.membership
    static let effect = ToolEffect.command(.adds)

    /// Never runs: the catalog refuses the tool.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<ProbeOutcome> {
        .submit(try context.drafts.prepare(ProbeCommand(.acts(.membership)), in: nil))
    }

    /// The kind that succeeded.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> ProbeOutcome {
        ProbeOutcome(kind: OperationCode("test_probe"), label: nil)
    }
}

extension AccessWorld {
    /// A `tools/call` of `name` with `arguments`, declaring `peer`, carrying `requestState` and `responses`.
    static func call(
        _ name: String, _ arguments: String, peer: RequestPeer, line: UInt64 = 1, requestState: String? = nil, responses: [String: String] = [:]
    ) throws -> ToolCall {
        let document = try JSONDocument.parse(Array(arguments.utf8))
        var parsed: [String: JSONView] = [:]
        for (key, text) in responses {
            parsed[key] = try JSONDocument.parse(Array(text.utf8)).root
        }
        return ToolCall(
            name: name, arguments: document.root, peer: peer, line: LineSequence(line), inputResponses: parsed, requestState: requestState,
            progress: nil)
    }

    /// A modern request that declared form and URL elicitation.
    static let modernEliciting = RequestPeer(era: .modern, capabilities: ClientCapabilities(elicitation: [.form, .url], experimental: []), declaredClient: nil)
    /// A modern request that declared nothing.
    static let modernBare = RequestPeer(era: .modern, capabilities: .none, declaredClient: nil)
    /// A 2025-11-25 session that declared form and URL elicitation.
    static let legacyEliciting = RequestPeer(era: .legacy(.legacy), capabilities: ClientCapabilities(elicitation: [.form, .url], experimental: []), declaredClient: nil)
}

extension CallOutcome {
    /// The `requestState` of an `inputRequired` outcome.
    var requestState: String? {
        guard case .inputRequired(_, let state) = self else {
            return nil
        }
        return state.text
    }

    /// The requests of an `inputRequired` outcome.
    var inputRequests: [InputRequestEntry] {
        guard case .inputRequired(let requests, _) = self else {
            return []
        }
        return requests.entries
    }

    /// The `confirmation` token of a `confirmation_required` error.
    var confirmationToken: String? {
        guard case .string(let token)? = errorMember("confirmation") else {
            return nil
        }
        return token
    }
}

/// A command tool that plans as `message_person` does with "Ask before messaging someone new" on (agent access 15.8,
/// B39's unit twin): a `converse` probe behind a first-contact step while the person is someone new, and the same
/// probe with no step once a chat with them exists. A test says which with `chatExists` around its call; the arguments
/// are the same either way, so a retry under one `client_request_id` plans whichever the world now asks.
enum FirstContactProbe: CommandTool {
    /// Arguments.
    struct Input: ToolInput {
        /// The account.
        let account: AccountRef?
        /// A label, which changes the argument digest.
        let label: NameText
        /// The shape.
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
