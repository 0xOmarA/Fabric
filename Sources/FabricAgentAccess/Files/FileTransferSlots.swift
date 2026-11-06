internal import Synchronization

/// The bound on bridge file reads (agent access 7.7, 12.2): one transfer per connection and two per process, so one
/// client's large file cannot hold every bridge read and no connection reads two files at once. A read past either
/// bound is `busy`, retryable, before the bridge reads a byte.
package final class FileTransferSlots: Sendable {
    /// Transfers one connection may run at once.
    package static let perConnection = 1
    /// Transfers the process may run at once.
    package static let perProcess = 2

    /// The transfers running, per connection.
    private let running = Mutex<[Int: Int]>([:])

    /// No transfers running.
    package init() {}

    /// Runs `body` as one transfer of `connection`, or answers `busy` when a bound is full; the slot is given back when
    /// `body` returns or throws.
    func during<Value: Sendable>(_ connection: Int, _ body: () async throws(ToolError) -> Value) async throws(ToolError) -> Value {
        let taken = running.withLock { running in
            let total = running.values.reduce(0, &+)
            guard running[connection, default: 0] < Self.perConnection, total < Self.perProcess else {
                return false
            }
            running[connection, default: 0] &+= 1
            return true
        }
        guard taken else {
            throw .busy(retryAfter: .seconds(1))
        }
        defer {
            running.withLock { running in
                let left = running[connection, default: 1] &- 1
                running[connection] = left > 0 ? left : nil
            }
        }
        return try await body()
    }

    /// How many transfers run now.
    package var count: Int {
        running.withLock { $0.values.reduce(0, &+) }
    }
}
