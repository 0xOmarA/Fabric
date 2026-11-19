import FabricAPI
import Foundation
import Synchronization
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

/// A test-only command payload whose value says what it does: act in one class, redact an event (its class decided by
/// the event's sender), or only stop an operation. Registered here and nowhere else, so the class checks are tested
/// over every class without a production kind of each.
struct ProbeCommand: RegisteredCommandPayload {
    /// `test.probe`.
    static let kind = CommandKindID("test.probe")
    /// One encoding.
    static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// What the value does.
    let effect: ProbeEffect

    /// Decodes `{"effect", "class"?, "room"?, "event"?}`.
    init(json: JSONView) throws(JSONDecodingError) {
        switch try json.decode(String.self, at: "effect") {
        case "acts": effect = .acts(try json.decode(ActionClass.self, at: "class"))
        case "redacts": effect = .redacts(try json.decode(RoomId.self, at: "room"), try json.decode(EventId.self, at: "event"))
        default: effect = .cancels
        }
    }

    /// A value with `effect`.
    init(_ effect: ProbeEffect) {
        self.effect = effect
    }

    /// Encodes the effect.
    func jsonValue() -> JSONValue {
        switch effect {
        case .acts(let actionClass): ["effect": "acts", "class": actionClass.jsonValue()]
        case .redacts(let room, let event): ["effect": "redacts", "room": room.jsonValue(), "event": event.jsonValue()]
        case .cancels: ["effect": "cancels"]
        }
    }

    /// The value's class.
    var actionClass: PayloadActionClass {
        switch effect {
        case .acts(let actionClass): .is(actionClass)
        case .redacts(let room, let event): .bySender(SenderClassRule(room: room, event: event, own: .converse, others: .moderation))
        case .cancels: .cancellation
        }
    }

    /// One row.
    var preview: CommandPreview {
        CommandPreview(rows: [PreviewRow(label: "Change", value: .fabric("Probe"))], stepLine: .none)
    }

    /// Any context.
    static let submission = SubmissionRule.anyContext
    /// The agent submits it.
    static let consent = ConsentRule.agentSubmits
    /// One reason of its own, so AA-T9 renders a test kind's reason too.
    static let failureReasons = [KindFailureReason(code: "probe_refused", retry: .mayRetry, sentence: "The probe was refused.")]
    /// No waits.
    static let waits: [RegisteredWait] = []
    /// Never cancelled after import.
    static let cancelRule = CancelRule.beforeImportOnly

    /// The probe's success: its kind's name.
    typealias Success = ProbeSuccess

