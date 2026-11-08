@testable import FabricAccount
import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// The custodian's item lanes run their calls on threads of their own, which a task-local value does not follow; they
/// carry the caller's crash scope there, so a backend double sees the caller's crash-world incarnation and can drop a
/// dead one's calls (DC 20.3, CR-W13-32).
@Suite(.scratchDirectory)
struct CustodianLaneScopeTests {
    /// A read inside a crash scope reaches the backend in that scope; a read outside every scope reaches it in none.
    @Test func itemLaneCallsReachTheBackendInTheCallersCrashScope() async throws {
        // Arrange
        let backend = ScopeRecordingBackend()
        let time = ManualTimeSource()
        let custodian = KeyCustodian(backend: backend, namespace: .testRun("unit"), time: time.timeSource)
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let world = try TestScratch.newFolder(named: "world")

        // Act
        let scoped = await CrashPoints.withRules([], world: world) { scope in
            let read = await custodian.readSealingItem(account, deadline: .background)
            return ScopedRead(scope: ObjectIdentifier(scope), absent: Self.isAbsent(read))
        }
        let unscoped = await custodian.readSealingItem(account, deadline: .background)

        // Assert
        #expect(scoped.absent)
        #expect(Self.isAbsent(unscoped))
        #expect(backend.scopes == [scoped.scope, nil])
    }

    /// Whether a read found no item.
    private static func isAbsent(_ read: SealingItemRead) -> Bool {
        if case .absent = read {
            return true
        }
        return false
    }
}

/// A read made inside a scope.
private struct ScopedRead: Sendable {
    /// The scope.
    let scope: ObjectIdentifier
    /// Whether the read found no item.
    let absent: Bool
}

/// A backend that holds no item and records the crash scope each read runs in.
private final class ScopeRecordingBackend: KeychainBackend {
    /// The scope of each read, in order; `nil` for a read outside every scope.
    private let recorded = Mutex<[ObjectIdentifier?]>([])

    /// The scopes recorded so far.
    var scopes: [ObjectIdentifier?] {
        recorded.withLock { $0 }
    }

    /// Records the scope and answers that no item exists.
    func read(_ item: KeychainItemName) -> KeychainRead {
        let scope = CrashPoints.scope.map(ObjectIdentifier.init)
        recorded.withLock { $0.append(scope) }
        return .failed(.itemNotFound)
    }

    /// Refuses: the test only reads.
    func add(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        .interactionNotAllowed
    }

    /// Refuses: the test only reads.
    func update(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        .interactionNotAllowed
    }

    /// Refuses: the test only reads.
    func delete(_ item: KeychainItemName) -> KeychainStatus {
        .interactionNotAllowed
    }
}
