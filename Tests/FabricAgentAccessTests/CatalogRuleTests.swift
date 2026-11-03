import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricRuntime
import FabricTestScratchTesting
import FabricWork
import Testing

/// The catalog's remaining build-time checks (agent access 5.2, 5.8): each input schema rule and each descriptor rule
/// refuses its own broken declaration with its own failure, and the declaration one step inside each bound builds.
@Suite(.scratchDirectory)
struct CatalogRuleTests {
    /// The failure building `entries` throws, or `nil` when it builds.
    private static func failure(building entries: [AccessCatalogEntry]) -> CatalogFailure? {
        do throws(CatalogFailure) {
            _ = try AccessCatalog(entries: entries)
            return nil
        } catch {
            return error
        }
    }

    /// An input schema with a combinator (in a field or in an array's items), a `$ref`, an object open to other
    /// members, objects nested four levels below the root or a property name outside the grammar is refused, each
    /// naming its rule; objects nested three levels below the root build.
    @Test func inputSchemasBreakingTheSchemaRulesAreRefused() throws {
        // Arrange
        let entries: [[AccessCatalogEntry]] = [
            [.tool(SchemaProbe<CombinatorSchema>.self)], [.tool(SchemaProbe<ItemsCombinatorSchema>.self)],
            [.tool(SchemaProbe<ReferenceSchema>.self)], [.tool(SchemaProbe<OpenObjectSchema>.self)],
            [.tool(SchemaProbe<FourLevelsSchema>.self)], [.tool(SchemaProbe<PropertyNameSchema>.self)],
            [.tool(SchemaProbe<ThreeLevelsSchema>.self)],
        ]

        // Act
        let failures = entries.map(Self.failure(building:))

        // Assert
        #expect(
            failures == [
                .inputSchema("combinator_schema", .combinator), .inputSchema("items_combinator_schema", .combinator),
                .inputSchema("reference_schema", .reference), .inputSchema("open_object_schema", .openObject),
                .inputSchema("four_levels_schema", .tooDeep), .inputSchema("property_name_schema", .propertyName), nil,
            ])
    }

    /// A raising rule naming no field, two account fields, a raise below the base scope, a field name outside the
    /// grammar, an undocumented field, two fields with one name, an empty or 1,201-character description, an empty
    /// title, a command effect on a query tool and a query tool above Read Only are each refused with their own
    /// failure; a description of exactly 1,200 characters builds.
    @Test func declarationsBreakingTheDescriptorRulesAreRefused() throws {
        // Arrange
        let entries: [[AccessCatalogEntry]] = [
            [.tool(UnknownArgumentRaise.self)], [.tool(TwoAccountFields.self)], [.tool(RaiseBelowBase.self)], [.tool(BadFieldName.self)],
            [.tool(UndocumentedField.self)], [.tool(DuplicateField.self)], [.tool(EmptyDescription.self)], [.tool(LongDescription.self)],
            [.tool(UntitledTool.self)], [.tool(CommandingQuery.self)], [.tool(SendingQuery.self)], [.tool(FullDescription.self)],
        ]

        // Act
        let failures = entries.map(Self.failure(building:))

        // Assert
        #expect(
            failures == [
                .unknownArgument("unknown_argument_raise"), .accountFields("two_account_fields"), .raiseBelowBase("raise_below_base", "flag"),
                .invalidFieldName("bad_field_name", "Flag"), .undocumentedField("undocumented_field", "flag"), .duplicateField("duplicate_field"),
                .descriptionLength("empty_description"), .descriptionLength("long_description"), .missingTitle("untitled_tool"),
                .commandEffectOnQuery("commanding_query"), .queryAboveRead("sending_query"), nil,
            ])
    }

    /// A domain failure code two tools declare through one failure type builds; the same code declared by another
    /// type is refused naming the second tool and the code, even when that type's registration is identical, and so is
    /// one type giving the code to two of its cases (5.8, AA-T8).
    @Test func domainCodesAreSharedOnlyThroughOneFailureType() throws {
        // Arrange
        let entries: [[AccessCatalogEntry]] = [
            [.tool(PinningTool.self), .tool(OtherPinningTool.self)], [.tool(PinningTool.self), .tool(ClashingPinningTool.self)],
            [.tool(DoublePinningTool.self)],
        ]

        // Act
        let failures = entries.map(Self.failure(building:))

        // Assert
        #expect(
            failures == [
                nil, .domainCodeConflict("clashing_pinning_tool", "already_pinned"), .domainCodeConflict("double_pinning_tool", "already_pinned"),
            ])
    }
}

