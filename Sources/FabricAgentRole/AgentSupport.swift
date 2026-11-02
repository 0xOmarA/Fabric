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

    /// Takes `agent.lock` without waiting.
    package func take() async -> InstanceLockOutcome {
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

    /// The homeserver of `account`, or `notRegistered` when its row is gone or the registry cannot be read.
    package func homeserver(of account: AccountKey) async -> HomeserverLookup {
        guard case .found(let row) = try? await registry.account(account) else {
            return .notRegistered
        }
        return .found(row.homeserver)
    }
}

/// The running build and the build on disk, over `BundleBuildReader` (PN 1.2.2, 1.4).
package struct BundleBuilds: AgentBuildSource {
    /// The reader of the running bundle.
    private let reader: BundleBuildReader
    /// The build loaded at launch.
    package let running: BuildStamp

    /// The builds of the bundle `reader` reads; fails when the running bundle has no `FabricBuildID` (a process outside
    /// an assembled bundle, which never runs the agent role).
    package init(reader: BundleBuildReader) throws(BuildReadError) {
        self.reader = reader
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

    /// Sends `diskChanged` to `events` on every change of the bundle's `Info.plist` on disk, until the watch ends.
    ///
    /// The platform's vnode watch (FabricPlatform's `BundleBuildReader`) delivers a plain stream, so this is the one
    /// untracked wait of the role (lint L23, allowlisted): it runs only as a child of the bundled role's main task
    /// (`AgentMain`) on the system clocks, never under a manual clock, and it only feeds the tracked event feed.
    package func forwardChanges(to events: AgentEventFeed) async {
        let changes: AsyncStream<DiskBuildChange> = reader.diskChanges()
        for await _ in changes {
            events.send(.diskChanged)
        }
    }
}
