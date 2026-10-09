internal import Synchronization

/// What other parts of the process build over one lease's owner components and keep between their calls, held by
/// the lease so it ends with the lease (PN 1.15, MP14 lease-scoped teardown).
///
/// A part that keeps such a value itself (a pagination controller over the writer, readers and feed, kept so one
/// request per room and direction is in flight, DC 7.4) holds the lease's components until its next call notices the
/// new lease, and the census sees them outlive their lease. Attached here instead, the value lives exactly as long as
/// the lease: `AccountRuntime.run()` ends the attachments when its teardown begins, which drops every value, and a
/// call after that answers `leaseEnded` rather than attaching to a lease that is going away.
///
/// ```swift
/// guard case .current(let controller) = runtime.leaseScoped(PaginationController.self, build: { PaginationController(...) }) else {
///     return .failing(gap, .ownershipLost)
/// }
/// ```
final class LeaseAttachments: Sendable {
    /// The attached values, or the lease's end.
    private let state = Mutex(AttachmentsState.open([:]))

    /// No values yet.
    init() {}

    /// The lease's value of type `Value`, built by `build` at the first call of the lease; `leaseEnded` once `end()`
    /// ran. `build` runs outside the lock, so two first calls racing may both build: the first to attach wins and the
    /// other's value is dropped, so every caller of one lease gets the same value.
    func value<Value: Sendable>(_ type: Value.Type, build: () -> Value) -> LeaseScoped<Value> {
        let key = ObjectIdentifier(type)
        switch lookup(key, as: type) {
        case .current(let existing): return .current(existing)
        case .leaseEnded: return .leaseEnded
        case .absent: break
        }
        let built = build()
        return state.withLock { state in
            switch state {
            case .ended:
                return .leaseEnded
            case .open(var values):
                if let existing = values[key] as? Value {
                    return .current(existing)
                }
                values[key] = built
                state = .open(values)
                return .current(built)
            }
        }
    }

    /// Ends the lease's attachments: every value is dropped (outside the lock, so a value's deinitialisation never runs
    /// under it) and later calls answer `leaseEnded`.
    func end() {
        _ = state.withLock { state in
            let previous = state
            state = .ended
            return previous
        }
    }

    /// The value attached under `key`, absent when there is none yet.
    private func lookup<Value: Sendable>(_ key: ObjectIdentifier, as type: Value.Type) -> AttachmentLookup<Value> {
        state.withLock { state in
            switch state {
            case .ended:
                return .leaseEnded
            case .open(let values):
                guard let existing = values[key] as? Value else {
                    return .absent
                }
                return .current(existing)
            }
        }
    }
}

/// A lease's value for another part of the process, or the lease's end.
package enum LeaseScoped<Value: Sendable>: Sendable {
    /// The lease runs; this is its value.
    case current(Value)
    /// The lease's teardown began: nothing is attached to it any more, and the caller acts as if this process did not
    /// own the account.
    case leaseEnded
}

/// The attachments of a lease.
private enum AttachmentsState: Sendable {
    /// The lease runs; one value per type.
    case open([ObjectIdentifier: any Sendable])
    /// The lease's teardown began.
    case ended
}

/// What a lookup found before building.
private enum AttachmentLookup<Value: Sendable> {
    /// A value is attached.
    case current(Value)
    /// None is attached yet.
    case absent
    /// The lease's teardown began.
    case leaseEnded
}
