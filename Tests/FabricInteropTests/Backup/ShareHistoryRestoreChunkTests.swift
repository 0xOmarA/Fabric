import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricProtocol
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The restore a history share runs for its room before building the bundle (EI 1.27, 1.30; C72): the room's
/// sessions are decrypted off the writer and merged at most 250 per transaction, however many the backup holds.
@Suite(.scratchDirectory, .serialized)
struct ShareHistoryRestoreChunkTests {
    /// A share of a room whose backup holds 1,000 sessions: the transaction recording the fetch merges none, and
    /// four merge transactions follow with 250 each before the share moves on to building its bundle; the room is
    /// recorded done with 1,000 imported after one fetch.
    @Test func largeRoomRestoreMergesAtMost250SessionsPerTransaction() async throws {
        // Arrange
        let share = try await ShareRestoreRig.make(sessions: 1_000)

        // Act
        let run = try await share.drive(.commitsEveryTransaction)

        // Assert
        #expect(run.mergedPerTransaction == [0, 250, 250, 250, 250])
        #expect(run.endStep == .build)
        #expect(try await share.heldFromBackup() == 1_000)
        #expect(try await share.summary() == RestoreSummary(pending: 0, done: 1, failed: 0, imported: 1_000, rejected: 0))
        #expect(share.server.fetchCount == 1)
    }

    /// The second merge transaction rolls back after the kind's writes: the retried step, with the payload the
    /// rollback left, merges the same 250 sessions again, and the room still ends with all 1,000 held, counted
    /// once, from a single fetch.
    @Test func mergeTransactionThatRollsBackIsMergedAgainFromTheSameFetch() async throws {
        // Arrange
        let share = try await ShareRestoreRig.make(sessions: 1_000)

        // Act
        let run = try await share.drive(.rollsBackMergeNumber(2))

        // Assert
        #expect(run.mergedPerTransaction == [0, 250, 0, 250, 250, 250])
        #expect(run.endStep == .build)
        #expect(try await share.heldFromBackup() == 1_000)
        #expect(try await share.summary() == RestoreSummary(pending: 0, done: 1, failed: 0, imported: 1_000, rejected: 0))
        #expect(share.server.fetchCount == 1)
    }

    /// Another owner resumes the share after two merges (a kind instance holding no fetch): it fetches the room
    /// again, merges from the start in batches of 250, and the counts the payload carried keep the room's import
    /// count at exactly 1,000.
    @Test func resumedShareWithoutHeldFetchFetchesAgainAndCountsEachSessionOnce() async throws {
        // Arrange
        let share = try await ShareRestoreRig.make(sessions: 1_000)

        // Act
        let run = try await share.drive(.handsOverAfterMerge(2))

        // Assert
        #expect(run.mergedPerTransaction == [0, 250, 250, 0, 0, 0, 0, 250, 250])
        #expect(run.endStep == .build)
        #expect(try await share.heldFromBackup() == 1_000)
        #expect(try await share.summary() == RestoreSummary(pending: 0, done: 1, failed: 0, imported: 1_000, rejected: 0))
        #expect(share.server.fetchCount == 2)
    }
}

/// One device whose backup of one room holds the made sessions, with a history share of that room driven one
/// step per transaction as the intent engine runs it.
private struct ShareRestoreRig {
    /// The device.
    let core: CoreDevice
    /// The backup server.
    let server: CannedBackupServer
    /// The share's room.
    let room: RoomId
    /// The backup version.
    let version: BackupVersion
    /// The made sessions' IDs.
    let ids: [String]
    /// Builds a kind instance, as each owner of the share would.
    let kind: @Sendable () throws -> ShareHistoryKind

    /// A device holding the key of a backup version whose room holds `sessions` sessions.
    static func make(sessions: Int) async throws -> ShareRestoreRig {
        let key = try BackupPrivateKey.generate()
        let core = try await CoreDevice.create(sender: ToDeviceServer(), oneTimeKeys: 0)
        let made = try FabricBackedUpSessions.make(sessions, sender: try await core.keys(), key: key)
        let room = try RoomId("!share:fabric.test")
        let version = try BackupVersion("1")
        try await RestoreFixture.prepare(core, room: room, version: version, key: key)
        let server = CannedBackupServer(sessions: made.sessions)
        let staging = AccountFolder(["staging"], in: try TestScratch.newFolder(named: "share-account"))
        return ShareRestoreRig(
            core: core, server: server, room: room, version: version, ids: made.ids,
            kind: {
                ShareHistoryKind(
                    device: core.own, sender: server, facts: SharedVisibility(), staging: staging, readers: core.readers,
                    decryption: core.ingest.decryption, creator: IntentCreator(kinds: IntentKindRegistry()))
            })
    }

