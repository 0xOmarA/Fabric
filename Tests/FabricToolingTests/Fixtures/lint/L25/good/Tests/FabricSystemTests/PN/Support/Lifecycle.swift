import Testing

/// A suite that still kills its hosts, as migration debt.
enum Lifecycle {
    /// Kills a host.
    static func run(_ host: Host) async throws {
        try await host.kill()
    }
}
