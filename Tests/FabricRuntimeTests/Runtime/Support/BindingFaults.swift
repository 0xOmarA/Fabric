import FabricAccount
import FabricStore
import Synchronization

/// Makes a custody check's read of a store's binding fail on demand (EI 1.7; CR-W13-163): a `query_only` reader of the
/// store cannot be made busy past its `busy_timeout` on demand, and the test VFS fails writes, not reads, so a unit
/// wires this source over the production reader, which answers every read the faults let through.
final class BindingFaults: BindingSource {
    /// The production reader.
    private let reader: StoreBindingReader
    /// The reads that fail, by number, and the reads started.
    private let state = Mutex(BindingFaultState())

    /// Faults over a reader with the test host's connection profile that let every read through.
    init() {
        reader = StoreBindingReader(profile: .host)
    }

    /// The binding reads started so far.
    var reads: Int {
        state.withLock { $0.reads }
    }

    /// The read numbered `ordinal` (from 1, counting every read since the faults were made) fails with `failure`, as
    /// the reader reports a store it could not open or query; every other read reaches the store.
    func failRead(_ ordinal: Int, with failure: StoreFailure) {
        state.withLock { $0.faults[ordinal] = failure }
    }

    /// The binding as the store shows it, or the failure armed for this read.
    func binding(of store: StoreLocation) async -> BindingRead {
        let fault = state.withLock { state -> StoreFailure? in
            state.reads += 1
            return state.faults[state.reads]
        }
        if let fault {
            return .failed(.store(fault))
        }
        return await reader.binding(of: store)
    }
}

/// The faults' mutable state.
private struct BindingFaultState: Sendable {
    /// The reads that fail, by number.
    var faults: [Int: StoreFailure] = [:]
    /// The reads started.
    var reads = 0
}