    /// Follows the intent.
    static func reading(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KindReading<ProbeSuccess> {
        .followIntent
    }

    /// Unknown once the intent is gone.
    static func reading(afterIntentOf command: CommandID, payload: ProbeCommand, after: AfterIntent, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> FinishedReading<ProbeSuccess>
    {
        .unknown
    }

    /// The shared reason.
    static func failure(of reason: TerminalReason, payload: ProbeCommand, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> FailureMeaning {
        .shared
    }

    /// No preview from an intent.
    static func preview(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewLookup {
        .unavailable
    }
}

/// What a probe value does.
enum ProbeEffect: Sendable, Hashable {
    /// Acts in this class.
    case acts(ActionClass)
    /// Redacts this event of this room.
    case redacts(RoomId, EventId)
    /// Only stops an operation.
    case cancels
}

/// A probe's success value.
struct ProbeSuccess: KindSuccess {
    /// A label the test chose.
    let label: String

    /// A success labelled `label`.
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
}

/// What a probe tool's operation made: the kind that succeeded, and the probe's label when the kind is the probe's.
struct ProbeOutcome: ToolOutput, Hashable {
    /// The kind.
    let kind: OperationCode
    /// The probe's label.
    let label: OperationCode?

    /// The fields.
    static let shape = ObjectShape(
        ProbeOutcome.init(kind:label:), Field("kind", \.kind, doc: "The kind."), Field("label", \.label, doc: "The probe's label."))
}

/// What a probe tool's plan does, by argument.
enum PlanChoice: String, SchemaEnum, Hashable {
    /// The requested state already holds.
    case alreadyDone = "already_done"
    /// A probe acting in `read`.
    case actsRead = "acts_read"
    /// A probe acting in `converse`.
    case actsConverse = "acts_converse"
    /// A probe acting in `membership`.
    case actsMembership = "acts_membership"
    /// A probe acting in `roomSettings`.
    case actsRoomSettings = "acts_room_settings"
    /// A probe acting in `moderation`.
    case actsModeration = "acts_moderation"
    /// A probe acting in `security`.
    case actsSecurity = "acts_security"
    /// A probe acting in `account`.
    case actsAccount = "acts_account"
    /// A redaction of the user's own message.
    case redactOwn = "redact_own"
    /// A redaction of another person's message.
    case redactOther = "redact_other"
    /// A redaction of a message the store does not hold.
    case redactUnknown = "redact_unknown"
    /// A cancellation value.
    case cancellation
    /// A join of the room.
    case join
    /// A kick of bob.
    case kick
    /// A rename of the room.
    case rename
    /// A power-levels change.
    case powerLevels = "power_levels"
    /// A direct chat with bob.
    case openDirectChat = "open_direct_chat"
    /// A probe acting in `converse` with a `newConversation` charge.
    case charged
    /// A probe acting in `converse` until its effect landed (`ProbeLanding.landed`), then `alreadyDone`.
    case doneOnceLanded = "done_once_landed"
    /// A probe acting in `converse` until its effect landed (`ProbeLanding.landed`), then refused as
    /// `conversation_not_found`, as a plan whose target the first call's effect removed.
    case refusedOnceLanded = "refused_once_landed"
    /// A probe behind a Fabric-side step until its effect landed, then `alreadyDone`, as `fixture_moderate`'s plan once
    /// the ban its step allowed holds.
    case stepThenDone = "step_then_done"
    /// A probe behind a Fabric-side step until its effect landed, then a probe submitted with no step, as
    /// `message_person`'s plan sends into the chat its first-contact step's command made.
    case stepThenSubmit = "step_then_submit"
    /// A probe behind a Fabric-side step until its effect landed, then refused as `conversation_not_found`.
    case stepThenRefused = "step_then_refused"
    /// A probe submitted with no step until its effect landed, then behind a Fabric-side step, as a plan asks once the
    /// user turned an "Ask before" option on while the first call's command was still on its way.
    case submitThenStep = "submit_then_step"
}

/// Whether the effect of a probe's first call landed, as a test sets it around a retry: the plans that read it find
/// the state the first call reached, as a real tool's plan reads it from committed data (agent access 6.3, AA-G16).
enum ProbeLanding {
    /// Whether the first call's effect landed.
    @TaskLocal static var landed = false
}

/// A probe tool's declarations other than its body, one per class.
protocol ProbeMarker: Sendable {
    /// The tool's name.
    static var name: ToolName { get }
    /// The tool's class.
    static var actionClass: ActionClass { get }
}

/// A `converse` probe tool.
enum ConverseMarker: ProbeMarker {
    static let name: ToolName = "probe_converse"
    static let actionClass = ActionClass.converse
}

/// A `membership` probe tool.
enum MembershipMarker: ProbeMarker {
    static let name: ToolName = "probe_membership"
    static let actionClass = ActionClass.membership
}

/// A `roomSettings` probe tool.
enum RoomSettingsMarker: ProbeMarker {
    static let name: ToolName = "probe_room_settings"
    static let actionClass = ActionClass.roomSettings
}

/// A `moderation` probe tool.
enum ModerationMarker: ProbeMarker {
    static let name: ToolName = "probe_moderation"
    static let actionClass = ActionClass.moderation
}

/// A `security` probe tool.
enum SecurityMarker: ProbeMarker {
    static let name: ToolName = "probe_security"
    static let actionClass = ActionClass.security
}

/// An `account` probe tool.
enum AccountMarker: ProbeMarker {
    static let name: ToolName = "probe_account"
    static let actionClass = ActionClass.account
}

/// The test world's events: one alice sent, one bob sent, one the store does not hold.
enum ProbeEvents {
    /// Alice's message.
    static let own = try! EventId("$own:example.org")
    /// Bob's message.
    static let other = try! EventId("$other:example.org")
    /// A message the store does not hold.
    static let unknown = try! EventId("$unknown:example.org")
}

/// A command tool of `Marker`'s class whose plan is chosen by its `plan` argument, so one definition prepares every
/// payload the gateway's checks are tested over, whatever class the tool declares.
enum ProbeTool<Marker: ProbeMarker>: CommandTool {
    /// Arguments.
    struct Input: ToolInput {
        /// The account.
        let account: AccountRef?
        /// What to plan.
        let plan: PlanChoice
        /// A label, which changes the argument digest.
        let label: NameText
        /// The shape.
        static var shape: ObjectShape<Input> {
            ObjectShape(
                Input.init(account:plan:label:), .account(\.account), Field("plan", \.plan, doc: "What to plan."),
                Field("label", \.label, doc: "A label.", rule: .length(1...16)))
        }
    }

    typealias Outcome = ProbeOutcome

    static var name: ToolName { Marker.name }
    static var title: StaticString { "Probe" }
    static var description: ToolDescription { "Plans what its plan argument names, for the framework tests." }
    static var scope: ScopeRule<Input> { .readAndSend }
    static var actionClass: ActionClass { Marker.actionClass }
    static var effect: ToolEffect { .command(.adds) }
    /// The framework probes plan every production kind, so they declare every effect; `OthersSeeTests` checks the rule.
    static var othersSee: Set<VisibleEffect> { Set(VisibleEffect.allCases) }

    /// The plan its argument names.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<ProbeOutcome> {
        let room = VisibleRoom(resolvedByGrant: AccessWorld.room)
        let drafts = context.drafts
        switch input.plan {
        case .alreadyDone: return .alreadyDone(ProbeOutcome(kind: OperationCode("none"), label: nil))
        case .actsRead: return .submit(try drafts.prepare(ProbeCommand(.acts(.read)), in: nil))
        case .actsConverse: return .submit(try drafts.prepare(ProbeCommand(.acts(.converse)), in: nil))
        case .actsMembership: return .submit(try drafts.prepare(ProbeCommand(.acts(.membership)), in: nil))
        case .actsRoomSettings: return .submit(try drafts.prepare(ProbeCommand(.acts(.roomSettings)), in: nil))
        case .actsModeration: return .submit(try drafts.prepare(ProbeCommand(.acts(.moderation)), in: nil))
        case .actsSecurity: return .submit(try drafts.prepare(ProbeCommand(.acts(.security)), in: nil))
        case .actsAccount: return .submit(try drafts.prepare(ProbeCommand(.acts(.account)), in: nil))
        case .redactOwn: return .submit(try drafts.prepare(ProbeCommand(.redacts(AccessWorld.room, ProbeEvents.own)), in: room))
        case .redactOther: return .submit(try drafts.prepare(ProbeCommand(.redacts(AccessWorld.room, ProbeEvents.other)), in: room))
        case .redactUnknown: return .submit(try drafts.prepare(ProbeCommand(.redacts(AccessWorld.room, ProbeEvents.unknown)), in: room))
        case .cancellation: return .submit(try drafts.prepare(ProbeCommand(.cancels), in: nil))
        case .join: return .submit(try drafts.prepare(MembershipCommand(room: AccessWorld.room, action: .join(via: [])), in: room))
        case .kick: return .submit(try drafts.prepare(MembershipCommand(room: AccessWorld.room, action: .kick(AccessWorld.bob)), in: room))
        case .rename:
            return .submit(
                try drafts.prepare(
                    SetStateCommand(room: AccessWorld.room, eventType: try! EventType("m.room.name"), stateKey: StateKey(""), content: ["name": "Plans"]),
                    in: room))
        case .powerLevels:
            return .submit(
                try drafts.prepare(
                    SetStateCommand(
                        room: AccessWorld.room, eventType: try! EventType("m.room.power_levels"), stateKey: StateKey(""), content: ["users_default": 0]),
                    in: room))
        case .openDirectChat: return .submit(try drafts.prepare(OpenDMCommand(user: AccessWorld.bob), in: nil))
        case .charged: return .submit(try drafts.prepare(ProbeCommand(.acts(.converse)), in: nil), charges: [.newConversation])
        case .doneOnceLanded:
            guard !ProbeLanding.landed else {
                return .alreadyDone(ProbeOutcome(kind: OperationCode("none"), label: nil))
            }
            return .submit(try drafts.prepare(ProbeCommand(.acts(.converse)), in: nil))
        case .refusedOnceLanded:
            guard !ProbeLanding.landed else {
                throw .conversationNotFound
            }
            return .submit(try drafts.prepare(ProbeCommand(.acts(.converse)), in: nil))
        case .stepThenDone:
            guard ProbeLanding.landed else {
                return .afterFabricStep(try StepProbe.step(), try drafts.prepare(ProbeCommand(.acts(.converse)), in: nil))
            }
            return .alreadyDone(ProbeOutcome(kind: OperationCode("none"), label: nil))
        case .stepThenSubmit:
            guard ProbeLanding.landed else {
                return .afterFabricStep(try StepProbe.step(), try drafts.prepare(ProbeCommand(.acts(.converse)), in: nil))
            }
            return .submit(try drafts.prepare(ProbeCommand(.acts(.converse)), in: nil))
        case .stepThenRefused:
            guard ProbeLanding.landed else {
                return .afterFabricStep(try StepProbe.step(), try drafts.prepare(ProbeCommand(.acts(.converse)), in: nil))
            }
            throw .conversationNotFound
        case .submitThenStep:
            guard ProbeLanding.landed else {
                return .submit(try drafts.prepare(ProbeCommand(.acts(.converse)), in: nil))
            }
            return .afterFabricStep(try StepProbe.step(), try drafts.prepare(ProbeCommand(.acts(.converse)), in: nil))
        }
    }

    /// The kind that succeeded, and the probe's label for a probe.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> ProbeOutcome {
        guard operation.success.kind == ProbeCommand.kind else {
            return ProbeOutcome(kind: OperationCode(operation.success.kind.rawValue.replacingOccurrences(of: ".", with: "_")), label: nil)
        }
        return ProbeOutcome(kind: OperationCode("test_probe"), label: OperationCode(try operation.result(as: ProbeCommand.self).label))
    }
}

/// The `converse` probe tool.
typealias ConverseProbe = ProbeTool<ConverseMarker>
/// The `membership` probe tool.
typealias MembershipProbe = ProbeTool<MembershipMarker>
/// The `roomSettings` probe tool.
typealias RoomSettingsProbe = ProbeTool<RoomSettingsMarker>
/// The `moderation` probe tool.
typealias ModerationProbe = ProbeTool<ModerationMarker>
/// The `security` probe tool.
typealias SecurityProbe = ProbeTool<SecurityMarker>
/// The `account` probe tool.
typealias AccountProbe = ProbeTool<AccountMarker>

/// A test-only payload registered `.localOnly`, whose value names its class, so the local route is tested over a value
/// that resolves to `read` and one that does not.
struct LocalProbe: RegisteredCommandPayload {
    /// `test.localProbe`.
    static let kind = CommandKindID("test.localProbe")
    /// One encoding.
    static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The class the value acts in.
    let acts: ActionClass

    /// A value acting in `acts`.
    init(acts: ActionClass) {
        self.acts = acts
    }

    /// Decodes `{"class"}`.
    init(json: JSONView) throws(JSONDecodingError) {
        acts = try json.decode(ActionClass.self, at: "class")
    }

    /// Encodes `{"class"}`.
    func jsonValue() -> JSONValue {
        ["class": acts.jsonValue()]
    }

    /// The value's class.
    var actionClass: PayloadActionClass {
        .is(acts)
    }

    /// One row.
    var preview: CommandPreview {
        CommandPreview(rows: [], stepLine: .none)
    }

    /// Only the local route.
    static let submission = SubmissionRule.localOnly
    /// The agent submits it.
    static let consent = ConsentRule.agentSubmits
    /// None.
    static let failureReasons: [KindFailureReason] = []
    /// None.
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
    static func reading(afterIntentOf command: CommandID, payload: LocalProbe, after: AfterIntent, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> FinishedReading<ProbeSuccess>
    {
        .unknown
    }

    /// The shared reason.
    static func failure(of reason: TerminalReason, payload: LocalProbe, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> FailureMeaning {
        .shared
    }

    /// No preview from an intent.
    static func preview(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewLookup {
        .unavailable
    }
}

/// What a probe reader submits, by argument.
enum SubmitChoice: String, SchemaEnum, Hashable {
    /// Nothing.
    case nothing
    /// A raised `converse` probe.
    case raisedConverse = "raised_converse"
    /// A raised `membership` probe.
    case raisedMembership = "raised_membership"
    /// A local value resolving to `read`.
    case localRead = "local_read"
    /// A local value resolving to `converse`.
    case localConverse = "local_converse"
    /// A `.localOnly`-less kind through the local route (a `converse` probe).
    case localAnyContext = "local_any_context"
}

/// A query tool whose `mark` argument raises its scope to Read and Send in `converse`, and whose `submit` argument
/// chooses what it submits through `raised` or `local`.
enum ProbeReader: QueryTool {
    /// Arguments.
    struct Input: ToolInput {
        /// The account.
        let account: AccountRef?
        /// Whether to raise the scope.
        let mark: Bool
        /// What to submit.
        let submit: SubmitChoice
        /// The shape.
        static let shape = ObjectShape(
            Input.init(account:mark:submit:), .account(\.account), Field("mark", \.mark, doc: "Raise the scope.", default: false),
            Field("submit", \.submit, doc: "What to submit."))
    }

    /// Whether `raised` was present.
    struct Output: ToolOutput {
        /// Whether the body had a raised submitter.
        let raised: Bool
        /// The shape.
        static let shape = ObjectShape(Output.init(raised:), Field("raised", \.raised, doc: "Whether raised was present."))
    }

    static let name: ToolName = "probe_reader"
    static let title: StaticString = "Probe Reader"
    static let description: ToolDescription = "Submits what its submit argument names, for the framework tests."
    static let scope = ScopeRule<Input>.read.raising(to: .readAndSend, when: \.mark, effect: .reachesState, class: .converse)
    static let effect = ToolEffect.reads

    /// Submits what `submit` names.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        StepTrace.current?.record("body")
        switch input.submit {
        case .nothing: break
        case .raisedConverse: _ = try await context.raised?.submit(ProbeCommand(.acts(.converse)), in: nil)
        case .raisedMembership: _ = try await context.raised?.submit(ProbeCommand(.acts(.membership)), in: nil)
        case .localRead: _ = try await context.local.submit(LocalProbe(acts: .read), in: nil)
        case .localConverse: _ = try await context.local.submit(LocalProbe(acts: .converse), in: nil)
        case .localAnyContext: _ = try await context.local.submit(ProbeCommand(.acts(.read)), in: nil)
        }
        return Output(raised: context.raised != nil)
    }
}

/// One number of a page.
struct NumberItem: PageItem, ToolOutput, Hashable {
    /// The number.
    let value: Int64
    /// Filler that makes the item take room in the budget.
    let filler: UntrustedText?

    /// The page member.
    static let pageMember: FieldName = "numbers"
    /// The fields.
    static let shape = ObjectShape(
        NumberItem.init(value:filler:), Field("value", \.value, doc: "The number."), Field("filler", \.filler, doc: "Filler."))
}

/// The position after a number.
struct NumberPosition: TokenState, Hashable {
    /// The next number to send.
    let next: Int64

    /// A position.
    init(next: Int64) {
        self.next = next
    }

    /// Decodes `{"next"}`.
    init(json: JSONView) throws(JSONDecodingError) {
        next = try json.decode(Int64.self, at: "next")
    }

    /// Encodes `{"next"}`.
    func jsonValue() -> JSONValue {
        ["next": .number(JSONNumber(next))]
    }
}

/// A paged tool over the numbers `from` up to `from + count`, each with `width` characters of filler, so a test pages
/// a deterministic sequence and fills the budget at will (7.1).
enum NumberPages: PagedTool {
    /// Arguments.
    struct Input: ToolInput {
        /// The account.
        let account: AccountRef?
        /// The first number.
        let from: Int64
        /// How many numbers.
        let count: Int64
        /// Filler characters per item.
        let width: Int64
        /// The shape.
        static let shape = ObjectShape(
            Input.init(account:from:count:width:), .account(\.account), Field("from", \.from, doc: "The first number."),
            Field("count", \.count, doc: "How many numbers.", rule: .range(0...1_000)),
            Field("width", \.width, doc: "Filler characters per item.", rule: .range(0...40_000), default: 0))
    }

    typealias Item = NumberItem
    typealias Position = NumberPosition

    static let name: ToolName = "number_pages"
    static let title: StaticString = "Number Pages"
    static let description: ToolDescription = "Pages a sequence of numbers, for the framework tests."
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.readsLocalState
    static let pageSize = PageSize(standard: 4, maximum: 10)

    /// The numbers from the position, at most `limit` of them.
    static func page(_ input: Input, after position: NumberPosition?, limit: ToolPageLimit, _ context: QueryContext) async throws(ToolError)
        -> PageResult<NumberItem, NoSummary, NumberPosition>
    {
        let start = position?.next ?? input.from
        let end = input.from + input.count
        let last = min(start + Int64(limit.count), end)
        let filler = input.width > 0 ? UntrustedText(UserText(String(repeating: "x", count: Int(input.width)))) : nil
        let entries = (start..<max(start, last)).map { value in
            PageEntry(item: NumberItem(value: value, filler: filler), position: NumberPosition(next: value + 1))
        }
        return PageResult(entries: entries, summary: nil, continuation: last < end ? .more : .end)
    }
}

/// A command tool with an account gate and a room gate whose plan records itself and submits a `converse` probe, so
/// AA-T10 sees every step of a command call in order.
enum OrderedProbe: CommandTool {
    /// Arguments.
    struct Input: ToolInput {
        /// The account.
        let account: AccountRef?
        /// The conversation.
        let conversation: ConversationRef
        /// A label.
        let label: NameText
        /// The shape.
        static let shape = ObjectShape(
            Input.init(account:conversation:label:), .account(\.account), .conversation(\.conversation),
            Field("label", \.label, doc: "A label.", rule: .length(1...16)))
    }

    typealias Outcome = ProbeOutcome

    static let name: ToolName = "ordered_probe"
    static let title: StaticString = "Ordered Probe"
    static let description: ToolDescription = "Records its plan and submits a probe, for the framework tests."
    static let scope = ScopeRule<Input>.readAndSend
    static let actionClass = ActionClass.converse
    static let effect = ToolEffect.command(.adds)
    static let gate: ToolGate<Input> = .all([.account(.action(.setDisplayName)), .room(.membership([.joined]), at: \.conversation)])

    /// Records the plan and submits a probe.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<ProbeOutcome> {
        StepTrace.current?.record("body")
        return .submit(try context.drafts.prepare(ProbeCommand(.acts(.converse)), in: nil))
    }

    /// The kind that succeeded.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> ProbeOutcome {
        ProbeOutcome(kind: OperationCode("test_probe"), label: nil)
    }
}

/// A query tool whose body waits on a tracked stream that never yields until its task is cancelled, so the deadline
/// is the only way the call ends.
enum StalledRead: QueryTool {
    typealias Input = NoArguments.Input
    typealias Output = NoArguments.Output
    static let name: ToolName = "stalled_read"
    static let title: StaticString = "Stalled Read"
    static let description: ToolDescription = "Waits until its deadline, for the framework tests."
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.readsLocalState

    /// Signals its arrival, then waits until cancelled.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Arrivals.shared.arrive()
        let pair = TrackedStream<Void>.makeStream()
        var waiting = pair.stream.makeAsyncIterator()
        _ = await waiting.next()
        withExtendedLifetime(pair.continuation) {}
        return Output(accounts: 0)
    }
}

/// A command tool whose plan answers `already_done` naming the interaction route its context carries, so a test sees
/// the route each request got.
enum RouteProbe: CommandTool {
    /// Arguments.
    struct Input: ToolInput {
        /// The account.
        let account: AccountRef?
        /// The shape.
        static let shape = ObjectShape(Input.init(account:), .account(\.account))
    }

