import FabricAPI
import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// Every role's account context reads the server's upload limit from the account's stored server facts (R031, ES 1.2.5,
/// DC 12.5): the app, the agent and `FabricHost` build the same `AccountContext`, whose `uploadLimit` the send's
/// `checkLimits` step reads inside its own transaction, so a limit `ServerFactsJob` recorded blocks an oversized file in
/// whichever role owns the account, and a later refresh's limit is the one the next send sees.
@Suite(.serialized, .scratchDirectory)
struct AccountUploadLimitTests {
    /// In each role, the context reads the stated 1000 bytes the account's store holds, and 4000 once a refresh
    /// recorded that instead, in the same transactions the send's step would read them in.
    @Test(arguments: [RuntimeRole.app, .agent, .host(.app), .host(.agent)])
    func everyRolesAccountContextReadsTheStoredUploadSize(_ role: RuntimeRole) async throws {
        // Arrange
        let unit = try await RuntimeUnit.make()
        let row = try await unit.signIn()
        let context = AccountContext(account: row, role: role, environment: unit.environment)
        let store = StoreLocation(root: unit.paths, account: row.key)
        let lease = try await FileLeaseAcquirer(modules: try AccountComposition.accountModules()).acquire(store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: store, lease: lease, registry: .empty, sealing: unit.custodian.sealingKey(for: row.key), feed: ChangeFeed())
        let source = context.uploadLimit
        let stated = try Self.facts(uploadSize: 1_000, at: 1)
        let refresh = try Self.facts(uploadSize: 4_000, at: 2)

        // Act
        let first = try await writer.write(.commandImport(TraceID.random()), context: RuntimeUnit.context) {
            txn throws(StoreFailure) -> UploadLimit in
            try ServerFactsRecord.record(stated, in: &txn)
            return try source.uploadLimit(in: txn)
        }.value
        let refreshed = try await writer.write(.commandImport(TraceID.random()), context: RuntimeUnit.context) {
            txn throws(StoreFailure) -> UploadLimit in
            try ServerFactsRecord.record(refresh, in: &txn)
            return try source.uploadLimit(in: txn)
        }.value
        await writer.release()

        // Assert
        #expect(first == .bytes(1_000))
        #expect(refreshed == .bytes(4_000))
    }

    /// Facts of a refresh at commit `sequence` whose media configuration states `uploadSize`.
    static func facts(uploadSize: Int64, at sequence: Int64) throws(CounterError) -> ServerFacts {
        ServerFacts(
            versions: .unknown(.notYetLoaded), capabilities: .unknown(.notYetLoaded), mediaConfig: .known(MediaConfig(uploadSize: uploadSize)),
            authMetadata: .unknown(.notYetLoaded), refreshedAt: try CommitSeq(sequence))
    }
}
