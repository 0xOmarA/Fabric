package import FabricStore

/// A device preference of this Mac that agent access may read (agent access 5.4, 6.0; CR-W12-53 (7)):
/// `QueryContext.device` reads `registry.sqlite`'s `device_preference` values only through keys conforming here, an
/// explicit list like `AgentReadable`. These settings are this Mac's, not account data, and name no room, so a key needs
/// no leak probe; each is added by the package that first needs it, with a test that reads it (W12.7f conforms
/// `BackgroundDeliveryPreference` for `fixture_device_preference`). Per-account notification settings are not device
/// preferences: they are the account store's `notify_prefs`, read through `AgentReadable` models.
///
/// ```swift
/// extension BackgroundDeliveryPreference: AgentReadablePreference {
///     static func reading(from preferences: DevicePreferences) async throws(StoreFailure) -> PreferenceReading {
///         try await preferences.backgroundDelivery()
///     }
/// }
/// ```
package protocol AgentReadablePreference: Sendable {
    /// The key's value as read, including a code a newer build wrote that this build does not know.
    associatedtype Reading: Sendable & Equatable

    /// The key's current value in this Mac's device preferences.
    static func reading(from preferences: DevicePreferences) async throws(StoreFailure) -> Reading
}