    typealias Outcome = ProbeOutcome

    static let name: ToolName = "route_probe"
    static let title: StaticString = "Route Probe"
    static let description: ToolDescription = "Names its interaction route, for the framework tests."
    static let scope = ScopeRule<Input>.readAndSend
    static let actionClass = ActionClass.converse
    static let effect = ToolEffect.command(.adds)

    /// The route, as an already-done outcome.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<ProbeOutcome> {
        let route =
            switch context.interaction.route {
            case .inputRequired: "input_required"
            case .legacyElicitation: "legacy_elicitation"
            case .tokenFallback: "token_fallback"
            }
        return .alreadyDone(ProbeOutcome(kind: OperationCode(route), label: nil))
    }

    /// Never reached: the plan submits nothing.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> ProbeOutcome {
        ProbeOutcome(kind: OperationCode("none"), label: nil)
    }
}

/// Counts bodies that reached their wait, without holding them, so a test knows a call is inside its body before it
/// moves the clock.
final class Arrivals: Sendable {
    /// The one counter.
    static let shared = Arrivals()

    /// The arrivals and the waiters for a count.
    private let state = Mutex(ArrivalState())

    /// One more arrival; wakes the waiters it satisfies.
    func arrive() {
        let ready = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.count += 1
            let count = state.count
            let ready = state.waiters.filter { $0.count <= count }.map(\.resume)
            state.waiters.removeAll { $0.count <= count }
            return ready
        }
        ready.forEach { $0.resume() }
    }

    /// Returns once `count` arrivals happened in all.
    func reached(_ count: Int) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let now = state.withLock { state -> Bool in
                guard state.count < count else {
                    return true
                }
                state.waiters.append(ArrivalWaiter(count: count, resume: continuation))
                return false
            }
            if now {
                continuation.resume()
            }
        }
    }

    /// The arrivals so far.
    var count: Int {
        state.withLock { $0.count }
    }
}

