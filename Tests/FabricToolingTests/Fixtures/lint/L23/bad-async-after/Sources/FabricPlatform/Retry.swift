import Dispatch

/// Retries later.
func retryLater(_ retry: @escaping @Sendable () -> Void) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { retry() }
}
