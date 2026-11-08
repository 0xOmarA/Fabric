import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricRuntime
import FabricStore
import FabricSync
import FabricWork

/// The test-only catalog entries the composition tests add to production's: no production tool waits on the event hub,
/// reads exactly one store row or charges a daily quota yet (W12.8 brings the initial tools).
enum HostTestTools {
    /// Production's entries plus the test-only ones.
    static var entries: [AccessCatalogEntry] {
        AccessCatalog.productionEntries + [.tool(EventWaitProbe.self), .tool(ReadOneRow.self), .tool(QuotaProbe.self), .eventKind(TestMessageEvent.self)]
    }
}

/// `test_message`: every `m.room.message` placed in a room the client's grant shows, with its conversation.
enum TestMessageEvent: AccessEventKind {
    /// The conversation.
    struct Payload: ToolOutput {
        /// The conversation.
        let conversation: RoomId

        /// The shape.
        static let shape = ObjectShape(Payload.init(conversation:), Field("conversation", \.conversation, doc: "The conversation."))
    }

    /// `test_message`.
    static let name: EventKindName = "test_message"
    /// The documentation line.
    static let summary: StaticString = "A message, for the composition tests."
    /// It refines nothing.
    static let refines: EventKindName? = nil
    /// Placed messages.
    static let arrivals = ArrivalFilter.roomEvent(["m.room.message"])
    /// It never changes the conversation list.
    static let changesConversationList = false

    /// The arrival's room.
    static func derive(_ arrival: JournalArrival, _ reads: any DerivationReads) async throws(ToolError) -> Payload? {
        arrival.room.map(Payload.init(conversation:))
    }

    /// It touches no resource.
    static func touches(_ payload: Payload, arrival: JournalArrival, account: UserId) -> [ResourceURI] {
        []
    }

    /// Never pushed on a channel.
    static func channelLine(_ payload: Payload, account: UserId) -> ChannelLine? {
        nil
    }
}

/// `test_wait_events`: waits on the event hub (`QueryContext.events`) for `test_message` on every granted account and
/// answers how many came.
enum EventWaitProbe: QueryTool {
    /// No arguments.
    struct Input: ToolInput {
        /// The shape.
        static let shape = ObjectShape(Input.init)
    }

    /// How many events the wait answered.
    struct Output: ToolOutput {
        /// The count.
        let events: Int64

        /// The shape.
        static let shape = ObjectShape(Output.init(events:), Field("events", \.events, doc: "How many events came."))
    }

    static let name: ToolName = "test_wait_events"
    static let title: StaticString = "Test Wait Events"
    static let description: ToolDescription = "Waits for test messages, for the composition tests."
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.waits

    /// One wait of at most 15 seconds of the injected clock, from now.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        let result = try await context.events.wait(kinds: [TestMessageEvent.name], includeMyOwn: true, after: nil, timeout: .seconds(15))
        return Output(events: Int64(result.events.count))
    }
}

/// `test_read_one_row`: one statement reading one row of the resolved account's store.
enum ReadOneRow: QueryTool {
    /// The account.
    struct Input: ToolInput {
        /// The account, when the client has several.
        let account: AccountRef?

        /// The shape.
        static let shape = ObjectShape(Input.init(account:), .account(\.account))
    }

    /// The row's value.
    struct Output: ToolOutput {
        /// The value.
        let value: Int64

        /// The shape.
        static let shape = ObjectShape(Output.init(value:), Field("value", \.value, doc: "The value read."))
    }

    static let name: ToolName = "test_read_one_row"
    static let title: StaticString = "Test Read One Row"
    static let description: ToolDescription = "Reads one row of the account's store, for the composition tests."
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.readsLocalState

    /// The value of `OneRowQuery`.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        let model = try await context.account().read(OneRowModel.self)
        do {
            return Output(value: try await model.value())
        } catch {
            throw ToolError(store: error)
        }
    }
}

/// An account-wide read model of one statement returning one row.
struct OneRowModel: AgentReadable {
    /// The account's readers.
    let scope: AccountReadScope

    /// The model over `scope`.
    init(scope: AccountReadScope) {
        self.scope = scope
    }

    /// The one row's value.
    func value() async throws(StoreFailure) -> Int64 {
        try await scope.readers.read { snapshot throws(StoreFailure) -> Int64 in try snapshot.query(OneRowQuery.one, NoBindings()).first ?? 0 }.value
    }
}

/// `SELECT 1`: one statement, one row.
enum OneRowQuery: StoreQuery {
    /// The query.
    case one

    /// No parameters.
    typealias Bindings = NoBindings
    /// The value.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT 1" }
    /// `work`, which every account store holds.
    var module: SchemaModuleID { SchemaModuleID("work") }
}

/// `test_quota_probe`: a command in the `send` rate class, whose daily quota the gateway charges on the account's
/// homeserver day; it plans a display-name edit and is answered without waiting (`wait_seconds: 0`).
enum QuotaProbe: CommandTool {
    /// The account.
    struct Input: ToolInput {
        /// The account, when the client has several.
        let account: AccountRef?

        /// The shape.
        static let shape = ObjectShape(Input.init(account:), .account(\.account))
    }

