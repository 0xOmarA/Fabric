internal import FabricAPI
package import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricProtocol
package import FabricStore
package import FabricWork
internal import os

/// `e2ee.importBundle` (EI 1.30, 1.34): imports a history bundle accepted after its invite-and-join.
///
/// A chunk downloads the bundle's media, checks its SHA-256 before using a byte, decrypts it, and imports only
/// the sessions of the bundle's room (keys for other rooms are ignored, as the spec says) with provenance
/// `historyBundle(inviter:)` through the inbound merge (EI 1.21), so messages decrypted with them show "keys
/// shared by" the inviter. Media that is gone (404 `M_NOT_FOUND`), tampered or not a bundle marks the row `expired`;
/// the affected events keep their reason (`sentBeforeJoin`). Any other refusal of the download (a forbidden or
/// throttled media server, a server error) fails the chunk, and the drain tries again after its growing pause, the row
/// still `importing` (the audit's C-6: before, every refusal marked it expired for good). It runs only in the app (`appOnly`), and a killed import
/// resumes from the row, which stays `importing` until its transaction commits.
///
/// A session is stored only with the owner of its creating device (`SessionAttribution`), which right after a join
/// is often not known yet. While some sessions have no owner and their owners may still become known
/// (`BundleAttributionCheck`: the room's state, the inviter's list and every followed list queried), the import
/// stores the sessions it can attribute, keeps the bundle `importing` with every decoded session held in memory
/// (`BundleHeldCopies`), and starts following the inviter when nobody does; the drain plans again after every
/// commit, and once the wait is over the held sessions are merged again (idempotently) and the bundle is marked
/// `imported`. So sessions are never dropped only because their owner's devices had not been queried yet.
///
/// The job also closes the join windows of `BundleJoinWindows` 24 hours after their join, by the homeserver's clock.
///
/// ```swift
/// try jobs.register(ImportBundleJob(device: own, media: media, decryption: ingest.decryption, facts: facts, creator: creator, clock: clock))
/// ```
package struct ImportBundleJob: DeferredJob {
    /// `e2ee.importBundle`.
    package static let name = JobName("e2ee.importBundle")
    /// The app only.
    package static let drainPolicy = DrainPolicy.appOnly
    /// Level 3: history the user just joined to read.
    package static let priority = JobPriority.elevated

    /// This device.
    private let device: OwnDevice
    /// Where the bundle's bytes come from: the account's media locator.
    private let media: any BundleMedia
    /// The inbound merge and late keys.
    private let decryption: DecryptionService
    /// Whether unattributed sessions may still get owners.
    private let attribution: BundleAttributionCheck
    /// Starts following an inviter nobody follows.
    private let tracker: DeviceTracker
    /// The homeserver's clock, for the end of a wait and of a join window.
    private let clock: any HomeserverClock
    /// The sessions of bundles waiting for their owners.
    private let held = BundleHeldCopies()

    /// A job downloading for `device` through `media` (the account's `MediaLocator`, EI 1.36), merging through
    /// `decryption`, reading the room's state from `facts`, following inviters through intents of `creator` and reading
    /// the homeserver's time from `clock`.
    package init(
        device: OwnDevice, media: any BundleMedia, decryption: DecryptionService, facts: any RoomFactsSource, creator: IntentCreator,
        clock: any HomeserverClock
    ) {
        self.device = device
        self.media = media
        self.decryption = decryption
        attribution = BundleAttributionCheck(facts: facts)
        tracker = DeviceTracker(creator: creator)
        self.clock = clock
    }

    /// The oldest bundle that can make progress: one not downloaded yet, one whose wait for its sessions' owners is
    /// over, or one whose inviter nobody follows any more (its commit follows the inviter again); then the join windows
    /// that closed.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<BundleWork> {
        let now = clock.now()
        for bundle in try PendingBundleStore.importing(in: snapshot) {
            guard let copies = held.copies(for: bundle) else {
                return .chunk(.download(bundle))
            }
            switch try attribution.readiness(of: bundle, now: now, in: snapshot) {
            case .settled, .waiting(.inviterNotFollowed): return .chunk(.held(copies))
            case .waiting(.roomState), .waiting(.deviceLists): continue
            }
        }
        if case .known(let instant) = now {
            let cutoff = instant.advanced(by: .zero - HistoryBundles.window)
            if try BundleJoinWindows.hasClosed(before: cutoff, in: snapshot) {
                return .chunk(.closeJoinWindows(before: cutoff))
            }
        }
        return .drained
    }

    /// Downloads, checks and decrypts a bundle, and decodes the sessions of its room; held sessions and closed join
    /// windows need nothing off the writer.
    package func compute(_ work: BundleWork) async throws(JobFailure) -> BundleImportOutput {
        switch work {
        case .download(let bundle): try await download(bundle)
        case .held(let copies): .copies(copies)
        case .closeJoinWindows(let cutoff): .closeJoinWindows(before: cutoff)
        }
    }

    /// Downloads, checks and decrypts `bundle`, and decodes the sessions of its room.
    private func download(_ bundle: PendingBundle) async throws(JobFailure) -> BundleImportOutput {
        guard case .held(let bytes) = bundle.file, let document = try? JSONDocument.parse(bytes), let file = try? EncryptedFile(json: document.root),
            let encryption = try? EncryptedFileCoding.encryption(of: file)
        else {
            return .unusable(bundle, .malformedFile)
        }
        let ciphertext: [UInt8]
        do throws(NetworkFailure) {
            ciphertext = try await media.ciphertext(of: file.url, trace: TraceID.random())
        } catch {
            if case .rejected(.notFound, _) = error {
                return .unusable(bundle, .mediaGone)
            }
            throw .classified(error.failureClass ?? .outcomeUnknown)
        }
        var decryptor = AttachmentDecryptor(encryption: encryption, sink: MemoryAttachmentSink())
        do {
            try decryptor.decrypt(ciphertext)
        } catch {
            return .unusable(bundle, .tamperedOrNotABundle)
        }
        guard case .hashMatches(let plaintext) = decryptor.finish(), let parsed = SessionKeyCoding.bundle(plaintext.bytes) else {
            return .unusable(bundle, .tamperedOrNotABundle)
        }
        var copies: [RoomSessionKeyCopy] = []
        var undecodable = 0
        for session in parsed.roomKeys where session.roomId == bundle.roomId {
            switch SessionKeyCoding.bundleCopy(session) {
            case .success(let copy): copies.append(copy)
            case .failure: undecodable += 1
            }
        }
        return .copies(BundleCopies(bundle: bundle, copies: copies, undecodable: undecodable))
    }

    /// Merges the sessions and settles the row, or keeps it waiting for its sessions' owners; or closes join windows.
    package func commit(_ output: BundleImportOutput, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        switch output {
        case .unusable(let bundle, let reason):
            guard try isStillImporting(bundle, in: txn) else {
                return .discardedStale
            }
            try PendingBundleStore.setState(.expired, room: bundle.room, inviter: bundle.inviter, in: &txn)
            held.drop(bundle)
            Log.crypto.notice("history bundle unusable (\(cases: reason)); marked expired")
            return .progressed(processed: 0)
        case .copies(let result):
            guard try isStillImporting(result.bundle, in: txn) else {
                held.drop(result.bundle)
                return .discardedStale
            }
            return try merge(result, in: &txn)
        case .closeJoinWindows(let cutoff):
            let closed = try BundleJoinWindows.removeClosed(before: cutoff, in: &txn)
            return closed == 0 ? .discardedStale : .progressed(processed: closed)
        }
    }

    /// Merges every session of `result` whose owner is known; marks the bundle `imported` unless some have none and
    /// their owners may still become known, in which case the bundle keeps waiting with its sessions held.
    private func merge(_ result: BundleCopies, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        let bundle = result.bundle
        var waiting = WaitingSessions()
        var attribution = SessionAttribution()
        var imported = 0
        var unattributable = 0
        for decoded in result.copies {
            guard
                let copy = try attribution.inboundCopy(
                    decoded.copy, room: bundle.room, provenance: .historyBundle(inviter: bundle.inviterId), in: txn)
            else {
                unattributable += 1
                continue
            }
            switch try decryption.merge(copy, waiting: &waiting, in: &txn) {
            case .stored, .improved, .authenticated: imported += 1
            case .unchanged, .rejected: break
            }
        }
        _ = try decryption.decryptWaiting(waiting, in: &txn)
        if unattributable > 0, case .waiting(let wait) = try self.attribution.readiness(of: bundle, now: clock.now(), in: txn) {
            if case .inviterNotFollowed = wait {
                _ = try tracker.track([bundle.inviterId], in: &txn)
                try tracker.requestQueries(in: &txn)
            }
            held.keep(result)
            Log.crypto.info(
                "history bundle waits for its senders (\(cases: wait)): \(imported, privacy: .public) of \(result.copies.count, privacy: .public) sessions stored so far, \(unattributable, privacy: .public) without a known sender"
            )
            return .progressed(processed: imported)
        }
        try PendingBundleStore.setState(.imported, room: bundle.room, inviter: bundle.inviter, in: &txn)
        held.drop(bundle)
        Log.crypto.info(
            "history bundle imported: \(imported, privacy: .public) of \(result.copies.count, privacy: .public) sessions, \(result.undecodable, privacy: .public) undecodable, \(unattributable, privacy: .public) without a known sender"
        )
        return .progressed(processed: result.copies.count)
    }

    /// Whether the bundle is still waiting for this import (a newer bundle from the same inviter replaced it
    /// otherwise).
    private func isStillImporting(_ bundle: PendingBundle, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard let current = try PendingBundleStore.bundle(room: bundle.room, inviter: bundle.inviter, in: txn) else {
            return false
        }
        return current.state == .importing && current.file == bundle.file
    }
}

