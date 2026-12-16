package import FabricCore

extension ChangeSubscription {
    /// Run a pass immediately and again on any matching commit or when the pass’s deadline arrives.
    /// A nil deadline waits for commits alone. Commits are hints, so each pass must read current state.
    /// Ending the subscription stops the work, and ending the work releases the listener.
    package func runOnChange(
        _ name: String, activity: Activity, clock: OpenedClock,
        _ pass: @escaping @Sendable () async throws(StoreFailure) -> ClockReading?
    ) async throws(StoreFailure) {
        let signal = WakeSignal()
        let end = await withTrackedTaskGroup(in: activity, of: Result<Void, StoreFailure>.self) { group in
            group.addTask("\(name).commits") {
                for await _ in self.wakeups {
                    _ = self.drain()
                    signal.notify()
                }
                return .success(())
            }
            group.addTask("\(name).loop") {
                while !Task.isCancelled {
                    // Count a commit racing the read even when the pass returns no deadline.
                    let generation = signal.generation
                    do throws(StoreFailure) {
                        if let wake = try await pass() {
                            _ = await clock.wait(until: wake, or: signal, since: generation)
                        } else {
                            await signal.wait(since: generation)
                        }
                    } catch {
                        return .failure(error)
                    }
                }
                return .success(())
            }
            let first = await group.next() ?? .success(())
            group.cancelAll()
            return first
        }
        try end.get()
    }
}
