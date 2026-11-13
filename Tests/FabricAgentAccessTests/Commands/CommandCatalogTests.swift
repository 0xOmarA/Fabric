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
import FabricTestScratchTesting
import FabricWork
import Testing

/// AA-T8's legs for command and paged tools (agent access 5.8): a command tool declares a command effect at Read and
/// Send, has an account field and no raising rule, and gains `client_request_id` and `wait_seconds`; a paged tool has
/// a usable page size and an account field and gains `cursor` and `limit`; no input field may take a framework
/// argument's name; the framework's operation tools only read or withdraw.
@Suite(.scratchDirectory)
struct CommandCatalogTests {
    /// The well-formed command and paged tools build, and their listed inputs carry the framework's arguments.
    @Test func commandAndPagedToolsBuildWithTheirFrameworkArguments() throws {
        // Arrange
        let catalog = try AccessCatalog {
            ConverseProbe.self
            NumberPages.self
        }

        // Act
        let command = try #require(catalog.tool(named: "probe_converse")?.descriptor)
        let paged = try #require(catalog.tool(named: "number_pages")?.descriptor)

        // Assert
        #expect(command.frameworkFields.map(\.name.rawValue) == ["client_request_id", "wait_seconds", "confirmation"])
        #expect(paged.frameworkFields.map(\.name.rawValue) == ["cursor", "limit"])
        #expect(Self.properties(command.inputSchema).contains("client_request_id"))
        #expect(Self.properties(command.inputSchema).contains("confirmation"))
        #expect(Self.properties(paged.inputSchema).contains("cursor"))
        #expect(command.inputFields.map(\.name.rawValue) == ["account", "plan", "label"])
    }

    /// Each broken declaration is refused with its own failure: a command tool with Read Only scope, one without a
    /// command effect, one without an account field; a paged tool whose default passes its maximum, and one without an
    /// account field; an input field named like a framework argument.
    @Test func brokenCommandAndPagedDeclarationsAreRefused() {
        // Arrange
        var failures: [CatalogFailure?] = []

        // Act
        failures.append(Self.failure { () throws(CatalogFailure) in try AccessCatalog(entries: [.tool(ReadScopedCommand.self)]) })
        failures.append(Self.failure { () throws(CatalogFailure) in try AccessCatalog(entries: [.tool(QueryEffectCommand.self)]) })
        failures.append(Self.failure { () throws(CatalogFailure) in try AccessCatalog(entries: [.tool(AccountlessCommand.self)]) })
        failures.append(Self.failure { () throws(CatalogFailure) in try AccessCatalog(entries: [.tool(OversizedPages.self)]) })
        failures.append(Self.failure { () throws(CatalogFailure) in try AccessCatalog(entries: [.tool(AccountlessPages.self)]) })
        failures.append(Self.failure { () throws(CatalogFailure) in try AccessCatalog(entries: [.tool(CursorFieldPages.self)]) })

        // Assert
        #expect(
            failures == [
                .commandBelowReadAndSend("read_scoped_command"), .commandWithoutCommandEffect("query_effect_command"),
                .accountFieldMissing("accountless_command"), .pageSize("oversized_pages"), .accountFieldMissing("accountless_pages"),
                .frameworkArgumentTaken("cursor_field_pages"),
            ])
    }

    /// The production catalog builds with the two framework tools, listed in the index's order, `get_operation` at
    /// Read Only and `cancel_operation` at Read and Send; every command tool, whatever its name, is at Read and Send and
    /// every query and paged tool at Read Only, read from the catalog itself, so a new tool is checked with no edit here.
    /// Every tool is listed whatever its form: the writing tools are command tools, so a listing of the operation tools
    /// alone holds none of them. The floors of `ProductionToolFloor` catch a tool of agent access 15 going missing.
    @Test func productionCatalogHoldsTheFrameworkOperationTools() throws {
        // Arrange
        let catalog = try AccessCatalog.production()

        // Act
        let descriptors = catalog.descriptors
        let tools = descriptors.map { "\($0.name.rawValue):\($0.baseScope.rawValue)" }
        let writing = descriptors.filter(\.isCommand)
        let reading = descriptors.filter(\.isReading)

        // Assert
        #expect(tools.filter { $0.hasPrefix("cancel_operation:") || $0.hasPrefix("get_operation:") } == ["cancel_operation:readAndSend", "get_operation:read"])
        #expect(writing.filter { $0.baseScope != .readAndSend }.map(\.name.rawValue) == [])
        #expect(reading.filter { $0.baseScope != .read }.map(\.name.rawValue) == [])
        #expect(writing.count + reading.count + 2 == descriptors.count)
        #expect(
            writing.count >= ProductionToolFloor.commandTools,
            ProductionToolFloor.missing("command tools", found: writing.count, floor: ProductionToolFloor.commandTools))
        #expect(
            reading.count >= ProductionToolFloor.readingTools,
            ProductionToolFloor.missing("reading tools", found: reading.count, floor: ProductionToolFloor.readingTools))
    }

    /// The failure `build` throws, or `nil` when it builds.
    private static func failure(_ build: () throws(CatalogFailure) -> AccessCatalog) -> CatalogFailure? {
        do throws(CatalogFailure) {
            _ = try build()
            return nil
        } catch {
            return error
        }
    }

    /// The property names of an object schema.
    private static func properties(_ schema: JSONValue) -> [String] {
        guard case .object(let root) = schema, case .object(let properties)? = root["properties"] else {
            return []
        }
        return properties.members.map(\.key.rawValue)
    }
}

