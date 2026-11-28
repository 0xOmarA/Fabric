package import FabricCore
package import FabricCrypto
package import FabricStore
package import FabricWork
internal import Synchronization
internal import os

/// `e2ee.importKeys` (EI 1.31): imports a key export file the user chose (spec "Key exports").
///
/// The first chunk streams the whole file once through `KeyExportVerifier`, so the HMAC is checked before any
/// plaintext is trusted (a wrong passphrase or an altered file ends the import with nothing merged). Every
/// further chunk reads the file forward in 256 KiB pieces through `KeyExportDecryptor` until it holds 500
/// sessions, decodes the first 500 each independently with its own outcome, and merges them in one transaction
/// with provenance `imported(.keyExport)` (EI 1.21), so their waiting events decrypt within the budget and the
/// sessions become eligible for backup upload. A session whose owner the store cannot name yet (its creating device
/// is one the store does not list) is held, sealed, until the first message of its session names its sender
/// (`HeldImportCopies`); nothing the file holds is dropped without being counted, and the outcome counts every session:
/// imported, held, already on this Mac, or refused with its reason (`KeyImportCounts`). Importing the same file again
/// adds nothing: every session is already on this Mac, stored or held, and no copy replaces one that starts earlier. A piece holds about 360 sessions of the usual size (about 730
/// bytes each in the armoured file), and the decryptor yields the sessions of the piece holding the footer only
/// when the file's end is read, so the sessions beyond the 500 are carried to the next chunk rather than merged
/// with them: a transaction never merges more than 500. Memory stays bounded by one piece and one batch whatever
/// the file's size (EI 1.33: a 300 MB import stays under 150 MB above baseline).
///
/// The batch, the totals and the user's outcome change only in `committed`, once the batch's transaction
/// committed (CR-W8-9): a batch whose transaction failed, even after `commit` returned, is offered again by the
/// next chunk, and the last batch reports `imported` only when it is stored. The second pass checks that the
/// file still has the verified bytes; a file changed between the passes ends the import with `fileChanged` and
/// the counts merged so far.
///
/// ```swift
/// let ticket = imports.submit(KeyImportRequest(source: url, passphrase: passphrase))
/// try jobs.register(ImportKeysJob(imports: imports, decryption: ingest.decryption))
/// ```
package struct ImportKeysJob: DeferredJob {
    /// `e2ee.importKeys`.
    package static let name = JobName("e2ee.importKeys")
    /// The app only.
    package static let drainPolicy = DrainPolicy.appOnly
    /// Level 3: the user is waiting for the import.
    package static let priority = JobPriority.elevated
    /// The user's import requests.
    private let imports: KeyTransfers<KeyImportRequest, KeyImportOutcome>
    /// The inbound merge and late keys.
    private let decryption: DecryptionService
    /// How many sessions one chunk merges and how many bytes one piece reads.
    package let limits: KeyImportLimits
    /// The import being read.
    private let work: ImportWork

    /// A job working through `imports`, merging through `decryption`, in chunks of `limits` (production uses the
    /// standard limits; tests lower them so a few sessions span several chunks and pieces). The file bytes its readers
    /// hold count in `census`'s `e2ee.keyExportReader` and the sessions it holds in `e2ee.importSessions` (backbone 6.4).
    package init(
        imports: KeyTransfers<KeyImportRequest, KeyImportOutcome>, decryption: DecryptionService, limits: KeyImportLimits = .standard,
        census: ResourceCensus = .standalone()
    ) {
        self.imports = imports
        self.decryption = decryption
        self.limits = limits
        work = ImportWork(pieceBytes: limits.pieceBytes, meters: ImportMeters(census: census))
    }

    /// The oldest waiting import, if any.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<KeyImportPlan> {
        guard let entry = imports.current() else {
            return .drained
        }
        return .chunk(KeyImportPlan(entry: entry))
    }

    /// Verifies the file on the first chunk, then decrypts and decodes the next batch.
    package func compute(_ plan: KeyImportPlan) async throws(JobFailure) -> KeyImportChunk {
        do {
            return .batch(try work.nextBatch(for: plan.entry, limit: limits.sessionsPerChunk))
        } catch {
            let totals = work.reset()
            imports.finish(plan.entry.ticket, with: .failed(error, mergedBefore: totals))
            Log.backup.error("key import failed: \(cases: error)")
            return .abandoned
        }
    }

    /// Merges the batch and keeps its counts until its transaction commits; an abandoned import writes nothing.
    package func commit(_ chunk: KeyImportChunk, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        guard case .batch(let batch) = chunk else {
            return .progressed(processed: 0)
        }
        var counts = KeyImportCounts()
        counts.refused = batch.refused
        var waiting = WaitingSessions()
        var attribution = SessionAttribution()
        for decoded in batch.copies {
            let room = try txn.intern(decoded.room)
            guard let copy = try attribution.inboundCopy(decoded.copy, room: room, provenance: .imported(.keyExport), in: txn) else {
                guard let claimed = decoded.copy.claimedEd25519 else {
                    counts.refused.noSigningKey += 1
                    continue
                }
                switch try HeldImportCopies.hold(decoded.copy, claimed: claimed, room: room, in: &txn) {
                case .held: counts.held += 1
                case .alreadyHeld: counts.alreadyHere += 1
                }
                continue
            }
            switch try decryption.merge(copy, waiting: &waiting, in: &txn) {
            case .stored, .improved:
                counts.imported += 1
                try HeldImportCopies.drop(decoded.copy.session, in: &txn)
            case .authenticated: counts.imported += 1
            case .unchanged: counts.alreadyHere += 1
            case .rejected: counts.refused.contradicting += 1
            }
        }
        _ = try decryption.decryptWaiting(waiting, in: &txn)
        work.merged(batch, counts: counts)
        return .progressed(processed: batch.copies.count)
    }

    /// The batch's transaction committed: its counts join the totals and the next chunk decodes the next batch;
    /// after the last batch the import is reported finished.
    package func committed(_ chunk: KeyImportChunk) {
        guard case .batch(let batch) = chunk, let totals = work.applied(batch) else {
            return
        }
        if case .last = batch.position {
            work.close()
            imports.finish(batch.ticket, with: .imported(totals))
            let refused = totals.refused
            Log.backup.info(
                "key import finished: \(totals.imported, privacy: .public) imported, \(totals.held, privacy: .public) held for their first message, \(totals.alreadyHere, privacy: .public) already here, \(refused.total, privacy: .public) refused (\(refused.unreadable, privacy: .public) unreadable, \(refused.unsupportedAlgorithm, privacy: .public) unsupported, \(refused.invalidSigningKey, privacy: .public) invalid signing key, \(refused.noSigningKey, privacy: .public) no signing key, \(refused.contradicting, privacy: .public) contradicting)"
            )
        }
    }
}

