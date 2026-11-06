import FabricTestHarness

/// A scenario with a server of its own.
enum Scenario {
    /// Starts it.
    static func with() async throws {
        _ = try await TuwunelInstance.start(InstanceVariant(suite: "system"))
    }
}