/// The schema a probe field declares and the name of the probe tool that carries it.
private protocol ProbeSchema: Sendable {
    /// The probe tool's name.
    static var tool: ToolName { get }
    /// The field's schema.
    static var schema: JSONValue { get }
}

/// A field value whose schema is the probe's; never decoded, since the catalog only reads its schema.
private struct ProbeValue<Schema: ProbeSchema>: SchemaValue {
    /// The probe's schema.
    static var schema: JSONSchema { JSONSchema(Schema.schema) }

    /// Accepts anything.
    init(schemaJSON: JSONView) throws(SchemaFault) {}

    /// Encodes as `null`.
    func schemaJSON() -> JSONValue {
        .null
    }
}

/// A read tool with one field of the probe's schema.
private enum SchemaProbe<Schema: ProbeSchema>: QueryTool {
    /// One probed field.
    struct Input: ToolInput {
        /// The probed value.
        let value: ProbeValue<Schema>
        /// The shape.
        static var shape: ObjectShape<Input> {
            ObjectShape(Input.init(value:), Field("value", \.value, doc: "The probed value."))
        }
    }

    typealias Output = NoArguments.Output
    static var name: ToolName { Schema.tool }
    static var title: StaticString { "Schema Probe" }
    static var description: ToolDescription { "Probes one input schema rule." }
    static var scope: ScopeRule<Input> { .read }
    static var effect: ToolEffect { .reads }

    /// Never runs.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(accounts: 0)
    }
}

/// `anyOf` in a field.
private enum CombinatorSchema: ProbeSchema {
    /// The probe tool's name.
    static let tool: ToolName = "combinator_schema"
    /// The field's schema.
    static let schema: JSONValue = ["anyOf": [["type": "string"], ["type": "integer"]]]
}

/// `oneOf` in an array's items.
private enum ItemsCombinatorSchema: ProbeSchema {
    /// The probe tool's name.
    static let tool: ToolName = "items_combinator_schema"
    /// The field's schema.
    static let schema: JSONValue = ["type": "array", "items": ["oneOf": [["type": "string"], ["type": "integer"]]]]
}

/// A `$ref`.
private enum ReferenceSchema: ProbeSchema {
    /// The probe tool's name.
    static let tool: ToolName = "reference_schema"
    /// The field's schema.
    static let schema: JSONValue = ["$ref": "#/$defs/value"]
}

/// An object without `additionalProperties: false`.
private enum OpenObjectSchema: ProbeSchema {
    /// The probe tool's name.
    static let tool: ToolName = "open_object_schema"
    /// The field's schema.
    static let schema: JSONValue = ["type": "object", "properties": ["name": ["type": "string"]]]
}

/// A closed object of `inner` members, for the nesting probes.
private func closedObject(_ inner: JSONValue) -> JSONValue {
    ["type": "object", "properties": ["inner": inner], "additionalProperties": false]
}

/// The field (level 1) holds objects down to level 4 below the root.
private enum FourLevelsSchema: ProbeSchema {
    /// The probe tool's name.
    static let tool: ToolName = "four_levels_schema"
    /// The field's schema.
    static let schema: JSONValue = closedObject(closedObject(closedObject(closedObject(["type": "string"]))))
}

/// The field (level 1) holds objects down to level 3 below the root, the deepest allowed.
private enum ThreeLevelsSchema: ProbeSchema {
    /// The probe tool's name.
    static let tool: ToolName = "three_levels_schema"
    /// The field's schema.
    static let schema: JSONValue = closedObject(closedObject(closedObject(["type": "string"])))
}

/// A nested property name with a capital letter.
private enum PropertyNameSchema: ProbeSchema {
    /// The probe tool's name.
    static let tool: ToolName = "property_name_schema"
    /// The field's schema.
    static let schema: JSONValue = ["type": "object", "properties": ["Name": ["type": "string"]], "additionalProperties": false]
}

/// A raising rule on a computed property that no field reads.
private enum UnknownArgumentRaise: QueryTool {
    /// The account and nothing else.
    struct Input: ToolInput {
        /// The account.
        let account: AccountRef?
        /// Always true, and no field.
        var always: Bool { true }
        /// The shape.
        static let shape = ObjectShape(Input.init(account:), .account(\.account))
    }

    typealias Output = NoArguments.Output
    static let name: ToolName = "unknown_argument_raise"
    static let title: StaticString = "Unknown Argument"
    static let description: ToolDescription = "Refused."
    static let scope = ScopeRule<Input>.read.raising(to: .readAndSend, when: \.always, effect: .reachesState, class: .converse)
    static let effect = ToolEffect.reads

