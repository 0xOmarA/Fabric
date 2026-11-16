internal import FabricAPI
internal import FabricCore
internal import FabricCrypto
internal import FabricProtocol
import Foundation

/// The work of the repository's jobs, off the actor: finding or downloading bytes and decoding them. Each
/// step reports back through the actor, which owns every state change.
extension MediaRepository {
    /// Executes one job.
    nonisolated func perform(_ job: RepositoryJob) async {
        switch job {
        case .fetch(let order):
            let outcome = await fetchUnlessCancelled(order)
            await finishFetch(order.key, token: order.token, outcome: outcome)
        case .decode(let order):
            let outcome = await decode(order)
            await finishDecode(order, outcome: outcome)
        case .wake(let key, let instant, let token):
            do {
                try await awake.sleep(until: instant)
            } catch {
                return
            }
            await wakeFired(key, token: token)
        case .linger(let key, let token):
            do {
                try await continuous.sleep(until: continuous.now.advanced(by: Self.lingerDelay))
            } catch {
                return
            }
            await lingerFired(key, token: token)
        }
    }

    /// Writes the cache's batched access order every 30 s until cancelled.
    nonisolated func flushPeriodically() async {
        while true {
            do {
                try await continuous.sleep(until: continuous.now.advanced(by: Self.flushInterval))
            } catch {
                return
            }
            try? await dependencies.cache.flushAccesses()
        }
    }

    /// Runs the fetch until it finishes or its cancellation switch trips, whichever comes first; a tripped
    /// switch cancels the download.
    private nonisolated func fetchUnlessCancelled(_ order: FetchOrder) async -> FetchOutcome {
        await withTrackedTaskGroup(in: dependencies.time.activity, of: FetchOutcome.self) { group in
            group.addTask("media.fetch") { await self.fetchBytes(order) }
            group.addTask("media.fetch.cancellation") {
                await order.cancellation.wait()
                return .cancelled
            }
            let first = await group.next() ?? .cancelled
            group.cancelAll()
            return first
        }
    }

    /// The bytes of a resource: from the cache, from Fabric's own staged upload, or downloaded (ES 1.5.1).
    private nonisolated func fetchBytes(_ order: FetchOrder) async -> FetchOutcome {
        let key = order.key
        let cache = dependencies.cache
        do {
            if let hit = try await cache.lookup(key.digest) {
                return .cached(CachedMedia(key: key, file: hit))
            }
        } catch {
            return .failed(.storage(error))
        }
        if let imported = await importOutgoing(order) {
            return .cached(imported)
        }
        guard case .allowed = order.permission else {
            if case .awaitingUser(let declared) = order.permission {
                return .awaitingUser(declared)
            }
            return .cancelled
        }
        switch await beginAttempt(of: key, token: order.token) {
        case .granted: break
        case .deferred(let instant): return .deferred(instant)
        case .stale: return .cancelled
        }
        return await download(order)
    }

    /// Downloads into the cache, checks an encrypted attachment's hash, and indexes the file.
    private nonisolated func download(_ order: FetchOrder) async -> FetchOutcome {
        let key = order.key
        let cache = dependencies.cache
        let destination = cache.file(for: key.digest)
        do {
            // Claimed before the request goes out, so the launch sweep never deletes its partial file or the file it
            // installs before it is indexed.
            try await cache.claim(key.digest)
        } catch {
            return .failed(.storage(error))
        }
        let transfer = TransferID(owner: key.digest.hex, part: key.variant == .original ? .original : .thumbnail)
        await setStage(.downloading(transfer), of: key, token: order.token)
        let request = DownloadRequest(
            scope: dependencies.scope, download: Self.download(of: key, generation: order.generation),
            options: SendOptions(
                priority: order.priority,
                dependency: key.uri.server == dependencies.homeserver ? .homeserverOnly : .remoteServer(key.uri.server),
                trace: .random()))
        switch await bounded(request, into: DownloadTarget(destination: destination), progress: transfer, bound: order.bound) {
        case .received(let receipt) where !order.bound.isPassed(byWritten: Int64(clamping: receipt.byteCount)):
            break
        case .received, .pastBound:
            await cache.discardDownload(of: key.digest)
            return .failed(.largerThanAllowed(order.bound))
        case .failed(.cancelled), .unwatched:
            return .cancelled
        case .failed(let error):
            return .network(error)
        }
        if case .encrypted(let file) = key.source {
            await setStage(.verifying, of: key, token: order.token)
            do {
                guard try await AttachmentReader.check(ciphertext: destination, against: file.encryption) == .matches else {
                    try? FileManager.default.removeItem(at: destination)
                    return .failed(.hashMismatch)
                }
            } catch {
                try? FileManager.default.removeItem(at: destination)
                return .failed(error)
            }
        }
        do {
            let content: CachedContent = key.sourceKind == .encrypted ? .ciphertext : .plainBytes
            return .cached(CachedMedia(key: key, file: try await cache.commit(key.digest, pool: order.pool, content: content)))
        } catch {
            return .failed(.storage(error))
        }
    }

