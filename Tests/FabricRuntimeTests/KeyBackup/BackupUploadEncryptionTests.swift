import FabricAPI
import FabricCore
import FabricCrypto
@testable import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Foundation
import Synchronization
import Testing

/// A backup upload chunk whose sessions do not all encrypt (EI 1.27; the audit's C-5): only the sessions encrypted into
/// the `PUT` are recorded as backed up, so one that could not be encrypted stays eligible for the next chunk, and a chunk
/// none of whose sessions encrypted sends nothing and fails, to be tried again after the drain's pause. Before, every
/// session of the chunk was recorded as backed up, and an all-failed chunk sent an empty `PUT`. Sessions encrypt through
/// the job's cipher, which the test fails for chosen sessions (with a valid key the production cipher fails only inside
/// the key's coding).
@Suite(.scratchDirectory)
struct BackupUploadEncryptionTests {
    /// Three sessions, one of which does not encrypt: the `PUT` carries two, two are recorded as backed up, and the third
    /// is still eligible.
    @Test func aSessionThatDoesNotEncryptStaysEligible() async throws {
        // Arrange
        let setUp = try await Self.threeSessions()
        let refused = setUp.sessions[0]
        let server = RecordingBackupServer()
        let job = Self.job(on: setUp.unit, server: server, refusing: [refused])

        // Act
        let output = try await job.compute(.upload(try await Self.batch(on: setUp.unit, backup: setUp.backup)))
        _ = try await setUp.unit.write { txn throws(StoreFailure) in try job.commit(output, in: &txn) }
        let eligible = try await Self.eligible(on: setUp.unit)

        // Assert
        #expect(server.uploads == 1)
        #expect(eligible == [refused])
    }

    /// No session of the chunk encrypts: nothing is sent, the chunk fails, and every session is still eligible.
    @Test func aChunkWithNothingEncryptedSendsNothing() async throws {
        // Arrange
        let setUp = try await Self.threeSessions()
        let server = RecordingBackupServer()
        let job = Self.job(on: setUp.unit, server: server, refusing: Set(setUp.sessions))
        let batch = try await Self.batch(on: setUp.unit, backup: setUp.backup)

        // Act
        var failed = false
        do {
            let output = try await job.compute(.upload(batch))
            _ = try await setUp.unit.write { txn throws(StoreFailure) in try job.commit(output, in: &txn) }
        } catch {
            failed = true
        }
        let eligible = try await Self.eligible(on: setUp.unit)

        // Assert
        #expect(failed)
        #expect(server.uploads == 0)
        #expect(eligible == Set(setUp.sessions))
    }

    /// A unit store with a backup and three sessions of Bob's, none backed up yet.
    static func threeSessions() async throws -> ThreeSessions {
        let unit = try await DecryptionUnit.make(backup: true)
        let backup = try await UnitBackup.make(on: unit)
        let bob = try UserId("@bob:fabric.test")
        let secrets = try OlmAccountSecrets.generate()
        let creator = UnitCreator(user: bob, curve: secrets.identityKey.publicKey, ed25519: secrets.signingKey.publicKey)
        let pending = SenderEvidence.pendingDevice(curve25519: creator.curve, claimedEd25519: creator.ed25519)
        var sessions: [FabricCore.MegolmSessionId] = []
        for _ in 0..<3 {
            let outbound = try Megolm.newOutbound()
            _ = try await unit.deliver(outbound, creator: creator, provenance: .direct(pending))
            sessions.append(try MegolmSessionIdText.of(outbound))
        }
        return ThreeSessions(unit: unit, backup: backup, sessions: sessions)
    }

    /// The upload job of `unit` putting to `server`, whose cipher fails for `refusing`.
    static func job(on unit: DecryptionUnit, server: RecordingBackupServer, refusing: Set<FabricCore.MegolmSessionId>) -> BackupUploadJob {
        BackupUploadJob(
            device: unit.unit.own, sender: server, creator: unit.creator, limits: .standard,
            cipher: { item, key in
                guard !refusing.contains(item.eligible.session) else {
                    throw BackupUploadTestError.refused
                }
                return try BackupUploadJob.standardCipher(item, key)
            })
    }

    /// The chunk the job would plan: every eligible session, for the backup's version and key.
    static func batch(on unit: DecryptionUnit, backup: UnitBackup) async throws -> BackupUploadBatch {
        let version = backup.version
        let publicKey = backup.key.publicKey
        return try await unit.read { snapshot throws(StoreFailure) -> BackupUploadBatch in
            let generation = try BackupStateStore.current(in: snapshot).generation
            var items: [BackupUploadItem] = []
            for eligible in try BackupEligibility.next(limit: 10, generation: generation, in: snapshot) {
                guard let id = CryptoSessionID(eligible.session), case .found(let stored) = try InboundMegolmStore.session(id.crypto, in: snapshot)
                else {
                    continue
                }
                items.append(BackupUploadItem(eligible: eligible, stored: stored, verified: false))
            }
            return BackupUploadBatch(version: version, generation: generation, publicKey: publicKey, items: items)
        }
    }

    /// The sessions still eligible for upload.
    static func eligible(on unit: DecryptionUnit) async throws -> Set<FabricCore.MegolmSessionId> {
        try await unit.read { snapshot throws(StoreFailure) in
            let generation = try BackupStateStore.current(in: snapshot).generation
            return Set(try BackupEligibility.next(limit: 10, generation: generation, in: snapshot).map(\.session))
        }
    }
}

/// The unit store, its backup and Bob's sessions.
struct ThreeSessions {
    /// The store.
    let unit: DecryptionUnit
    /// The backup.
    let backup: UnitBackup
    /// The sessions.
    let sessions: [FabricCore.MegolmSessionId]
}

/// A homeserver that accepts every key upload and counts them; anything else is refused.
final class RecordingBackupServer: RequestSender {
    /// The uploads answered.
    private let count = Mutex(0)

    /// How many uploads were answered.
    var uploads: Int { count.withLock { $0 } }

    /// Accepts a key upload.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        guard E.operation == .putRoomKeys else {
            throw .rejected(.notFound, status: 404)
        }
        count.withLock { $0 += 1 }
        do throws(ResponseDecodingError) {
            let value = try E.decode(HTTPResponse(status: 200, body: .memory(Array(#"{"etag":"1","count":2}"#.utf8))))
            return Received(value: value, receivedAt: .now, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: options.trace, attempt: 1))
        } catch {
            throw .protocolViolation(error)
        }
    }

    /// Reads go through `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }
}

/// Why the test's cipher refused a session.
enum BackupUploadTestError: Error {
    /// Refused on purpose.
    case refused
}
