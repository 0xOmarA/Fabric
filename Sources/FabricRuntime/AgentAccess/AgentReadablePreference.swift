package import FabricStore

/// Explicitly exposed device settings come from the registry. Per-account preferences
/// use the account store through the scoped read models instead.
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
