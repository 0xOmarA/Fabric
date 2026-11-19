package import FabricAccount
package import FabricCore
package import FabricNet
package import FabricNotify
package import FabricPlatform
package import FabricRuntime
internal import FabricStore
internal import Synchronization

/// `agent.lock` over the runtime's `RoleLock` (PN 1.2.4): taken once without waiting and held until the process ends,
/// when the kernel releases it. LaunchServices never starts the headless role, so a lock held by another process means
/// a stray manual start, which exits 0.
package final class AgentRoleLock: AgentInstanceLock {
    /// The data root.
    private let paths: FabricPaths
    /// The held lock, kept for the life of the process.
    private let held = Mutex<[HeldRoleLock]>([])

    /// The lock of `paths`.
    package init(paths: FabricPaths) {
        self.paths = paths
    }

    /// Takes `agent.lock` without waiting; once held, every later take answers `acquired` (the role takes it before it
    /// composes, and the lifecycle's startup asks again).
    package func take() async -> InstanceLockOutcome {
        guard held.withLock({ $0.isEmpty }) else {
            return .acquired
        }
        switch await RoleLock.acquireAgent(paths) {
        case .acquired(let lock):
            held.withLock { $0.append(lock) }
            return .acquired
        case .heldByAnotherInstance:
            return .heldByAnotherInstance
        case .failed(let code):
            return .failed(.io(code: code))
        }
    }
}

/// Where each account's requests go: the homeserver of its registry row (`AccountEndpoints`).
package struct RegistryEndpoints: AccountEndpoints {
    /// The registry.
    private let registry: AccountRegistry

    /// Endpoints over `registry`.
    package init(registry: AccountRegistry) {
        self.registry = registry
    }

    /// The homeserver of `account`; `notRegistered` only when the registry says its row is gone, and `unreadable` while
    /// the registry cannot be read, which says nothing about the account.
    package func homeserver(of account: AccountKey) async -> HomeserverLookup {
        do {
            switch try await registry.account(account) {
            case .found(let row): return .found(row.homeserver)
            case .confirmedAbsent: return .notRegistered
            }
        } catch {
            return .unreadable
        }
    }
}

/// The running build and the build on disk, over `BundleBuildReader` (PN 1.2.2, 1.4).
package struct BundleBuilds: AgentBuildSource {
    /// The reader of the running bundle.
    private let reader: BundleBuildReader
    /// The build loaded at launch.
    package let running: BuildStamp
    /// The role's clocks, which the watch looks for a missing `Info.plist` on.
    private let time: TimeSource

    /// The builds of the bundle `reader` reads, its watch retrying on `time`; fails when the running bundle has no
    /// `FabricBuildID` (a process outside an assembled bundle, which never runs the agent role).
    package init(reader: BundleBuildReader, time: TimeSource) throws(BuildReadError) {
        self.reader = reader
        self.time = time
        running = try reader.runningBuild()
    }

    /// The build on disk now.
    package func onDisk() -> DiskBuildReading {
        do {
            return .read(try reader.diskBuild())
        } catch {
            return .unreadable
        }
    }

    /// Every change of the bundle's `Info.plist` on disk; a missing file is looked for on the role's clocks.
    package func changes() -> TrackedStream<DiskBuildChange> {
        reader.diskChanges(time: time)
    }
}
