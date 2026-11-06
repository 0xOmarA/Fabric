import FabricTestHarness

/// A host process of a system test.
struct SystemHost {
    /// The process.
    let controller: ProcessController

    /// The verb itself is no kill: its callers are.
    func kill() async throws {
        _ = await controller.kill()
    }
}