/// The import one chunk works on.
package struct KeyImportPlan: Sendable {
    /// The request.
    let entry: KeyTransferEntry<KeyImportRequest>
}

/// What one import chunk produced: a batch to merge, or nothing because the import ended with a failure, which
/// `compute` already reported to the user.
package enum KeyImportChunk: Sendable {
    /// Merge these sessions.
    case batch(KeyImportBatch)
    /// The import stopped in this chunk.
    case abandoned
}

/// The sessions one import chunk decoded. Unloggable: it holds ratchets.
package struct KeyImportBatch: Sendable, CustomReflectable {
    /// The request.
    let ticket: KeyTransferTicket
    /// The decoded copies with their rooms.
    let copies: [RoomSessionKeyCopy]
    /// Elements refused before any merge, by reason.
    let refused: KeyImportRefusals
    /// Whether the file's sessions end with these.
    let position: BatchPosition

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// How a key import ended.
package enum KeyImportOutcome: Sendable, Equatable {
    /// Every session of the file was handled, with these counts.
    case imported(KeyImportCounts)
    /// The import stopped; the counts are what was merged before it did.
    case failed(KeyImportFailure, mergedBefore: KeyImportCounts)
}

/// Why a key import stopped.
package enum KeyImportFailure: Error, Sendable, Equatable {
    /// The file could not be read.
    case file(KeyFileError)
    /// The passphrase is wrong, or the file is not an intact key export.
    case notAnIntactExport(KeyExportError)
    /// The file changed between the verifying pass and the importing pass.
    case fileChanged
}

extension KeyImportFailure {
    /// Whether the file is a key export whose passphrase did not open it: its MAC did not match, which a wrong passphrase
    /// and an altered file read alike. Every other `notAnIntactExport` is a file that is no key export (C-238).
    package var passphraseRejected: Bool {
        if case .notAnIntactExport(.badMac) = self {
            return true
        }
        return false
    }
}

/// The per-session outcomes of an import: every session of the file is in exactly one count.
package struct KeyImportCounts: Sendable, Equatable {
    /// Sessions stored, or improving or authenticating the copy this Mac held.
    package var imported = 0
    /// Sessions whose owner is not known yet, held until a message of theirs names it (`HeldImportCopies`).
    package var held = 0
    /// Sessions this Mac already had as well or better, stored or held.
    package var alreadyHere = 0
    /// Sessions refused, by reason.
    package var refused = KeyImportRefusals()

    /// No session yet.
    package init() {}

    /// The sum of two counts.
    static func + (lhs: Self, rhs: Self) -> Self {
        var sum = lhs
        sum.imported += rhs.imported
        sum.held += rhs.held
        sum.alreadyHere += rhs.alreadyHere
        sum.refused = sum.refused + rhs.refused
        return sum
    }
}

/// The sessions of an import that were refused, by reason.
package struct KeyImportRefusals: Sendable, Equatable {
    /// Elements that are not a session, or whose key does not parse or is another session than the one it is filed under.
    package var unreadable = 0
    /// Sessions of an algorithm other than `m.megolm.v1.aes-sha2`.
    package var unsupportedAlgorithm = 0
    /// Sessions naming a signing key for their creating device that is not an Ed25519 key.
    package var invalidSigningKey = 0
    /// Sessions naming no signing key, which no message could bind to a sender (the spec requires the key).
    package var noSigningKey = 0
    /// Sessions contradicting the session this Mac holds under the same ID (two sessions under one ID is forgery).
    package var contradicting = 0

    /// None.
    package init() {}

    /// Every refused session.
    package var total: Int { unreadable + unsupportedAlgorithm + invalidSigningKey + noSigningKey + contradicting }

    /// The sum of two counts.
    static func + (lhs: Self, rhs: Self) -> Self {
        var sum = lhs
        sum.unreadable += rhs.unreadable
        sum.unsupportedAlgorithm += rhs.unsupportedAlgorithm
        sum.invalidSigningKey += rhs.invalidSigningKey
        sum.noSigningKey += rhs.noSigningKey
        sum.contradicting += rhs.contradicting
        return sum
    }
}

/// The import being read: its file, its pass, the batch waiting for its transaction and the counts so far.
private final class ImportWork: Sendable {
    /// The active import.
    private let active = Mutex<ActiveImport?>(nil)
    /// The bytes one read of the file takes.
    private let pieceBytes: Int
    /// What the import holds, as the census meters it.
    private let meters: ImportMeters

    /// No import yet; the file is read `pieceBytes` at a time and what is held is metered in `meters`.
    init(pieceBytes: Int, meters: ImportMeters) {
        self.pieceBytes = pieceBytes
        self.meters = meters
    }

    /// The next batch of `entry`'s import: the batch whose transaction failed, or a newly decoded one.
    func nextBatch(for entry: KeyTransferEntry<KeyImportRequest>, limit: Int) throws(KeyImportFailure) -> KeyImportBatch {
        var current = try take(for: entry)
        if let pending = current.pending {
            return pending.batch
        }
        if case .verifying = current.pass {
            current.pass = .decrypting(try Self.verify(current.reader, passphrase: entry.request.passphrase, meters: meters))
        }
        var elements = current.carried
        while elements.count < limit, case .decrypting(var decryptor) = current.pass {
            let piece = try Self.read(current.reader)
            do {
                if piece.isEmpty {
                    elements += try decryptor.finish()
                    current.pass = .read
                } else {
                    elements += try decryptor.decrypt(piece)
                    current.pass = .decrypting(decryptor)
                }
            } catch {
                meters.report(ImportHolding(current))
                throw error == .changedSinceVerification ? .fileChanged : .notAnIntactExport(error)
            }
            meters.report(ImportHolding(readerBytes: current.pass.bufferedBytes, sessions: elements.count))
        }
        current.carried = Array(elements.dropFirst(limit))
        let position: BatchPosition =
            switch current.pass {
            case .read where current.carried.isEmpty: .last
            case .verifying, .decrypting, .read: .more
            }
        let batch = Self.decode(Array(elements.prefix(limit)), ticket: entry.ticket, position: position)
        current.pending = PendingBatch(batch: batch, merged: nil)
        active.withLock { [current] held in held = current }
        meters.report(ImportHolding(current))
        return batch
    }

    /// Records the counts of a transaction merging `batch`, which joins the totals only once it commits; a later
    /// transaction offered the same batch replaces them.
    func merged(_ batch: KeyImportBatch, counts: KeyImportCounts) {
        active.withLock { held in
            guard var current = held, current.ticket == batch.ticket, let pending = current.pending else {
                return
            }
            current.pending = PendingBatch(batch: pending.batch, merged: counts)
            held = current
        }
    }

    /// Records that the transaction merging `batch` committed: the batch is no longer pending and its counts join
    /// the totals, which this returns; nil when no transaction of `batch` ran in this import.
    func applied(_ batch: KeyImportBatch) -> KeyImportCounts? {
        let applied = active.withLock { held -> ActiveImport? in
            guard var current = held, current.ticket == batch.ticket, let counts = current.pending?.merged else {
                return nil
            }
            current.pending = nil
            current.totals = current.totals + counts
            held = current
            return current
        }
        guard let applied else {
            return nil
        }
        meters.report(ImportHolding(applied))
        return applied.totals
    }

    /// Closes the file of the finished import.
    func close() {
        active.withLock { held in
            held?.reader.close()
            held = nil
        }
        meters.report(.nothing)
    }

    /// Forgets the active import; returns what it had merged.
    func reset() -> KeyImportCounts {
        let totals = active.withLock { held in
            let totals = held?.totals ?? KeyImportCounts()
            held?.reader.close()
            held = nil
            return totals
        }
        meters.report(.nothing)
        return totals
    }

    /// The active import of `entry`, opened when this is its first chunk.
    private func take(for entry: KeyTransferEntry<KeyImportRequest>) throws(KeyImportFailure) -> ActiveImport {
        if let held = active.withLock({ held -> ActiveImport? in held?.ticket == entry.ticket ? held : nil }) {
            return held
        }
        do {
            return ActiveImport(ticket: entry.ticket, reader: try KeyFileReader(opening: entry.request.source, pieceBytes: pieceBytes))
        } catch {
            throw .file(error)
        }
    }

    /// The first pass: the HMAC over the whole file, then back to its start.
    private static func verify(_ reader: KeyFileReader, passphrase: Passphrase, meters: ImportMeters) throws(KeyImportFailure)
        -> KeyExportDecryptor
    {
        var verifier = KeyExportVerifier(passphrase: passphrase)
        defer { meters.report(.nothing) }
        do {
            while case let piece = try read(reader), !piece.isEmpty {
                try verifier.consume(piece)
                meters.report(ImportHolding(readerBytes: verifier.bufferedBytes, sessions: 0))
            }
            let verified = try verifier.finish()
            do {
                try reader.rewind()
            } catch {
                throw KeyImportFailure.file(error)
            }
            return KeyExportDecryptor(verified: verified)
        } catch let failure as KeyImportFailure {
            throw failure
        } catch let failure as KeyExportError {
            throw .notAnIntactExport(failure)
        } catch {
            throw .notAnIntactExport(.truncated)
        }
    }

    /// The next piece of the file.
    private static func read(_ reader: KeyFileReader) throws(KeyImportFailure) -> [UInt8] {
        do {
            return try reader.next()
        } catch {
            throw .file(error)
        }
    }

    /// Decodes each element independently, counting each refusal by its reason.
    private static func decode(_ elements: [KeyExportElement], ticket: KeyTransferTicket, position: BatchPosition) -> KeyImportBatch {
        var copies: [RoomSessionKeyCopy] = []
        var refused = KeyImportRefusals()
        for element in elements {
            guard case .session(let bytes) = element else {
                refused.unreadable += 1
                continue
            }
            switch SessionKeyCoding.exportCopy(bytes) {
            case .success(let copy): copies.append(copy)
            case .failure(.unsupportedAlgorithm): refused.unsupportedAlgorithm += 1
            case .failure(.invalidClaimedKey): refused.invalidSigningKey += 1
            case .failure(.malformed), .failure(.malformedKey), .failure(.sessionMismatch): refused.unreadable += 1
            }
        }
        return KeyImportBatch(ticket: ticket, copies: copies, refused: refused, position: position)
    }
}

/// What an import holds, as the census meters it (backbone 6.4).
private struct ImportHolding: Sendable, Equatable {
    /// The file bytes held by the verifier or the decryptor.
    let readerBytes: Int
    /// The sessions decrypted and not yet merged by a committed transaction.
    let sessions: Int

    /// Nothing held: no import, or between the passes.
    static let nothing = ImportHolding(readerBytes: 0, sessions: 0)

    /// These amounts.
    init(readerBytes: Int, sessions: Int) {
        self.readerBytes = readerBytes
        self.sessions = sessions
    }

    /// What `current` holds: its decryptor's buffers, its carried sessions and its pending batch.
    init(_ current: ActiveImport) {
        let pending = current.pending.map { $0.batch.copies.count &+ $0.batch.refused.total } ?? 0
        self.init(readerBytes: current.pass.bufferedBytes, sessions: current.carried.count &+ pending)
    }
}

/// The census meters of an import (backbone 6.4): `e2ee.keyExportReader` for the file bytes the readers hold and
/// `e2ee.importSessions` for the sessions held (a count of sessions in a held-amount meter, so its peak is read like a
/// byte meter's). Two sizes of file give the same peaks when the import streams.
final class ImportMeters: Sendable {
    /// The readers' bytes.
    private let readerBytes: HeldAmount
    /// The sessions held.
    private let sessions: HeldAmount

    /// Meters in `census`.
    init(census: ResourceCensus) {
        readerBytes = HeldAmount(in: census.heldBytes(CensusName("e2ee.keyExportReader")))
        sessions = HeldAmount(in: census.heldBytes(CensusName("e2ee.importSessions")))
    }

    /// The import now holds `holding`.
    fileprivate func report(_ holding: ImportHolding) {
        readerBytes.holds(holding.readerBytes)
        sessions.holds(holding.sessions)
    }
}

/// The state of the import being read.
private struct ActiveImport: Sendable {
    /// Its request.
    let ticket: KeyTransferTicket
    /// The file.
    let reader: KeyFileReader
    /// Which pass it is in.
    var pass = ImportPass.verifying
    /// The decoded batch whose transaction has not committed yet.
    var pending: PendingBatch?
    /// Sessions decrypted from the last piece read beyond the batch limit, which open the next batch.
    var carried: [KeyExportElement] = []
    /// What was merged so far.
    var totals = KeyImportCounts()
}

/// A decoded batch not yet merged by a committed transaction.
private struct PendingBatch: Sendable {
    /// The batch, offered again until a transaction merging it commits.
    let batch: KeyImportBatch
    /// The counts of the last transaction that merged it, applied to the totals only once that transaction
    /// commits; nil before any transaction merged it.
    let merged: KeyImportCounts?
}

/// The pass of an import.
private enum ImportPass: Sendable {
    /// Checking the HMAC.
    case verifying
    /// Reading the verified file again.
    case decrypting(KeyExportDecryptor)
    /// The verified file was read to its end and its HMAC checked again; only the carried sessions remain.
    case read

    /// The file bytes the pass's reader holds.
    var bufferedBytes: Int {
        switch self {
        case .verifying, .read: 0
        case .decrypting(let decryptor): decryptor.bufferedBytes
        }
    }
}

/// How much one chunk of `e2ee.importKeys` reads and merges (EI 1.31, 1.33): the sessions merged in one transaction and
/// the bytes read from the file at a time. Both bound the memory an import holds whatever the file's size.
package struct KeyImportLimits: Sendable, Equatable {
    /// Sessions merged per transaction.
    package let sessionsPerChunk: Int
    /// Bytes read from the file per piece.
    package let pieceBytes: Int

    /// Production: 500 sessions per transaction, 256 KiB pieces.
    package static let standard = KeyImportLimits(sessionsPerChunk: 500, pieceBytes: KeyFileReader.standardPieceBytes)

    /// Limits from their parts; counts below one are raised to one, so every chunk and every read makes progress.
    package init(sessionsPerChunk: Int, pieceBytes: Int) {
        self.sessionsPerChunk = max(sessionsPerChunk, 1)
        self.pieceBytes = max(pieceBytes, 1)
    }
}
