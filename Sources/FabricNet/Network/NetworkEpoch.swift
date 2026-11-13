package import FabricCore

/// The coordinator's count of network changes (ES 1.3.7, attacks R1-P11, R2-PERFORMANCE-03,
/// R3-PERFORMANCE-01). Requests remember the epoch they were issued in; when it advances, every read issued
/// earlier that has no response byte is cancelled and reissued on a new connection.
package struct NetworkEpoch: Sendable, Hashable, Comparable, PublicLogValue {
    /// The count, from 0 at process start.
    package let value: Int

    /// The epoch of a fresh process.
    package static let initial = NetworkEpoch(value: 0)

    /// The next epoch; saturates rather than trapping.
    var next: NetworkEpoch { NetworkEpoch(value: value == Int.max ? value : value + 1) }

    /// Orders by count.
    package static func < (lhs: NetworkEpoch, rhs: NetworkEpoch) -> Bool { lhs.value < rhs.value }

    /// The decimal count, logged `.public`.
    package var description: String { String(value) }

    /// An epoch of `value`.
    private init(value: Int) {
        self.value = value
    }
}

/// Why the network epoch advanced: logged with the epoch, and decides only the debounce (every cause cancels
/// the same reads).
package enum EpochCause: Sendable, Equatable {
    /// The Mac woke. Increments at once; path updates within the next 2 s fold into it.
    case wake
    /// The path went from unsatisfied to satisfied (debounced 2 s).
    case pathRestored
    /// The primary interface changed while the path stayed satisfied (Wi-Fi to Ethernet, a VPN becoming the
    /// default route; debounced 2 s, and a return to the same interface within the burst is no change).
    case primaryInterfaceChanged

    /// The case name, logged `.public`.
    var name: String {
        switch self {
        case .wake: "wake"
        case .pathRestored: "pathRestored"
        case .primaryInterfaceChanged: "primaryInterfaceChanged"
        }
    }
}

/// What the runtime tells the coordinator about the machine's network (from PN's `SystemEvents`: wake, and
/// the single `NWPathMonitor`'s status with its primary interface).
package enum NetworkObservation: Sendable, Equatable {
    /// `NSWorkspace.didWakeNotification`.
    case wake
    /// The path is satisfied and routes through this primary interface.
    case pathSatisfied(PrimaryInterface)
    /// The path is unsatisfied or requires a connection.
    case pathUnsatisfied
}

/// The interface the system routes through by default (`NWPath.availableInterfaces.first`), identified by
/// name (`en0`, `utun3`); only equality matters.
package struct PrimaryInterface: Sendable, Hashable {
    /// The BSD interface name.
    package let name: String

    /// An interface called `name`.
    package init(name: String) {
        self.name = name
    }
}

/// One epoch advance, as published to subscribers.
package struct EpochAdvance: Sendable, Equatable {
    /// The new epoch.
    package let epoch: NetworkEpoch
    /// Why it advanced.
    package let cause: EpochCause

    /// An advance to `epoch` for `cause`.
    package init(epoch: NetworkEpoch, cause: EpochCause) {
        self.epoch = epoch
        self.cause = cause
    }
}
