/// The one task root of FabricComponents (backbone 6.4, lint L8). The library depends on no other module, so it
/// cannot reach the presentation layer's `ModelTasks` or the core's activity roots. A component starts a task only
/// for its own visual step after a wait its host supplies (a capsule's fade, a placeholder's grace period), or for a
/// hop to the next turn of the main actor. The component keeps the returned task and cancels it when the step no
/// longer applies. Every wait inside comes from the host, so a test on a manual clock still drives it.
package enum ComponentTask {
    /// Starts `operation` on the main actor as a task the calling component owns.
    @discardableResult
    package static func start(_ operation: sending @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        Task { @MainActor in await operation() }
    }
}
