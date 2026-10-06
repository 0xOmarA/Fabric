import Synchronization

/// A value a hook action records for the test body to read after the operation: what the other device did at
/// the moment the hook ran.
final class Recorded<Value: Sendable>: Sendable {
    /// The values recorded, in order.
    private let values = Mutex<[Value]>([])

    /// An empty record.
    init() {}

    /// Records `value`.
    func record(_ value: Value) {
        values.withLock { $0.append(value) }
    }

    /// Every value recorded.
    var all: [Value] {
        values.withLock { $0 }
    }

    /// The first value recorded, if any.
    var first: Value? {
        values.withLock { $0.first }
    }
}
