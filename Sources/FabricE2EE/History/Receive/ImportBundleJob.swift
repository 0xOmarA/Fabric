package import FabricAPI
internal import FabricCore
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
/// shared by" the inviter. Media that is gone, tampered or not a bundle marks the row `expired`; the affected
/// events keep their reason (`sentBeforeJoin`). It runs only in the app (`appOnly`), and a killed import
/// resumes from the row, which stays `importing` until its transaction commits.
///
/// ```swift
/// try jobs.register(ImportBundleJob(device: own, sender: coordinator, decryption: ingest.decryption))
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
    /// The request coordinator.
    private let sender: any RequestSender
    /// The inbound merge and late keys.
    private let decryption: DecryptionService

    /// A job downloading for `device` through `sender`, merging through `decryption`.
    package init(device: OwnDevice, sender: any RequestSender, decryption: DecryptionService) {
        self.device = device
        self.sender = sender
        self.decryption = decryption
    }

    /// The oldest bundle accepted for import.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<PendingBundle> {
        guard let bundle = try PendingBundleStore.nextImporting(in: snapshot) else {
            return .drained
        }
        return .chunk(bundle)
    }

    /// Downloads, checks and decrypts the bundle, and decodes the sessions of its room.
    package func compute(_ bundle: PendingBundle) async throws(JobFailure) -> BundleImportOutput {
        guard let document = try? JSONDocument.parse(bundle.file), let file = try? EncryptedFile(json: document.root),
            let encryption = try? EncryptedFileCoding.encryption(of: file)
        else {
            return .unusable(bundle, .malformedFile)
        }
        let ciphertext: [UInt8]
        do {
            let received = try await sender.read(
                GetContentAuthed(serverName: file.url.server, mediaId: file.url.mediaId), scope: device.scope,
                options: ReadOptions(base: SendOptions(priority: .visible, trace: TraceID.random())))
            ciphertext = try ResponseDecoding.bytes(of: received.value.body)
        } catch let failure as NetworkFailure {
            if case .rejected = failure {
                return .unusable(bundle, .mediaGone)
            }
            throw .classified(failure.failureClass ?? .outcomeUnknown)
        } catch {
            throw .classified(.storageTransient)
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

    /// Merges the sessions and settles the row.
    package func commit(_ output: BundleImportOutput, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        switch output {
        case .unusable(let bundle, let reason):
            guard try isStillImporting(bundle, in: txn) else {
                return .discardedStale
            }
            try PendingBundleStore.setState(.expired, room: bundle.room, inviter: bundle.inviter, in: &txn)
            Log.crypto.notice("history bundle unusable (\(String(describing: reason), privacy: .public)); marked expired")
            return .progressed(processed: 0)
        case .copies(let result):
            guard try isStillImporting(result.bundle, in: txn) else {
                return .discardedStale
            }
            var waiting = WaitingSessions()
            var attribution = SessionAttribution()
            var imported = 0
            var unattributable = 0
            for decoded in result.copies {
                guard
                    let copy = try attribution.inboundCopy(
                        decoded.copy, room: result.bundle.room, provenance: .historyBundle(inviter: result.bundle.inviterId), in: txn)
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
            try PendingBundleStore.setState(.imported, room: result.bundle.room, inviter: result.bundle.inviter, in: &txn)
            Log.crypto.info(
                "history bundle imported: \(imported, privacy: .public) of \(result.copies.count, privacy: .public) sessions, \(result.undecodable, privacy: .public) undecodable, \(unattributable, privacy: .public) without a known sender"
            )
            return .progressed(processed: result.copies.count)
        }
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

/// What one bundle import produced.
package enum BundleImportOutput: Sendable {
    /// The decoded sessions of the bundle's room.
    case copies(BundleCopies)
    /// The bundle cannot be used.
    case unusable(PendingBundle, BundleUnusable)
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
    /// The server no longer serves the media (expired or deleted).
    case mediaGone
    /// The ciphertext's hash does not match, or the plaintext is not a `RoomKeyBundle`.
    case tamperedOrNotABundle
}