    /// Never runs.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(accounts: 0)
    }
}

/// Two fields named `account`.
private enum TwoAccountFields: QueryTool {
    /// Two accounts.
    struct Input: ToolInput {
        /// The account.
        let account: AccountRef?
        /// Another account.
        let other: AccountRef?
        /// The shape.
        static let shape = ObjectShape(Input.init(account:other:), .account(\.account), .account(\.other))
    }

    typealias Output = NoArguments.Output
    static let name: ToolName = "two_account_fields"
    static let title: StaticString = "Two Accounts"
    static let description: ToolDescription = "Refused."
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.reads

    /// Never runs.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(accounts: 0)
    }
}

/// The account and one Boolean `flag`, for the descriptor probes that need a field.
private struct FlagInput: ToolInput {
    /// The account.
    let account: AccountRef?
    /// The flag.
    let flag: Bool
    /// The shape.
    static let shape = ObjectShape(FlagInput.init(account:flag:), .account(\.account), Field("flag", \.flag, doc: "A flag.", default: false))
}

/// A base of Read and Send raised to Read Only.
private enum RaiseBelowBase: QueryTool {
    typealias Input = FlagInput
    typealias Output = NoArguments.Output
    static let name: ToolName = "raise_below_base"
    static let title: StaticString = "Raise Below Base"
    static let description: ToolDescription = "Refused."
    static let scope = ScopeRule<Input>.readAndSend.raising(to: .read, when: \.flag, effect: .reachesState, class: .read)
    static let effect = ToolEffect.reads

    /// Never runs.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(accounts: 0)
    }
}

/// A field named `Flag`.
private enum BadFieldName: QueryTool {
    /// One badly named field.
    struct Input: ToolInput {
        /// The flag.
        let flag: Bool
        /// The shape.
        static let shape = ObjectShape(Input.init(flag:), Field("Flag", \.flag, doc: "A flag.", default: false))
    }

    typealias Output = NoArguments.Output
    static let name: ToolName = "bad_field_name"
    static let title: StaticString = "Bad Field Name"
    static let description: ToolDescription = "Refused."
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.reads

    /// Never runs.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(accounts: 0)
    }
}

/// A field with empty documentation.
private enum UndocumentedField: QueryTool {
    /// One undocumented field.
    struct Input: ToolInput {
        /// The flag.
        let flag: Bool
        /// The shape.
        static let shape = ObjectShape(Input.init(flag:), Field("flag", \.flag, doc: "", default: false))
    }

    typealias Output = NoArguments.Output
    static let name: ToolName = "undocumented_field"
    static let title: StaticString = "Undocumented Field"
    static let description: ToolDescription = "Refused."
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.reads

    /// Never runs.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(accounts: 0)
    }
}

/// Two fields named `flag`.
private enum DuplicateField: QueryTool {
    /// Two fields of one name.
    struct Input: ToolInput {
        /// The first flag.
        let first: Bool
        /// The second flag.
        let second: Bool
        /// The shape.
        static let shape = ObjectShape(
            Input.init(first:second:), Field("flag", \.first, doc: "A flag.", default: false), Field("flag", \.second, doc: "A flag.", default: false))
    }

    typealias Output = NoArguments.Output
    static let name: ToolName = "duplicate_field"
    static let title: StaticString = "Duplicate Field"
    static let description: ToolDescription = "Refused."
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.reads

    /// Never runs.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(accounts: 0)
    }
}

/// An empty description.
private enum EmptyDescription: QueryTool {
    typealias Input = NoArguments.Input
    typealias Output = NoArguments.Output
    static let name: ToolName = "empty_description"
    static let title: StaticString = "Empty Description"
    static let description: ToolDescription = ""
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.reads

    /// Never runs.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(accounts: 0)
    }
}

/// A description of 1,201 characters, one past the bound.
private enum LongDescription: QueryTool {
    typealias Input = NoArguments.Input
    typealias Output = NoArguments.Output
    static let name: ToolName = "long_description"
    static let title: StaticString = "Long Description"
    static let description: ToolDescription = """
Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads noth\
ing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads\
 nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. \
Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads noth\
ing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads\
 nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. \
Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads noth\
ing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads\
 nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. \
Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads noth\
ing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads\
 nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. \
R
"""
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.reads

    /// Never runs.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(accounts: 0)
    }
}

/// A description of exactly 1,200 characters, the bound.
private enum FullDescription: QueryTool {
    typealias Input = NoArguments.Input
    typealias Output = NoArguments.Output
    static let name: ToolName = "full_description"
    static let title: StaticString = "Full Description"
    static let description: ToolDescription = """
Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads noth\
ing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads\
 nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. \
Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads noth\
ing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads\
 nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. \
Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads noth\
ing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads\
 nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. \
Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads noth\
ing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads\
 nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. Reads nothing. 
"""
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.reads

