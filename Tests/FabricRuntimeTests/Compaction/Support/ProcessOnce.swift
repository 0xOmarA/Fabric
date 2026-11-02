/// A value one test process builds once, for the first test that asks, and every later test reuses (the seeded store
/// of a crash matrix whose cases each clone it, so each case pays for its own kill and recovery only).
///
/// The build runs in a task of its own; a test that asks while it runs waits for the same build. A failed build is
/// kept: every case that needs the value fails with the same error instead of building again. What the build writes
/// goes into the process's scratch folder, never a test's scope, which ends with the test that started the build.
///
/// ```swift
/// static let seeded = ProcessOnce { try await CompactionSeed.build(policy: policy) }
/// let seed = try await Self.seeded.value()
/// ```
actor ProcessOnce<Value: Sendable> {
    /// The build.
    private let build: @Sendable () async throws -> Value
    /// The build once started.
    private var started: Task<Value, any Error>?

    /// A value that `build` makes on first request.
    init(_ build: @escaping @Sendable () async throws -> Value) {
        self.build = build
    }

    /// The value, built by the first request.
    func value() async throws -> Value {
        if let started {
            return try await started.value
        }
        let task = Task { try await build() }
        started = task
        return try await task.value
    }
}
