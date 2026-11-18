internal import FabricAPI
package import FabricCore
package import FabricProtocol
import Foundation

/// The repository's work beyond the fetch machine: opening files for other frameworks, redaction eviction,
/// the launch sweep, memory pressure and URL previews.
extension MediaRepository {
    /// A readable file of cached bytes for AVFoundation, Quick Look, Open With or saving: the cache file of
    /// plain media, a decrypted `0600` temporary file of an encrypted attachment that the caller closes.
    /// No authenticated URL ever leaves the repository (C92).
    package nonisolated func open(_ media: CachedMedia) async throws(MediaFailure) -> Plaintext {
        try await AttachmentReader.plaintext(of: media, use: .openFile, area: dependencies.temporary, census: dependencies.census)
    }

    /// `open(_:)` under `name`: a `0600` file alone in a folder of the temporary area, named `name` with the extension of
    /// the type its bytes are (`OpenedFileName`), so whatever reads it (Quick Look, Open With, a save or a share) reads the
    /// whole, decrypted file under its right type. The plain file's hard link or the decrypted temporary file is moved
    /// there (a cache file read in place is copied); the caller closes it, which deletes the folder.
    package nonisolated func open(_ media: CachedMedia, named name: SafeFileName) async throws(MediaFailure) -> Plaintext {
        let plaintext = try await open(media)
        let source: URL
        switch plaintext {
        case .cacheFile(let url): source = url
        case .temporary(let file): source = file.url
        case .memory: return plaintext
        }
        let named: TemporaryPlaintext
        do throws(MediaStorageFailure) {
            named = try dependencies.temporary.createNamed(OpenedFileName.name(name, contentsOf: source))
        } catch {
            plaintext.close()
            throw .storage(error)
        }
        do {
            try FileManager.default.removeItem(at: named.url)
            switch plaintext {
            case .temporary: try FileManager.default.moveItem(at: source, to: named.url)
            case .cacheFile, .memory: try FileManager.default.copyItem(at: source, to: named.url)
            }
        } catch {
            named.close()
            plaintext.close()
            throw .storage(MediaStorageFailure.probe(dependencies.temporary.directory))
        }
        plaintext.close()
        return .temporary(named)
    }

    /// Evicts every cached representation of the redacted event's media (MEDIA-09), from disk and memory,
    /// and resets the state machines of those resources. The `edge.mediaEviction` job calls this with the
    /// URIs of DC's durable redaction marks.
    package func evict(_ uris: [MxcUri]) async throws(MediaStorageFailure) {
        let cache = dependencies.cache
        for uri in uris {
            for digest in MediaKeyDigest.all(of: uri) {
                try await cache.remove(digest)
            }
        }
        let affected = Set(uris)
        let keys = keysWithURI(in: affected)
        for key in keys {
            await dependencies.decoded.remove(key)
            resetToIdle(key)
        }
    }

    /// The launch sweep, after the first frame (ES 1.5.3, 1.5.6): cache files without rows, rows without
    /// files, partial downloads beyond the allowance, and temporary plaintext of processes that ended.
    package func sweepAfterLaunch() async throws(MediaStorageFailure) -> SweepReport {
        dependencies.temporary.sweepStale()
        return try await dependencies.cache.sweep()
    }

    /// The app was hidden: decoded images purge to half (ES 1.5.3).
    package func applicationHidden() async {
        await dependencies.decoded.purge(.appHidden)
    }

    /// How long a preview's answer is kept before the same URL is asked for again: an hour of continuous time, the
    /// time homeservers keep a page's preview by default (Synapse's `url_preview` cache; tuwunel keeps it longer), so
    /// a repeat never comes while the server would answer from its own cache. An answer with nothing to show and a
    /// refusal are kept as long, so a server with previews turned off is asked once an hour per link at most. A failure
    /// that may pass (`LinkPreviewOutcome.mayPass`) is kept only for `passingFailurePause`.
    static let previewLifetime = Duration.seconds(3_600)

    /// How long a failure that may pass is kept after `failures` such failures of the same URL in a row: the best-effort
    /// backoff without jitter (2 s, 4 s, 8 s and so on, capped at 600 s), or the server's own delay of a rate limit when
    /// that is longer. A network change ends the pause (`networkChanged()`), keeping the count.
    static func passingFailurePause(_ outcome: LinkPreviewOutcome, failures: Int) -> Duration {
        let backoff = RetryPolicy.backoff(profile: .bestEffort, attempt: (try? RetryAttempt(failures)) ?? .first, jitter: .none)
        guard case .unavailable(.network(.rateLimited(let retryAfter?))) = outcome else {
            return backoff
        }
        return max(backoff, retryAfter)
    }

