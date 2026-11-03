import FabricAgentAccess
import FabricCore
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
        // Arrange
        let catalog = try AccessCatalog.production()

        // Act
        let names = catalog.descriptors.map(\.name)

        // Assert
        #expect(Set(names).count == names.count)
        #expect(names.allSatisfy { $0.isValid })
    }

    /// A tool with no arguments lists the empty object schema of 5.2.
    @Test func toolWithNoArgumentsHasTheEmptyObjectSchema() throws {
        // Arrange
        let catalog = try AccessCatalog { NoArguments.self }

        // Act
        let schema = catalog.descriptors.first?.inputSchema

        // Assert
        #expect(schema == ["type": "object", "additionalProperties": false])
    }

    /// Each broken declaration is refused with its own failure: a name outside the grammar, a query tool in a class
    /// Read Only refuses, a raise into a class that needs a Fabric step, a choice gate missing a case, a domain code
    /// equal to a common code, and two tools with one name.
    @Test func brokenDeclarationsAreRefused() throws {
        // Arrange
        let entries: [[AccessCatalogEntry]] = [
            [.tool(BadName.self)], [.tool(ModeratingQuery.self)], [.tool(RaiseIntoModeration.self)], [.tool(PartialChoice.self)],
            [.tool(ReusedCode.self)], [.tool(NoArguments.self), .tool(NoArguments.self)],
        ]

        // Act
        let failures = entries.map(Self.failure(building:))

        // Assert
        #expect(
            failures == [
                .invalidName("Bad-Name"), .classRefusedAtScope("moderating_query", .moderation),
                .raiseNeedsStep("raise_into_moderation", "kick"), .partialChoice("partial_choice"),
                .invalidDomainCode("reused_code", "busy"), .duplicateName("no_arguments"),
            ])
    }

    /// A room gate and a raising rule are decided under the one account step 8 resolves, so a tool with either and no
    /// account field is refused: with two accounts it would resolve none, and one account's room or power levels would
    /// decide for the other.
    @Test func roomGatesAndRaisesNeedAnAccountField() throws {
        // Arrange
        let entries: [[AccessCatalogEntry]] = [[.tool(RoomGateWithoutAccount.self)], [.tool(RaiseWithoutAccount.self)], [.tool(GatedRoomRead.self)]]

        // Act
        let failures = entries.map(Self.failure(building:))

        // Assert
        #expect(failures == [.accountFieldMissing("room_gate_without_account"), .accountFieldMissing("raise_without_account"), nil])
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

    /// The classes the catalog offers at a scope are the classes of its tools the scope admits, a raising rule's
    /// class included: Read Only offers `read`, Read and Send also `converse`.
    @Test func offeredClassesCountRaisingRules() throws {
        // Arrange
        let catalog = try AccessCatalog {
            GatedRoomRead.self
            NoArguments.self
        }

        // Act
        let readOnly = catalog.offeredClasses(at: .read)
        let readAndSend = catalog.offeredClasses(at: .readAndSend)

        // Assert
        #expect(readOnly == [.read])
        #expect(readAndSend == [.read, .converse])
    }
}

/// A tool whose name breaks the grammar.
private enum BadName: QueryTool {
    typealias Input = NoArguments.Input
    typealias Output = NoArguments.Output
    static let name: ToolName = "Bad-Name"
    static let title: StaticString = "Bad"
    static let description: ToolDescription = "Refused."
    static let scope = ScopeRule<Input>.read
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
    static let scope = ScopeRule<Input>.read
    static let actionClass = ActionClass.moderation
    static let effect = ToolEffect.reads

    /// Never runs.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(accounts: 0)
    }
}

/// A query tool whose raising rule acts in `moderation`, which needs a Fabric step.
private enum RaiseIntoModeration: QueryTool {
    /// The account and one Boolean argument.
    struct Input: ToolInput {
        /// The account.
        let account: AccountRef?
        /// Whether to kick.
        let kick: Bool
        /// The shape.
        static let shape = ObjectShape(Input.init(account:kick:), .account(\.account), Field("kick", \.kick, doc: "Kick.", default: false))
    }

    typealias Output = NoArguments.Output
    static let name: ToolName = "raise_into_moderation"
    static let title: StaticString = "Raise"
    static let description: ToolDescription = "Refused."
    static let scope = ScopeRule<Input>.read.raising(to: .readAndSend, when: \.kick, effect: .removes, class: .moderation)
    static let effect = ToolEffect.reads

    /// Never runs.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(accounts: 0)
    }
}

/// Two answers, one of which has a gate.
private enum Answer: String, SchemaEnum, Hashable {
    /// Yes.
    case yes
    /// No.
    case no
}

/// A choice gate that covers only `yes`.
private enum PartialChoice: QueryTool {
    /// One enum argument.
    struct Input: ToolInput {
        /// The answer.
        let answer: Answer
        /// The shape.
        static let shape = ObjectShape(Input.init(answer:), Field("answer", \.answer, doc: "The answer."))
    }

    typealias Output = NoArguments.Output
    static let name: ToolName = "partial_choice"
    static let title: StaticString = "Partial"
    static let description: ToolDescription = "Refused."
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.reads
    static let gate: ToolGate<Input> = .choice(ChoiceGate(\Input.answer, [.yes: .always]))

    /// Never runs.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(accounts: 0)
    }
}

/// A domain failure reusing a common code.
private enum ReusedFailure: ToolDomainFailure {
    /// `busy`, which `ToolError` owns.
    case busy

    /// The clashing registration.
    var registration: DomainFailureRegistration {
        DomainFailureRegistration(code: "busy", retryable: true, template: "Busy.")
    }
}

/// A tool whose domain failure reuses a common code.
private enum ReusedCode: QueryTool {
    typealias Input = NoArguments.Input
    typealias Output = NoArguments.Output
    typealias Failure = ReusedFailure
    static let name: ToolName = "reused_code"
    static let title: StaticString = "Reused"
    static let description: ToolDescription = "Refused."
    static let scope = ScopeRule<Input>.read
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
        /// The conversation.
        let conversation: ConversationRef
        /// The shape.
        static let shape = ObjectShape(Input.init(conversation:), .conversation(\.conversation))
    }

    typealias Output = NoArguments.Output
    static let name: ToolName = "room_gate_without_account"
    static let title: StaticString = "Room Gate Without Account"
    static let description: ToolDescription = "Refused."
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.reads
    static let gate: ToolGate<Input> = .room(.membership([.joined]), at: \.conversation)

    /// Never runs.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(accounts: 0)
    }
}

/// A tool whose raising rule acts in `converse` with no account field.
private enum RaiseWithoutAccount: QueryTool {
    /// One Boolean argument.
    struct Input: ToolInput {
        /// Whether to publish a read receipt.
        let markAsRead: Bool
        /// The shape.
        static let shape = ObjectShape(Input.init(markAsRead:), Field("mark_as_read", \.markAsRead, doc: "Publish a read receipt.", default: false))
    }

    typealias Output = NoArguments.Output
    static let name: ToolName = "raise_without_account"
    static let title: StaticString = "Raise Without Account"
    static let description: ToolDescription = "Refused."
    static let scope = ScopeRule<Input>.read.raising(to: .readAndSend, when: \.markAsRead, effect: .reachesState, class: .converse)
    static let effect = ToolEffect.reads

    /// Never runs.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(accounts: 0)
    }
}
