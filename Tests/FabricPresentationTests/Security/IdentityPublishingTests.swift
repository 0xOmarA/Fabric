import FabricCore
import FabricE2EE
import FabricPresentation
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// Whether this Mac is publishing an identity it has not confirmed, as Settings' This Mac row reads it (row K11): the
/// overview reads the identity journal through `IdentityOperations.identityBeingPublished`, the read that makes Create
/// Identity wait, and the model bounds it by `IdentityOperations.publishingWait` on the app's clock.
@MainActor
@Suite(.scratchDirectory)
struct IdentityPublishingTests {
    /// The first bootstrap's operation ID.
    static let first = Array(repeating: UInt8(1), count: 16)
    /// A later bootstrap's operation ID.
    static let second = Array(repeating: UInt8(2), count: 16)

    /// A bootstrap whose journal stands before its confirmation reads publishing; once its row is gone the overview reads
    /// nothing publishing, with no time passing.
    @Test func aBootstrapNotConfirmedReadsPublishingUntilItEnds() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let frames = TestFrames()
        let time = ManualTimeSource()
        let security = try Self.model(store, frames, time)
        await frames.run { security.statistics.applications == 1 }
        let before = security.overview?.identityPublishing

        // Act
        try await Self.start(Self.first, in: store)
        await frames.run { security.statistics.applications == 2 }
        let publishing = security.overview?.identityPublishing
        try await Self.end(in: store)
        await frames.run { security.statistics.applications == 3 }
        let ended = security.overview?.identityPublishing

        // Assert
        #expect(before == IdentityPublishing.none)
        #expect(publishing == .publishing)
        #expect(ended == IdentityPublishing.none)
        await store.release()
    }

    /// Publishing reads `publishing` until its bound and `overdue` from the bound on, a later read of the same publishing
    /// included, and nothing once it ends; a new publishing starts a new bound.
    @Test func publishingPastItsBoundReadsOverdueUntilItEnds() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let frames = TestFrames()
        let time = ManualTimeSource()
        let security = try Self.model(store, frames, time)
        await frames.run { security.statistics.applications == 1 }
        try await Self.start(Self.first, in: store)
        await frames.run { security.statistics.applications == 2 }
        await time.settle()

        // Act
        await time.advance(by: IdentityOperations.publishingWait - .seconds(1))
        let lastSecond = security.overview?.identityPublishing
        await time.advance(by: .seconds(1))
        let atBound = security.overview?.identityPublishing
        try await Self.touch(in: store)
        await frames.run { security.statistics.applications == 3 }
        let readAgain = security.overview?.identityPublishing
        try await Self.end(in: store)
        await frames.run { security.statistics.applications == 4 }
        let ended = security.overview?.identityPublishing
        try await Self.start(Self.second, in: store)
        await frames.run { security.statistics.applications == 5 }
        await time.settle()
        let again = security.overview?.identityPublishing
        await time.advance(by: IdentityOperations.publishingWait - .seconds(1))
        let againLastSecond = security.overview?.identityPublishing

        // Assert
        #expect(lastSecond == .publishing)
        #expect(atBound == .overdue)
        #expect(readAgain == .overdue)
        #expect(ended == IdentityPublishing.none)
        #expect(again == .publishing)
        #expect(againLastSecond == .publishing)
        await store.release()
    }

    /// The overview of the account of `store`, its bound measured on `time`.
    static func model(_ store: PresentationStore, _ frames: TestFrames, _ time: ManualTimeSource) throws -> SecurityModel {
        let own = OwnDevice(user: PresentationStore.me, device: try DeviceId("SECURITY"), account: PresentationStore.account)
        return SecurityModel(device: own, reader: store.readers, feed: store.feed, scheduler: frames, time: time.timeSource)
    }

    /// Writes a bootstrap's journal row before its confirmation, marking `trust` as the journal's own writes do.
    static func start(_ operation: [UInt8], in store: PresentationStore) async throws {
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(JournalRowInsert.running, Parameters(operation), effect: .changes([.trust: [.account]]))
        }
    }

    /// Writes every journal row again unchanged, marking `trust`.
    static func touch(in store: PresentationStore) async throws {
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(JournalRowsChange.touch, NoBindings(), effect: .changes([.trust: [.account]]))
        }
    }

    /// Removes every journal row, marking `trust`.
    static func end(in store: PresentationStore) async throws {
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(JournalRowsChange.remove, NoBindings(), effect: .changes([.trust: [.account]]))
        }
    }
}

/// The identity journal's row of a `bootstrapCrossSigning` (kind 1) at its second step (step code 2, before the
/// confirmation at step 3), with a material the header read never opens.
enum JournalRowInsert: StoreStatement {
    /// The row.
    case running

    /// The operation ID.
    typealias Bindings = Parameters<[UInt8]>

    /// The SQL.
    var sql: StaticString { "INSERT INTO identity_operation (operation_id, kind, step, material) VALUES (?1, 1, 2, x'00')" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Changes to every row of the identity journal.
enum JournalRowsChange: StoreStatement {
    /// Every row written again with its own step.
    case touch
    /// Every row removed.
    case remove

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .touch: "UPDATE identity_operation SET step = step"
        case .remove: "DELETE FROM identity_operation"
        }
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
