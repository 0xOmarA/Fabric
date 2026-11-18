package import FabricCore
package import FabricCrypto
package import FabricStore
package import FabricWork
internal import Synchronization
internal import os

/// `e2ee.exportKeys` (EI 1.31): writes every held session to the file the user chose, encrypted with their
/// passphrase (spec "Key exports").
///
/// Each chunk reads the next 500 sessions in `session_nid` order from a reader snapshot and streams their
/// `ExportedSessionData` through `KeyExportWriter` (AES-CTR and HMAC computed incrementally, Base64 lines)
/// into the file, so memory stays one page however many sessions there are (matrix-rust-sdk#2914); the last
/// chunk writes the HMAC and the footer. Nothing is written to the store. The passphrase's PBKDF2 runs once,
/// off the writer, in the first chunk. It runs only in the app (`appOnly`). The file takes the destination's place
/// only once its footer is written (`KeyFileWriter`): a failed page deletes it, and a quit or a kill mid-export leaves
/// the destination as it was, an earlier export the user chose to replace included.
///
/// ```swift
/// let ticket = exports.submit(KeyExportRequest(destination: url, passphrase: passphrase))
/// try jobs.register(ExportKeysJob(exports: exports))
/// ```
package struct ExportKeysJob: DeferredJob {
    /// `e2ee.exportKeys`.
    package static let name = JobName("e2ee.exportKeys")
    /// The app only.
    package static let drainPolicy = DrainPolicy.appOnly
    /// Level 3: the user is waiting for the file.
    package static let priority = JobPriority.elevated
    /// The user's export requests.
    private let exports: KeyTransfers<KeyExportRequest, KeyExportOutcome>
    /// The export being written.
    private let work = ExportWork()
    /// The PBKDF2 round count of new files: the spec's 500,000 in production.
    package let rounds: Int
    /// How many sessions one chunk writes.
    package let limits: KeyExportLimits

    /// A job working through `exports`; `rounds` is the PBKDF2 round count of the files it writes and `limits` the
    /// sessions per chunk (tests pass small values, the app the defaults).
    package init(exports: KeyTransfers<KeyExportRequest, KeyExportOutcome>, rounds: Int = 500_000, limits: KeyExportLimits = .standard) {
        self.exports = exports
        self.rounds = rounds
        self.limits = limits
    }

    /// The next page of the oldest waiting export.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<ExportPage> {
        guard let entry = exports.current() else {
            return .drained
        }
        let cursor = work.cursor(for: entry.ticket)
        var items: [ExportItem] = []
        var last = cursor
        for row in try snapshot.query(ExportPageQuery.next, Parameters(cursor, Int64(limits.sessionsPerChunk))) {
            last = row.nid
            guard let id = CryptoSessionID(row.session), case .found(let stored) = try InboundMegolmStore.session(id.crypto, in: snapshot) else {
                continue
            }
            items.append(ExportItem(stored: stored, room: row.room))
        }
        return .chunk(ExportPage(entry: entry, items: items, last: last, position: last == cursor ? .last : .more))
    }

    /// Encrypts the page into the file, or finishes the file after the last page.
    package func compute(_ page: ExportPage) async throws(JobFailure) -> Int {
        do {
            switch try work.write(page, rounds: rounds) {
            case .continued(let written):
                return written
            case .finished(let written, let totals):
                exports.finish(page.entry.ticket, with: .exported(sessions: totals.exported, skipped: totals.skipped))
                Log.backup.info("key export written: \(totals.exported, privacy: .public) sessions, \(totals.skipped, privacy: .public) skipped")
                return written
            }
        } catch {
            work.reset()
            exports.finish(page.entry.ticket, with: .failed(error))
            Log.backup.error("key export failed: \(cases: error)")
            return 0
        }
    }

    /// Nothing is written to the store.
    package func commit(_ output: Int, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        .progressed(processed: output)
    }
}

/// What one export chunk writes.
package struct ExportPage: Sendable {
    /// The request.
    let entry: KeyTransferEntry<KeyExportRequest>
    /// The page's sessions.
    let items: [ExportItem]
    /// The last `session_nid` read.
    let last: Int64
    /// `.last` when no session follows the cursor: this page finishes the file.
    let position: BatchPosition
}

/// One session to export. Unloggable: it holds the ratchet.
struct ExportItem: Sendable, CustomReflectable {
    /// The held copy.
    let stored: StoredInboundSession
    /// Its room.
    let room: RoomId

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    var customMirror: Mirror { Mirror(self, children: []) }
}

