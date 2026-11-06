import FabricJSON

/// Arms a host's process-wide crash points over its control line.
struct HostArming {
    /// The host.
    let host: Host

    /// Arms `rule`.
    func arm(_ rule: String) async throws {
        try await host.command("crashAt", ["rules": .string(rule)])
    }
}
