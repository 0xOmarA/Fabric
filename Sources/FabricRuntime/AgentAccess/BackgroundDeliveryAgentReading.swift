package import FabricStore

/// Background delivery is a device preference agent access may read (agent access 5.4, 6.0, 7.9): the fixture
/// `fixture_device_preference` reads it through `QueryContext.device`, so the device-preference path is proven before a
/// real tool (a later notification-settings tool) needs it. It is this Mac's setting and names no room, so it needs no
/// leak probe; a code a newer build wrote reads as `unrecognized`, exactly as the agent's own standing reads it.
extension BackgroundDeliveryPreference: AgentReadablePreference {
    /// The value in this Mac's `registry.sqlite`, `on` when no row was ever written.
    package static func reading(from preferences: DevicePreferences) async throws(StoreFailure) -> PreferenceReading {
        try await preferences.backgroundDelivery()
    }
}
