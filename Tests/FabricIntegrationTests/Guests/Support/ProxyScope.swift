import FabricTestHarness

/// Runs `body` with a fault proxy in front of `instance` and stops the proxy whatever `body` does.
func withProxy<Result: Sendable>(
    for instance: TuwunelInstance, clock: ProxyClock = .real, _ body: (FaultProxy) async throws -> Result
) async throws -> Result {
    let proxy = try await FaultProxy.start(upstream: instance.baseURL, clock: clock)
    do {
        let result = try await body(proxy)
        await proxy.stop()
        return result
    } catch {
        await proxy.stop()
        throw error
    }
}