/// How a key export ended.
package enum KeyExportOutcome: Sendable, Equatable {
    /// The file holds this many sessions; `skipped` could not be exported.
    case exported(sessions: Int, skipped: Int)
    /// The file could not be written.
    case failed(KeyExportFailure)
}

/// Why a key export failed.
package enum KeyExportFailure: Error, Sendable, Equatable {
    /// The file could not be created or written.
    case file(KeyFileError)
    /// The export cipher failed.
    case cipher(KeyExportError)
}

/// The export being written: its writer, its file, its cursor and its counts.
private final class ExportWork: Sendable {
    /// The active export.
    private let active = Mutex<ActiveExport?>(nil)

    /// The cursor of `ticket`'s export: 0 before it started.
    func cursor(for ticket: KeyTransferTicket) -> Int64 {
        active.withLock { $0?.ticket == ticket ? $0?.cursor ?? 0 : 0 }
    }

    /// Writes one page, starting the file when the page is the export's first and finishing it after the last; a page that
    /// fails gives the file up, so the destination keeps what it had.
    func write(_ page: ExportPage, rounds: Int) throws(KeyExportFailure) -> ExportProgress {
        let export = try take(for: page, rounds: rounds)
        do {
            return try write(page, into: export)
        } catch {
            export.file.discard()
            reset()
            throw error
        }
    }

    /// Writes `page` into `started`'s file, finishing it after the last page.
    private func write(_ page: ExportPage, into started: ActiveExport) throws(KeyExportFailure) -> ExportProgress {
        var export = started
        var written = 0
        for item in page.items {
            let element: SecretBytes
            do {
                element = try SessionKeyCoding.exportElement(of: item.stored, room: item.room)
            } catch {
                export.skipped += 1
                continue
            }
            let text: [UInt8]
            do {
                text = try export.writer.write(session: element)
            } catch {
                throw .cipher(error)
            }
            do {
                try export.file.append(text)
            } catch {
                throw .file(error)
            }
            written += 1
        }
        export.exported += written
        export.cursor = page.last
        guard case .last = page.position else {
            active.withLock { [export] held in held = export }
            return .continued(written)
        }
        let trailer: [UInt8]
        do {
            trailer = try export.writer.finish()
        } catch {
            throw .cipher(error)
        }
        do {
            try export.file.append(trailer)
            try export.file.close()
        } catch {
            throw .file(error)
        }
        reset()
        return .finished(written, ExportTotals(exported: export.exported, skipped: export.skipped))
    }

    /// Forgets the active export.
    func reset() {
        active.withLock { $0 = nil }
    }

    /// The active export of `page`'s request, created when this is its first page.
    private func take(for page: ExportPage, rounds: Int) throws(KeyExportFailure) -> ActiveExport {
        if let held = active.withLock({ held -> ActiveExport? in held?.ticket == page.entry.ticket ? held : nil }) {
            return held
        }
        var generator = SystemRandomNumberGenerator()
        let writer: KeyExportWriter
        do {
            writer = try KeyExportWriter(passphrase: page.entry.request.passphrase, rounds: rounds, using: &generator)
        } catch {
            throw .cipher(error)
        }
        do {
            return ActiveExport(ticket: page.entry.ticket, writer: writer, file: try KeyFileWriter(creating: page.entry.request.destination))
        } catch {
            throw .file(error)
        }
    }
}

/// What writing one page did.
private enum ExportProgress {
    /// The page was written; more follow.
    case continued(Int)
    /// The page was the last; the file is complete with these totals.
    case finished(Int, ExportTotals)
}

/// The counts of a finished export.
private struct ExportTotals {
    /// Sessions written.
    let exported: Int
    /// Sessions that could not be exported.
    let skipped: Int
}

/// The state of the export being written.
private struct ActiveExport: Sendable {
    /// Its request.
    let ticket: KeyTransferTicket
    /// The streaming cipher.
    var writer: KeyExportWriter
    /// The file.
    let file: KeyFileWriter
    /// The last `session_nid` written.
    var cursor: Int64 = 0
    /// Sessions written.
    var exported = 0
    /// Sessions that could not be exported.
    var skipped = 0
}

/// How much one chunk of `e2ee.exportKeys` writes (EI 1.31): the sessions read on one snapshot and appended to the file.
package struct KeyExportLimits: Sendable, Equatable {
    /// Sessions per chunk.
    package let sessionsPerChunk: Int

    /// Production: 500 sessions per chunk.
    package static let standard = KeyExportLimits(sessionsPerChunk: 500)

    /// Limits of `sessionsPerChunk`, raised to one when below, so every chunk makes progress.
    package init(sessionsPerChunk: Int) {
        self.sessionsPerChunk = max(sessionsPerChunk, 1)
    }
}
