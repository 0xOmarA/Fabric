import FabricCore
@testable import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The run a store's creator and owner name is the `ProcessIdentity` injected into `AccountStoreFile` and
/// `FileLeaseAcquirer` (backbone 3.1, 3.3; CR-W13-102), never the process read from `ProcessInfo`: an in-process rig of
/// test hosts gives each member its own pid and instance, and an app escalating a yield probes the pid the holder
/// record names. The pids here are stand-ins no process of this test has, so a write of the real pid shows.
@Suite(.scratchDirectory)
struct ProcessIdentityOwnershipTests {
    /// A store created as one member names it in the `ownership` row; acquired as another, the row and the lock file's
    /// holder record name the acquiring member's pid and instance, and the role it acquired as.
    @Test func memberCreatingAndAcquiringAStoreIsTheRunItsOwnershipRowAndHolderRecordName() async throws {
        // Arrange
        let root = FabricPaths(root: try TestScratch.newFolder(named: "member-identity"))
        let store = StoreLocation(root: root, account: try AccountKey("0123456789abcdef0123456789abcdef"))
        let modules = try SchemaModuleSet.accountStore([ProbeModule.self])
        let creator = ProcessIdentity(pid: 90_001, instance: .drawn())
        let owner = ProcessIdentity(pid: 90_002, instance: .drawn())
        _ = try AccountStoreFile.create(store, modules: modules, creator: .app, process: creator)
        let created = try StoreFileFacts(store).ownership

        // Act
        let lease = try await FileLeaseAcquirer(modules: modules, process: owner).acquire(store, as: .host, wait: .immediate)
        let refusal = await #expect(throws: OwnershipFailure.self) {
            _ = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        }
        let acquired = try StoreFileFacts(store).ownership
        let generation = lease.generation

        // Assert
        #expect(created.map(Self.holder) == ["app 90001"])
        #expect(acquired.map(Self.holder) == ["host 90002"])
        #expect(generation == (try OwnershipGeneration(1)))
        guard case .heldBy(.recorded(let identity)) = refusal else {
            Issue.record("expected a recorded holder, got \(String(describing: refusal))")
            return
        }
        #expect(identity.pid == owner.pid)
        #expect(identity.instance == owner.instance)
        #expect(identity.role == .host)
    }

    /// Two members drawn in one process are told apart by their instances as two processes are, and neither is the
    /// process's own instance.
    @Test func drawnMemberInstancesDifferFromEachOtherAndFromTheProcessInstance() {
        // Arrange
        let first = ProcessInstanceID.drawn()

        // Act
        let second = ProcessInstanceID.drawn()

        // Assert
        #expect(first != second)
        #expect(first != ProcessIdentity.current.instance)
        #expect(ProcessIdentity.current.instance == .current)
        #expect(ProcessIdentity.current.pid == ProcessInfo.processInfo.processIdentifier)
    }

    /// The holder role and pid of an `ownership` row's facts line (`generation role pid build commit`).
    private static func holder(_ line: String) -> String {
        line.split(separator: " ").dropFirst().prefix(2).joined(separator: " ")
    }
}
