internal import FabricAgentAccess
internal import FabricJSON
internal import FabricMCP

/// `fixture_device_preference {}` as `--seeded-fault schema-mismatch` serves it (agent access 17.5, AA-G2's seeded
/// fault): listed exactly as the fixture is, its `background_delivery` one of `on`, `off` and `unrecognized`, but
/// answered with a value none of them is, so every structured result breaks the output schema the listing gave.
enum MismatchedDevicePreference: QueryTool {
    /// The fixture's arguments: none.
    typealias Input = FixtureDevicePreference.Input

    /// The preference, with a value outside its schema.
    struct Output: ToolOutput {
        /// Listed as the fixture's value, written as no value it lists.
        let backgroundDelivery: OffSchemaDelivery
        /// The shape.
        static let shape = ObjectShape(
            Output.init(backgroundDelivery:),
            Field("background_delivery", \.backgroundDelivery, doc: "Whether Fabric keeps delivering in the background on this Mac."))
    }

    /// The wire name: the fixture's.
    static let name: ToolName = "fixture_device_preference"
    /// The title.
    static let title: StaticString = "Fixture Device Preference"
    /// What the model reads.
    static let description: ToolDescription =
        "Test fixture: answers whether Fabric delivers in the background on this Mac, read from this Mac's device preferences."
    /// Read Only.
    static let scope = ScopeRule<Input>.read
    /// Reads this Mac's own records.
    static let effect = ToolEffect.readsLocalState

    /// The value outside the schema, whatever the preference is.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        Output(backgroundDelivery: OffSchemaDelivery())
    }
}

/// A value whose schema is the fixture's delivery enum and whose JSON is a string that enum does not hold.
struct OffSchemaDelivery: SchemaValue, Hashable {
    /// The value the variant writes.
    static let written = "seeded_schema_mismatch"

    /// The fixture's enum: `on`, `off`, `unrecognized`.
    static var schema: JSONSchema {
        FixtureDevicePreference.DeliveryValue.schema
    }

    /// The only value.
    init() {}

    /// Reads any value back as the only one.
    init(schemaJSON: JSONView) throws(SchemaFault) {
        self.init()
    }

    /// A string outside the enum.
    func schemaJSON() -> JSONValue {
        .string(Self.written)
    }
}