/// A command tool at Read Only scope, in the one class Read Only admits.
private enum ReadScopedCommand: CommandTool {
    typealias Input = RouteProbe.Input
    typealias Outcome = ProbeOutcome
    static let name: ToolName = "read_scoped_command"
    static let title: StaticString = "Read Scoped"
    static let description: ToolDescription = "Broken."
    static let scope = ScopeRule<Input>.read
    static let actionClass = ActionClass.read
    static let effect = ToolEffect.command(.adds)

    /// Never run.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<ProbeOutcome> {
        .alreadyDone(ProbeOutcome(kind: OperationCode("none"), label: nil))
    }

    /// Never run.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> ProbeOutcome {
        ProbeOutcome(kind: OperationCode("none"), label: nil)
    }
}

/// A command tool that declares a read effect.
private enum QueryEffectCommand: CommandTool {
    typealias Input = RouteProbe.Input
    typealias Outcome = ProbeOutcome
    static let name: ToolName = "query_effect_command"
    static let title: StaticString = "Query Effect"
    static let description: ToolDescription = "Broken."
    static let scope = ScopeRule<Input>.readAndSend
    static let actionClass = ActionClass.converse
    static let effect = ToolEffect.reads

    /// Never run.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<ProbeOutcome> {
        .alreadyDone(ProbeOutcome(kind: OperationCode("none"), label: nil))
    }

    /// Never run.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> ProbeOutcome {
        ProbeOutcome(kind: OperationCode("none"), label: nil)
    }
}

/// A command tool with no account field.
private enum AccountlessCommand: CommandTool {
    typealias Input = NoArguments.Input
    typealias Outcome = ProbeOutcome
    static let name: ToolName = "accountless_command"
    static let title: StaticString = "Accountless"
    static let description: ToolDescription = "Broken."
    static let scope = ScopeRule<Input>.readAndSend
    static let actionClass = ActionClass.converse
    static let effect = ToolEffect.command(.adds)

    /// Never run.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<ProbeOutcome> {
        .alreadyDone(ProbeOutcome(kind: OperationCode("none"), label: nil))
    }

    /// Never run.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> ProbeOutcome {
        ProbeOutcome(kind: OperationCode("none"), label: nil)
    }
}

/// A paged tool whose default passes its maximum.
private enum OversizedPages: PagedTool {
    typealias Input = NumberPages.Input
    typealias Item = NumberItem
    typealias Position = NumberPosition
    static let name: ToolName = "oversized_pages"
    static let title: StaticString = "Oversized"
    static let description: ToolDescription = "Broken."
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.readsLocalState
    static let pageSize = PageSize(standard: 30, maximum: 20)

    /// Never run.
    static func page(_ input: Input, after position: NumberPosition?, limit: ToolPageLimit, _ context: QueryContext) async throws(ToolError)
        -> PageResult<NumberItem, NoSummary, NumberPosition>
    {
        PageResult(entries: [], summary: nil, continuation: .end)
    }
}

/// A paged tool with no account field.
private enum AccountlessPages: PagedTool {
    typealias Input = NoArguments.Input
    typealias Item = NumberItem
    typealias Position = NumberPosition
    static let name: ToolName = "accountless_pages"
    static let title: StaticString = "Accountless"
    static let description: ToolDescription = "Broken."
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.readsLocalState
    static let pageSize = PageSize(standard: 4, maximum: 10)

    /// Never run.
    static func page(_ input: Input, after position: NumberPosition?, limit: ToolPageLimit, _ context: QueryContext) async throws(ToolError)
        -> PageResult<NumberItem, NoSummary, NumberPosition>
    {
        PageResult(entries: [], summary: nil, continuation: .end)
    }
}

/// A paged tool whose input has its own `cursor` field.
private enum CursorFieldPages: PagedTool {
    /// Arguments.
    struct Input: ToolInput {
        /// The account.
        let account: AccountRef?
        /// A field named like the framework's.
        let cursor: Int64
        /// The shape.
        static let shape = ObjectShape(Input.init(account:cursor:), .account(\.account), Field("cursor", \.cursor, doc: "Taken."))
    }

    typealias Item = NumberItem
    typealias Position = NumberPosition
    static let name: ToolName = "cursor_field_pages"
    static let title: StaticString = "Cursor Field"
    static let description: ToolDescription = "Broken."
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.readsLocalState
    static let pageSize = PageSize(standard: 4, maximum: 10)

    /// Never run.
    static func page(_ input: Input, after position: NumberPosition?, limit: ToolPageLimit, _ context: QueryContext) async throws(ToolError)
        -> PageResult<NumberItem, NoSummary, NumberPosition>
    {
        PageResult(entries: [], summary: nil, continuation: .end)
    }
}
