internal import Foundation

/// A dedicated serial queue that runs one store actor (backbone 6.1, F13).
///
/// SQLite calls block their thread; running each store actor on its own queue keeps those blocks off the
/// cooperative pool. This file is the one place FabricStore uses `unsafe`: an actor's custom executor is an
/// `UnownedSerialExecutor`, which strict memory safety treats as unsafe (backbone 1.6, lint L2), so every
/// store actor's `unownedExecutor` is declared here.
///
/// Safety: an `UnownedSerialExecutor` does not keep its queue alive, so each store actor holds its `StoreQueue` in a
/// stored constant for its whole life, and the queue holds its dispatch queue.
final class StoreQueue: Sendable {
    /// The queue.
    private let queue: DispatchSerialQueue

    /// A queue named for the actor it runs.
    init(label: String) {
        queue = DispatchSerialQueue(label: label)
    }

    /// The queue as an actor executor.
    var executor: UnownedSerialExecutor {
        unsafe queue.asUnownedSerialExecutor()
    }
}

extension FencedWriter {
    /// The writer runs on its own queue.
    package nonisolated var unownedExecutor: UnownedSerialExecutor {
        unsafe queue.executor
    }
}

extension StoreReader {
    /// Each reader runs on its own queue.
    nonisolated var unownedExecutor: UnownedSerialExecutor {
        unsafe queue.executor
    }
}

extension SharedDatabase {
    /// A shared database's connection runs on its own queue.
    package nonisolated var unownedExecutor: UnownedSerialExecutor {
        unsafe queue.executor
    }
}