    /// Never runs.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(accounts: 0)
    }
}

/// An empty title.
private enum UntitledTool: QueryTool {
    typealias Input = NoArguments.Input
    typealias Output = NoArguments.Output
    static let name: ToolName = "untitled_tool"
    static let title: StaticString = ""
    static let description: ToolDescription = "Refused."
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.reads

    /// Never runs.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(accounts: 0)
    }
}

/// A query tool declaring that it adds something.
private enum CommandingQuery: QueryTool {
    typealias Input = NoArguments.Input
    typealias Output = NoArguments.Output
    static let name: ToolName = "commanding_query"
    static let title: StaticString = "Commanding Query"
    static let description: ToolDescription = "Refused."
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.command(.adds)

    /// Never runs.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(accounts: 0)
    }
}

/// A query tool needing Read and Send.
private enum SendingQuery: QueryTool {
    typealias Input = NoArguments.Input
    typealias Output = NoArguments.Output
    static let name: ToolName = "sending_query"
    static let title: StaticString = "Sending Query"
    static let description: ToolDescription = "Refused."
    static let scope = ScopeRule<Input>.readAndSend
    static let effect = ToolEffect.reads

    /// Never runs.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(accounts: 0)
    }
}

/// `already_pinned`, registered once.
private enum PinFailure: ToolDomainFailure {
    /// The message is pinned already.
    case alreadyPinned

    /// The registration both pinning tools share.
    var registration: DomainFailureRegistration {
        DomainFailureRegistration(code: "already_pinned", retryable: false, template: "The message is pinned already.")
    }
}

/// `already_pinned` declared by a second type, with a registration identical to `PinFailure`'s.
private enum ClashingPinFailure: ToolDomainFailure {
    /// The message is pinned already.
    case alreadyPinned

    /// The same code, flag and sentence as `PinFailure`'s.
    var registration: DomainFailureRegistration {
        DomainFailureRegistration(code: "already_pinned", retryable: false, template: "The message is pinned already.")
    }
}

/// One type giving `already_pinned` to two cases.
private enum DoublePinFailure: ToolDomainFailure {
    /// The message is pinned already.
    case alreadyPinned
    /// The message was pinned by someone else.
    case pinnedByOthers

    /// Both cases' registrations carry one code.
    var registration: DomainFailureRegistration {
        switch self {
        case .alreadyPinned: DomainFailureRegistration(code: "already_pinned", retryable: false, template: "The message is pinned already.")
        case .pinnedByOthers: DomainFailureRegistration(code: "already_pinned", retryable: false, template: "Someone else pinned it.")
        }
    }
}

/// A tool declaring `DoublePinFailure`.
private enum DoublePinningTool: QueryTool {
    typealias Input = NoArguments.Input
    typealias Output = NoArguments.Output
    typealias Failure = DoublePinFailure
    static let name: ToolName = "double_pinning_tool"
    static let title: StaticString = "Double Pinning"
    static let description: ToolDescription = "Gives one code two sentences."
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.reads

    /// Never runs.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(accounts: 0)
    }
}

/// A tool declaring `PinFailure`.
private enum PinningTool: QueryTool {
    typealias Input = NoArguments.Input
    typealias Output = NoArguments.Output
    typealias Failure = PinFailure
    static let name: ToolName = "pinning_tool"
    static let title: StaticString = "Pinning"
    static let description: ToolDescription = "Shares a failure type."
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.reads

    /// Never runs.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(accounts: 0)
    }
}

/// A second tool declaring `PinFailure`.
private enum OtherPinningTool: QueryTool {
    typealias Input = NoArguments.Input
    typealias Output = NoArguments.Output
    typealias Failure = PinFailure
    static let name: ToolName = "other_pinning_tool"
    static let title: StaticString = "Other Pinning"
    static let description: ToolDescription = "Shares a failure type."
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.reads

    /// Never runs.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(accounts: 0)
    }
}

/// A tool declaring `already_pinned` through another type.
private enum ClashingPinningTool: QueryTool {
    typealias Input = NoArguments.Input
    typealias Output = NoArguments.Output
    typealias Failure = ClashingPinFailure
    static let name: ToolName = "clashing_pinning_tool"
    static let title: StaticString = "Clashing Pinning"
    static let description: ToolDescription = "Clashes."
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.reads

    /// Never runs.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(accounts: 0)
    }
}
