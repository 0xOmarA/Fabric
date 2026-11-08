internal import FabricAgentAccess
internal import FabricMCP
internal import FabricRuntime

/// `fixture_device_preference {}` (agent access 7, 7.9): this Mac's background-delivery preference read through
/// `QueryContext.device` over `BackgroundDeliveryPreference`'s `AgentReadablePreference` conformance, so the device
/// preference path (6.0) runs end to end before a real tool needs it. The app host flips the preference; the next call
/// reads the new value, since the body reads `registry.sqlite` at each call.
enum FixtureDevicePreference: QueryTool {
    /// No arguments.
    struct Input: ToolInput {
        /// The shape.
        static let shape = ObjectShape(Input.init)
    }

    /// The preference as read.
    struct Output: ToolOutput {
        /// The value, or `unrecognized` for a code a newer build wrote.
        let backgroundDelivery: DeliveryValue
        /// The shape.
        static let shape = ObjectShape(
            Output.init(backgroundDelivery:),
            Field("background_delivery", \.backgroundDelivery, doc: "Whether Fabric keeps delivering in the background on this Mac."))
    }

    /// The preference's value on the wire.
    enum DeliveryValue: String, SchemaEnum, Hashable {
        /// Background delivery is on.
        case on
        /// The user turned it off.
        case off
        /// A code a newer build of Fabric wrote.
        case unrecognized
    }

    /// The wire name.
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

    /// The preference the context reads now.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        switch try await context.device.value(BackgroundDeliveryPreference.self) {
        case .known(.on): Output(backgroundDelivery: .on)
        case .known(.off): Output(backgroundDelivery: .off)
        case .unrecognized: Output(backgroundDelivery: .unrecognized)
        }
    }
}
