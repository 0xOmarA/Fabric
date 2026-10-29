package import FabricCore

/// The app's one queue of work that decides about a stored guest (EI 1.9, 1.36): an upgrade attempt, its recovery, and a
/// member sign-in of the guest's user completed as `replacingGuest`. One guest's work runs one at a time, in arrival
/// order, so an attempt and a completion never decide about one guest at once; work for different guests runs side by
/// side.
///
/// `GuestRemoval` reads `isRunning(_:)`: Remove Guest Account… is unavailable while such work runs (ES 1.4.7), so a
/// removal never resolves a creation that a running completion still writes (PLAN W12.4 build note a). One queue per
/// process (`RuntimeEnvironment.guestUpgrades`), shared by every copy of the environment. Work waiting its turn waits on a
/// tracked wait (backbone 3.7), so a manual clock sees it parked.
///
/// ```swift
/// let account = try await queue.run(for: guest) { () throws(AccountCreationFailure) in
///     try await creation.create(for: .replacingGuest(session, guest))
/// }
/// ```
package actor GuestUpgradeQueue {
    /// The guests whose work runs now.
    private var running: Set<AccountKey> = []
    /// The work waiting behind each guest's running work, in arrival order.
    private var waiting: [AccountKey: [TrackedResumer<Void, Never>]] = [:]

    /// An empty queue.
    package init() {}

    /// Runs `body` as `guest`'s next piece of work, after every earlier one has ended.
    package func run<Value: Sendable, Failure: Error>(
        for guest: AccountKey, _ body: @Sendable () async throws(Failure) -> Value
    ) async throws(Failure) -> Value {
        await begin(guest)
        let result: Result<Value, Failure>
        do throws(Failure) {
            result = .success(try await body())
        } catch {
            result = .failure(error)
        }
        end(guest)
        return try result.get()
    }

    /// Whether work of `guest` runs or waits now.
    package func isRunning(_ guest: AccountKey) -> Bool {
        running.contains(guest)
    }

    /// Waits until `guest` has no running work, then marks it running.
    private func begin(_ guest: AccountKey) async {
        guard running.contains(guest) else {
            running.insert(guest)
            return
        }
        await TrackedContinuation.wait { (resumer: TrackedResumer<Void, Never>) in
            waiting[guest, default: []].append(resumer)
        }
    }

    /// Hands `guest` to its next waiting work, or marks it idle.
    private func end(_ guest: AccountKey) {
        guard var queue = waiting[guest], !queue.isEmpty else {
            running.remove(guest)
            return
        }
        let next = queue.removeFirst()
        waiting[guest] = queue.isEmpty ? nil : queue
        next.resume(returning: ())
    }
}
