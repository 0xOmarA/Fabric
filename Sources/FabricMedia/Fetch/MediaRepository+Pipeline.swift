internal import CoreGraphics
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
        case .awaitingUser(let declared): return .awaitingUser(declared)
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
                trace: .random(), answerLimit: order.bound.answerLimit),
            limit: dependencies.downloadLimit.current, opening: order.opening)
        let receipt: DownloadReceipt
        do {
            receipt = try await dependencies.transfers.download(request, into: DownloadTarget(destination: destination), progress: transfer)
        } catch .cancelled {
            return .cancelled
        } catch .protocolViolation(.tooLarge) where order.bound != .requestLayer {
            await cache.discardDownload(of: key.digest)
            return .failed(.largerThanAllowed(order.bound))
        } catch {
            return .network(error)
        }
        // The request layer cut the download one byte past the bound; the finished size is checked again, exactly, for a
        // sender that installs more.
        guard !order.bound.isPassed(byWritten: Int64(clamping: receipt.byteCount)) else {
            await cache.discardDownload(of: key.digest)
            return .failed(.largerThanAllowed(order.bound))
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

    /// Imports Fabric's own staged upload of `order.key` into the cache (MEDIA-10): the ciphertext itself for
    /// an encrypted reference whose ciphertext hash it has, its decryption for a plain reference to a file that went
    /// up in clear. A plain reference to a file that went up encrypted (someone posting its `url` in the clear) never
    /// imports: the server holds ciphertext there, and the decryption must never reach the cache (C-13). `nil` when
    /// there is nothing to import or the import failed, so the caller downloads instead.
    private nonisolated func importOutgoing(_ order: FetchOrder) async -> CachedMedia? {
        let key = order.key
        guard Self.isImportable(key.variant),
            case .known(let own) = await dependencies.outgoing.stagedFile(for: key.uri)
        else {
            return nil
        }
        let staged = own.staged
        if case .plain = key.source, own.sent != .plaintext {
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
        let videoPoster: Bool
        if case .videoPoster = order.target {
            videoPoster = true
        } else {
            videoPoster = false
        }
        let entry = DecodedEntry(key: order.media.key, target: order.pixels, role: order.role, videoPoster: videoPoster)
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
            let result: DecodeResult
            if videoPoster {
                result = try await poster(order.media, pixels: order.pixels)
            } else {
                let plaintext = try await AttachmentReader.plaintext(
                    of: order.media, use: .decodeImage, area: dependencies.temporary, census: dependencies.census)
                defer { plaintext.close() }
                result = try await Self.decoded(plaintext, target: order.pixels, gate: gate)
            }
            await decoded.insert(result.reference, cost: result.cost, for: entry)
            return .ready(result.reference)
        } catch .hashMismatch {
            try? await dependencies.cache.remove(order.media.key.digest)
            return .failed(.hashMismatch)
        } catch {
            return .failed(error)
        }
    }

    /// Makes a poster under the decode gate, deleting the scratch file before publishing the pixels.
    private nonisolated func poster(_ media: CachedMedia, pixels: TargetPixels) async throws(MediaFailure) -> DecodeResult {
        // A cached file (or one also wanted by the viewer) may have arrived under a wider bound.
        guard media.file.bytes <= MediaRequest.videoPosterByteLimit else {
            throw .tooLarge
        }
        let plaintext = try await open(media, named: SafeFileName(untrusted: "poster.mov", sniffedExtension: .known("mov")))
        defer { plaintext.close() }
        let side = CGFloat(pixels.value)
        guard case .temporary(let file) = plaintext,
            let frame = await PosterFrame.image(ofVideo: file.url, fitting: CGSize(width: side, height: side)),
            let image = DecodedImage(image: frame)
        else {
            throw .unsupportedFormat(.unrecognized)
        }
        return DecodeResult(reference: .still(image), cost: image.cost)
    }

    /// Decodes plaintext; an animation keeps its own copy of bytes that live in a temporary file, which is
    /// deleted when the decode ends.
    @concurrent
    private static func decoded(_ plaintext: Plaintext, target: TargetPixels, gate: DecodeGate) async throws(MediaFailure) -> DecodeResult {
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
            guard let animation = AnimatedImage.open(owned, gate: gate) else {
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

/// A finished decode and its memory cost.
private struct DecodeResult {
    /// The decode.
    let reference: DecodedMediaRef
    /// Its bytes in memory.
    let cost: Int
}
