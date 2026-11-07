import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// `QueryContext.device` (agent access 5.4, 6.0): a body reads this Mac's device preferences by a key conforming to
/// `AgentReadablePreference`, from the `registry.sqlite` the app wrote, through the context the dispatcher built; a
/// value written later is the value read next, and preferences that cannot be read are an `internal_fault`.
@Suite(.scratchDirectory)
struct DeviceReadsTests {
    /// Opened device preferences in a new data root.
    private static func preferences() async throws -> DevicePreferences {
        try await DevicePreferences.open(FabricPaths(root: try TestScratch.newFolder(named: "device")), profile: .host, signals: SilentSignals())
    }

    /// A body reads the background-delivery preference the app wrote, through the dispatcher's context, and reads it
    /// again after the app changed it.
    @Test func bodyReadsTheMacsPreferenceThroughTheContext() async throws {
        // Arrange
        let preferences = try await Self.preferences()
        try await preferences.setBackgroundDelivery(.off)
        let world = CommandWorld()
        let server = world.server(
            try AccessCatalog { DeliveryPreferenceRead.self }, grants: FixedGrants(standings: ["approved": AccessWorld.sender]),
            facts: FixedFacts(accounts: [:], rooms: [:]), device: DeviceReads(source: preferences))
        let call = try AccessWorld.call("delivery_preference_read", "{}")

        // Act
        let first = await server.callTool(call, for: AccessWorld.peer())
        try await preferences.setBackgroundDelivery(.on)
        let second = await server.callTool(call, for: AccessWorld.peer())
        await world.finish()

        // Assert
        #expect(first.value(at: "code") == .number(JSONNumber(BackgroundDeliveryPreference.off.rawValue)))
        #expect(second.value(at: "code") == .number(JSONNumber(BackgroundDeliveryPreference.on.rawValue)))
    }

    /// Preferences that cannot be opened answer `internal_fault`, never an account's error.
    @Test func unreadablePreferencesAreAnInternalFault() async throws {
        // Arrange
        let reads = DeviceReads(source: NoDevicePreferences())

        // Act
        let failure: ToolError?
        do {
            _ = try await reads.value(DeliveryForTests.self)
            failure = nil
        } catch {
            failure = error
        }

        // Assert
        #expect(failure?.code == "internal_fault")
    }
}

/// The test's agent-readable key: background delivery, as W12.7f's `fixture_device_preference` will read it.
private enum DeliveryForTests: AgentReadablePreference {
    /// The preference as read.
    static func reading(from preferences: DevicePreferences) async throws(StoreFailure) -> PreferenceReading {
        try await preferences.backgroundDelivery()
    }
}

/// A query body that answers the background-delivery code `QueryContext.device` reads.
private enum DeliveryPreferenceRead: QueryTool {
    /// No arguments.
    struct Input: ToolInput {
        /// The shape.
        static let shape = ObjectShape(Input.init)
    }

    /// The code read.
    struct Output: ToolOutput {
        /// The preference's stored code.
        let code: Int64
        /// The shape.
        static let shape = ObjectShape(Output.init(code:), Field("code", \.code, doc: "The code."))
    }

    static let name: ToolName = "delivery_preference_read"
    static let title: StaticString = "Delivery Preference Read"
    static let description: ToolDescription = "Answers this Mac's background-delivery code, for the framework tests."
    static let scope = ScopeRule<Input>.read
    static let effect = ToolEffect.readsLocalState

    /// The code of the preference the context reads.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        switch try await context.device.value(DeliveryForTests.self) {
        case .known(let preference): Output(code: preference.rawValue)
        case .unrecognized(let code): Output(code: code)
        }
    }
}