/// The state of `Arrivals`.
private struct ArrivalState {
    /// Arrivals so far.
    var count = 0
    /// Waiters for a count.
    var waiters: [ArrivalWaiter] = []
}

/// One waiter for a number of arrivals.
private struct ArrivalWaiter {
    /// The count.
    let count: Int
    /// Its continuation.
    let resume: CheckedContinuation<Void, Never>
}

/// A query tool that asks the homeserver (its latency class) and waits until its deadline, so the deadline answers
/// `server_unreachable` naming the account's server.
enum StalledDirectoryRead: QueryTool {
    /// Arguments.
    struct Input: ToolInput {
        /// The account.
        let account: AccountRef?
        /// The shape.
        static let shape = ObjectShape(Input.init(account:), .account(\.account))
    }

    typealias Output = NoArguments.Output
    static let name: ToolName = "stalled_directory_read"
    static let title: StaticString = "Stalled Directory Read"
    static let description: ToolDescription = "Waits on the server until its deadline, for the framework tests."
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.reads
    static let latency = LatencyClass.homeserverRead
    static let deadline = ToolDeadline.seconds(8)

    /// Signals its arrival, then waits until cancelled.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        try await StalledRead.run(NoArguments.Input(), context)
    }
}

/// A tool that waits (its effect), so a call of it holds no activity assertion (5.9 step 12).
enum WaitingProbe: QueryTool {
    typealias Input = NoArguments.Input
    typealias Output = NoArguments.Output
    static let name: ToolName = "waiting_probe"
    static let title: StaticString = "Waiting Probe"
    static let description: ToolDescription = "Answers at once with a wait's effect, for the framework tests."
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.waits

    /// Answers at once.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(accounts: Int64(context.accounts.count))
    }
}