    /// Nothing.
    struct Outcome: ToolOutput {
        /// The shape.
        static let shape = ObjectShape(Outcome.init)
    }

    static let name: ToolName = "test_quota_probe"
    static let title: StaticString = "Test Quota Probe"
    static let description: ToolDescription = "Changes the display name in the send class, for the composition tests."
    static let scope = ScopeRule<Input>.readAndSend
    static let actionClass = ActionClass.profile
    static let effect = ToolEffect.command(.replaces)
    static let rate = AccessRateClass.send

    /// A display-name edit.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<Outcome> {
        .submit(try context.drafts.prepare(AccountOperationCommand(ProfileEditOperation.set(field: "displayname", value: "Probe")), in: nil))
    }

    /// Nothing.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> Outcome {
        Outcome()
    }
}

/// A test-only registration of `account.deleteDevices` for the operations agent access reads (6.3), whose
/// `reading(of:in:)` each conformer chooses: no production kind of agent access's table deletes devices yet, and none
/// registers a `.command` answer.
protocol DeleteDevicesRegistration: RegisteredCommandPayload where Success == ProbeSuccess {
    /// The command.
    var command: AccountOperationCommand<DeleteDevicesOperation> { get }

    /// The registration of `command`.
    init(command: AccountOperationCommand<DeleteDevicesOperation>)
}

extension DeleteDevicesRegistration {
    /// `account.deleteDevices`.
    static var kind: CommandKindID { AccountOperationCommand<DeleteDevicesOperation>.kind }
    /// The command's versions.
    static var payloadVersions: DeclaredPayloadVersions { AccountOperationCommand<DeleteDevicesOperation>.payloadVersions }

    /// The kinds the registered table holds: production's and this one.
    static func table() throws -> RegisteredKinds {
        try RegisteredKinds(AgentAccessKinds.registrations + [KindRegistration(Self.self, intentKinds: [DeleteDevicesOperation.kindID])])
    }

    /// Decodes the command.
    init(json: JSONView) throws(JSONDecodingError) {
        self.init(command: try AccountOperationCommand(json: json))
    }

    /// Encodes the command.
    func jsonValue() -> JSONValue {
        command.jsonValue()
    }

    /// Never offered to a tool.
    var actionClass: PayloadActionClass { .is(.profile) }
    /// Nothing to show.
    var preview: CommandPreview { CommandPreview(rows: [], stepLine: .none) }
    /// Any context.
    static var submission: SubmissionRule { .anyContext }
    /// Never a step.
    static var consent: ConsentRule { .agentSubmits }
    /// None.
    static var failureReasons: [KindFailureReason] { [] }
    /// None.
    static var waits: [RegisteredWait] { [] }
    /// Before import only.
    static var cancelRule: CancelRule { .beforeImportOnly }

    /// Never read.
    static func reading(afterIntentOf command: CommandID, payload: Self, after: AfterIntent, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> FinishedReading<ProbeSuccess>
    {
        .unknown
    }

    /// The shared meaning.
    static func failure(of reason: TerminalReason, payload: Self, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> FailureMeaning {
        .shared
    }

    /// None.
    static func preview(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewLookup {
        .unavailable
    }
}

/// `account.deleteDevices` read through its intent: a UIA park reads as the shared `needsUser` of the park, whose
/// registered answer is the authentication sheet.
struct DeleteDevicesProbe: DeleteDevicesRegistration {
    /// The command.
    let command: AccountOperationCommand<DeleteDevicesOperation>

    /// The registration of `command`.
    init(command: AccountOperationCommand<DeleteDevicesOperation>) {
        self.command = command
    }

    /// The intent's own reading.
    static func reading(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KindReading<ProbeSuccess> {
        .followIntent
    }
}

/// `account.deleteDevices` whose pending intent waits for the user in a record sheet (as a verification flow's emoji do,
/// with no park), whose confirming control submits `sync.editSharedDocument` (a `.command` answer, which no production
/// kind registers yet): the edit's requests show on the homeserver that the answer was submitted and imported.
struct DeleteDevicesRecordProbe: DeleteDevicesRegistration {
    /// The command.
    let command: AccountOperationCommand<DeleteDevicesOperation>

    /// The registration of `command`.
    init(command: AccountOperationCommand<DeleteDevicesOperation>) {
        self.command = command
    }

    /// A pending intent waits for the record sheet's answer; any other reads through its intent.
    static func reading(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KindReading<ProbeSuccess> {
        guard case .pending = intent.state else {
            return .followIntent
        }
        return .needsUser(
            NeedsUserReason(
                wait: .forYouInFabric, sentence: "Confirm in Fabric.", destination: .record(RecordSheetName("probe"), RecordReference("probe")),
                answer: .command(EditSharedDocumentCommand.kind)))
    }
}

/// A success value no test reads.
struct ProbeSuccess: KindSuccess {
    /// Nothing.
    init() {}

    /// Decodes nothing.
    init(json: JSONView) throws(JSONDecodingError) {}

    /// Encodes nothing.
    func jsonValue() -> JSONValue {
        [:]
    }
}