    /// Runs the download of `request` into `target` while the meter watches its written bytes, and cuts it once they pass
    /// `bound` (`ReceivedMediaBounds`): the download is cancelled and has ended when this returns. A download with the
    /// request layer's bound alone is not watched.
    private nonisolated func bounded(
        _ request: DownloadRequest, into target: DownloadTarget, progress transfer: TransferID, bound: DownloadBound
    ) async -> BoundedDownload {
        let transfers = dependencies.transfers
        let meter = dependencies.meter
        return await withTrackedTaskGroup(in: dependencies.time.activity, of: BoundedDownload.self) { group in
            group.addTask("media.download") {
                do throws(NetworkFailure) {
                    return .received(try await transfers.download(request, into: target, progress: transfer))
                } catch {
                    return .failed(error)
                }
            }
            if bound != .requestLayer {
                group.addTask("media.download.bound") {
                    await meter.watch(transfer) { bound.isPassed(byWritten: $0) } ? .pastBound : .unwatched
                }
            }
            while let next = await group.next() {
                if case .unwatched = next {
                    continue
                }
                group.cancelAll()
                return next
            }
            return .unwatched
        }
    }

    /// Imports Fabric's own staged upload of `order.key` into the cache (MEDIA-10): the ciphertext itself for
    /// an encrypted reference, its decryption for a plain one. `nil` when there is nothing to import or the
    /// import failed, so the caller downloads instead.
    private nonisolated func importOutgoing(_ order: FetchOrder) async -> CachedMedia? {
        let key = order.key
        guard Self.isImportable(key.variant),
            case .known(let staged) = await dependencies.outgoing.stagedFile(for: key.uri)
        else {
            return nil
        }
        let cache = dependencies.cache
        let temporary = cache.importTarget(for: key.digest)
        let imported: CachedFile
        do {
            // Claimed before its file is written, so the launch sweep never deletes it before it is moved into place.
            try await cache.claim(key.digest)
            try cache.importFolder.create(.standard)
            switch key.source {
            case .encrypted(let file):
                guard file.encryption.ciphertextSHA256 == staged.encryption.ciphertextSHA256 else {
                    return nil
                }
                try FileManager.default.copyItem(at: staged.file.url, to: temporary)
                imported = try await cache.importFile(temporary, as: key.digest, pool: order.pool, content: .ciphertext)
            case .plain:
                try Self.decrypt(staged, into: temporary, census: dependencies.census)
                imported = try await cache.importFile(temporary, as: key.digest, pool: order.pool, content: .plainBytes)
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            return nil
        }
        await dependencies.outgoing.markImported(key.uri)
        return CachedMedia(key: key, file: imported)
    }

    /// Decodes cached bytes at the order's size, from the decoded cache when it holds them.
    private nonisolated func decode(_ order: DecodeOrder) async -> DecodeOutcome {
        let entry = DecodedEntry(key: order.media.key, target: order.target, role: order.role)
        let decoded = dependencies.decoded
        if let hit = await decoded.image(for: entry) {
            return .ready(hit)
        }
        let gate = dependencies.gate
        guard await gate.enter(order.priority) == .admitted else {
            return .cancelled
        }
        defer { gate.leave() }
        do {
            let plaintext = try await AttachmentReader.plaintext(
                of: order.media, use: .decodeImage, area: dependencies.temporary, census: dependencies.census)
            defer { plaintext.close() }
            let result = try await Self.decoded(plaintext, target: order.target)
            await decoded.insert(result.reference, cost: result.cost, for: entry)
            return .ready(result.reference)
        } catch .hashMismatch {
            try? await dependencies.cache.remove(order.media.key.digest)
            return .failed(.hashMismatch)
        } catch {
            return .failed(error)
        }
    }

    /// Decodes plaintext; an animation keeps its own copy of bytes that live in a temporary file, which is
    /// deleted when the decode ends.
    @concurrent
    private static func decoded(_ plaintext: Plaintext, target: TargetPixels) async throws(MediaFailure) -> DecodeResult {
        switch try await ImageDecoder.decode(plaintext.imageInput, target: target) {
        case .still(let image):
            return DecodeResult(reference: .still(image), cost: image.cost)
        case .animated(let frames):
            let input: ImageInput =
                switch plaintext {
                case .memory, .cacheFile: frames.input
                case .temporary(let file): (try? Data(contentsOf: file.url)).map(ImageInput.data) ?? frames.input
                }
            let owned = AnimatedFrames(input: input, first: frames.first, frameCount: frames.frameCount, target: frames.target)
            guard let animation = AnimatedImage.open(owned) else {
                return DecodeResult(reference: .still(frames.first), cost: frames.first.cost)
            }
            let cost = frames.first.cost.multipliedReportingOverflow(by: AnimatedImage.bufferSize).partialValue
            return DecodeResult(reference: .animated(animation), cost: cost)
        }
    }

    /// Decrypts staged ciphertext into `destination` (plain media Fabric sent to an unencrypted room), counting the open
    /// file and the chunks held in the repository's `census`.
    private static func decrypt(_ staged: StagedCiphertext, into destination: URL, census: ResourceCensus) throws(MediaFailure) {
        let source: FileByteSource
        let sink: FileAttachmentSink
        do {
            source = try FileByteSource(url: staged.file.url)
            sink = try FileAttachmentSink.create(at: destination, census: census)
        } catch let failure as FileWriteFailure {
            throw .storage(MediaStorageFailure(failure))
        } catch {
            throw .storage(.io)
        }
        let verdict: AttachmentVerdict<FileAttachmentSink>
        do {
            verdict = try AttachmentCipher.decrypt(source: source, encryption: staged.encryption, into: sink, census: census)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw .decryptionFailed(.cipher)
        }
        switch verdict {
        case .hashMatches(let finished):
            do {
                try finished.finish()
            } catch {
                throw .storage(MediaStorageFailure(error))
            }
        case .hashMismatch:
            throw .hashMismatch
        }
    }

    /// Whether a variant can come from a staged upload: the original and the sender's thumbnail are what
    /// Fabric uploaded; a server thumbnail is the server's own rendering.
    private static func isImportable(_ variant: MediaVariant) -> Bool {
        switch variant {
        case .original, .senderThumbnail: true
        case .serverThumbnail: false
        }
    }

    /// The download of a resource, built by the media locator only (C92).
    static func download(of key: MediaResourceKey, generation: MediaEndpointGeneration) -> MediaDownload {
        let locator = MediaLocator(generation: generation)
        return switch key.variant {
        case .original, .senderThumbnail: locator.download(key.uri, name: .serverChoice)
        case .serverThumbnail(let bucket, let animation): locator.thumbnail(key.uri, bucket, animation)
        }
    }
}

/// How a bounded download ended.
private enum BoundedDownload: Sendable {
    /// The file is installed.
    case received(DownloadReceipt)
    /// The download failed, or was cancelled.
    case failed(NetworkFailure)
    /// Its written bytes passed its bound, and it was cut.
    case pastBound
    /// The meter stopped watching first (the counts ended or the fetch was cancelled); the download decides.
    case unwatched
}

/// A finished decode and its memory cost.
private struct DecodeResult {
    /// The decode.
    let reference: DecodedMediaRef
    /// Its bytes in memory.
    let cost: Int
}
