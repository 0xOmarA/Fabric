import FabricAgentAccess
import FabricJSON
import FabricMCP
import FabricRuntime
import FabricTestScratchTesting
import FabricWork
import Testing

/// The catalog's build-time checks (agent access 5.8): a broken definition throws and never ships.
@Suite(.scratchDirectory)
struct CatalogTests {
    /// The production catalog builds (its index is generated from the tool files).
    @Test func productionCatalogBuilds() throws {
        let catalog = try AccessCatalog.production()

        let names = catalog.descriptors.map(\.name)

        #expect(Set(names).count == names.count)
        #expect(names.allSatisfy { $0.isValid })
    }

    /// A tool with no arguments lists the empty object schema of 5.2.
    @Test func toolWithNoArgumentsHasTheEmptyObjectSchema() throws {
        let catalog = try AccessCatalog { NoArguments.self }

        let schema = catalog.descriptors.first?.inputSchema

        #expect(schema == ["type": "object", "additionalProperties": false])
    }

    @Test func duplicateNamesAndUnauthorizedClassesAreRefused() throws {
        let entries: [[AccessCatalogEntry]] = [
            [.tool(BadName.self)], [.tool(ModeratingQuery.self)],
            [.tool(NoArguments.self), .tool(NoArguments.self)],
        ]

        let failures = entries.map(Self.failure(building:))

        #expect(
            failures == [
                .invalidName("Bad-Name"), .classRefusedAtScope("moderating_query", .moderation),
                .duplicateName("no_arguments"),
            ])
    }

    @Test func roomGatesNeedAnAccountField() throws {
        #expect(Self.failure(building: [.tool(RoomGateWithoutAccount.self)]) == .accountFieldMissing("room_gate_without_account"))
    }

    /// The failure building `entries` throws, or `nil` when it builds.
    private static func failure(building entries: [AccessCatalogEntry]) -> CatalogFailure? {
        do throws(CatalogFailure) {
            _ = try AccessCatalog(entries: entries)
            return nil
        } catch {
            return error
        }
    }
}

/// A tool whose name breaks the grammar.
private enum BadName: QueryTool {
    typealias Input = NoArguments.Input
    typealias Output = NoArguments.Output
    static let name: ToolName = "Bad-Name"
    static let title: StaticString = "Bad"
    static let description: ToolDescription = "Refused."
    static let effect = ToolEffect.readsLocalState

    /// Never runs.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(accounts: 0)
    }
}

/// A query tool declared in `moderation`, which Read Only refuses.
private enum ModeratingQuery: QueryTool {
    typealias Input = NoArguments.Input
    typealias Output = NoArguments.Output
    static let name: ToolName = "moderating_query"
    static let title: StaticString = "Moderating Query"
    static let description: ToolDescription = "Refused."
    static let actionClass = ActionClass.moderation
    static let effect = ToolEffect.reads

    /// Never runs.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(accounts: 0)
    }
}

/// A room-gated tool with no account field.
private enum RoomGateWithoutAccount: QueryTool {
    /// One conversation argument.
    struct Input: ToolInput {
        let conversation: ConversationRef
        static let shape = ObjectShape(Input.init(conversation:), .conversation(\.conversation))
    }

    typealias Output = NoArguments.Output
    static let name: ToolName = "room_gate_without_account"
    static let title: StaticString = "Room Gate Without Account"
    static let description: ToolDescription = "Refused."
    static let effect = ToolEffect.reads
    static let gate = ToolGate<Input>(in: \.conversation, requiring: [.membership([.joined])])

    /// Never runs.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(accounts: 0)
    }
}