    /// The preview of a permitted URL (ES 1.5.8): fetched through the authenticated `preview_url` (the legacy one on a
    /// server that advertises only versions before v1.11, and once more there when a server of unknown versions does not
    /// recognise the authenticated one), at visible priority, kept for `previewLifetime`, a failure that may pass for
    /// `passingFailurePause`. Concurrent asks for one URL share one request. A failure renders nothing.
    package func linkPreview(_ permit: PreviewPermit) async -> LinkPreviewOutcome {
        let url = permit.url
        if let kept = previews[url], continuous.now < kept.until {
            return kept.outcome
        }
        if previewWaiters[url] != nil {
            return await TrackedContinuation.wait { (waiter: TrackedResumer<LinkPreviewOutcome, Never>) in
                previewWaiters[url, default: []].append(waiter)
            }
        }
        previewWaiters[url] = []
        let outcome = await fetchPreview(url, generation: endpointGeneration)
        for waiter in previewWaiters.removeValue(forKey: url) ?? [] {
            waiter.resume(returning: outcome)
        }
        if case .unavailable(.network(.cancelled)) = outcome {
            return outcome
        }
        guard outcome.mayPass else {
            previews[url] = KeptPreview(outcome: outcome, until: continuous.now.advanced(by: Self.previewLifetime), passingFailures: 0)
            return outcome
        }
        let failures = min((previews[url]?.passingFailures ?? 0) + 1, 30)
        let pause = Self.passingFailurePause(outcome, failures: failures)
        previews[url] = KeptPreview(outcome: outcome, until: continuous.now.advanced(by: pause), passingFailures: failures)
        return outcome
    }

    /// Downloads and parses one preview into a temporary file that is deleted afterwards; a server of unknown versions
    /// that does not recognise the authenticated endpoint is asked once more at the legacy one, which also records the
    /// generation, as downloads do.
    private func fetchPreview(_ url: PreviewURL, generation: MediaEndpointGeneration) async -> LinkPreviewOutcome {
        let outcome = await downloadPreview(url, generation: generation)
        guard case .unavailable(.network(.rejected(.unrecognized, _))) = outcome, generation == .unknown else {
            return outcome
        }
        self.generation = .legacy
        return await downloadPreview(url, generation: .legacy)
    }

    /// One download and parse of a preview at `generation`'s endpoint.
    private nonisolated func downloadPreview(_ url: PreviewURL, generation: MediaEndpointGeneration) async -> LinkPreviewOutcome {
        let file: TemporaryPlaintext
        do {
            file = try dependencies.temporary.create()
        } catch {
            return .unavailable(.storage(error))
        }
        defer { file.close() }
        let request = DownloadRequest(
            scope: dependencies.scope, download: MediaLocator(generation: generation).preview(url),
            options: SendOptions(priority: .visible, trace: .random()), limit: dependencies.downloadLimit.current)
        do {
            _ = try await dependencies.transfers.download(
                request, into: DownloadTarget(destination: file.url), progress: TransferID(owner: "preview", part: .original))
        } catch {
            return .unavailable(.network(error))
        }
        guard let body = try? Data(contentsOf: file.url), let preview = LinkPreview(url: url, body: body) else {
            return .unavailable(.empty)
        }
        return .preview(preview)
    }

    /// The resources whose URI is in `uris`.
    private func keysWithURI(in uris: Set<MxcUri>) -> [MediaResourceKey] {
        recordKeys.filter { uris.contains($0.uri) }
    }
}

/// A preview's answer and the instant its URL may be asked for again.
struct KeptPreview: Sendable {
    /// The answer.
    let outcome: LinkPreviewOutcome
    /// When it expires.
    let until: ClockReading
    /// The failures that may pass the URL met in a row, this one included; 0 for an answer.
    let passingFailures: Int

    /// The same failure, asked again from `now` on: a network change ended its pause.
    func expired(at now: ClockReading) -> KeptPreview {
        KeptPreview(outcome: outcome, until: min(until, now), passingFailures: passingFailures)
    }
}
