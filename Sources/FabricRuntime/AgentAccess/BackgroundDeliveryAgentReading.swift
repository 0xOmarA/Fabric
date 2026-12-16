package import FabricStore

/// Device-wide background delivery. Unknown codes from newer versions read as unrecognized.
extension BackgroundDeliveryPreference: AgentReadablePreference {
    /// The value in this Mac's `registry.sqlite`, `on` when no row was ever written.
    package static func reading(from preferences: DevicePreferences) async throws(StoreFailure) -> PreferenceReading {
        try await preferences.backgroundDelivery()
    }
}
