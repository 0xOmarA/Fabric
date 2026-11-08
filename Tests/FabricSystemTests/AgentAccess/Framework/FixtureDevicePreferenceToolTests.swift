import FabricJSON
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import Testing

/// `fixture_device_preference` (agent access 7, 7.9) through the production composition serving the fixture catalog and
/// the shipped relay: an approved client reads this Mac's background-delivery preference through `QueryContext.device`
/// and `BackgroundDeliveryPreference`'s `AgentReadablePreference` conformance, and a change the app writes is what the
/// next call reads, so the device-preference path runs end to end before a real tool needs it.
@Suite(.scratchDirectory, .serialized)
struct FixtureDevicePreferenceToolTests {
    /// The preference never written reads `on`; once the app writes `off`, the next call reads `off`.
    @Test func callReadsTheBackgroundDeliveryTheAppWroteLast() async throws {
        try await MCPScenario.with(catalog: .withFixtures) { kit in
            // Arrange
            let client = try await kit.client(.read)

            // Act
            let before = try await client.callTool("fixture_device_preference", arguments: [:])
            try await kit.writeBackgroundDelivery(.off)
            let after = try await client.callTool("fixture_device_preference", arguments: [:])
            try await client.disconnect()
            await client.stop()

            // Assert
            #expect(try before.member("structured").decode(String.self, at: "background_delivery") == "on")
            #expect(try after.member("structured").decode(String.self, at: "background_delivery") == "off")
            #expect(ToolCallAnswer(after).isError == false)
        }
    }
}

/// What the generic tests need to call `fixture_device_preference` (agent access 17.4): it takes no arguments, and the
/// default oracle (no state-changing request) is what a read of this Mac's own records must show.
extension FixtureDevicePreferenceToolTests: ToolCaseProvider {
    /// The all-synthesised case.
    static let toolCase = ToolCase("fixture_device_preference")
}