/// What one chunk of the import job does (EI 1.30).
package enum BundleWork: Sendable {
    /// Downloads and imports a bundle.
    case download(PendingBundle)
    /// Merges again the held sessions of a bundle whose wait for their owners is over.
    case held(BundleCopies)
    /// Removes the join windows recorded before this time.
    case closeJoinWindows(before: ServerInstant)
}

/// What one chunk of the import job produced.
package enum BundleImportOutput: Sendable {
    /// The decoded sessions of the bundle's room.
    case copies(BundleCopies)
    /// The bundle cannot be used.
    case unusable(PendingBundle, BundleUnusable)
    /// The join windows recorded before this time are to be removed.
    case closeJoinWindows(before: ServerInstant)
}

/// The decoded sessions of one bundle. Unloggable: it holds ratchets.
package struct BundleCopies: Sendable, CustomReflectable {
    /// The bundle.
    let bundle: PendingBundle
    /// The sessions of its room.
    let copies: [RoomSessionKeyCopy]
    /// Sessions of its room that did not decode.
    let undecodable: Int

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// Why a bundle cannot be used.
package enum BundleUnusable: Sendable, Equatable {
    /// The stored `EncryptedFile` does not describe a supported file.
    case malformedFile
    /// The server no longer serves the media (expired or deleted: 404 `M_NOT_FOUND`).
    case mediaGone
    /// The ciphertext's hash does not match, or the plaintext is not a `RoomKeyBundle`.
    case tamperedOrNotABundle
}