    /// Runs the share from `prepare` until it leaves the restore, one transaction per step, and reports how
    /// many sessions each transaction after `prepare` added. The fault `plan` names happens once.
    func drive(_ plan: ShareRunPlan) async throws -> ShareRun {
        var kind = try self.kind()
        var fault = plan
        var payload = ShareHistoryPayload(room: room, invitee: try UserId("@bob:fabric.test"), stage: .planned)
        let first = try await core.write { [kind, payload] txn throws(StoreFailure) in try kind.runLocal(.prepare, payload, in: &txn) }
        guard case .next(var step, let next) = first else {
            throw ShareRigError.unexpectedResult
        }
        payload = next
        var merged: [Int] = []
        var merges = 0
        var held = try await heldFromBackup()
        while step == .restore || step == .merge {
            if step == .merge {
                merges += 1
            }
            let commit: ManualChunkCommit = step == .merge && fault == .rollsBackMergeNumber(merges) ? .rollsBackAfterTheJobsWrites : .commits
            let result = try await run(step, payload, kind: kind, commit: commit)
            let now = try await heldFromBackup()
            merged.append(now - held)
            held = now
            switch result {
            case .committed(.next(let nextStep, let nextPayload)):
                step = nextStep
                payload = nextPayload
            case .committed:
                throw ShareRigError.unexpectedResult
            case .rolledBack:
                fault = .commitsEveryTransaction
            }
            if fault == .handsOverAfterMerge(merges), step == .merge {
                kind = try self.kind()
                fault = .commitsEveryTransaction
            }
        }
        return ShareRun(mergedPerTransaction: merged, endStep: step)
    }

    /// Runs one step: a local step in one transaction, or the request and then its record in one transaction,
    /// which ends as `commit` says.
    private func run(_ step: ShareHistoryStep, _ payload: ShareHistoryPayload, kind: ShareHistoryKind, commit: ManualChunkCommit) async throws
        -> ShareStepResult
    {
        let response: ShareHistoryResponse?
        switch step {
        case .restore: response = try await kind.runRemote(step, payload, trace: TraceID.random())
        case .prepare, .merge, .build, .upload, .query: response = nil
        }
        do {
            let result = try await core.write { txn throws(StoreFailure) in
                let result =
                    if let response {
                        try kind.record(step, response, payload, in: &txn)
                    } else {
                        try kind.runLocal(step, payload, in: &txn)
                    }
                switch commit {
                case .commits: return result
                case .rollsBackAfterTheJobsWrites:
                    throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "injected after the step's writes"))
                }
            }
            return .committed(result)
        } catch StoreFailure.constraint(let name) where name.detail == "injected after the step's writes" {
            return .rolledBack
        }
    }

    /// How many of the made sessions the store holds from the backup.
    func heldFromBackup() async throws -> Int {
        try await FabricBackedUpSessions.heldFromBackup(ids, on: core)
    }

    /// The restore totals of the version.
    func summary() async throws -> RestoreSummary {
        let version = self.version
        return try await core.read { txn throws(StoreFailure) in try RestoreProgressStore.summary(version, in: txn) }
    }
}

/// How a driven share's transactions end.
private enum ShareRunPlan: Equatable {
    /// Every transaction commits.
    case commitsEveryTransaction
    /// The merge transaction with this number (from 1) rolls back once after the kind's writes.
    case rollsBackMergeNumber(Int)
    /// After the merge with this number (from 1) a new kind instance, holding no fetch, takes over.
    case handsOverAfterMerge(Int)
}

/// What a driven share did.
private struct ShareRun {
    /// The sessions each transaction after `prepare` added to the store.
    let mergedPerTransaction: [Int]
    /// The step the share moved to when it left the restore.
    let endStep: ShareHistoryStep
}

/// How one driven step's transaction ended.
private enum ShareStepResult: Sendable {
    /// It committed with this result.
    case committed(StepResult<ShareHistoryStep, ShareHistoryPayload>)
    /// It rolled back.
    case rolledBack
}

/// Why the rig stopped.
private enum ShareRigError: Error {
    /// A step answered something other than a next step.
    case unexpectedResult
}

/// Room facts of a room whose history visibility is `shared`, the only fact the share's restore reads.
private struct SharedVisibility: RoomFactsSource {
    /// Not known.
    func encryption(of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RoomEncryptionFact { .unknown }
    /// Not known.
    func encryption(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RoomEncryptionFact { .unknown }
    /// Not known.
    func recipients(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<ShareRecipients> {
        .unknown(.notYetLoaded)
    }
    /// `shared`.
    func historyVisibility(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<HistoryVisibility> {
        .known(.shared)
    }
    /// Not known.
    func ownMembership(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<OwnRoomMembership> {
        .unknown(.notYetLoaded)
    }
}
