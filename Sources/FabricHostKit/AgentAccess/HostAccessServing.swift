internal import FabricWork
internal import Synchronization

/// The command registrations used by the running service, for answering parked operations.
final class HostAccessServing: Sendable {
    private let registered = Mutex<RegisteredKinds?>(nil)

    func attach(kinds: RegisteredKinds) {
        registered.withLock { $0 = kinds }
    }

    var kinds: RegisteredKinds? {
        registered.withLock { $0 }
    }
}
